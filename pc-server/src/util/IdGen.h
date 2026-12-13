#pragma once
#include <string>

namespace pcserver {

// Generates a random, URL-safe, sufficiently unique identifier.
// Not a cryptographic secret generator by itself; fine for job IDs.
// Format: <hex-timestamp>-<hex-random>
std::string generateId(const std::string& prefix = "");

} // namespace pcserver
