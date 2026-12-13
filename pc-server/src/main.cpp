#include "config/Config.h"
#include "util/Logger.h"
#include "auth/Auth.h"
#include "api/HttpServer.h"
#include "api/Router.h"
#include "api/Handlers.h"
#include "jobs/JobManager.h"
#include "llm/LlamaServerClient.h"
#include "admin/AdminHandlers.h"

#include <algorithm>
#include <csignal>
#include <fstream>
#include <sstream>
#include <iostream>
#include <memory>
#include <thread>

namespace {

std::unique_ptr<pcserver::HttpServer> g_server;
std::unique_ptr<pcserver::HttpServer> g_adminServer;
std::shared_ptr<pcserver::JobManager> g_jobManager;

void handleSignal(int) {
    // Async-signal-safety note: stop() only flips an atomic and closes a
    // socket / joins threads triggered from the main thread's next check;
    // this matches the common "self-pipe"-free simplification used by many
    // small servers. Acceptable here because the process exits right after.
    if (g_server) g_server->stop();
    if (g_adminServer) g_adminServer->stop();
}

std::string readFileOrThrow(const std::string& path) {
    std::ifstream f(path);
    if (!f.good()) {
        throw std::runtime_error("Could not open required file: " + path);
    }
    std::ostringstream ss;
    ss << f.rdbuf();
    return ss.str();
}

} // namespace

int main() {
    using namespace pcserver;

    Config config;
    try {
        config = Config::loadFromEnv();
    } catch (const std::exception& e) {
        std::cerr << "Configuration error: " << e.what() << std::endl;
        return 1;
    }

    Logger::instance().configure(config.logLevel, config.logFile);
    for (const auto& w : config.validate()) {
        Logger::instance().warn("main", w);
    }

    std::string llmOutputSchemaJson;
    try {
        llmOutputSchemaJson = readFileOrThrow(config.schemasDir + "/llm_output.schema.json");
    } catch (const std::exception& e) {
        Logger::instance().error("main", std::string("Failed to load schema: ") + e.what());
        return 1;
    }

    std::shared_ptr<Auth> auth;
    try {
        auth = std::make_shared<Auth>(Auth::load(config));
    } catch (const std::exception& e) {
        Logger::instance().error("main", std::string("Failed to load auth config: ") + e.what());
        return 1;
    }

    if (config.publicApi && (config.listenAddr != "127.0.0.1" ||
                             config.installationsFile.empty() || config.privateEnrollment ||
                             !config.adminToken.empty())) {
        Logger::instance().error("main", "Public API mode requires loopback, an installation database and no private enrollment or admin listener.");
        return 1;
    }

    if (config.publicApi) {
        config.maxRequestBytes = std::min<size_t>(96 * 1024, config.maxRequestBytes);
        config.maxOutputTokens = std::min(2048, config.maxOutputTokens);
    }

    if (!config.publicApi && !auth->hasAnyCredential() && config.installationsFile.empty()) {
        Logger::instance().error("main",
            "No auth credential configured: PCSERVER_AUTH_TOKEN is empty and no non-revoked "
            "device token was found. Refusing to start an API that would reject every request. "
            "Run ./scripts/run.sh (it generates config/server.env with a random token "
            "automatically), or set PCSERVER_AUTH_TOKEN yourself in config/server.env.");
        return 1;
    }

    auto llmClient = std::make_shared<LlamaServerClient>(config.llamaUrl, config.llamaConnectTimeoutMs,
                                                          config.llamaTimeoutMs, config.llamaModel, config.llamaApiKey);

    if (!llmClient->isAvailable()) {
        Logger::instance().warn("main", "llama-server not reachable at startup (" + config.llamaUrl +
                                 ") — jobs will fail with llm_unavailable until it comes up. "
                                 "pc_server will keep running and re-check on each job.");
    } else {
        Logger::instance().info("main", "llama-server reachable at " + config.llamaUrl);
    }

    g_jobManager = std::make_shared<JobManager>(config, llmClient, llmOutputSchemaJson);
    g_jobManager->start();

    ApiHandlers handlers(config, auth, g_jobManager, llmClient);

    Router router;
    router.add("GET", "/api/v1/health",
        [&](const HttpRequest& req, const std::map<std::string, std::string>& p) { return handlers.health(req, p); });
    router.add("GET", "/api/v1/service",
        [&](const HttpRequest& req, const auto&) { return handlers.serviceHealth(req); });
    router.add("POST", "/api/v1/installations/credential",
        [&](const HttpRequest& req, const auto&) { return handlers.installationCredential(req); });
    if (!config.publicApi) {
        router.add("POST", "/api/v1/telegram/jobs",
            [&](const HttpRequest& req, const auto&) { return handlers.submitTelegram(req); });
        router.add("GET", "/api/v1/telegram/jobs/{id}",
            [&](const HttpRequest& req, const auto& p) { return handlers.getTelegram(req, p.at("id")); });
        router.add("POST", "/api/v1/telegram/proposals",
            [&](const HttpRequest& req, const auto& p) { return handlers.telegramProposals(req, p); });
    }
    router.add("POST", "/api/v1/jobs",
        [&](const HttpRequest& req, const auto& p) { return handlers.createJob(req, p); });
    router.add("GET", "/api/v1/jobs/{id}",
        [&](const HttpRequest& req, const std::map<std::string, std::string>& p) { return handlers.getJobStatus(req, p); });
    router.add("GET", "/api/v1/jobs/{id}/result",
        [&](const HttpRequest& req, const std::map<std::string, std::string>& p) { return handlers.getJobResult(req, p); });

    g_server = std::make_unique<HttpServer>(config.listenAddr, config.listenPort, config.maxRequestBytes);
    g_server->setHandler([&router](const HttpRequest& req) { return router.dispatch(req); });

    // Admin GUI/API is opt-in: only starts if PCSERVER_ADMIN_TOKEN is set.
    // Runs as a second HttpServer instance on its own thread, on a
    // separate port from the mobile-facing API (default 127.0.0.1:8090) —
    // see docs/ARCHITECTURE.md "Admin GUI" for why it's a second server
    // rather than routes bolted onto the same one.
    std::unique_ptr<AdminHandlers> adminHandlers;
    std::unique_ptr<Router> adminRouter;
    std::thread adminThread;

    if (!config.adminToken.empty()) {
        adminHandlers = std::make_unique<AdminHandlers>(config, auth, g_jobManager, llmClient);
        adminRouter = std::make_unique<Router>();
        adminRouter->add("GET", "/admin",
            [&](const HttpRequest& req, const std::map<std::string, std::string>& p) { return adminHandlers->dashboard(req, p); });
        adminRouter->add("GET", "/admin/v1/status",
            [&](const HttpRequest& req, const std::map<std::string, std::string>& p) { return adminHandlers->status(req, p); });
        adminRouter->add("GET", "/admin/v1/jobs",
            [&](const HttpRequest& req, const std::map<std::string, std::string>& p) { return adminHandlers->listJobs(req, p); });
        adminRouter->add("GET", "/admin/v1/jobs/{id}",
            [&](const HttpRequest& req, const std::map<std::string, std::string>& p) { return adminHandlers->getJob(req, p); });
        adminRouter->add("POST", "/admin/v1/services/{name}/{action}",
            [&](const HttpRequest& req, const std::map<std::string, std::string>& p) { return adminHandlers->controlService(req, p); });
        adminRouter->add("GET", "/admin/v1/config",
            [&](const HttpRequest& req, const std::map<std::string, std::string>& p) { return adminHandlers->getConfig(req, p); });
        adminRouter->add("PUT", "/admin/v1/config",
            [&](const HttpRequest& req, const std::map<std::string, std::string>& p) { return adminHandlers->putConfig(req, p); });
        adminRouter->add("GET", "/admin/v1/logs",
            [&](const HttpRequest& req, const std::map<std::string, std::string>& p) { return adminHandlers->getLogs(req, p); });

        g_adminServer = std::make_unique<HttpServer>(config.adminListenAddr, config.adminListenPort,
                                                       1 * 1024 * 1024);
        g_adminServer->setHandler([&adminRouter](const HttpRequest& req) { return adminRouter->dispatch(req); });

        adminThread = std::thread([&] {
            try {
                g_adminServer->run();
            } catch (const std::exception& e) {
                Logger::instance().error("main", std::string("Admin server error: ") + e.what());
            }
        });
        Logger::instance().info("main", "admin GUI enabled at http://" + config.adminListenAddr + ":" +
                                 std::to_string(config.adminListenPort) + "/admin");
    } else {
        Logger::instance().info("main", "admin GUI disabled (PCSERVER_ADMIN_TOKEN not set)");
    }

    std::signal(SIGINT, handleSignal);
    std::signal(SIGTERM, handleSignal);

    Logger::instance().info("main", "pc_server starting up (model=" + config.modelName +
                             ", llama_url=" + config.llamaUrl + ")");

    try {
        g_server->run(); // blocks until stop() is called
    } catch (const std::exception& e) {
        Logger::instance().error("main", std::string("Fatal server error: ") + e.what());
        if (g_adminServer) g_adminServer->stop();
        if (adminThread.joinable()) adminThread.join();
        g_jobManager->stop();
        return 1;
    }

    if (g_adminServer) g_adminServer->stop();
    if (adminThread.joinable()) adminThread.join();
    g_jobManager->stop();
    Logger::instance().info("main", "pc_server shut down cleanly");
    return 0;
}
