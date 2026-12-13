#pragma once
#include "Job.h"
#include "JobStore.h"
#include "../config/Config.h"
#include "../processing/RequestValidator.h"
#include "../processing/ContextBuilder.h"
#include "../llm/ILLMClient.h"
#include "../validation/SchemaValidator.h"

#include <thread>
#include <mutex>
#include <condition_variable>
#include <queue>
#include <unordered_map>
#include <memory>
#include <optional>
#include <atomic>
#include <vector>
#include <string>

namespace pcserver {

// Owns the async job queue and the worker thread pool. Each worker takes a
// job off the queue and runs it through: ContextBuilder -> ILLMClient ->
// SchemaValidator -> (optional single repair retry) -> final status.
//
// Raw request text lives only in memory (jobsInFlight_), never on disk —
// see JobStore.h for why, and recover() for what that means after a
// restart.
class JobManager {
public:
    JobManager(Config config, std::shared_ptr<ILLMClient> llmClient, std::string llmOutputSchemaJson);
    ~JobManager();

    void start();
    void stop();

    // Enqueues a validated request for processing; returns the new job id,
    // or std::nullopt if the public worker is occupied or the private queue
    // is full. The caller holds the pending job and can retry. ownerId is the
    // authenticated identity submitting it (see Auth.h) — never empty in
    // normal operation (Handlers rejects unauthenticated requests before
    // this is ever called).
    std::optional<std::string> submit(NormalizedRequest request, std::string ownerId,
                                      std::string requestDigest = {});

    // Internal/test use only — bypasses ownership. API handlers must use
    // getJobForOwner instead so cross-user job access is impossible by
    // construction, not by remembering to check.
    std::optional<Job> getJob(const std::string& jobId) const;

    // Returns the job only if it exists AND ownerId matches the job's
    // owner; otherwise std::nullopt (indistinguishable from "job does not
    // exist" on purpose — a caller should never learn that a job with a
    // given id exists but belongs to someone else). This is the only
    // lookup path API handlers should use. See docs/ARCHITECTURE.md
    // "Multi-user / session isolation".
    std::optional<Job> getJobForOwner(const std::string& jobId, const std::string& ownerId) const;

    struct Counts {
        size_t queued = 0;
        size_t processing = 0;
        size_t completed = 0;
        size_t failed = 0;
    };
    // Snapshot of current job counts by status, for the admin dashboard.
    Counts getCounts() const;

    // Most recent jobs (by createdAt, descending), across ALL owners —
    // admin-only, deliberately not owner-filtered (unlike getJobForOwner).
    // Never expose this over the mobile-facing API.
    std::vector<Job> listRecent(size_t limit) const;

private:
    void workerLoop();
    void processJob(const std::string& jobId);
    void setStatus(Job& job, JobStatus status);

    // On startup, any job files found still in "queued"/"processing" state
    // cannot be resumed (their raw input was never persisted) — they are
    // marked failed with a clear message. See docs/DEFERRED.md.
    void recover();

    Config config_;
    std::shared_ptr<ILLMClient> llmClient_;
    std::string llmOutputSchemaJson_;
    JobStore store_;
    ContextBuilder contextBuilder_;
    SchemaValidator schemaValidator_;

    mutable std::mutex mutex_;
    std::condition_variable cv_;
    std::queue<std::string> queue_;
    std::unordered_map<std::string, Job> jobs_;                 // metadata, includes results
    std::unordered_map<std::string, NormalizedRequest> inFlightRequests_; // raw-ish input, memory-only

    std::vector<std::thread> workers_;
    std::atomic<bool> running_{false};
};

} // namespace pcserver
