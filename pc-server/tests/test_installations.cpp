#include "testing.h"
#include "../src/auth/Installations.h"
#include "../src/jobs/EphemeralJobs.h"
#include <sqlite3.h>
#include <future>
#include <filesystem>

using namespace pcserver;

TEST_CASE("private enrollment and renewal survive restart and administrator revocation") {
    const auto dir = testing::freshTempDir("installations");
    std::filesystem::create_directories(dir);
    const auto file = dir + "/credentials.sqlite";
    const std::string id(32, 'a'), second(32, 'b');
    const auto secret = secureToken();
    std::string oldToken;
    {
        Installations off("");
        REQUIRE_EQ(off.issue(id, secret, true).status, 403);
        Installations store(file);
        REQUIRE_EQ(store.issue(id, secret, false).status, 403);
        const auto first = store.issue(id, secret, true);
        REQUIRE_EQ(first.status, 200);
        oldToken = first.accessToken;
        REQUIRE_EQ(*store.authorize(oldToken), "install:" + id);
        REQUIRE_EQ(store.issue(id, secureToken(), true).status, 401);
        const auto other = store.issue(second, secureToken(), true);
        REQUIRE_EQ(other.status, 200);
        REQUIRE_EQ(*store.authorize(other.accessToken), "install:" + second);
    }
    Installations reopened(file);
    REQUIRE(!reopened.authorize(oldToken));
    const auto newToken = reopened.issue(id, secret, false);
    REQUIRE_EQ(newToken.status, 200);
    REQUIRE_EQ(*reopened.authorize(newToken.accessToken), "install:" + id);
    sqlite3* admin = nullptr;
    REQUIRE_EQ(sqlite3_open(file.c_str(), &admin), SQLITE_OK);
    REQUIRE_EQ(sqlite3_exec(admin, "UPDATE installations SET revoked=1", nullptr, nullptr, nullptr), SQLITE_OK);
    sqlite3_close(admin);
    REQUIRE(!reopened.authorize(newToken.accessToken));
    REQUIRE_EQ(reopened.issue(id, secret, true).status, 401);
}

TEST_CASE("credential issue has a global registration and renewal work limit") {
    const auto dir = testing::freshTempDir("installation-rate");
    std::filesystem::create_directories(dir);
    Installations store(dir + "/credentials.sqlite");
    const std::string id(32, '1');
    const auto secret = secureToken();
    for (unsigned i = 0; i < 30; ++i) {
        REQUIRE_EQ(store.issue(id, secret, false).status, 403);
    }
    REQUIRE_EQ(store.issue(id, secret, true).status, 429);
}

TEST_CASE("Telegram jobs return asynchronously, isolate owners, deduplicate and bound the queue") {
    std::promise<void> unblock;
    auto wait = unblock.get_future().share();
    EphemeralJobs jobs;
    const auto slow = [wait] {
        // Bounded even if an assertion fails before releasing the worker.
        wait.wait_for(std::chrono::milliseconds(400));
        return HttpResponse::json(200, R"({"proposals":[]})");
    };
    const auto a = jobs.submit("alice", "one", slow);
    REQUIRE(a);
    REQUIRE(jobs.submit("alice", "one", slow) == a);
    REQUIRE(jobs.submit("alice", "two", slow));
    REQUIRE(!jobs.submit("alice", "three", slow));
    REQUIRE(!jobs.get("bob", *a));
    REQUIRE_EQ(jobs.get("alice", *a)->status, 202);
    for (const auto* owner : {"bob", "carol", "dana"}) {
        REQUIRE(jobs.submit(owner, "one", slow));
        REQUIRE(jobs.submit(owner, "two", slow));
    }
    REQUIRE(!jobs.submit("eve", "one", slow));
    unblock.set_value();
    for (auto i = 0; i < 80 && jobs.get("alice", *a)->status == 202; ++i) {
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    REQUIRE_EQ(jobs.get("alice", *a)->status, 200);
    REQUIRE(!jobs.get("bob", *a));
}

TEST_CASE("public pending proof is separate from an approved credential and renewals survive admission abuse") {
    const auto dir = testing::freshTempDir("pending-approval");
    std::filesystem::create_directories(dir);
    const auto path = dir + "/credentials.sqlite";
    Installations store(path);
    const std::string pending(32, 'c');
    const auto proof = secureToken();
    REQUIRE_EQ(store.issue(pending, proof, false, true).status, 202);
    REQUIRE_EQ(store.issue(pending, secureToken(), false, true).status, 401);
    REQUIRE_EQ(store.issue(pending, proof, false, true).status, 202);

    for (const char marker : {'d', 'e', 'f'}) {
        REQUIRE_EQ(store.issue(std::string(32, marker), secureToken(), false, true).status, 202);
    }
    REQUIRE_EQ(store.issue(std::string(32, '0'), secureToken(), false, true).status, 429);

    sqlite3* admin = nullptr;
    REQUIRE_EQ(sqlite3_open(path.c_str(), &admin), SQLITE_OK);
    REQUIRE_EQ(sqlite3_exec(admin, "INSERT INTO installations (id,digest,expires) "
        "SELECT id,digest,expires FROM pending_installations WHERE id LIKE 'c%';"
        "DELETE FROM pending_installations WHERE id LIKE 'c%';", nullptr, nullptr, nullptr), SQLITE_OK);
    sqlite3_close(admin);

    for (int index = 0; index < 35; ++index) {
        store.issue(std::string(32, 'a'), secureToken(), false, true);
    }
    const auto authorized = store.issue(pending, proof, false, true);
    REQUIRE_EQ(authorized.status, 200);
    REQUIRE_EQ(*store.authorize(authorized.accessToken), "install:" + pending);
    REQUIRE_EQ(store.issue(pending, proof, false, true).status, 429);
}
