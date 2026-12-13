#include "testing.h"
#include <nlohmann/json.hpp>
#include "../src/processing/RequestValidator.h"
#include "../src/config/Config.h"

using namespace pcserver;

namespace {
Config testConfig() {
    Config c;
    c.maxTelegramMessages = 3;
    c.maxWebsitePages = 3;
    return c;
}
}

TEST_CASE("attachment requests accept metadata only and require unique aliases and 1.1.0") {
    const auto config = testConfig();
    RequestValidator validator(config);
    auto request = nlohmann::json::parse(R"({
        "protocol_version":"1.1.0","current_datetime":"2026-11-09","timezone":"Europe/Kyiv",
        "telegram_messages":[{"chat_id":"c1","message_id":"11","text":"Use the worksheet",
            "attachments":[{"id":"a1","filename":"worksheet.pdf","mime_type":"application/pdf"}]}],
        "website_pages":[{"website_id":"w1","content":"Read the worksheet",
            "attachments":[{"id":"a2","filename":"reading.docx"}]}]
    })");
    REQUIRE(validator.validate(request.dump()).ok);
    request["protocol_version"] = "1.0.0";
    REQUIRE(!validator.validate(request.dump()).ok);
    request["protocol_version"] = 1;
    REQUIRE(!validator.validate(request.dump()).ok);
    request["protocol_version"] = "1.1.0";
    auto& file = request["website_pages"][0]["attachments"][0];
    file["id"] = "a1";
    REQUIRE(!validator.validate(request.dump()).ok);
    file["id"] = "a2";
    file["body"] = "private document";
    REQUIRE(!validator.validate(request.dump()).ok);
    file.erase("body");
    file["filename"] = "/private/file.pdf";
    REQUIRE(!validator.validate(request.dump()).ok);
}

TEST_CASE("valid request with only telegram messages passes") {
    RequestValidator v(testConfig());
    std::string body = R"({
        "current_datetime": "2026-09-10T12:00:00",
        "timezone": "Europe/Kyiv",
        "telegram_messages": [
            {"chat_id": "c1", "message_id": "m1", "text": "Домашка з математики на завтра"}
        ]
    })";
    auto r = v.validate(body);
    REQUIRE(r.ok);
    REQUIRE_EQ(r.normalized.telegramMessages.size(), size_t(1));
}

TEST_CASE("valid request with only website pages passes") {
    RequestValidator v(testConfig());
    std::string body = R"({
        "current_datetime": "2026-09-10T12:00:00",
        "timezone": "Europe/Kyiv",
        "website_pages": [
            {"website_id": "w1", "content": "Assignment: read chapter 4"}
        ]
    })";
    auto r = v.validate(body);
    REQUIRE(r.ok);
    REQUIRE_EQ(r.normalized.websitePages.size(), size_t(1));
}

TEST_CASE("valid request with mixed sources passes") {
    RequestValidator v(testConfig());
    std::string body = R"({
        "current_datetime": "2026-09-10T12:00:00",
        "timezone": "Europe/Kyiv",
        "telegram_messages": [{"chat_id": "c1", "message_id": "m1", "text": "hw"}],
        "website_pages": [{"website_id": "w1", "content": "hw page"}]
    })";
    auto r = v.validate(body);
    REQUIRE(r.ok);
}

TEST_CASE("request with neither telegram nor website data is rejected") {
    RequestValidator v(testConfig());
    std::string body = R"({
        "current_datetime": "2026-09-10T12:00:00",
        "timezone": "Europe/Kyiv"
    })";
    auto r = v.validate(body);
    REQUIRE(!r.ok);
}

TEST_CASE("malformed JSON is rejected without throwing") {
    RequestValidator v(testConfig());
    std::string body = "{ this is not json";
    auto r = v.validate(body);
    REQUIRE(!r.ok);
    REQUIRE(!r.errors.empty());
}

TEST_CASE("missing current_datetime is rejected") {
    RequestValidator v(testConfig());
    std::string body = R"({
        "timezone": "Europe/Kyiv",
        "telegram_messages": [{"chat_id": "c1", "message_id": "m1", "text": "hw"}]
    })";
    auto r = v.validate(body);
    REQUIRE(!r.ok);
}

TEST_CASE("missing timezone is rejected") {
    RequestValidator v(testConfig());
    std::string body = R"({
        "current_datetime": "2026-09-10T12:00:00",
        "telegram_messages": [{"chat_id": "c1", "message_id": "m1", "text": "hw"}]
    })";
    auto r = v.validate(body);
    REQUIRE(!r.ok);
}

TEST_CASE("telegram message count above configured max is rejected") {
    RequestValidator v(testConfig()); // max = 3
    std::string body = R"({
        "current_datetime": "2026-09-10T12:00:00",
        "timezone": "Europe/Kyiv",
        "telegram_messages": [
            {"chat_id": "c1", "message_id": "m1", "text": "a"},
            {"chat_id": "c1", "message_id": "m2", "text": "b"},
            {"chat_id": "c1", "message_id": "m3", "text": "c"},
            {"chat_id": "c1", "message_id": "m4", "text": "d"}
        ]
    })";
    auto r = v.validate(body);
    REQUIRE(!r.ok);
}

TEST_CASE("implausible timestamp on a telegram message is rejected") {
    RequestValidator v(testConfig());
    std::string body = R"({
        "current_datetime": "2026-09-10T12:00:00",
        "timezone": "Europe/Kyiv",
        "telegram_messages": [
            {"chat_id": "c1", "message_id": "m1", "text": "hw", "timestamp": "yesterday-ish"}
        ]
    })";
    auto r = v.validate(body);
    REQUIRE(!r.ok);
}

TEST_CASE("implausible website page_url is rejected") {
    RequestValidator v(testConfig());
    std::string body = R"({
        "current_datetime": "2026-09-10T12:00:00",
        "timezone": "Europe/Kyiv",
        "website_pages": [{"website_id": "w1", "content": "x", "page_url": "not a url"}]
    })";
    auto r = v.validate(body);
    REQUIRE(!r.ok);
}

TEST_CASE("request body is not a JSON object is rejected") {
    RequestValidator v(testConfig());
    std::string body = R"(["just", "an", "array"])";
    auto r = v.validate(body);
    REQUIRE(!r.ok);
}

TEST_CASE("embedded invalid UTF-8 byte sequence does not crash the validator") {
    RequestValidator v(testConfig());
    std::string body = "{\"current_datetime\":\"2026-09-10T12:00:00\",\"timezone\":\"Europe/Kyiv\","
                        "\"telegram_messages\":[{\"chat_id\":\"c1\",\"message_id\":\"m1\","
                        "\"text\":\"bad byte: \xff\xfe end\"}]}";
    // The only requirement here is that this does not throw; whether it's
    // accepted or rejected depends on the JSON parser's UTF-8 strictness.
    auto r = v.validate(body);
    (void)r;
    REQUIRE(true);
}

TEST_CASE("registered subjects require an authorized website-only wire shape") {
    const auto config = testConfig();
    RequestValidator validator(config);
    auto request = nlohmann::json::parse(R"({
      "current_datetime":"2026-12-10","timezone":"Europe/Kyiv",
      "subjects":[{"id":"subject_4","name":"Networks","aliases":["NET"]}],
      "website_pages":[{"website_id":"w1","content":"Assigned worksheet"}]
    })");
    const auto valid = validator.validate(request.dump());
    REQUIRE(valid.ok);
    REQUIRE_EQ(valid.normalized.subjects->at(0).name, std::string("Networks"));
    request["subjects"].push_back(request["subjects"][0]);
    REQUIRE(!validator.validate(request.dump()).ok);
    request["subjects"].erase(1);
    request["telegram_messages"] = {{{"chat_id","c1"},{"message_id","1"},{"text","fixture"}}};
    REQUIRE(!validator.validate(request.dump()).ok);
}
