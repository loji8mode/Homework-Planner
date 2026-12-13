import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/remote/result_validator.dart';
import 'package:homework_planner/domain/alias_map.dart';
import 'package:homework_planner/domain/task.dart';

import '../support/fakes.dart' show resultEnvelope, taskJson;

const validator = ResultValidator();

final aliases = AliasMap(
  chats: const {'c1': 'class-10a'},
  messages: {
    'c1': {'1002', '1004'},
  },
  websites: const {
    'w1': WebRef(
      siteId: 'school-portal',
      pageKey: 'hist',
      pageUrl: 'https://school.example/hist',
      assignmentId: 'hist',
    ),
  },
);

Map<String, dynamic> tg(String msg, {String chat = 'c1'}) => {
      'source_type': 'telegram',
      'chat_id': chat,
      'message_id': msg,
      'website_id': null,
      'page_url': null,
      'assignment_id': null,
    };

Map<String, dynamic> web(String id) => {
      'source_type': 'website',
      'chat_id': null,
      'message_id': null,
      'website_id': id,
      'page_url': 'https://server-side-guess.example/x', // ignored: we use our own map
      'assignment_id': 'ignored',
    };

Map<String, dynamic> goodTask([Map<String, dynamic> overrides = const {}]) => {
      ...taskJson(
        id: 'task-1',
        subject: 'Математика',
        title: 'Параграф 12, номери 3-8',
        deadline: '2026-09-21',
        sources: [tg('1002')],
      ),
      ...overrides,
    };

Map<String, dynamic> result(List<Map<String, dynamic>> tasks, [Map<String, dynamic> overrides = const {}]) => {
      ...resultEnvelope('job-1', tasks),
      ...overrides,
    };

List<ExtractedTask> validate(Map<String, dynamic> json) =>
    validator.validate(json, expectedJobId: 'job-1', aliases: aliases);

void expectInvalid(Map<String, dynamic> json, String problemContains) {
  expect(
    () => validate(json),
    throwsA(
      isA<InvalidResultException>().having(
        (e) => e.problems.join(' | '),
        'problems',
        contains(problemContains),
      ),
    ),
  );
}

void main() {
  group('accepts', () {
    test('a valid result and resolves sources back to real identifiers', () {
      final tasks = validate(result([
        goodTask(),
        goodTask({
          'task_id': 'task-2',
          'title': 'Есе про Другу світову',
          'subject': 'Історія',
          'deadline': null,
          'sources': [tg('1004'), web('w1')],
        }),
      ]));
      expect(tasks, hasLength(2));

      final first = tasks.first;
      expect(first.serverTaskId, 'task-1');
      expect(first.subject, 'Математика');
      expect(first.deadline, '2026-09-21');
      expect(first.priority, TaskPriority.high);
      expect(first.status, ServerTaskStatus.open);
      expect(first.confidence, 0.5);
      expect(first.sources.single.chatId, 'class-10a'); // alias c1 resolved
      expect(first.sources.single.messageId, '1002');

      final web1 = tasks[1].sources[1];
      expect(web1.type, 'website');
      expect(web1.siteId, 'school-portal');
      expect(web1.pageUrl, 'https://school.example/hist'); // from our map
      expect(web1.assignmentId, 'hist');
    });

    test('null subject/description/deadline/priority/status and integer confidence', () {
      final tasks = validate(result([
        goodTask({
          'subject': null,
          'description': null,
          'deadline': null,
          'priority': null,
          'status': null,
          'confidence': 1,
        }),
      ]));
      final t = tasks.single;
      expect(t.subject, isNull);
      expect(t.description, isNull);
      expect(t.deadline, isNull);
      expect(t.priority, isNull);
      expect(t.status, isNull);
      expect(t.confidence, 1.0);
    });

    test('an empty task list is a valid result', () {
      expect(validate(result([])), isEmpty);
    });

    test('unknown extra keys are ignored', () {
      final tasks = validate(result(
        [goodTask({'metadata': {'anything': 1}, 'future_field': true})],
        {'generated_at': 'whenever', 'something_new': 1},
      ));
      expect(tasks, hasLength(1));
    });

    test('trims strings and treats blank optionals as null', () {
      final t = validate(result([
        goodTask({'title': '  Параграф 12  ', 'subject': '   ', 'description': ''}),
      ])).single;
      expect(t.title, 'Параграф 12');
      expect(t.subject, isNull);
      expect(t.description, isNull);
    });
  });

  group('rejects the whole result', () {
    test('wrong protocol version', () {
      expectInvalid(result([goodTask()], {'protocol_version': '2.0.0'}), 'protocol_version');
      expectInvalid(result([goodTask()], {'protocol_version': null}), 'protocol_version');
    });

    test('job id mismatch or job not completed', () {
      expectInvalid(result([goodTask()], {'job_id': 'other'}), 'job_id');
      expectInvalid(result([goodTask()], {'status': 'processing'}), 'status');
    });

    test('tasks missing or not an array', () {
      expectInvalid(result([], {'tasks': null}), 'tasks must be an array');
      expectInvalid(result([], {'tasks': 'nope'}), 'tasks must be an array');
    });

    test('missing task_id or title', () {
      expectInvalid(result([goodTask({'task_id': ''})]), 'task_id');
      expectInvalid(result([goodTask({'title': '  '})]), 'title');
      expectInvalid(result([goodTask({'title': null})]), 'title');
    });

    test('confidence outside 0..1 or not a number', () {
      expectInvalid(result([goodTask({'confidence': 1.5})]), 'confidence');
      expectInvalid(result([goodTask({'confidence': -0.1})]), 'confidence');
      expectInvalid(result([goodTask({'confidence': '0.5'})]), 'confidence');
      expectInvalid(result([goodTask({'confidence': null})]), 'confidence');
    });

    test('deadline that is not a real YYYY-MM-DD date', () {
      expectInvalid(result([goodTask({'deadline': '2026-02-30'})]), 'deadline');
      expectInvalid(result([goodTask({'deadline': '15.09.2026'})]), 'deadline');
      expectInvalid(result([goodTask({'deadline': 20260921})]), 'deadline');
    });

    test('unknown priority or status values', () {
      expectInvalid(result([goodTask({'priority': 'urgent'})]), 'priority');
      expectInvalid(result([goodTask({'status': 'maybe'})]), 'status');
    });

    test('missing or empty sources', () {
      expectInvalid(result([goodTask({'sources': []})]), 'sources');
      expectInvalid(result([goodTask({'sources': null})]), 'sources');
    });

    test('sources that were not part of the submitted batch', () {
      expectInvalid(result([goodTask({'sources': [tg('1002', chat: 'c9')]})]), 'not in the submitted batch');
      expectInvalid(result([goodTask({'sources': [tg('9999')]})]), 'not in the submitted batch');
      expectInvalid(result([goodTask({'sources': [web('w7')]})]), 'not in the submitted batch');
    });

    test('malformed sources', () {
      expectInvalid(
        result([goodTask({'sources': [{'source_type': 'telegram', 'chat_id': 'c1'}]})]),
        'chat_id and message_id',
      );
      expectInvalid(
        result([goodTask({'sources': [{'source_type': 'email'}]})]),
        'source_type',
      );
      expectInvalid(result([goodTask({'sources': ['x']})]), 'must be an object');
    });

    test('a task that is not an object', () {
      expectInvalid({...result([]), 'tasks': ['x']}, 'must be an object');
    });

    test('reports every problem, not only the first', () {
      try {
        validate(result([
          goodTask({'title': ''}),
          goodTask({'confidence': 9}),
        ], {'job_id': 'other'}));
        fail('expected InvalidResultException');
      } on InvalidResultException catch (e) {
        expect(e.problems.length, greaterThanOrEqualTo(3));
      }
    });
  });
}
