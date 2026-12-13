#pragma once
#include <string>
#include <map>
#include <optional>

namespace pcserver {

struct HttpClientResult {
    bool ok = false;             // false = connection/timeout/transport error
    bool timedOut = false;
    int status = 0;
    std::string body;
    std::string errorMessage;    // set when ok == false
};

// Minimal blocking HTTP/1.1 client, used only to talk to llama-server on
// localhost (see docs/DEFERRED.md for why this is hand-written instead of
// depending on libcurl). Supports plain HTTP only — llama-server is never
// exposed over TLS in this deployment (it's localhost-only).
//
// Two separate timeouts, deliberately not one:
//   - connectTimeoutMs bounds TCP connection establishment only (DNS +
///    handshake). Implemented with a non-blocking connect() + poll(),
//     since SO_RCVTIMEO/SO_SNDTIMEO do not reliably bound connect() itself
//     on Linux — without this, an unreachable host (as opposed to a slow
//     one) could hang for the OS's own TCP connect timeout (often minutes),
//     ignoring whatever timeout the caller configured.
//   - readTimeoutMs is the per-recv()-call idle timeout used once
//     connected — see LlamaServerClient.h "Timeout semantics" for why this
//     is an idle timeout, not a total-request-duration cap.
class HttpClient {
public:
    // url must be a full http:// URL, e.g. "http://127.0.0.1:8081/v1/chat/completions"
    static HttpClientResult postJson(const std::string& url, const std::string& jsonBody,
                                      int connectTimeoutMs, int readTimeoutMs, const std::string& bearer = {});

    static HttpClientResult getJson(const std::string& url, int connectTimeoutMs, int readTimeoutMs, const std::string& bearer = {});

private:
    static HttpClientResult request(const std::string& method, const std::string& url,
                                     const std::string& body, int connectTimeoutMs, int readTimeoutMs, const std::string& bearer = {});
};

// Decodes an HTTP "Transfer-Encoding: chunked" body into its concatenated
// payload. Returns std::nullopt if the input is not validly chunk-framed
// (missing/malformed size lines, no terminating 0-size chunk, etc.).
// Exposed (not static) so it can be unit-tested directly — see
// tests/test_http_client.cpp — without needing a live streaming server.
std::optional<std::string> dechunkHttpBody(const std::string& body);

} // namespace pcserver
