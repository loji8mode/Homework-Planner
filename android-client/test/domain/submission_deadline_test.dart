import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/academic_plan.dart';
import 'package:homework_planner/domain/deterministic_homework.dart';
import 'package:homework_planner/domain/schedule_deadline.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/domain/timetable.dart';

void main() {
  final monday = DateTime.utc(2026, 12, 7);
  final evidence = monday.add(const Duration(hours: 8));
  final anchor = WeekAnchor(monday, WeekParity.odd);
  final tuesday = monday.add(const Duration(days: 1));
  final wednesday = monday.add(const Duration(days: 2));
  final nextMonday = monday.add(const Duration(days: 7));
  const profile = BellProfile(1, 'Normal', 540, [45, 5, 45, 5, 45]);
  const short = BellProfile(2, 'Short', 540, [20]);
  const base = AcademicPlan(normal: 1, profiles: [profile, short]);
  final plan = base
      .setRecurrence(
        1,
        3,
        alternatingLesson(
          7,
          7,
          oddType: LessonType.lecture,
          evenType: LessonType.practical,
        ),
      )
      .setSlot(2, 1, 7)
      .setRecurrence(3, 2, weeklyLesson(7, LessonType.practical))
      .setRecurrence(
        4,
        1,
        alternatingLesson(
          7,
          9,
          oddType: LessonType.practical,
          evenType: LessonType.lecture,
        ),
      );

  test(
    'legacy weekly slots default to Regular and typed recurrence round-trips',
    () {
      final legacy = AcademicPlan.fromJson({
        'weekFormat': 2,
        'week': {'every:2:1': 7},
      });
      expect(legacy.recurrence(2, 1).oddType, LessonType.regular);
      final stored = AcademicPlan.fromJson(plan.toJson());
      expect(
        stored.lessonTypeOn(monday, 3, WeekParity.odd),
        LessonType.lecture,
      );
      expect(
        stored.lessonTypeOn(nextMonday, 3, WeekParity.even),
        LessonType.practical,
      );
      expect(stored.subjectOn(nextMonday, 3, WeekParity.even), 7);
      expect(stored.recurrence(4, 1).even, 9);
      expect(stored.recurrence(4, 1).evenType, LessonType.lecture);
      expect(stored.lessonTypeOn(monday, 3, null), isNull);
      expect(stored.subjectOn(monday, 3, null), 7);
      expect(stored.copyDay(1, 6).recurrence(6, 3), plan.recurrence(1, 3));
      expect(stored.clearDay(1).lessonTypes.keys, isNot(contains('odd:1:3')));
    },
  );

  test('submission skips lecture, practical is exact and preparation includes lecture', () {
    expect(
      plan.nextDate(
        7,
        evidence,
        anchor,
        intent: ScheduleDeadlineIntent.submission,
      ),
      tuesday,
    );
    expect(
      plan.nextDate(
        7,
        evidence,
        anchor,
        intent: ScheduleDeadlineIntent.practical,
      ),
      wednesday,
    );
    expect(
      plan.nextDate(
        7,
        evidence,
        anchor,
        intent: ScheduleDeadlineIntent.lecture,
      ),
      monday,
    );
    expect(plan.nextDate(7, evidence, anchor), monday);
    expect(
      plan.nextDate(7, evidence, anchor, intent: ScheduleDeadlineIntent.either),
      isNull,
    );
    expect(
      plan.nextDate(
        7,
        evidence,
        null,
        intent: ScheduleDeadlineIntent.submission,
      ),
      isNull,
    );
    expect(
      plan.nextDate(
        7,
        evidence,
        null,
        intent: ScheduleDeadlineIntent.practical,
      ),
      isNull,
    );
    final ordinary = base.setSlot(2, 1, 7);
    expect(
      ordinary.nextDate(
        7,
        evidence,
        null,
        intent: ScheduleDeadlineIntent.either,
      ),
      tuesday,
    );
    expect(
      ordinary.nextDate(
        7,
        evidence,
        null,
        intent: ScheduleDeadlineIntent.practical,
      ),
      isNull,
    );
  });

  test('date type overrides, cancellations and shortened profiles affect only effective days', () {
    final mondayKey = plan.exceptionKey(monday, 3);
    final changed = plan.changeDateSlot(
      mondayKey,
      7,
      type: LessonType.practical,
    );
    expect(
      changed.nextDate(
        7,
        evidence,
        anchor,
        intent: ScheduleDeadlineIntent.practical,
      ),
      monday,
    );
    expect(changed.recurrence(1, 3).oddType, LessonType.lecture);
    expect(
      changed
          .restoreDateSlot(mondayKey)
          .lessonsOn(monday, WeekParity.odd)
          .single
          .type,
      LessonType.lecture,
    );
    final shortened = changed.copyWith(
      overrides: [(from: '2026-12-07', through: '2026-12-07', profileId: 2)],
    );
    expect(
      shortened.nextDate(
        7,
        evidence,
        anchor,
        intent: ScheduleDeadlineIntent.practical,
      ),
      wednesday,
    );
    final cancelled = shortened.changeDateSlot(
      plan.exceptionKey(wednesday, 2),
      null,
    );
    expect(
      cancelled.nextDate(
        7,
        evidence,
        anchor,
        intent: ScheduleDeadlineIntent.practical,
      ),
      monday.add(const Duration(days: 3)),
    );
  });

  test('relative wording identifies intent while calendar and manual dates take priority', () {
    expect(
      readScheduleIntent('Здати до наступної практичної'),
      ScheduleDeadlineIntent.practical,
    );
    expect(
      readScheduleIntent('Здати звіт на наступній парі'),
      ScheduleDeadlineIntent.submission,
    );
    expect(
      readScheduleIntent('Опрацювати тему до наступної лекції'),
      ScheduleDeadlineIntent.lecture,
    );
    expect(
      readScheduleIntent('Підготуватися до наступної пари'),
      ScheduleDeadlineIntent.preparation,
    );
    expect(
      readScheduleIntent('Робота до наступної пари'),
      ScheduleDeadlineIntent.either,
    );
    expect(
      readScheduleIntent(
        'Submit at the next lab. Prepare for the next lecture.',
      ),
      ScheduleDeadlineIntent.conflicting,
    );
    expect(
      explicitHomeworkDeadline(
        'Здати до 2026-12-07 о 16:30',
        evidence,
        'Europe/Kyiv',
      ),
      (date: '2026-12-07', time: '16:30'),
    );
    for (final source in ['explicit', 'manual']) {
      final original = ExtractedTask(
        serverTaskId: 'test',
        title: 'Здати на наступній практичній',
        deadline: '2026-12-07',
        deadlineSource: source,
        confidence: 1,
        sources: const [],
      );
      final result = withAcademicIdentity(
        original,
        7,
        plan: plan,
        anchor: anchor,
        evidenceTime: evidence,
      );
      expect(result.deadline, '2026-12-07');
      expect(result.deadlineSource, source);
    }
  });

  test('Telegram keeps original typed intent and its follow-up evidence for review', () {
    final messages = [
      HomeworkMessage(
        id: 1,
        sentAt: evidence,
        text: 'Фізика: виконайте лабораторну роботу №4.',
      ),
      HomeworkMessage(
        id: 2,
        sentAt: evidence.add(const Duration(minutes: 1)),
        replyTo: 1,
        text: 'Здати до наступної практичної.',
      ),
    ];
    final candidate = const DeterministicHomework().extract(messages).single;
    expect(candidate.deadline, isNull);
    expect(candidate.scheduleIntent, ScheduleDeadlineIntent.practical);
    expect(
      candidate.scheduleReference,
      messages.last.sentAt.millisecondsSinceEpoch,
    );
    expect(candidate.evidence.keys, [1, 2]);
    expect(
      candidate.uncertainty,
      contains('Deadline could not be resolved confidently'),
    );
    final verified = HomeworkCandidate.fromJson(
      candidate.toJson(),
      input: {for (final row in messages) row.id: row},
    );
    expect(verified.scheduleIntent, ScheduleDeadlineIntent.practical);
  });

  test('adopted website schedule rejects a proposed lesson date and preserves calendar evidence', () {
    const fromModel = ExtractedTask(
      serverTaskId: 'website',
      title: 'Здати до наступної практичної',
      confidence: 1,
      sources: [],
      deadline: '2026-12-07',
    );
    final resolved = withAcademicIdentity(
      fromModel,
      7,
      plan: plan,
      anchor: anchor,
      evidenceTime: evidence,
      originalOnly: true,
      originalIntent: ScheduleDeadlineIntent.practical,
      verifyScheduleDate: true,
    );
    expect(resolved.deadline, '2026-12-09');
    expect(resolved.deadlineSource, 'timetable');
    final explicit = withAcademicIdentity(
      fromModel,
      7,
      plan: plan,
      anchor: anchor,
      evidenceTime: evidence,
      originalOnly: true,
      originalIntent: ScheduleDeadlineIntent.practical,
      verifyScheduleDate: true,
      explicitEvidence: (date: '2026-12-07', time: '16:30'),
    );
    expect(explicit.deadline, '2026-12-07');
    expect(explicit.deadlineSource, 'website');
    expect(explicit.description, contains('16:30'));
  });
}
