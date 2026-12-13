import 'dart:convert';

import 'package:sqflite_common/sqlite_api.dart';

import '../../domain/academic_plan.dart';
import '../../domain/schedule_deadline.dart';
import '../../domain/date_utils.dart';
import '../../domain/timetable.dart';

class SqliteAcademicStore {
  const SqliteAcademicStore(this.db);
  final Database db;
  static const _plan = 'academic_plan';

  static const schema = [
    'CREATE TABLE academic_subjects (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, color INTEGER, archived INTEGER NOT NULL DEFAULT 0)',
    'CREATE TABLE academic_subject_labels (label_key TEXT PRIMARY KEY, subject_id INTEGER NOT NULL REFERENCES academic_subjects(id), label TEXT NOT NULL, position INTEGER NOT NULL)',
    'CREATE TABLE academic_subject_mappings (source_key TEXT PRIMARY KEY, subject_id INTEGER NOT NULL REFERENCES academic_subjects(id))',
    'ALTER TABLE tasks ADD COLUMN subject_id INTEGER REFERENCES academic_subjects(id)',
    'ALTER TABLE tasks ADD COLUMN schedule_reference INTEGER',
    'ALTER TABLE tasks ADD COLUMN subject_manual INTEGER NOT NULL DEFAULT 0',
    'CREATE INDEX idx_tasks_subject_id ON tasks(subject_id)',
  ];

  static Future<void> seedLegacy(DatabaseExecutor db) async {
    final names = <String, int>{};
    final rows = await db.rawQuery('''
      SELECT subject FROM timetable_slots WHERE subject IS NOT NULL
      UNION SELECT subject FROM tasks WHERE subject IS NOT NULL
      ORDER BY subject COLLATE NOCASE, subject
    ''');
    for (final row in rows) {
      final name = (row['subject'] as String).trim();
      final key = subjectKey(name);
      if (key.isEmpty || names.containsKey(key)) continue;
      final id = await db.insert('academic_subjects', {'name': name});
      await db.insert('academic_subject_labels', {
        'label_key': key,
        'subject_id': id,
        'label': name,
        'position': 0,
      });
      names[key] = id;
    }
    final tasks = await db.query(
      'tasks',
      columns: ['id', 'subject'],
      where: 'subject IS NOT NULL',
    );
    for (final row in tasks) {
      if (names[subjectKey(row['subject'] as String)] case final id?) {
        await db.update(
          'tasks',
          {'subject_id': id},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
      }
    }
    final collegeLinks = await db.rawQuery('''
      SELECT DISTINCT m.target, t.subject_id
      FROM college_page_monitors m
      JOIN task_sources s ON s.site_id = 'college.example.com' AND s.page_key = m.page_key
      JOIN tasks t ON t.id = s.task_id
      WHERE t.subject_id IS NOT NULL
    ''');
    final candidates = <String, Set<int>>{};
    for (final link in collegeLinks) {
      final target = link['target'] as String;
      if (RegExp(r'^(?:assigned:|/ebook/)\d+$').hasMatch(target)) {
        candidates.putIfAbsent(target, () => {}).add(link['subject_id'] as int);
      }
    }
    final legacyLinks = await db.rawQuery("""
      SELECT DISTINCT s.page_url, t.subject_id FROM task_sources s
      JOIN tasks t ON t.id = s.task_id
      WHERE s.source_type = 'website' AND t.subject_id IS NOT NULL
        AND s.page_url LIKE 'https://college.example.com/ebook/%'
    """);
    for (final link in legacyLinks) {
      final url = Uri.tryParse(link['page_url'] as String);
      if (url == null || !RegExp(r'^/ebook/\d+/?$').hasMatch(url.path)) {
        continue;
      }
      final target = url.path.replaceFirst(RegExp(r'/$'), '');
      candidates.putIfAbsent(target, () => {}).add(link['subject_id'] as int);
    }
    for (final entry in candidates.entries.where(
      (entry) => entry.value.length == 1,
    )) {
      await db.insert('academic_subject_mappings', {
        'source_key': 'college:${entry.key}',
        'subject_id': entry.value.single,
      });
    }
    await db.insert('kv', {
      'key': _plan,
      'value': jsonEncode(const AcademicPlan(step: 4, review: true).toJson()),
    });
  }

  Future<SubjectRegistry> registry() => readRegistry(db);

  static Future<SubjectRegistry> readRegistry(DatabaseExecutor executor) async {
    final rows = await executor.query(
      'academic_subjects',
      orderBy: 'name COLLATE NOCASE, id',
    );
    final labels = <int, List<String>>{};
    for (final row in await executor.query(
      'academic_subject_labels',
      where: 'position > 0',
      orderBy: 'position',
    )) {
      labels
          .putIfAbsent(row['subject_id'] as int, () => [])
          .add(row['label'] as String);
    }
    final mappings = {
      for (final row in await executor.query('academic_subject_mappings'))
        row['source_key'] as String: row['subject_id'] as int,
    };
    final byPage = <String, Set<int>>{};
    if (mappings.keys.any((key) => key.startsWith('college:'))) {
      for (final row in await executor.query('college_page_monitors')) {
        if (mappings['college:${row['target']}'] case final id?) {
          byPage.putIfAbsent(row['page_key'] as String, () => {}).add(id);
        }
      }
    }
    for (final entry in byPage.entries.where(
      (entry) => entry.value.length == 1,
    )) {
      mappings.putIfAbsent(
        'website:college.example.com:${entry.key}',
        () => entry.value.single,
      );
    }
    return SubjectRegistry([
      for (final row in rows)
        AcademicSubject(
          row['id'] as int,
          row['name'] as String,
          aliases: labels[row['id']] ?? const [],
          color: row['color'] as int?,
          archived: row['archived'] == 1,
        ),
    ], mappings: mappings);
  }

  Future<int> saveSubject({
    int? id,
    required String name,
    List<String> aliases = const [],
    int? color,
    bool archived = false,
  }) => db.transaction((txn) async {
    final labels = subjectLabels(name, aliases);
    if (name.trim().isEmpty ||
        labels.length > 13 ||
        labels.any((label) => utf8.encode(label).length > 180)) {
      throw ArgumentError('Invalid academic subject');
    }
    final fields = {
      'name': labels.first,
      'color': color,
      'archived': archived ? 1 : 0,
    };
    final subject = id ?? await txn.insert('academic_subjects', fields);
    if (id != null) {
      if (await txn.update(
            'academic_subjects',
            fields,
            where: 'id = ?',
            whereArgs: [id],
          ) !=
          1) {
        throw StateError('Unknown subject');
      }
      await txn.delete(
        'academic_subject_labels',
        where: 'subject_id = ?',
        whereArgs: [id],
      );
    }
    for (final (position, label) in labels.indexed) {
      await txn.insert('academic_subject_labels', {
        'label_key': subjectKey(label),
        'subject_id': subject,
        'label': label,
        'position': position,
      });
    }
    return subject;
  });

  Future<bool> removeUnusedSubject(int id) => db.transaction((txn) async {
    final plan = await readPlan(txn);
    if (plan.week.containsValue(id) ||
        plan.inactiveLegacyWeek.containsValue(id) ||
        plan.exceptions.containsValue(id)) {
      return false;
    }
    final uses = await txn.rawQuery(
      """
      SELECT 1 FROM tasks WHERE subject_id = ?
      UNION ALL SELECT 1 FROM academic_subject_mappings WHERE subject_id = ?
      LIMIT 1
    """,
      [id, id],
    );
    if (uses.isNotEmpty) return false;
    final registry = await readRegistry(txn);
    final legacy = await txn.query('timetable_slots', columns: ['subject']);
    if (legacy.any(
      (row) =>
          registry.match(row['subject'] as String?, historical: true)?.id == id,
    )) {
      return false;
    }
    await txn.delete(
      'academic_subject_labels',
      where: 'subject_id = ?',
      whereArgs: [id],
    );
    return await txn.delete(
          'academic_subjects',
          where: 'id = ?',
          whereArgs: [id],
        ) ==
        1;
  });

  Future<void> mapSource(String source, int? subjectId) async {
    if (subjectId == null) {
      await db.delete('academic_subject_mappings', where: 'source_key = ?', whereArgs: [source]);
    } else {
      await db.insert('academic_subject_mappings', {'source_key': source, 'subject_id': subjectId},
        conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<void> mapTask(
    int taskId,
    int? subjectId, {
    String? source,
    WeekAnchor? anchor,
    String? timezone,
  }) => db.transaction((txn) async {
    await txn.update(
      'tasks',
      {'subject_id': subjectId, 'subject_manual': 1},
      where: 'id = ?',
      whereArgs: [taskId],
    );
    if (timezone != null) {
      final plan = await readPlan(txn);
      await _recalculateDeadlines(txn, plan, anchor, timezone, taskId: taskId);
    }
    if (source != null) {
      if (subjectId == null) {
        await txn.delete(
          'academic_subject_mappings',
          where: 'source_key = ?',
          whereArgs: [source],
        );
      } else {
        await txn.insert('academic_subject_mappings', {
          'source_key': source,
          'subject_id': subjectId,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    }
  });

  Future<AcademicPlan> loadPlan() => readPlan(db);

  static Future<AcademicPlan> readPlan(DatabaseExecutor executor) async {
    final rows = await executor.query(
      'kv',
      where: 'key = ?',
      whereArgs: [_plan],
    );
    return rows.isEmpty
        ? const AcademicPlan()
        : AcademicPlan.fromJson(
            (jsonDecode(rows.single['value'] as String) as Map)
                .cast<String, dynamic>(),
          );
  }

  Future<void> savePlan(
    AcademicPlan plan, {
    WeekAnchor? anchor,
    String? timezone,
  }) => db.transaction((txn) async {
    await txn.insert('kv', {
      'key': _plan,
      'value': jsonEncode(plan.toJson()),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    if (timezone != null) {
      await _recalculateDeadlines(txn, plan, anchor, timezone);
    }
  });

  Future<void> _recalculateDeadlines(
    Transaction txn,
    AcademicPlan plan,
    WeekAnchor? anchor,
    String timezone, {
    int? taskId,
  }) async {
    if (!plan.adopted) return;
    final rows = await txn.query(
      'tasks',
      columns: ['id', 'subject_id', 'schedule_reference', 'schedule_intent', 'title', 'description'],
      where:
          "schedule_reference IS NOT NULL AND "
          "(deadline_source = 'timetable' OR deadline IS NULL)"
          "${taskId == null ? '' : ' AND id = ?'}",
      whereArgs: taskId == null ? null : [taskId],
    );
    for (final row in rows) {
      final from = timetableLocalTime(
        DateTime.fromMillisecondsSinceEpoch(row['schedule_reference'] as int),
        timezone,
      );
      if (from == null) continue;
      final subjectId = row['subject_id'] as int?;
      final intent = decodeScheduleIntent(row['schedule_intent']) ??
          readScheduleIntent('${row['title']}\n${row['description'] ?? ''}');
      if (intent == null && subjectId != null) continue;
      final date = subjectId == null || intent == null
          ? null
          : plan.nextDate(subjectId, from, anchor, intent: intent);
      await txn.update(
        'tasks',
        {
          'deadline': date == null ? null : formatIsoDate(date),
          'deadline_source': date == null ? null : 'timetable',
          if (intent != null) 'schedule_intent': intent.name,
        },
        where: 'id = ?',
        whereArgs: [row['id']],
      );
    }
  }
}
