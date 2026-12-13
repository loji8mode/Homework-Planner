import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/sqlite_collected_repository.dart';
import 'package:homework_planner/data/local/sqlite_source_repository.dart';
import 'package:homework_planner/domain/source.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Needs the system SQLite library (libsqlite3), like the other database tests.

void main() {
  final now = DateTime(2026, 9, 20, 12, 0);
  late AppDatabase app;
  late SqliteSourceRepository sources;
  late SqliteCollectedRepository collected;

  setUpAll(() {
    sqfliteFfiInit();
  });

  setUp(() async {
    app = await AppDatabase.open(factory: databaseFactoryFfi, path: inMemoryDatabasePath);
    sources = SqliteSourceRepository(app.db);
    collected = SqliteCollectedRepository(app.db);
  });

  tearDown(() => app.close());

  Future<MonitoredSource> makeSource(
    String chatId, {
    bool enabled = true,
    bool links = false,
    bool files = false,
  }) async {
    final r = await sources.upsert(type: 'telegram', externalId: chatId, displayName: 'Chat $chatId', now: now);
    if (enabled) await sources.setEnabled(r.source.id!, true);
    if (links || files) {
      await sources.setContentTypes(r.source.id!, links: links, files: files);
    }
    return (await sources.all()).firstWhere((s) => s.id == r.source.id);
  }

  group('SqliteSourceRepository content-type toggles', () {
    test('a new source starts with Messages on, Links and Files off', () async {
      final r = await sources.upsert(type: 'telegram', externalId: '1', displayName: 'x', now: now);
      expect(r.source.collectMessages, isTrue);
      expect(r.source.collectLinks, isFalse);
      expect(r.source.collectFiles, isFalse);
    });

    test('setContentTypes changes only the toggles named, leaving others alone', () async {
      final s = await makeSource('1');
      await sources.setContentTypes(s.id!, links: true);
      var updated = (await sources.all()).single;
      expect(updated.collectLinks, isTrue);
      expect(updated.collectMessages, isTrue);
      expect(updated.collectFiles, isFalse);

      await sources.setContentTypes(s.id!, messages: false, files: true);
      updated = (await sources.all()).single;
      expect(updated.collectMessages, isFalse);
      expect(updated.collectLinks, isTrue);
      expect(updated.collectFiles, isTrue);
    });

    test('re-importing (upsert) never resets the toggles the user set', () async {
      final s = await makeSource('1', links: true);
      await sources.upsert(type: 'telegram', externalId: '1', displayName: 'renamed', now: now);
      final updated = (await sources.all()).single;
      expect(updated.id, s.id); // the same row, not a new one
      expect(updated.displayName, 'renamed');
      expect(updated.collectLinks, isTrue);
      expect(updated.collectMessages, isTrue);
    });
  });

  group('SqliteCollectedRepository - message items', () {
    test('stores a message item and reads it back exactly', () async {
      final s = await makeSource('class');
      final stats = await collected.upsertMessage(
        sourceId: s.id!,
        messageId: '1',
        sentAt: DateTime(2026, 9, 20, 10, 0),
        now: now,
        text: 'Домашнє завдання',
        sender: 'Вчителька Іванова',
        replyTo: '0',
      );
      expect(stats.inserted, 1);

      final pending = await collected.pendingForEnabledSources();
      final item = pending.single;
      expect(item.kind, ItemKind.message);
      expect(item.sourceId, s.id);
      expect(item.messageId, '1');
      expect(item.itemIndex, 0);
      expect(item.text, 'Домашнє завдання');
      expect(item.sender, 'Вчителька Іванова');
      expect(item.replyTo, '0');
      expect(item.resolveState, ResolveState.resolved);
      expect(item.state, CollectedState.pending);
    });

    test('an unchanged message is left alone; an edit resets its state', () async {
      final s = await makeSource('class');
      final at = DateTime(2026, 9, 20, 10, 0);
      await collected.upsertMessage(sourceId: s.id!, messageId: '1', sentAt: at, now: now, text: 'v1');
      await collected.markQueued([(await collected.pendingForEnabledSources()).single.id!], 7);

      final same = await collected.upsertMessage(sourceId: s.id!, messageId: '1', sentAt: at, now: now, text: 'v1');
      expect(same.unchanged, 1);
      expect((await collected.countsBySource())[s.id]!.queued, 1); // still queued

      final edited = await collected.upsertMessage(sourceId: s.id!, messageId: '1', sentAt: at, now: now, text: 'v2');
      expect(edited.updated, 1);
      final counts = (await collected.countsBySource())[s.id]!;
      expect(counts.queued, 0);
      expect(counts.pending, 1);
    });

    test('pending items come only from enabled sources with Messages on', () async {
      final on = await makeSource('on');
      final off = await makeSource('off', enabled: false);
      final noMessages = await makeSource('nm');
      await sources.setContentTypes(noMessages.id!, messages: false);

      await collected.upsertMessage(sourceId: on.id!, messageId: '2', sentAt: DateTime(2026, 9, 20, 11, 0), now: now, text: 'b');
      await collected.upsertMessage(sourceId: on.id!, messageId: '1', sentAt: DateTime(2026, 9, 20, 9, 0), now: now, text: 'a');
      await collected.upsertMessage(sourceId: off.id!, messageId: '9', sentAt: DateTime(2026, 9, 20, 8, 0), now: now, text: 'c');
      await collected.upsertMessage(sourceId: noMessages.id!, messageId: '5', sentAt: DateTime(2026, 9, 20, 8, 0), now: now, text: 'd');

      final pending = await collected.pendingForEnabledSources();
      expect(pending.map((m) => m.messageId), ['1', '2']);
      expect(pending.every((m) => m.sourceId == on.id), isTrue);
    });

    test('markQueued and markJobProcessed follow the job, by item id', () async {
      final s = await makeSource('class');
      final at = DateTime(2026, 9, 20, 10, 0);
      await collected.upsertMessage(sourceId: s.id!, messageId: '1', sentAt: at, now: now, text: 'a');
      await collected.upsertMessage(sourceId: s.id!, messageId: '2', sentAt: at, now: now, text: 'b');
      await collected.upsertMessage(sourceId: s.id!, messageId: '3', sentAt: at, now: now, text: 'c');
      final all = await collected.pendingForEnabledSources();
      final ids = {for (final i in all) i.messageId: i.id!};

      await collected.markQueued([ids['1']!, ids['2']!], 11);
      await collected.markQueued([ids['3']!], 12);
      var c = (await collected.countsBySource())[s.id]!;
      expect((c.pending, c.queued, c.processed), (0, 3, 0));

      await collected.markJobProcessed(11);
      c = (await collected.countsBySource())[s.id]!;
      expect((c.pending, c.queued, c.processed), (0, 1, 2));
      expect(await collected.pendingForEnabledSources(), isEmpty);
    });

    test('deleting a source removes its items (foreign keys are enforced)', () async {
      final s = await makeSource('class');
      await collected.upsertMessage(sourceId: s.id!, messageId: '1', sentAt: DateTime(2026, 9, 20, 10, 0), now: now, text: 'a');
      await app.db.delete('sources', where: 'id = ?', whereArgs: [s.id]);
      expect(await collected.countsBySource(), isEmpty);
    });
  });

  group('SqliteCollectedRepository - link items', () {
    test('a link starts unresolved and is invisible to pendingForEnabledSources', () async {
      final s = await makeSource('class', links: true);
      await collected.upsertMessage(
        sourceId: s.id!,
        messageId: '1',
        sentAt: DateTime(2026, 9, 20, 10, 0),
        now: now,
        text: '',
        links: const [DetectedLink('https://example.com/a')],
      );
      expect(await collected.pendingForEnabledSources(), isEmpty);
      final unresolved = await collected.unresolvedForEnabledSources(kind: ItemKind.link);
      expect(unresolved, hasLength(1));
      expect(unresolved.single.url, 'https://example.com/a');
      expect(unresolved.single.itemIndex, 0);
    });

    test('unresolvedForEnabledSources respects the Links toggle and enabled flag', () async {
      final noLinks = await makeSource('a');
      final withLinks = await makeSource('b', links: true);
      final disabled = await makeSource('c', links: true, enabled: false);
      for (final s in [noLinks, withLinks, disabled]) {
        await collected.upsertMessage(
          sourceId: s.id!,
          messageId: '1',
          sentAt: DateTime(2026, 9, 20, 10, 0),
          now: now,
          text: '',
          links: const [DetectedLink('https://example.com/x')],
        );
      }
      final unresolved = await collected.unresolvedForEnabledSources(kind: ItemKind.link);
      expect(unresolved.map((i) => i.sourceId), [withLinks.id]);
    });

    test('markResolved/markUnsupported/markFailed set the right state', () async {
      final s = await makeSource('class', links: true);
      await collected.upsertMessage(
        sourceId: s.id!,
        messageId: '1',
        sentAt: DateTime(2026, 9, 20, 10, 0),
        now: now,
        text: '',
        links: const [DetectedLink('https://a'), DetectedLink('https://b'), DetectedLink('https://c')],
      );
      final items = await collected.unresolvedForEnabledSources(kind: ItemKind.link);
      final byUrl = {for (final i in items) i.url: i.id!};

      await collected.markResolved(byUrl['https://a']!, text: 'fetched text', resolvedAt: now);
      await collected.markUnsupported(byUrl['https://b']!, reason: 'not html', resolvedAt: now);
      await collected.markFailed(byUrl['https://c']!, error: 'timed out', resolvedAt: now);

      final pending = await collected.pendingForEnabledSources();
      expect(pending, hasLength(1));
      expect(pending.single.text, 'fetched text');

      final counts = (await collected.countsBySource())[s.id]!;
      expect(counts.pending, 1);
      expect(counts.unsupported, 1);
      expect(counts.failed, 1);
    });

    test('re-importing the same URL at the same position leaves a resolved link untouched', () async {
      final s = await makeSource('class', links: true);
      await collected.upsertMessage(sourceId: s.id!, messageId: '1', sentAt: DateTime(2026, 9, 20, 10, 0), now: now, text: '', links: const [DetectedLink('https://a')]);
      final id = (await collected.unresolvedForEnabledSources(kind: ItemKind.link)).single.id!;
      await collected.markResolved(id, text: 'fetched', resolvedAt: now);

      final stats = await collected.upsertMessage(sourceId: s.id!, messageId: '1', sentAt: DateTime(2026, 9, 20, 10, 0), now: now, text: '', links: const [DetectedLink('https://a')]);
      expect(stats.unchanged, 1);
      expect((await collected.countsBySource())[s.id]!.pending, 1); // still resolved+pending, not reset
    });

    test('a link edited to a different URL resets to unresolved', () async {
      final s = await makeSource('class', links: true);
      await collected.upsertMessage(sourceId: s.id!, messageId: '1', sentAt: DateTime(2026, 9, 20, 10, 0), now: now, text: '', links: const [DetectedLink('https://old')]);
      final id = (await collected.unresolvedForEnabledSources(kind: ItemKind.link)).single.id!;
      await collected.markResolved(id, text: 'fetched', resolvedAt: now);

      await collected.upsertMessage(sourceId: s.id!, messageId: '1', sentAt: DateTime(2026, 9, 20, 10, 0), now: now, text: '', links: const [DetectedLink('https://new')]);
      final unresolved = await collected.unresolvedForEnabledSources(kind: ItemKind.link);
      expect(unresolved.single.url, 'https://new');
      expect(await collected.pendingForEnabledSources(), isEmpty);
    });
  });

  group('SqliteCollectedRepository - file items', () {
    test('an already-resolved file is immediately batchable', () async {
      final s = await makeSource('class', files: true);
      await collected.upsertMessage(
        sourceId: s.id!,
        messageId: '1',
        sentAt: DateTime(2026, 9, 20, 10, 0),
        now: now,
        text: '',
        files: [
          const ResolvedFile(
            filename: 'Практична_2.docx',
            resolveState: ResolveState.resolved,
            storageKey: 'fixture',
          ),
        ],
      );
      final pending = await collected.pendingForEnabledSources();
      expect(pending, hasLength(1));
      expect(pending.single.kind, ItemKind.file);
      expect(pending.single.filename, 'Практична_2.docx');
      expect(pending.single.text, isNull);
      expect(pending.single.storageKey, 'fixture');
    });

    test('an unsupported file is stored but never batched', () async {
      final s = await makeSource('class', files: true);
      await collected.upsertMessage(
        sourceId: s.id!,
        messageId: '1',
        sentAt: DateTime(2026, 9, 20, 10, 0),
        now: now,
        text: '',
        files: [
          const ResolvedFile(
            filename: 'notes.ipynb',
            resolveState: ResolveState.unsupported,
            resolveError: 'Unsupported file type (notes.ipynb).',
          ),
        ],
      );
      expect(await collected.pendingForEnabledSources(), isEmpty);
      final counts = (await collected.countsBySource())[s.id]!;
      expect(counts.unsupported, 1);
    });

    test('a file row keeps its resolve_error, and re-importing it is a no-op', () async {
      // Regression: the SQLite upsert used to overwrite resolve_error with NULL,
      // so a failed/unsupported file never said WHY, and (because the identity
      // string includes the error) every re-import counted it as "updated".
      final s = await makeSource('class', files: true);
      Future<UpsertStats> importIt() => collected.upsertMessage(
            sourceId: s.id!,
            messageId: '1',
            sentAt: DateTime(2026, 9, 20, 10, 0),
            now: now,
            text: '',
            files: const [
              ResolvedFile(
                filename: 'hw.docx',
                resolveState: ResolveState.failed,
                resolveError: 'Cannot read the file: boom',
              ),
            ],
          );
      await importIt();
      final rows = await app.db.query('collected_items', where: 'kind = ?', whereArgs: ['file']);
      expect(rows.single['resolve_state'], 'failed');
      expect(rows.single['resolve_error'], 'Cannot read the file: boom');
      final again = await importIt();
      expect(again.updated, 0);
      expect(again.unchanged, 1);
    });

    test('two files on one message get distinct item indexes', () async {
      final s = await makeSource('class', files: true);
      await collected.upsertMessage(
        sourceId: s.id!,
        messageId: '1',
        sentAt: DateTime(2026, 9, 20, 10, 0),
        now: now,
        text: '',
        files: const [
          ResolvedFile(filename: 'a.txt', resolveState: ResolveState.resolved, storageKey: 'fixture-a'),
          ResolvedFile(filename: 'b.txt', resolveState: ResolveState.resolved, storageKey: 'fixture-b'),
        ],
      );
      final pending = await collected.pendingForEnabledSources()
        ..sort((a, b) => a.itemIndex.compareTo(b.itemIndex));
      expect(pending.map((i) => i.itemIndex), [0, 1]);
      expect(pending.map((i) => i.filename), ['a.txt', 'b.txt']);
    });
  });

  group('schema migration', () {
    test('a version-1 database upgrades to the current schema, keeping tasks and settings', () async {
      final dir = Directory.systemTemp.createTempSync('hp_migration_');
      final path = '${dir.path}/old.db';
      try {
        final old = await databaseFactoryFfi.openDatabase(
          path,
          options: OpenDatabaseOptions(
            version: 1,
            onCreate: (db, version) async {
              for (final statement in AppDatabase.schemaV1) {
                await db.execute(statement);
              }
            },
          ),
        );
        await old.insert('kv', {'key': 'base_url', 'value': 'http://old:8080'});
        await old.insert('tasks', {
          'server_task_id': 's1',
          'title': 'Параграф 12',
          'confidence': 0.5,
          'first_seen_at': 1,
          'last_seen_at': 2,
        });
        await old.close();

        final upgraded = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
        try {
          final tables = (await upgraded.db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'"))
              .map((r) => r['name'])
              .toSet();
          expect(tables, containsAll([
            'tasks', 'kv', 'sources', 'collected_items', 'timetable_slots',
          ]));
          expect(tables.contains('collected_messages'), isFalse);

          final version = await upgraded.db.rawQuery('PRAGMA user_version');
          expect(version.single['user_version'], AppDatabase.currentVersion);

          expect((await upgraded.db.query('kv', where: "key <> 'academic_plan'")).single['value'], 'http://old:8080');
          final task = (await upgraded.db.query('tasks')).single;
          expect(task['title'], 'Параграф 12');
          expect(task['deadline_source'], isNull); // new column, present, empty

          // The new pieces work end to end.
          final newSources = SqliteSourceRepository(upgraded.db);
          final newCollected = SqliteCollectedRepository(upgraded.db);
          final r = await newSources.upsert(type: 'telegram', externalId: '1', displayName: 'x', now: now);
          expect(r.created, isTrue);
          expect(r.source.collectMessages, isTrue);
          await newSources.setEnabled(r.source.id!, true);
          await newCollected.upsertMessage(
            sourceId: r.source.id!,
            messageId: '1',
            sentAt: now,
            now: now,
            text: 'hello',
          );
          expect(await newCollected.pendingForEnabledSources(), hasLength(1));
        } finally {
          await upgraded.close();
        }
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('a version-2 database with real collected_messages migrates them into collected_items', () async {
      final dir = Directory.systemTemp.createTempSync('hp_migration2_');
      final path = '${dir.path}/old.db';
      try {
        final old = await databaseFactoryFfi.openDatabase(
          path,
          options: OpenDatabaseOptions(
            version: 2,
            onCreate: (db, version) async {
              for (final statement in [...AppDatabase.schemaV1, ...AppDatabase.schemaV2]) {
                await db.execute(statement);
              }
            },
          ),
        );
        final sourceId = await old.insert('sources', {
          'type': 'telegram',
          'external_id': 'class-10a',
          'display_name': 'Клас',
          'enabled': 1,
          'created_at': 1,
        });
        await old.insert('collected_messages', {
          'source_id': sourceId,
          'message_id': '1002',
          'sender': 'Вчителька',
          'text': 'математика: параграф 12',
          'sent_at': now.millisecondsSinceEpoch,
          'state': 'processed',
          'job_id': 5,
        });
        await old.close();

        final upgraded = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
        try {
          final rows = await upgraded.db.query('collected_items');
          expect(rows, hasLength(1));
          final row = rows.single;
          expect(row['kind'], 'message');
          expect(row['item_index'], 0);
          expect(row['text'], 'математика: параграф 12');
          expect(row['resolve_state'], 'resolved');
          expect(row['state'], 'processed');
          expect(row['job_id'], 5);

          final migratedSource = (await SqliteSourceRepository(upgraded.db).all()).single;
          expect(migratedSource.collectMessages, isTrue);
          expect(migratedSource.collectLinks, isFalse);
        } finally {
          await upgraded.close();
        }
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });
}
