#pragma once
#include "../validation/SchemaValidator.h"
#include <vector>
#include <string>
#include <optional>

namespace pcserver {

// Deterministic, C++-only post-processing applied to the LLM's raw
// candidate tasks AFTER SchemaValidator::validate() succeeds. This is
// where the project's LLM/C++ responsibility split lives:
//   - LLM's job: semantic extraction only — spot a real academic task in
//     noisy text and preserve evidence for it (including the deadline
//     wording verbatim, as deadlinePhrase).
//   - C++'s job (this file): resolve dates, merge duplicates, resolve
//     conflicts, and score confidence/priority.
// See docs/ARCHITECTURE.md "LLM/C++ responsibility split" for the full
// rationale (this split exists because the model got observable things
// wrong when asked to do them: it computed relative dates incorrectly,
// and failed to merge a Telegram-sourced and website-sourced mention of
// the same assignment into one task).
//
// Called once per completed job, on whichever candidate list passed
// validation (first attempt or repair retry), before task_id assignment.
std::vector<ExtractedTask> postProcessTasks(std::vector<ExtractedTask> candidates,
                                             const std::string& currentDatetimeIso);

// --- Individual steps, exposed for direct unit testing ---

// Resolves each task's deadlinePhrase (LLM-supplied raw evidence text)
// into task.deadline (an ISO date), using DateResolver. Leaves deadline
// null if the phrase is absent or doesn't match a known pattern — this
// never guesses, same as DateResolver itself.
void resolveDeadlines(std::vector<ExtractedTask>& tasks, const std::string& currentDatetimeIso);

// Merges candidate tasks that are almost certainly the same real-world
// assignment: same (exact, case-sensitive) subject AND same resolved
// deadline, both non-null. This is a deliberately conservative,
// explainable heuristic — see docs/ARCHITECTURE.md for its known
// limitations (won't catch a same-task pair with different or missing
// deadlines or subjects; could over-merge two genuinely distinct
// assignments in the same subject due the same day). Call this AFTER
// resolveDeadlines. Preserves the relative order of first appearance.
std::vector<ExtractedTask> mergeDuplicateTasks(std::vector<ExtractedTask> tasks);

// Confidence grows with corroborating evidence — more independent sources
// referencing the same (merged) task means more certainty it's real and
// was captured correctly — never with anything the model claims about
// itself (the model is never asked for a confidence value at all).
// Saturates at 1.0; a single source gets a moderate 0.5 baseline, not 0,
// since the LLM already filtered out non-tasks before this point.
double computeConfidence(size_t sourceCount);

// Priority is derived purely from urgency: days remaining until the
// resolved deadline, relative to currentDatetimeIso. A null deadline
// yields null priority — urgency isn't guessable without a deadline.
std::optional<std::string> computePriority(const std::optional<std::string>& deadlineIso,
                                            const std::string& currentDatetimeIso);

} // namespace pcserver
