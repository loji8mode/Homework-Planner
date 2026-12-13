#include "IdGen.h"
#include <random>
#include <sstream>
#include <iomanip>
#include <chrono>

namespace pcserver {

std::string generateId(const std::string& prefix) {
    static thread_local std::random_device rd;
    static thread_local std::mt19937_64 gen(rd());
    std::uniform_int_distribution<uint64_t> dist;

    auto now = std::chrono::system_clock::now().time_since_epoch();
    uint64_t millis = std::chrono::duration_cast<std::chrono::milliseconds>(now).count();
    uint64_t r1 = dist(gen);
    uint64_t r2 = dist(gen);

    std::ostringstream oss;
    if (!prefix.empty()) oss << prefix << "-";
    oss << std::hex << std::setfill('0')
        << std::setw(12) << millis << "-"
        << std::setw(16) << r1 << std::setw(16) << r2;
    return oss.str();
}

} // namespace pcserver
