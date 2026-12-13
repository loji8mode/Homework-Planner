#include "DateResolver.h"
#include <regex>
#include <sstream>
#include <iomanip>
#include <map>
#include <algorithm>

namespace pcserver {

namespace {

struct CivilDate { int y; int m; int d; };

bool isValidCalendarDate(const CivilDate& date) {
    if (date.y < 1 || date.m < 1 || date.m > 12 || date.d < 1) return false;

    constexpr int daysInMonth[] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    const bool leapYear = date.y % 4 == 0 && (date.y % 100 != 0 || date.y % 400 == 0);
    const int maxDay = daysInMonth[date.m - 1] + (date.m == 2 && leapYear);
    return date.d <= maxDay;
}

// Howard Hinnant's civil_from_days / days_from_civil algorithms
// (public domain / CC0 style date algorithms, reimplemented here in full;
// no external date library dependency).
long long daysFromCivil(int y, unsigned m, unsigned d) {
    y -= m <= 2;
    const long long era = (y >= 0 ? y : y - 399) / 400;
    const unsigned yoe = static_cast<unsigned>(y - era * 400);
    const unsigned doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
    const unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + static_cast<long long>(doe) - 719468;
}

CivilDate civilFromDays(long long z) {
    z += 719468;
    const long long era = (z >= 0 ? z : z - 146096) / 146097;
    const unsigned doe = static_cast<unsigned>(z - era * 146097);
    const unsigned yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    const long long y = static_cast<long long>(yoe) + era * 400;
    const unsigned doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    const unsigned mp = (5 * doy + 2) / 153;
    const unsigned d = doy - (153 * mp + 2) / 5 + 1;
    const unsigned m = mp + (mp < 10 ? 3 : -9);
    CivilDate cd;
    cd.y = static_cast<int>(y + (m <= 2));
    cd.m = static_cast<int>(m);
    cd.d = static_cast<int>(d);
    return cd;
}

// 0=Sunday .. 6=Saturday
int weekdayFromDays(long long z) {
    return static_cast<int>(z >= -4 ? (z + 4) % 7 : (z + 5) % 7 + 6);
}

std::optional<CivilDate> parseIsoDate(const std::string& s) {
    static const std::regex re(R"(^(\d{4})-(\d{2})-(\d{2}))");
    std::smatch m;
    if (!std::regex_search(s, m, re)) return std::nullopt;
    CivilDate cd;
    cd.y = std::stoi(m[1]);
    cd.m = std::stoi(m[2]);
    cd.d = std::stoi(m[3]);
    if (!isValidCalendarDate(cd)) return std::nullopt;
    return cd;
}

std::string formatIsoDate(const CivilDate& cd) {
    std::ostringstream oss;
    oss << std::setfill('0') << std::setw(4) << cd.y << "-"
        << std::setw(2) << cd.m << "-" << std::setw(2) << cd.d;
    return oss.str();
}

std::string toLowerUtf8Ascii(std::string s) {
    // Only folds ASCII case; Ukrainian text here is already matched against
    // fixed lowercase Cyrillic keyword tables below (Cyrillic has no ASCII
    // case to fold), so this only affects any incidental ASCII letters.
    std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) {
        return (c >= 'A' && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : static_cast<char>(c);
    });
    return s;
}

// weekday genitive forms as used after "до" (by/until <weekday>) -> 0=Sun..6=Sat
const std::map<std::string, int>& weekdayGenitiveMap() {
    static const std::map<std::string, int> m = {
        {"понеділка", 1},
        {"вівторка", 2},
        {"середи", 3},
        {"четверга", 4},
        {"п'ятниці", 5},
        {"пятниці", 5},
        {"суботи", 6},
        {"неділі", 0},
    };
    return m;
}

// English weekday names -> 0=Sun..6=Sat, for source text in English
// (e.g. website pages), matched the same "next upcoming, never today" way
// as the Ukrainian genitive forms above.
const std::map<std::string, int>& englishWeekdayMap() {
    static const std::map<std::string, int> m = {
        {"monday", 1}, {"tuesday", 2}, {"wednesday", 3}, {"thursday", 4},
        {"friday", 5}, {"saturday", 6}, {"sunday", 0},
    };
    return m;
}

} // namespace

std::optional<std::string> extractDatePart(const std::string& isoDatetime) {
    auto cd = parseIsoDate(isoDatetime);
    if (!cd) return std::nullopt;
    return formatIsoDate(*cd);
}

std::optional<std::string> addDaysToIsoDate(const std::string& isoDate, int count) {
    auto cd = parseIsoDate(isoDate);
    if (!cd) return std::nullopt;
    long long z = daysFromCivil(cd->y, static_cast<unsigned>(cd->m), static_cast<unsigned>(cd->d));
    return formatIsoDate(civilFromDays(z + count));
}

std::optional<int> daysBetweenIsoDates(const std::string& fromIso, const std::string& toIso) {
    auto a = parseIsoDate(fromIso);
    auto b = parseIsoDate(toIso);
    if (!a || !b) return std::nullopt;
    long long za = daysFromCivil(a->y, static_cast<unsigned>(a->m), static_cast<unsigned>(a->d));
    long long zb = daysFromCivil(b->y, static_cast<unsigned>(b->m), static_cast<unsigned>(b->d));
    return static_cast<int>(zb - za);
}

std::optional<std::string> resolveRelativeDate(const std::string& phrase,
                                                 const std::string& currentDatetimeIso) {
    auto todayOpt = extractDatePart(currentDatetimeIso);
    if (!todayOpt) return std::nullopt;
    const std::string& today = *todayOpt;

    std::string p = toLowerUtf8Ascii(phrase);
    size_t start = p.find_first_not_of(" \t\r\n");
    size_t end = p.find_last_not_of(" \t\r\n.,!?;:");
    if (start == std::string::npos || end == std::string::npos) return std::nullopt;
    p = p.substr(start, end - start + 1);
    if (p.empty()) return std::nullopt;

    // An explicit calendar date takes precedence over weekday wording, such as
    // "понеділок, 14.12.2026". Keep the deadline unset if the date is impossible
    // or if the extracted phrase contains more than one distinct date.
    static const std::regex absoluteDate(
        R"((?:^|[^0-9.])(?:(\d{4})-(\d{2})-(\d{2})|(\d{1,2})\.(\d{1,2})\.(\d{4}))(?![0-9]|\.[0-9]))");
    std::optional<std::string> explicitDate;
    for (auto it = std::sregex_iterator(p.begin(), p.end(), absoluteDate);
         it != std::sregex_iterator(); ++it) {
        const auto& match = *it;
        const CivilDate date = match[1].matched
            ? CivilDate{std::stoi(match[1]), std::stoi(match[2]), std::stoi(match[3])}
            : CivilDate{std::stoi(match[6]), std::stoi(match[5]), std::stoi(match[4])};
        if (!isValidCalendarDate(date)) return std::nullopt;

        const auto iso = formatIsoDate(date);
        if (explicitDate && *explicitDate != iso) return std::nullopt;
        explicitDate = iso;
    }
    if (explicitDate) return explicitDate;

    // Substring search rather than exact match: the LLM is asked to extract
    // a short phrase verbatim, but may include a little surrounding text
    // ("Due Friday.", "здати до п'ятниці") — matching on the keyword itself
    // is more robust to that than requiring an exact match, at the small
    // cost of also matching if the keyword appears incidentally elsewhere
    // in a longer, non-deadline phrase. Longer/more specific patterns are
    // checked first where one is a substring of another (e.g.
    // "післязавтра" contains "завтра").
    if (p.find("післязавтра") != std::string::npos) return addDaysToIsoDate(today, 2);
    if (p.find("сьогодні") != std::string::npos) return today;
    if (p.find("завтра") != std::string::npos) return addDaysToIsoDate(today, 1);
    if (p.find("вчора") != std::string::npos) return addDaysToIsoDate(today, -1);

    auto cd = parseIsoDate(today);
    if (!cd) return std::nullopt;
    long long z = daysFromCivil(cd->y, static_cast<unsigned>(cd->m), static_cast<unsigned>(cd->d));
    int currentWeekday = weekdayFromDays(z);

    auto resolveWeekday = [&](int targetWeekday) {
        int delta = targetWeekday - currentWeekday;
        if (delta <= 0) delta += 7; // "until X" / "X" means the next upcoming X, not today
        return addDaysToIsoDate(today, delta);
    };

    for (const auto& [word, targetWeekday] : weekdayGenitiveMap()) {
        if (p.find(word) != std::string::npos) return resolveWeekday(targetWeekday);
    }
    for (const auto& [word, targetWeekday] : englishWeekdayMap()) {
        if (p.find(word) != std::string::npos) return resolveWeekday(targetWeekday);
    }

    return std::nullopt;
}

} // namespace pcserver
