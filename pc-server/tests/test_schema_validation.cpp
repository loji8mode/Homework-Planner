#include "testing.h"
#include <nlohmann/json.hpp>
#include "../src/processing/ContextBuilder.h"
#include "../src/validation/SchemaValidator.h"

using namespace pcserver;

namespace {
NormalizedRequest sampleRequest() {
    NormalizedRequest r;
    r.currentDatetime = "2026-09-10T12:00:00";
    r.timezone = "Europe/Kyiv";
    TelegramMessage m;
    m.chatId = "c1";
    m.messageId = "m1";
    m.text = "Домашка з математики на завтра, параграф 5";
    r.telegramMessages.push_back(m);
    WebsitePage p;
    p.websiteId = "w1";
    p.content = "Read chapter 4";
    p.pageUrl = "https://school-portal.example.edu/assignments/read-ch4";
    p.assignmentId = "read-ch4";
    r.websitePages.push_back(p);
    return r;
}
}

TEST_CASE("attachment IDs require cited parents and cannot be fabricated or reused") {
    auto request = sampleRequest();
    request.protocolVersion = AttachmentProtocol;
    request.telegramMessages[0].attachments = {{"a1", "homework.pdf", "application/pdf"}};
    request.websitePages[0].attachments = {{"a2", "work.docx", std::nullopt}};
    auto output = nlohmann::json::parse(R"({"tasks":[{"title":"Homework",
        "sources":[{"source_type":"telegram","chat_id":"c1","message_id":"m1"}],
        "attachment_ids":["a1"]}]})");
    SchemaValidator validator;
    const auto valid = validator.validate(output.dump(), request);
    REQUIRE(valid.ok);
    REQUIRE_EQ(valid.tasks[0].attachmentIds[0], std::string("a1"));
    const auto prompt = ContextBuilder(8192).build(request);
    REQUIRE(prompt.find("homework.pdf") != std::string::npos);
    REQUIRE(prompt.find("attachment_ids") != std::string::npos);
    output["tasks"].push_back(output["tasks"][0]);
    REQUIRE(!validator.validate(output.dump(), request).ok);
    output["tasks"].erase(1);
    output["tasks"][0]["attachment_ids"][0] = "a2";
    REQUIRE(!validator.validate(output.dump(), request).ok);
    output["tasks"][0]["attachment_ids"][0] = "a99";
    REQUIRE(!validator.validate(output.dump(), request).ok);
    output["tasks"][0]["attachment_ids"] = nullptr;
    REQUIRE(!validator.validate(output.dump(), request).ok);
}

TEST_CASE("valid LLM JSON output with real source references passes") {
    SchemaValidator v;
    std::string raw = R"({
        "tasks": [{
            "subject": "Математика",
            "title": "Параграф 5",
            "description": null,
            "deadline_phrase": "завтра",
            "status": "open",
            "sources": [{"source_type": "telegram", "chat_id": "c1", "message_id": "m1",
                         "website_id": null}]
        }]
    })";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(result.ok);
    REQUIRE_EQ(result.tasks.size(), size_t(1));
    REQUIRE_EQ(result.tasks[0].title, std::string("Параграф 5"));
    // SchemaValidator only captures the raw phrase — it does NOT resolve it
    // into an ISO date itself (that's TaskPostProcessor's job).
    REQUIRE(result.tasks[0].deadlinePhrase.has_value());
    REQUIRE_EQ(*result.tasks[0].deadlinePhrase, std::string("завтра"));
    REQUIRE(!result.tasks[0].deadline.has_value());
}

TEST_CASE("empty tasks array is valid (no academic task found)") {
    SchemaValidator v;
    std::string raw = R"({"tasks": []})";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(result.ok);
    REQUIRE_EQ(result.tasks.size(), size_t(0));
}

TEST_CASE("malformed JSON from the LLM is rejected") {
    SchemaValidator v;
    std::string raw = "not even json";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(!result.ok);
}

TEST_CASE("missing required 'tasks' key is rejected") {
    SchemaValidator v;
    std::string raw = R"({"something_else": []})";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(!result.ok);
}

TEST_CASE("invalid status enum value is rejected") {
    SchemaValidator v;
    std::string raw = R"({
        "tasks": [{
            "subject": null, "title": "x", "description": null, "deadline_phrase": null,
            "status": "in-progress-ish",
            "sources": [{"source_type": "telegram", "chat_id": "c1", "message_id": "m1"}]
        }]
    })";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(!result.ok);
}

TEST_CASE("deadline_phrase is free text with no format validation (that's the point — "
          "TaskPostProcessor resolves it, not SchemaValidator)") {
    SchemaValidator v;
    std::string raw = R"({
        "tasks": [{
            "subject": null, "title": "x", "description": null,
            "deadline_phrase": "next Friday-ish, maybe",
            "status": null,
            "sources": [{"source_type": "telegram", "chat_id": "c1", "message_id": "m1"}]
        }]
    })";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(result.ok);
    REQUIRE_EQ(*result.tasks[0].deadlinePhrase, std::string("next Friday-ish, maybe"));
}

TEST_CASE("null deadline_phrase is valid (no deadline mentioned)") {
    SchemaValidator v;
    std::string raw = R"({
        "tasks": [{
            "subject": null, "title": "x", "description": null, "deadline_phrase": null,
            "status": null,
            "sources": [{"source_type": "telegram", "chat_id": "c1", "message_id": "m1"}]
        }]
    })";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(result.ok);
    REQUIRE(!result.tasks[0].deadlinePhrase.has_value());
}

TEST_CASE("confidence/priority are never read from LLM output, even if present") {
    // Defends against a regression where SchemaValidator starts trusting
    // model-supplied confidence/priority again — these must always come
    // from TaskPostProcessor instead (see docs/ARCHITECTURE.md).
    SchemaValidator v;
    std::string raw = R"({
        "tasks": [{
            "subject": null, "title": "x", "description": null, "deadline_phrase": null,
            "status": null, "confidence": 0.99, "priority": "high",
            "sources": [{"source_type": "telegram", "chat_id": "c1", "message_id": "m1"}]
        }]
    })";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(result.ok);
    REQUIRE_EQ(result.tasks[0].confidence, 0.0);      // default, untouched
    REQUIRE(!result.tasks[0].priority.has_value());   // default, untouched
}

TEST_CASE("task with no sources is rejected") {
    SchemaValidator v;
    std::string raw = R"({
        "tasks": [{
            "subject": null, "title": "x", "description": null, "deadline_phrase": null,
            "status": null, "sources": []
        }]
    })";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(!result.ok);
}

TEST_CASE("fabricated telegram source (chat_id/message_id not in original request) is rejected") {
    SchemaValidator v;
    std::string raw = R"({
        "tasks": [{
            "subject": null, "title": "x", "description": null, "deadline_phrase": null,
            "status": null,
            "sources": [{"source_type": "telegram", "chat_id": "does-not-exist", "message_id": "nope"}]
        }]
    })";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(!result.ok);
}

TEST_CASE("fabricated website_id (not in original request) is rejected") {
    SchemaValidator v;
    std::string raw = R"({
        "tasks": [{
            "subject": null, "title": "x", "description": null, "deadline_phrase": null,
            "status": null,
            "sources": [{"source_type": "website", "website_id": "not-real"}]
        }]
    })";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(!result.ok);
}

TEST_CASE("real website source reference is accepted") {
    SchemaValidator v;
    std::string raw = R"({
        "tasks": [{
            "subject": null, "title": "x", "description": null, "deadline_phrase": null,
            "status": null,
            "sources": [{"source_type": "website", "website_id": "w1"}]
        }]
    })";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(result.ok);
}

TEST_CASE("website source page_url/assignment_id are backfilled from the original request, "
          "never read from the LLM (the LLM output omits them entirely)") {
    SchemaValidator v;
    std::string raw = R"({
        "tasks": [{
            "subject": null, "title": "x", "description": null, "deadline_phrase": null,
            "status": null,
            "sources": [{"source_type": "website", "website_id": "w1"}]
        }]
    })";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(result.ok);
    REQUIRE_EQ(result.tasks.size(), size_t(1));
    REQUIRE_EQ(result.tasks[0].sources.size(), size_t(1));
    REQUIRE(result.tasks[0].sources[0].pageUrl.has_value());
    REQUIRE_EQ(*result.tasks[0].sources[0].pageUrl,
               std::string("https://school-portal.example.edu/assignments/read-ch4"));
    REQUIRE(result.tasks[0].sources[0].assignmentId.has_value());
    REQUIRE_EQ(*result.tasks[0].sources[0].assignmentId, std::string("read-ch4"));
}

TEST_CASE("an LLM-supplied page_url is ignored, not trusted (backfill always wins)") {
    SchemaValidator v;
    std::string raw = R"({
        "tasks": [{
            "subject": null, "title": "x", "description": null, "deadline_phrase": null,
            "status": null,
            "sources": [{"source_type": "website", "website_id": "w1",
                         "page_url": "https://attacker.example/not-real"}]
        }]
    })";
    auto result = v.validate(raw, sampleRequest());
    REQUIRE(result.ok);
    REQUIRE_EQ(*result.tasks[0].sources[0].pageUrl,
               std::string("https://school-portal.example.edu/assignments/read-ch4"));
}

TEST_CASE("registry responses keep authorized identities and normalize hallucinations") {
    auto request = sampleRequest();
    request.telegramMessages.clear();
    request.subjects = std::vector<RegisteredSubject>{{"subject_12", "Комп’ютерні мережі", {"КМ"}}};
    SchemaValidator validator;
    auto output = nlohmann::json::parse(R"({"tasks":[
        {"title":"Example","subject":"Invented","subject_id":"subject_12",
         "sources":[{"source_type":"website","website_id":"w1"}]}
    ]})");
    const auto approved = validator.validate(output.dump(), request);
    REQUIRE(approved.ok);
    REQUIRE(approved.tasks.at(0).subjectId == std::optional<std::string>("subject_12"));
    REQUIRE(approved.tasks.at(0).subject == std::optional<std::string>("Комп’ютерні мережі"));
    for (auto invalid : {nlohmann::json("subject_99"), nlohmann::json(12), nlohmann::json(nullptr)}) {
        output["tasks"][0]["subject_id"] = invalid;
        const auto unresolved = validator.validate(output.dump(), request);
        REQUIRE(unresolved.ok);
        REQUIRE(!unresolved.tasks.at(0).subjectId);
        REQUIRE(!unresolved.tasks.at(0).subject);
    }
    REQUIRE(ContextBuilder(8192).build(request).find("subject_12") != std::string::npos);
}
