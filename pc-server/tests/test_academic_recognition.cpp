#include "testing.h"
#include "../src/api/Handlers.h"
#include "../src/processing/AcademicRecognition.h"

using namespace pcserver;
using nlohmann::json;

namespace {
struct RecordingModel : ILLMClient {
    json response={{"items",json::array()}};
    mutable std::vector<LlmCompletionRequest> inputs;

    LlmCompletionResult complete(const LlmCompletionRequest& request) const override {
        inputs.push_back(request);
        LlmCompletionResult result;
        result.ok=true;
        result.rawOutputText=response.dump();
        return result;
    }

    bool isAvailable() const override {return true;}
};

json messageInput() {
    return {
        {"focus",7},
        {"messages",json::array({
            {{"id",6},{"text","Старий конспект."},{"date","2026-12-13"},{"reply_to",nullptr}},
            {{"id",7},{"text","Здайте звіт до п’ятниці."},{"date","2026-12-14"},{"reply_to",6}}
        })},
        {"subjects",json::array({{{"id",1},{"name","Фізика"}}})}
    };
}

json proposed(const json& evidence) {
    return {{"kind","new_assignment"},{"title","Звіт"},{"subject_id","1"},
            {"evidence",evidence},{"deadline_ref",2},{"deadline_phrase","до п'ятниці"},
            {"work_id",nullptr},{"requirements",json::array({"Здати звіт."})},
            {"existing_id",nullptr},{"belongs_to_document_work",false}};
}
}

TEST_CASE("academic recognition reconstructs original punctuation and separates instructions from source data") {
    RecordingModel model;
    model.response["items"].push_back(proposed(json::array({2})));
    const auto result=recognizeTelegram(model,messageInput());
    REQUIRE_EQ(result["items"].size(),size_t(1));
    REQUIRE_EQ(result["items"][0]["deadline"]["phrase"].get<std::string>(),std::string("до п’ятниці"));
    REQUIRE_EQ(result["items"][0]["evidence"][0]["text"].get<std::string>(),std::string("Здайте звіт до п’ятниці."));
    REQUIRE(model.inputs[0].systemPrompt.find("Здайте звіт")==std::string::npos);
    REQUIRE(model.inputs[0].prompt.find("Здайте звіт")!=std::string::npos);
}

TEST_CASE("fabricated and nonfocused evidence ids never yield an academic proposal") {
    RecordingModel model;
    for (const auto& claim : {json::array({1}),json::array({2,999}),json::array({4294967298LL}),json::array({0})}) {
        model.response["items"]=json::array({proposed(claim)});
        const auto result=recognizeTelegram(model,messageInput());
        REQUIRE(result["items"].empty());
        REQUIRE_EQ(result["evidence_rejected"].get<int>(),1);
    }
}

TEST_CASE("a forged deadline does not erase a supported assignment") {
    RecordingModel model;
    auto item=proposed(json::array({2}));
    item["deadline_phrase"]="до суботи";
    item["subject_id"]="unknown";
    model.response["items"].push_back(item);
    const auto result=recognizeTelegram(model,messageInput());
    REQUIRE_EQ(result["items"].size(),size_t(1));
    REQUIRE(result["items"][0]["deadline"].is_null());
    REQUIRE(result["items"][0]["subject_id"].is_null());
    REQUIRE(result["items"][0]["uncertain_deadline"].get<bool>());
}

TEST_CASE("long academic materials include the final instruction") {
    RecordingModel model;
    NormalizedRequest request;
    WebsitePage page;
    page.websiteId="w1";
    page.content="Тема заняття: Практична робота 8. Мережі\n";
    for (int i=0;i<150;++i) page.content+="Пояснення щодо різних форматів роботи.\n";
    page.content+="Подайте звіт і список використаних джерел.\n";
    request.websitePages.push_back(page);
    REQUIRE(recognizeWebsite(model,request,2600,1400).has_value());
    REQUIRE(model.inputs.size()>1);
    REQUIRE(model.inputs.back().prompt.find("Подайте звіт і список")!=std::string::npos);
    REQUIRE(model.inputs.back().prompt.find("document_work_title")!=std::string::npos);
}

TEST_CASE("academic version does not open the private channel on the public origin") {
    Config config;
    config.authToken="fixture-token";
    config.devicesFile.clear();
    config.publicApi=true;
    auto auth=std::make_shared<Auth>(Auth::load(config));
    ApiHandlers handlers(config,auth,nullptr);
    HttpRequest request;
    request.headers["authorization"]="Bearer fixture-token";
    request.body=R"({"recognition_version":2,"current_datetime":"2026-12-14","timezone":"Europe/Kyiv","website_pages":[{"website_id":"w1","page_url":"https://t.me/example","content":"fictional"}]})";
    const auto result=handlers.createJob(request,{});
    // Public authentication takes precedence over reading the request.
    REQUIRE_EQ(result.status,401);
}

TEST_CASE("document steps reconcile without swallowing a separate self-study deliverable") {
    RecordingModel model;
    auto first=proposed(json::array({5}));
    first["title"]="Етап 1. Побудова звіту";
    first["deadline_ref"]=nullptr;
    first["deadline_phrase"]=nullptr;
    auto second=first;
    second["title"]="Етап 2. Перевірка результату";
    second["evidence"]=json::array({6});
    auto independent=first;
    independent["title"]="Скласти карту адрес";
    independent["evidence"]=json::array({3});
    model.response["items"]=json::array({first,second,independent});
    NormalizedRequest request;
    WebsitePage page;
    page.websiteId="w1";
    page.content="Тема заняття: Практична робота 8 про мережі\n"
        "Самостійна робота\nОкремо складіть карту адрес.\nМатеріали\n"
        "Створіть звіт за результатом.\nПеревірте результат і додайте скриншот.";
    request.websitePages.push_back(page);
    const auto result=recognizeWebsite(model,request,5500,1550);
    REQUIRE(result.has_value());
    REQUIRE_EQ(result->size(),size_t(2));
    const auto& grouped=result->front();
    REQUIRE_EQ(grouped.evidenceText.size(),size_t(2));
    REQUIRE(grouped.description->find("скриншот")!=std::string::npos);
    REQUIRE(result->back().description->find("карту адрес")!=std::string::npos);
}
