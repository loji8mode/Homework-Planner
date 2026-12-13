import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/academic_plan.dart';
import 'package:homework_planner/domain/deterministic_homework.dart';
import 'package:homework_planner/services/telegram_model.dart';

void main() {
  const quote = 'Виконайте лабораторну роботу до завтра.';
  final date = DateTime.utc(2026, 12, 12, 21, 0);
  final input = {100: HomeworkMessage(id: 100, text: quote, sentAt: date)};
  final registry = SubjectRegistry(const [AcademicSubject(3, 'Бази даних')]);

  Map<String, Object?> proposal({
    Object? subject = 3,
    String? deadline = 'до завтра',
    String citation = quote,
    int root = 100,
  }) => {
    'root': root,
    'title': 'Лабораторна робота',
    'subject_id': subject,
    'quote': citation,
    'evidence': [],
    'deadline_id': deadline == null ? null : 100,
    'deadline_quote': deadline,
  };

  Future<TelegramRecognition> recognize(
    List<Object> rows, {
    List<Object>? rechecked,
    bool unavailable = false,
    Future<bool> Function()? canRecheck,
  }) {
    var retried = false;
    final model = TelegramModel((evidence) async {
      expect((evidence['messages'] as List).single['text'], quote);
      if (evidence.containsKey('recheck_titles')) {
        expect(retried, isFalse);
        retried = true;
        expect(
          evidence['recheck_titles'],
          everyElement(equals('Лабораторна робота')),
        );
        if (unavailable) throw const FormatException('Recheck unavailable');
        expect(rechecked, isNotNull);
        return {'proposals': rechecked};
      }
      expect(evidence.keys.toSet(), {'focus', 'subjects', 'messages'});
      return {'proposals': rows};
    });
    return model.recognize(
      focus: 100,
      context: input,
      registry: registry,
      timezone: 'Europe/Kyiv',
      canRecheck: canRecheck,
    );
  }

  test('reviews proposals with exact evidence, an existing subject and a sourced deadline', () async {
    final found = (await recognize([proposal(), proposal()])).proposals;
    expect(found, hasLength(1));
    expect(found.single.deadline, '2026-12-13');
    expect(found.single.subject, 'Бази даних');
    expect(found.single.evidence, {100: quote});
    expect(found.single.description, quote);
    expect(found.single.confidence, HomeworkConfidence.medium);
  });

  test('leaves invented deadlines and subject IDs unset', () async {
    final found = (await recognize([
      proposal(subject: 99, deadline: '2026-12-16'),
    ])).proposals;
    expect(found.single.deadline, isNull);
    expect(found.single.subject, isNull);
    expect(found.single.uncertainty, hasLength(2));
  });

  test(
    'drops unsupported proposals and retains verified ones in the same batch',
    () async {
      final unsupported = [
        proposal(citation: 'вигадано'),
        proposal(root: 99999),
        {
          ...proposal(),
          'evidence': [
            {'id': 100, 'quote': 'вигадане уточнення'},
          ],
        },
      ];
      final rejected = await recognize(unsupported, rechecked: []);
      expect(rejected.proposals, isEmpty);
      expect(rejected.unconfirmed, hasLength(3));
      expect(rejected.unconfirmed.every((row) => !row.unavailable), isTrue);
      final found = await recognize([
        ...unsupported,
        proposal(),
      ], rechecked: []);
      expect(found.proposals.single.evidence, {100: quote});
      expect((await recognize([])).proposals, isEmpty);
    },
  );

  test(
    'retries once with the original text and accepts only a corrected quote',
    () async {
      final result = await recognize(
        [proposal(citation: 'неточна цитата'), proposal(root: 99999)],
        rechecked: [
          {...proposal(), 'review_index': 0},
          {...proposal(citation: 'вигадане джерело'), 'review_index': 1},
          {...proposal(), 'review_index': 8},
        ],
      );
      expect(result.proposals.single.description, quote);
      expect(result.unconfirmed, [
        (title: 'Лабораторна робота', unavailable: false),
      ]);
    },
  );

  test('keeps valid proposals when the second request fails', () async {
    final result = await recognize([
      proposal(),
      proposal(citation: 'неточна цитата'),
    ], unavailable: true);
    expect(result.proposals, hasLength(1));
    expect(result.unconfirmed.single.unavailable, isTrue);
  });

  test(
    'does not resend a message after consent or selection changes',
    () async {
      final result = await recognize([
        proposal(citation: 'неточна цитата'),
      ], canRecheck: () async => false);
      expect(result.proposals, isEmpty);
    },
  );
}
