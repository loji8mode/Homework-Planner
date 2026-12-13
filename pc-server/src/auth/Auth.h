#pragma once
#include <string>
#include <vector>
#include <optional>
#include "../config/Config.h"

namespace pcserver {

struct DeviceCredential {
    std::string deviceId;
    std::string token;
    bool revoked = false;
};

// Simple bearer-token authentication.
//
// This is deliberately NOT the final device-pairing system — see
// docs/DEFERRED.md "Full device-pairing / credential rotation flow" for what
// is missing and why. Today it supports:
//   - A single shared dev token (PCSERVER_AUTH_TOKEN), useful before any
//     device pairing exists. Everyone using the shared token is treated as
//     ONE identity ("shared-token") — see the note on authorize() below.
//   - An optional list of per-device tokens loaded from a JSON file
//     (PCSERVER_DEVICES_FILE), each individually revocable by editing the
//     file and restarting. Each device gets its own identity (its
//     device_id), which is what session/job ownership is keyed on — see
//     docs/ARCHITECTURE.md "Multi-user / session isolation".
// The interface (authorize) is what the rest of the app depends on, so a
// real pairing/rotation implementation can replace the internals later
// without touching callers.
class Auth {
public:
    // Loads the shared token from config and, if devicesFile is non-empty
    // and exists, loads per-device credentials from it. Throws
    // std::runtime_error if devicesFile exists but is not valid JSON.
    static Auth load(const Config& config);

    // Returns the calling identity if the given bearer token (already
    // extracted from the Authorization header, without the "Bearer "
    // prefix) is valid and not revoked, or std::nullopt if it is not.
    //
    // The identity is the device_id for a per-device token, or the fixed
    // string "shared-token" for the shared dev token. IMPORTANT: everyone
    // using the shared token is therefore the SAME identity — there is no
    // isolation between callers in shared-token-only mode. Real per-user
    // isolation requires configuring devices.json (see docs/SETUP.md).
    // This identity is what job ownership is checked against (see
    // JobManager::getJobForOwner) — never skip calling this in favor of
    // the old bool-returning check.
    std::optional<std::string> authorize(const std::string& bearerToken) const;

    // Extracts the bearer token from a raw "Authorization" header value.
    // Returns empty string if the header is missing or malformed.
    static std::string extractBearerToken(const std::string& authorizationHeader);

    // True if at least one usable credential exists (the shared dev token,
    // or a non-revoked device token). main.cpp refuses to start the API
    // if this is false — an API server that would reject every single
    // request is worse than one that fails fast at startup with a clear
    // message. See scripts/run.sh, which auto-generates a token so this
    // should never actually trigger for anyone using it.
    bool hasAnyCredential() const;

    // Admin authorization is deliberately separate from authorize() above:
    // there is exactly one admin secret (PCSERVER_ADMIN_TOKEN), not a
    // per-device identity — the admin GUI is a single-operator tool, not a
    // multi-user surface. Returns false if adminToken is empty (never
    // silently "authorize" everyone just because nothing is configured —
    // see main.cpp, which doesn't start the admin server at all in that
    // case).
    bool isAdminAuthorized(const std::string& bearerToken) const;

private:
    std::string sharedToken_;
    std::string adminToken_;
    std::vector<DeviceCredential> devices_;
};

} // namespace pcserver
