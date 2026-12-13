#include "Auth.h"
#include "../util/Logger.h"
#include <nlohmann/json.hpp>
#include <fstream>
#include <sstream>
#include <openssl/crypto.h>

namespace pcserver {

using json = nlohmann::json;

namespace {
bool equalToken(const std::string& expected, const std::string& actual) {
    return expected.size() == actual.size() &&
        CRYPTO_memcmp(expected.data(), actual.data(), expected.size()) == 0;
}
}

Auth Auth::load(const Config& config) {
    Auth auth;
    auth.sharedToken_ = config.authToken;
    auth.adminToken_ = config.adminToken;

    if (!config.devicesFile.empty()) {
        std::ifstream f(config.devicesFile);
        if (f.good()) {
            json j;
            try {
                f >> j;
            } catch (const std::exception& e) {
                throw std::runtime_error("Failed to parse devices file '" + config.devicesFile +
                                          "': " + e.what());
            }
            if (j.contains("devices") && j["devices"].is_array()) {
                for (const auto& d : j["devices"]) {
                    DeviceCredential cred;
                    cred.deviceId = d.value("device_id", "");
                    cred.token = d.value("token", "");
                    cred.revoked = d.value("revoked", false);
                    if (!cred.token.empty()) {
                        auth.devices_.push_back(std::move(cred));
                    }
                }
            }
            Logger::instance().info("Auth", "loaded " + std::to_string(auth.devices_.size()) +
                                     " device credential(s) from " + config.devicesFile);
        } else {
            Logger::instance().debug("Auth", "devices file not present, skipping: " + config.devicesFile);
        }
    }

    return auth;
}

std::string Auth::extractBearerToken(const std::string& authorizationHeader) {
    const std::string prefix = "Bearer ";
    if (authorizationHeader.size() <= prefix.size()) return "";
    if (authorizationHeader.compare(0, prefix.size(), prefix) != 0) return "";
    return authorizationHeader.substr(prefix.size());
}

std::optional<std::string> Auth::authorize(const std::string& bearerToken) const {
    if (bearerToken.empty()) return std::nullopt;

    if (!sharedToken_.empty() && equalToken(sharedToken_, bearerToken)) {
        return std::string("shared-token");
    }
    for (const auto& d : devices_) {
        if (!d.revoked && equalToken(d.token, bearerToken)) {
            return d.deviceId.empty() ? std::string("unnamed-device") : d.deviceId;
        }
    }
    return std::nullopt;
}

bool Auth::hasAnyCredential() const {
    if (!sharedToken_.empty()) return true;
    for (const auto& d : devices_) {
        if (!d.revoked && !d.token.empty()) return true;
    }
    return false;
}

bool Auth::isAdminAuthorized(const std::string& bearerToken) const {
    if (bearerToken.empty() || adminToken_.empty()) return false;
    return equalToken(adminToken_, bearerToken);
}

} // namespace pcserver
