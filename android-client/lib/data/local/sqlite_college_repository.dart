import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../../domain/college.dart';

typedef CollegeFile = ({
  String identity,
  String filename,
  String? mime,
  String storageKey,
});

class SqliteCollegeRepository {
  const SqliteCollegeRepository(this.db);
  final Database db;

  // Scope zero adopts existing selections and evidence without a migration.
  static const _scopeKey = 'college_session_scope';
  static const _pausedKey = 'college_session_paused';
  static const _lastSync = 'college_last_successful_sync';

  static Future<({String prefix, bool paused})> session(DatabaseExecutor db) async {
    final values = {
      for (final row in await db.query('kv', where: 'key IN (?, ?)', whereArgs: [_scopeKey, _pausedKey]))
        row['key']: row['value'],
    };
    final scope = int.tryParse(values[_scopeKey] as String? ?? '') ?? 0;
    return (prefix: scope == 0 ? '' : 'profile-$scope:', paused: values[_pausedKey] == '1');
  }

  static String scopeFilter(String column, String prefix) => prefix.isEmpty
      ? "$column NOT GLOB 'profile-*:*'"
      : "$column GLOB '$prefix*'";

  Future<void> resume() async {
    await db.delete('kv', where: 'key = ?', whereArgs: [_pausedKey]);
  }

  Future<void> pause() => db.insert('kv', {'key': _pausedKey, 'value': '1'},
      conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> disconnect() => db.transaction((txn) async {
    final current = await session(txn);
    final next = (int.tryParse(current.prefix.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0) + 1;
    await txn.insert('kv', {'key': _scopeKey, 'value': '$next'},
        conflictAlgorithm: ConflictAlgorithm.replace);
    await txn.insert('kv', {'key': _pausedKey, 'value': '1'},
        conflictAlgorithm: ConflictAlgorithm.replace);
    await txn.delete('kv', where: 'key = ?', whereArgs: [_lastSync]);
  });

  Future<DateTime?> lastSync() async {
    final values = await db.query('kv', where: 'key = ?', whereArgs: [_lastSync]);
    final value = (values.firstOrNull?['value'] as String?) ?? '';
    final last = DateTime.tryParse(value);
    if (last != null) return last;
    final successful = (await monitors()).where((m) => m.error == null)
        .map((m) => m.checkedAt).whereType<DateTime>().toList()..sort();
    return successful.lastOrNull;
  }

  Future<void> recordSync(DateTime time) => db.insert('kv',
    {'key': _lastSync, 'value': time.toIso8601String()},
    conflictAlgorithm: ConflictAlgorithm.replace);

  Future<String> mappingKey(String target) async =>
      'college:${(await session(db)).prefix}$target';

  Future<String> _target(String target) async => (await session(db)).prefix + target;

  Future<CollegePage> scopePage(CollegePage page) async {
    final scope = await session(db);
    if (scope.prefix.isEmpty) return page;
    return CollegePage(key: scope.prefix + page.key, url: page.url,
      title: page.title, description: page.description, subject: page.subject,
      assignmentId: page.assignmentId, deadline: page.deadline,
      deadlineTime: page.deadlineTime, resources: page.resources);
  }

  Future<List<CollegeMonitor>> monitors() async {
    final scope = await session(db);
    final rows = await db.query(
      'college_monitors',
      where: scopeFilter('target', scope.prefix),
      orderBy: 'label COLLATE NOCASE',
    );
    return [
      for (final r in rows)
        CollegeMonitor(
          CollegeChoice((r['target'] as String).substring(scope.prefix.length), r['label'] as String),
          enabled: r['enabled'] == 1,
          checkedAt: r['last_checked_at'] == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(
                  r['last_checked_at'] as int,
                ),
          error: r['error'] as String?,
        ),
    ];
  }

  Future<List<CollegeSubjectLink>> homeworkSubjects() async {
    final scope = await session(db);
    final rows = await db.rawQuery("""
      SELECT m.target, m.label, p.page_key FROM college_monitors m
      LEFT JOIN college_page_monitors p ON p.target = m.target
      WHERE ${scopeFilter('m.target', scope.prefix)}
      AND (substr(m.target, ${scope.prefix.length+1}) GLOB 'assigned:[0-9]*'
        OR substr(m.target, ${scope.prefix.length+1}) GLOB '/ebook/[0-9]*')
      ORDER BY m.target, p.page_key
    """);
    final subjectId = RegExp(r'^(?:assigned:|/ebook/)[0-9]+$');
    return [
      for (final row in rows)
        if (subjectId.hasMatch((row['target'] as String).substring(scope.prefix.length)))
          (
            id: row['target'] as String,
            name: (row['label'] as String).replaceFirst('Assigned work · ', ''),
            pageKey: row['page_key'] as String?,
          ),
    ];
  }

  Future<void> monitor(CollegeChoice choice) async => db.rawInsert(
    'INSERT INTO college_monitors(target,label) VALUES (?,?) '
    'ON CONFLICT(target) DO UPDATE SET label=excluded.label,enabled=1',
    [await _target(choice.target), choice.label],
  );

  Future<void> setEnabled(String target, bool enabled) async => db.update(
    'college_monitors',
    {'enabled': enabled ? 1 : 0},
    where: 'target=?',
    whereArgs: [await _target(target)],
  );

  Future<void> checked(String target, DateTime now, String? error) async => db.update(
    'college_monitors',
    {'last_checked_at': now.millisecondsSinceEpoch, 'error': error},
    where: 'target=?',
    whereArgs: [await _target(target)],
  );

  Future<void> replaceMembership(String target, Set<String> pageKeys) async {
    target = await _target(target);
    final rows = await db.query(
      'college_page_monitors',
      columns: ['page_key'],
      where: 'target=?',
      whereArgs: [target],
    );
    await db.transaction((txn) async {
      for (final row in rows) {
        final key = row['page_key'] as String;
        if (!pageKeys.contains(key)) {
          await txn.delete(
            'college_page_monitors',
            where: 'target=? AND page_key=?',
            whereArgs: [target, key],
          );
        }
      }
    });
  }

  Future<List<CollegePageSummary>> pages(String target) async {
    target = await _target(target);
    final rows = await db.rawQuery(
      '''
      SELECT p.* FROM college_pages p
      JOIN college_page_monitors m ON m.page_key=p.page_key
      WHERE m.target=? ORDER BY p.deadline IS NULL, p.deadline, p.title
    ''',
      [target],
    );
    final files = await db.rawQuery(
      '''
      SELECT i.message_id, i.filename FROM collected_items i
      JOIN sources s ON s.id=i.source_id AND s.type='website' AND s.external_id=?
      WHERE i.kind='file' AND i.storage_key IS NOT NULL AND i.resolve_state='resolved'
    ''',
      [collegeOrigin.host],
    );
    return [
      for (final r in rows)
        CollegePageSummary(
          title: r['title'] as String,
          key: r['page_key'] as String,
          subject: r['subject'] as String?,
          url: r['url'] as String,
          deadline: r['deadline'] as String?,
          assignmentId: r['assignment_id'] as String?,
          description: r['description'] as String,
          resources: List<String>.from(
            jsonDecode(r['resources_json'] as String) as List,
          ),
          files: [
            for (final file in files)
              if (file['message_id'] == r['page_key'])
                file['filename'] as String,
          ],
        ),
    ];
  }

  /// Each page has one stable collected row, even when selected via several
  /// subjects/courses. File row identities survive changes in DOM order.
  Future<bool> save({
    required int sourceId,
    required String target,
    required CollegePage page,
    required List<CollegeFile> files,
    required Set<String> seenFiles,
    required DateTime now,
  }) => db.transaction((txn) async {
    target = (await session(txn)).prefix + target;
    final oldFiles = await txn.query(
      'collected_items',
      where: "source_id=? AND message_id=? AND kind='file'",
      whereArgs: [sourceId, page.key],
    );
    final oldByKey = {for (final row in oldFiles) row['url'] as String: row};
    final retained = <String, CollegeFile>{
      for (final file in files) file.identity: file,
    };
    // A failed network read must not discard an already retained original.
    for (final identity in seenFiles) {
      final old = oldByKey[identity];
      if (old != null &&
          !retained.containsKey(identity) &&
          old['storage_key'] is String) {
        retained[identity] = (
          identity: identity,
          filename: old['filename'] as String,
          mime: old['mime_type'] as String?,
          storageKey: old['storage_key'] as String,
        );
      }
    }
    final resources = jsonEncode([
      for (final resource in page.resources)
        '${resource.label} · ${resource.url.origin}${resource.url.path}',
    ]);
    final fileKeys = retained.keys.toList()..sort();
    final fingerprint = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              page.taskContext,
              resources,
              for (final key in fileKeys)
                [
                  key,
                  retained[key]!.filename,
                  retained[key]!.mime,
                  retained[key]!.storageKey,
                ],
            ]),
          ),
        )
        .toString();
    final previous = await txn.query(
      'college_pages',
      columns: ['fingerprint'],
      where: 'page_key=?',
      whereArgs: [page.key],
    );
    final changed =
        previous.isEmpty || previous.single['fingerprint'] != fingerprint;
    await txn.rawInsert(
      '''
      INSERT INTO college_pages(page_key,url,title,subject,description,assignment_id,deadline,deadline_time,resources_json,fingerprint)
      VALUES (?,?,?,?,?,?,?,?,?,?)
      ON CONFLICT(page_key) DO UPDATE SET url=excluded.url,title=excluded.title,subject=excluded.subject,
        description=excluded.description,assignment_id=excluded.assignment_id,deadline=excluded.deadline,
        deadline_time=excluded.deadline_time,
        resources_json=excluded.resources_json,fingerprint=excluded.fingerprint
    ''',
      [
        page.key,
        page.url.toString(),
        page.title,
        page.subject,
        page.description,
        page.assignmentId,
        page.deadline,
        page.deadlineTime,
        resources,
        fingerprint,
      ],
    );
    await txn.insert('college_page_monitors', {
      'target': target,
      'page_key': page.key,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    if (!changed) return false;
    final timestamp = now.millisecondsSinceEpoch;
    await txn.rawInsert(
      '''
      INSERT INTO collected_items(source_id,message_id,item_index,kind,sent_at,text,state)
      VALUES (?,?,0,'message',?,?,'pending')
      ON CONFLICT(source_id,message_id,kind,item_index) DO UPDATE SET
        text=excluded.text,sent_at=excluded.sent_at,state='pending',job_id=NULL
    ''',
      [sourceId, page.key, timestamp, page.taskContext],
    );
    var nextIndex = oldFiles.fold(0, (max, row) {
      final index = row['item_index'] as int;
      return index >= max ? index + 1 : max;
    });
    for (final file in retained.values) {
      final previous = oldByKey[file.identity];
      final values = <String, Object?>{
        'source_id': sourceId,
        'message_id': page.key,
        'item_index': previous?['item_index'] ?? nextIndex++,
        'kind': 'file',
        'sent_at': timestamp,
        'url': file.identity,
        'filename': file.filename,
        'mime_type': file.mime,
        'storage_key': file.storageKey,
        'resolve_state': 'resolved',
        'state': 'pending',
        'job_id': null,
      };
      if (previous == null) {
        await txn.insert('collected_items', values);
      } else {
        await txn.update(
          'collected_items',
          values,
          where: 'id=?',
          whereArgs: [previous['id']],
        );
      }
    }
    for (final entry in oldByKey.entries) {
      if (!retained.containsKey(entry.key)) {
        // Historical task evidence and the managed file remain available.
        await txn.update(
          'collected_items',
          {
            'resolve_state': 'unsupported',
            'state': 'processed',
            'job_id': null,
          },
          where: 'id=?',
          whereArgs: [entry.value['id']],
        );
      }
    }
    return true;
  });
}
