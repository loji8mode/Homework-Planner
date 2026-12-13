#include "testing.h"
#include "../src/api/HttpServer.h"
#include "../src/api/Handlers.h"
#include "../src/api/Router.h"
#include "../src/llm/HttpClient.h"
#include <thread>
#include <chrono>

using namespace pcserver;

namespace {

// Runs `server` on its own thread and blocks until it is actually accepting
// connections (bounded retry loop) rather than a fixed sleep, so this isn't
// flaky under load.
void runInBackground(HttpServer& server, std::thread& thread, const std::string& healthUrl) {
    thread = std::thread([&server] { server.run(); });
    for (int i = 0; i < 50; ++i) {
        auto res = HttpClient::getJson(healthUrl, 200, 200);
        if (res.ok) return;
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
}

} // namespace

TEST_CASE("Qwen endpoint rejects Telegram and Telegram-derived page requests before enqueue") {
    Config config;
    config.authToken = "fixture-only-token";
    config.devicesFile.clear();
    auto auth = std::make_shared<Auth>(Auth::load(config));
    // No job manager: reaching submit would fail the regression test.
    ApiHandlers handlers(config, auth, nullptr);
    HttpRequest req;
    req.headers["authorization"] = "Bearer fixture-only-token";
    for (const auto* data : {
        R"("telegram_messages":[{"chat_id":"c1","message_id":"1","text":"fictional"}])",
        R"("website_pages":[{"website_id":"telegram:example","content":"fictional"}])",
        R"("website_pages":[{"website_id":"telegram_file","content":"fictional"}])",
        R"("website_pages":[{"website_id":"w1","page_url":"https://t.me/fictional","content":"fictional"}])",
    }) {
        req.body = std::string(R"({"current_datetime":"2026-11-10T12:00:00","timezone":"Europe/Kyiv",)") +
                   data + "}";
        const auto result = handlers.createJob(req, {});
        REQUIRE_EQ(result.status, 400);
        REQUIRE(result.body.find("source_not_allowed") != std::string::npos);
    }
}

TEST_CASE("health endpoint responds 200 over a real loopback connection") {
    Router router;
    router.add("GET", "/api/v1/health", [](const HttpRequest&, const std::map<std::string, std::string>&) {
        return HttpResponse::json(200, R"({"status":"ok"})");
    });

    HttpServer server("127.0.0.1", 18181, 1024 * 1024);
    server.setHandler([&router](const HttpRequest& req) { return router.dispatch(req); });

    std::thread t;
    runInBackground(server, t, "http://127.0.0.1:18181/api/v1/health");

    auto res = HttpClient::getJson("http://127.0.0.1:18181/api/v1/health", 2000, 2000);
    REQUIRE(res.ok);
    REQUIRE_EQ(res.status, 200);

    server.stop();
    t.join();
}

TEST_CASE("path param extraction works over a real request") {
    Router router;
    router.add("GET", "/api/v1/jobs/{id}", [](const HttpRequest&, const std::map<std::string, std::string>& p) {
        auto it = p.find("id");
        std::string id = it == p.end() ? "" : it->second;
        return HttpResponse::json(200, "{\"job_id\":\"" + id + "\"}");
    });
    router.add("GET", "/api/v1/health", [](const HttpRequest&, const std::map<std::string, std::string>&) {
        return HttpResponse::json(200, "{}");
    });

    HttpServer server("127.0.0.1", 18182, 1024 * 1024);
    server.setHandler([&router](const HttpRequest& req) { return router.dispatch(req); });

    std::thread t;
    runInBackground(server, t, "http://127.0.0.1:18182/api/v1/health");

    auto res = HttpClient::getJson("http://127.0.0.1:18182/api/v1/jobs/abc-123", 2000, 2000);
    REQUIRE(res.ok);
    REQUIRE_EQ(res.status, 200);
    REQUIRE(res.body.find("abc-123") != std::string::npos);

    server.stop();
    t.join();
}

TEST_CASE("unknown path returns 404") {
    Router router;
    router.add("GET", "/api/v1/health", [](const HttpRequest&, const std::map<std::string, std::string>&) {
        return HttpResponse::json(200, "{}");
    });

    HttpServer server("127.0.0.1", 18183, 1024 * 1024);
    server.setHandler([&router](const HttpRequest& req) { return router.dispatch(req); });

    std::thread t;
    runInBackground(server, t, "http://127.0.0.1:18183/api/v1/health");

    auto res = HttpClient::getJson("http://127.0.0.1:18183/nope", 2000, 2000);
    REQUIRE(res.ok);
    REQUIRE_EQ(res.status, 404);

    server.stop();
    t.join();
}

TEST_CASE("oversized request body is rejected with 413 instead of buffering it all") {
    Router router;
    router.add("POST", "/api/v1/jobs", [](const HttpRequest&, const std::map<std::string, std::string>&) {
        return HttpResponse::json(202, "{}");
    });
    router.add("GET", "/api/v1/health", [](const HttpRequest&, const std::map<std::string, std::string>&) {
        return HttpResponse::json(200, "{}");
    });

    HttpServer server("127.0.0.1", 18184, /*maxRequestBytes=*/16);
    server.setHandler([&router](const HttpRequest& req) { return router.dispatch(req); });

    std::thread t;
    runInBackground(server, t, "http://127.0.0.1:18184/api/v1/health");

    std::string bigBody(1000, 'x');
    auto res = HttpClient::postJson("http://127.0.0.1:18184/api/v1/jobs", bigBody, 2000, 2000);
    REQUIRE(res.ok);
    REQUIRE_EQ(res.status, 413);

    server.stop();
    t.join();
}

TEST_CASE("connect timeout bounds connection time to an unreachable host, "
          "rather than hanging for the OS's own (much longer) TCP retry timeout") {
    // 192.0.2.0/24 is reserved for documentation (RFC 5737) and never
    // routable — connecting to it should either fail fast (network
    // unreachable) or, on a network that silently drops packets, hang
    // until our own connect timeout fires. Either way this must return
    // well within a couple of seconds, not the OS default (often tens of
    // seconds to minutes) — that's the whole point of the fix in
    // HttpClient's connectWithTimeout.
    auto start = std::chrono::steady_clock::now();
    auto res = HttpClient::getJson("http://192.0.2.1:9", /*connectTimeoutMs=*/300, /*readTimeoutMs=*/300);
    auto elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(
                         std::chrono::steady_clock::now() - start).count();

    REQUIRE(!res.ok); // must fail — this host is never reachable
    REQUIRE(elapsedMs < 3000); // bounded, not an OS-default multi-minute hang
}

TEST_CASE("health separates PC availability from the actual model readiness") {
    class ModelProbe final : public ILLMClient {
    public:
        explicit ModelProbe(bool ready) : ready_(ready) {}
        LlmCompletionResult complete(const LlmCompletionRequest&) const override { return {}; }
        bool isAvailable() const override {
            ++calls;
            return ready_;
        }
        mutable int calls = 0;
    private:
        bool ready_;
    };

    for (const bool ready : {false, true}) {
        Config config;
        auto model = std::make_shared<ModelProbe>(ready);
        ApiHandlers handlers(config, nullptr, nullptr, model);
        for (int count = 0; count < 2; ++count) {
            const auto response = handlers.health({}, {});
            REQUIRE_EQ(response.status, 200);
            const auto expected = ready ? "\"llama_reachable\":true" : "\"llama_reachable\":false";
            REQUIRE(response.body.find(expected) != std::string::npos);
        }
        REQUIRE_EQ(model->calls, 1);
    }
}
