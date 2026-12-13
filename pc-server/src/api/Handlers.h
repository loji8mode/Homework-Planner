#pragma once
#include "HttpServer.h"
#include "../config/Config.h"
#include "../auth/Auth.h"
#include "../auth/Installations.h"
#include "../jobs/EphemeralJobs.h"
#include "../processing/RequestValidator.h"
#include "../jobs/JobManager.h"
#include <chrono>
#include <memory>
#include <mutex>
#include <optional>
#include <variant>

namespace pcserver {

// Implements /api/v1/health, /api/v1/jobs, /api/v1/jobs/{id},
// /api/v1/jobs/{id}/result. Registered onto a Router by main.cpp.
class ApiHandlers {
public:
    ApiHandlers(Config config, std::shared_ptr<Auth> auth, std::shared_ptr<JobManager> jobManager,
                std::shared_ptr<const ILLMClient> model = nullptr);

    HttpResponse installationCredential(const HttpRequest& req) const;
    HttpResponse submitTelegram(const HttpRequest& req) const;
    HttpResponse getTelegram(const HttpRequest& req, const std::string& id) const;
    HttpResponse serviceHealth(const HttpRequest& req) const;
    HttpResponse health(const HttpRequest& req, const std::map<std::string, std::string>& params) const;
    HttpResponse telegramProposals(const HttpRequest& req, const std::map<std::string, std::string>& params) const;
    HttpResponse createJob(const HttpRequest& req, const std::map<std::string, std::string>& params) const;
    HttpResponse getJobStatus(const HttpRequest& req, const std::map<std::string, std::string>& params) const;
    HttpResponse getJobResult(const HttpRequest& req, const std::map<std::string, std::string>& params) const;

private:
    // Returns the caller's authenticated identity, or the 401 response to
    // send if the request has no valid credential. Every handler that
    // touches job data must use this identity with
    // JobManager::getJobForOwner — never JobManager::getJob directly.
    std::variant<std::string, HttpResponse> authenticate(const HttpRequest& req) const;

    HttpResponse telegramWork(const std::string& body, const std::string* owner = nullptr) const;
    Config config_;
    std::shared_ptr<Auth> auth_;
    std::shared_ptr<JobManager> jobManager_;
    RequestValidator validator_;
    std::shared_ptr<const ILLMClient> model_;
    mutable std::mutex healthMutex_;
    mutable std::chrono::steady_clock::time_point checkedUntil_{};
    mutable bool modelReady_ = false;
    bool modelReady() const;
    struct RequestWindow {
        std::chrono::steady_clock::time_point until{};
        unsigned requests = 0;
    };
    mutable std::mutex publicRateMutex_;
    mutable std::unordered_map<std::string, RequestWindow> publicRates_;
    mutable Installations installations_;
    mutable std::mutex telegramInferenceMutex_;
    mutable EphemeralJobs telegramJobs_;
};

} // namespace pcserver
