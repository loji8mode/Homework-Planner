#pragma once
#include "Job.h"
#include <vector>
#include <string>

namespace pcserver {

// Persists only job *metadata* (id, status, timestamps, result tasks,
// failure info) as one small JSON file per job under jobsDir — never the
// raw request body (which may contain personal Telegram message content).
// This is enough to survive a restart without a database, per instructions,
// and without keeping sensitive source text on disk longer than necessary.
//
// Consequence: a job that was still "processing" when the server restarted
// cannot be resumed (the raw input needed to resume it was never persisted).
// JobManager reconciles this at startup by marking such jobs "failed" with
// a clear message asking the client to resubmit — see JobManager::recover().
class JobStore {
public:
    explicit JobStore(std::string jobsDir);

    void save(const Job& job) const;
    std::vector<Job> loadAll() const;
    void remove(const std::string& jobId) const;

private:
    std::string jobsDir_;
    std::string pathFor(const std::string& jobId) const;
};

} // namespace pcserver
