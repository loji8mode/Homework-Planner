#include "ServiceController.h"

#include <unistd.h>
#include <sys/wait.h>
#include <array>

namespace pcserver {

namespace {
const std::array<std::string, 2> kAllowedServices = {"pc_server", "llama-server"};
const std::array<std::string, 4> kAllowedActions = {"start", "stop", "restart", "status"};

bool contains(const std::string& value, const std::string* begin, size_t count) {
    for (size_t i = 0; i < count; ++i) {
        if (begin[i] == value) return true;
    }
    return false;
}
}

bool ServiceController::isAllowed(const std::string& serviceName, const std::string& action) {
    return contains(serviceName, kAllowedServices.data(), kAllowedServices.size()) &&
           contains(action, kAllowedActions.data(), kAllowedActions.size());
}

ServiceActionResult ServiceController::controlService(const std::string& serviceName,
                                                        const std::string& action) {
    ServiceActionResult result;
    if (!isAllowed(serviceName, action)) {
        result.errorMessage = "Service or action not permitted: " + serviceName + "/" + action;
        return result;
    }
    std::string unit = serviceName + ".service";

    int pipefd[2];
    if (::pipe(pipefd) != 0) {
        result.errorMessage = "Failed to create pipe for systemctl output";
        return result;
    }

    pid_t pid = ::fork();
    if (pid < 0) {
        result.errorMessage = "fork() failed";
        ::close(pipefd[0]);
        ::close(pipefd[1]);
        return result;
    }

    if (pid == 0) {
        // Child: redirect stdout+stderr into the pipe, then exec directly
        // (no shell — execlp takes a literal argv, so nothing here is
        // interpreted as shell syntax even though action/unit ultimately
        // came from an HTTP request path).
        ::dup2(pipefd[1], STDOUT_FILENO);
        ::dup2(pipefd[1], STDERR_FILENO);
        ::close(pipefd[0]);
        ::close(pipefd[1]);
        ::execlp("systemctl", "systemctl", action.c_str(), unit.c_str(), static_cast<char*>(nullptr));
        _exit(127); // only reached if execlp itself failed (binary not found, etc.)
    }

    // Parent
    ::close(pipefd[1]);
    std::string output;
    char buf[4096];
    ssize_t n;
    while ((n = ::read(pipefd[0], buf, sizeof(buf))) > 0) {
        output.append(buf, static_cast<size_t>(n));
    }
    ::close(pipefd[0]);

    int status = 0;
    ::waitpid(pid, &status, 0);
    result.output = output;

    if (!WIFEXITED(status)) {
        result.errorMessage = "systemctl did not exit normally (killed/crashed)";
        return result;
    }

    result.exitCode = WEXITSTATUS(status);

    // `systemctl status` on an inactive-but-otherwise-fine unit exits 3 —
    // that's a normal, informational result for this action, not a failure.
    bool statusOfInactiveUnit = (action == "status" && result.exitCode == 3);
    result.ok = (result.exitCode == 0) || statusOfInactiveUnit;

    if (!result.ok) {
        if (result.exitCode == 127) {
            result.errorMessage = "systemctl not found — is this a systemd-based system?";
        } else if (output.find("Interactive authentication required") != std::string::npos ||
                   output.find("Access denied") != std::string::npos ||
                   output.find("not authorized") != std::string::npos) {
            result.errorMessage = "Permission denied controlling " + unit + " — pc_server's user does "
                                   "not have rights to do this. See docs/SETUP.md 'Admin GUI service "
                                   "control' for how to grant it (polkit rule or sudoers entry).";
        } else {
            result.errorMessage = "systemctl exited with code " + std::to_string(result.exitCode);
        }
    }
    return result;
}

} // namespace pcserver
