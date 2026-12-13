#pragma once
#include "ILLMClient.h"
#include <string>
#include <optional>

namespace pcserver {

// Talks to llama-server's OpenAI-compatible /v1/chat/completions endpoint
// using response_format.json_schema for constrained generation (llama.cpp
// converts the schema to a GBNF grammar internally). We never link against
// llama.cpp internals directly — only this stable local HTTP API — so the
// model/backend can be swapped later (see docs/ARCHITECTURE.md).
//
// Requests are made with stream=true. This is deliberate, not cosmetic: our
// HTTP client's timeout (see HttpClient.h) applies per socket-read, not to
// the request as a whole. In non-streaming mode llama-server sends nothing
// at all until the full response — prompt processing *and* the entire
// generation — is ready, so a single flat timeout has to cover the whole,
// unpredictable duration (this is what caused spurious llm_timeout failures
// on slow CPU inference — see docs/ARCHITECTURE.md "Timeout semantics").
// With streaming, tokens arrive incrementally, so the timeout only has to
// cover the *largest gap* between chunks (worst case: prompt processing,
// before the first token) — a long but steadily-progressing generation
// never times out, only a genuinely stuck one does.
class LlamaServerClient : public ILLMClient {
public:
    explicit LlamaServerClient(std::string baseUrl, int connectTimeoutMs, int readTimeoutMs,
                               std::string model = {}, std::string apiKey = {});

    LlmCompletionResult complete(const LlmCompletionRequest& request) const override;
    bool isAvailable() const override;

private:
    std::string baseUrl_;
    int connectTimeoutMs_;
    int readTimeoutMs_;
    std::string model_;
    std::string apiKey_;
};

// Parses an OpenAI-style Server-Sent-Events chat-completion stream (a
// sequence of "data: {json}" lines terminated by "data: [DONE]") and
// concatenates every choices[0].delta.content fragment in order.
//
// Returns std::nullopt if `rawBody` contains no recognizable "data:" lines
// at all (i.e. this wasn't an SSE stream — e.g. llama-server returned a
// plain JSON error body instead). Returns the concatenated text (possibly
// empty) otherwise, even if the stream was truncated before "[DONE]" —
// that's still worth surfacing to schema validation, which will report a
// clear "not valid JSON" error rather than masking it as a parse failure
// here. Exposed (not static) for direct unit testing — see
// tests/test_llama_server_client.cpp.
std::optional<std::string> accumulateSseDeltaContent(const std::string& rawBody);

} // namespace pcserver
