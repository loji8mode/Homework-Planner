#pragma once
#include <chrono>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_map>

struct sqlite3;

namespace pcserver {

std::string secureToken();
std::string secretDigest(const std::string& value);

class Installations {
public:
    explicit Installations(const std::string& file);
    ~Installations();
    Installations(const Installations&) = delete;
    Installations& operator=(const Installations&) = delete;

    struct Reply {
        int status;
        std::string accessToken;
    };
    static constexpr int accessSeconds = 900;
    Reply issue(const std::string& id, const std::string& secret, bool canEnroll, bool allowPending = false);
    std::optional<std::string> authorize(const std::string& token);

private:
    using Clock = std::chrono::steady_clock;
    struct Access {
        std::string hash;
        Clock::time_point expires;
        Clock::time_point issued;
    };
    sqlite3* db_ = nullptr;
    std::mutex mutex_;
    Clock::time_point window_{};
    unsigned attempts_ = 0;
    unsigned admissions_ = 0;
    std::unordered_map<std::string, Access> access_;
};

} // namespace pcserver
