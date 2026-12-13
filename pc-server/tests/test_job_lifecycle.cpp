#include "testing.h"
#include "../src/jobs/JobManager.h"
#include <thread>
#include <chrono>
#include <atomic>

using namespace pcserver;

namespace {

// A scripted fake ILLMClient: returns the Nth entry in `responses` on the
// Nth call (clamped to the last entry). Lets tests exercise the "invalid
// output, then valid on repair retry" and "unavailable"/"timeout" paths
// deterministically, without a real llama-server.
class MockLlmClient : public ILLMClient {
public:
    explicit MockLlmClient(std::vector<LlmCompletionResult> responses)
        : responses_(std::move(responses)) {}

    LlmCompletionResult complete(const LlmCompletionRequest&) const override {
        size_t idx = callCount_.fetch_add(1);
        if (idx >= responses_.size()) idx = responses_.size() - 1;
        return responses_[idx];
    }

    bool isAvailable() const override { return true; }

    mutable std::atomic<size_t> callCount_{0};
    std::vector<LlmCompletionResult> responses_;
};

// Takes a short name (not a path) and resolves it through
// testing::freshTempDir, so every test using this gets a directory that's
// guaranteed empty at the start of THIS run — see testing.h for why a
// bare hardcoded path is unsafe here (JobManager::recover() loads
// whatever job files are already sitting in jobsDir).
Config testConfig(const std::string& name) {
    Config c;
    c.jobsDir = testing::freshTempDir(name);
    c.workerThreads = 1;
    c.maxOutputTokens = 512;
    c.maxContextTokens = 2048;
    return c;
}

NormalizedRequest sampleRequest() {
    NormalizedRequest r;
    r.currentDatetime = "2026-09-10T12:00:00";
    r.timezone = "Europe/Kyiv";
    TelegramMessage m;
    m.chatId = "c1";
    m.messageId = "m1";
    m.text = "Домашка на завтра з фізики";
    r.telegramMessages.push_back(m);
    return r;
}

std::string validLlmJson() {
    return R"({
        "tasks": [{
            "subject": "Фізика", "title": "Домашка", "description": null,
            "deadline_phrase": "завтра", "status": "open",
            "sources": [{"source_type": "telegram", "chat_id": "c1", "message_id": "m1"}]
        }]
    })";
}

std::optional<Job> waitForTerminal(JobManager& mgr, const std::string& id, int maxMs = 2000) {
    int waited = 0;
    while (waited < maxMs) {
        auto job = mgr.getJob(id);
        if (job && (job->status == JobStatus::Completed || job->status == JobStatus::Failed)) {
            return job;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
        waited += 10;
    }
    return mgr.getJob(id);
}

} // namespace

TEST_CASE("job completes successfully on the first valid LLM response") {
    LlmCompletionResult ok;
    ok.ok = true;
    ok.rawOutputText = validLlmJson();
    auto mock = std::make_shared<MockLlmClient>(std::vector<LlmCompletionResult>{ok});

    JobManager mgr(testConfig("jobs_1"), mock, R"({"type":"object"})");
    mgr.start();
    std::string id = *mgr.submit(sampleRequest(), "test-owner");
    auto job = waitForTerminal(mgr, id);
    mgr.stop();

    REQUIRE(job.has_value());
    REQUIRE(job->status == JobStatus::Completed);
    REQUIRE_EQ(job->resultTasks.size(), size_t(1));
    REQUIRE(!job->resultTasks[0].taskId.empty());
}

TEST_CASE("job fails with llm_unavailable when the backend cannot be reached") {
    LlmCompletionResult down;
    down.ok = false;
    down.unavailable = true;
    down.errorMessage = "connection refused";
    auto mock = std::make_shared<MockLlmClient>(std::vector<LlmCompletionResult>{down});

    JobManager mgr(testConfig("jobs_2"), mock, R"({"type":"object"})");
    mgr.start();
    std::string id = *mgr.submit(sampleRequest(), "test-owner");
    auto job = waitForTerminal(mgr, id);
    mgr.stop();

    REQUIRE(job.has_value());
    REQUIRE(job->status == JobStatus::Failed);
    REQUIRE_EQ(job->failureCode, std::string("llm_unavailable"));
}

TEST_CASE("job fails with llm_timeout when the backend times out") {
    LlmCompletionResult timeout;
    timeout.ok = false;
    timeout.timedOut = true;
    timeout.errorMessage = "timed out";
    auto mock = std::make_shared<MockLlmClient>(std::vector<LlmCompletionResult>{timeout});

    JobManager mgr(testConfig("jobs_3"), mock, R"({"type":"object"})");
    mgr.start();
    std::string id = *mgr.submit(sampleRequest(), "test-owner");
    auto job = waitForTerminal(mgr, id);
    mgr.stop();

    REQUIRE(job.has_value());
    REQUIRE(job->status == JobStatus::Failed);
    REQUIRE_EQ(job->failureCode, std::string("llm_timeout"));
}

TEST_CASE("invalid LLM output followed by a valid repair retry completes the job") {
    LlmCompletionResult bad;
    bad.ok = true;
    bad.rawOutputText = "not json at all";
    LlmCompletionResult good;
    good.ok = true;
    good.rawOutputText = validLlmJson();
    auto mock = std::make_shared<MockLlmClient>(std::vector<LlmCompletionResult>{bad, good});

    JobManager mgr(testConfig("jobs_4"), mock, R"({"type":"object"})");
    mgr.start();
    std::string id = *mgr.submit(sampleRequest(), "test-owner");
    auto job = waitForTerminal(mgr, id);
    mgr.stop();

    REQUIRE(job.has_value());
    REQUIRE(job->status == JobStatus::Completed);
    REQUIRE_EQ(mock->callCount_.load(), size_t(2));
}

TEST_CASE("invalid LLM output on both attempts fails as llm_invalid_output") {
    LlmCompletionResult bad;
    bad.ok = true;
    bad.rawOutputText = "still not json";
    auto mock = std::make_shared<MockLlmClient>(std::vector<LlmCompletionResult>{bad, bad});

    JobManager mgr(testConfig("jobs_5"), mock, R"({"type":"object"})");
    mgr.start();
    std::string id = *mgr.submit(sampleRequest(), "test-owner");
    auto job = waitForTerminal(mgr, id);
    mgr.stop();

    REQUIRE(job.has_value());
    REQUIRE(job->status == JobStatus::Failed);
    REQUIRE_EQ(job->failureCode, std::string("llm_invalid_output"));
}

TEST_CASE("unknown job id returns nullopt") {
    LlmCompletionResult ok;
    ok.ok = true;
    ok.rawOutputText = validLlmJson();
    auto mock = std::make_shared<MockLlmClient>(std::vector<LlmCompletionResult>{ok});
    JobManager mgr(testConfig("jobs_6"), mock, R"({"type":"object"})");
    mgr.start();
    auto job = mgr.getJob("does-not-exist");
    mgr.stop();
    REQUIRE(!job.has_value());
}

TEST_CASE("submissions beyond PCSERVER_MAX_QUEUED_JOBS are rejected with nullopt, "
          "not silently queued or blocked") {
    LlmCompletionResult ok;
    ok.ok = true;
    ok.rawOutputText = validLlmJson();
    auto mock = std::make_shared<MockLlmClient>(std::vector<LlmCompletionResult>{ok});

    Config cfg = testConfig("jobs_7");
    cfg.maxQueuedJobs = 1;
    JobManager mgr(cfg, mock, R"({"type":"object"})");
    // Deliberately not calling mgr.start(): no worker thread drains the
    // queue, so the size check below is deterministic rather than racing
    // a worker that might pop the first job before the second is submitted.
    auto first = mgr.submit(sampleRequest(), "test-owner");
    auto second = mgr.submit(sampleRequest(), "test-owner");
    mgr.stop();

    REQUIRE(first.has_value());
    REQUIRE(!second.has_value());
}

TEST_CASE("getCounts reports accurate per-status job counts") {
    LlmCompletionResult ok;
    ok.ok = true;
    ok.rawOutputText = validLlmJson();
    LlmCompletionResult fail;
    fail.ok = false;
    fail.unavailable = true;
    fail.errorMessage = "down";

    auto mock = std::make_shared<MockLlmClient>(std::vector<LlmCompletionResult>{ok, ok, fail});
    JobManager mgr(testConfig("jobs_8"), mock, R"({"type":"object"})");
    mgr.start();

    std::string id1 = *mgr.submit(sampleRequest(), "owner-a");
    std::string id2 = *mgr.submit(sampleRequest(), "owner-a");
    std::string id3 = *mgr.submit(sampleRequest(), "owner-b");
    waitForTerminal(mgr, id1);
    waitForTerminal(mgr, id2);
    waitForTerminal(mgr, id3);

    auto counts = mgr.getCounts();
    mgr.stop();

    REQUIRE_EQ(counts.completed, size_t(2));
    REQUIRE_EQ(counts.failed, size_t(1));
    REQUIRE_EQ(counts.queued, size_t(0));
    REQUIRE_EQ(counts.processing, size_t(0));
}

TEST_CASE("listRecent returns jobs newest-first and respects the limit") {
    LlmCompletionResult ok;
    ok.ok = true;
    ok.rawOutputText = validLlmJson();
    auto mock = std::make_shared<MockLlmClient>(std::vector<LlmCompletionResult>{ok, ok, ok});
    JobManager mgr(testConfig("jobs_9"), mock, R"({"type":"object"})");
    mgr.start();

    std::string id1 = *mgr.submit(sampleRequest(), "owner-a");
    waitForTerminal(mgr, id1);
    std::string id2 = *mgr.submit(sampleRequest(), "owner-a");
    waitForTerminal(mgr, id2);
    std::string id3 = *mgr.submit(sampleRequest(), "owner-a");
    waitForTerminal(mgr, id3);

    auto recentAll = mgr.listRecent(10);
    auto recentOne = mgr.listRecent(1);
    mgr.stop();

    REQUIRE_EQ(recentAll.size(), size_t(3));
    REQUIRE_EQ(recentAll[0].id, id3); // newest first
    REQUIRE_EQ(recentOne.size(), size_t(1));
    REQUIRE_EQ(recentOne[0].id, id3);
}

TEST_CASE("public worker accepts one packet while duplicate submits reuse its identity") {
    auto config = testConfig("public-single-worker");
    config.publicApi = true;
    config.workerThreads = 3;
    LlmCompletionResult ok;
    ok.ok = true;
    ok.rawOutputText = validLlmJson();
    auto mock = std::make_shared<MockLlmClient>(std::vector<LlmCompletionResult>{ok});
    JobManager jobs(config, mock, R"({"type":"object"})");
    const auto first = jobs.submit(sampleRequest(), "install:one", "fingerprint-1");
    REQUIRE(first);
    REQUIRE(jobs.submit(sampleRequest(), "install:one", "fingerprint-1") == first);
    REQUIRE(!jobs.submit(sampleRequest(), "install:one", "fingerprint-2"));
    REQUIRE(!jobs.submit(sampleRequest(), "install:two", "fingerprint-1"));


}

TEST_CASE("public history and hourly volume do not block the idle worker after restart") {
    auto config = testConfig("public-no-hourly-quota");
    config.publicApi = true;
    JobStore files(config.jobsDir);
    const auto now = std::chrono::system_clock::now();
    for (int index = 0; index < 1024; ++index) {
        Job item;
        item.id = "job-history-" + std::to_string(index);
        item.ownerId = "install:one";
        item.status = JobStatus::Completed;
        item.createdAt = item.updatedAt = now;
        files.save(item);
    }
    LlmCompletionResult ok;
    ok.ok = true;
    ok.rawOutputText = validLlmJson();
    auto mock = std::make_shared<MockLlmClient>(std::vector<LlmCompletionResult>{ok});
    JobManager jobs(config, mock, R"({"type":"object"})");
    jobs.start();
    const auto next = jobs.submit(sampleRequest(), "install:one", "new-packet");
    REQUIRE(next);
    REQUIRE(waitForTerminal(jobs, *next)->status == JobStatus::Completed);
    REQUIRE_EQ(jobs.getCounts().completed, 1025u);
}
