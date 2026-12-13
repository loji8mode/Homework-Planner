import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/academic_plan.dart';
import 'package:homework_planner/domain/schedule_progress.dart';

void main() {
  const normal = BellProfile(1, 'Normal', 510, [
    60,
    10,
    60,
    10,
    60,
    10,
    60,
    0,
    60,
    10,
    60,
    15,
    50,
    5,
    40,
  ]);
  const short = BellProfile(2, 'Short', 510, [
    40,
    5,
    40,
    5,
    40,
    5,
    40,
    0,
    30,
    5,
    30,
  ]);
  const base = AcademicPlan(profiles: [normal, short], normal: 1);
  final monday = DateTime.utc(2026, 12, 7);

  ScheduleProgress progress(
    AcademicPlan plan,
    int minute, {
    DateTime? date,
    int second = 0,
  }) {
    final day = date ?? monday;
    return ScheduleProgress(
      date: day,
      now: monday.add(Duration(minutes: minute, seconds: second)),
      lessons: plan.lessonsOn(day, null),
    );
  }

  for (final firstSlot in [3, 4, 5, 8]) {
    test(
      'lesson $firstSlot can be the only lesson and retain its bell time',
      () {
        final plan = base.setSlot(DateTime.monday, firstSlot, 12);
        final bell = normal.lessons[firstSlot - 1];
        final before = progress(plan, bell.start - 1, second: 59);
        expect(before.phase, SchedulePhase.beforeClasses);
        expect(before.firstStart, bell.start);
        expect(before.lastEnd, bell.end);
        expect(before.next?.slot, firstSlot);
        expect(before.nextMinutes, 1);
        expect(before.gapsAfter, isEmpty);
        final current = progress(
          plan,
          bell.start + (bell.end - bell.start) ~/ 2,
        );
        expect(current.phase, SchedulePhase.inClass);
        expect(current.current?.slot, firstSlot);
        expect(current.fraction, .5);
        expect(progress(plan, bell.end).phase, SchedulePhase.finished);
      },
    );
  }

  test('sparse day exposes distinct windows, adjacent breaks and correct boundaries', () {
    final plan = base
        .setSlot(1, 2, 3)
        .setSlot(1, 4, 5)
        .setSlot(1, 5, 7)
        .setSlot(1, 8, 11);
    final day = progress(plan, 630);
    expect(day.lessons.map((row) => row.slot), [2, 4, 5, 8]);
    expect(day.firstStart, 580);
    expect(day.lastEnd, 1020);
    expect(day.phase, SchedulePhase.inClass);
    expect(day.next?.slot, 4);
    expect(day.nextMinutes, 90);
    expect(progress(plan, 639, second: 59).remainingMinutes, 1);
    expect(day.gapsAfter, {
      2: (start: 640, end: 720, freePeriod: true),
      5: (start: 840, end: 980, freePeriod: true),
    });
    for (final minute in [640, 649, 700, 719, 840, 979]) {
      expect(progress(plan, minute).phase, SchedulePhase.freePeriod);
    }
    expect(progress(plan, 720).current?.slot, 4);
    expect(progress(plan, 780).current?.slot, 5);
    expect(progress(plan, 980).current?.slot, 8);

    final adjacent = plan.setSlot(1, 3, 4);
    final pause = progress(adjacent, 645);
    expect(pause.phase, SchedulePhase.inBreak);
    expect(pause.gapsAfter[2], (start: 640, end: 650, freePeriod: false));
    expect(pause.nextMinutes, 5);
  });

  test(
    'date changes and shortened bells recalculate windows and the final lesson',
    () {
      final plan = base
          .setSlot(1, 3, 3)
          .setSlot(1, 4, 4)
          .setSlot(1, 6, 6)
          .setSlot(1, 8, 8)
          .copyWith(
            overrides: [
              (from: '2026-12-07', through: '2026-12-07', profileId: 2),
            ],
            exceptions: {'2026-12-07:4': null, '2026-12-07:5': 5},
          );
      final day = progress(plan, 655);
      expect(day.lessons.map((row) => row.slot), [3, 5, 6]);
      expect(day.firstStart, 600);
      expect(day.lastEnd, 750);
      expect(day.phase, SchedulePhase.freePeriod);
      expect(day.next?.slot, 5);
      expect(day.nextMinutes, 30);
      expect(day.gapsAfter[3], (start: 640, end: 685, freePeriod: true));
      expect(day.gapsAfter[5], (start: 715, end: 720, freePeriod: false));
      final otherMonday = progress(
        plan,
        655,
        date: monday.add(const Duration(days: 7)),
      );
      expect(otherMonday.lessons.map((row) => row.slot), [3, 4, 6, 8]);
      expect(otherMonday.phase, SchedulePhase.otherDate);
      expect(otherMonday.nextMinutes, isNull);
    },
  );

  test(
    'empty or entirely cancelled days have no lesson times or countdown',
    () {
      final scheduled = base.setSlot(1, 8, 8);
      for (final plan in [
        base,
        scheduled.copyWith(exceptions: {'2026-12-07:8': null}),
        scheduled.copyWith(
          overrides: [
            (from: '2026-12-07', through: '2026-12-07', profileId: 2),
          ],
        ),
      ]) {
        final day = progress(plan, 660);
        expect(day.phase, SchedulePhase.empty);
        expect(day.lessons, isEmpty);
        expect(day.firstStart, isNull);
        expect(day.lastEnd, isNull);
        expect(day.gapsAfter, isEmpty);
        expect(day.nextMinutes, isNull);
      }
      final sunday = monday.add(const Duration(days: 6));
      expect(
        ScheduleProgress(
          date: sunday,
          now: sunday,
          lessons: scheduled.lessonsOn(sunday, null),
        ).phase,
        SchedulePhase.empty,
      );
    },
  );
}
