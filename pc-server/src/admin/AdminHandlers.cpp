#include "AdminHandlers.h"
#include "ServiceController.h"
#include "../util/Logger.h"
#include <nlohmann/json.hpp>
#include <fstream>
#include <sstream>
#include <iomanip>
#include <ctime>
#include <regex>
#include <algorithm>
#include <map>
#include <vector>

namespace pcserver {

using json = nlohmann::json;

namespace {

json errorBody(const std::string& code, const std::string& message) {
    return json{
        {"protocol_version", "1.0.0"},
        {"error", {{"code", code}, {"message", message}}}
    };
}

HttpResponse errorResponse(int status, const std::string& code, const std::string& message) {
    return HttpResponse::json(status, errorBody(code, message).dump());
}

std::string isoTime(std::chrono::system_clock::time_point tp) {
    auto t = std::chrono::system_clock::to_time_t(tp);
    std::tm tmBuf{};
    gmtime_r(&t, &tmBuf);
    std::ostringstream oss;
    oss << std::put_time(&tmBuf, "%Y-%m-%dT%H:%M:%SZ");
    return oss.str();
}

// "***not set***" / "***configured (len=N)***" — never the actual value.
std::string maskSecret(const std::string& value) {
    if (value.empty()) return "***not set***";
    return "***configured (length " + std::to_string(value.size()) + ")***";
}

json jobSummaryJson(const Job& job) {
    long long durationMs = -1;
    if (job.status == JobStatus::Completed || job.status == JobStatus::Failed) {
        durationMs = std::chrono::duration_cast<std::chrono::milliseconds>(
                         job.updatedAt - job.createdAt).count();
    }
    json j = {
        {"job_id", job.id},
        {"owner_id", job.ownerId},
        {"status", jobStatusToString(job.status)},
        {"created_at", isoTime(job.createdAt)},
        {"telegram_source_count", job.telegramSourceCount},
        {"website_source_count", job.websiteSourceCount},
        {"processing_duration_ms", durationMs}, // -1 while still queued/processing
        {"task_count", static_cast<int>(job.resultTasks.size())}
    };
    if (job.status == JobStatus::Failed) {
        j["failure_code"] = job.failureCode;
        j["failure_message"] = job.failureMessage;
    }
    return j;
}

// Basic, best-effort system info from /proc — Linux-only, which matches
// the target deployment (a Linux PC running llama-server). Never throws;
// missing/unreadable /proc entries just leave fields absent.
json systemInfoJson() {
    json j = json::object();

    std::ifstream loadavg("/proc/loadavg");
    if (loadavg.good()) {
        double one, five, fifteen;
        if (loadavg >> one >> five >> fifteen) {
            j["load_avg_1m"] = one;
            j["load_avg_5m"] = five;
            j["load_avg_15m"] = fifteen;
        }
    }

    std::ifstream meminfo("/proc/meminfo");
    if (meminfo.good()) {
        std::string line;
        long totalKb = -1, availableKb = -1;
        while (std::getline(meminfo, line)) {
            long value = 0;
            if (sscanf(line.c_str(), "MemTotal: %ld kB", &value) == 1) totalKb = value;
            if (sscanf(line.c_str(), "MemAvailable: %ld kB", &value) == 1) availableKb = value;
        }
        if (totalKb >= 0) j["mem_total_mb"] = totalKb / 1024;
        if (availableKb >= 0) j["mem_available_mb"] = availableKb / 1024;
    }

    return j;
}

// Parses the level out of a formatted log line ("[...] [LEVEL] [...] ...")
// for filtering; unknown/unparseable lines are treated as Info so they
// still show up by default rather than silently vanishing.
LogLevel lineLevel(const std::string& line) {
    static const std::regex re(R"(^\[[^\]]*\]\s*\[([A-Z]+)\])");
    std::smatch m;
    if (std::regex_search(line, m, re)) {
        return parseLogLevel(m[1]);
    }
    return LogLevel::Info;
}

// Log level round-trips as its string name (e.g. "info"), matching what
// PCSERVER_LOG_LEVEL / putConfig actually expects on write — showing the
// raw enum integer here would mean an admin editing this field via the
// dashboard has no way to know what value to type.
std::string logLevelName(LogLevel level) {
    switch (level) {
        case LogLevel::Debug: return "debug";
        case LogLevel::Info: return "info";
        case LogLevel::Warn: return "warn";
        case LogLevel::Error: return "error";
    }
    return "info";
}

} // namespace

AdminHandlers::AdminHandlers(Config config, std::shared_ptr<Auth> auth,
                              std::shared_ptr<JobManager> jobManager, std::shared_ptr<ILLMClient> llmClient)
    : config_(std::move(config)), auth_(std::move(auth)), jobManager_(std::move(jobManager)),
      llmClient_(std::move(llmClient)) {}

std::optional<HttpResponse> AdminHandlers::checkAdminAuth(const HttpRequest& req) const {
    std::string token = Auth::extractBearerToken(req.header("authorization"));
    if (!auth_->isAdminAuthorized(token)) {
        return errorResponse(401, "unauthorized", "Missing or invalid admin bearer token.");
    }
    return std::nullopt;
}

HttpResponse AdminHandlers::dashboard(const HttpRequest&, const std::map<std::string, std::string>&) const {
    // Deliberately NOT behind checkAdminAuth: this serves only the static
    // HTML/JS shell, which contains no data — it prompts for the admin
    // token client-side and uses it for every /admin/v1/* fetch() call.
    // Serving the shell itself unauthenticated is what lets a plain
    // browser navigation to /admin work at all (there's no way to attach
    // an Authorization header to a top-level page navigation).
    std::ifstream f(config_.adminDashboardPath);
    if (!f.good()) {
        return HttpResponse::json(500,
            errorBody("internal_error", "Admin dashboard file not found at " +
                      config_.adminDashboardPath + " (see PCSERVER_ADMIN_DASHBOARD_PATH).").dump());
    }
    std::ostringstream ss;
    ss << f.rdbuf();
    HttpResponse res;
    res.status = 200;
    res.contentType = "text/html; charset=utf-8";
    res.body = ss.str();
    return res;
}

HttpResponse AdminHandlers::status(const HttpRequest& req, const std::map<std::string, std::string>&) const {
    if (auto unauthorized = checkAdminAuth(req)) return *unauthorized;

    auto counts = jobManager_->getCounts();
    bool llamaReachable = llmClient_ && llmClient_->isAvailable();

    json body = {
        {"protocol_version", "1.0.0"},
        {"pc_server", {{"status", "running"}}}, // trivially true — we're answering
        {"llama_server", {{"reachable", llamaReachable}, {"url", config_.llamaUrl}}},
        {"model_name", config_.modelName},
        {"job_counts", {
            {"queued", counts.queued},
            {"processing", counts.processing},
            {"completed", counts.completed},
            {"failed", counts.failed}
        }},
        {"system", systemInfoJson()}
    };
    return HttpResponse::json(200, body.dump());
}

HttpResponse AdminHandlers::listJobs(const HttpRequest& req, const std::map<std::string, std::string>&) const {
    if (auto unauthorized = checkAdminAuth(req)) return *unauthorized;

    size_t limit = 50;
    auto it = req.query.find("limit");
    if (it != req.query.end()) {
        try { limit = std::max<size_t>(1, std::min<size_t>(500, std::stoul(it->second))); }
        catch (const std::exception&) { /* keep default */ }
    }

    json jobs = json::array();
    for (const auto& job : jobManager_->listRecent(limit)) {
        jobs.push_back(jobSummaryJson(job));
    }
    json body = {{"protocol_version", "1.0.0"}, {"jobs", jobs}};
    return HttpResponse::json(200, body.dump());
}

HttpResponse AdminHandlers::getJob(const HttpRequest& req, const std::map<std::string, std::string>& params) const {
    if (auto unauthorized = checkAdminAuth(req)) return *unauthorized;

    auto it = params.find("id");
    if (it == params.end()) return errorResponse(400, "invalid_request", "Missing job id.");

    // Admin lookup is deliberately NOT owner-filtered (unlike the mobile
    // API) — the whole point is the operator can see every user's jobs at
    // a high level. getJob (not getJobForOwner) is correct here.
    auto job = jobManager_->getJob(it->second);
    if (!job) return errorResponse(404, "not_found", "No job with that id.");

    json summary = jobSummaryJson(*job);
    // High-level task info only — subject/title/deadline/priority/status/
    // confidence, which are the LLM's already-summarized output, never the
    // raw sources array (chat/message/website identifiers), per "Do not
    // expose or display private source content unnecessarily."
    json tasks = json::array();
    for (const auto& t : job->resultTasks) {
        tasks.push_back({
            {"subject", t.subject.has_value() ? json(*t.subject) : json(nullptr)},
            {"title", t.title},
            {"deadline", t.deadline.has_value() ? json(*t.deadline) : json(nullptr)},
            {"priority", t.priority.has_value() ? json(*t.priority) : json(nullptr)},
            {"status", t.status.has_value() ? json(*t.status) : json(nullptr)},
            {"confidence", t.confidence},
            {"source_count", static_cast<int>(t.sources.size())}
        });
    }
    summary["tasks"] = tasks;
    summary["protocol_version"] = "1.0.0";
    return HttpResponse::json(200, summary.dump());
}

HttpResponse AdminHandlers::controlService(const HttpRequest& req,
                                            const std::map<std::string, std::string>& params) const {
    if (auto unauthorized = checkAdminAuth(req)) return *unauthorized;

    auto nameIt = params.find("name");
    auto actionIt = params.find("action");
    if (nameIt == params.end() || actionIt == params.end()) {
        return errorResponse(400, "invalid_request", "Missing service name or action.");
    }
    if (!ServiceController::isAllowed(nameIt->second, actionIt->second)) {
        return errorResponse(400, "invalid_request",
                              "Unknown service or action (allowed services: pc_server, llama-server; "
                              "allowed actions: start, stop, restart, status).");
    }

    auto result = ServiceController::controlService(nameIt->second, actionIt->second);
    if (!result.ok) {
        // Use the same {error: {code, message}} envelope as every other
        // endpoint (errorResponse/errorBody) — this previously used an
        // ad-hoc flat "error_message" key instead, which the dashboard's
        // generic error handling (and any future API client following the
        // documented error.schema.json contract) never looks for, so
        // failures surfaced only as a bare "HTTP 502" with no explanation.
        json body = errorBody("service_control_failed",
                               result.errorMessage.empty()
                                   ? ("systemctl exited with code " + std::to_string(result.exitCode))
                                   : result.errorMessage);
        body["error"]["details"] = {
            {"exit_code", result.exitCode},
            {"output", result.output}
        };
        return HttpResponse::json(502, body.dump());
    }
    json body = {
        {"protocol_version", "1.0.0"},
        {"ok", true},
        {"exit_code", result.exitCode},
        {"output", result.output}
    };
    return HttpResponse::json(200, body.dump());
}

HttpResponse AdminHandlers::getConfig(const HttpRequest& req, const std::map<std::string, std::string>&) const {
    if (auto unauthorized = checkAdminAuth(req)) return *unauthorized;

    json body = {
        {"protocol_version", "1.0.0"},
        {"config", {
            {"model_path", config_.modelPath},
            {"model_name", config_.modelName},
            {"llama_url", config_.llamaUrl},
            {"llama_connect_timeout_ms", config_.llamaConnectTimeoutMs},
            {"llama_timeout_ms", config_.llamaTimeoutMs},
            {"listen_addr", config_.listenAddr},
            {"listen_port", config_.listenPort},
            {"max_output_tokens", config_.maxOutputTokens},
            {"max_request_bytes", config_.maxRequestBytes},
            {"max_queued_jobs", config_.maxQueuedJobs},
            {"worker_threads", config_.workerThreads},
            {"log_level", logLevelName(config_.logLevel)},
            {"auth_token", maskSecret(config_.authToken)},
            {"admin_token", maskSecret(config_.adminToken)}
        }},
        {"note", "Editing here writes config/server.env; changes take effect on next restart "
                 "(no hot-reload). Use the service controls to restart after editing."}
    };
    return HttpResponse::json(200, body.dump());
}

HttpResponse AdminHandlers::putConfig(const HttpRequest& req, const std::map<std::string, std::string>&) const {
    if (auto unauthorized = checkAdminAuth(req)) return *unauthorized;

    json update;
    try {
        update = json::parse(req.body);
    } catch (const std::exception& e) {
        return errorResponse(400, "invalid_request", std::string("Body is not valid JSON: ") + e.what());
    }
    if (!update.is_object()) {
        return errorResponse(400, "invalid_request", "Body must be a JSON object.");
    }

    // Deliberately NOT editable here: auth_token/admin_token (secrets —
    // never set via a JSON PUT to this endpoint), listen_addr/admin
    // ports (structural, higher blast radius if fat-fingered remotely).
    static const std::map<std::string, std::string> kEditableToEnvKey = {
        {"model_path", "PCSERVER_MODEL_PATH"},
        {"model_name", "PCSERVER_MODEL_NAME"},
        {"llama_url", "PCSERVER_LLAMA_URL"},
        {"llama_connect_timeout_ms", "PCSERVER_LLAMA_CONNECT_TIMEOUT_MS"},
        {"llama_timeout_ms", "PCSERVER_LLAMA_TIMEOUT_MS"},
        {"listen_port", "PCSERVER_LISTEN_PORT"},
        {"max_output_tokens", "PCSERVER_MAX_OUTPUT_TOKENS"},
        {"max_request_bytes", "PCSERVER_MAX_REQUEST_BYTES"},
        {"log_level", "PCSERVER_LOG_LEVEL"},
    };

    std::ifstream in(config_.serverEnvPath);
    if (!in.good()) {
        return errorResponse(500, "internal_error",
                              "Could not open " + config_.serverEnvPath + " for editing.");
    }
    std::vector<std::string> lines;
    std::string line;
    while (std::getline(in, line)) lines.push_back(line);
    in.close();

    std::vector<std::string> applied;
    std::vector<std::string> rejected;

    for (auto it = update.begin(); it != update.end(); ++it) {
        auto envIt = kEditableToEnvKey.find(it.key());
        if (envIt == kEditableToEnvKey.end()) {
            rejected.push_back(it.key());
            continue;
        }
        std::string valueStr;
        if (it.value().is_string()) valueStr = it.value().get<std::string>();
        else valueStr = it.value().dump(); // numbers etc. dump to their plain text form

        std::string prefix = envIt->second + "=";
        bool found = false;
        for (auto& l : lines) {
            if (l.compare(0, prefix.size(), prefix) == 0) {
                l = prefix + valueStr;
                found = true;
                break;
            }
        }
        if (!found) lines.push_back(prefix + valueStr);
        applied.push_back(it.key());
    }

    if (!applied.empty()) {
        std::ofstream out(config_.serverEnvPath, std::ios::trunc);
        for (const auto& l : lines) out << l << "\n";
    }

    json body = {
        {"protocol_version", "1.0.0"},
        {"applied", applied},
        {"rejected", rejected},
        {"note", "Restart pc_server (see service controls) for these changes to take effect."}
    };
    return HttpResponse::json(200, body.dump());
}

HttpResponse AdminHandlers::getLogs(const HttpRequest& req, const std::map<std::string, std::string>&) const {
    if (auto unauthorized = checkAdminAuth(req)) return *unauthorized;

    size_t tail = 200;
    auto tailIt = req.query.find("tail");
    if (tailIt != req.query.end()) {
        try { tail = std::max<size_t>(1, std::min<size_t>(1000, std::stoul(tailIt->second))); }
        catch (const std::exception&) { /* keep default */ }
    }

    LogLevel minLevel = LogLevel::Info; // default view: never dumps debug-level raw content
    auto levelIt = req.query.find("level");
    if (levelIt != req.query.end()) minLevel = parseLogLevel(levelIt->second);

    auto raw = Logger::instance().recentLines(tail * 4); // over-fetch, then filter by level
    json lines = json::array();
    for (const auto& l : raw) {
        if (lineLevel(l) >= minLevel) lines.push_back(l);
    }
    // Trim back down to the requested tail count after filtering.
    if (lines.size() > tail) {
        json trimmed = json::array();
        for (size_t i = lines.size() - tail; i < lines.size(); ++i) trimmed.push_back(lines[i]);
        lines = trimmed;
    }

    json body = {{"protocol_version", "1.0.0"}, {"lines", lines}};
    return HttpResponse::json(200, body.dump());
}

} // namespace pcserver
