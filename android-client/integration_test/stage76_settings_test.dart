import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqflite/sqflite.dart';

import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/secure_secret_store.dart';
import 'package:homework_planner/data/local/sqlite_academic_store.dart';
import 'package:homework_planner/data/remote/backend_installation.dart';
import 'package:homework_planner/data/remote/pc_api_client.dart';
import 'package:homework_planner/domain/academic_plan.dart';
import 'package:homework_planner/domain/alias_map.dart';
import 'package:homework_planner/domain/app_language.dart';
import 'package:homework_planner/domain/pc_settings.dart';
import 'package:homework_planner/domain/repositories.dart';
import 'package:homework_planner/presentation/app.dart';
import 'package:homework_planner/presentation/telegram_page.dart';
import 'package:homework_planner/presentation/settings_page.dart';
import 'package:homework_planner/services/connection_probe.dart';
import 'package:homework_planner/services/telegram_account.dart';

import '../test/support/homework_dashboard_fixture.dart';
import 'qwen_telegram_test.dart' as qwen;

class _SyntheticStorage implements TelegramStorage {
  @override
  Future<String?> readConfig() async => null;
  @override
  Future<void> writeConfig(String value) async {}
  @override
  Future<void> deleteConfig() async {}
  @override
  Future<String> sessionDirectory() async => Directory.systemTemp.path;
  @override
  Future<void> deleteSession() async {}
  @override
  Future<void> protectScreen(bool protect) async {}
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Settings, first launch and large Telegram instructions on Android',
    (tester) async {
      final (root, db, app, store) = (await tester.runAsync(() async {
        final root = Directory('${Directory.systemTemp.path}/stage76-shots');
        await root.create(recursive: true);
        final db = await AppDatabase.open(
          factory: databaseFactory,
          path: '${Directory.systemTemp.path}/stage76-capture.db',
        );
        final store = SqliteAcademicStore(db.db);
        await store.savePlan(const AcademicPlan(step: 0));
        final app = await homeworkDemoController([], academicStore: store);
        await app.saveSettings(const PcSettings());
        await app.setLanguage(AppLanguage.ukrainian);
        return (root, db, app, store);
      }))!;
      addTearDown(db.close);
      addTearDown(app.dispose);
      await app.setTheme(ThemeMode.light);
      await tester.pumpWidget(HomeworkApp(controller: app));
      await tester.pumpAndSettle();
      await binding.convertFlutterSurfaceToImage();
      await tester.pumpAndSettle();

      Future<void> shot(String name) async {
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        final bytes = await binding.takeScreenshot(name);
        await tester.runAsync(
          () => File('${root.path}/$name.png').writeAsBytes(bytes),
        );
      }

      Future<void> tap(String title) async {
        final finder = find.text(title).hitTestable().first;
        expect(finder, findsOneWidget);
        await tester.tap(finder);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
      }

      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      expect(find.text('Крок 1 із 4'), findsOneWidget);
      expect(find.text('Server URL'), findsNothing);
      await shot('01-first-launch');
      await tester.runAsync(() async {
        await app.saveSubject(name: 'Бази даних', aliases: ['БД']);
        const study = AcademicPlan(
          step: 3,
          normal: 1,
          profiles: [
            BellProfile(1, 'Звичайний день', 480, [80, 10, 80, 10, 80]),
          ],
        );
        final subject = app.registry.active.single.id;
        await store.savePlan(study.setRecurrence(1, 3, weeklyLesson(subject)));
        await app.init();
        await app.setLanguage(AppLanguage.ukrainian);
        await app.setTheme(ThemeMode.light);
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('Автоматичний пошук завдань'), findsOneWidget);
      await shot('02-first-launch-sources');
      await tester.tap(find.byKey(const ValueKey('setup-next')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 225)),
      );
      await tester.pumpAndSettle();

      await tester.runAsync(() async {
        final now = DateTime.now();
        for (final state in [
          OutboxState.pending,
          OutboxState.done,
          OutboxState.failed,
        ]) {
          await app.outboxRepo.add(
            OutboxJob(
              state: state,
              request: const {},
              aliases: AliasMap.fromJson({}),
              createdAt: now,
              updatedAt: now,
            ),
          );
        }
        final config = jsonDecode(
          await File(
            '${Directory.systemTemp.path}/qwen-telegram-test-config.json',
          ).readAsString(),
        ) as Map;
        final local = PcSettings(
          baseUrl: config['url'] as String,
          token: config['token'] as String,
        );
        final backend = BackendInstallation(
          SecureStorageSecretStore(),
          internal: true,
        );
        final scoped = await backend.credentials(local);
        expect(scoped?.token.startsWith('installation.'), isTrue);
        final api = PcApiClient(
          baseUrl: scoped!.baseUri,
          token: scoped.token,
          authenticatedHealth: true,
        );
        try {
          app.connection = await probeConnection(api, now);
          expect(app.connection?.isHealthy, isTrue);
          expect(app.connection?.llamaReachable, isTrue);
        } finally {
          api.close();
        }
        await app.reload();
      });
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(NavigationDestination, 'Налаштування'),
      );
      await tester.pumpAndSettle();
      await shot('03-settings');
      final settings = find.byType(ListView).hitTestable();
      await tester.scrollUntilVisible(
        find.text('Штучний інтелект'),
        220,
        scrollable: find.descendant(
          of: settings,
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tap('Штучний інтелект');
      await tester.pumpAndSettle();
      expect(find.text('Сервіс доступний'), findsOneWidget);
      expect(find.textContaining('.gguf'), findsNothing);
      await shot('04-ai-status');
      await back();

      await tap('Синхронізація');
      await tester.pumpAndSettle();
      await shot('05-sync-collection');
      await tester.drag(
        find.byType(ListView).hitTestable(),
        const Offset(0, -480),
      );
      await tester.pumpAndSettle();
      expect(find.text('Очікують підтвердження'), findsOneWidget);
      await app.setTheme(ThemeMode.dark);
      await tester.pumpAndSettle();
      await shot('06-sync-processing-dark');
      await app.setTheme(ThemeMode.light);
      await tester.pumpAndSettle();
      await back();
      await tester.drag(
        find.byType(ListView).hitTestable(),
        const Offset(0, -540),
      );
      await tester.pumpAndSettle();
      await shot('07-settings-data');

      final account =
          TelegramAccount(
              storage: _SyntheticStorage(),
              clientFactory: () =>
                  throw StateError('No Telegram session in this fixture'),
            )
            ..state = TelegramAuth.phone
            ..configured = true;
      addTearDown(account.dispose);
      Future<void> phone(String name, double scale, String instructions) async {
        final context = tester.element(find.byType(SettingsPage));
        final nav = Navigator.of(context);
        nav.push<void>(
          MaterialPageRoute(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: TelegramAccountPage(account: account),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final paragraph = find.text(instructions);
        await tester.ensureVisible(paragraph);
        await tester.pumpAndSettle();
        final text = tester.widget<Text>(paragraph);
        expect(text.maxLines, isNull);
        expect(text.overflow, isNull);
        await shot(name);
        final field = find.byType(EditableText);
        await tester.ensureVisible(field);
        await tester.tap(field);
        await tester.pumpAndSettle();
        expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        await back();
      }

      await phone(
        '08-telegram-phone',
        1,
        'Введіть місцевий номер або вставте номер, що починається з +.',
      );
      await phone(
        '09-telegram-phone-200',
        2,
        'Введіть місцевий номер або вставте номер, що починається з +.',
      );
      await app.setLanguage(AppLanguage.english);
      await app.setTheme(ThemeMode.dark);
      await tester.pumpAndSettle();
      await phone(
        '10-telegram-english-dark-200',
        2,
        'Enter your local number or paste a number starting with +.',
      );
      await tester.pumpAndSettle();
    },
  );

  qwen.main();
}
