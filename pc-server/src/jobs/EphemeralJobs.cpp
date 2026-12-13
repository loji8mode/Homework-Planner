#include "EphemeralJobs.h"
#include "../auth/Installations.h"
#include <nlohmann/json.hpp>

namespace pcserver {

EphemeralJobs::EphemeralJobs() : worker_([this] { run(); }) {}
EphemeralJobs::~EphemeralJobs() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        stop_ = true;
    }
    ready_.notify_one();
    worker_.join();
}

void EphemeralJobs::prune() {
    const auto cutoff = Clock::now() - std::chrono::minutes(15);
    for (auto it = jobs_.begin(); it != jobs_.end();) {
        if (it->second.result && it->second.finishedAt < cutoff) it = jobs_.erase(it);
        else ++it;
    }
}

std::optional<std::string> EphemeralJobs::submit(const std::string& owner,
    const std::string& fingerprint, std::function<HttpResponse()> work) {
    std::lock_guard<std::mutex> lock(mutex_);
    prune();
    size_t active = 0;
    size_t owned = 0;
    for (const auto& [id, job] : jobs_) {
        if (!job.result) ++active;
        if (job.owner != owner) continue;
        if (job.fingerprint == fingerprint &&
            (!job.result || job.result->status == 200 ||
             Clock::now() - job.finishedAt < std::chrono::seconds(5))) return id;
        if (!job.result) ++owned;
    }
    if (jobs_.size() >= 256 || active >= 8 || owned >= 2) return std::nullopt;
    const auto id = secureToken();
    jobs_.emplace(id, Job{owner, fingerprint, {}, {}});
    queue_.emplace(id, std::move(work));
    ready_.notify_one();
    return id;
}

std::optional<HttpResponse> EphemeralJobs::get(const std::string& owner, const std::string& id) {
    std::lock_guard<std::mutex> lock(mutex_);
    prune();
    const auto it = jobs_.find(id);
    if (it == jobs_.end() || it->second.owner != owner) return std::nullopt;
    return it->second.result.value_or(HttpResponse::json(202, R"({"status":"processing"})"));
}

void EphemeralJobs::run() {
    std::unique_lock<std::mutex> lock(mutex_);
    while (!stop_) {
        ready_.wait(lock, [this] { return stop_ || !queue_.empty(); });
        if (stop_) break;
        auto [id, work] = std::move(queue_.front());
        queue_.pop();
        lock.unlock();
        HttpResponse result;
        try {
            result = work();
        } catch (...) {
            result = HttpResponse::json(503, R"({"error":{"code":"llm_unavailable"}})");
        }
        lock.lock();
        auto& job = jobs_.at(id);
        job.result = std::move(result);
        job.finishedAt = Clock::now();
    }
}

} // namespace pcserver
