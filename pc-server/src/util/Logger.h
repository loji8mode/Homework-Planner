#pragma once
#include <string>
#include <mutex>
#include <fstream>
#include <memory>
#include <deque>
#include <vector>

namespace pcserver {

enum class LogLevel { Debug = 0, Info = 1, Warn = 2, Error = 3 };

LogLevel parseLogLevel(const std::string& s); // defaults to Info on unknown

// Simple thread-safe leveled logger to stdout and/or a file.
// Never pass secrets (tokens, passwords, raw Telegram credentials) to log();
// callers are responsible for redacting before logging, but as a defensive
// second layer, log() also masks anything that looks like "Bearer <token>"
// or a "token"/"password"/"secret" JSON field value.
//
// Also keeps a small in-memory ring buffer of recently-formatted lines
// (independent of PCSERVER_LOG_FILE — works even if you never configure a
// log file), so the admin dashboard's log viewer has something to show
// without tailing a file. Bounded (see kRingBufferCapacity) so it can never
// grow unbounded memory usage.
class Logger {
public:
    static Logger& instance();

    void configure(LogLevel level, const std::string& logFilePath);

    void log(LogLevel level, const std::string& component, const std::string& message);

    void debug(const std::string& component, const std::string& message) { log(LogLevel::Debug, component, message); }
    void info(const std::string& component, const std::string& message)  { log(LogLevel::Info, component, message); }
    void warn(const std::string& component, const std::string& message)  { log(LogLevel::Warn, component, message); }
    void error(const std::string& component, const std::string& message) { log(LogLevel::Error, component, message); }

    // Returns up to `maxLines` most recent formatted log lines (oldest
    // first), regardless of the configured minimum log level — the ring
    // buffer records everything passed to log() so a caller can switch to
    // a more verbose view without having to reconfigure and lose history.
    std::vector<std::string> recentLines(size_t maxLines) const;

private:
    Logger() = default;
    static constexpr size_t kRingBufferCapacity = 1000;

    LogLevel minLevel_ = LogLevel::Info;
    mutable std::mutex mutex_;
    std::unique_ptr<std::ofstream> fileStream_;
    std::deque<std::string> ringBuffer_;
};

// Redacts obvious secrets from a free-form string before logging.
std::string redactSecrets(const std::string& input);

} // namespace pcserver
