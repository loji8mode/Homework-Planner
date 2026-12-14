import 'package:timezone/data/latest_all.dart' as zone_data;
import 'package:timezone/timezone.dart' as tz;

import 'date_utils.dart';
import 'task.dart';
import 'schedule_deadline.dart';
import 'text_utils.dart';

enum WeekParity {
  odd,
  even;

  WeekParity get opposite => this == odd ? even : odd;
}

enum LessonWeeks {
  every,
  odd,
  even;

  bool includes(WeekParity? parity) => this == every || name == parity?.name;
}

DateTime weekMonday(DateTime localDate) => DateTime.utc(
  localDate.year,
  localDate.month,
  localDate.day - localDate.weekday + 1,
);

/// A civil Monday in the timetable timezone, paired with the user's convention.
class WeekAnchor {
  WeekAnchor(DateTime monday, this.parity)
    : monday = DateTime.utc(monday.year, monday.month, monday.day) {
    if (monday.weekday != DateTime.monday) {
      throw ArgumentError('The week anchor must be a Monday.');
    }
  }

  final DateTime monday;
  final WeekParity parity;

  WeekParity parityOn(DateTime localDate) {
    final weeks = weekMonday(localDate).difference(monday).inDays ~/ 7;
    return weeks.isEven ? parity : parity.opposite;
  }
}

bool _zonesLoaded = false;

tz.Location? _location(String timezone) {
  if (!_zonesLoaded) {
    zone_data.initializeTimeZones();
    _zonesLoaded = true;
  }
  return tz.timeZoneDatabase.locations[timezone];
}

/// Projects an instant into the configured IANA timezone. An unknown zone
/// cannot safely supply a date or parity.
DateTime? timetableLocalTime(DateTime instant, String timezone) {
  final zone = _location(timezone);
  return zone == null ? null : tz.TZDateTime.from(instant, zone);
}

/// Old outbox jobs carry a wall-clock timestamp without an offset.
DateTime? timetableLegacyTime(String raw, String timezone) {
  final zone = _location(timezone);
  if (zone == null) return null;
  if (RegExp(r'(Z|[+-]\d{2}:?\d{2})$').hasMatch(raw)) {
    final instant = DateTime.tryParse(raw);
    return instant == null ? null : tz.TZDateTime.from(instant, zone);
  }
  final wall = DateTime.tryParse('${raw}Z');
  if (wall == null) return null;
  return tz.TZDateTime(
    zone,
    wall.year,
    wall.month,
    wall.day,
    wall.hour,
    wall.minute,
    wall.second,
  );
}

/// One lesson slot: a subject at a fixed weekday and time. `weekday` follows
/// DateTime.weekday: 1 = Monday .. 7 = Sunday.
class TimetableSlot {
  const TimetableSlot({
    this.id,
    required this.weekday,
    required this.startMinutes,
    required this.subject,
    this.weeks = LessonWeeks.every,
  });

  final int? id;
  final int weekday;

  /// Minutes since local midnight (e.g. 8:30 -> 510).
  final int startMinutes;
  final String subject;
  final LessonWeeks weeks;

  TimetableSlot copyWith({
    int? weekday,
    int? startMinutes,
    String? subject,
    LessonWeeks? weeks,
  }) => TimetableSlot(
    id: id,
    weekday: weekday ?? this.weekday,
    startMinutes: startMinutes ?? this.startMinutes,
    subject: subject ?? this.subject,
    weeks: weeks ?? this.weeks,
  );
}

abstract interface class TimetableRepository {
  /// Ordered by weekday then start time.
  Future<List<TimetableSlot>> all();

  /// Inserts (id == null) or updates (id set) one slot.
  Future<TimetableSlot> save(TimetableSlot slot);
  Future<void> delete(int id);
  Future<WeekAnchor?> loadAnchor();
  Future<void> saveAnchor(WeekAnchor? anchor);
}

/// Finds the next scheduled lesson strictly after [from]. With no anchor,
/// returns a weekly lesson only when an alternating slot cannot change the
/// deadline's calendar date. The LLM never receives the timetable.
DateTime? nextLessonDate(
  List<TimetableSlot> slots,
  String subject,
  DateTime from, {
  WeekAnchor? anchor,
}) {
  final key = normalizeKey(subject);
  if (key.isEmpty) return null;
  DateTime? best;
  DateTime? bestWeekly;
  for (final slot in slots) {
    if (normalizeKey(slot.subject) != key) continue;
    final daysUntil = (slot.weekday - from.weekday + 7) % 7;
    // Build civil dates separately, so DST cannot shift the weekday or time.
    // Five candidates cover two full alternations, including a skipped DST hour.
    for (var week = 0; week < 5; week++) {
      final day = DateTime.utc(
        from.year,
        from.month,
        from.day + daysUntil + week * 7,
      );
      final hour = slot.startMinutes ~/ 60;
      final minute = slot.startMinutes % 60;
      final candidate = switch (from) {
        tz.TZDateTime zoned => tz.TZDateTime(
          zoned.location,
          day.year,
          day.month,
          day.day,
          hour,
          minute,
        ),
        _ when from.isUtc => DateTime.utc(
          day.year,
          day.month,
          day.day,
          hour,
          minute,
        ),
        _ => DateTime(day.year, day.month, day.day, hour, minute),
      };
      if (!candidate.isAfter(from) ||
          candidate.hour != hour ||
          candidate.minute != minute) {
        continue;
      }
      // If parity is unknown, consider the earliest possible occurrence,
      // then abstain only if it could change the deadline's civil date.
      if (anchor != null && !slot.weeks.includes(anchor.parityOn(day))) {
        continue;
      }
      if (best == null || candidate.isBefore(best)) best = candidate;
      if (slot.weeks == LessonWeeks.every &&
          (bestWeekly == null || candidate.isBefore(bestWeekly))) {
        bestWeekly = candidate;
      }
      break;
    }
  }
  if (anchor == null && best != null) {
    return bestWeekly != null &&
            formatIsoDate(bestWeekly) == formatIsoDate(best)
        ? bestWeekly
        : null;
  }
  return best;
}

/// Phrases that mean "the next scheduled lesson for this subject", matched
/// case/whitespace-insensitively against a task's title and description.
/// Deliberately short and specific: a false match invents a deadline, so
/// this stays a small, reviewable list rather than a broad heuristic.
const List<String> _nextLessonPhrases = [
  'до наступної пари',
  'наступної пари',
  'до наступного заняття',
  'наступного заняття',
  'на наступну пару',
  'next class',
  'next lesson',
];

bool _mentionsNextLesson(ExtractedTask t) {
  final text = '${t.title} ${t.description ?? ''}';
  final intent = t.scheduleIntent ?? readScheduleIntent(text);
  if (intent == ScheduleDeadlineIntent.practical ||
      intent == ScheduleDeadlineIntent.lecture ||
      intent == ScheduleDeadlineIntent.conflicting) {
    return false;
  }
  final haystack = normalizeKey(text);
  return _nextLessonPhrases.any((p) => haystack.contains(normalizeKey(p)));
}

/// Fills in a deadline, from the timetable, for tasks that:
///  - have no deadline from the server,
///  - have a known subject,
///  - mention a "next class" style phrase (see [_nextLessonPhrases]), and
///  - have a timetable slot for that subject.
///
/// Supply a reference from the task's cited evidence in the configured timezone.
/// Every other task is returned unchanged. Pure: no I/O, no LLM involved.
List<ExtractedTask> applyTimetable(
  List<ExtractedTask> tasks,
  List<TimetableSlot> slots,
  DateTime? referenceTime, {
  WeekAnchor? anchor,
  DateTime? Function(ExtractedTask)? evidenceTime,
}) {
  if (slots.isEmpty) return tasks;
  return [
    for (final t in tasks)
      if (t.academicEvidence != null || t.deadline != null || t.subject == null || !_mentionsNextLesson(t))
        t
      else
        _withTimetableDeadline(
          t,
          slots,
          evidenceTime == null ? referenceTime : evidenceTime(t),
          anchor,
        ),
  ];
}

ExtractedTask _withTimetableDeadline(
  ExtractedTask t,
  List<TimetableSlot> slots,
  DateTime? referenceTime,
  WeekAnchor? anchor,
) {
  if (referenceTime == null) return t;
  final date = nextLessonDate(slots, t.subject!, referenceTime, anchor: anchor);
  if (date == null) return t;
  return ExtractedTask(
    serverTaskId: t.serverTaskId,
    academicEvidence: t.academicEvidence,
    subject: t.subject,
    subjectId: t.subjectId,
    scheduleReference: t.scheduleReference,
    scheduleIntent: t.scheduleIntent,
    title: t.title,
    description: t.description,
    deadline: formatIsoDate(date),
    deadlineSource: 'timetable',
    priority: t.priority,
    status: t.status,
    confidence: t.confidence,
    sources: t.sources,
  );
}
