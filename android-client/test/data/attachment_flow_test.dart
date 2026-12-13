import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/attachment_store.dart';
import 'package:homework_planner/data/local/sqlite_collected_repository.dart';
import 'package:homework_planner/data/local/sqlite_source_repository.dart';
import 'package:homework_planner/data/local/sqlite_task_repository.dart';
import 'package:homework_planner/data/local/sqlite_timetable_repository.dart';
import 'package:homework_planner/data/remote/result_validator.dart';
import 'package:homework_planner/data/sources/telegram_export_parser.dart';
import 'package:homework_planner/domain/alias_map.dart';
import 'package:homework_planner/domain/batch_planner.dart';
import 'package:homework_planner/domain/collected_item.dart';
import 'package:homework_planner/domain/source.dart';
import 'package:homework_planner/domain/task_merger.dart';
import 'package:homework_planner/domain/timetable.dart';
import 'package:homework_planner/services/batch_input_adapter.dart';
import 'package:homework_planner/services/telegram_import_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Map<String, dynamic> result(List<String> ids, {bool website = false}) => {
  'protocol_version': '1.1.0', 'job_id': 'job', 'status': 'completed',
  'tasks': [{
    'task_id': 't1', 'title': 'Practical work 2', 'confidence': 0.8,
    'sources': [website
        ? {'source_type': 'website', 'website_id': 'w1'}
        : {'source_type': 'telegram', 'chat_id': 'c1', 'message_id': '12'}],
    'attachment_ids': ids,
  }],
};

void main() {
  final now = DateTime(2026, 11, 9, 12);
  final validator = const ResultValidator();
  late Directory dir;
  setUp(() async {
    sqfliteFfiInit();
    dir = await Directory.systemTemp.createTemp('attachment_flow_');
  });
  tearDown(() => dir.delete(recursive: true));

  test('v5 fixture upgrades with file body, task and timetable intact', () async {
    final path = '${dir.path}/old.db';
    final old = await databaseFactoryFfi.openDatabase(path, options: OpenDatabaseOptions(
      version: 5,
      onCreate: (db, _) async {
        for (final sql in [
          ...AppDatabase.schemaV1, AppDatabase.schemaV2.first, ...AppDatabase.schemaV3,
          ...AppDatabase.schemaV4, ...AppDatabase.schemaV5,
        ]) {
          await db.execute(sql);
        }
        await db.execute("INSERT INTO tasks (server_task_id,title,confidence,first_seen_at,last_seen_at,completed_at) VALUES ('t','Existing',1,1,1,1)");
        await db.execute("INSERT INTO timetable_slots (weekday,start_minutes,subject) VALUES (1,600,'Math')");
        await db.execute("INSERT INTO sources (type,external_id,display_name,enabled,created_at,collect_files) VALUES ('telegram','old','Old',1,0,1)");
        await db.execute("INSERT INTO collected_items (source_id,message_id,item_index,kind,sent_at,text) VALUES (1,'1',0,'file',0,'old document body')");
      },
    ));
    await old.close();
    final migrated = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
    addTearDown(migrated.close);
    expect((await migrated.db.rawQuery('PRAGMA user_version')).single.values.single, AppDatabase.currentVersion);
    expect((await SqliteTaskRepository(migrated.db).all()).single.isDone, isTrue);
    final timetable = SqliteTimetableRepository(migrated.db);
    final existing = (await timetable.all()).single;
    expect((existing.id, existing.weekday, existing.startMinutes, existing.subject, existing.weeks),
        (1, 1, 600, 'Math', LessonWeeks.every));
    expect(await timetable.loadAnchor(), isNull);
    expect((await migrated.db.query('collected_items')).single['text'], 'old document body');
    expect(await SqliteCollectedRepository(migrated.db).pendingForEnabledSources(), isEmpty);
  });

  test('reply, two originals, privacy, stable re-import and task retention', () async {
    final path = '${dir.path}/test.db';
    final app = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
    addTearDown(app.close);
    final store = AttachmentStore.forDatabase(path);
    final sources = SqliteSourceRepository(app.db);
    final collected = SqliteCollectedRepository(app.db);
    final repo = SqliteTaskRepository(app.db);
    final importer = TelegramImportService(
      sources: sources, collected: collected, attachmentStore: store, now: () => now,
    );
    final export = await Directory('${dir.path}/export').create();
    final pdf = await File('${export.path}/work.pdf').writeAsString('PRIVATE_DOCUMENT_BODY');
    await File('${export.path}/work.doc').writeAsString('PRIVATE_LEGACY_BODY');
    Future<void> import(String filename) => importer.importChats([
      ParsedChat(externalId: 'real-private-chat', name: 'Class', kind: 'group', messages: [
        ParsedMessage(messageId: '11', text: 'Complete Practical work 2.', sentAt: now),
        ParsedMessage(messageId: '12', text: 'Use these worksheets.', sentAt: now, replyTo: '11',
          files: [
            DetectedFile(path: 'work.pdf', filename: filename, mimeType: 'application/pdf'),
            const DetectedFile(path: 'work.doc', filename: 'work.doc'),
            const DetectedFile(path: '(File not included)', filename: 'missing.pdf'),
          ]),
      ]),
    ], lastDays: 2, exportDirPath: export.path);
    await import('work.pdf');
    final source = (await sources.all()).single;
    await sources.setContentTypes(source.id!, files: true, messages: false);
    final pending = await collected.pendingForEnabledSources();
    expect(pending, hasLength(2));
    final input = buildBatchInputs(pending, {source.id!: source.externalId});
    expect(input.itemIdByTelegramKey, isEmpty);
    final batch = const BatchPlanner(byteBudget: 2048).plan(
      telegram: input.telegram, pages: input.pages, now: now, timezone: 'Europe/Kyiv', subjectHints: [],
    ).single;
    final wire = jsonEncode(batch.request);
    expect(utf8.encode(wire).length, lessThan(2048));
    expect(wire, contains('Complete Practical work 2.'));
    for (final private in ['PRIVATE_DOCUMENT_BODY', 'PRIVATE_LEGACY_BODY', dir.path,
        'real-private-chat', pending.first.storageKey!]) {
      expect(wire, isNot(contains(private)));
    }
    expect(wire, contains('"attachments":[{"id":"a1","filename":"work.pdf"'));
    final aliases = AliasMap.fromJson(jsonDecode(jsonEncode(batch.aliases.toJson())));
    final incoming = validator.validate(result(['a1', 'a2']), expectedJobId: 'job', aliases: aliases);
    expect(() => validator.validate(result(['a3']), expectedJobId: 'job', aliases: aliases),
        throwsA(isA<InvalidResultException>()));
    expect(() => validator.validate(result(['a1', 'a1']), expectedJobId: 'job', aliases: aliases),
        throwsA(isA<InvalidResultException>()));

    await repo.save(const TaskMerger().merge(existing: [], incoming: incoming, now: now).changed);
    var task = (await repo.all()).single;
    await repo.setCompleted(task.id!, now);
    await import('renamed.pdf');
    await pdf.delete();
    task = (await repo.all()).single;
    final attached = task.sources.singleWhere((s) => s.filename == 'renamed.pdf');
    expect(attached.attachmentId, pending.first.id);
    expect(await store.file(attached.storageKey!).readAsString(), 'PRIVATE_DOCUMENT_BODY');
    await import('renamed.pdf'); // A later export without bytes keeps the retained copy.
    expect((await repo.all()).single.sources.singleWhere((s) => s.attachmentId == attached.attachmentId).storageKey,
        attached.storageKey);
    expect(task.isDone, isTrue);
    await app.db.delete('tasks', where: 'id = ?', whereArgs: [task.id]);
    expect(await app.db.query('task_sources'), isEmpty);
    expect(await store.file(attached.storageKey!).exists(), isTrue);
  });

  test('the prompt target accounts for metadata and preserves an atomic parent', () {
    final longText = 'я' * 10000;
    const planner = BatchPlanner(byteBudget: 2048);
    final batches = planner.plan(
      telegram: [],
      pages: [
        WebPageItem(siteId: 'site', pageKey: 'lesson', content: longText,
          fetchedAt: now, attachments: const [
            AttachmentCandidate(7, filename: 'work.pdf'),
            AttachmentCandidate(8, filename: 'reference.doc'),
          ]),
        WebPageItem(siteId: 'site', pageKey: 'legacy', content: longText, fetchedAt: now),
      ],
      now: now, timezone: 'Europe/Kyiv', subjectHints: [],
    );
    expect(batches, hasLength(2));
    final modern = batches.singleWhere((b) => b.aliases.attachments.isNotEmpty);
    final legacy = batches.singleWhere((b) => b.aliases.attachments.isEmpty);
    expect(modern.aliases.attachments, hasLength(2));
    expect(utf8.encode(jsonEncode(modern.request)).length, lessThan(2250));
    expect(utf8.encode(jsonEncode(legacy.request)).length, greaterThan(20000));
    expect(legacy.request['protocol_version'], '1.0.0');
  });

  test('website parent uses the same contract and forbids unrelated ids', () {
    final batch = const BatchPlanner().plan(
      telegram: [TelegramItem(chatId: 'x', messageId: '12', text: 'Other work', timestamp: now,
          attachments: const [AttachmentCandidate(3, filename: 'other.pdf')])],
      pages: [WebPageItem(siteId: 'site', pageKey: 'lesson', content: 'Complete Practical work 2.',
          fetchedAt: now, attachments: const [AttachmentCandidate(7, filename: '/private/work.pdf')])],
      now: now, timezone: 'Europe/Kyiv', subjectHints: [],
    ).single;
    expect(jsonEncode(batch.request), isNot(contains('/private/')));
    final tasks = validator.validate(result(['a2'], website: true), expectedJobId: 'job', aliases: batch.aliases);
    expect(tasks.single.sources.last.attachmentId, 7);
    expect(tasks.single.sources.last.origin, 'website_file');
    expect(() => validator.validate(result(['a1'], website: true),
        expectedJobId: 'job', aliases: batch.aliases), throwsA(isA<InvalidResultException>()));
  });
}
