#include "RequestValidator.h"
#include <nlohmann/json.hpp>
#include <regex>
#include <set>
#include <algorithm>

namespace pcserver {

using json = nlohmann::json;

bool isPlausibleIsoDatetime(const std::string& s) {
    static const std::regex re(
        R"(^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})?)?$)");
    return std::regex_match(s, re);
}

bool isPlausibleUrl(const std::string& s) {
    static const std::regex re(R"(^https?://[^\s]+$)", std::regex::icase);
    return std::regex_match(s, re);
}

RequestValidator::RequestValidator(const Config& config) : config_(config) {}

namespace {

std::optional<std::string> optStr(const json& obj, const std::string& key) {
    if (!obj.contains(key) || obj[key].is_null()) return std::nullopt;
    if (!obj[key].is_string()) return std::nullopt;
    return obj[key].get<std::string>();
}

std::vector<AttachmentMetadata> readAttachments(const json& source, ValidationResult& result,
                                                const std::string& where) {
    std::vector<AttachmentMetadata> attachments;
    if (!source.contains("attachments")) return attachments;
    const auto& raw = source["attachments"];
    if (result.normalized.protocolVersion != AttachmentProtocol || !raw.is_array()) {
        result.errors.push_back(where + ".attachments requires a protocol 1.1.0 array");
        return attachments;
    }
    static const std::regex idPattern("^a[1-9][0-9]{0,5}$");
    static const std::regex mimePattern(R"(^[\w.+-]{1,40}/[\w.+-]{1,60}$)");
    for (const auto& file : raw) {
        if (!file.is_object()) {
            result.errors.push_back(where + ".attachments entry must be an object");
            break;
        }
        auto id = optStr(file, "id");
        auto name = optStr(file, "filename");
        auto mime = optStr(file, "mime_type");
        if (!id || !std::regex_match(*id, idPattern) || !name || name->empty() ||
            name->size() > 160 || name->find_first_of("/\\") != std::string::npos ||
            std::any_of(name->begin(), name->end(), [](unsigned char ch) { return ch < 32 || ch == 127; }) ||
            (file.contains("mime_type") && (!mime || !std::regex_match(*mime, mimePattern))) ||
            file.size() != (mime ? 3u : 2u)) {
            result.errors.push_back(where + ".attachments has invalid metadata");
            break;
        }
        attachments.push_back({*id, *name, mime});
    }
    return attachments;
}

} // namespace

void RequestValidator::validateTelegramMessages(const json& arr, ValidationResult& result) const {
    if (arr.size() > config_.maxTelegramMessages) {
        result.errors.push_back("telegram_messages exceeds maximum of " +
                                 std::to_string(config_.maxTelegramMessages));
        return;
    }
    size_t idx = 0;
    for (const auto& m : arr) {
        std::string where = "telegram_messages[" + std::to_string(idx) + "]";
        if (!m.is_object()) { result.errors.push_back(where + " must be an object"); ++idx; continue; }

        if (!m.contains("chat_id") || !m["chat_id"].is_string() || m["chat_id"].get<std::string>().empty()) {
            result.errors.push_back(where + ".chat_id is required and must be a non-empty string");
        }
        if (!m.contains("message_id") || !m["message_id"].is_string() || m["message_id"].get<std::string>().empty()) {
            result.errors.push_back(where + ".message_id is required and must be a non-empty string");
        }
        if (!m.contains("text") || !m["text"].is_string()) {
            result.errors.push_back(where + ".text is required and must be a string");
        } else if (m["text"].get<std::string>().size() > 4000) {
            result.errors.push_back(where + ".text exceeds maximum length of 4000");
        }
        if (m.contains("timestamp") && !m["timestamp"].is_null()) {
            if (!m["timestamp"].is_string() || !isPlausibleIsoDatetime(m["timestamp"].get<std::string>())) {
                result.errors.push_back(where + ".timestamp is not a plausible ISO-8601 datetime");
            }
        }

        if (result.errors.empty() || result.errors.back().find(where) == std::string::npos) {
            TelegramMessage tm;
            tm.chatId = m.value("chat_id", "");
            tm.messageId = m.value("message_id", "");
            tm.sender = optStr(m, "sender");
            tm.text = m.value("text", "");
            tm.timestamp = optStr(m, "timestamp");
            tm.replyToMessageId = optStr(m, "reply_to_message_id");
            tm.attachments = readAttachments(m, result, where);
            result.normalized.telegramMessages.push_back(std::move(tm));
        }
        ++idx;
    }
}

void RequestValidator::validateWebsitePages(const json& arr, ValidationResult& result) const {
    if (arr.size() > config_.maxWebsitePages) {
        result.errors.push_back("website_pages exceeds maximum of " +
                                 std::to_string(config_.maxWebsitePages));
        return;
    }
    size_t idx = 0;
    for (const auto& p : arr) {
        std::string where = "website_pages[" + std::to_string(idx) + "]";
        if (!p.is_object()) { result.errors.push_back(where + " must be an object"); ++idx; continue; }

        size_t errsBefore = result.errors.size();

        if (!p.contains("website_id") || !p["website_id"].is_string() || p["website_id"].get<std::string>().empty()) {
            result.errors.push_back(where + ".website_id is required and must be a non-empty string");
        }
        if (!p.contains("content") || !p["content"].is_string()) {
            result.errors.push_back(where + ".content is required and must be a string");
        } else if (p["content"].get<std::string>().size() > 20000) {
            result.errors.push_back(where + ".content exceeds maximum length of 20000");
        }
        if (p.contains("page_url") && !p["page_url"].is_null()) {
            if (!p["page_url"].is_string() || !isPlausibleUrl(p["page_url"].get<std::string>())) {
                result.errors.push_back(where + ".page_url is not a plausible http(s) URL");
            }
        }
        if (p.contains("fetched_at") && !p["fetched_at"].is_null()) {
            if (!p["fetched_at"].is_string() || !isPlausibleIsoDatetime(p["fetched_at"].get<std::string>())) {
                result.errors.push_back(where + ".fetched_at is not a plausible ISO-8601 datetime");
            }
        }

        if (result.errors.size() == errsBefore) {
            WebsitePage wp;
            wp.websiteId = p.value("website_id", "");
            wp.pageUrl = optStr(p, "page_url");
            wp.assignmentId = optStr(p, "assignment_id");
            wp.content = p.value("content", "");
            wp.fetchedAt = optStr(p, "fetched_at");
            wp.attachments = readAttachments(p, result, where);
            result.normalized.websitePages.push_back(std::move(wp));
        }
        ++idx;
    }
}

ValidationResult RequestValidator::validate(const std::string& rawBody) const {
    ValidationResult result;

    json j;
    try {
        j = json::parse(rawBody);
    } catch (const std::exception& e) {
        result.errors.push_back(std::string("Request body is not valid JSON: ") + e.what());
        return result;
    }

    if (!j.is_object()) {
        result.errors.push_back("Request body must be a JSON object");
        return result;
    }

    if (!j.contains("current_datetime") || !j["current_datetime"].is_string() ||
        !isPlausibleIsoDatetime(j["current_datetime"].get<std::string>())) {
        result.errors.push_back("current_datetime is required and must be a plausible ISO-8601 datetime");
    } else {
        result.normalized.currentDatetime = j["current_datetime"].get<std::string>();
    }

    if (!j.contains("timezone") || !j["timezone"].is_string() || j["timezone"].get<std::string>().empty()) {
        result.errors.push_back("timezone is required and must be a non-empty string");
    } else {
        result.normalized.timezone = j["timezone"].get<std::string>();
    }

    auto version = optStr(j, "protocol_version");
    result.normalized.protocolVersion = version.value_or("1.0.0");
    if ((j.contains("protocol_version") && !version) ||
        (result.normalized.protocolVersion != "1.0.0" &&
         result.normalized.protocolVersion != AttachmentProtocol)) {
        result.errors.push_back("Unsupported protocol_version");
    }

    if (j.contains("subject_hints")) {
        if (!j["subject_hints"].is_array()) {
            result.errors.push_back("subject_hints must be an array of strings");
        } else {
            for (const auto& h : j["subject_hints"]) {
                if (h.is_string()) result.normalized.subjectHints.push_back(h.get<std::string>());
            }
        }
    }

    bool hasTelegram = j.contains("telegram_messages") && !j["telegram_messages"].empty();
    bool hasWebsite = j.contains("website_pages") && !j["website_pages"].empty();
    if (!hasTelegram && !hasWebsite) {
        result.errors.push_back("At least one of telegram_messages or website_pages must be non-empty");
    }

    if (j.contains("recognition_version")) {
        if (!j["recognition_version"].is_number_integer() || j["recognition_version"] != 2 || !hasWebsite || hasTelegram) {
            result.errors.push_back("recognition_version 2 requires website-only input");
        } else {
            result.normalized.academicRecognition = true;
        }
    }
    if (j.contains("existing_assignments")) {
        const auto& values=j["existing_assignments"];
        if (!result.normalized.academicRecognition || !values.is_array() || values.size()>8 || values.dump().size()>2700) {
            result.errors.push_back("Invalid existing assignment context.");
        } else {
            const std::regex idFormat(R"(^task_[1-9][0-9]{0,17}$)");
            std::set<std::string> ids;
            for (const auto& value : values) {
                if (!value.is_object()) {
                    result.errors.push_back("Invalid existing assignment context.");
                    break;
                }
                const auto id=optStr(value,"id"), title=optStr(value,"title");
                const auto subject=optStr(value,"subject_id"), deadline=optStr(value,"deadline");
                if (!id || !std::regex_match(*id,idFormat) || !ids.insert(*id).second || !title ||
                    title->empty() || title->size()>280 || (subject && subject->size()>28) ||
                    (deadline && !isPlausibleIsoDatetime(*deadline))) {
                    result.errors.push_back("Invalid existing assignment context.");
                    break;
                }
                result.normalized.existingAcademicWork.push_back({*id,*title,subject,deadline});
            }
        }
    }
    if (j.contains("telegram_messages")) {
        if (!j["telegram_messages"].is_array()) {
            result.errors.push_back("telegram_messages must be an array");
        } else {
            validateTelegramMessages(j["telegram_messages"], result);
        }
    }
    if (j.contains("website_pages")) {
        if (!j["website_pages"].is_array()) {
            result.errors.push_back("website_pages must be an array");
        } else {
            validateWebsitePages(j["website_pages"], result);
        }
    }

    if (j.contains("subjects")) {
        const auto& raw = j["subjects"];
        if (!raw.is_array() || raw.size() > 100 || raw.dump().size() > 10000 || hasTelegram || !hasWebsite) {
            result.errors.push_back("subjects requires a website-only request, at most 100 entries and a 10000-byte limit");
        } else {
            auto& subjects = result.normalized.subjects.emplace();
            const std::regex idPattern("^subject_[1-9][0-9]{0,18}$");
            std::set<std::string> ids;
            for (const auto& item : raw) {
                if (!item.is_object()) {
                    result.errors.push_back("Invalid registered subject");
                    break;
                }
                const auto id = optStr(item, "id");
                const auto name = optStr(item, "name");
                if (!id || !std::regex_match(*id, idPattern) || !ids.insert(*id).second ||
                    !name || name->empty() || name->size() > 180) {
                    result.errors.push_back("Invalid or duplicate registered subject");
                    break;
                }
                RegisteredSubject subject{*id, *name, {}};
                if (item.contains("aliases")) {
                    const auto& aliases = item["aliases"];
                    if (!aliases.is_array() || aliases.size() > 12) {
                        result.errors.push_back("Invalid registered subject aliases");
                        break;
                    }
                    for (const auto& alias : aliases) {
                        if (!alias.is_string() || alias.get_ref<const std::string&>().empty() ||
                            alias.get_ref<const std::string&>().size() > 180) {
                            result.errors.push_back("Invalid registered subject alias");
                            break;
                        }
                        subject.aliases.push_back(alias.get<std::string>());
                    }
                }
                subjects.push_back(std::move(subject));
            }
        }
    }

    std::set<std::string> attachmentIds;
    auto validateIds = [&](const auto& sources) {
        for (const auto& source : sources) {
            for (const auto& file : source.attachments) {
                if (!attachmentIds.insert(file.id).second) {
                    result.errors.push_back("Duplicate attachment id in request");
                    return;
                }
            }
        }
    };
    validateIds(result.normalized.telegramMessages);
    validateIds(result.normalized.websitePages);
    result.ok = result.errors.empty();
    return result;
}

} // namespace pcserver
