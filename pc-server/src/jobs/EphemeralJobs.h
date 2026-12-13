#pragma once

#include "../api/HttpServer.h"
#include <chrono>
#include <condition_variable>
#include <mutex>
#include <optional>
#include <queue>
#include <thread>
#include <unordered_map>

namespace pcserver {

// Private inference text and results stay in bounded memory.
class EphemeralJobs {
public:
    EphemeralJobs();
    ~EphemeralJobs();
    std::optional<std::string> submit(const std::string& owner, const std::string& fingerprint,
                                      std::function<HttpResponse()> work);
    std::optional<HttpResponse> get(const std::string& owner, const std::string& id);

private:
    using Clock = std::chrono::steady_clock;
    struct Job {
        std::string owner;
        std::string fingerprint;
        Clock::time_point finishedAt{};
        std::optional<HttpResponse> result;
    };
    void run();
    void prune();

    std::mutex mutex_;
    std::condition_variable ready_;
    bool stop_ = false;
    std::unordered_map<std::string, Job> jobs_;
    std::queue<std::pair<std::string, std::function<HttpResponse()>>> queue_;
    std::thread worker_;
};

} // namespace pcserver
