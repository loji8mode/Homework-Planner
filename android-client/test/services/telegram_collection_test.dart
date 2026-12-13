import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/attachment_store.dart';
import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/data/local/sqlite_collected_repository.dart';
import 'package:homework_planner/data/local/sqlite_source_repository.dart';
import 'package:homework_planner/data/local/sqlite_task_repository.dart';
import 'package:homework_planner/data/local/sqlite_telegram_inbox.dart';
import 'package:homework_planner/data/sources/telegram_client.dart';
import 'package:homework_planner/domain/alias_map.dart';
import 'package:homework_planner/domain/collected_item.dart';
import 'package:homework_planner/domain/repositories.dart';
import 'package:homework_planner/domain/telegram_inbox.dart';
import 'package:homework_planner/presentation/app_controller.dart';
import 'package:homework_planner/presentation/telegram_page.dart';
import 'package:homework_planner/services/collection_service.dart';
import 'package:homework_planner/services/sync_service.dart';
import 'package:homework_planner/services/telegram_account.dart';
import 'package:homework_planner/services/telegram_collection.dart';
import 'package:homework_planner/services/telegram_import_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/fakes.dart';

const _chat = -123;
final _now = DateTime.utc(2026, 11, 10, 12);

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
  @override
  Future<String?> readConfig() async =>
      jsonEncode({'id': 42, 'hash': 'fake', 'key': 'fake'});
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
  final pages = <int>[];
  String? chatList = 'chatListMain';

  TelegramJson chatSnapshot() => {
    '@type': 'chat',
    'id': _chat,
    'title': 'Study group',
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
        return {'id': 52};
      case 'getChat':
        return chatSnapshot();
      case 'loadChats':
        throw const TelegramClientError(404);
      case 'getChatHistory':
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

void main() {
  sqfliteFfiInit();

  testWidgets('chat picker does not resurrect a deleted saved monitor', (
    tester,
  ) async {
    late _History client;
    late TelegramAccount account;
    late TelegramCollection collection;
    late SqliteTelegramInbox inbox;
    await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp('chat-picker-');
      addTearDown(() => directory.delete(recursive: true));
      final db = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: inMemoryDatabasePath,
      );
      addTearDown(db.close);
      client = _History(File('${directory.path}/unused'));
      account = TelegramAccount(
        storage: _PrivateStorage(directory.path),
        clientFactory: () => client,
      );
      addTearDown(account.dispose);
      inbox = SqliteTelegramInbox(db.db, SqliteSourceRepository(db.db));
      await inbox.select(52, _chat, 'Study group', true);
      collection = TelegramCollection(
        account: account,
        inbox: inbox,
        attachments: AttachmentStore.forDatabase(
          '${directory.path}/fixture.db',
        ),
        now: () => _now,
      );
      addTearDown(collection.dispose);
      await account.connect();
      await _until(() => collection.accountId == 52 && !collection.syncing);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: TelegramChatsPage(account: account, collection: collection),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Study group'), findsOneWidget);

    await tester.runAsync(() async {
      client.stream.add({
        '@type': 'updateChatRemovedFromList',
        'chat_id': _chat,
        'chat_list': {'@type': 'chatListMain'},
      });
      await _until(() => account.chats.isEmpty);
      expect((await inbox.monitors(52)).single.enabled, isTrue);
    });
    await tester.pumpAndSettle();
    expect(find.text('Study group'), findsNothing);
    expect(find.text('No matching chats'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'removed chats stop syncing and keep their saved settings and history',
    () async {
      final db = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: inMemoryDatabasePath,
      );
      addTearDown(db.close);
      final directory = await Directory.systemTemp.createTemp('chat-removal-');
      addTearDown(() => directory.delete(recursive: true));
      final client = _History(File('${directory.path}/unused'))
        ..chatList = null
        ..history[1] = _message(1, 'Fixture message');
      final account = TelegramAccount(
        storage: _PrivateStorage(directory.path),
        clientFactory: () => client,
      );
      addTearDown(account.dispose);
      final inbox = SqliteTelegramInbox(db.db, SqliteSourceRepository(db.db));
      await inbox.select(52, _chat, 'Study group', true);
      final saved = (await inbox.monitors(52)).single;
      await inbox.put(
        saved.sourceId,
        NativeTelegramMessage(
          id: 1,
          sent: _now.millisecondsSinceEpoch ~/ 1000,
          edited: 0,
          text: 'Fixture message',
        ),
      );
      final collection = TelegramCollection(
        account: account,
        inbox: inbox,
        attachments: AttachmentStore.forDatabase(
          '${directory.path}/fixture.db',
        ),
        now: () => _now,
      );
      addTearDown(collection.dispose);
      await account.connect();
      await _until(() => collection.accountId == 52 && !collection.syncing);
      expect(account.chatListed(_chat), isFalse);
      expect(account.chats, isEmpty);
      expect(collection.monitors, isEmpty);
      expect(client.pages, isEmpty);

      client.stream.add({
        '@type': 'updateChatAddedToList',
        'chat_id': _chat,
        'chat_list': {'@type': 'chatListArchive'},
      });
      await _until(() => collection.monitors.isNotEmpty);
      await collection.refresh();
      expect(client.pages, isNotEmpty);
      client.pages.clear();

      client.stream.add({
        '@type': 'updateChatRemovedFromList',
        'chat_id': _chat,
        'chat_list': {'@type': 'chatListArchive'},
      });
      await _until(() => collection.monitors.isEmpty);
      await collection.refresh();
      expect(client.pages, isEmpty);
      expect((await inbox.monitors(52)).single.enabled, isTrue);
      expect((await inbox.messages(account: 52)).single.messageId, '1');
    },
  );

  test(
    'monitor settings export includes only chat selections and switches',
    () async {
      final db = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: inMemoryDatabasePath,
      );
      addTearDown(db.close);
      final inbox = SqliteTelegramInbox(db.db, SqliteSourceRepository(db.db));
      await inbox.select(52, -123, 'Study group', true);
      await inbox.select(53, -456, 'Other group', false);
      final selected = (await inbox.monitors(52)).single;
      await inbox.downloadFiles(selected.sourceId, true);
      await inbox.put(
        selected.sourceId,
        const NativeTelegramMessage(
          id: 15,
          sent: 123,
          edited: 0,
          text: 'Private fixture body',
        ),
      );
      final export = await inbox.exportMonitorSettings();
      expect(jsonDecode(export), {
        'version': 1,
        'telegram_monitors': [
          {
            'account_id': 52,
            'chat_id': -123,
            'title': 'Study group',
            'enabled': true,
            'download_attachments': true,
          },
          {
            'account_id': 53,
            'chat_id': -456,
            'title': 'Other group',
            'enabled': false,
            'download_attachments': false,
          },
        ],
      });
      expect((await inbox.monitors(52)).single.count, 1);
    },
  );

  for (final restrictHistory in [false, true]) {
    test(
      restrictHistory
          ? 'incremental overlap respects the selected history start'
          : 'initial history has no automatic seven-day cutoff',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'telegram-lookback-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final path = '${directory.path}/temporary.db';
        final db = await AppDatabase.open(
          factory: databaseFactoryFfi,
          path: path,
        );
        addTearDown(db.close);
        final client = _History(File('${directory.path}/unused'))
          ..history.addAll({
            1: _message(1, 'Older than the initial window')
              ..['date'] =
                  _now
                      .subtract(const Duration(days: 8))
                      .millisecondsSinceEpoch ~/
                  1000,
            2: _message(2, 'Inside the initial window'),
          });
        final account = TelegramAccount(
          storage: _PrivateStorage(directory.path),
          clientFactory: () => client,
        );
        final inbox = SqliteTelegramInbox(db.db, SqliteSourceRepository(db.db));
        if (restrictHistory) {
          await inbox.setHistoryStart(
            52,
            _now.subtract(const Duration(days: 7)),
          );
        }
        final collection = TelegramCollection(
          account: account,
          inbox: inbox,
          attachments: AttachmentStore.forDatabase(path),
          now: () => _now,
        );
        addTearDown(collection.dispose);
        await account.connect();
        await _until(() => collection.accountId == 52 && !collection.syncing);
        await collection.monitor(
          const TelegramChat(_chat, 'Study group', 'Group'),
          true,
        );
        await _until(() => !collection.syncing);
        expect(
          (await inbox.messages(account: 52))
              .map((message) => message.messageId),
          unorderedEquals([if (!restrictHistory) '1', '2']),
        );

        client.history[3] = _message(3, 'Arrived since the previous sync');
        await collection.refresh();
        await collection.refresh();
        expect(
          (await inbox.messages(account: 52))
              .map((message) => message.messageId),
          unorderedEquals([if (!restrictHistory) '1', '2', '3']),
        );
      },
    );
  }

  test('monitored history paginates, edits converge, files are local and restart deduplicates', () async {
    final directory = await Directory.systemTemp.createTemp(
      'telegram-collection-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final path = '${directory.path}/temporary.db';
    var database = await AppDatabase.open(
      factory: databaseFactoryFfi,
      path: path,
    );
    final private = await Directory('${directory.path}/session').create();
    final original = await File('${private.path}/fake.pdf')
        .writeAsString('fixture');
    final store = AttachmentStore.forDatabase(path);
    final client = _History(original)
      ..history.addAll({
        1: _message(1, 'Original instructions'),
        2: _message(2, 'Protected', savable: false),
        3: _message(3, 'Read the worksheet', reply: 1, file: true),
        4: _message(4, 'Another assignment'),
      });
    TelegramCollection openCollection(AppDatabase db) {
      final account = TelegramAccount(
        storage: _PrivateStorage(private.path),
        clientFactory: () => client,
      );
      final inbox = SqliteTelegramInbox(db.db, SqliteSourceRepository(db.db));
      final collection = TelegramCollection(
        account: account,
        inbox: inbox,
        attachments: store,
        now: () => _now,
      );
      unawaited(account.connect());
      return collection;
    }

    var collection = openCollection(database);
    await _until(() => collection.accountId == 52 && !collection.syncing);
    expect(client.pages, isEmpty);
    await collection.monitor(
      const TelegramChat(_chat, 'Study group', 'Group'),
      true,
    );
    await _until(
      () => !collection.syncing && collection.monitors.single.count == 3,
    );
    expect(client.pages.length, greaterThan(1));
    var items = await collection.inbox.messages(account: 52);
    expect(items.map((m) => m.messageId), unorderedEquals(['1', '3', '4']));
    final caption = items.singleWhere((m) => m.messageId == '3');
    expect(caption.replyContext, 'Original instructions');
    expect(caption.attachments.single.storageKey, isNull);
    expect(client.downloads, 0);
    final initialFileId = caption.attachments.single.id;
    expect(
      await collection.downloadAttachment(caption, initialFileId + 100),
      isNull,
    );
    expect(client.downloads, 0);
    expect(
      await collection.downloadAttachment(caption, initialFileId),
      isNotNull,
    );
    expect(collection.monitors.single.downloadFiles, isFalse);
    expect(client.downloads, 1);
    await collection.downloadFiles(collection.monitors.single, true);
    await _until(() => !collection.syncing && client.downloads == 1);
    items = await collection.inbox.messages(account: 52);
    final retained = items
        .singleWhere((m) => m.messageId == '3')
        .attachments
        .single;
    expect(retained.id, initialFileId);
    expect(await store.file(retained.storageKey!).readAsString(), 'fixture');
    final h = Harness();
    final sourceRepo = SqliteSourceRepository(database.db);
    final collected = SqliteCollectedRepository(database.db);
    final tasks = SqliteTaskRepository(database.db);
    final controller = AppController(
      settingsStore: h.settingsStore,
      taskRepo: tasks,
      outboxRepo: h.outbox,
      sync: h.service,
      apiFactory: (_) => h.api,
      sourceRepo: sourceRepo,
      collectedRepo: collected,
      timetableRepo: InMemoryTimetableRepository(),
      importService: TelegramImportService(
        sources: sourceRepo,
        collected: collected,
        attachmentStore: store,
      ),
      collectionService: CollectionService(collected: collected),
      now: () => _now,
    );
    await controller.init();
    await controller.createInboxTask(
      items.singleWhere((m) => m.messageId == '3'),
      title: 'Read the worksheet',
      subject: 'Mathematics',
      deadline: '2026-11-12',
      attachmentIds: {retained.id},
    );
    final task = (await tasks.all()).single;
    expect(task.deadlineSource, 'manual');
    expect(task.deadline, '2026-11-12');
    expect(task.sources.first.messageId, '3');
    expect(task.sources.last.storageKey, retained.storageKey);
    controller.dispose();
    client.history[1] = _message(1, 'Updated instructions', edit: 10);
    client.history[5] = _message(5, 'New message');
    client.stream.add({
      '@type': 'updateMessageContent',
      'chat_id': _chat,
      'message_id': 1,
    });
    await _until(
      () => !collection.syncing && collection.monitors.single.count == 4,
    );
    items = await collection.inbox.messages(account: 52);
    expect(items.length, 4);
    expect(
      items.singleWhere((m) => m.messageId == '1').text,
      'Updated instructions',
    );
    expect(items.singleWhere((m) => m.messageId == '1').edited, isTrue);
    expect(await collection.inbox.messages(account: 53), isEmpty);
    collection.dispose();
    await database.close();
    database = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
    collection = openCollection(database);
    await _until(() => collection.accountId == 52 && !collection.syncing);
    await collection.refresh();
    expect((await collection.inbox.messages(account: 52)).length, 4);
    expect(client.downloads, 1);
    await collection.monitor(
      const TelegramChat(_chat, 'Study group', 'Group'),
      false,
    );
    client.history[6] = _message(6, 'Must remain outside inbox');
    await collection.refresh();
    expect((await collection.inbox.messages(account: 52)).length, 4);
    collection.dispose();
    await database.close();
  });

  test('blocks legacy Telegram message and link jobs while leaving a college batch eligible', () async {
    final h = Harness();
    final api = h.api;
    final service = SyncService(
      settings: h.settingsStore,
      outbox: h.outbox,
      tasks: h.tasks,
      apiFactory: (_) => api,
    );
    for (final (request, aliases) in [
      (
        <String, dynamic>{
          'telegram_messages': [
            {'text': 'private message'},
          ],
        },
        const AliasMap(),
      ),
      (
        <String, dynamic>{
          'website_pages': [
            {'content': 'private file metadata'},
          ],
        },
        const AliasMap(
          websites: {
            'w1': WebRef(
              siteId: 'telegram:chat',
              pageKey: '1',
              origin: 'telegram_link',
            ),
          },
        ),
      ),
    ]) {
      await h.outbox.add(
        OutboxJob(
          state: OutboxState.pending,
          request: request,
          aliases: aliases,
          createdAt: _now,
          updatedAt: _now,
        ),
      );
    }
    expect((await service.syncPending()).outcome, SyncOutcome.needsAttention);
    expect(api.submitted, isEmpty);
    expect(
      (await h.outbox.recent()).map((j) => j.lastErrorCode),
      everyElement('telegram_local_only'),
    );
    expect(
      await service.enqueue(
        telegram: [
          TelegramItem(
            chatId: 'private',
            messageId: '5',
            text: 'private body',
            timestamp: _now,
          ),
        ],
        pages: [
          WebPageItem(
            siteId: 'college.invalid',
            pageKey: '1',
            content: 'College worksheet',
            fetchedAt: _now,
          ),
        ],
      ),
      1,
    );
    final outgoing = (await h.outbox.unfinished()).single.request;
    expect(outgoing.containsKey('telegram_messages'), isFalse);
    expect(jsonEncode(outgoing), contains('College worksheet'));
    expect(jsonEncode(outgoing), isNot(contains('private')));
  });

  for (final version in [9, 10]) {
    test('v$version to v11 keeps existing inbox, exports and tasks', () async {
      final directory = await Directory.systemTemp.createTemp(
        'telegram-migration-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/v$version.db';
      final initial = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: version,
          onCreate: (db, _) async {
            for (final statement in [
              ...AppDatabase.schemaV1,
              AppDatabase.schemaV2.first,
              ...AppDatabase.schemaV3,
              ...AppDatabase.schemaV4,
              ...AppDatabase.schemaV5,
              ...AppDatabase.schemaV7,
              ...AppDatabase.schemaV8,
              ...AppDatabase.schemaV9,
              if (version == 10) ...AppDatabase.schemaV10,
            ]) {
              await db.execute(statement);
            }
          },
        ),
      );
      final sources = SqliteSourceRepository(initial);
      final source = await sources.upsert(
        type: 'telegram',
        externalId: 'old',
        displayName: 'Export',
        now: _now,
      );
      await SqliteCollectedRepository(initial).upsertMessage(
        sourceId: source.source.id!,
        messageId: '7',
        sentAt: _now,
        now: _now,
        text: 'Previously imported',
      );
      await initial.execute(
        "INSERT INTO tasks (server_task_id,title,confidence,first_seen_at,last_seen_at,completed_at) VALUES ('fixture','Completed',1,1,1,1)",
      );
      if (version == 10) {
        final native = SqliteTelegramInbox(initial, sources);
        await native.select(52, _chat, 'Native fixture', true);
        await native.put(
          (await native.monitors(52)).single.sourceId,
          NativeTelegramMessage(
            id: 15,
            sent: _now.millisecondsSinceEpoch ~/ 1000,
            edited: 0,
            text: 'Existing native item',
          ),
        );
      }
      await initial.close();
      final db = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: path,
      );
      expect(await db.db.getVersion(), AppDatabase.currentVersion);
      final inbox = SqliteTelegramInbox(db.db, SqliteSourceRepository(db.db));
      final messages = await inbox.messages(account: 52);
      expect(
        messages.map((item) => item.text),
        unorderedEquals([
          'Previously imported',
          if (version == 10) 'Existing native item',
        ]),
      );
      expect(await inbox.monitors(52), hasLength(version == 10 ? 1 : 0));
      expect((await SqliteTaskRepository(db.db).all()).single.isDone, isTrue);
      expect(await db.db.query('telegram_detection_queue'), isEmpty);
      expect(await db.db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      await db.close();
    });
  }
}
