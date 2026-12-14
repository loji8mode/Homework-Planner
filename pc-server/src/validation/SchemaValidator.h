#pragma once
#include <string>
#include <vector>
#include <optional>
#include "../processing/RequestValidator.h"

namespace pcserver {

struct TaskSource {
    std::string sourceType; // "telegram" | "website"
    std::optional<std::string> chatId;
    std::optional<std::string> messageId;
    std::optional<std::string> websiteId;
    // pageUrl/assignmentId are populated by SchemaValidator from the
    // ORIGINAL request (looked up by websiteId), never read from the LLM's
    // output — see llm_output.schema.json and SchemaValidator.cpp for why.
    std::optional<std::string> pageUrl;
    std::optional<std::string> assignmentId;
};

struct ExtractedTask {
    // Assigned by JobManager after validation succeeds — never by the LLM
    // and never present during validate() itself (see llm_output.schema.json,
    // which deliberately excludes task_id).
    std::string taskId;
    std::optional<std::string> subject;
    std::optional<std::string> subjectId;
    std::string title;
    std::optional<std::string> description;

    // Raw deadline evidence AS WRITTEN in the source (e.g. "завтра", "до
    // п'ятниці", "Friday") — this is the only deadline-related thing the
    // LLM ever produces. Populated by SchemaValidator::validate() straight
    // from the LLM's "deadline_phrase" field, with no interpretation.
    std::optional<std::string> deadlinePhrase;

    // The actual ISO date (YYYY-MM-DD) or null. NOT populated by
    // SchemaValidator — left empty after validate() and filled in
    // afterward by TaskPostProcessor::resolveDeadlines(), deterministically,
    // from deadlinePhrase. See docs/ARCHITECTURE.md "LLM/C++ responsibility
    // split" for why date computation moved out of the model entirely.
    std::optional<std::string> deadline;

    // Also NOT populated by SchemaValidator — computed deterministically
    // by TaskPostProcessor from evidence (source count) and urgency
    // (resolved deadline), never claimed by the model. See
    // TaskPostProcessor.h.
    std::optional<std::string> priority; // "low"|"medium"|"high"
    double confidence = 0.0;

    std::optional<std::string> status;   // "open"|"done"|"cancelled" — still LLM-supplied;
                                          // detecting "already submitted"/"cancelled" mentions
                                          // in the source text is genuine semantic extraction,
                                          // not something C++ can derive deterministically.
    std::vector<TaskSource> sources;
    std::vector<std::string> attachmentIds;
    std::optional<std::string> academicKind, workId, workType, deadlineEvidence, existingAcademicId;
    std::vector<std::string> evidenceText;
    bool uncertainDeadline = false;
};

struct LlmOutputValidation {
    bool ok = false;
    std::vector<std::string> errors;
    std::vector<ExtractedTask> tasks;
};

// Validates the LLM's raw text output against schemas/llm_output.schema.json
// (enforced here in C++ rather than via a generic JSON-Schema engine — see
// docs/DEFERRED.md). Also cross-checks every source reference against the
// original request so a hallucinated chat_id/message_id/website_id is
// rejected rather than silently passed through ("must never fabricate
// source IDs").
class SchemaValidator {
public:
    LlmOutputValidation validate(const std::string& rawLlmOutputText,
                                  const NormalizedRequest& sourceRequest) const;
};

} // namespace pcserver
