#include "Installations.h"
#include <openssl/crypto.h>
#include <openssl/rand.h>
#include <openssl/sha.h>
#include <sqlite3.h>
#include <array>
#include <ctime>
#include <memory>
#include <stdexcept>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>

namespace pcserver {
namespace {

std::string hex(const unsigned char* data, size_t len) {
    static constexpr char digits[] = "0123456789abcdef";
    std::string output;
    output.reserve(len * 2);
    for (size_t i = 0; i < len; ++i) {
        output += digits[data[i] >> 4];
        output += digits[data[i] & 15];
    }
    return output;
}

bool lowercaseHex(const std::string& value, size_t size) {
    return value.size() == size && value.find_first_not_of("0123456789abcdef") == std::string::npos;
}

using Statement = std::unique_ptr<sqlite3_stmt, decltype(&sqlite3_finalize)>;
Statement statement(sqlite3* db, const char* sql) {
    sqlite3_stmt* raw = nullptr;
    if (sqlite3_prepare_v2(db, sql, -1, &raw, nullptr) != SQLITE_OK) {
        throw std::runtime_error("Installation database query failed");
    }
    return Statement(raw, sqlite3_finalize);
}
void bindText(sqlite3_stmt* query, int index, const std::string& value) {
    sqlite3_bind_text(query, index, value.c_str(), static_cast<int>(value.size()), SQLITE_TRANSIENT);
}
}

std::string secureToken() {
    std::array<unsigned char, 32> bytes{};
    if (RAND_bytes(bytes.data(), bytes.size()) != 1) {
        throw std::runtime_error("Secure random generator unavailable");
    }
    return hex(bytes.data(), bytes.size());
}

std::string secretDigest(const std::string& input) {
    std::array<unsigned char, SHA256_DIGEST_LENGTH> bytes{};
    SHA256(reinterpret_cast<const unsigned char*>(input.data()), input.size(), bytes.data());
    return hex(bytes.data(), bytes.size());
}

Installations::Installations(const std::string& file) {
    if (file.empty()) return;
    const int fd = ::open(file.c_str(), O_CREAT | O_RDONLY | O_CLOEXEC | O_NOFOLLOW, 0600);
    struct stat info{};
    const bool safe = fd >= 0 && ::fstat(fd, &info) == 0 && S_ISREG(info.st_mode)
        && info.st_uid == ::geteuid() && (info.st_mode & 0077) == 0;
    if (fd >= 0) ::close(fd);
    if (!safe) throw std::runtime_error("Installation database requires a private regular file");
    if (sqlite3_open_v2(file.c_str(), &db_, SQLITE_OPEN_READWRITE, nullptr) != SQLITE_OK ||
        sqlite3_exec(db_, "CREATE TABLE IF NOT EXISTS installations ("
            "id TEXT PRIMARY KEY, digest TEXT NOT NULL, expires INTEGER NOT NULL, "
            "revoked INTEGER NOT NULL DEFAULT 0);"
            "CREATE TABLE IF NOT EXISTS pending_installations ("
            "id TEXT PRIMARY KEY, digest TEXT NOT NULL, expires INTEGER NOT NULL)",
            nullptr, nullptr, nullptr) != SQLITE_OK) {
        sqlite3_close(db_);
        throw std::runtime_error("Could not initialize installation database");
    }
    sqlite3_busy_timeout(db_, 1000);
}

Installations::~Installations() {
    sqlite3_close(db_);
}

Installations::Reply Installations::issue(const std::string& id, const std::string& secret,
                                          bool canEnroll, bool allowPending) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!db_) return {403, {}};
    if (!lowercaseHex(id, 32) || !lowercaseHex(secret, 64)) return {400, {}};
    const auto now = Clock::now();
    if (now >= window_) {
        window_ = now + std::chrono::minutes(1);
        attempts_ = 0;
        admissions_ = 0;
    }

    const auto digest = secretDigest(secret);
    const auto epoch = std::time(nullptr);
    auto lookup = statement(db_, "SELECT digest, expires, revoked FROM installations WHERE id = ?");
    bindText(lookup.get(), 1, id);
    const auto found = sqlite3_step(lookup.get());
    if (found == SQLITE_ROW &&
        sqlite3_column_bytes(lookup.get(), 0) == 64 &&
        CRYPTO_memcmp(sqlite3_column_text(lookup.get(), 0), digest.data(), 64) == 0) {
        if (sqlite3_column_int(lookup.get(), 2) != 0 ||
            sqlite3_column_int64(lookup.get(), 1) <= epoch) return {401, {}};
    } else {
        if (attempts_ >= 30) return {429, {}};
        ++attempts_;
        if (found == SQLITE_ROW) return {401, {}};
        if (found != SQLITE_DONE) return {503, {}};
        lookup.reset();

        if (!canEnroll && allowPending) {
            auto pending = statement(db_, "SELECT digest FROM pending_installations WHERE id=? AND expires>?");
            bindText(pending.get(), 1, id);
            sqlite3_bind_int64(pending.get(), 2, epoch);
            const auto queued = sqlite3_step(pending.get());
            if (queued == SQLITE_ROW) {
                const auto matches = sqlite3_column_bytes(pending.get(), 0) == 64 &&
                    CRYPTO_memcmp(sqlite3_column_text(pending.get(), 0), digest.data(), 64) == 0;
                return {matches ? 202 : 401, {}};
            }
            if (queued != SQLITE_DONE) return {503, {}};
            if (admissions_ >= 4) return {429, {}};
            ++admissions_;
            pending.reset();
            auto prune = statement(db_, "DELETE FROM pending_installations WHERE expires<=?");
            sqlite3_bind_int64(prune.get(), 1, epoch);
            if (sqlite3_step(prune.get()) != SQLITE_DONE) return {503, {}};
            auto insert = statement(db_, "INSERT OR IGNORE INTO pending_installations (id,digest,expires) "
                "SELECT ?,?,? WHERE (SELECT COUNT(*) FROM pending_installations) < 32 "
                "AND NOT EXISTS (SELECT 1 FROM installations WHERE id=?)");
            bindText(insert.get(), 1, id);
            bindText(insert.get(), 2, digest);
            sqlite3_bind_int64(insert.get(), 3, epoch + 86400);
            bindText(insert.get(), 4, id);
            if (sqlite3_step(insert.get()) != SQLITE_DONE) return {503, {}};
            return {sqlite3_changes(db_) == 1 ? 202 : 429, {}};
        }

        if (!canEnroll) return {403, {}};
        auto insert = statement(db_, "INSERT INTO installations (id,digest,expires) "
            "SELECT ?,?,? WHERE (SELECT COUNT(*) FROM installations) < 128");
        bindText(insert.get(), 1, id);
        bindText(insert.get(), 2, digest);
        sqlite3_bind_int64(insert.get(), 3, epoch + 90LL * 86400);
        if (sqlite3_step(insert.get()) != SQLITE_DONE) return {503, {}};
        if (sqlite3_changes(db_) == 0) return {429, {}};
    }

    const auto previous = access_.find(id);
    if (previous != access_.end() && now - previous->second.issued < std::chrono::seconds(10)) {
        return {429, {}};
    }
    const std::string token = "installation." + id + "." + secureToken();
    access_[id] = {secretDigest(token), now + std::chrono::seconds(accessSeconds), now};
    return {200, token};
}

std::optional<std::string> Installations::authorize(const std::string& token) {
    constexpr size_t prefix = 13;
    if (!db_ || token.size() != prefix + 32 + 1 + 64 || token.compare(0, prefix, "installation.") != 0) {
        return std::nullopt;
    }
    const auto id = token.substr(prefix, 32);
    std::lock_guard<std::mutex> lock(mutex_);
    const auto entry = access_.find(id);
    if (entry == access_.end() || entry->second.expires <= Clock::now()) return std::nullopt;
    const auto digest = secretDigest(token);
    if (CRYPTO_memcmp(entry->second.hash.data(), digest.data(), 64) != 0) return std::nullopt;
    auto query = statement(db_, "SELECT 1 FROM installations WHERE id=? AND revoked=0 AND expires>?");
    bindText(query.get(), 1, id);
    sqlite3_bind_int64(query.get(), 2, std::time(nullptr));
    if (sqlite3_step(query.get()) != SQLITE_ROW) return std::nullopt;
    return "install:" + id;
}

} // namespace pcserver
