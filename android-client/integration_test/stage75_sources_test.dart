import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/attachment_store.dart';
import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/data/local/sqlite_academic_store.dart';
import 'package:homework_planner/data/local/sqlite_collected_repository.dart';
import 'package:homework_planner/data/local/sqlite_college_repository.dart';
import 'package:homework_planner/data/local/sqlite_source_repository.dart';
import 'package:homework_planner/data/local/sqlite_task_repository.dart';
import 'package:homework_planner/data/local/sqlite_telegram_inbox.dart';
import 'package:homework_planner/data/local/telegram_evaluation_store.dart';
import 'package:homework_planner/data/sources/college_transport.dart';
import 'package:homework_planner/data/sources/telegram_client.dart';
import 'package:homework_planner/domain/academic_plan.dart';
import 'package:homework_planner/domain/app_language.dart';
import 'package:homework_planner/domain/college.dart';
import 'package:homework_planner/domain/college_homework.dart';
import 'package:homework_planner/presentation/app.dart';
import 'package:homework_planner/presentation/app_controller.dart';
import 'package:homework_planner/presentation/college_page.dart';
import 'package:homework_planner/presentation/telegram_page.dart';
import 'package:homework_planner/services/collection_service.dart';
import 'package:homework_planner/services/college_detection.dart';
import 'package:homework_planner/services/college_service.dart';
import 'package:homework_planner/services/telegram_account.dart';
import 'package:homework_planner/services/telegram_collection.dart';
import 'package:homework_planner/services/telegram_detection.dart';
import 'package:homework_planner/services/telegram_evaluation.dart';
import 'package:homework_planner/services/telegram_import_service.dart';

import '../test/support/fakes.dart';
import '../test/support/telegram_evaluation_fixture.dart';

const _chat = -123;
final _now = DateTime.now().toUtc();

TelegramJson _message(
  int id,
  String text, {
  int edit = 0,
  bool savable = true,
  int? reply,
  bool file = false,
}) => {
  'id': id,
  'chat_id': _chat,
  'date': _now.millisecondsSinceEpoch ~/ 1000,
  'edit_date': edit,
  'can_be_saved': savable,
  if (reply != null)
    'reply_to': {
      '@type': 'messageReplyToMessage',
      'chat_id': _chat,
      'message_id': reply,
    },
  'content': file
      ? {
          '@type': 'messageDocument',
          'caption': {'text': text},
          'document': {
            'file_name': 'practice.pdf',
            'mime_type': 'application/pdf',
            'document': {
              'id': 7,
              'size': 9,
              'remote': {'unique_id': 'fake-file'},
            },
          },
        }
      : {
          '@type': 'messageText',
          'text': {'text': text},
        },
};

class _PrivateStorage implements TelegramStorage {
  _PrivateStorage(this.path);
  final String path;
  bool configured = false;
  @override
  Future<String?> readConfig() async =>
      configured ? jsonEncode({'id': 42, 'hash': 'fake', 'key': 'fake'}) : null;
  @override
  Future<void> writeConfig(String value) async {}
  @override
  Future<void> deleteConfig() async {}
  @override
  Future<String> sessionDirectory() async => path;
  @override
  Future<void> deleteSession() async {}
  @override
  Future<void> protectScreen(bool protect) async {}
}

class _History implements TelegramClient {
  _History(this.file);
  final File file;
  final stream = StreamController<TelegramJson>.broadcast();
  final history = <int, TelegramJson>{};
  int downloads = 0;
  Completer<void>? pauseHistory;
  final pages = <int>[];
  String? chatList = 'chatListMain';

  TelegramJson chatSnapshot() => {
    '@type': 'chat',
    'id': _chat,
    'title': 'Група КН-31 · демо',
    'type': {'@type': 'chatTypeBasicGroup'},
    'chat_lists': [
      if (chatList != null) {'@type': chatList},
    ],
    'positions': [],
  };

  @override
  Stream<TelegramJson> get updates => stream.stream;
  @override
  Future<void> start() async {}
  @override
  Future<void> dispose() async => stream.close();

  @override
  Future<TelegramJson> request(
    String type, [
    TelegramJson arguments = const {},
  ]) async {
    switch (type) {
      case 'getAuthorizationState':
        return {'@type': 'authorizationStateReady'};
      case 'getMe':
        return {'id': 52, 'first_name': 'Студент', 'last_name': 'Демо'};
      case 'getChat':
        return chatSnapshot();
      case 'loadChats':
        throw const TelegramClientError(404);
      case 'getChatHistory':
        await pauseHistory?.future;
        final from = arguments['from_message_id'] as int;
        pages.add(from);
        final ids = history.keys.where((id) => from == 0 || id <= from).toList()
          ..sort((a, b) => b.compareTo(a));
        return {
          'messages': [for (final id in ids.take(3)) history[id]!],
        };
      case 'getMessage':
        return history[arguments['message_id']] ??
            (throw const TelegramClientError(404, 'MESSAGE_NOT_FOUND'));
      case 'downloadFile':
        downloads++;
        return {
          'local': {'path': file.path, 'is_downloading_completed': true},
        };
      default:
        throw StateError('Unexpected mocked operation');
    }
  }
}

Future<void> _until(bool Function() predicate) async {
  for (var i = 0; i < 300; i++) {
    if (predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Timed out waiting for Telegram test state');
}

const _catalog = '''
<h5 class="card-title"><a href="/ebook/456">Математика · демо</a></h5>
<a href="/plan/123/course/789">Математичний практикум</a>
<a href="https://untrusted.invalid/ebook/999">Ignore external subject</a>
''';
const _subject =
    '<a href="/lesson?thema_id=TEST|a|b|cc&amp;session=PRIVATE_QUERY_SENTINEL">Тема 1. Похідна</a>';
const _lesson = '''
<h1 class="text-center">Тема 1. Похідна</h1>
<div class="card-body"><h5 class="card-title">Додаткові матеріали</h5>
<div class="ck-content">Background reading. <a href="/assets/worksheet.pdf">Worksheet</a></div></div>
''';

String _assigned({
  String title = 'Практична робота №2',
  String due = '18.12.2026',
  String description = 'Виконайте вправи 1–5 за прикріпленим зразком.',
}) => jsonEncode({
  'list_end': true,
  'text':
      '''
  <ul id="my_add_task">
  <li><button data-pid="31" class="filter_by_predmet">Математика · демо</button></li>
  <li id="task9991" class="task-todo-card"><div class="card-body">
    <div class="task-todo-meta"><span class="task_predmet">Математика · демо</span>
    <span class="task_date"><i class="mdi"></i>до $due 23:59</span></div>
    <h3 class="task_text">$title</h3>
    <div class="task_full_text ck-content">
      <p>$description</p>
      <p>Reference https://college.example.com/assets/info?session=PRIVATE_QUERY_SENTINEL</p>
      <script>PRIVATE_SCRIPT_SENTINEL</script>
      <a href="/assets/worksheet.pdf?token=PRIVATE_FILE_TOKEN">Worksheet</a>
      <a href="https://external.invalid/file.pdf?session=PRIVATE_EXTERNAL_TOKEN">Other resource</a>
    </div>
    <div class="task-todo-author">PRIVATE_PERSON_SENTINEL</div>
    <a href="/?do=nav_plan&amp;func=submit&amp;task_id=9991" class="task_add_done">Submit</a>
  </div></li></ul>''',
});

class _Transport implements CollegeTransport {
  String assignment = _assigned();
  String lesson = _lesson;
  bool expired = false;
  bool paginate = false;
  final visited = <Uri>[];

  @override
  Future<void> clearSession() async {
    expired = true;
  }

  @override
  Future<CollegeResponse> get(Uri url, {required int maxBytes}) async {
    if (!isCollegeUrl(url)) {
      throw StateError('Unexpected college fixture origin');
    }
    visited.add(url);
    if (expired) {
      throw const CollegeException(
        'Sign in to the college website first.',
        expired: true,
      );
    }
    if (url.path == '/ebook') return _response(url, _catalog);
    if (url.path == '/ebook/456') return _response(url, _subject);
    if (url.path == '/lesson') return _response(url, lesson);
    if (url.path == '/assets/worksheet.pdf') {
      return _response(url, '%PDF-1.7 DEMO_DOCUMENT', 'application/pdf');
    }
    if (url.queryParameters['func'] != 'task_to_do') {
      throw StateError('Unexpected college fixture endpoint');
    }
    if (paginate && url.queryParameters['page'] == '2') {
      if (url.queryParameters['predmet_id']?.isNotEmpty == true) {
        throw StateError('Unexpected assignment filter in fixture');
      }
      return _response(
        url,
        jsonEncode({'list_end': true, 'text': '<ul id="my_add_task"></ul>'}),
      );
    }
    final body = paginate && !url.queryParameters.containsKey('predmet_id')
        ? assignment.replaceFirst('"list_end":true', '"list_end":false')
        : assignment;
    return _response(url, body);
  }

  CollegeResponse _response(
    Uri uri,
    String text, [
    String type = 'text/html',
  ]) => CollegeResponse(
    uri,
    Uint8List.fromList(utf8.encode(text)),
    mimeType: type,
  );
}

class _ExportPicker extends FilePickerPlatform {
  _ExportPicker(this.path);
  final String path;
  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => path;
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('capture Sources with isolated synthetic fixtures', (
    tester,
  ) async {
    final (
      root,
      c,
      storage,
      account,
      client,
      collection,
      detection,
      college,
      collegeDetection,
      repository,
      transport,
    ) = (await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('sources-capture');
      final app = await AppDatabase.open(
        factory: databaseFactory,
        path: '${root.path}/demo.db',
      );
      final db = app.db;
      final key = SqliteAcademicStore(db);
      await key.saveSubject(name: 'Бази даних', aliases: ['БД']);
      await key.saveSubject(name: 'Математика', aliases: ['Мат']);
      await key.savePlan(const AcademicPlan(step: 4));
      final sources = SqliteSourceRepository(db);
      final collected = SqliteCollectedRepository(db);
      final tasks = SqliteTaskRepository(db);
      final attachments = AttachmentStore.forDatabase(db.path);
      final inbox = SqliteTelegramInbox(db, sources);
      await inbox.select(52, _chat, 'Група КН-31 · демо', true);
      final monitor = (await inbox.monitors(52)).single;
      await inbox.downloadFiles(monitor.sourceId, true);
      final file = await File('${root.path}/demo.pdf')
          .writeAsString('%PDF-1.4 demo fixture');
      final storage = _PrivateStorage(root.path);
      final client = _History(file)
        ..history.addAll({
          7601: _message(
            7601,
            'Бази даних: виконайте практичну роботу №3 до завтра о 18:00. Зразок у вкладенні.',
            file: true,
          ),
          7602: _message(
            7602,
            'Зверніть увагу на запити JOIN і підготуйте два приклади.',
            reply: 7601,
          ),
        });
      final account = TelegramAccount(
        storage: storage,
        clientFactory: () => client,
      );
      final collection = TelegramCollection(
        account: account,
        inbox: inbox,
        attachments: attachments,
        now: () => _now,
      );
      final detector = TelegramDetection(db, academic: key, now: () => _now);
      final evaluationStore = await TelegramEvaluationStore.open(
        databaseFactory,
        '${root.path}/evaluation.db',
      );
      final evaluation = TelegramEvaluation(
        store: evaluationStore,
        enabledChats: (_) async => {-1201: monitor.sourceId},
        activeAccount: () => collection.accountId,
        history: (_, cursor, _) async => {
          'messages': evaluationPages[cursor] ?? [],
        },
        holdLiveCollection: (_) async {},
        protectReview: (_) async {},
        now: () => evaluationTime,
        requestInterval: Duration.zero,
      );
      final repository = SqliteCollegeRepository(db);
      final collegeDetector = CollegeDetection(db, academic: key);
      final transport = _Transport()
        ..expired = true
        ..lesson = _lesson.replaceFirst(
          'Background reading.',
          'Математика: виконайте вправу 7 до 19.12.',
        );
      final college = CollegeService(
        repository: repository,
        sources: sources,
        transport: transport,
        detection: collegeDetector,
        attachments: attachments,
      );
      final h = Harness();
      final appController = AppController(
        academicStore: key,
        settingsStore: h.settingsStore,
        taskRepo: tasks,
        outboxRepo: h.outbox,
        sync: h.service,
        apiFactory: (_) => h.api,
        sourceRepo: sources,
        collectedRepo: collected,
        timetableRepo: InMemoryTimetableRepository(),
        importService: TelegramImportService(
          sources: sources,
          collected: collected,
          attachmentStore: attachments,
        ),
        collectionService: CollectionService(collected: collected),
        telegram: account,
        telegramInbox: inbox,
        telegramCollection: collection,
        telegramDetection: detector,
        telegramEvaluation: evaluation,
        college: college,
        now: () => _now,
      );
      await appController.init();
      await appController.setLanguage(AppLanguage.ukrainian);
      final export = await Directory('${root.path}/telegram-demo-export')
          .create();
      await File('${export.path}/result.json').writeAsString(
        jsonEncode({
          'name': 'Архів групи · демо',
          'type': 'private_group',
          'id': 9013,
          'messages': [
            {
              'id': 150,
              'type': 'message',
              'date': _now.toIso8601String(),
              'from': 'Викладач · демо',
              'text': 'Бази даних: виконайте вправи 1 і 2.',
            },
          ],
        }),
      );
      FilePickerPlatform.instance = _ExportPicker(export.path);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('homework_planner/telegram_export'),
            (call) async => switch (call.method) {
              'choose' => export.path,
              'copyFiles' => 0,
              _ => null,
            },
          );
      return (
        root,
        appController,
        storage,
        account,
        client,
        collection,
        detector,
        college,
        collegeDetector,
        repository,
        transport,
      );
    }))!;

    debugPrint('STAGE75: fixture data created');
    final shots = Directory('${Directory.systemTemp.path}/sources75-shots');
    await tester.runAsync(() => shots.create(recursive: true));
    await tester.pumpWidget(
      HomeworkApp(controller: c, themeMode: ThemeMode.light),
    );
    debugPrint('STAGE75: app mounted');
    await binding.convertFlutterSurfaceToImage();
    debugPrint('STAGE75: Android screenshot surface ready');
    await tester.pumpAndSettle();

    Finder label(String text) => find.text(text);
    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 45 && finder.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 60));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
      }
      if (finder.evaluate().isEmpty) {
        debugPrint(
          'STAGE75: visible labels ${tester.widgetList<Text>(find.byType(Text)).map((widget) => widget.data).whereType<String>().join(' | ')}',
        );
      }
      expect(finder, findsAtLeastNWidgets(1));
    }

    Future<void> tap(Finder finder) async {
      debugPrint('STAGE75: locating a screen control');
      for (
        var attempt = 0;
        attempt < 8 && finder.evaluate().isEmpty;
        attempt++
      ) {
        await tester.pump(const Duration(milliseconds: 35));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
      }
      if (finder.evaluate().isEmpty &&
          find.byType(Scrollable).evaluate().isNotEmpty) {
        await tester.scrollUntilVisible(
          finder,
          180,
          scrollable: find.byType(Scrollable).last,
          maxScrolls: 9,
        );
      }
      await waitFor(finder);
      final target = finder.last;
      if (target.hitTestable().evaluate().isEmpty) {
        await tester.ensureVisible(target);
      }
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    Future<void> shot(String name, {bool busy = false}) async {
      if (busy) {
        await tester.pump(const Duration(milliseconds: 220));
      } else {
        await tester.pumpAndSettle();
      }
      final bytes = await binding.takeScreenshot(name);
      await tester.runAsync(
        () => File('${shots.path}/$name.png').writeAsBytes(bytes, flush: true),
      );
      debugPrint('SOURCES_SHOT $name');
    }

    const fast = bool.fromEnvironment('HOMEWORK_PLANNER_STAGE75_CATALOG_ONLY');
    await tap(find.widgetWithText(NavigationDestination, 'Джерела'));
    if (!fast) {
      await waitFor(label('Не підключено'));
      await shot('02-sources-disconnected');

      storage.configured = true;
      account.configured = true;
      account.state = TelegramAuth.phone;
      await tap(label('Підключити').first);
      await waitFor(find.byType(TelegramAccountPage));
      await shot('04-telegram-auth');
      await back();
      await back();
    }

    await tester.runAsync(() async {
      if (!fast) {
        storage.configured = true;
        await account.connect();
        await _until(() => collection.accountId == 52 && !collection.syncing);
        client.stream.add({
          '@type': 'updateNewChat',
          'chat': client.chatSnapshot(),
        });
        await _until(() => account.chats.isNotEmpty);
        await collection.refresh();
        final monitor = collection.monitors.single;
        await detection.setSource(
          52,
          monitor.sourceId,
          enabled: true,
          subject: 'Бази даних',
          includeRecent: true,
        );
        await detection.refresh(
          52,
          timezone: 'Europe/Kyiv',
          timetable: const [],
        );
      }
      await repository.monitor(
        const CollegeChoice('assigned', 'Призначені завдання · демо'),
      );
      await repository.monitor(
        const CollegeChoice('/ebook/456', 'Математика · демо'),
      );
      await repository.monitor(
        const CollegeChoice(
          '/lesson?thema_id=TEST%7Ca%7Cb%7Ccc',
          'Тема 1. Похідна',
        ),
      );
      await collegeDetection.setMode(CollegeProcessingMode.hybrid);
      transport.expired = false;
      expect(
        (await college.catalog()).map((choice) => choice.target),
        contains('assigned'),
      );
      await college.probe(afterSignIn: true);
      await college.refresh();
      await c.reload();
    });
    await tester.pumpAndSettle();
    Future<void> collegeCatalogAndAuth() async {
      await tap(label('Керувати').last);
      await tap(label('Предмети та курси'));
      await waitFor(label('Пошук курсів'));
      final widgets = find.byWidgetPredicate(
        (widget) => widget is FutureBuilder<List<CollegeChoice>>,
      );
      final future = tester
          .widget<FutureBuilder<List<CollegeChoice>>>(widgets.first)
          .future;
      await tester.runAsync(() async {
        try {
          await future;
        } catch (error, stack) {
          debugPrint('STAGE75: catalog fixture failure $error');
          debugPrintStack(stackTrace: stack, maxFrames: 8);
          rethrow;
        }
      });
      await waitFor(find.byKey(const ValueKey('college-monitor-assigned')));
      await shot('12-college-courses');
      await back();
      await back();

      unawaited(
        tester
            .state<NavigatorState>(find.byType(Navigator))
            .push<void>(
              MaterialPageRoute(builder: (_) => const CollegeSignInPage()),
            ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await waitFor(label('Вхід на сайт коледжу'));
      debugPrint('STAGE75: native college login open');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 9)),
      );
      await shot('11-college-auth', busy: true);
      await back();
    }

    if (fast) {
      await collegeCatalogAndAuth();
      return;
    }
    await shot('01-sources-connected');

    await tap(label('Керувати').first);
    await waitFor(label('Студент Демо'));
    await shot('03-telegram-management');
    await tap(label('Вибрані чати'));
    await waitFor(label('Група КН-31 · демо'));
    await shot('05-telegram-chats');
    await tap(label('Група КН-31 · демо'));
    await shot('06-telegram-chat-settings');
    await back();
    await back();
    await tap(label('Зібрані повідомлення'));
    await waitFor(find.textContaining('виконайте практичну роботу'));
    await shot('07-telegram-inbox');
    await back();
    await tap(label('Розпізнавання домашніх завдань'));
    await waitFor(label('З підтвердженням'));
    await shot('08-telegram-detection');
    await back();
    await tap(label('Додаткові налаштування'));
    await shot('21a-telegram-advanced');
    await back();
    await tap(label('Вийти з акаунта'));
    await shot('09-telegram-logout');
    await back();

    client.pauseHistory = Completer<void>();
    await tester.tap(label('Синхронізувати Telegram'));
    await tester.pump();
    await shot('19-sync-progress', busy: true);
    client.pauseHistory!.complete();
    client.pauseHistory = null;
    await waitFor(find.textContaining('Telegram оновлено'));
    await shot('19b-sync-results');
    await back();

    await tap(label('Керувати').last);
    await waitFor(label('Синхронізувати вибрані курси'));
    await shot('10-college-management');
    await tap(label('Відповідність предметів'));
    await waitFor(label('Призначені завдання · демо'));
    await tap(label('Математика · демо'));
    await shot('13-college-mapping');
    await back();
    await back();
    await tap(label('Зібрані матеріали'));
    await waitFor(label('Пошук матеріалів'));
    await tap(label('Практична робота №2'));
    await shot('14-college-material');
    await back();
    await back();
    await tap(label('Спосіб обробки'));
    await waitFor(label('Комбінований'));
    await shot('15-college-processing');
    await back();
    await tap(label('Вийти з акаунта'));
    await shot('16-college-logout');
    await back();
    await back();

    await tap(label('Знайдені завдання'));
    await waitFor(find.textContaining('виконайте практичну роботу'));
    await shot('17-found-assignments');
    await tap(find.textContaining('виконайте практичну роботу'));
    await shot('18-proposal-review');
    await back();
    await back();
    await tap(label('Імпорт із файлу'));
    await tap(label('Вибрати папку експорту'));
    await waitFor(label('Архів групи · демо'));
    await tap(label('Архів групи · демо'));
    await shot('20-import-preview');
    await tap(label('Імпортувати вибрані чати'));
    await waitFor(label('Імпорт завершено'));
    await shot('20b-import-complete');
    await back();

    await tap(find.widgetWithText(NavigationDestination, 'Налаштування'));
    await tap(label('Діагностика'));
    await shot('21b-diagnostics');
    await tester.pumpWidget(
      HomeworkApp(
        controller: c,
        themeMode: ThemeMode.dark,
        key: const ValueKey('dark-demo'),
      ),
    );
    await tester.pumpAndSettle();
    await tap(find.widgetWithText(NavigationDestination, 'Джерела'));
    await shot('22-dark-sources');

    await collegeCatalogAndAuth();

    expect(await shots.exists(), isTrue);
  }, timeout: const Timeout(Duration(minutes: 8)));
}
