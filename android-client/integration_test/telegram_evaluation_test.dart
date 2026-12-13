import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/telegram_evaluation_store.dart';
import 'package:homework_planner/presentation/telegram_evaluation_page.dart';
import 'package:homework_planner/services/telegram_account.dart';
import 'package:homework_planner/services/telegram_evaluation.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqflite/sqflite.dart';

import '../test/support/telegram_evaluation_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'explicit start, synthetic replay, protected review and saved label',
    (tester) async {
      final store = await TelegramEvaluationStore.open(
        databaseFactory,
        inMemoryDatabasePath,
      );
      addTearDown(store.close);
      final accountChanges = ChangeNotifier();
      addTearDown(accountChanges.dispose);
      var requests = 0;
      final protection = <bool>[];
      final evaluator = TelegramEvaluation(
        store: store,
        enabledChats: (_) async => {-1201: 1},
        activeAccount: () => 22,
        history: (_, cursor, _) async {
          requests++;
          return {'messages': evaluationPages[cursor] ?? []};
        },
        holdLiveCollection: (_) async {},
        protectReview: (enabled) async {
          await AndroidTelegramStorage().protectEvaluation(enabled);
          protection.add(enabled);
        },
        now: () => evaluationTime,
        requestInterval: Duration.zero,
      );
      addTearDown(evaluator.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: TelegramEvaluationPage(
            evaluation: evaluator,
            accountChanges: accountChanges,
            settings: (_) async => evaluationSettings,
          ),
        ),
      );

      Future<void> waitFor(Finder target) async {
        for (
          var attempt = 0;
          attempt < 60 && target.evaluate().isEmpty;
          attempt++
        ) {
          await tester.pump(const Duration(milliseconds: 100));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 35)),
          );
        }
        expect(target, findsAtLeastNWidgets(1));
      }

      Future<void> tap(Finder target) async {
        await waitFor(target);
        await tester.ensureVisible(target.first);
        await tester.tap(target.first);
        await tester.pump(const Duration(milliseconds: 350));
      }

      await tap(find.text('Start 30-day evaluation'));
      expect(requests, 0);
      await tap(find.text('Cancel'));
      expect(requests, 0);
      await tap(find.text('Start 30-day evaluation'));
      await tap(find.text('Start evaluation'));
      await waitFor(find.text('Reviewed sample'));
      expect(requests, 3);
      final inspect = find.text('Inspect frozen message');
      await tester.scrollUntilVisible(inspect, 300, maxScrolls: 25);
      await tap(inspect);
      await tester.enterText(find.byType(TextFormField).at(0), '1');
      await tester.enterText(find.byType(TextFormField).at(1), '1');
      await tap(find.text('Open message'));
      await waitFor(find.text('Chat 1 · Message 1'));
      expect(protection, [true]);
      await tap(find.text('Close'));
      expect(protection, [true, false]);
      expect(requests, 3);
      final example = (await store.examples(
        22,
        1,
      )).firstWhere((row) => row['kind'] == 'prediction');
      final prediction = find.byKey(
        ValueKey('evaluation-example-${example['id']}'),
      );
      await tester.scrollUntilVisible(prediction, 300, maxScrolls: 25);
      await tap(prediction);
      await waitFor(find.text('Source evidence'));
      expect(protection, [true, false, true]);
      final review = find.text('Your review');
      await tester.scrollUntilVisible(
        review,
        180,
        scrollable: find.byType(Scrollable).last,
      );
      await tap(review);
      await tap(find.text('Correct homework').last);
      await tap(find.text('Save review'));
      expect(
        (await store.report(22, 1))['metrics'],
        containsPair('reviewed_predictions', 1),
      );
      expect(protection, [true, false, true, false]);
    },
  );
}
