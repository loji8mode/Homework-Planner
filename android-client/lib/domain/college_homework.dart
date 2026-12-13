import 'college.dart';
import 'date_utils.dart';
import 'deterministic_homework.dart';

enum CollegeProcessingMode { qwen, deterministic, hybrid }

class CollegeRuleResult {
  const CollegeRuleResult(
    this.confidence,
    this.rules,
    this.uncertainty, {
    this.subject,
    this.deadline,
    this.time,
  });

  final HomeworkConfidence confidence;
  final List<String> rules;
  final List<String> uncertainty;
  final String? subject;
  final String? deadline;
  final String? time;
}

/// LCloud's assigned-work cards are authoritative. A lesson may be relevant
/// for review, but its title or a generic resource alone is not an assignment.
class CollegeHomework {
  const CollegeHomework();

  CollegeRuleResult? classify(CollegePage page, {DateTime? reference}) {
    if (!isCollegeUrl(page.url) ||
        page.key.isEmpty ||
        page.title.trim().isEmpty) {
      return null;
    }
    if (page.assignmentId != null) {
      if (page.key.substring(collegeProfile(page.key).length) != 'task:${page.assignmentId}' ||
          !RegExp(r'^\d+$').hasMatch(page.assignmentId!) ||
          (page.deadline != null && parseIsoDate(page.deadline!) == null)) {
        return null;
      }
      return CollegeRuleResult(
        HomeworkConfidence.high,
        [
          'lcloud-assigned-work-card',
          if (page.deadline != null) 'structured-due-date',
          if (page.deadlineTime != null) 'structured-due-time',
        ],
        [if (page.subject == null) 'Subject missing in the assignment card'],
        subject: page.subject,
        deadline: page.deadline,
        time: page.deadlineTime,
      );
    }
    if (page.description.trim().isEmpty) return null;
    final candidates = const DeterministicHomework().extract(
      [
        HomeworkMessage(
          id: 1,
          sentAt: reference ?? DateTime.utc(2000),
          text: page.description,
        ),
      ],
      timezone: reference == null ? '' : 'Europe/Kyiv',
      chatSubject: page.subject,
    );
    final viable = candidates
        .where(
          (item) =>
              item.confidence != HomeworkConfidence.low && !item.cancelled,
        )
        .toList();
    if (viable.isEmpty) return null;
    final candidate = viable.length == 1 ? viable.single : null;
    return CollegeRuleResult(
      HomeworkConfidence.medium,
      const ['lesson-assignment-language'],
      const [
        'The lesson has no structured assignment card. Check whether the instruction is assigned work.',
      ],
      subject: page.subject ?? candidate?.subject,
      deadline: candidate?.deadline,
      time: candidate?.time,
    );
  }
}
