#pragma once
#include <string>
#include <map>
#include <functional>
#include <atomic>
#include <thread>
#include <mutex>
#include <condition_variable>
#include <chrono>
#include <vector>
#include <cstdint>
#include <stdexcept>

namespace pcserver {

struct HttpRequest {
    std::string method;
    std::string path;              // path without query string
    std::map<std::string, std::string> query;
    std::map<std::string, std::string> headers; // lower-cased keys
    std::string body;

    std::string header(const std::string& lowerName) const {
        auto it = headers.find(lowerName);
        return it == headers.end() ? std::string() : it->second;
    }
};

struct HttpResponse {
    int status = 200;
    std::string contentType = "application/json";
    std::string body;

    static HttpResponse json(int status, const std::string& jsonBody) {
        HttpResponse r;
        r.status = status;
        r.contentType = "application/json";
        r.body = jsonBody;
        return r;
    }
};

using HttpHandler = std::function<HttpResponse(const HttpRequest&)>;

// A deliberately small, blocking, thread-per-connection HTTP/1.1 server.
//
// Scope, by design (see docs/DEFERRED.md):
//   - Only Content-Length-delimited request/response bodies (no chunked
//     transfer-encoding).
//   - Always responds with "Connection: close" (no keep-alive).
//   - No TLS — this process is expected to sit behind a TLS-terminating
//     tunnel (e.g. Cloudflare Tunnel) or only be reachable on localhost.
// This is sufficient for a small JSON job API and keeps the dependency
// footprint at zero beyond the C++ standard library and POSIX sockets.
class HttpServer {
public:
    HttpServer(const std::string& bindAddr, uint16_t port, size_t maxRequestBytes);
    ~HttpServer();

    // handler receives the parsed request and must return a response.
    // It is called on a per-connection worker thread — handlers must be
    // thread-safe.
    void setHandler(HttpHandler handler);

    // Starts accepting connections. Blocks the calling thread until stop()
    // is called from another thread (e.g. a signal handler).
    void run();

    void stop();

private:
    void handleConnection(int clientFd);

    std::string bindAddr_;
    uint16_t port_;
    size_t maxRequestBytes_;
    int listenFd_ = -1;
    std::atomic<bool> running_{false};
    HttpHandler handler_;
    std::mutex workersMutex_;
    std::condition_variable workersDone_;
    unsigned active_ = 0;
    unsigned accepted_ = 0;
    std::chrono::steady_clock::time_point window_{};

};

} // namespace pcserver
