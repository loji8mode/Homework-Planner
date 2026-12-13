#pragma once
#include <string>
#include <optional>

namespace pcserver {

// Resolves a small, explicit set of relative-date phrases — Ukrainian
// ("завтра", "післязавтра", "сьогодні", "до понеділка", ...) and English
// weekday names ("Friday", for source text like a website page written in
// English) — against a known current date, per the "resolve using the
// provided current date/time and timezone" instruction. Recognizes explicit
// ISO dates (YYYY-MM-DD) and Ukrainian numeric dates (D.M.YYYY) within the
// extracted phrase. Explicit dates take precedence over relative wording.
// This is a deliberately small rule-based resolver, not a general NLP date
// parser: the LLM's only job is to extract the raw deadline phrase
// verbatim as evidence (see ContextBuilder's OUTPUT REQUIREMENTS and
// SchemaValidator's ExtractedTask::deadlinePhrase) — date computation
// itself always happens here, deterministically, never in the model. See
// docs/ARCHITECTURE.md "LLM/C++ responsibility split".
//
// Matching is substring-based (not exact-string), so a slightly-longer
// extracted phrase ("Due Friday.", "здати до п'ятниці") still resolves —
// see the .cpp for why, and its ordering caveats (longer patterns like
// "післязавтра" are checked before shorter ones they contain, like
// "завтра").
//
// Returns an ISO date (YYYY-MM-DD) if `phrase` matches a known pattern,
// or std::nullopt if it does not (caller must not guess — leave null).
std::optional<std::string> resolveRelativeDate(const std::string& phrase,
                                                 const std::string& currentDatetimeIso);

// Extracts just the YYYY-MM-DD date part from an ISO-8601 datetime string.
// Returns std::nullopt if the input does not start with a plausible date.
std::optional<std::string> extractDatePart(const std::string& isoDatetime);

// Formats an ISO date `count` days after `isoDate` (YYYY-MM-DD in, YYYY-MM-DD out).
// Returns std::nullopt if isoDate is not a valid calendar date.
std::optional<std::string> addDaysToIsoDate(const std::string& isoDate, int count);

// Returns (toIso - fromIso) in whole days (negative if toIso is earlier).
// Returns std::nullopt if either date is not a valid calendar date.
std::optional<int> daysBetweenIsoDates(const std::string& fromIso, const std::string& toIso);

} // namespace pcserver
