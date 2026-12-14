#pragma once

#include "../llm/ILLMClient.h"
#include "../validation/SchemaValidator.h"
#include <nlohmann/json.hpp>

namespace pcserver {

const std::string& academicRecognitionPolicy();

// Applies the same schema and validates source references on both routes.
// Replies contain reconstructed evidence, never text passed through as a quote.
nlohmann::json recognizeTelegram(const ILLMClient& model, const nlohmann::json& input);
std::optional<std::vector<ExtractedTask>> recognizeWebsite(
    const ILLMClient& model, const NormalizedRequest& input, int contextTokens, int outputTokens);

}  // namespace pcserver
