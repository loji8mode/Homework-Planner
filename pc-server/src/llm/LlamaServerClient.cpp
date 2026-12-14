#include "LlamaServerClient.h"
#include "HttpClient.h"
#include "../util/Logger.h"
#include <nlohmann/json.hpp>
#include <algorithm>
#include <sstream>

namespace pcserver {

using json = nlohmann::json;

std::optional<std::string> accumulateSseDeltaContent(const std::string& rawBody) {
    std::istringstream lines(rawBody);
    std::string line;
    std::string accumulated;
    bool sawAnyDataLine = false;
    bool sawDone = false;

    while (std::getline(lines, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.empty()) continue;

        const std::string prefix = "data:";
        if (line.compare(0, prefix.size(), prefix) != 0) continue; // ignore "event:", comments, etc.

        sawAnyDataLine = true;
        std::string payload = line.substr(prefix.size());
        size_t firstNonSpace = payload.find_first_not_of(' ');
        payload = firstNonSpace == std::string::npos ? "" : payload.substr(firstNonSpace);

        if (payload == "[DONE]") {
            sawDone = true;
            break;
        }

        try {
            json chunk = json::parse(payload);
            if (chunk.contains("choices") && chunk["choices"].is_array() && !chunk["choices"].empty()) {
                const auto& choice0 = chunk["choices"][0];
                if (choice0.contains("delta") && choice0["delta"].contains("content") &&
                    choice0["delta"]["content"].is_string()) {
                    accumulated += choice0["delta"]["content"].get<std::string>();
                }
            }
        } catch (const std::exception&) {
            // A single malformed chunk shouldn't discard everything gathered
            // so far; SchemaValidator will reject the final result if this
            // caused meaningful content to be lost.
            continue;
        }
    }

    if (!sawAnyDataLine) return std::nullopt;
    (void)sawDone; // truncated-but-nonempty streams are still surfaced, per header doc
    return accumulated;
}

LlamaServerClient::LlamaServerClient(std::string baseUrl, int connectTimeoutMs, int readTimeoutMs,
                                     std::string model, std::string apiKey)
    : baseUrl_(std::move(baseUrl)), connectTimeoutMs_(connectTimeoutMs),
      readTimeoutMs_(readTimeoutMs), model_(std::move(model)), apiKey_(std::move(apiKey)) {
    while (!baseUrl_.empty() && baseUrl_.back() == '/') baseUrl_.pop_back();
    if (baseUrl_.size() >= 3 && baseUrl_.compare(baseUrl_.size() - 3, 3, "/v1") == 0) {
        baseUrl_.resize(baseUrl_.size() - 3);
    }
}

bool LlamaServerClient::isAvailable() const {
    const auto path = model_.empty() ? "/health" : "/v1/models";
    auto result = HttpClient::getJson(baseUrl_ + path, std::min(connectTimeoutMs_, 1000), 1500, apiKey_);
    if (!result.ok || result.status != 200) return false;
    if (model_.empty()) return true;

    const auto listing = json::parse(result.body, nullptr, false);
    if (!listing.is_object() || !listing.contains("data") || !listing["data"].is_array()) return false;
    return std::any_of(listing["data"].begin(), listing["data"].end(), [this](const json& item) {
        return item.is_object() && item.contains("id") && item["id"] == model_;
    });
}

LlmCompletionResult LlamaServerClient::complete(const LlmCompletionRequest& request) const {
    LlmCompletionResult result;

    json schemaJson;
    try {
        schemaJson = json::parse(request.jsonSchema);
    } catch (const std::exception& e) {
        result.errorMessage = std::string("Internal error: invalid schema passed to LLM client: ") + e.what();
        return result;
    }

    json body = {
        {"messages", json::array({
            {{"role", "user"}, {"content", request.prompt}}
        })},
        {"temperature", request.temperature},
        {"max_tokens", request.maxOutputTokens},
        // Streamed on purpose — see the class comment in LlamaServerClient.h
        // ("Timeout semantics"): this is what turns our client's flat
        // per-read timeout into an effective idle timeout instead of a cap
        // on total request duration.
        {"stream", true},
        // Extraction, not conversation: ask the chat template to skip any
        // <think>...</think> reasoning phase (Qwen3-family templates honor
        // this). This is a request-level hint, not a guarantee — some
        // llama-server/template combinations still emit reasoning tokens
        // before the constrained JSON output, wasting context and CPU
        // time. If that happens with your build, add --reasoning-budget 0
        // to the llama-server launch flags (see docs/SETUP.md); that flag
        // is a stronger, server-side override.
        {"chat_template_kwargs", {{"enable_thinking", false}}},
        {"response_format", {
            {"type", "json_schema"},
            {"json_schema", {
                {"name", "extraction_result"},
                {"strict", true},
                {"schema", schemaJson}
            }}
        }}
    };

    if (!request.systemPrompt.empty()) {
        body["messages"].insert(body["messages"].begin(), json{{"role","system"},{"content",request.systemPrompt}});
    }
    if (!model_.empty()) body["model"] = model_;

    auto httpResult = HttpClient::postJson(baseUrl_ + "/v1/chat/completions", body.dump(),
                                            connectTimeoutMs_, readTimeoutMs_, apiKey_);

    if (!httpResult.ok) {
        result.unavailable = !httpResult.timedOut;
        result.timedOut = httpResult.timedOut;
        result.errorMessage = httpResult.errorMessage.empty()
            ? "Failed to reach llama-server"
            : httpResult.errorMessage;
        return result;
    }

    if (httpResult.status < 200 || httpResult.status >= 300) {
        result.errorMessage = "llama-server returned HTTP " + std::to_string(httpResult.status) + ".";
        return result;
    }

    if (httpResult.body.find("\"finish_reason\":\"length\"") != std::string::npos ||
        httpResult.body.find("\"finish_reason\": \"length\"") != std::string::npos) {
        result.errorMessage = "Model output exceeded its token limit.";
        return result;
    }

    // Normal path: an SSE stream of "data: {...}" chunks.
    auto streamed = accumulateSseDeltaContent(httpResult.body);
    if (streamed.has_value()) {
        result.rawOutputText = *streamed;
        result.ok = true;
        return result;
    }

    // Fallback: some llama-server configurations (or a proxy in between)
    // may still return a single non-streamed JSON object despite
    // stream=true being requested. Handle that shape too rather than
    // failing outright.
    try {
        json respJson = json::parse(httpResult.body);
        if (!respJson.contains("choices") || respJson["choices"].empty()) {
            result.errorMessage = "llama-server response missing 'choices' (and was not a "
                                   "recognizable SSE stream either)";
            return result;
        }
        const auto& choice0 = respJson["choices"][0];
        if (!choice0.contains("message") || !choice0["message"].contains("content")) {
            result.errorMessage = "llama-server response missing message content";
            return result;
        }
        result.rawOutputText = choice0["message"]["content"].get<std::string>();
        result.ok = true;
    } catch (const std::exception& e) {
        result.errorMessage = std::string("Failed to parse llama-server response (neither a valid "
                                           "SSE stream nor a valid JSON completion object): ") + e.what();
    }

    return result;
}

} // namespace pcserver
