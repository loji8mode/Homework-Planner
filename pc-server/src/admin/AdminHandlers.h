#pragma once
#include "../api/HttpServer.h"
#include "../config/Config.h"
#include "../auth/Auth.h"
#include "../jobs/JobManager.h"
#include "../llm/ILLMClient.h"
#include <memory>

namespace pcserver {

// Implements /admin/v1/* and serves the static dashboard page at /admin.
// Deliberately separate from ApiHandlers (the mobile-facing API): admin
// endpoints use a different credential (Auth::isAdminAuthorized, a single
// shared secret — see Auth.h) and can see/do things no mobile client
// should ever be able to (cross-user job listing, service control, config
// editing). Registered onto its own Router, served by its own HttpServer
// instance bound to a separate, localhost-only port by default — see
// main.cpp and docs/ARCHITECTURE.md "Admin GUI".
class AdminHandlers {
public:
    AdminHandlers(Config config, std::shared_ptr<Auth> auth, std::shared_ptr<JobManager> jobManager,
                  std::shared_ptr<ILLMClient> llmClient);

    HttpResponse dashboard(const HttpRequest& req, const std::map<std::string, std::string>& params) const;
    HttpResponse status(const HttpRequest& req, const std::map<std::string, std::string>& params) const;
    HttpResponse listJobs(const HttpRequest& req, const std::map<std::string, std::string>& params) const;
    HttpResponse getJob(const HttpRequest& req, const std::map<std::string, std::string>& params) const;
    HttpResponse controlService(const HttpRequest& req, const std::map<std::string, std::string>& params) const;
    HttpResponse getConfig(const HttpRequest& req, const std::map<std::string, std::string>& params) const;
    HttpResponse putConfig(const HttpRequest& req, const std::map<std::string, std::string>& params) const;
    HttpResponse getLogs(const HttpRequest& req, const std::map<std::string, std::string>& params) const;

private:
    std::optional<HttpResponse> checkAdminAuth(const HttpRequest& req) const;

    Config config_;
    std::shared_ptr<Auth> auth_;
    std::shared_ptr<JobManager> jobManager_;
    std::shared_ptr<ILLMClient> llmClient_;
};

} // namespace pcserver
