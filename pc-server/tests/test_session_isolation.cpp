#include "testing.h"
#include "../src/jobs/JobManager.h"
#include "../src/auth/Auth.h"
#include "../src/config/Config.h"
#include <fstream>
#include <thread>
#include <chrono>
#include <atomic>

using namespace pcserver;

namespace {

// Minimal scripted fake, same pattern as test_job_lifecycle.cpp's
// MockLlmClient — kept local to this file since each test file is its own
// translation unit.
class AlwaysOkLlmClient : public ILLMClient {
public:
    LlmCompletionResult complete(const LlmCompletionRequest&) const override {
        LlmCompletionResult r;
        r.ok = true;
        r.rawOutputText = R"({"tasks":[]})"; // empty is a perfectly valid extraction result
        return r;
    }
    bool isAvailable() const override { return true; }
};

Config testConfig(const std::string& jobsDir) {
    Config c;
    c.jobsDir = jobsDir;
    c.workerThreads = 1;
    return c;
}

NormalizedRequest sampleRequest() {
    NormalizedRequest r;
    r.currentDatetime = "2026-09-10T12:00:00";
    r.timezone = "Europe/Kyiv";
    TelegramMessage m;
    m.chatId = "c1";
    m.messageId = "m1";
    m.text = "будь-яке повідомлення";
    r.telegramMessages.push_back(m);
    return r;
}

std::optional<Job> waitForTerminal(JobManager& mgr, const std::string& id, int maxMs = 2000) {
    int waited = 0;
    while (waited < maxMs) {
        auto job = mgr.getJob(id); // internal test-only lookup, bypasses ownership on purpose
        if (job && (job->status == JobStatus::Completed || job->status == JobStatus::Failed)) {
            return job;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
        waited += 10;
    }
    return mgr.getJob(id);
}

} // namespace

TEST_CASE("a job's owner can retrieve it via getJobForOwner") {
    auto mock = std::make_shared<AlwaysOkLlmClient>();
    JobManager mgr(testConfig(testing::freshTempDir("isolation_1")), mock, R"({"type":"object"})");
    mgr.start();
    std::string id = *mgr.submit(sampleRequest(), "device-a");
    waitForTerminal(mgr, id);

    auto job = mgr.getJobForOwner(id, "device-a");
    mgr.stop();

    REQUIRE(job.has_value());
    REQUIRE_EQ(job->id, id);
}

TEST_CASE("a different identity cannot retrieve someone else's job — "
          "indistinguishable from a nonexistent job") {
    auto mock = std::make_shared<AlwaysOkLlmClient>();
    JobManager mgr(testConfig(testing::freshTempDir("isolation_2")), mock, R"({"type":"object"})");
    mgr.start();
    std::string id = *mgr.submit(sampleRequest(), "device-a");
    waitForTerminal(mgr, id);

    auto asOwner = mgr.getJobForOwner(id, "device-a");
    auto asOther = mgr.getJobForOwner(id, "device-b");
    auto asUnknownId = mgr.getJobForOwner("job-does-not-exist", "device-a");
    mgr.stop();

    REQUIRE(asOwner.has_value());
    REQUIRE(!asOther.has_value());
    REQUIRE(!asUnknownId.has_value());
}

TEST_CASE("two different owners' jobs never cross-contaminate each other's results") {
    auto mock = std::make_shared<AlwaysOkLlmClient>();
    JobManager mgr(testConfig(testing::freshTempDir("isolation_3")), mock, R"({"type":"object"})");
    mgr.start();
    std::string idA = *mgr.submit(sampleRequest(), "device-a");
    std::string idB = *mgr.submit(sampleRequest(), "device-b");
    waitForTerminal(mgr, idA);
    waitForTerminal(mgr, idB);

    auto jobA = mgr.getJobForOwner(idA, "device-a");
    auto jobB = mgr.getJobForOwner(idB, "device-b");
    auto crossA = mgr.getJobForOwner(idA, "device-b"); // device-b trying idA
    auto crossB = mgr.getJobForOwner(idB, "device-a"); // device-a trying idB
    mgr.stop();

    REQUIRE(jobA.has_value());
    REQUIRE(jobB.has_value());
    REQUIRE(!crossA.has_value());
    REQUIRE(!crossB.has_value());
}

TEST_CASE("job ownership survives a persisted-and-reloaded round trip (restart recovery)") {
    // Resolved (and wiped) ONCE — both JobManagers below deliberately share
    // this same directory to simulate a restart; testConfig() must NOT
    // re-wipe it before mgr2, or the whole point of this test is lost.
    std::string dir = testing::freshTempDir("isolation_4");
    auto mock = std::make_shared<AlwaysOkLlmClient>();

    std::string id;
    {
        JobManager mgr(testConfig(dir), mock, R"({"type":"object"})");
        mgr.start();
        id = *mgr.submit(sampleRequest(), "device-a");
        waitForTerminal(mgr, id);
        mgr.stop();
    }
    // Simulate a restart: a fresh JobManager loading the same jobs dir.
    // The job was completed before "restart", so recover() should not
    // touch its status — but ownership must still be intact either way.
    {
        JobManager mgr2(testConfig(dir), mock, R"({"type":"object"})");
        mgr2.start();
        auto reloaded = mgr2.getJobForOwner(id, "device-a");
        auto wrongOwner = mgr2.getJobForOwner(id, "device-b");
        mgr2.stop();

        REQUIRE(reloaded.has_value());
        REQUIRE(!wrongOwner.has_value());
    }
}

TEST_CASE("Auth identities are exactly what job ownership is keyed on "
          "(integration sanity check between Auth and JobManager)") {
    std::string path = "/tmp/pcserver_test_isolation_devices.json";
    {
        std::ofstream f(path);
        f << R"({"devices":[{"device_id":"phone-x","token":"tok-x","revoked":false},)"
             R"({"device_id":"phone-y","token":"tok-y","revoked":false}]})";
    }
    Config c;
    c.authToken = "";
    c.devicesFile = path;
    Auth auth = Auth::load(c);

    auto idX = auth.authorize("tok-x");
    auto idY = auth.authorize("tok-y");
    REQUIRE(idX.has_value());
    REQUIRE(idY.has_value());
    REQUIRE(*idX != *idY); // different devices must never collapse to the same identity

    auto mock = std::make_shared<AlwaysOkLlmClient>();
    JobManager mgr(testConfig(testing::freshTempDir("isolation_5")), mock, R"({"type":"object"})");
    mgr.start();
    std::string id = *mgr.submit(sampleRequest(), *idX);
    waitForTerminal(mgr, id);

    auto asX = mgr.getJobForOwner(id, *idX);
    auto asY = mgr.getJobForOwner(id, *idY);
    mgr.stop();

    REQUIRE(asX.has_value());
    REQUIRE(!asY.has_value());
}
