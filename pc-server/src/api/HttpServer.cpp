#include "HttpServer.h"
#include "../util/Logger.h"

#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <cstring>
#include <cerrno>
#include <sstream>
#include <algorithm>
#include <cctype>
#include <stdexcept>

namespace pcserver {

namespace {

std::string toLower(std::string s) {
    std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) { return std::tolower(c); });
    return s;
}

std::string trim(const std::string& s) {
    size_t start = s.find_first_not_of(" \t\r\n");
    if (start == std::string::npos) return "";
    size_t end = s.find_last_not_of(" \t\r\n");
    return s.substr(start, end - start + 1);
}

std::string urlDecode(const std::string& s) {
    std::string out;
    out.reserve(s.size());
    for (size_t i = 0; i < s.size(); ++i) {
        if (s[i] == '%' && i + 2 < s.size()) {
            std::string hex = s.substr(i + 1, 2);
            char decoded = static_cast<char>(std::strtol(hex.c_str(), nullptr, 16));
            out.push_back(decoded);
            i += 2;
        } else if (s[i] == '+') {
            out.push_back(' ');
        } else {
            out.push_back(s[i]);
        }
    }
    return out;
}

void parseTargetIntoPathAndQuery(const std::string& target, std::string& path,
                                  std::map<std::string, std::string>& query) {
    auto qpos = target.find('?');
    path = urlDecode(qpos == std::string::npos ? target : target.substr(0, qpos));
    if (qpos == std::string::npos) return;
    std::string qs = target.substr(qpos + 1);
    std::istringstream iss(qs);
    std::string pair;
    while (std::getline(iss, pair, '&')) {
        auto eq = pair.find('=');
        if (eq == std::string::npos) {
            query[urlDecode(pair)] = "";
        } else {
            query[urlDecode(pair.substr(0, eq))] = urlDecode(pair.substr(eq + 1));
        }
    }
}

// Reads exactly `count` bytes from fd into out, appending. Returns false on
// EOF/error before count bytes were read.
using Deadline = std::chrono::steady_clock::time_point;

bool readExact(int fd, std::string& out, size_t count, Deadline deadline) {
    char buf[8192];
    size_t remaining = count;
    while (remaining > 0) {
        if (std::chrono::steady_clock::now() >= deadline) return false;
        ssize_t n = ::recv(fd, buf, std::min(sizeof(buf), remaining), 0);
        if (n <= 0) return false;
        out.append(buf, static_cast<size_t>(n));
        remaining -= static_cast<size_t>(n);
    }
    return true;
}

// Reads until "\r\n\r\n" is seen (the header terminator), leaving any bytes
// read past it in `leftover`. Returns false on EOF/error/oversized headers.
bool readHeadersRaw(int fd, std::string& headerBlock, std::string& leftoverBody,
                     size_t maxHeaderBytes, Deadline deadline) {
    char buf[4096];
    std::string acc;
    for (;;) {
        if (std::chrono::steady_clock::now() >= deadline) return false;
        ssize_t n = ::recv(fd, buf, sizeof(buf), 0);
        if (n <= 0) return false;
        acc.append(buf, static_cast<size_t>(n));
        if (acc.size() > maxHeaderBytes) return false;
        auto pos = acc.find("\r\n\r\n");
        if (pos != std::string::npos) {
            headerBlock = acc.substr(0, pos);
            leftoverBody = acc.substr(pos + 4);
            return true;
        }
    }
}

} // namespace

HttpServer::HttpServer(const std::string& bindAddr, uint16_t port, size_t maxRequestBytes)
    : bindAddr_(bindAddr), port_(port), maxRequestBytes_(maxRequestBytes) {}

HttpServer::~HttpServer() { stop(); }

void HttpServer::setHandler(HttpHandler handler) { handler_ = std::move(handler); }

void HttpServer::run() {
    listenFd_ = ::socket(AF_INET, SOCK_STREAM, 0);
    if (listenFd_ < 0) {
        throw std::runtime_error(std::string("socket() failed: ") + std::strerror(errno));
    }

    int opt = 1;
    ::setsockopt(listenFd_, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port_);
    if (::inet_pton(AF_INET, bindAddr_.c_str(), &addr.sin_addr) != 1) {
        throw std::runtime_error("Invalid bind address: " + bindAddr_);
    }

    if (::bind(listenFd_, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) < 0) {
        throw std::runtime_error(std::string("bind() failed on ") + bindAddr_ + ":" +
                                  std::to_string(port_) + ": " + std::strerror(errno));
    }
    if (::listen(listenFd_, 64) < 0) {
        throw std::runtime_error(std::string("listen() failed: ") + std::strerror(errno));
    }

    running_ = true;
    Logger::instance().info("HttpServer", "listening on " + bindAddr_ + ":" + std::to_string(port_));

    while (running_) {
        sockaddr_in clientAddr{};
        socklen_t clientLen = sizeof(clientAddr);
        int clientFd = ::accept(listenFd_, reinterpret_cast<sockaddr*>(&clientAddr), &clientLen);
        if (clientFd < 0) {
            if (!running_) break;
            continue; // transient accept error; keep serving
        }
        std::lock_guard<std::mutex> lock(workersMutex_);
        const auto now = std::chrono::steady_clock::now();
        if (now >= window_) {
            window_ = now + std::chrono::minutes(1);
            accepted_ = 0;
        }
        if (active_ >= 32 || accepted_ >= 900) {
            static const char busy[] = "HTTP/1.1 429 Too Many Requests\r\n"
                "Cache-Control: private, no-store\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            ::send(clientFd, busy, sizeof(busy) - 1, MSG_DONTWAIT | MSG_NOSIGNAL);
            ::close(clientFd);
            continue;
        }
        ++active_;
        ++accepted_;
        try {
            std::thread([this, clientFd] {
                handleConnection(clientFd);
                std::lock_guard<std::mutex> done(workersMutex_);
                --active_;
                workersDone_.notify_all();
            }).detach();
        } catch (const std::system_error&) {
            --active_;
            ::close(clientFd);
        }
    }
    std::unique_lock<std::mutex> lock(workersMutex_);
    workersDone_.wait(lock, [this] { return active_ == 0; });
}

void HttpServer::stop() {
    if (running_.exchange(false)) {
        if (listenFd_ >= 0) {
            ::shutdown(listenFd_, SHUT_RDWR);
            ::close(listenFd_);
            listenFd_ = -1;
        }
    }
}

void HttpServer::handleConnection(int clientFd) {
    // Guard against a slow-loris style client: bound both header and body reads.
    const timeval timeout{5, 0};
    ::setsockopt(clientFd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    ::setsockopt(clientFd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    const size_t maxHeaderBytes = 32 * 1024;

    std::string headerBlock, leftoverBody;
    HttpResponse response;
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(6);
    bool ok = readHeadersRaw(clientFd, headerBlock, leftoverBody, maxHeaderBytes, deadline);

    HttpRequest req;
    bool parsedOk = false;

    if (ok) {
        std::istringstream hs(headerBlock);
        std::string requestLine;
        std::getline(hs, requestLine);
        requestLine = trim(requestLine);

        std::istringstream rl(requestLine);
        std::string target, version;
        rl >> req.method >> target >> version;

        if (!req.method.empty() && !target.empty()) {
            parseTargetIntoPathAndQuery(target, req.path, req.query);

            std::string headerLine;
            while (std::getline(hs, headerLine)) {
                headerLine = trim(headerLine);
                if (headerLine.empty()) continue;
                auto colon = headerLine.find(':');
                if (colon == std::string::npos) continue;
                std::string name = toLower(trim(headerLine.substr(0, colon)));
                std::string value = trim(headerLine.substr(colon + 1));
                if ((name == "content-length" && req.headers.count(name)) ||
                    name == "transfer-encoding") ok = false;
                req.headers[name] = value;
            }

            size_t contentLength = 0;
            auto clStr = req.header("content-length");
            if (!clStr.empty()) {
                try {
                    if (clStr.find_first_not_of("0123456789") != std::string::npos) ok = false;
                    else contentLength = static_cast<size_t>(std::stoull(clStr));
                } catch (...) { ok = false; }
            }

            if (!ok) {
                parsedOk = false;
            } else if (contentLength > maxRequestBytes_) {
                response = HttpResponse::json(413,
                    R"({"protocol_version":"1.0.0","error":{"code":"payload_too_large","message":"Request body exceeds configured limit."}})");
                parsedOk = false; // still send response below, skip handler
                ok = true;
            } else {
                req.body = leftoverBody;
                if (req.body.size() < contentLength) {
                    size_t remaining = contentLength - req.body.size();
                    ok = readExact(clientFd, req.body, remaining, deadline);
                } else if (req.body.size() > contentLength) {
                    req.body.resize(contentLength);
                }
                parsedOk = ok;
            }
        }
    }

    if (parsedOk && handler_) {
        try {
            response = handler_(req);
        } catch (...) {
            Logger::instance().error("HttpServer", "Unhandled request error");
            response = HttpResponse::json(500,
                R"({"protocol_version":"1.0.0","error":{"code":"internal_error","message":"Unhandled server error."}})");
        }
    } else if (response.body.empty()) {
        response = HttpResponse::json(400,
            R"({"protocol_version":"1.0.0","error":{"code":"invalid_request","message":"Malformed HTTP request."}})");
    }

    std::ostringstream out;
    out << "HTTP/1.1 " << response.status << " OK\r\n"
        << "Content-Type: " << response.contentType << "\r\n"
        << "Content-Length: " << response.body.size() << "\r\n"
        << "Cache-Control: private, no-store\r\n"
        << "X-Content-Type-Options: nosniff\r\n"
        << "Connection: close\r\n"
        << "\r\n"
        << response.body;

    std::string outStr = out.str();
    size_t sent = 0;
    while (sent < outStr.size()) {
        ssize_t n = ::send(clientFd, outStr.data() + sent, outStr.size() - sent, MSG_NOSIGNAL);
        if (n <= 0) break;
        sent += static_cast<size_t>(n);
    }

    ::shutdown(clientFd, SHUT_RDWR);
    ::close(clientFd);
}

} // namespace pcserver
