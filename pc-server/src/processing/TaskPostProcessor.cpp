#include "TaskPostProcessor.h"
#include "DateResolver.h"
#include <map>
#include <algorithm>

namespace pcserver {

void resolveDeadlines(std::vector<ExtractedTask>& tasks, const std::string& currentDatetimeIso) {
    for (auto& t : tasks) {
        if (!t.deadlinePhrase || t.deadlinePhrase->empty()) {
            t.deadline = std::nullopt;
            continue;
        }
        t.deadline = resolveRelativeDate(*t.deadlinePhrase, currentDatetimeIso);
    }
}

namespace {

bool sameSource(const TaskSource& a, const TaskSource& b) {
    return a.sourceType == b.sourceType && a.chatId == b.chatId && a.messageId == b.messageId &&
           a.websiteId == b.websiteId;
}

ExtractedTask mergeGroup(std::vector<ExtractedTask> group) {
    ExtractedTask merged = std::move(group.front());
    for (size_t i = 1; i < group.size(); ++i) {
        ExtractedTask& other = group[i];

        // Prefer the more descriptive (longer) title — an arbitrary but
        // deterministic and documented tie-break.
        if (other.title.size() > merged.title.size()) merged.title = other.title;

        // Prefer the longer non-null description; take whichever side has
        // one if only one does.
        if (!merged.description || merged.description->empty()) {
            merged.description = other.description;
        } else if (other.description && other.description->size() > merged.description->size()) {
            merged.description = other.description;
        }

        // First non-null status wins. Simplistic conflict handling,
        // documented in TaskPostProcessor.h — genuinely conflicting status
        // claims across sources aren't reconciled any more cleverly than
        // this today.
        if (!merged.status && other.status) merged.status = other.status;

        merged.attachmentIds.insert(merged.attachmentIds.end(),
                                    other.attachmentIds.begin(), other.attachmentIds.end());
        // Union of sources, de-duplicated.
        for (auto& s : other.sources) {
            bool dup = std::any_of(merged.sources.begin(), merged.sources.end(),
                                    [&](const TaskSource& existing) { return sameSource(existing, s); });
            if (!dup) merged.sources.push_back(std::move(s));
        }
    }
    return merged;
}

} // namespace

std::vector<ExtractedTask> mergeDuplicateTasks(std::vector<ExtractedTask> tasks) {
    // Group indices by (subject, deadline) where both are non-null.
    // Anything without both stays in its own singleton group, in original
    // order — never merged on a guess.
    std::map<std::pair<std::string, std::string>, std::vector<size_t>> groups;


    for (size_t i = 0; i < tasks.size(); ++i) {
        const auto& t = tasks[i];
        if (t.subject && !t.subject->empty() && t.deadline && !t.deadline->empty()) {
            groups[{*t.subject, *t.deadline}].push_back(i);
        }
    }

    std::vector<ExtractedTask> result;
    result.reserve(tasks.size());

    // Walk original order, emitting each task's merged form exactly once
    // (the first time any member of its group is encountered).
    std::vector<bool> keepSeparate(tasks.size(), false);
    for (const auto& entry : groups) {
        const auto& indices = entry.second;
        const bool hasAttachments = std::any_of(indices.begin(), indices.end(), [&](size_t idx) {
            return !tasks[idx].attachmentIds.empty();
        });
        const auto& firstTitle = tasks[indices.front()].title;
        const bool sameTitle = std::all_of(indices.begin(), indices.end(), [&](size_t idx) {
            return tasks[idx].title == firstTitle;
        });
        // Shared subject and date alone are insufficient to move file evidence.
        if (hasAttachments && !sameTitle) {
            for (size_t idx : indices) keepSeparate[idx] = true;
        }
    }
    std::vector<bool> emitted(tasks.size(), false);
    for (size_t i = 0; i < tasks.size(); ++i) {
        if (emitted[i]) continue;
        const auto& t = tasks[i];

        if (!keepSeparate[i] && t.subject && !t.subject->empty() && t.deadline && !t.deadline->empty()) {
            const auto& indices = groups.at({*t.subject, *t.deadline});
            std::vector<ExtractedTask> group;
            group.reserve(indices.size());
            for (size_t idx : indices) {
                group.push_back(std::move(tasks[idx]));
                emitted[idx] = true;
            }
            result.push_back(mergeGroup(std::move(group)));
        } else {
            result.push_back(std::move(tasks[i]));
            emitted[i] = true;
        }
    }

    return result;
}

double computeConfidence(size_t sourceCount) {
    if (sourceCount == 0) return 0.0; // shouldn't happen post-validation (sources required non-empty)
    double confidence = 0.5 + 0.15 * static_cast<double>(sourceCount - 1);
    return std::min(1.0, confidence);
}

std::optional<std::string> computePriority(const std::optional<std::string>& deadlineIso,
                                            const std::string& currentDatetimeIso) {
    if (!deadlineIso || deadlineIso->empty()) return std::nullopt;
    auto today = extractDatePart(currentDatetimeIso);
    if (!today) return std::nullopt;
    auto days = daysBetweenIsoDates(*today, *deadlineIso);
    if (!days) return std::nullopt;

    if (*days <= 1) return std::string("high");   // due today, tomorrow, or already overdue
    if (*days <= 3) return std::string("medium");
    return std::string("low");
}

std::vector<ExtractedTask> postProcessTasks(std::vector<ExtractedTask> candidates,
                                             const std::string& currentDatetimeIso) {
    resolveDeadlines(candidates, currentDatetimeIso);
    auto merged = mergeDuplicateTasks(std::move(candidates));
    for (auto& t : merged) {
        t.confidence = computeConfidence(t.sources.size());
        t.priority = computePriority(t.deadline, currentDatetimeIso);
    }
    return merged;
}

} // namespace pcserver
