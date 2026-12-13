#include "HttpClient.h"

#include <sys/socket.h>
#include <sys/types.h>
#include <netinet/in.h>
#include <netdb.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <cstring>
#include <cerrno>
#include <sstream>
#include <regex>
#include <algorithm>
#include <stdexcept>
#include <exception>

namespace pcserver {

namespace {

struct ParsedUrl {
    std::string host;
    std::string port = "80";
    std::string path = "/";
    bool ok = false;
};

ParsedUrl parseUrl(const std::string& url) {
    ParsedUrl p;
    static const std::regex re(R"(^http://([^/:]+)(?::(\d+))?(/.*)?$)", std::regex::icase);
    std::smatch m;
    if (!std::regex_match(url, m, re)) return p;
    p.host = m[1];
    if (m[2].matched) p.port = m[2];
    p.path = m[3].matched ? std::string(m[3]) : "/";
    p.ok = true;
    return p;
}

int connectWithTimeout(const std::string& host, const std::string& port, int connectTimeoutMs,
                       int readTimeoutMs, std::string& errOut) {
    addrinfo hints{};
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    addrinfo* res = nullptr;
    int rc = ::getaddrinfo(host.c_str(), port.c_str(), &hints, &res);
    if (rc != 0 || !res) {
        errOut = "DNS/address resolution failed for " + host + ":" + port;
        return -1;
    }

    int fd = -1;
    for (addrinfo* it = res; it != nullptr; it = it->ai_next) {
        fd = ::socket(it->ai_family, it->ai_socktype, it->ai_protocol);
        if (fd < 0) continue;

        // Non-blocking connect + poll(), so connectTimeoutMs actually
        // bounds an unreachable host, not just a slow one — see the class
        // comment in HttpClient.h.
        int flags = ::fcntl(fd, F_GETFL, 0);
        ::fcntl(fd, F_SETFL, flags | O_NONBLOCK);

        int connectRc = ::connect(fd, it->ai_addr, it->ai_addrlen);
        bool connected = (connectRc == 0);
        if (connectRc < 0 && errno == EINPROGRESS) {
            pollfd pfd{};
            pfd.fd = fd;
            pfd.events = POLLOUT;
            int pollRc = ::poll(&pfd, 1, connectTimeoutMs);
            if (pollRc > 0 && (pfd.revents & POLLOUT)) {
                int soErr = 0;
                socklen_t soErrLen = sizeof(soErr);
                ::getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soErrLen);
                connected = (soErr == 0);
            }
            // pollRc == 0 means the connect attempt timed out; pollRc < 0
            // or a nonzero SO_ERROR both mean it failed outright — either
            // way `connected` stays false and we try the next address.
        }

        if (connected) {
            ::fcntl(fd, F_SETFL, flags); // restore blocking mode for send/recv below
            timeval tv{};
            tv.tv_sec = readTimeoutMs / 1000;
            tv.tv_usec = (readTimeoutMs % 1000) * 1000;
            ::setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
            ::setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
            break;
        }
        ::close(fd);
        fd = -1;
    }
    ::freeaddrinfo(res);
    if (fd < 0) {
        errOut = "Could not connect to " + host + ":" + port + " within " +
                 std::to_string(connectTimeoutMs) + "ms";
    }
    return fd;
}

} // namespace

std::optional<std::string> dechunkHttpBody(const std::string& body) {
    std::string out;
    size_t pos = 0;
    while (pos < body.size()) {
        auto lineEnd = body.find("\r\n", pos);
        if (lineEnd == std::string::npos) return std::nullopt;

        std::string sizeLine = body.substr(pos, lineEnd - pos);
        auto semi = sizeLine.find(';'); // chunk extensions, if any, are ignored
        std::string sizeHex = semi == std::string::npos ? sizeLine : sizeLine.substr(0, semi);

        size_t chunkSize;
        try {
            size_t consumed = 0;
            chunkSize = static_cast<size_t>(std::stoul(sizeHex, &consumed, 16));
            if (consumed == 0) return std::nullopt;
        } catch (const std::exception&) {
            return std::nullopt;
        }

        pos = lineEnd + 2;
        if (chunkSize == 0) {
            return out; // terminating chunk; ignore any trailer headers after it
        }
        if (pos + chunkSize > body.size()) return std::nullopt;
        out.append(body, pos, chunkSize);
        pos += chunkSize;

        if (pos + 2 > body.size() || body.compare(pos, 2, "\r\n") != 0) return std::nullopt;
        pos += 2;
    }
    return std::nullopt; // reached end of input without a terminating 0-size chunk
}

HttpClientResult HttpClient::request(const std::string& method, const std::string& url,
                                      const std::string& body, int connectTimeoutMs, int readTimeoutMs, const std::string& bearer) {
    HttpClientResult result;

    if (std::any_of(bearer.begin(), bearer.end(), [](unsigned char ch) {
            return ch <= 32 || ch >= 127;
        })) {
        result.errorMessage = "Invalid upstream credential format";
        return result;
    }

    ParsedUrl p = parseUrl(url);
    if (!p.ok) {
        result.errorMessage = "Invalid or unsupported URL (only http:// is supported): " + url;
        return result;
    }

    std::string errOut;
    int fd = connectWithTimeout(p.host, p.port, connectTimeoutMs, readTimeoutMs, errOut);
    if (fd < 0) {
        result.errorMessage = errOut;
        return result;
    }

    std::ostringstream req;
    req << method << " " << p.path << " HTTP/1.1\r\n"
        << "Host: " << p.host << "\r\n"
        << "Connection: close\r\n";
    if (!bearer.empty()) req << "Authorization: Bearer " << bearer << "\r\n";
    if (!body.empty()) {
        req << "Content-Type: application/json\r\n"
            << "Content-Length: " << body.size() << "\r\n";
    }
    req << "\r\n" << body;

    std::string reqStr = req.str();
    size_t sent = 0;
    while (sent < reqStr.size()) {
        ssize_t n = ::send(fd, reqStr.data() + sent, reqStr.size() - sent, 0);
        if (n <= 0) {
            result.errorMessage = "Failed to send request (connection error or timeout)";
            result.timedOut = (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK));
            ::close(fd);
            return result;
        }
        sent += static_cast<size_t>(n);
    }

    std::string raw;
    char buf[8192];
    for (;;) {
        ssize_t n = ::recv(fd, buf, sizeof(buf), 0);
        if (n < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                result.timedOut = true;
                result.errorMessage = "Timed out waiting for llama-server response";
                ::close(fd);
                return result;
            }
            result.errorMessage = "Socket error while reading response";
            ::close(fd);
            return result;
        }
        if (n == 0) break; // peer closed (Connection: close, as expected)
        raw.append(buf, static_cast<size_t>(n));
    }
    ::close(fd);

    auto headerEnd = raw.find("\r\n\r\n");
    if (headerEnd == std::string::npos) {
        result.errorMessage = "Malformed HTTP response from llama-server (no header terminator)";
        return result;
    }

    std::string headerBlock = raw.substr(0, headerEnd);
    result.body = raw.substr(headerEnd + 4);

    std::istringstream hs(headerBlock);
    std::string statusLine;
    std::getline(hs, statusLine);
    static const std::regex statusRe(R"(^HTTP/1\.[01]\s+(\d{3}))");
    std::smatch sm;
    if (std::regex_search(statusLine, sm, statusRe)) {
        result.status = std::stoi(sm[1]);
    }

    bool isChunked = false;
    std::string headerLine;
    while (std::getline(hs, headerLine)) {
        if (!headerLine.empty() && headerLine.back() == '\r') headerLine.pop_back();
        static const std::regex teRe(R"(^\s*Transfer-Encoding\s*:\s*chunked\s*$)", std::regex::icase);
        if (std::regex_match(headerLine, teRe)) {
            isChunked = true;
        }
    }

    if (isChunked) {
        auto dechunked = dechunkHttpBody(result.body);
        if (!dechunked) {
            result.errorMessage = "Malformed chunked response body from llama-server";
            result.ok = false;
            return result;
        }
        result.body = std::move(*dechunked);
    }

    result.ok = true;
    return result;
}

HttpClientResult HttpClient::postJson(const std::string& url, const std::string& jsonBody,
                                       int connectTimeoutMs, int readTimeoutMs, const std::string& bearer) {
    return request("POST", url, jsonBody, connectTimeoutMs, readTimeoutMs, bearer);
}

HttpClientResult HttpClient::getJson(const std::string& url, int connectTimeoutMs, int readTimeoutMs, const std::string& bearer) {
    return request("GET", url, "", connectTimeoutMs, readTimeoutMs, bearer);
}

} // namespace pcserver
