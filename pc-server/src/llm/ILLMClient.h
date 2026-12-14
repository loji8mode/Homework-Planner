#pragma once
#include <string>

namespace pcserver {

struct LlmCompletionRequest {
    std::string prompt;       // already-built context (see ContextBuilder)
    std::string jsonSchema;   // JSON Schema (as a JSON string) the output must satisfy
    int maxOutputTokens = 2048;
    double temperature = 0.2; // low temperature: this is extraction, not creative generation
    std::string systemPrompt;
};

struct LlmCompletionResult {
    bool ok = false;
    bool unavailable = false; // could not reach the backend at all
    bool timedOut = false;
    std::string rawOutputText; // raw text the model produced (expected to be JSON)
    std::string errorMessage;
};

// Abstraction over "some local model server that takes a prompt + JSON
// schema and returns JSON text". The rest of the application only depends
// on this interface, never on llama.cpp/llama-server specifics directly —
// see LlamaServerClient for the concrete implementation, and docs/ARCHITECTURE.md
// for why this indirection exists (swapping models/backends later).
class ILLMClient {
public:
    virtual ~ILLMClient() = default;
    virtual LlmCompletionResult complete(const LlmCompletionRequest& request) const = 0;
    virtual bool isAvailable() const = 0;
};

} // namespace pcserver
