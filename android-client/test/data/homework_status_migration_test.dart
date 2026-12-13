import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/sqlite_task_repository.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/domain/task_merger.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  const evidence = SourceRef.telegram(chatId: 'demo-chat', messageId: '7');
  final now = DateTime(2026, 12, 11, 12);
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('hp_status_'));
  tearDown(() async => dir.delete(recursive: true));

  test(
    'v11 records, evidence and other data survive migration and restart',
    () async {
      final path = '${dir.path}/old.db';
      final old = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 11,
          onCreate: (db, _) async {
            for (final sql in [
              ...AppDatabase.schemaV1,
              AppDatabase.schemaV2.first,
              ...AppDatabase.schemaV3,
              ...AppDatabase.schemaV4,
              ...AppDatabase.schemaV5,
              ...AppDatabase.schemaV7,
              ...AppDatabase.schemaV8,
              ...AppDatabase.schemaV9,
              ...AppDatabase.schemaV10,
              ...AppDatabase.schemaV11,
            ]) {
              await db.execute(sql);
            }
            for (final (key, title, desc, status, completed) in [
              ('9999-lab-1', 'Практична робота', '', 'open', null),
              ('9999-lab-2', 'Здати · Лабораторна', '', 'open', null),
              ('9999-lab-3', 'Звірити · Звіт', '', 'open', null),
              (
                '9999-control',
                'Контрольна робота',
                'За графіком · зимова',
                'open',
                null,
              ),
              ('feed', 'Здати · Повідомлення', '', 'done', null),
              ('old-completed', 'Completed', '', 'open', 142),
              ('9998-lab-1', 'Unrelated Website', '', 'open', null),
            ]) {
              final id = await db.insert('tasks', {
                'server_task_id': key,
                'title': title,
                'description': desc,
                'server_status': status,
                'confidence': .7,
                'first_seen_at': 1,
                'last_seen_at': 2,
                'completed_at': completed,
              });
              if (id <= 4 || id == 7) {
                await db.insert('task_sources', {
                  'task_id': id,
                  'source_key': 'web|$id',
                  'source_type': 'website',
                  'site_id': id == 7 ? 'college.example.com' : 'tfklntu',
                  'page_url': 'https://college.example.com/demo/$id',
                });
              }
            }
            await db.insert('sources', {
              'type': 'telegram',
              'external_id': 'demo-chat',
              'display_name': 'Demo',
              'enabled': 1,
              'created_at': 1,
            });
            await db.insert('collected_items', {
              'source_id': 1,
              'message_id': '7',
              'item_index': 0,
              'kind': 'file',
              'sent_at': 1,
              'filename': 'worksheet.pdf',
              'storage_key': 'file-demo',
            });
            await db.insert('task_sources', {
              'task_id': 5,
              'source_key': 'demo-attachment',
              'source_type': 'website',
              'attachment_id': 1,
            });
            await db.insert('timetable_slots', {
              'weekday': 2,
              'start_minutes': 600,
              'subject': 'Math',
            });
            await db.insert('kv', {
              'key': 'pc_base_url',
              'value': 'http://demo.invalid',
            });
          },
        ),
      );
      final tables = [
        'tasks',
        'sources',
        'task_sources',
        'collected_items',
        'timetable_slots',
        'kv',
      ];
      final before = {
        for (final table in tables) table: await old.query(table),
      };
      await old.close();

      var app = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
      expect(await app.db.getVersion(), AppDatabase.currentVersion);
      for (final table in tables) {
        expect(
          await app.db.query(
            table,
            columns: before[table]!.first.keys.toList(),
            where: table == "kv" ? "key <> 'academic_plan'" : null,
          ),
          before[table],
        );
      }
      expect(await app.db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      var repo = SqliteTaskRepository(app.db);
      final records = await repo.all();
      expect(records.map((row) => row.personalStatus), [
        TaskPersonalStatus.needsPreparation,
        TaskPersonalStatus.readyToSubmit,
        TaskPersonalStatus.unknown,
        TaskPersonalStatus.unknown,
        TaskPersonalStatus.unknown,
        TaskPersonalStatus.unknown,
        TaskPersonalStatus.unknown,
      ]);
      expect(records[3].recordType, TaskRecordType.academicEvent);
      expect(records[4].isDone, isFalse);
      expect(records[4].sources.single.storageKey, 'file-demo');
      expect(records[5].completedAt?.millisecondsSinceEpoch, 142);
      await repo.setPersonalStatus(
        records[1].id!,
        TaskPersonalStatus.submitted,
      );
      await app.close();

      app = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
      addTearDown(app.close);
      repo = SqliteTaskRepository(app.db);
      expect(
        (await repo.byId(records[1].id!))!.personalStatus,
        TaskPersonalStatus.submitted,
      );
      expect(
        (await repo.byId(records[3].id!))!.recordType,
        TaskRecordType.academicEvent,
      );
    },
  );

  test(
    'sync with an older snapshot cannot overwrite personal choices',
    () async {
      final app = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: '${dir.path}/fresh.db',
      );
      addTearDown(app.close);
      final repo = SqliteTaskRepository(app.db);
      await repo.save([
        StoredTask(
          id: null,
          serverTaskId: 'original',
          title: 'Report',
          confidence: .5,
          sources: const [evidence],
          firstSeenAt: now,
          lastSeenAt: now,
        ),
      ]);
      final stale = (await repo.all()).single;
      final merge = const TaskMerger().merge(
        existing: [stale],
        incoming: [
          const ExtractedTask(
            serverTaskId: 'new',
            title: 'Report',
            description: 'Updated details',
            confidence: .8,
            status: ServerTaskStatus.done,
            sources: [evidence],
          ),
        ],
        now: now,
      );
      await repo.setPersonalStatus(stale.id!, TaskPersonalStatus.submitted);
      await repo.setCompleted(stale.id!, now);
      expect(merge.changed, hasLength(1));
      await repo.save(merge.changed);
      final updated = (await repo.all()).single;
      expect(updated.description, 'Updated details');
      expect(updated.sources, [evidence]);
      expect(updated.personalStatus, TaskPersonalStatus.submitted);
      expect(updated.completedAt, now);
    },
  );
}
