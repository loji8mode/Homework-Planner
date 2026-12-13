import 'package:sqflite_common/sqlite_api.dart';

import '../../domain/repositories.dart';
import '../../domain/task.dart';
import '../../domain/schedule_deadline.dart';

class SqliteTaskRepository implements TaskRepository {
  SqliteTaskRepository(this._db);

  final Database _db;

  @override
  Future<List<StoredTask>> all() async {
    final rows = await _db.query('tasks', orderBy: 'id ASC');
    final sourceRows = await _sources();
    final byTask = <int, List<SourceRef>>{};
    for (final r in sourceRows) {
      byTask.putIfAbsent(r['task_id'] as int, () => <SourceRef>[]).add(_source(r));
    }
    return [
      for (final r in rows) _task(r, byTask[r['id'] as int] ?? const <SourceRef>[]),
    ];
  }

  @override
  Future<StoredTask?> byId(int id) async {
    final rows = await _db.query('tasks', where: 'id = ?', whereArgs: [id]);
    if (rows.isEmpty) return null;
    final sources = await _sources(taskId: id);
    return _task(rows.first, [for (final s in sources) _source(s)]);
  }

  Future<List<Map<String, Object?>>> _sources({int? taskId}) async {
    final args = taskId == null ? null : [taskId];
    final where = taskId == null ? '' : 'WHERE s.task_id = ? ';
    final columns = await _db.rawQuery('PRAGMA table_info(task_sources)');
    if (!columns.any((column) => column['name'] == 'attachment_id')) {
      return _db.rawQuery('SELECT s.* FROM task_sources s ${where}ORDER BY s.id', args);
    }
    return _db.rawQuery(
    'SELECT s.*, i.storage_key, i.filename AS attachment_filename '
    'FROM task_sources s LEFT JOIN collected_items i ON i.id = s.attachment_id '
    '${where}ORDER BY s.id', args,
    );
  }

  @override
  Future<void> save(List<StoredTask> tasks) async {
    await _db.transaction((txn) async {
      for (final t in tasks) {
        await saveOne(txn, t);
      }
    });
  }

  static Future<int> saveOne(Transaction txn, StoredTask task) async {
    final values = _toRow(task);
    final int id;
    if (task.id == null) {
      if (task.subjectManual) values['subject_manual'] = 1;
      id = await txn.insert('tasks', values);
    } else {
      id = task.id!;
      // A sync batch can hold a snapshot from before the student's last edit.
      values.remove('personal_status');
      // A previously saved identity (including an explicit correction) wins.
      if (task.subjectId == null) values.remove('subject_id');
      if (task.subjectId != null) {
        final stored = await txn.query('tasks', columns: ['subject_id', 'subject_manual'], where: 'id = ?', whereArgs: [id]);
        if (stored.firstOrNull?['subject_id'] != null || stored.firstOrNull?['subject_manual'] == 1) {
          values.remove('subject_id');
        }
      }
      values.remove('completed_at');
      values.remove('record_type');
      await txn.update('tasks', values, where: 'id = ?', whereArgs: [id]);
    }
    await txn.delete('task_sources', where: 'task_id = ?', whereArgs: [id]);
    await addEvidence(txn, id, task.sources);
    return id;
  }

  static Future<void> addEvidence(Transaction txn, int taskId, List<SourceRef> sources) async {
    for (final source in sources) {
      await txn.insert(
        'task_sources',
        _sourceRow(taskId, source, await _existingAttachment(txn, source.attachmentId)),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
  }

  static Future<StoredTask?> byEvidence(Transaction txn, String key) async {
    final rows = await txn.rawQuery('''
      SELECT t.* FROM tasks t JOIN task_sources s ON s.task_id = t.id
      WHERE s.source_key = ? ORDER BY t.id LIMIT 1
    ''', [key]);
    if (rows.isEmpty) return null;
    final sources = await txn.rawQuery('''
      SELECT s.*, i.storage_key, i.filename AS attachment_filename
      FROM task_sources s LEFT JOIN collected_items i ON i.id = s.attachment_id
      WHERE s.task_id = ? ORDER BY s.id
    ''', [rows.single['id']]);
    return _task(rows.single, sources.map(_source).toList());
  }

  @override
  Future<void> setCompleted(int id, DateTime? completedAt) async {
    await _db.update(
      'tasks',
      {'completed_at': completedAt?.millisecondsSinceEpoch},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  @override
  Future<void> setPersonalStatus(int id, TaskPersonalStatus status) async {
    await _db.update(
      'tasks',
      {'personal_status': status.name},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  static Map<String, Object?> _toRow(StoredTask t) => {
        'server_task_id': t.serverTaskId,
        'subject': t.subject,
        'subject_id': t.subjectId,
        'schedule_reference': t.scheduleReference,
        if (t.scheduleIntent != null) 'schedule_intent': t.scheduleIntent!.name,
        'title': t.title,
        'description': t.description,
        'deadline': t.deadline,
        'deadline_source': t.deadlineSource,
        'server_priority': t.serverPriority?.name,
        'server_status': t.serverStatus?.name,
        'confidence': t.confidence,
        'completed_at': t.completedAt?.millisecondsSinceEpoch,
        'personal_status': t.personalStatus.name,
        'record_type': t.recordType.name,
        'first_seen_at': t.firstSeenAt.millisecondsSinceEpoch,
        'last_seen_at': t.lastSeenAt.millisecondsSinceEpoch,
      };

  static Future<int?> _existingAttachment(Transaction txn, int? id) async {
    if (id == null) return null;
    final rows = await txn.query('collected_items', columns: ['id'],
        where: "id = ? AND kind = 'file' AND storage_key IS NOT NULL", whereArgs: [id]);
    return rows.isEmpty ? null : id;
  }

  static Map<String, Object?> _sourceRow(int taskId, SourceRef s, int? attachmentId) => {
        'attachment_id': attachmentId,
        'task_id': taskId,
        'source_key': s.key,
        'source_type': s.type,
        'chat_id': s.chatId,
        'message_id': s.messageId,
        'site_id': s.siteId,
        'page_key': s.pageKey,
        'page_url': s.pageUrl,
        'assignment_id': s.assignmentId,
        'origin': s.origin,
        'filename': s.filename,
        'via_chat_id': s.viaChatId,
        'via_message_id': s.viaMessageId,
      };

  static SourceRef _source(Map<String, Object?> r) => SourceRef(
        type: r['source_type'] as String,
        chatId: r['chat_id'] as String?,
        messageId: r['message_id'] as String?,
        siteId: r['site_id'] as String?,
        pageKey: r['page_key'] as String?,
        pageUrl: r['page_url'] as String?,
        assignmentId: r['assignment_id'] as String?,
        origin: r['origin'] as String?,
        filename: (r['attachment_filename'] ?? r['filename']) as String?,
        attachmentId: r['attachment_id'] as int?,
        storageKey: r['storage_key'] as String?,
        viaChatId: r['via_chat_id'] as String?,
        viaMessageId: r['via_message_id'] as String?,
      );

  static DateTime _time(Object? ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms as int);

  static StoredTask _task(Map<String, Object?> r, List<SourceRef> sources) {
    final completed = r['completed_at'];
    return StoredTask(
      id: r['id'] as int,
      serverTaskId: r['server_task_id'] as String,
      subject: r['subject'] as String?,
      subjectId: r['subject_id'] as int?,
        subjectManual: r['subject_manual'] == 1,
      scheduleReference: r['schedule_reference'] as int?,
      scheduleIntent: decodeScheduleIntent(r['schedule_intent']),
      title: r['title'] as String,
      description: r['description'] as String?,
      deadline: r['deadline'] as String?,
      deadlineSource: r['deadline_source'] as String?,
      serverPriority: TaskPriority.parse(r['server_priority']),
      serverStatus: ServerTaskStatus.parse(r['server_status']),
      confidence: (r['confidence'] as num).toDouble(),
      sources: sources,
      completedAt: completed == null ? null : _time(completed),
      personalStatus: TaskPersonalStatus.parse(r['personal_status']),
      recordType: TaskRecordType.parse(r['record_type']),
      firstSeenAt: _time(r['first_seen_at']),
      lastSeenAt: _time(r['last_seen_at']),
    );
  }
}
