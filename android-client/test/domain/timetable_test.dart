import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/domain/timetable.dart';

TimetableSlot slot(int weekday, int hour, int minute, String subject) =>
    TimetableSlot(weekday: weekday, startMinutes: hour * 60 + minute, subject: subject);

ExtractedTask task({
  String title = 'Зробити практичну до наступної пари',
  String? subject = 'Computer Networks',
  String? description,
  String? deadline,
  String? deadlineSource,
}) =>
    ExtractedTask(
      serverTaskId: 't1',
      subject: subject,
      title: title,
      description: description,
      deadline: deadline,
      deadlineSource: deadlineSource,
      confidence: 0.6,
      priority: TaskPriority.medium,
      status: ServerTaskStatus.open,
      sources: const [SourceRef.telegram(chatId: 'c', messageId: '1')],
    );

void main() {
  // 2026-09-21 is a Monday (weekday 1); 2026-09-20 a Sunday (7).
  final slots = [
    slot(1, 8, 30, 'Mathematics'),
    slot(1, 10, 15, 'Computer Networks'),
    slot(4, 12, 0, 'Programming'),
    slot(4, 8, 30, 'Computer Networks'),
  ];

  group('nextLessonDate', () {
    test('from a Sunday, the next Monday lesson is found', () {
      final d = nextLessonDate(slots, 'Computer Networks', DateTime(2026, 9, 20, 12, 0));
      expect(d, DateTime(2026, 9, 21, 10, 15));
    });

    test('a lesson later the same day counts', () {
      final d = nextLessonDate(slots, 'Computer Networks', DateTime(2026, 9, 21, 9, 0));
      expect(d, DateTime(2026, 9, 21, 10, 15));
    });

    test('a lesson that already started today is skipped in favour of the next one', () {
      final d = nextLessonDate(slots, 'Computer Networks', DateTime(2026, 9, 21, 11, 0));
      expect(d, DateTime(2026, 9, 24, 8, 30)); // Thursday, not next Monday
    });

    test('"strictly after": a lesson starting exactly now is not the next one', () {
      final d = nextLessonDate(slots, 'Computer Networks', DateTime(2026, 9, 21, 10, 15));
      expect(d, DateTime(2026, 9, 24, 8, 30));
    });

    test('a single weekly slot wraps to the same weekday next week once it has passed', () {
      final d = nextLessonDate(slots, 'Mathematics', DateTime(2026, 9, 21, 9, 0));
      expect(d, DateTime(2026, 9, 28, 8, 30));
    });

    test('crosses a month boundary', () {
      final d = nextLessonDate(slots, 'Mathematics', DateTime(2026, 9, 30, 12, 0)); // Wednesday
      expect(d, DateTime(2026, 10, 5, 8, 30));
    });

    test('subject matching ignores case and extra whitespace', () {
      final d = nextLessonDate(slots, '  computer   NETWORKS ', DateTime(2026, 9, 20, 12, 0));
      expect(d, DateTime(2026, 9, 21, 10, 15));
    });

    test('unknown subject, empty subject or empty timetable give null', () {
      final from = DateTime(2026, 9, 20, 12, 0);
      expect(nextLessonDate(slots, 'Chemistry', from), isNull);
      expect(nextLessonDate(slots, '   ', from), isNull);
      expect(nextLessonDate(const [], 'Mathematics', from), isNull);
    });
  });

  group('alternating weeks', () {
    final anchor = WeekAnchor(DateTime.utc(2025, 12, 29), WeekParity.odd);
    final math = slot(1, 10, 0, 'Mathematics').copyWith(weeks: LessonWeeks.odd);
    final programming = slot(1, 10, 0, 'Programming').copyWith(weeks: LessonWeeks.even);

    test('anchor must be Monday and parity counts across the new year in both directions', () {
      expect(() => WeekAnchor(DateTime.utc(2025, 12, 30), WeekParity.odd), throwsArgumentError);
      expect(anchor.parityOn(DateTime.utc(2025, 12, 28)), WeekParity.even);
      expect(anchor.parityOn(DateTime.utc(2026, 1, 4)), WeekParity.odd);
      expect(anchor.parityOn(DateTime.utc(2026, 1, 5)), WeekParity.even);
      expect(anchor.parityOn(DateTime.utc(2026, 1, 12)), WeekParity.odd);
      expect(WeekAnchor(anchor.monday, WeekParity.even).parityOn(DateTime.utc(2026, 1, 5)), WeekParity.odd);
    });

    test('Friday to Monday chooses the right subject at the shared time', () {
      final from = DateTime.utc(2026, 1, 2, 16);
      expect(nextLessonDate([math, programming], 'Programming', from, anchor: anchor),
          DateTime.utc(2026, 1, 5, 10));
      expect(nextLessonDate([math, programming], 'Mathematics', from, anchor: anchor),
          DateTime.utc(2026, 1, 12, 10));
    });

    test('later today, tomorrow, and skipping a whole opposite week', () {
      final tuesday = slot(2, 10, 0, 'Mathematics').copyWith(weeks: LessonWeeks.odd);
      expect(nextLessonDate([math, tuesday], 'Mathematics', DateTime.utc(2026, 1, 12, 9), anchor: anchor),
          DateTime.utc(2026, 1, 12, 10));
      expect(nextLessonDate([math, tuesday], 'Mathematics', DateTime.utc(2026, 1, 12, 11), anchor: anchor),
          DateTime.utc(2026, 1, 13, 10));
      expect(nextLessonDate([math, tuesday], 'Mathematics', DateTime.utc(2026, 1, 13, 11), anchor: anchor),
          DateTime.utc(2026, 1, 26, 10));
    });

    test('without an anchor, weekly lessons resolve but an uncertain date does not', () {
      final from = DateTime.utc(2026, 1, 4);
      expect(nextLessonDate([math], 'Mathematics', from), isNull);
      expect(nextLessonDate([math, slot(2, 10, 0, 'Mathematics')], 'Mathematics', from), isNull);
      expect(nextLessonDate([math, slot(1, 12, 0, 'Mathematics')], 'Mathematics', from),
          DateTime.utc(2026, 1, 5, 12));
      expect(nextLessonDate([slot(2, 10, 0, 'Mathematics')], 'Mathematics', from), DateTime.utc(2026, 1, 6, 10));
    });

    test('Kyiv parity changes at local midnight and the lesson keeps its time across DST', () {
      final midnight = timetableLocalTime(DateTime.utc(2026, 1, 4, 22), 'Europe/Kyiv')!;
      expect((midnight.day, midnight.hour, anchor.parityOn(midnight)), (5, 0, WeekParity.even));
      final beforeDst = timetableLocalTime(DateTime.utc(2026, 3, 27, 18), 'Europe/Kyiv')!;
      final afterDst = nextLessonDate([slot(1, 10, 0, 'Math')], 'Math', beforeDst)!;
      expect((afterDst.month, afterDst.day, afterDst.hour, afterDst.timeZoneOffset.inHours), (3, 30, 10, 3));
      expect(timetableLocalTime(DateTime.utc(2026), 'Unknown/Zone'), isNull);
    });
  });

  group('applyTimetable', () {
    final reference = DateTime(2026, 9, 20, 12, 0); // Sunday

    test('fills a missing deadline from the timetable and tags its source', () {
      final out = applyTimetable([task()], slots, reference).single;
      expect(out.deadline, '2026-09-21');
      expect(out.deadlineSource, 'timetable');
      // Nothing else about the task changed.
      expect(out.title, 'Зробити практичну до наступної пари');
      expect(out.subject, 'Computer Networks');
      expect(out.confidence, 0.6);
      expect(out.priority, TaskPriority.medium);
      expect(out.status, ServerTaskStatus.open);
      expect(out.sources.single.messageId, '1');
    });

    test('never overrides a deadline the PC already provided', () {
      final t = task(deadline: '2026-10-01');
      final out = applyTimetable([t], slots, reference).single;
      expect(out.deadline, '2026-10-01');
      expect(out.deadlineSource, isNull);
      expect(identical(out, t), isTrue);
    });

    test('a task without a subject is left alone', () {
      final t = task(subject: null);
      expect(identical(applyTimetable([t], slots, reference).single, t), isTrue);
    });

    test('a task without a "next class" phrase is left alone', () {
      final t = task(title: 'Зробити практичну');
      expect(applyTimetable([t], slots, reference).single.deadline, isNull);
    });

    test('a subject that is not in the timetable is left alone', () {
      final t = task(subject: 'Chemistry');
      expect(applyTimetable([t], slots, reference).single.deadline, isNull);
    });

    test('an empty timetable returns the very same list', () {
      final tasks = [task()];
      expect(identical(applyTimetable(tasks, const [], reference), tasks), isTrue);
    });

    test('the phrase is also recognised in the description, in any case, and in English', () {
      expect(
        applyTimetable([task(title: 'Практична', description: 'ЗДАТИ ДО НАСТУПНОЇ ПАРИ')], slots, reference)
            .single
            .deadline,
        '2026-09-21',
      );
      expect(
        applyTimetable([task(title: 'Lab report before the next class')], slots, reference).single.deadline,
        '2026-09-21',
      );
    });

    test('handles a mixed list, resolving only the tasks that qualify', () {
      final out = applyTimetable(
        [
          task(),
          task(deadline: '2026-09-30'),
          task(title: 'Просто завдання'),
          task(subject: 'Programming', title: 'Наступного заняття принести ноутбук'),
        ],
        slots,
        reference,
      );
      expect(out.map((t) => t.deadline), ['2026-09-21', '2026-09-30', null, '2026-09-24']);
      expect(out.map((t) => t.deadlineSource), ['timetable', null, null, 'timetable']);
    });

    test('resolves against the given reference time, not the current clock', () {
      final out = applyTimetable([task()], slots, DateTime(2026, 9, 21, 11, 0)).single;
      expect(out.deadline, '2026-09-24');
    });
  });
}
