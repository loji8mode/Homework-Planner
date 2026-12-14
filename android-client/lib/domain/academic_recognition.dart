import 'academic_plan.dart';
import 'date_utils.dart';
import 'deterministic_homework.dart';
import 'schedule_deadline.dart';
import 'timetable.dart';

enum AcademicRecognitionKind {
  assignment('new_assignment'),
  update('assignment_update'),
  requirements('requirement_update'),
  deadline('deadline_update'),
  reminder('reminder'),
  cancellation('cancellation'),
  event('academic_event'),
  resource('resource'),
  announcement('announcement'),
  uncertain('uncertain'),
  irrelevant('irrelevant');

  const AcademicRecognitionKind(this.wire);
  final String wire;

  static AcademicRecognitionKind? read(Object? value) =>
      values.where((kind) => kind.wire == value).firstOrNull;

  bool get reviewable => switch (this) {
    assignment ||
    update ||
    requirements ||
    deadline ||
    reminder ||
    cancellation ||
    uncertain => true,
    _ => false,
  };

  String get reviewLabel => switch (this) {
    update => 'Уточнення наявного завдання',
    requirements => 'Зміна вимог',
    deadline => 'Зміна терміну',
    reminder => 'Нагадування',
    cancellation => 'Скасування',
    uncertain => 'Потребує уточнення',
    _ => 'Нове завдання',
  };
}

typedef RecognitionDeadline = ({
  String? date,
  String? time,
  String? source,
  ScheduleDeadlineIntent? intent,
  int? reference,
});

/// Resolves only a deadline expression recovered from a source span. An empty
/// or conflicting claim does not fall back to a date elsewhere in the document.
RecognitionDeadline resolveRecognitionDeadline({
  required String? phrase,
  required String? span,
  required DateTime? reference,
  required String timezone,
  required AcademicPlan? plan,
  required WeekAnchor? anchor,
  required List<TimetableSlot> slots,
  required int? subjectId,
  required String? subject,
}) {
  const unresolved = (
    date: null,
    time: null,
    source: null,
    intent: null,
    reference: null,
  );
  if (phrase == null || span == null || !span.contains(phrase))
    return unresolved;
  // Full-year calendar expressions are usable without a publication instant.
  final dateAnchor =
      reference ??
      (RegExp(r'(?<!\d)\d{4}(?!\d)').hasMatch(phrase)
          ? DateTime.utc(2000)
          : null);
  if (dateAnchor == null) return unresolved;
  final intent = readScheduleIntent(phrase);
  if (intent != null) {
    final original = readScheduleIntent(span);
    final effective = original ?? intent;
    final local = reference == null
        ? null
        : timetableLocalTime(reference, timezone);
    if (local == null) return unresolved;
    final date = plan?.adopted == true && subjectId != null
        ? plan!.nextDate(subjectId, local, anchor, intent: effective)
        : subject != null &&
              (effective == ScheduleDeadlineIntent.preparation ||
                  effective == ScheduleDeadlineIntent.either)
        ? nextLessonDate(slots, subject, local, anchor: anchor)
        : null;
    return (
      date: date == null ? null : formatIsoDate(date),
      time: null,
      source: date == null ? null : 'timetable',
      intent: effective,
      reference: reference!.millisecondsSinceEpoch,
    );
  }
  final explicit = explicitHomeworkDeadline('до $phrase', dateAnchor, timezone);
  return explicit == null
      ? unresolved
      : (
          date: explicit.date,
          time: explicit.time,
          source: 'explicit',
          intent: null,
          reference: null,
        );
}

String academicWorkKey(String? value) =>
    normalizeHomeworkText(value ?? '')
        .replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

class VerifiedAcademicEvidence {
  const VerifiedAcademicEvidence({
    required this.kind,
    required this.spans,
    this.workId,
    this.workType,
    this.existingId,
    this.deadlinePhrase,
    this.deadlineSpan,
    this.uncertain = false,
  });
  final AcademicRecognitionKind kind;
  final List<String> spans;
  final String? workId, workType, deadlinePhrase, deadlineSpan, existingId;
  final bool uncertain;
}

/// A source can state a schedule relation without a weekday or calendar
/// date. Recover that narrow case when the selected span unambiguously
/// uses “by the next lesson”. No date is taken from other cited messages.
String? singleSchedulePhrase(String span) {
  final matches = RegExp(
    r'(?<!\p{L})(?:до\s+наступн\p{L}*\s+(?:пар|занят|урок|практик|практичн|лекц)\p{L}*|by\s+(?:the\s+)?next\s+(?:class|lesson|lecture|practical))(?!\p{L})',
    unicode: true,
    caseSensitive: false,
  ).allMatches(span).toList();
  return matches.length == 1 ? matches.single[0] : null;
}

String academicWorkIdentity(String title, String? work) {
  if (work == null) return '';
  final material = normalizeHomeworkText('$title $work');
  final type = const {
    'практич': 'practical',
    'лаборатор': 'lab',
    'самостійн': 'independent',
    'курсов': 'coursework',
    'laboratory': 'lab',
    'practical': 'practical',
    'self-study': 'independent',
  }.entries.where((entry) => material.contains(entry.key)).firstOrNull;
  final number = RegExp(r'\d+').firstMatch(work)?.group(0);
  return type == null || number == null ? '' : '${type.value}:$number';
}

/// Computes a missing model deadline only from selected evidence of this
/// obligation. Distinct eligible dates or dates attached to an event stay
/// unresolved. No fallback runs after a model claim was rejected.
RecognitionDeadline recoverRecognitionDeadline({
  required Iterable<(String, DateTime?)> evidence,
  required String timezone,
  required AcademicPlan? plan,
  required WeekAnchor? anchor,
  required List<TimetableSlot> slots,
  required int? subjectId,
  required String? subject,
}) {
  const unresolved = (
    date: null,
    time: null,
    source: null,
    intent: null,
    reference: null,
  );
  final selected = <RecognitionDeadline>[];
  final excluded = RegExp(
    r'(?<!\p{L})(?:консультац\p{L}*|іспит\p{L}*|екзамен\p{L}*|довідково|орієнтовно|не\s+уточнил\p{L}*|не\s+визначил\p{L}*|або|чи)(?!\p{L})',
    unicode: true,
    caseSensitive: false,
  );
  final hasCalendarAnchor = RegExp(
    r'(?<!\d)(?:\d{4}-\d{2}-\d{2}|\d{1,2}\.\d{1,2}\.\d{4})(?!\d)',
  );
  for (final (span, reference) in evidence) {
    if (excluded.hasMatch(span)) continue;
    final schedule = singleSchedulePhrase(span);
    if (schedule != null) {
      final due = resolveRecognitionDeadline(
        phrase: schedule,
        span: span,
        reference: reference,
        timezone: timezone,
        plan: plan,
        anchor: anchor,
        slots: slots,
        subjectId: subjectId,
        subject: subject,
      );
      if (due.date != null || due.intent != null) selected.add(due);
      continue;
    }
    final dateAnchor =
        reference ??
        (hasCalendarAnchor.hasMatch(span) ? DateTime.utc(2000) : null);
    if (dateAnchor == null) continue;
    final due = explicitHomeworkDeadline(span, dateAnchor, timezone);
    if (due != null) {
      selected.add((
        date: due.date,
        time: due.time,
        source: 'explicit',
        intent: null,
        reference: null,
      ));
    }
  }
  final keys = {for (final due in selected) (due.date, due.time, due.intent)};
  return keys.length == 1 ? selected.first : unresolved;
}
