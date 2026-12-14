import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/academic_plan.dart';
import 'package:homework_planner/domain/academic_recognition.dart';
import 'package:homework_planner/domain/batch_planner.dart';
import 'package:homework_planner/domain/deterministic_homework.dart';
import 'package:homework_planner/domain/timetable.dart';
import 'package:homework_planner/services/telegram_model.dart';

void main() {
  final published = DateTime.utc(2026, 12, 14, 10);
  final subjects = SubjectRegistry([const AcademicSubject(1, 'Бази даних')]);

  test('reconstructs exact evidence and the submission hour', () async {
    const text = 'Здайте два SELECT до 20.12.2026 о 18:00.';
    final model = TelegramModel((input) async {
      expect(input['recognition_version'], 2);
      return {
        'items': [
          {
            'kind': 'new_assignment',
            'title': 'Два запити',
            'subject_id': '1',
            'evidence': [
              {'ref': 1, 'source': 1, 'text': text},
            ],
            'deadline': {'ref': 1, 'source': 1, 'phrase': '20.12.2026 о 18:00'},
            'requirements': ['Написати два SELECT.'],
          },
        ],
      };
    }, academicProtocol: true);
    final result = await model.recognize(
      focus: 1,
      context: {1: HomeworkMessage(id: 1, text: text, sentAt: published)},
      registry: subjects,
      timezone: 'Europe/Kyiv',
    );
    final candidate = result.proposals.single;
    expect(candidate.recognitionEvidence, [text]);
    expect(candidate.deadline, '2026-12-20');
    expect(candidate.time, '18:00');
  });

  test(
    'rejects a fabricated span and retains work with an invalid deadline',
    () async {
      const text = 'Підготуйте запит JOIN.';
      final model = TelegramModel(
        (_) async => {
          'items': [
            {
              'kind': 'new_assignment',
              'title': 'Вигадане доручення',
              'evidence': [
                {'ref': 1, 'source': 1, 'text': 'Підготуйте таблицю.'},
              ],
            },
            {
              'kind': 'new_assignment',
              'title': 'JOIN',
              'evidence': [
                {'ref': 2, 'source': 1, 'text': text},
              ],
              'deadline': {'ref': 2, 'source': 1, 'phrase': 'до середи'},
            },
          ],
        },
        academicProtocol: true,
      );
      final result = await model.recognize(
        focus: 1,
        context: {1: HomeworkMessage(id: 1, text: text, sentAt: published)},
        registry: subjects,
        timezone: 'Europe/Kyiv',
      );
      expect(result.unconfirmed.single.title, 'Вигадане доручення');
      expect(result.proposals.single.title, 'JOIN');
      expect(result.proposals.single.deadline, isNull);
      expect(result.proposals.single.uncertainty, isNotEmpty);
    },
  );

  test('relative dates use Kyiv and missing publication does not produce a relative due date', () {
    expectDeadline(
      expected: '2026-12-16',
      phrase: 'завтра',
      published: DateTime.utc(2026, 12, 14, 22, 10),
    );
    expectDeadline(
      expected: '2026-12-18',
      phrase: 'до п’ятниці',
      published: published,
    );
    expectDeadline(expected: null, phrase: 'післязавтра');
    expectDeadline(expected: '2026-12-20', phrase: '20.12.2026');
  });

  test('schedule-based preparation uses the next actual slot', () {
    const text = 'Підготуйте звіт до наступної пари';
    final due = resolveRecognitionDeadline(
      phrase: 'до наступної пари',
      span: text,
      reference: published,
      timezone: 'Europe/Kyiv',
      plan: null,
      anchor: null,
      slots: [
        const TimetableSlot(
          weekday: 3,
          startMinutes: 600,
          subject: 'Бази даних',
        ),
      ],
      subjectId: 1,
      subject: 'Бази даних',
    );
    expect(due.date, '2026-12-16');
    expect(due.source, 'timetable');
  });

  test('document windows preserve all sections and keep the final instruction', () {
    final paragraphs = List.generate(
      30,
      (i) =>
          'Розділ ${i.toString().padLeft(2, '0')}\n${List.filled(45, 'приклад слова').join(' ')}',
    );
    final input = [
      'Предмет: Бази даних',
      ...paragraphs,
      'Подайте скриншоти і звіт.',
    ].join('\n');
    final windows = academicDocumentWindows(input, windowBytes: 1500);
    expect(windows.length, greaterThan(2));
    expect(windows.every((w) => w.startsWith('Предмет: Бази даних')), isTrue);
    for (var i = 0; i < paragraphs.length; i++) {
      expect(
        windows.join().contains('Розділ ${i.toString().padLeft(2, '0')}'),
        isTrue,
      );
    }
    expect(windows.last.endsWith('Подайте скриншоти і звіт.'), isTrue);
  });
}

void expectDeadline({
  required String? expected,
  required String phrase,
  DateTime? published,
}) {
  final due = resolveRecognitionDeadline(
    phrase: phrase,
    span: 'Здайте звіт $phrase',
    reference: published,
    timezone: 'Europe/Kyiv',
    plan: null,
    anchor: null,
    slots: const [],
    subjectId: null,
    subject: null,
  );
  expect(due.date, expected);
}
