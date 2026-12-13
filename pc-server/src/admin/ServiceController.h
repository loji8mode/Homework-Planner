#pragma once
#include <string>

namespace pcserver {

struct ServiceActionResult {
    bool ok = false;
    int exitCode = -1;
    std::string output;       // combined stdout+stderr from systemctl
    std::string errorMessage; // set when ok == false, for cases before/without an exit code
};

// Controls systemd units via `systemctl`, safely: only a fixed allowlist of
// service names and actions is ever accepted (see kAllowedServices /
// kAllowedActions in the .cpp), and the command is run via fork+execvp
// with an explicit argv array — never through a shell, so there is no
// string-interpolation/injection risk even though serviceName/action
// ultimately originate from an HTTP request path.
//
// Per "prefer controlling systemd services rather than manually spawning
// processes": this is the only thing the admin GUI uses to start/stop/
// restart pc_server and llama-server — it never spawns either process
// directly.
class ServiceController {
public:
    // action is one of: "start", "stop", "restart", "status".
    // serviceName is one of: "pc_server", "llama-server" (the ".service"
    // suffix is added internally).
    // Runs `systemctl <action> <serviceName>.service` directly (no --user)
    // — see docs/SETUP.md "Admin GUI service control" for what privilege
    // setup this requires, and how permission failures are surfaced.
    static ServiceActionResult controlService(const std::string& serviceName, const std::string& action);

    // Returns true if serviceName/action are both in the allowlist.
    static bool isAllowed(const std::string& serviceName, const std::string& action);
};

} // namespace pcserver
