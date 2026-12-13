#pragma once
#include <string>
#include <cstdint>
#include <vector>
#include "../util/Logger.h"

namespace pcserver {

// All runtime configuration. Loaded from environment variables (see
// config/server.env.example for the full list and defaults). No absolute
// paths are hardcoded anywhere else in the codebase — everything path-like
// comes from here.
struct Config {
    // API server
    std::string listenAddr = "127.0.0.1";
    uint16_t listenPort = 8080;
    std::string installationsFile;
    bool privateEnrollment = false;
    bool publicApi = false;
    std::string authToken;                 // PCSERVER_AUTH_TOKEN (dev-mode shared secret)
    std::string devicesFile = "config/devices.json"; // optional per-device tokens

    // Admin GUI/API — deliberately OFF by default (adminToken empty means
    // the admin server never starts at all; see main.cpp). Bound to
    // localhost by default and on a completely separate port from the
    // mobile-facing API, since it can start/stop services and view
    // (non-secret) config — see docs/ARCHITECTURE.md "Admin GUI". Never
    // point a Cloudflare Tunnel or any public listener at this.
    std::string adminToken;
    std::string adminListenAddr = "127.0.0.1";
    uint16_t adminListenPort = 8090;
    std::string adminDashboardPath = "web/admin_dashboard.html";

    // llama-server
    std::string llamaUrl = "http://127.0.0.1:8081";
    // Bounds TCP connection establishment only (an unreachable host fails
    // fast); short by design since llama-server is on localhost. See
    // HttpClient.h.
    int llamaConnectTimeoutMs = 5000;
    std::string llamaApiKey;
    std::string llamaModel;
    bool telegramInference = false;
    // This is an IDLE-gap timeout, not a total-request-duration cap — see
    // LlamaServerClient.h "Timeout semantics" (requests are streamed
    // specifically so this works). It needs to cover the longest silent
    // gap between bytes, which in practice is prompt processing (before
    // the first generated token arrives) on slow CPU hardware. 10 minutes
    // is a generous default for an 8k-context 4B model on CPU; tune it to
    // your own hardware — see docs/SETUP.md "Tuning PCSERVER_LLAMA_TIMEOUT_MS".
    int llamaTimeoutMs = 600000;

    // model info (informational; llama-server owns the actual model)
    std::string modelPath;
    std::string modelName;

    // limits
    size_t maxRequestBytes = 2 * 1024 * 1024;
    size_t maxTelegramMessages = 500;
    size_t maxWebsitePages = 100;
    int maxContextTokens = 8192;
    // Trimmed schema (no page_url/assignment_id, short title/description
    // caps — see llm_output.schema.json) needs far less than this for a
    // realistic batch; 1024 leaves comfortable headroom for ~10+ tasks
    // while still bounding worst-case generation time. Raise it if your
    // batches routinely produce more tasks than that.
    int maxOutputTokens = 1024;

    // jobs
    std::string jobsDir = "data/jobs";
    int workerThreads = 1;
    int jobRetentionHours = 72;
    // Caps the number of jobs sitting in "queued" state at once (already-
    // processing/completed/failed jobs don't count). Protects against
    // unbounded memory/disk growth if a client submits far faster than
    // the single worker can drain the queue. New submissions beyond this
    // are rejected with 429/"invalid_request" rather than queued
    // indefinitely — see JobManager::submit.
    int maxQueuedJobs = 50;

    // schemas (source of truth read at startup; see schemas/ dir)
    std::string schemasDir = "schemas";

    // Path to the env file the admin GUI edits (PUT /admin/v1/config) —
    // NOT re-read automatically; see AdminHandlers::putConfig. Distinct
    // from where Config::loadFromEnv() reads from (actual process
    // environment variables, typically populated by sourcing this same
    // file before starting pc_server — see scripts/run.sh).
    std::string serverEnvPath = "config/server.env";

    // logging
    LogLevel logLevel = LogLevel::Info;
    std::string logFile;

    // Loads from environment variables (PCSERVER_*). Missing vars keep the
    // struct defaults above. Throws std::runtime_error if a value present
    // fails to parse (e.g. non-numeric port).
    static Config loadFromEnv();

    // Basic sanity checks (e.g. auth token not empty in non-dev use).
    // Returns a list of warning strings (does not throw) so callers can log
    // them; returns an empty vector if everything looks fine.
    std::vector<std::string> validate() const;
};

} // namespace pcserver
