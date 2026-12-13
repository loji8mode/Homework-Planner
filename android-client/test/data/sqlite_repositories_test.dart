import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/data/local/sqlite_outbox_repository.dart';
import 'package:homework_planner/data/local/sqlite_settings_store.dart';
import 'package:homework_planner/data/local/sqlite_task_repository.dart';
import 'package:homework_planner/domain/alias_map.dart';
import 'package:homework_planner/domain/pc_settings.dart';
import 'package:homework_planner/domain/repositories.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/domain/task_merger.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Needs the system SQLite library (libsqlite3), e.g. `pacman -S sqlite`.

StoredTask newTask({
  String? subject = 'Математика',
  String title = 'Параграф 12, номери 3-8',
  String? deadline = '2026-09-21',
  List<SourceRef>? sources,
}) =>
    StoredTask(
      id: null,
      serverTaskId: 'srv-1',
      subject: subject,
      title: title,
      description: 'Здати завтра',
      deadline: deadline,
      serverPriority: TaskPriority.high,
      serverStatus: ServerTaskStatus.open,
      confidence: 0.65,
      sources: sources ??
          const [
            SourceRef.telegram(chatId: 'class-10a', messageId: '1002'),
            SourceRef.website(
              siteId: 'school-portal',
              pageKey: 'hist',
              pageUrl: 'https://school.example/hist',
              assignmentId: 'hist',
            ),
          ],
      completedAt: null,
      firstSeenAt: DateTime.fromMillisecondsSinceEpoch(1790000000000),
      lastSeenAt: DateTime.fromMillisecondsSinceEpoch(1790000100000),
    );

void main() {
  late AppDatabase app;

  setUpAll(() {
    sqfliteFfiInit();
  });

  setUp(() async {
    app = await AppDatabase.open(factory: databaseFactoryFfi, path: inMemoryDatabasePath);
  });

  tearDown(() => app.close());

  group('SqliteTaskRepository', () {
    test('inserts a task and reads it back with all fields and sources', () async {
      final repo = SqliteTaskRepository(app.db);
      await repo.save([newTask()]);
      final all = await repo.all();

      expect(all, hasLength(1));
      final t = all.single;
      expect(t.id, isNotNull);
      expect(t.serverTaskId, 'srv-1');
      expect(t.subject, 'Математика');
      expect(t.title, 'Параграф 12, номери 3-8');
      expect(t.description, 'Здати завтра');
      expect(t.deadline, '2026-09-21');
      expect(t.serverPriority, TaskPriority.high);
      expect(t.serverStatus, ServerTaskStatus.open);
      expect(t.confidence, 0.65);
      expect(t.completedAt, isNull);
      expect(t.firstSeenAt, DateTime.fromMillisecondsSinceEpoch(1790000000000));
      expect(t.lastSeenAt, DateTime.fromMillisecondsSinceEpoch(1790000100000));
      expect(t.sources, hasLength(2));
      expect(t.sources[0].type, 'telegram');
      expect(t.sources[0].chatId, 'class-10a');
      expect(t.sources[0].messageId, '1002');
      expect(t.sources[1].siteId, 'school-portal');
      expect(t.sources[1].pageKey, 'hist');
      expect(t.sources[1].pageUrl, 'https://school.example/hist');
      expect(t.sources[1].assignmentId, 'hist');
    });

    test('null subject / deadline / description round-trip as null', () async {
      final repo = SqliteTaskRepository(app.db);
      await repo.save([
        StoredTask(
          id: null,
          serverTaskId: 's',
          title: 'x',
          confidence: 1,
          sources: const [SourceRef.telegram(chatId: 'c', messageId: '1')],
          firstSeenAt: DateTime.fromMillisecondsSinceEpoch(1),
          lastSeenAt: DateTime.fromMillisecondsSinceEpoch(2),
        ),
      ]);
      final t = (await repo.all()).single;
      expect(t.subject, isNull);
      expect(t.deadline, isNull);
      expect(t.description, isNull);
      expect(t.serverPriority, isNull);
      expect(t.serverStatus, isNull);
      expect(t.confidence, 1.0);
    });

    test('updating a stored task replaces its fields and its sources', () async {
      final repo = SqliteTaskRepository(app.db);
      await repo.save([newTask()]);
      final stored = (await repo.all()).single;

      final updated = stored.copyWith(
        title: 'Новий заголовок',
        sources: [
          ...stored.sources,
          const SourceRef.telegram(chatId: 'class-10a', messageId: '1014'),
        ],
      );
      await repo.save([updated]);

      final all = await repo.all();
      expect(all, hasLength(1)); // updated in place, not duplicated
      expect(all.single.id, stored.id);
      expect(all.single.title, 'Новий заголовок');
      expect(all.single.sources.map((s) => s.key), [
        'tg|class-10a|1002',
        'web|school-portal|hist',
        'tg|class-10a|1014',
      ]);
    });

    test('duplicate sources in one task are stored once', () async {
      final repo = SqliteTaskRepository(app.db);
      await repo.save([
        newTask(sources: const [
          SourceRef.telegram(chatId: 'c', messageId: '1'),
          SourceRef.telegram(chatId: 'c', messageId: '1'),
        ]),
      ]);
      expect((await repo.all()).single.sources, hasLength(1));
    });

    test('completion is set, cleared and looked up by id', () async {
      final repo = SqliteTaskRepository(app.db);
      await repo.save([newTask()]);
      final id = (await repo.all()).single.id!;

      final when = DateTime.fromMillisecondsSinceEpoch(1791000000000);
      await repo.setCompleted(id, when);
      expect((await repo.byId(id))!.completedAt, when);
      expect((await repo.byId(id))!.isDone, isTrue);

      await repo.setCompleted(id, null);
      expect((await repo.byId(id))!.isDone, isFalse);
      expect(await repo.byId(9999), isNull);
    });

    test('a merge on top of stored data keeps the completion mark', () async {
      final repo = SqliteTaskRepository(app.db);
      await repo.save([newTask()]);
      final id = (await repo.all()).single.id!;
      final when = DateTime.fromMillisecondsSinceEpoch(1791000000000);
      await repo.setCompleted(id, when);

      final merged = const TaskMerger().merge(
        existing: await repo.all(),
        incoming: const [
          ExtractedTask(
            serverTaskId: 'srv-2',
            subject: 'математика',
            title: 'Параграф 12, номери 3-8 (нагадування)',
            deadline: '2026-09-21',
            confidence: 0.7,
            sources: [SourceRef.telegram(chatId: 'class-10a', messageId: '1014')],
          ),
        ],
        now: DateTime.fromMillisecondsSinceEpoch(1792000000000),
      );
      await repo.save(merged.changed);

      final all = await repo.all();
      expect(all, hasLength(1));
      expect(all.single.completedAt, when);
      expect(all.single.sources, hasLength(3));
      expect(all.single.confidence, 0.7);
    });

    test('saving nothing changes nothing; tasks are never deleted', () async {
      final repo = SqliteTaskRepository(app.db);
      await repo.save([newTask(), newTask(subject: 'Фізика', deadline: '2026-09-30')]);
      await repo.save(const []);
      expect(await repo.all(), hasLength(2));
    });

    test('deadlineSource and a telegram-link/file source\'s traceability round-trip', () async {
      final repo = SqliteTaskRepository(app.db);
      await repo.save([
        newTask(
          deadline: '2026-09-25',
          sources: const [
            SourceRef.website(
              siteId: 'telegram:class-10a',
              pageKey: '12#L0',
              pageUrl: 'https://example.com/hw',
              origin: 'telegram_link',
              viaChatId: 'class-10a',
              viaMessageId: '12',
            ),
            SourceRef.website(
              siteId: 'telegram:class-10a',
              pageKey: '12#F0',
              origin: 'telegram_file',
              filename: 'Практична_2.docx',
              viaChatId: 'class-10a',
              viaMessageId: '12',
            ),
          ],
        ).copyWith(deadlineSource: 'timetable'),
      ]);

      final t = (await repo.all()).single;
      expect(t.deadlineSource, 'timetable');
      final link = t.sources.firstWhere((s) => s.origin == 'telegram_link');
      expect(link.pageUrl, 'https://example.com/hw');
      expect(link.viaChatId, 'class-10a');
      expect(link.viaMessageId, '12');
      final file = t.sources.firstWhere((s) => s.origin == 'telegram_file');
      expect(file.filename, 'Практична_2.docx');
      expect(file.viaMessageId, '12');
    });

    test('a plain telegram or real-website source keeps origin/filename/via as null', () async {
      final repo = SqliteTaskRepository(app.db);
      await repo.save([newTask()]); // uses the default telegram + website sources
      final t = (await repo.all()).single;
      for (final s in t.sources) {
        expect(s.origin, isNull);
        expect(s.filename, isNull);
        expect(s.viaChatId, isNull);
        expect(s.viaMessageId, isNull);
      }
    });
  });

  group('SqliteOutboxRepository', () {
    OutboxJob job({OutboxState state = OutboxState.pending, String text = 'Математика: параграф 12'}) => OutboxJob(
          state: state,
          request: {
            'protocol_version': '1.0.0',
            'telegram_messages': [
              {'chat_id': 'c1', 'message_id': '1', 'text': text},
            ],
          },
          aliases: AliasMap(
            chats: const {'c1': 'class-10a'},
            messages: {
              'c1': {'1'},
            },
          ),
          createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(1000),
        );

    test('stores the request and aliases exactly (Cyrillic intact)', () async {
      final repo = SqliteOutboxRepository(app.db);
      final added = await repo.add(job());
      expect(added.id, isNotNull);

      final back = (await repo.recent()).single;
      expect(back.id, added.id);
      expect(back.state, OutboxState.pending);
      expect(back.telegramCount, 1);
      expect(back.pageCount, 0);
      final m = (back.request['telegram_messages'] as List<dynamic>).first as Map<String, dynamic>;
      expect(m['text'], 'Математика: параграф 12');
      expect(back.aliases.chats, {'c1': 'class-10a'});
      expect(back.aliases.hasTelegram('c1', '1'), isTrue);
      expect(back.serverJobId, isNull);
    });

    test('state, job id, attempts and errors persist', () async {
      final repo = SqliteOutboxRepository(app.db);
      final added = await repo.add(job());
      await repo.update(added.copyWith(
        state: OutboxState.submitted,
        serverJobId: 'job-7',
        attempts: 2,
        lastErrorCode: 'llm_timeout',
        lastErrorMessage: 'timed out',
        updatedAt: DateTime.fromMillisecondsSinceEpoch(5000),
      ));
      final back = (await repo.recent()).single;
      expect(back.state, OutboxState.submitted);
      expect(back.serverJobId, 'job-7');
      expect(back.attempts, 2);
      expect(back.lastErrorCode, 'llm_timeout');
      expect(back.updatedAt, DateTime.fromMillisecondsSinceEpoch(5000));

      await repo.update(back.copyWith(clearServerJobId: true, clearError: true));
      final cleared = (await repo.recent()).single;
      expect(cleared.serverJobId, isNull);
      expect(cleared.lastErrorCode, isNull);
    });

    test('unfinished() returns pending/submitted jobs oldest first', () async {
      final repo = SqliteOutboxRepository(app.db);
      final a = await repo.add(job());
      final b = await repo.add(job(state: OutboxState.done));
      final c = await repo.add(job(state: OutboxState.submitted));
      final d = await repo.add(job(state: OutboxState.failed));

      expect((await repo.unfinished()).map((j) => j.id), [a.id, c.id]);
      expect((await repo.recent(limit: 2)).map((j) => j.id), [d.id, c.id]);
      expect(b.id, isNotNull);
    });
  });

  group('SqliteSettingsStore', () {
    test('defaults when nothing was saved', () async {
      final store = SqliteSettingsStore(app.db, InMemorySecretStore());
      final s = await store.load();
      expect(s.baseUrl, '');
      expect(s.token, '');
      expect(s.timezone, 'Europe/Kyiv');
      expect(s.batchByteBudget, PcSettings.defaultBatchByteBudget);
      expect(s.isConfigured, isFalse);
    });

    test('settings persist, and the token goes to the secret store only', () async {
      final secrets = InMemorySecretStore();
      final store = SqliteSettingsStore(app.db, secrets);
      await store.save(const PcSettings(
        baseUrl: ' https://pc.example.com ',
        token: 'super-secret-token',
        timezone: 'Europe/Warsaw',
        batchByteBudget: 12 * 1024,
      ));

      final loaded = await SqliteSettingsStore(app.db, secrets).load();
      expect(loaded.baseUrl, 'https://pc.example.com');
      expect(loaded.token, 'super-secret-token');
      expect(loaded.timezone, 'Europe/Warsaw');
      expect(loaded.batchByteBudget, 12 * 1024);
      expect(loaded.isConfigured, isTrue);

      final rows = await app.db.query('kv');
      expect(rows.any((r) => '${r['value']}'.contains('super-secret-token')), isFalse);
      expect(await secrets.read(SqliteSettingsStore.tokenKey), 'super-secret-token');
    });

    test('saving an empty token removes it', () async {
      final secrets = InMemorySecretStore();
      final store = SqliteSettingsStore(app.db, secrets);
      await store.save(const PcSettings(baseUrl: 'http://x:1', token: 'abc'));
      await store.save(const PcSettings(baseUrl: 'http://x:1', token: ''));
      expect(await secrets.read(SqliteSettingsStore.tokenKey), isNull);
      expect((await store.load()).token, '');
    });

    test('a keystore that refuses the token leaves the saved settings untouched', () async {
      await SqliteSettingsStore(app.db, InMemorySecretStore())
          .save(const PcSettings(baseUrl: 'http://old:1', token: 'old-token'));

      await expectLater(
        SqliteSettingsStore(app.db, _BrokenSecretStore())
            .save(const PcSettings(baseUrl: 'http://new:2', token: 'new-token')),
        throwsA(isA<StateError>()),
      );

      final rows = await app.db.query('kv', where: 'key = ?', whereArgs: ['base_url']);
      expect(rows.single['value'], 'http://old:1');
    });

    test('an unreadable keystore loads as "no token" instead of failing', () async {
      await SqliteSettingsStore(app.db, InMemorySecretStore())
          .save(const PcSettings(baseUrl: 'http://old:1', token: 'old-token'));

      final loaded = await SqliteSettingsStore(app.db, _BrokenSecretStore()).load();
      expect(loaded.baseUrl, 'http://old:1');
      expect(loaded.token, '');
      expect(loaded.isConfigured, isFalse);
    });

    test('the development plaintext secret store round-trips', () async {
      final secrets = PlaintextKvSecretStore(app.db);
      expect(await secrets.read('k'), isNull);
      await secrets.write('k', 'v1');
      await secrets.write('k', 'v2');
      expect(await secrets.read('k'), 'v2');
      await secrets.delete('k');
      expect(await secrets.read('k'), isNull);
    });
  });

  group('settings validation', () {
    test('base url', () {
      expect(validateBaseUrl(''), isNotNull);
      expect(validateBaseUrl('pc.example.com'), isNotNull);
      expect(validateBaseUrl('ftp://pc.example.com'), isNotNull);
      expect(validateBaseUrl('https://pc.example.com'), isNull);
      expect(validateBaseUrl('http://192.168.1.10:8080'), isNull);
    });

    test('base url: a dot instead of a colon before the port is caught', () {
      expect(validateBaseUrl('http://127.0.0.1.8080'), isNotNull);
      expect(validateBaseUrl('http://192.168.1'), isNotNull);
      expect(validateBaseUrl('http://300.1.1.1:8080'), isNotNull);
      expect(validateBaseUrl('http://127.0.0.1:8080'), isNull);
      expect(validateBaseUrl('http://10.0.0.5:8080/prefix'), isNull);
      expect(validateBaseUrl('http://localhost:8080'), isNull);
      expect(validateBaseUrl('http://[::1]:8080'), isNull);
      expect(validateBaseUrl('https://pc-1.example.com'), isNull);
    });

    test('token and timezone', () {
      expect(validateToken(''), isNotNull);
      expect(validateToken('has space'), isNotNull);
      expect(validateToken('токен'), isNotNull);
      expect(validateToken('abc123-_XYZ'), isNull);
      expect(validateTimezone('Europe/Kyiv'), isNull);
      expect(validateTimezone('America/Argentina/Buenos_Aires'), isNull);
      expect(validateTimezone('Kyiv time'), isNotNull);
    });
  });
}

/// A keystore that always fails, like libsecret without a Secret Service.
class _BrokenSecretStore implements SecretStore {
  @override
  Future<String?> read(String key) async => throw StateError('keyring unavailable');

  @override
  Future<void> write(String key, String value) async =>
      throw StateError('keyring unavailable');

  @override
  Future<void> delete(String key) async => throw StateError('keyring unavailable');
}
