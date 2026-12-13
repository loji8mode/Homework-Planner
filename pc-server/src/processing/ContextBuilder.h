#pragma once
#include <string>
#include "RequestValidator.h"

namespace pcserver {

// Builds the clean, explicitly-sectioned prompt sent to the LLM from a
// NormalizedRequest. The LLM never sees raw, un-normalized request JSON —
// all protocol-specific structure is handled here in plain C++, per the
// "Context handling" requirement.
class ContextBuilder {
public:
    // maxContextTokens is used only to decide how much raw text to include
    // (a coarse chars-per-token heuristic — see truncation note in .cpp);
    // llama-server enforces the real context limit.
    explicit ContextBuilder(int maxContextTokens);

    std::string build(const NormalizedRequest& req) const;

private:
    int maxContextTokens_;
};

} // namespace pcserver
