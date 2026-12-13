#include "Logger.h"
#include <iostream>
#include <chrono>
#include <iomanip>
#include <sstream>
#include <regex>
#include <algorithm>

namespace pcserver {

LogLevel parseLogLevel(const std::string& s) {
    std::string low = s;
    std::transform(low.begin(), low.end(), low.begin(), ::tolower);
    if (low == "debug") return LogLevel::Debug;
    if (low == "info") return LogLevel::Info;
    if (low == "warn" || low == "warning") return LogLevel::Warn;
    if (low == "error") return LogLevel::Error;
    return LogLevel::Info;
}

static const char* levelName(LogLevel l) {
    switch (l) {
        case LogLevel::Debug: return "DEBUG";
        case LogLevel::Info:  return "INFO";
        case LogLevel::Warn:  return "WARN";
        case LogLevel::Error: return "ERROR";
    }
    return "?";
}

Logger& Logger::instance() {
    static Logger inst;
    return inst;
}

void Logger::configure(LogLevel level, const std::string& logFilePath) {
    std::lock_guard<std::mutex> lock(mutex_);
    minLevel_ = level;
    if (!logFilePath.empty()) {
        fileStream_ = std::make_unique<std::ofstream>(logFilePath, std::ios::app);
        if (!fileStream_->is_open()) {
            std::cerr << "[Logger] failed to open log file: " << logFilePath << std::endl;
            fileStream_.reset();
        }
    }
}

std::string redactSecrets(const std::string& input) {
    std::string out = input;
    // "Bearer <token>" -> "Bearer [REDACTED]"
    static const std::regex bearerRe(R"(Bearer\s+[A-Za-z0-9\-_.=]+)", std::regex::icase);
    out = std::regex_replace(out, bearerRe, "Bearer [REDACTED]");
    // "token": "...", "password": "...", "secret": "...", "authorization": "..."
    static const std::regex fieldRe(
        R"re(("(?:token|password|secret|authorization|api_key|access_token)"\s*:\s*)"([^"]*)")re",
        std::regex::icase);
    out = std::regex_replace(out, fieldRe, "$1\"[REDACTED]\"");
    return out;
}

void Logger::log(LogLevel level, const std::string& component, const std::string& message) {
    auto now = std::chrono::system_clock::now();
    auto t = std::chrono::system_clock::to_time_t(now);
    std::tm tmBuf{};
    localtime_r(&t, &tmBuf);
    std::ostringstream ts;
    ts << std::put_time(&tmBuf, "%Y-%m-%dT%H:%M:%S");

    std::string safeMessage = redactSecrets(message);

    std::ostringstream line;
    line << "[" << ts.str() << "] [" << levelName(level) << "] [" << component << "] " << safeMessage;
    std::string lineStr = line.str();

    std::lock_guard<std::mutex> lock(mutex_);

    // The ring buffer records every line regardless of minLevel_, so
    // switching the dashboard to a more verbose view doesn't lose history
    // that was already suppressed from stdout/file at the configured level.
    ringBuffer_.push_back(lineStr);
    if (ringBuffer_.size() > kRingBufferCapacity) ringBuffer_.pop_front();

    if (level < minLevel_) return;

    std::ostream& out = (level >= LogLevel::Warn) ? std::cerr : std::cout;
    out << lineStr << std::endl;
    if (fileStream_ && fileStream_->is_open()) {
        (*fileStream_) << lineStr << std::endl;
        fileStream_->flush();
    }
}

std::vector<std::string> Logger::recentLines(size_t maxLines) const {
    std::lock_guard<std::mutex> lock(mutex_);
    if (maxLines >= ringBuffer_.size()) {
        return std::vector<std::string>(ringBuffer_.begin(), ringBuffer_.end());
    }
    return std::vector<std::string>(ringBuffer_.end() - static_cast<long>(maxLines), ringBuffer_.end());
}

} // namespace pcserver
