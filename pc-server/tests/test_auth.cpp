#include "testing.h"
#include "../src/auth/Auth.h"
#include "../src/config/Config.h"
#include <fstream>

using namespace pcserver;

TEST_CASE("shared token from config authorizes as the 'shared-token' identity") {
    Config c;
    c.authToken = "dev-secret";
    c.devicesFile = ""; // no per-device file
    Auth auth = Auth::load(c);
    auto id = auth.authorize("dev-secret");
    REQUIRE(id.has_value());
    REQUIRE_EQ(*id, std::string("shared-token"));
    REQUIRE(!auth.authorize("wrong-token").has_value());
}

TEST_CASE("empty bearer token is never authorized, even with empty configured token") {
    Config c;
    c.authToken = "";
    c.devicesFile = "";
    Auth auth = Auth::load(c);
    REQUIRE(!auth.authorize("").has_value());
}

TEST_CASE("per-device token authorizes as that device's own identity") {
    std::string path = "/tmp/pcserver_test_devices.json";
    {
        std::ofstream f(path);
        f << R"({"devices":[{"device_id":"phone-a","token":"tok-a","revoked":false},)"
             R"({"device_id":"phone-b","token":"tok-b","revoked":true}]})";
    }
    Config c;
    c.authToken = "";
    c.devicesFile = path;
    Auth auth = Auth::load(c);

    auto idA = auth.authorize("tok-a");
    REQUIRE(idA.has_value());
    REQUIRE_EQ(*idA, std::string("phone-a"));

    // revoked device token must never authorize, regardless of identity.
    REQUIRE(!auth.authorize("tok-b").has_value());
}

TEST_CASE("extractBearerToken parses a well-formed header") {
    auto t = Auth::extractBearerToken("Bearer abc123");
    REQUIRE_EQ(t, std::string("abc123"));
}

TEST_CASE("extractBearerToken rejects a malformed header") {
    REQUIRE_EQ(Auth::extractBearerToken("Basic abc123"), std::string(""));
    REQUIRE_EQ(Auth::extractBearerToken(""), std::string(""));
    REQUIRE_EQ(Auth::extractBearerToken("Bearer"), std::string(""));
}

TEST_CASE("isAdminAuthorized accepts only the configured admin token") {
    Config c;
    c.authToken = "mobile-token"; // distinct from admin — must never cross-authorize
    c.adminToken = "admin-secret";
    c.devicesFile = "";
    Auth auth = Auth::load(c);

    REQUIRE(auth.isAdminAuthorized("admin-secret"));
    REQUIRE(!auth.isAdminAuthorized("mobile-token")); // the mobile token must NOT work as admin
    REQUIRE(!auth.isAdminAuthorized("wrong"));
    REQUIRE(!auth.isAdminAuthorized(""));
}

TEST_CASE("isAdminAuthorized always rejects when no admin token is configured, "
          "even an empty bearer token") {
    Config c;
    c.authToken = "mobile-token";
    c.adminToken = ""; // admin GUI disabled
    c.devicesFile = "";
    Auth auth = Auth::load(c);

    REQUIRE(!auth.isAdminAuthorized(""));
    REQUIRE(!auth.isAdminAuthorized("mobile-token"));
    REQUIRE(!auth.isAdminAuthorized("anything"));
}
