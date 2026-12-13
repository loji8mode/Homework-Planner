import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqflite/sqflite.dart';

import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/sqlite_academic_store.dart';
import 'package:homework_planner/data/local/secure_secret_store.dart';
import 'package:homework_planner/data/remote/backend_installation.dart';
import 'package:homework_planner/domain/pc_settings.dart';
import 'package:homework_planner/data/local/sqlite_source_repository.dart';
import 'package:homework_planner/data/local/sqlite_task_repository.dart';
import 'package:homework_planner/data/local/sqlite_telegram_inbox.dart';
import 'package:homework_planner/data/remote/pc_api_client.dart';
import 'package:homework_planner/domain/telegram_inbox.dart';
import 'package:homework_planner/services/telegram_detection.dart';
import 'package:homework_planner/services/telegram_model.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'private Qwen recognizes synthetic Telegram homework and preserves evidence',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: Text('Private Qwen integration test')),
        ),
      );
      await tester.runAsync(() async {
        final root = Directory.systemTemp;
        final config = File('${root.path}/qwen-telegram-test-config.json');
        final settings = jsonDecode(await config.readAsString()) as Map;
        final directory = await root.createTemp('qwen-telegram-');
        final database = await AppDatabase.open(
          factory: databaseFactory,
          path: '${directory.path}/test.db',
        );
        final local = PcSettings(
          baseUrl: settings['url'] as String,
          token: settings['token'] as String,
        );
        final backend = BackendInstallation(
          SecureStorageSecretStore(),
          internal: true,
        );
        final scoped = await backend.credentials(local);
        expect(scoped?.token.startsWith('installation.'), isTrue);
        final api = PcApiClient(baseUrl: scoped!.baseUri, token: scoped.token);
        final academic = SqliteAcademicStore(database.db);
        final detector = TelegramDetection(
          database.db,
          academic: academic,
          model: TelegramModel(
            (input) => api.extractTelegram(input, asynchronous: true),
          ),
        );
        try {
          final status = await api.health();
          expect(status.modelName, 'Qwen3.5-9B-Q6_K.gguf');
          expect(status.llamaReachable, isTrue);
          await academic.saveSubject(name: 'Бази даних');
          final inbox = SqliteTelegramInbox(
            database.db,
            SqliteSourceRepository(database.db),
          );
          await inbox.select(51, 11, 'Синтетична навчальна група', true);
          final source = (await inbox.monitors(51)).single.sourceId;
          final now = DateTime.now();
          int seconds(DateTime date) => date.millisecondsSinceEpoch ~/ 1000;
          await detector.setSource(51, source, enabled: true);
          await inbox.put(
            source,
            NativeTelegramMessage(
              id: 1500,
              sent: seconds(now),
              edited: 0,
              text: 'Бази даних: виконайте практичну роботу №3, напишіть два SQL-запити до завтра.',
            ),
          );
          await inbox.put(
            source,
            NativeTelegramMessage(
              id: 1501,
              sent: seconds(now.add(const Duration(minutes: 5))),
              edited: 0,
              text: 'Привіт, завтра після пар ідемо за піцою? Зустрінемося біля магазину.',
            ),
          );
          expect(
            await detector.refresh(
              51,
              timezone: 'Europe/Kyiv',
              timetable: const [],
            ),
            isFalse,
          );
          expect(await detector.list(51), isEmpty);
          await detector.setModelEnabled(true);
          await detector.setMode(DetectionMode.automatic);
          final held = TelegramDetection(
            database.db,
            academic: academic,
            sourceTransferPermitted: false,
            model: TelegramModel(
              (_) async => throw StateError('Live content must stay local'),
            ),
          );
          expect(await held.pendingModelCount(51), 2);
          expect(
            await held.refresh(
              51,
              timezone: 'Europe/Kyiv',
              timetable: const [],
            ),
            isFalse,
          );
          expect(await held.pendingModelCount(51), 2);
          expect(held.error, isNull);
          held.dispose();

          await detector.refresh(
            51,
            timezone: 'Europe/Kyiv',
            timetable: const [],
          );
          expect(detector.error, isNull);
          final entry = (await detector.list(51)).single;
          expect(entry.state, 'pending');
          expect(entry.candidate.root, 1500);
          expect(entry.candidate.deadline, isNotNull);
          expect(entry.candidate.subject, 'Бази даних');
          final tasks = SqliteTaskRepository(database.db);
          expect(await tasks.all(), isEmpty);
          expect(
            await detector.decide(
              51,
              entry,
              'accepted',
              title: entry.candidate.title,
              deadline: entry.candidate.deadline,
              subject: entry.candidate.subject,
            ),
            isTrue,
          );
          expect(
            (await tasks.all()).single.sources.any(
              (ref) => ref.messageId == '1500',
            ),
            isTrue,
          );
        } finally {
          detector.dispose();
          api.close();
          await database.close();
          await directory.delete(recursive: true);
        }
      });
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
