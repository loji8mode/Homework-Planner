#include "SchemaValidator.h"
#include <nlohmann/json.hpp>
#include <set>
#include <map>
#include <utility>

namespace pcserver {

using json = nlohmann::json;

namespace {

std::optional<std::string> optStrField(const json& obj, const std::string& key,
                                        std::vector<std::string>& errors, const std::string& where,
                                        bool required) {
    if (!obj.contains(key) || obj[key].is_null()) {
        if (required) errors.push_back(where + "." + key + " is required (use null explicitly, not omitted, if unknown — or the field must at least be present)");
        return std::nullopt;
    }
    if (!obj[key].is_string()) {
        errors.push_back(where + "." + key + " must be a string or null");
        return std::nullopt;
    }
    return obj[key].get<std::string>();
}

} // namespace

LlmOutputValidation SchemaValidator::validate(const std::string& rawLlmOutputText,
                                               const NormalizedRequest& sourceRequest) const {
    LlmOutputValidation result;

    json parsed;
    try {
        parsed = json::parse(rawLlmOutputText);
    } catch (const std::exception& e) {
        result.errors.push_back(std::string("LLM output is not valid JSON: ") + e.what());
        return result;
    }

    if (!parsed.is_object() || !parsed.contains("tasks") || !parsed["tasks"].is_array()) {
        result.errors.push_back("LLM output must be an object with a 'tasks' array");
        return result;
    }

    // Build a lookup of valid source references from the original request so
    // we can reject any chat_id/message_id/website_id the model invented,
    // and so we can backfill page_url/assignment_id ourselves (the LLM is
    // never asked to reproduce those — see llm_output.schema.json).
    std::set<std::pair<std::string, std::string>> validTelegramRefs; // (chat_id, message_id)
    for (const auto& m : sourceRequest.telegramMessages) {
        validTelegramRefs.insert({m.chatId, m.messageId});
    }
    std::map<std::string, const WebsitePage*> websitePagesById;
    for (const auto& p : sourceRequest.websitePages) {
        websitePagesById[p.websiteId] = &p;
    }

    std::set<std::string> usedAttachments;
    size_t idx = 0;
    for (const auto& t : parsed["tasks"]) {
        std::string where = "tasks[" + std::to_string(idx) + "]";
        if (!t.is_object()) {
            result.errors.push_back(where + " must be an object");
            ++idx;
            continue;
        }

        size_t errsBefore = result.errors.size();
        ExtractedTask task;

        if (sourceRequest.subjects) {
            const auto id = t.find("subject_id");
            if (id != t.end() && id->is_string()) {
                for (const auto& subject : *sourceRequest.subjects) {
                    if (*id == subject.id) {
                        task.subjectId = subject.id;
                        task.subject = subject.name;
                        break;
                    }
                }
            }
        } else {
            task.subject = optStrField(t, "subject", result.errors, where, /*required=*/false);
        }

        if (!t.contains("title") || !t["title"].is_string() || t["title"].get<std::string>().empty()) {
            result.errors.push_back(where + ".title is required and must be a non-empty string");
        } else {
            task.title = t["title"].get<std::string>();
        }

        task.description = optStrField(t, "description", result.errors, where, false);

        // Raw evidence text only — no ISO-date validation here, no
        // interpretation. TaskPostProcessor::resolveDeadlines() turns this
        // into task.deadline afterward, deterministically. See
        // docs/ARCHITECTURE.md "LLM/C++ responsibility split".
        task.deadlinePhrase = optStrField(t, "deadline_phrase", result.errors, where, false);

        if (t.contains("status") && !t["status"].is_null()) {
            std::string v = t["status"].is_string() ? t["status"].get<std::string>() : "";
            if (v != "open" && v != "done" && v != "cancelled") {
                result.errors.push_back(where + ".status must be one of open|done|cancelled|null");
            } else {
                task.status = v;
            }
        }

        // confidence and priority are deliberately NOT read here — they are
        // not part of llm_output.schema.json at all. Both are computed
        // deterministically afterward by TaskPostProcessor, from evidence
        // (source count) and urgency (resolved deadline), never claimed by
        // the model. See TaskPostProcessor.h.

        if (!t.contains("sources") || !t["sources"].is_array() || t["sources"].empty()) {
            result.errors.push_back(where + ".sources is required and must be a non-empty array");
        } else {
            size_t sidx = 0;
            for (const auto& s : t["sources"]) {
                std::string swhere = where + ".sources[" + std::to_string(sidx) + "]";
                if (!s.is_object() || !s.contains("source_type") || !s["source_type"].is_string()) {
                    result.errors.push_back(swhere + ".source_type is required");
                    ++sidx;
                    continue;
                }
                TaskSource src;
                src.sourceType = s["source_type"].get<std::string>();

                if (src.sourceType == "telegram") {
                    src.chatId = optStrField(s, "chat_id", result.errors, swhere, true);
                    src.messageId = optStrField(s, "message_id", result.errors, swhere, true);
                    if (src.chatId && src.messageId &&
                        validTelegramRefs.find({*src.chatId, *src.messageId}) == validTelegramRefs.end()) {
                        result.errors.push_back(swhere + " references a telegram chat_id/message_id "
                                                 "that was not present in the original request "
                                                 "(possible fabricated source)");
                    }
                } else if (src.sourceType == "website") {
                    src.websiteId = optStrField(s, "website_id", result.errors, swhere, true);
                    // page_url/assignment_id are NOT read from the LLM's output — the
                    // model is never asked to reproduce them (see
                    // llm_output.schema.json). We look the real values up ourselves
                    // from the original request, keyed by the website_id the model
                    // gave us, which both shortens LLM output and makes it
                    // impossible for these fields to be garbled or hallucinated.
                    if (src.websiteId) {
                        auto it = websitePagesById.find(*src.websiteId);
                        if (it == websitePagesById.end()) {
                            result.errors.push_back(swhere + " references a website_id that was not "
                                                     "present in the original request (possible "
                                                     "fabricated source)");
                        } else {
                            src.pageUrl = it->second->pageUrl;
                            src.assignmentId = it->second->assignmentId;
                        }
                    }
                } else {
                    result.errors.push_back(swhere + ".source_type must be 'telegram' or 'website'");
                    ++sidx;
                    continue;
                }
                task.sources.push_back(std::move(src));
                ++sidx;
            }
        }

        if (sourceRequest.protocolVersion == AttachmentProtocol) {
            std::set<std::string> eligible;
            for (const auto& src : task.sources) {
                if (src.chatId && src.messageId) {
                    for (const auto& m : sourceRequest.telegramMessages) {
                        if (m.chatId == *src.chatId && m.messageId == *src.messageId) {
                            for (const auto& file : m.attachments) eligible.insert(file.id);
                        }
                    }
                } else if (src.websiteId) {
                    auto page = websitePagesById.find(*src.websiteId);
                    if (page != websitePagesById.end()) {
                        for (const auto& file : page->second->attachments) eligible.insert(file.id);
                    }
                }
            }
            if (!t.contains("attachment_ids") || !t["attachment_ids"].is_array()) {
                result.errors.push_back(where + ".attachment_ids must be an array");
            } else {
                for (const auto& id : t["attachment_ids"]) {
                    if (!id.is_string() || !eligible.count(id.get<std::string>()) ||
                        !usedAttachments.insert(id.get<std::string>()).second) {
                        result.errors.push_back(where + ".attachment_ids has an unknown, unrelated or duplicate ID");
                    } else {
                        task.attachmentIds.push_back(id.get<std::string>());
                    }
                }
            }
        } else if (t.contains("attachment_ids")) {
            result.errors.push_back(where + ".attachment_ids requires protocol 1.1.0");
        }

        if (result.errors.size() == errsBefore) {
            result.tasks.push_back(std::move(task));
        }
        ++idx;
    }

    result.ok = result.errors.empty();
    return result;
}

} // namespace pcserver
