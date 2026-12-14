import 'dart:convert';

import 'package:sqflite_common/sqlite_api.dart';

import '../../domain/alias_map.dart';
import '../../domain/repositories.dart';

class SqliteOutboxRepository implements OutboxRepository {
  SqliteOutboxRepository(this._db);

  final Database _db;

  static Map<String, Object?> _toRow(OutboxJob j) => {
    'state': j.state.name,
    'request_json': jsonEncode(j.request),
    'aliases_json': jsonEncode(j.aliases.toJson()),
    'server_job_id': j.serverJobId,
    'attempts': j.attempts,
    'last_error_code': j.lastErrorCode,
    'last_error_message': j.lastErrorMessage,
    'created_at': j.createdAt.millisecondsSinceEpoch,
    'updated_at': j.updatedAt.millisecondsSinceEpoch,
  };

  static OutboxJob _fromRow(Map<String, Object?> r) {
    final state = OutboxState.values.firstWhere(
      (s) => s.name == r['state'],
      orElse: () => OutboxState.failed,
    );
    return OutboxJob(
      id: r['id'] as int,
      state: state,
      request: jsonDecode(r['request_json'] as String) as Map<String, dynamic>,
      aliases: AliasMap.fromJson(
        jsonDecode(r['aliases_json'] as String) as Map<String, dynamic>,
      ),
      serverJobId: r['server_job_id'] as String?,
      attempts: r['attempts'] as int,
      lastErrorCode: r['last_error_code'] as String?,
      lastErrorMessage: r['last_error_message'] as String?,
      createdAt: DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(r['updated_at'] as int),
    );
  }

  Future<({Map<String, int> counts, DateTime? last})> statistics() async {
    final rows = await _db.rawQuery("""
      SELECT state, COUNT(*) AS total, MAX(updated_at) AS updated
      FROM sync_jobs GROUP BY state
    """);
    final last =
        rows.where((row) => row['state'] == 'done').firstOrNull?['updated']
            as int?;
    return (
      counts: {
        for (final row in rows) row['state'] as String: row['total'] as int,
      },
      last: last == null ? null : DateTime.fromMillisecondsSinceEpoch(last),
    );
  }

  @override
  Future<OutboxJob> add(OutboxJob job) async {
    final id = await _db.insert('sync_jobs', _toRow(job));
    return job.copyWith(id: id);
  }

  @override
  Future<void> update(OutboxJob job) async {
    await _db.update(
      'sync_jobs',
      _toRow(job),
      where: 'id = ?',
      whereArgs: [job.id],
    );
  }

  @override
  Future<List<OutboxJob>> unfinished() async {
    final rows = await _db.query(
      'sync_jobs',
      where: 'state IN (?, ?)',
      whereArgs: [OutboxState.pending.name, OutboxState.submitted.name],
      orderBy: 'id ASC',
    );
    return [for (final r in rows) _fromRow(r)];
  }

  @override
  Future<List<OutboxJob>> forDocument(String group) async {
    final rows = await _db.query('sync_jobs',
      where:"json_extract(aliases_json, '\$.document_group') = ?",
      whereArgs:[group], orderBy:'id ASC');
    return [for (final row in rows) _fromRow(row)];
  }

  @override
  Future<List<OutboxJob>> recent({int limit = 20}) async {
    final rows = await _db.query('sync_jobs', orderBy: 'id DESC', limit: limit);
    return [for (final r in rows) _fromRow(r)];
  }
}
