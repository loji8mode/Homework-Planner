import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/deterministic_homework.dart';
import 'package:homework_planner/domain/timetable.dart';

final _reference = DateTime.utc(2026, 11, 10, 15);

HomeworkMessage _message(
  int id,
  String text, {
  int? reply,
  Map<int, String> files = const {},
}) => HomeworkMessage(
  id: id,
  sentAt: _reference.add(Duration(seconds: id)),
  text: text,
  replyTo: reply,
  attachments: files,
);

void main() {
  const engine = DeterministicHomework();

  test('a relative hand-in reply updates the linked assignment', () {
    final messages = [
      _message(1, 'Фізика: виконайте лабораторну роботу №4.'),
      _message(2, 'Здати завтра о 18:30.', reply: 1),
    ];
    final candidate = engine.extract(messages).single;
    expect(candidate.deadline, '2026-11-11');
    expect(candidate.time, '18:30');
    expect(candidate.evidence.keys, [1, 2]);
    expect(
      engine.extract(messages.reversed.toList()).single.toJson(),
      candidate.toJson(),
    );
  });

  test('a bare relative hand-in without a usable reply stays unbound', () {
    final result = engine.extract([
      _message(1, 'Фізика: виконайте лабораторну роботу №4.'),
      _message(2, 'Здати завтра о 18:30.'),
      _message(3, 'Сдать послезавтра.', reply: 500),
      _message(4, 'Здати завтра?', reply: 1),
    ]).single;
    expect(result.deadline, isNull);
    expect(result.evidence.keys, [1]);
  });

  test('the file match uses the work number even with date and time', () {
    final result = engine.extract([
      _message(1, 'Фізика: виконайте лабораторну роботу №4 до 21.11 о 17:00.'),
      _message(2, '', files: {2: 'Лабораторна_4.pdf'}),
      _message(3, 'Ось файл', files: {3: 'Лабораторна_5.pdf'}),
      _message(4, 'Ось файл', files: {4: 'Практична_4.pdf'}),
      _message(5, '', files: {5: 'Лабораторна_4_Лабораторна_5.pdf'}),
    ]).single;
    expect(result.deadline, '2026-11-21');
    expect(result.time, '17:00');
    expect(result.attachments, [2]);
    expect(result.evidence.keys, [1, 2]);
  });

  test('matching a filename cannot resolve two equally plausible tasks', () {
    final result = engine.extract([
      _message(1, 'Фізика: виконайте лабораторну роботу №4 до 21.11.'),
      _message(2, 'Хімія: виконайте лабораторну роботу №4 до 23.11.'),
      _message(3, '', files: {3: 'Лабораторна_4.pdf'}),
    ]);
    expect(result, hasLength(2));
    expect(result.every((item) => item.attachments.isEmpty), isTrue);
  });

  test('a submission question is not an instruction', () {
    final result = engine.extract([
      _message(1, 'ДЗ з фізики здати вправу №4?'),
      _message(
        2,
        'З фізики здати вправу №7? Історія: виконайте вправу №8 до четверга.',
      ),
    ]);
    expect(result.map((item) => (item.root, item.subject, item.deadline)), [
      (2, 'Історія', '2026-11-12'),
    ]);
    expect(result.single.title, isNot(contains('№7')));
    expect(result.single.evidence[2], contains('№7?'));
  });

  test('a question in the content of assigned work remains valid', () {
    final result = engine.extract([
      _message(1, 'Фізика: ДЗ — поясніть, чому крижина плаває?'),
    ]);
    expect(result.single.subject, 'Фізика');
  });

  test('existing explicit and alternating-week timetable rules hold', () {
    final anchor = WeekAnchor(DateTime.utc(2026, 11, 9), WeekParity.odd);
    const slots = [
      TimetableSlot(
        weekday: 4,
        startMinutes: 600,
        subject: 'Історія',
        weeks: LessonWeeks.even,
      ),
      TimetableSlot(
        weekday: 4,
        startMinutes: 600,
        subject: 'Фізика',
        weeks: LessonWeeks.odd,
      ),
    ];
    final result = engine.extract(
      [
        _message(1, 'Історія: виконайте вправу №6 до наступної пари.'),
        _message(2, 'Фізика: виконайте вправу №5 до 13.11.'),
      ],
      timetable: slots,
      anchor: anchor,
    );
    expect(result.map((item) => (item.deadline, item.deadlineSource)), [
      ('2026-11-19', 'timetable'),
      ('2026-11-13', 'explicit'),
    ]);
  });
}
