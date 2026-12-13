#include "testing.h"
#include "../src/processing/TaskPostProcessor.h"
#include "../src/processing/RequestValidator.h"
#include "../src/validation/SchemaValidator.h"
#include "../src/config/Config.h"
#include <fstream>
#include <sstream>

using namespace pcserver;

namespace {

ExtractedTask makeTask(std::optional<std::string> subject, std::string title,
                        std::optional<std::string> deadline, std::vector<TaskSource> sources) {
    ExtractedTask t;
    t.subject = std::move(subject);
    t.title = std::move(title);
    t.deadline = std::move(deadline);
    t.sources = std::move(sources);
    return t;
}

TaskSource telegramSource(std::string chatId, std::string messageId) {
    TaskSource s;
    s.sourceType = "telegram";
    s.chatId = std::move(chatId);
    s.messageId = std::move(messageId);
    return s;
}

TaskSource websiteSource(std::string websiteId) {
    TaskSource s;
    s.sourceType = "website";
    s.websiteId = std::move(websiteId);
    return s;
}

} // namespace

TEST_CASE("file evidence does not merge different assignments with the same subject and date") {
    auto a = makeTask("Math", "Practical 2", "2026-11-12", {telegramSource("c1", "11")});
    auto b = makeTask("Math", "Quiz 3", "2026-11-12", {telegramSource("c1", "12")});
    a.attachmentIds = {"a1"};
    auto tasks = mergeDuplicateTasks({a, b});
    REQUIRE_EQ(tasks.size(), size_t(2));
    REQUIRE_EQ(tasks[0].attachmentIds[0], std::string("a1"));
    REQUIRE(tasks[1].attachmentIds.empty());

    b.title = a.title;
    b.attachmentIds = {"a2"};
    tasks = mergeDuplicateTasks({a, b});
    REQUIRE_EQ(tasks.size(), size_t(1));
    REQUIRE_EQ(tasks[0].attachmentIds.size(), size_t(2));
}

// --- computeConfidence ---

TEST_CASE("computeConfidence: single source gives the 0.5 baseline") {
    REQUIRE_EQ(computeConfidence(1), 0.5);
}

TEST_CASE("computeConfidence: grows with corroborating sources and saturates at 1.0") {
    REQUIRE_EQ(computeConfidence(2), 0.65);
    REQUIRE_EQ(computeConfidence(3), 0.8);
    REQUIRE(computeConfidence(10) == 1.0);
}

// --- computePriority ---

TEST_CASE("computePriority: null deadline yields null priority") {
    REQUIRE(!computePriority(std::nullopt, "2026-09-10T12:00:00").has_value());
}

TEST_CASE("computePriority: due tomorrow is high") {
    auto p = computePriority(std::string("2026-09-11"), "2026-09-10T12:00:00");
    REQUIRE(p.has_value());
    REQUIRE_EQ(*p, std::string("high"));
}

TEST_CASE("computePriority: overdue (deadline in the past) is still high") {
    auto p = computePriority(std::string("2026-09-05"), "2026-09-10T12:00:00");
    REQUIRE(p.has_value());
    REQUIRE_EQ(*p, std::string("high"));
}

TEST_CASE("computePriority: 3 days out is medium") {
    auto p = computePriority(std::string("2026-09-13"), "2026-09-10T12:00:00");
    REQUIRE(p.has_value());
    REQUIRE_EQ(*p, std::string("medium"));
}

TEST_CASE("computePriority: far out is low") {
    auto p = computePriority(std::string("2026-10-01"), "2026-09-10T12:00:00");
    REQUIRE(p.has_value());
    REQUIRE_EQ(*p, std::string("low"));
}

// --- resolveDeadlines ---

TEST_CASE("resolveDeadlines fills deadline from deadlinePhrase without guessing unknown phrasing") {
    std::vector<ExtractedTask> tasks(2);
    tasks[0].deadlinePhrase = "завтра";
    tasks[1].deadlinePhrase = "щось незрозуміле";
    resolveDeadlines(tasks, "2026-09-10T12:00:00");
    REQUIRE(tasks[0].deadline.has_value());
    REQUIRE_EQ(*tasks[0].deadline, std::string("2026-09-11"));
    REQUIRE(!tasks[1].deadline.has_value());
}

TEST_CASE("resolveDeadlines passes an already-absolute date straight through unchanged") {
    std::vector<ExtractedTask> tasks(1);
    tasks[0].deadlinePhrase = "2026-12-25";
    resolveDeadlines(tasks, "2026-09-10T12:00:00");
    REQUIRE(tasks[0].deadline.has_value());
    REQUIRE_EQ(*tasks[0].deadline, std::string("2026-12-25"));
}

TEST_CASE("duplicate reminders (three near-identical mentions of the same homework) "
          "merge into one task with all three sources preserved") {
    std::vector<ExtractedTask> tasks;
    tasks.push_back(makeTask("Математика", "Параграф 12", std::string("2026-09-11"),
                              {telegramSource("c", "1")}));
    tasks.push_back(makeTask("Математика", "Нагадування: параграф 12", std::string("2026-09-11"),
                              {telegramSource("c", "2")}));
    tasks.push_back(makeTask("Математика", "Ще раз нагадую: параграф 12", std::string("2026-09-11"),
                              {telegramSource("c", "3")}));

    auto merged = mergeDuplicateTasks(std::move(tasks));
    REQUIRE_EQ(merged.size(), size_t(1));
    REQUIRE_EQ(merged[0].sources.size(), size_t(3));
    REQUIRE_EQ(computeConfidence(merged[0].sources.size()), 0.8); // 3 corroborating sources
}

TEST_CASE("same-day different-subject tasks are kept as separate tasks, not merged just "
          "because the deadline coincides") {
    std::vector<ExtractedTask> tasks;
    tasks.push_back(makeTask("Математика", "ДЗ математика", std::string("2026-09-11"),
                              {telegramSource("c", "1")}));
    tasks.push_back(makeTask("Історія", "ДЗ історія", std::string("2026-09-11"),
                              {telegramSource("c", "2")}));
    tasks.push_back(makeTask("Фізика", "ДЗ фізика", std::string("2026-09-11"),
                              {telegramSource("c", "3")}));

    auto merged = mergeDuplicateTasks(std::move(tasks));
    REQUIRE_EQ(merged.size(), size_t(3));
}

TEST_CASE("conflicting deadlines for the same subject are kept separate, not silently "
          "reconciled by picking one") {
    std::vector<ExtractedTask> tasks;
    tasks.push_back(makeTask("Історія", "Есе (кажуть до п'ятниці)", std::string("2026-09-11"),
                              {telegramSource("c", "1")}));
    tasks.push_back(makeTask("Історія", "Есе (хтось каже інша дата)", std::string("2026-09-18"),
                              {telegramSource("c", "2")}));

    auto merged = mergeDuplicateTasks(std::move(tasks));
    REQUIRE_EQ(merged.size(), size_t(2)); // TaskPostProcessor does not guess which is right
}

TEST_CASE("a task with a missing (null) subject never merges with anything, even an "
          "otherwise-identical task, since subject match cannot be confirmed") {
    std::vector<ExtractedTask> tasks;
    tasks.push_back(makeTask(std::nullopt, "Невідомий предмет", std::string("2026-09-11"),
                              {telegramSource("c", "1")}));
    tasks.push_back(makeTask("Історія", "Есе", std::string("2026-09-11"), {telegramSource("c", "2")}));

    auto merged = mergeDuplicateTasks(std::move(tasks));
    REQUIRE_EQ(merged.size(), size_t(2));
}

// --- mergeDuplicateTasks ---

TEST_CASE("mergeDuplicateTasks merges same subject + same deadline into one task with unioned sources") {
    std::vector<ExtractedTask> tasks;
    tasks.push_back(makeTask("Історія", "Есе (telegram)", std::string("2026-09-11"),
                              {telegramSource("class-10a", "1010"), telegramSource("class-10a", "1012")}));
    tasks.push_back(makeTask("Історія", "WWII essay (website)", std::string("2026-09-11"),
                              {websiteSource("school-portal")}));

    auto merged = mergeDuplicateTasks(std::move(tasks));
    REQUIRE_EQ(merged.size(), size_t(1));
    REQUIRE_EQ(merged[0].sources.size(), size_t(3));
}

TEST_CASE("mergeDuplicateTasks does not merge different subjects even with the same deadline") {
    std::vector<ExtractedTask> tasks;
    tasks.push_back(makeTask("Історія", "Есе", std::string("2026-09-11"), {telegramSource("c", "1")}));
    tasks.push_back(makeTask("Математика", "ДЗ", std::string("2026-09-11"), {telegramSource("c", "2")}));

    auto merged = mergeDuplicateTasks(std::move(tasks));
    REQUIRE_EQ(merged.size(), size_t(2));
}

TEST_CASE("mergeDuplicateTasks does not merge the same subject with different deadlines") {
    std::vector<ExtractedTask> tasks;
    tasks.push_back(makeTask("Історія", "Есе 1", std::string("2026-09-11"), {telegramSource("c", "1")}));
    tasks.push_back(makeTask("Історія", "Есе 2", std::string("2026-09-18"), {telegramSource("c", "2")}));

    auto merged = mergeDuplicateTasks(std::move(tasks));
    REQUIRE_EQ(merged.size(), size_t(2));
}

TEST_CASE("mergeDuplicateTasks never merges on a null subject or null deadline") {
    std::vector<ExtractedTask> tasks;
    tasks.push_back(makeTask(std::nullopt, "Task A", std::string("2026-09-11"), {telegramSource("c", "1")}));
    tasks.push_back(makeTask(std::nullopt, "Task B", std::string("2026-09-11"), {telegramSource("c", "2")}));
    tasks.push_back(makeTask("Історія", "Task C", std::nullopt, {telegramSource("c", "3")}));
    tasks.push_back(makeTask("Історія", "Task D", std::nullopt, {telegramSource("c", "4")}));

    auto merged = mergeDuplicateTasks(std::move(tasks));
    REQUIRE_EQ(merged.size(), size_t(4)); // no pair shares both a non-null subject AND non-null deadline
}

TEST_CASE("mergeDuplicateTasks does not duplicate an identical source listed twice") {
    std::vector<ExtractedTask> tasks;
    tasks.push_back(makeTask("Історія", "Есе", std::string("2026-09-11"), {telegramSource("c", "1")}));
    tasks.push_back(makeTask("Історія", "Есе знову", std::string("2026-09-11"), {telegramSource("c", "1")}));

    auto merged = mergeDuplicateTasks(std::move(tasks));
    REQUIRE_EQ(merged.size(), size_t(1));
    REQUIRE_EQ(merged[0].sources.size(), size_t(1)); // deduplicated, not 2
}

// --- The regression test for the actual reported bug ---
//
// Uses the real, committed sample_telegram_noisy.json (parsed exactly the
// way the API does), with a hand-written but realistic LLM candidate
// output modeling what the model should now produce under the current
// prompt/schema: three subjects, with the History essay split across a
// Telegram mention ("до п'ятниці") and a website page ("Friday") as TWO
// separate candidates — reproducing the exact bug reported end-to-end.
// This is the test called for explicitly: the final result must contain
// exactly 3 unique tasks, with the History task carrying all 3 sources.
TEST_CASE("dataset regression: Telegram + website History essay merge into one final task") {
    std::ifstream f("data/sample_telegram_noisy.json");
    REQUIRE(f.good());
    std::ostringstream ss;
    ss << f.rdbuf();

    Config cfg;
    RequestValidator rv(cfg);
    auto reqResult = rv.validate(ss.str());
    REQUIRE(reqResult.ok);

    std::string llmOutput = R"({
      "tasks": [
        {
          "subject": "Математика", "title": "Параграф 12, номери 3-8", "description": null,
          "deadline_phrase": "завтра", "status": "open",
          "sources": [
            {"source_type":"telegram","chat_id":"class-10a","message_id":"1002","website_id":null},
            {"source_type":"telegram","chat_id":"class-10a","message_id":"1004","website_id":null},
            {"source_type":"telegram","chat_id":"class-10a","message_id":"1014","website_id":null}
          ]
        },
        {
          "subject": "Фізика", "title": "Задачі 1-5 з розділу Кінематика", "description": null,
          "deadline_phrase": "до понеділка", "status": "open",
          "sources": [
            {"source_type":"telegram","chat_id":"class-10a","message_id":"1007","website_id":null},
            {"source_type":"telegram","chat_id":"class-10a","message_id":"1009","website_id":null}
          ]
        },
        {
          "subject": "Історія", "title": "Есе про Другу світову війну", "description": null,
          "deadline_phrase": "до п'ятниці", "status": "open",
          "sources": [
            {"source_type":"telegram","chat_id":"class-10a","message_id":"1010","website_id":null},
            {"source_type":"telegram","chat_id":"class-10a","message_id":"1012","website_id":null}
          ]
        },
        {
          "subject": "Історія", "title": "WWII essay", "description": "1500-word essay, submit via portal.",
          "deadline_phrase": "Friday", "status": "open",
          "sources": [
            {"source_type":"website","chat_id":null,"message_id":null,"website_id":"school-portal"}
          ]
        }
      ]
    })";

    SchemaValidator sv;
    auto validation = sv.validate(llmOutput, reqResult.normalized);
    REQUIRE(validation.ok);
    REQUIRE_EQ(validation.tasks.size(), size_t(4)); // 4 candidates in, before merging

    auto finalTasks = postProcessTasks(std::move(validation.tasks), reqResult.normalized.currentDatetime);

    REQUIRE_EQ(finalTasks.size(), size_t(3)); // math, physics, ONE merged history task

    const ExtractedTask* history = nullptr;
    for (const auto& t : finalTasks) {
        if (t.subject && *t.subject == "Історія") history = &t;
    }
    REQUIRE(history != nullptr);
    REQUIRE_EQ(history->sources.size(), size_t(3)); // 1010, 1012, and the website page

    bool hasWebsiteSource = false;
    for (const auto& s : history->sources) {
        if (s.sourceType == "website") {
            hasWebsiteSource = true;
            REQUIRE_EQ(*s.websiteId, std::string("school-portal"));
            // page_url/assignment_id must be backfilled from the original
            // request, even though the hand-written LLM output above never
            // mentioned them.
            REQUIRE(s.pageUrl.has_value());
        }
    }
    REQUIRE(hasWebsiteSource);

    // "до п'ятниці" / "Friday" on Thursday 2026-09-10 must resolve to
    // 2026-09-11 (the actual reported bug: the LLM itself had computed
    // 2026-09-13, which is wrong).
    REQUIRE(history->deadline.has_value());
    REQUIRE_EQ(*history->deadline, std::string("2026-09-11"));
}
