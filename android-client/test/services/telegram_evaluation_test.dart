import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/telegram_evaluation_store.dart';
import 'package:homework_planner/data/sources/telegram_client.dart';
import 'package:homework_planner/domain/telegram_evaluation.dart';
import 'package:homework_planner/services/telegram_evaluation.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/telegram_evaluation_fixture.dart';

void main() {
  late Directory directory;
  late TelegramEvaluationStore store;

  setUp(() async {
    sqfliteFfiInit();
    directory = await Directory.systemTemp.createTemp('telegram_eval_');
    store = await TelegramEvaluationStore.open(
      databaseFactoryFfi,
      '${directory.path}/evaluation.db',
    );
  });
  tearDown(() async {
    await store.close();
    await directory.delete(recursive: true);
  });

  test('replay preserves correction evidence and samples a distinct missed-work segment', () {
    final before = evaluationSeconds - 86400;
    final rows = evaluateTelegramChat(
      [
        EvaluationMessage(
          id: 1,
          sent: before,
          edited: 0,
          body: 'Фізика: виконайте лабораторну №4 до четверга.',
        ),
        EvaluationMessage(
          id: 2,
          sent: before + 60,
          edited: 0,
          reply: 1,
          body: 'Термін перенесено на наступний вівторок.',
        ),
        EvaluationMessage(
          id: 3,
          sent: before + 90,
          edited: 0,
          body: 'Fictional unclassified context.',
        ),
      ],
      evaluationSettings,
      1,
      evaluationSeconds - 30 * 86400,
      'fixture',
    );
    final prediction = rows.singleWhere(
      (row) => row.kind == EvaluationKind.prediction,
    );
    final other = rows.singleWhere(
      (row) => row.kind == EvaluationKind.unclassified,
    );
    expect(prediction.payload['deadline'], '2026-11-17');
    expect(prediction.payload['update'], isTrue);
    expect(prediction.payload['evidence'], [1, 2]);
    expect(other.payload['evidence'], [3]);
  });

  TelegramEvaluation build(
    EvaluationHistory history, {
    Map<int, int> scope = const {-1201: 1},
    DateTime Function()? now,
    Future<void> Function(bool)? hold,
  }) => TelegramEvaluation(
    store: store,
    history: history,
    enabledChats: (_) async => scope,
    activeAccount: () => 22,
    holdLiveCollection: hold ?? (_) async {},
    protectReview: (_) async {},
    now: now ?? () => evaluationTime,
    requestInterval: Duration.zero,
  );

  test('short inclusive pages freeze a scoped replay with timetable, attachments and mixed subjects', () async {
    final calls = <(int, int)>[];
    final held = <bool>[];
    final live = await AppDatabase.open(
      factory: databaseFactoryFfi,
      path: '${directory.path}/live.db',
    );
    addTearDown(live.close);
    await live.db.execute(
      "INSERT INTO tasks (server_task_id,title,confidence,first_seen_at,last_seen_at,completed_at) VALUES ('fixture','Existing task',1,1,1,1)",
    );
    final original = await live.db.query('tasks');
    final evaluator = build(
      (chat, cursor, limit) async {
        expect(held.last, isTrue);
        calls.add((chat, cursor));
        if (chat == -1202) throw const TelegramClientError(403);
        return {'messages': evaluationPages[cursor] ?? []};
      },
      scope: {-1201: 1, -1202: 2},
      hold: (value) async => held.add(value),
    );
    addTearDown(evaluator.dispose);
    expect(calls, isEmpty);
    final id = (await evaluator.start(22, evaluationSettings))!;
    expect(calls, [(-1201, 0), (-1201, 103), (-1201, 101), (-1202, 0)]);
    expect(held, [true, false]);
    final report = await store.report(22, id);
    expect(report['messages_scanned'], 7);
    expect(report['messages_evaluated'], 6);
    expect((report['chats'] as List).map((row) => row['coverage']), [
      'cutoffReached',
      'inaccessible',
    ]);
    final examples = await store.examples(22, id, sampled: false);
    final lab = examples.singleWhere((row) => row['root'] == 103);
    final payload = jsonDecode(lab['payload'] as String) as Map;
    expect(payload['deadline'], '2026-11-16');
    expect(payload['attachments'], [104]);
    expect(examples.where((row) => row['root'] == 102), hasLength(2));
    expect(
      examples.where((row) => row['kind'] == 'unclassified'),
      hasLength(2),
    );
    expect(jsonEncode(report), isNot(contains('fixture-lab.pdf')));
    expect(jsonEncode(report), isNot(contains('-1201')));
    expect(await store.examples(23, id), isEmpty);
    await evaluator.resume(22, id);
    expect(await store.examples(22, id, sampled: false), examples);
    expect(await live.db.query('tasks'), original);
    expect(await live.db.query('sync_jobs'), isEmpty);
  });

  test(
    'interrupt, reopen and resume from a committed cursor without duplicates',
    () async {
      final first = build((_, cursor, _) async {
        if (cursor != 0) throw const TelegramClientError(0);
        return {'messages': evaluationPages[cursor]};
      });
      final id = (await first.start(22, evaluationSettings))!;
      expect((await store.run(22, id))!['state'], 'paused');
      expect((await store.chats(id)).single['cursor'], 103);
      first.dispose();
      await store.close();
      store = await TelegramEvaluationStore.open(
        databaseFactoryFfi,
        '${directory.path}/evaluation.db',
      );
      final calls = <int>[];
      final restored = build((_, cursor, _) async {
        calls.add(cursor);
        return {'messages': evaluationPages[cursor] ?? []};
      });
      addTearDown(restored.dispose);
      expect(calls, isEmpty);
      await restored.resume(22, id);
      expect(calls, [103, 101]);
      final report = await store.report(22, id);
      expect(report['state'], 'complete');
      expect(report['messages_evaluated'], 6);
      final next = (await restored.start(22, evaluationSettings))!;
      expect(next, isNot(id));
      expect((await store.report(22, next))['messages_evaluated'], 6);
      await store.delete(22, next);
      expect((await store.report(22, id))['messages_evaluated'], 6);
      calls.clear();
      final replay = (await restored.replay(22, id))!;
      expect(calls, isEmpty);
      expect(
        (await store.report(22, replay))['replayed_frozen_history'],
        isTrue,
      );
      expect(
        (await store.report(22, replay))['candidate_counts'],
        (await store.report(22, id))['candidate_counts'],
      );
    },
  );

  test(
    'replaying a legacy frozen run creates a new version without changing it',
    () async {
      final evaluator = build((_, cursor, _) async {
        return {'messages': evaluationPages[cursor] ?? []};
      });
      addTearDown(evaluator.dispose);
      final original = (await evaluator.start(22, evaluationSettings))!;
      final proposal = (await store.examples(
        22,
        original,
      )).firstWhere((row) => row['kind'] == 'prediction');
      await store.review(
        22,
        original,
        proposal['id'] as int,
        EvaluationDecision.correct,
      );
      await store.close();

      final path = '${directory.path}/evaluation.db';
      final fixture = await databaseFactoryFfi.openDatabase(path);
      await fixture.update(
        'evaluation_runs',
        {'algorithm': 'stage6-quality-1'},
        where: 'id = ?',
        whereArgs: [original],
      );
      await fixture.close();

      store = await TelegramEvaluationStore.open(databaseFactoryFfi, path);
      final baseline = await store.run(22, original);
      final examples = await store.examples(22, original, sampled: false);
      final restored = build((_, _, _) async {
        fail('Replaying frozen history must not request Telegram history.');
      });
      addTearDown(restored.dispose);
      final replay = (await restored.replay(22, original))!;

      expect(replay, isNot(original));
      expect((await store.report(22, replay))['algorithm'], 'stage6-quality-2');
      expect(
        (await store.report(22, replay))['replayed_frozen_history'],
        isTrue,
      );
      expect(await store.run(22, original), baseline);
      expect(await store.examples(22, original, sampled: false), examples);
      final context = await store.messageContext(
        22,
        original,
        chatOrdinal: 1,
        messageOrdinal: 1,
      );
      expect(context.map((entry) => entry.ordinal), [1, 2, 3]);
      expect(
        await store.messageContext(
          23,
          original,
          chatOrdinal: 1,
          messageOrdinal: 1,
        ),
        isEmpty,
      );
      expect(await store.examples(22, original, sampled: false), examples);
    },
  );

  test('server-requested cooldown survives resume and available-end stays distinct', () async {
    var clock = evaluationTime;
    var count = 0;
    final evaluator = build((_, _, _) async {
      if (++count == 1) throw const TelegramClientError(429, null, 360);
      return {'messages': <TelegramJson>[]};
    }, now: () => clock);
    addTearDown(evaluator.dispose);
    final id = (await evaluator.start(22, evaluationSettings))!;
    expect((await store.run(22, id))!['state'], 'rateLimited');
    clock = clock.add(const Duration(seconds: 359));
    await evaluator.resume(22, id);
    expect(count, 1);
    clock = clock.add(const Duration(seconds: 1));
    await evaluator.resume(22, id);
    expect((await store.chats(id)).single['coverage'], 'availableEnd');
    expect((await store.run(22, id))!['state'], 'complete');
  });

  test('coverage reports a non-advancing page and stops requesting a disabled chat', () async {
    final scope = {-1201: 1, -1202: 2};
    var attempts = 0;
    final evaluator = build((chat, cursor, limit) async {
      expect(chat, -1201);
      if (++attempts == 1) scope.remove(-1202);
      return {
        'messages': [
          sampleMessage(105, 'English homework: submit exercise 8 by Friday.'),
        ],
      };
    }, scope: scope);
    addTearDown(evaluator.dispose);
    final id = (await evaluator.start(22, evaluationSettings))!;
    expect(attempts, 3);
    expect((await store.chats(id)).map((row) => row['coverage']), [
      'cursorStalled',
      'disabled',
    ]);
  });

  test('history collection stops at per-chat message and page limits', () async {
    for (final singleMessagePages in [false, true]) {
      var requests = 0;
      final evaluator = build((chat, cursor, limit) async {
        requests++;
        final head = cursor == 0 ? 10000 : cursor - 1;
        return {
          'messages': [
            for (var i = 0; i < (singleMessagePages ? 1 : limit); i++)
              sampleMessage(head - i, 'Protected fixture message')
                ..['can_be_saved'] = false,
          ],
        };
      });
      addTearDown(evaluator.dispose);
      final id = (await evaluator.start(22, evaluationSettings))!;
      final chat = (await store.chats(id)).single;
      expect(chat['coverage'], 'deviceLimit');
      expect(requests, singleMessagePages ? 240 : 54);
      expect(chat['scanned'], singleMessagePages ? 240 : 4000);
      expect(await store.messages(id, -1201), isEmpty);
    }
  });

  test('precision uses user decisions and recall requires reviewed unclassified segments', () async {
    final evaluator = build(
      (_, cursor, _) async => {'messages': evaluationPages[cursor] ?? []},
    );
    addTearDown(evaluator.dispose);
    final id = (await evaluator.start(22, evaluationSettings))!;
    final rows = await store.examples(22, id);
    final negatives = rows
        .where((row) => row['kind'] == 'unclassified')
        .toList();
    final positives = rows.where((row) => row['kind'] == 'prediction').toList();
    Future<Map> metrics() async =>
        (await store.report(22, id))['metrics'] as Map;
    expect((await metrics())['precision'], isNull);
    for (final (index, row) in positives.indexed) {
      await store.review(
        22,
        id,
        row['id'] as int,
        index == 0 ? EvaluationDecision.duplicate : EvaluationDecision.correct,
        errors: index == 1 ? 2 : 0,
      );
    }
    expect((await metrics())['sample_recall'], isNull);
    for (final (index, row) in negatives.indexed) {
      await store.review(
        22,
        id,
        row['id'] as int,
        index == 0 ? EvaluationDecision.missed : EvaluationDecision.noHomework,
        missed: index == 0 ? 2 : 0,
      );
    }
    final finalMetrics = await metrics();
    expect(finalMetrics['false_negatives'], 2);
    expect(finalMetrics['duplicates'], 1);
    expect(
      finalMetrics['sample_recall'],
      (positives.length - 1) / (positives.length + 1),
    );
    expect(
      finalMetrics['deadline_accuracy'],
      (positives.length - 2) / (positives.length - 1),
    );
  });
}
