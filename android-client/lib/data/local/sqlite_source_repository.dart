import 'package:sqflite_common/sqlite_api.dart';

import '../../domain/repositories.dart';
import '../../domain/source.dart';

class SqliteSourceRepository implements SourceRepository {
  SqliteSourceRepository(this._db);

  final Database _db;

  static MonitoredSource _fromRow(Map<String, Object?> r) {
    final imported = r['last_imported_at'];
    return MonitoredSource(
      id: r['id'] as int,
      type: r['type'] as String,
      externalId: r['external_id'] as String,
      displayName: r['display_name'] as String,
      kind: r['kind'] as String?,
      enabled: (r['enabled'] as int) != 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int),
      lastImportedAt: imported == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(imported as int),
      collectMessages: (r['collect_messages'] as int) != 0,
      collectLinks: (r['collect_links'] as int) != 0,
      collectFiles: (r['collect_files'] as int) != 0,
    );
  }

  @override
  Future<List<MonitoredSource>> all() async {
    final rows = await _db.query('sources', orderBy: 'id ASC');
    return [for (final r in rows) _fromRow(r)];
  }

  @override
  Future<SourceUpsert> upsert({
    required String type,
    required String externalId,
    required String displayName,
    required DateTime now,
    String? kind,
  }) {
    return _db.transaction((txn) async {
      final existing = await txn.query(
        'sources',
        where: 'type = ? AND external_id = ?',
        whereArgs: [type, externalId],
      );
      if (existing.isEmpty) {
        final id = await txn.insert('sources', {
          'type': type,
          'external_id': externalId,
          'display_name': displayName,
          'kind': kind,
          'enabled': 0, // never monitored until the user says so
          'created_at': now.millisecondsSinceEpoch,
          'last_imported_at': now.millisecondsSinceEpoch,
        });
        final row = await txn.query('sources', where: 'id = ?', whereArgs: [id]);
        return SourceUpsert(_fromRow(row.single), true);
      }
      final id = existing.first['id'] as int;
      await txn.update(
        'sources',
        {
          'display_name': displayName,
          'kind': kind ?? existing.first['kind'],
          'last_imported_at': now.millisecondsSinceEpoch,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      final row = await txn.query('sources', where: 'id = ?', whereArgs: [id]);
      return SourceUpsert(_fromRow(row.single), false);
    });
  }

  @override
  Future<void> setEnabled(int id, bool enabled) async {
    await _db.update(
      'sources',
      {'enabled': enabled ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  @override
  Future<void> setContentTypes(
    int id, {
    bool? messages,
    bool? links,
    bool? files,
  }) async {
    final values = <String, Object?>{
      if (messages != null) 'collect_messages': messages ? 1 : 0,
      if (links != null) 'collect_links': links ? 1 : 0,
      if (files != null) 'collect_files': files ? 1 : 0,
    };
    if (values.isEmpty) return;
    await _db.update('sources', values, where: 'id = ?', whereArgs: [id]);
  }
}
