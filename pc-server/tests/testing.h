#pragma once
// Minimal test framework: no gtest/catch2 dependency (neither was
// available to install in the authoring environment — see README.md).
// Usage:
//   TEST_CASE("some description") {
//       REQUIRE(1 + 1 == 2);
//   }
// All TEST_CASE blocks self-register; test_main.cpp runs them all and
// prints a summary. A failed REQUIRE throws, is caught per-test, and marks
// that test (and only that test) as failed.

#include <string>
#include <vector>
#include <functional>
#include <stdexcept>
#include <sstream>
#include <filesystem>

namespace testing {

struct TestFailure : std::runtime_error {
    explicit TestFailure(const std::string& msg) : std::runtime_error(msg) {}
};

struct TestCase {
    std::string name;
    std::function<void()> fn;
};

inline std::vector<TestCase>& registry() {
    static std::vector<TestCase> instance;
    return instance;
}

struct Registrar {
    Registrar(const std::string& name, std::function<void()> fn) {
        registry().push_back({name, std::move(fn)});
    }
};

int runAll(); // defined in test_main.cpp

// Returns a path under /tmp guaranteed to be freshly empty — any leftover
// contents from a previous run of the test binary are removed first.
//
// Every test that persists job data to disk (anything constructing a
// JobManager/JobStore with a real jobsDir) MUST get its directory from
// this helper rather than a bare string literal. JobManager::recover()
// deliberately loads every job file already sitting in jobsDir at
// startup (that's the restart-recovery feature working as designed) —
// which means a hardcoded path like "/tmp/pcserver_test_jobs_1" silently
// accumulates jobs across every run of the test binary, and a test
// asserting an exact job count will eventually fail for a reason that has
// nothing to do with the code under test. Using a name unique to the test
// AND wiping it before use makes each test run start from a guaranteed
// empty directory regardless of what any previous run (or any other test)
// left behind.
inline std::string freshTempDir(const std::string& name) {
    std::string path = "/tmp/pcserver_tests/" + name;
    std::error_code ec;
    std::filesystem::remove_all(path, ec);
    return path;
}

} // namespace testing

#define TEST_CASE_CONCAT_INNER(a, b) a##b
#define TEST_CASE_CONCAT(a, b) TEST_CASE_CONCAT_INNER(a, b)

#define TEST_CASE(desc) \
    static void TEST_CASE_CONCAT(test_fn_, __LINE__)(); \
    static ::testing::Registrar TEST_CASE_CONCAT(test_reg_, __LINE__)(desc, TEST_CASE_CONCAT(test_fn_, __LINE__)); \
    static void TEST_CASE_CONCAT(test_fn_, __LINE__)()

#define REQUIRE(cond) \
    do { \
        if (!(cond)) { \
            std::ostringstream oss_; \
            oss_ << "REQUIRE failed: " #cond " at " << __FILE__ << ":" << __LINE__; \
            throw ::testing::TestFailure(oss_.str()); \
        } \
    } while (0)

#define REQUIRE_EQ(a, b) \
    do { \
        if (!((a) == (b))) { \
            std::ostringstream oss_; \
            oss_ << "REQUIRE_EQ failed: " #a " == " #b " at " << __FILE__ << ":" << __LINE__ \
                 << " (lhs=" << (a) << ", rhs=" << (b) << ")"; \
            throw ::testing::TestFailure(oss_.str()); \
        } \
    } while (0)
