#include "Config.h"
#include <cstdlib>
#include <stdexcept>

namespace pcserver {

namespace {

std::string getEnvOr(const char* name, const std::string& fallback) {
    const char* v = std::getenv(name);
    return v ? std::string(v) : fallback;
}

int getEnvIntOr(const char* name, int fallback) {
    const char* v = std::getenv(name);
    if (!v || std::string(v).empty()) return fallback;
    try {
        return std::stoi(v);
    } catch (const std::exception&) {
        throw std::runtime_error(std::string("Invalid integer for ") + name + ": " + v);
    }
}

size_t getEnvSizeOr(const char* name, size_t fallback) {
    const char* v = std::getenv(name);
    if (!v || std::string(v).empty()) return fallback;
    try {
        long long parsed = std::stoll(v);
        if (parsed < 0) throw std::runtime_error("negative");
        return static_cast<size_t>(parsed);
    } catch (const std::exception&) {
        throw std::runtime_error(std::string("Invalid size for ") + name + ": " + v);
    }
}

} // namespace

Config Config::loadFromEnv() {
    Config c;

    c.listenAddr = getEnvOr("PCSERVER_LISTEN_ADDR", c.listenAddr);
    c.listenPort = static_cast<uint16_t>(getEnvIntOr("PCSERVER_LISTEN_PORT", c.listenPort));
    c.installationsFile = getEnvOr("PCSERVER_INSTALLATIONS_FILE", "");
    c.privateEnrollment = getEnvOr("PCSERVER_PRIVATE_ENROLLMENT", "") == "1";
    c.publicApi = getEnvOr("PCSERVER_PUBLIC_API", "") == "1";
    c.authToken = getEnvOr("PCSERVER_AUTH_TOKEN", "");
    c.devicesFile = getEnvOr("PCSERVER_DEVICES_FILE", c.devicesFile);

    c.adminToken = getEnvOr("PCSERVER_ADMIN_TOKEN", "");
    c.adminListenAddr = getEnvOr("PCSERVER_ADMIN_LISTEN_ADDR", c.adminListenAddr);
    c.adminListenPort = static_cast<uint16_t>(getEnvIntOr("PCSERVER_ADMIN_LISTEN_PORT", c.adminListenPort));
    c.adminDashboardPath = getEnvOr("PCSERVER_ADMIN_DASHBOARD_PATH", c.adminDashboardPath);

    c.llamaUrl = getEnvOr("PCSERVER_LLAMA_URL", c.llamaUrl);
    c.llamaApiKey = getEnvOr("PCSERVER_LLAMA_API_KEY", "");
    c.llamaModel = getEnvOr("PCSERVER_LLAMA_MODEL", "");
    c.telegramInference = getEnvOr("PCSERVER_TELEGRAM_INFERENCE", "") == "1";
    c.llamaConnectTimeoutMs = getEnvIntOr("PCSERVER_LLAMA_CONNECT_TIMEOUT_MS", c.llamaConnectTimeoutMs);
    c.llamaTimeoutMs = getEnvIntOr("PCSERVER_LLAMA_TIMEOUT_MS", c.llamaTimeoutMs);

    c.modelPath = getEnvOr("PCSERVER_MODEL_PATH", "");
    c.modelName = getEnvOr("PCSERVER_MODEL_NAME", "");

    c.maxRequestBytes = getEnvSizeOr("PCSERVER_MAX_REQUEST_BYTES", c.maxRequestBytes);
    c.maxTelegramMessages = getEnvSizeOr("PCSERVER_MAX_TELEGRAM_MESSAGES", c.maxTelegramMessages);
    c.maxWebsitePages = getEnvSizeOr("PCSERVER_MAX_WEBSITE_PAGES", c.maxWebsitePages);
    c.maxContextTokens = getEnvIntOr("PCSERVER_MAX_CONTEXT_TOKENS", c.maxContextTokens);
    c.maxOutputTokens = getEnvIntOr("PCSERVER_MAX_OUTPUT_TOKENS", c.maxOutputTokens);

    c.jobsDir = getEnvOr("PCSERVER_JOBS_DIR", c.jobsDir);
    c.workerThreads = getEnvIntOr("PCSERVER_WORKER_THREADS", c.workerThreads);
    c.jobRetentionHours = getEnvIntOr("PCSERVER_JOB_RETENTION_HOURS", c.jobRetentionHours);
    c.maxQueuedJobs = getEnvIntOr("PCSERVER_MAX_QUEUED_JOBS", c.maxQueuedJobs);

    c.schemasDir = getEnvOr("PCSERVER_SCHEMAS_DIR", c.schemasDir);
    c.serverEnvPath = getEnvOr("PCSERVER_SERVER_ENV_PATH", c.serverEnvPath);

    c.logLevel = parseLogLevel(getEnvOr("PCSERVER_LOG_LEVEL", "info"));
    c.logFile = getEnvOr("PCSERVER_LOG_FILE", "");

    return c;
}

std::vector<std::string> Config::validate() const {
    std::vector<std::string> warnings;
    if (authToken.empty()) {
        warnings.push_back("PCSERVER_AUTH_TOKEN is empty — the API will reject all requests until it is set (see config/server.env.example).");
    }
    if (workerThreads < 1) {
        warnings.push_back("PCSERVER_WORKER_THREADS < 1 is invalid; treating as 1.");
    }
    if (maxContextTokens < 512) {
        warnings.push_back("PCSERVER_MAX_CONTEXT_TOKENS is very small; extraction quality may suffer.");
    }
    if (listenAddr == "0.0.0.0") {
        warnings.push_back("PCSERVER_LISTEN_ADDR=0.0.0.0 binds all interfaces — make sure this host is not directly reachable from the public internet (use the Cloudflare Tunnel path instead).");
    }
    if (!adminToken.empty() && adminListenAddr == "0.0.0.0") {
        warnings.push_back("PCSERVER_ADMIN_LISTEN_ADDR=0.0.0.0 binds the admin GUI/API to all interfaces — this can start/stop services and view config, and should almost always stay on 127.0.0.1. Never point a tunnel at it.");
    }
    return warnings;
}

} // namespace pcserver
