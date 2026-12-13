import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/academic_plan.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/domain/timetable.dart';

void main() {
  test('the deadline horizon includes day 56 and excludes day 57', () {
    final evidence = DateTime.utc(2026, 12, 7, 23);
    const base = AcademicPlan(
      profiles: [
        BellProfile(1, 'Normal', 510, [60]),
      ],
      normal: 1,
    );
    final boundary = evidence.add(const Duration(days: 56));
    final beyond = boundary.add(const Duration(days: 1));
    expect(
      base
          .copyWith(exceptions: {base.exceptionKey(boundary, 1): 7})
          .nextDate(7, evidence, null),
      DateTime.utc(2027, 2, 1),
    );
    expect(
      base
          .copyWith(exceptions: {base.exceptionKey(beyond, 1): 7})
          .nextDate(7, evidence, null),
      isNull,
    );
  });

  test('ambiguous aliases only resolve via an unambiguous source mapping', () {
    final registry = SubjectRegistry(
      const [
        AcademicSubject(1, 'Networks', aliases: ['LAB']),
        AcademicSubject(2, 'Databases', aliases: ['lab']),
      ],
      mappings: {'telegram:10': 2},
    );
    expect(registry.match('Lab'), isNull);
    expect(registry.match('Unknown'), isNull);
    expect(registry.match('Lab', sources: ['telegram:10'])?.id, 2);
  });

  const normal = BellProfile(1, 'Normal', 510, [
    60,
    10,
    60,
    15,
    60,
    0,
    45,
    10,
    45,
    10,
    45,
    10,
    45,
    10,
    45,
  ]);
  const short = BellProfile(2, 'Short', 510, [35, 5, 35]);
  final monday = DateTime.utc(2026, 12, 7);
  final anchor = WeekAnchor(monday, WeekParity.odd);

  test('all intervals are contiguous and earlier edits preserve subsequent durations', () {
    expect(normal.valid, isTrue);
    expect(normal.slots, 8);
    expect(
      normal.lessons
          .take(3)
          .map((i) => (clockLabel(i.start), clockLabel(i.end))),
      [('08:30', '09:30'), ('09:40', '10:40'), ('10:55', '11:55')],
    );
    final durations = [...normal.durations]..[0] = 50;
    final changed = BellProfile(1, normal.name, normal.start, durations);
    expect(changed.lessons[1].start, normal.lessons[1].start - 10);
    expect(changed.lessons[1].end - changed.lessons[1].start, 60);
    expect(changed.intervals.last.lesson, isTrue);
    for (final p in [
      const BellProfile(3, 'invalid', 0, [0]),
      const BellProfile(3, 'invalid', 0, [20, -1, 20]),
      const BellProfile(3, 'invalid', 1400, [60]),
      const BellProfile(3, 'invalid', 450, [30, 15]),
    ]) {
      expect(p.valid, isFalse);
    }
    expect(parseClock('08:70'), isNull);
    expect(parseClock('24:00'), 1440);
  });

  test(
    'weekly and alternating assignments copy independently of bell overrides',
    () {
      var plan = const AcademicPlan(profiles: [normal, short], normal: 1);
      for (var day = 1; day <= 6; day++) {
        plan = plan.setSlot(day, 1, day);
      }
      plan = plan.setSlot(1, 3, 2);
      plan = plan.setRecurrence(1, 1, alternatingLesson(1, 10));
      expect(plan.assigned(1, 1, WeekParity.odd), 1);
      expect(plan.assigned(1, 1, WeekParity.even), 10);
      plan = plan.copyDay(1, 2);
      expect(plan.assigned(2, 3, WeekParity.odd), 2);
      expect(plan.assigned(6, 1, WeekParity.odd), 6);
      plan = plan.copyWith(
        overrides: [(from: '2026-12-07', through: '2026-12-08', profileId: 2)],
      );
      expect(plan.profileOn(monday), short);
      expect(plan.lessonsOn(monday, WeekParity.odd).last.start, isNull);
      expect(plan.lessonsOn(monday, WeekParity.odd).last.subjectId, 2);
      expect(plan.profileOn(monday.add(const Duration(days: 2))), normal);
      expect(AcademicPlan.fromJson(plan.toJson()).week, plan.week);
    },
  );

  test(
    'sparse odd and even weeks and date overrides keep the real deadline slot',
    () {
      final long = const AcademicPlan(profiles: [normal, short], normal: 1)
          .setRecurrence(1, 8, alternatingLesson(7, null))
          .setRecurrence(1, 4, alternatingLesson(null, 7));
      final evenMonday = monday.add(const Duration(days: 7));
      final eighth = normal.lessons[7];
      expect(long.lessonsOn(monday, WeekParity.odd).single.slot, 8);
      expect(long.lessonsOn(evenMonday, WeekParity.even).single.slot, 4);
      expect(long.lessonsOn(monday, null), isEmpty);
      expect(
        long.nextDate(
          7,
          monday.add(Duration(minutes: eighth.start - 1)),
          anchor,
        ),
        monday,
      );
      expect(
        long.nextDate(7, monday.add(Duration(minutes: eighth.start)), anchor),
        evenMonday,
      );
      final shortened = long.copyWith(
        overrides: [(from: '2026-12-07', through: '2026-12-07', profileId: 2)],
      );
      expect(shortened.nextDate(7, monday, anchor), evenMonday);
      final exception = shortened.copyWith(exceptions: {'2026-12-07:2': 7});
      final later = exception.lessonsOn(monday, WeekParity.odd).first;
      expect(later.slot, 2);
      expect(later.start, short.lessons[1].start);
      expect(exception.nextDate(7, monday, anchor), monday);
      expect(
        exception
            .copyWith(exceptions: {'2026-12-07:2': null})
            .nextDate(7, monday, anchor),
        evenMonday,
      );
      expect(long.copyDay(1, 2).assigned(2, 8, WeekParity.odd), 7);
      expect(long.assigned(2, 1, WeekParity.odd), isNull);
    },
  );

  test(
    'legacy active weeks normalize per slot and retain the inactive snapshot',
    () {
      final payload = {
        'alternating': true,
        'normal': 1,
        'profiles': [normal.toJson()],
        'overrides': [
          {'from': '2026-12-14', 'through': '2026-12-14', 'profileId': 1},
        ],
        'exceptions': {'2026-12-07:6': null},
        'week': {
          'every:1:1': 99,
          'odd:1:3': 3,
          'even:1:3': 4,
          'odd:1:4': 5,
          'even:1:4': 5,
          'odd:1:5': 6,
          'even:1:8': 7,
        },
      };
      final plan = AcademicPlan.fromJson(payload);
      expect(plan.recurrence(1, 1), weeklyLesson(null));
      expect(plan.recurrence(1, 3), alternatingLesson(3, 4));
      expect(plan.recurrence(1, 4), weeklyLesson(5));
      expect(plan.recurrence(1, 5), alternatingLesson(6, null));
      expect(plan.recurrence(1, 8), alternatingLesson(null, 7));
      expect(plan.lessonsOn(monday, WeekParity.odd).map((x) => x.slot), [
        3,
        4,
        5,
      ]);
      expect(plan.lessonsOn(monday, WeekParity.even).map((x) => x.slot), [
        3,
        4,
        8,
      ]);
      expect(plan.lessonsOn(monday, null).map((x) => x.subjectId), [5]);
      expect(plan.nextDate(6, monday, null), isNull);
      expect(plan.nextDate(5, monday, null), monday);
      expect(plan.inactiveLegacyWeek, {'every:1:1': 99});
      final restored = AcademicPlan.fromJson(plan.toJson());
      expect(restored.week, plan.week);
      expect(restored.exceptions, plan.exceptions);
      expect(restored.overrides, plan.overrides);
      expect(restored.profiles.single.toJson(), normal.toJson());
      expect(restored.inactiveLegacyWeek, plan.inactiveLegacyWeek);
      final weekly = AcademicPlan.fromJson({...payload, 'alternating': false});
      expect(weekly.recurrence(1, 1), weeklyLesson(99));
      expect(weekly.recurrence(1, 3), weeklyLesson(null));
      expect(weekly.inactiveLegacyWeek['even:1:8'], 7);
    },
  );

  test('date exceptions and anchor drive only schedule-derived deadlines', () {
    var plan = const AcademicPlan(profiles: [normal], normal: 1)
        .setSlot(1, 1, 1)
        .setSlot(2, 2, 1)
        .setRecurrence(1, 1, alternatingLesson(1, null));
    final now = DateTime.utc(2026, 12, 7, 7);
    expect(plan.nextDate(1, now, null), isNull);
    expect(plan.nextDate(1, now, anchor), monday);
    plan = plan.copyWith(exceptions: {'2026-12-07:1': null, '2026-12-07:2': 2});
    expect(plan.nextDate(1, now, anchor), DateTime.utc(2026, 12, 8));
    expect(plan.nextDate(2, now, anchor), monday);
    const supplied = ExtractedTask(
      serverTaskId: 'one',
      title: 'До наступної пари',
      deadline: '2026-12-09',
      confidence: 1,
      sources: [],
    );
    const derived = ExtractedTask(
      serverTaskId: 'two',
      title: 'До наступної пари',
      confidence: 1,
      sources: [],
    );
    expect(
      withAcademicIdentity(
        supplied,
        1,
        plan: plan,
        evidenceTime: now,
        anchor: anchor,
      ).deadline,
      '2026-12-09',
    );
    final scheduled = withAcademicIdentity(
      derived,
      1,
      plan: plan,
      evidenceTime: now,
      anchor: anchor,
    );
    expect(scheduled.deadline, '2026-12-08');
    expect(scheduled.deadlineSource, 'timetable');
    expect(scheduled.scheduleReference, now.millisecondsSinceEpoch);
  });
}
