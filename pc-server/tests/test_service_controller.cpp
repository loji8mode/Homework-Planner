#include "testing.h"
#include "../src/admin/ServiceController.h"

using namespace pcserver;

TEST_CASE("isAllowed accepts only the exact known service/action pairs") {
    REQUIRE(ServiceController::isAllowed("pc_server", "start"));
    REQUIRE(ServiceController::isAllowed("pc_server", "stop"));
    REQUIRE(ServiceController::isAllowed("pc_server", "restart"));
    REQUIRE(ServiceController::isAllowed("pc_server", "status"));
    REQUIRE(ServiceController::isAllowed("llama-server", "start"));
    REQUIRE(ServiceController::isAllowed("llama-server", "restart"));
}

TEST_CASE("isAllowed rejects any service name outside the allowlist, "
          "including shell-injection-shaped input") {
    REQUIRE(!ServiceController::isAllowed("rm -rf /", "start"));
    REQUIRE(!ServiceController::isAllowed("pc_server; rm -rf /", "start"));
    REQUIRE(!ServiceController::isAllowed("sshd", "restart"));
    REQUIRE(!ServiceController::isAllowed("", "start"));
}

TEST_CASE("isAllowed rejects any action outside the allowlist, "
          "including shell-injection-shaped input") {
    REQUIRE(!ServiceController::isAllowed("pc_server", "shutdown-now; rm -rf /"));
    REQUIRE(!ServiceController::isAllowed("pc_server", "enable"));
    REQUIRE(!ServiceController::isAllowed("pc_server", ""));
}

TEST_CASE("controlService refuses a disallowed pair without ever invoking systemctl "
          "(errorMessage set, ok false, exitCode left at -1)") {
    auto result = ServiceController::controlService("rm -rf /", "start");
    REQUIRE(!result.ok);
    REQUIRE_EQ(result.exitCode, -1); // -1 means "we never ran anything", not "systemctl failed"
    REQUIRE(!result.errorMessage.empty());
    REQUIRE(result.output.empty());
}

TEST_CASE("controlService with an allowed pair actually attempts systemctl "
          "(may fail in a non-systemd sandbox, but must produce a real attempt, "
          "not the allowlist-rejection path)") {
    auto result = ServiceController::controlService("pc_server", "status");
    // We can't assert success here (this test may run in a container with
    // no systemd), but exitCode must be >= 0 (i.e. systemctl actually ran
    // and returned something) rather than the -1 sentinel used for
    // allowlist rejection.
    REQUIRE(result.exitCode >= 0);
}
