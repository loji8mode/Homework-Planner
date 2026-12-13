#include "testing.h"
#include "../src/processing/DateResolver.h"

using namespace pcserver;

TEST_CASE("завтра resolves to current date + 1 day") {
    auto d = resolveRelativeDate("завтра", "2026-09-10T12:00:00");
    REQUIRE(d.has_value());
    REQUIRE_EQ(*d, std::string("2026-09-11"));
}

TEST_CASE("сьогодні resolves to the same date") {
    auto d = resolveRelativeDate("сьогодні", "2026-09-10T12:00:00");
    REQUIRE(d.has_value());
    REQUIRE_EQ(*d, std::string("2026-09-10"));
}

TEST_CASE("післязавтра resolves to current date + 2 days") {
    auto d = resolveRelativeDate("післязавтра", "2026-09-10T12:00:00");
    REQUIRE(d.has_value());
    REQUIRE_EQ(*d, std::string("2026-09-12"));
}

TEST_CASE("до понеділка resolves to the next Monday (2026-09-10 is a Thursday)") {
    auto d = resolveRelativeDate("до понеділка", "2026-09-10T12:00:00");
    REQUIRE(d.has_value());
    REQUIRE_EQ(*d, std::string("2026-09-14"));
}

TEST_CASE("до четверга when today IS Thursday resolves to next week, not today") {
    // 2026-09-10 is itself a Thursday; "until Thursday" said on a Thursday
    // should mean next Thursday, not today.
    auto d = resolveRelativeDate("до четверга", "2026-09-10T12:00:00");
    REQUIRE(d.has_value());
    REQUIRE_EQ(*d, std::string("2026-09-17"));
}

TEST_CASE("absolute numeric deadlines resolve with or without surrounding text") {
    const std::string today = "2026-12-10T12:00:00";
    REQUIRE(resolveRelativeDate("15.12.2026", today) == "2026-12-15");
    REQUIRE(resolveRelativeDate("понеділок, 14.12.2026", today) == "2026-12-14");
    REQUIRE(resolveRelativeDate("здати до 7.1.2027", today) == "2027-01-07");
    REQUIRE(resolveRelativeDate("Дедлайн: 2026-12-15.", today) == "2026-12-15");
}

TEST_CASE("an explicit deadline takes precedence over a relative phrase") {
    const std::string today = "2026-12-10T12:00:00";
    REQUIRE(resolveRelativeDate("завтра, 14.12.2026", today) == "2026-12-14");
}

TEST_CASE("explicit deadlines must be valid and unambiguous") {
    const std::string today = "2026-12-10T12:00:00";
    REQUIRE(!resolveRelativeDate("до понеділка, 31.02.2027", today));
    REQUIRE(!resolveRelativeDate("29.02.2027", today));
    REQUIRE(resolveRelativeDate("29.02.2028", today) == "2028-02-29");
    REQUIRE(!resolveRelativeDate("14.12.2026 або 2026-12-15", today));
    REQUIRE(!resolveRelativeDate("14.12.2026-15.12.2026", today));
    REQUIRE(resolveRelativeDate("14.12.2026 (2026-12-14)", today) == "2026-12-14");
}

TEST_CASE("unrecognized phrase returns nullopt, never a guess") {
    auto d = resolveRelativeDate("на наступному тижні колись", "2026-09-10T12:00:00");
    REQUIRE(!d.has_value());
}

TEST_CASE("addDaysToIsoDate crosses a month boundary correctly") {
    auto d = addDaysToIsoDate("2026-01-30", 3);
    REQUIRE(d.has_value());
    REQUIRE_EQ(*d, std::string("2026-02-02"));
}

TEST_CASE("addDaysToIsoDate crosses a year boundary correctly") {
    auto d = addDaysToIsoDate("2026-12-30", 5);
    REQUIRE(d.has_value());
    REQUIRE_EQ(*d, std::string("2027-01-04"));
}

TEST_CASE("extractDatePart handles date-only and full datetime input") {
    auto d1 = extractDatePart("2026-09-10");
    auto d2 = extractDatePart("2026-09-10T08:15:00Z");
    REQUIRE(d1.has_value());
    REQUIRE(d2.has_value());
    REQUIRE_EQ(*d1, *d2);
}

TEST_CASE("malformed current_datetime yields nullopt instead of guessing") {
    auto d = resolveRelativeDate("завтра", "not-a-date");
    REQUIRE(!d.has_value());
}
