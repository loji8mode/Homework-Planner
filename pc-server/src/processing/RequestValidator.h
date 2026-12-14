#pragma once
#include <string>
#include <vector>
#include <optional>
#include <nlohmann/json_fwd.hpp>
#include "../config/Config.h"

namespace pcserver {

struct ExistingAcademicWork {
    std::string id;
    std::string title;
    std::optional<std::string> subjectId;
    std::optional<std::string> deadline;
};

inline constexpr const char* AttachmentProtocol = "1.1.0";

struct AttachmentMetadata {
    std::string id;
    std::string filename;
    std::optional<std::string> mimeType;
};

struct TelegramMessage {
    std::string chatId;
    std::string messageId;
    std::optional<std::string> sender;
    std::string text;
    std::optional<std::string> timestamp;
    std::optional<std::string> replyToMessageId;
    std::vector<AttachmentMetadata> attachments;
};

struct WebsitePage {
    std::string websiteId;
    std::optional<std::string> pageUrl;
    std::optional<std::string> assignmentId;
    std::string content;
    std::optional<std::string> fetchedAt;
    std::vector<AttachmentMetadata> attachments;
};

struct RegisteredSubject {
    std::string id;
    std::string name;
    std::vector<std::string> aliases;
};

struct NormalizedRequest {
    std::string protocolVersion;
    std::string currentDatetime; // ISO-8601
    std::string timezone;        // IANA name
    std::vector<std::string> subjectHints;
    std::optional<std::vector<RegisteredSubject>> subjects;
    std::vector<TelegramMessage> telegramMessages;
    std::vector<WebsitePage> websitePages;
    bool academicRecognition = false;
    std::vector<ExistingAcademicWork> existingAcademicWork;
};

struct ValidationResult {
    bool ok = false;
    std::vector<std::string> errors;
    NormalizedRequest normalized;
};

class RequestValidator {
public:
    explicit RequestValidator(const Config& config);

    // Validates raw request bytes against structural + business rules
    // (this is the request.schema.json contract, enforced in C++ — see
    // docs/DEFERRED.md for why there is no generic JSON-Schema engine).
    // Does not throw; all failures are reported via ValidationResult.
    ValidationResult validate(const std::string& rawBody) const;

private:
    const Config& config_;

    void validateTelegramMessages(const nlohmann::json& arr, ValidationResult& result) const;
    void validateWebsitePages(const nlohmann::json& arr, ValidationResult& result) const;
};

// Returns true if `s` looks like a syntactically plausible ISO-8601
// datetime (YYYY-MM-DD or YYYY-MM-DDTHH:MM:SS[.sss][Z|+HH:MM]).
bool isPlausibleIsoDatetime(const std::string& s);

// Returns true if `s` looks like a plausible http(s) URL.
bool isPlausibleUrl(const std::string& s);

} // namespace pcserver
