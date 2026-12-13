import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite_common/sqlite_api.dart';

import 'hashing.dart';

/// Read-only facts about the app database. Aggregates and identifiers only: it
/// never returns message text, extracted text, sender names, chat names, file
/// names or secrets (file names appear only as an extension, or pseudonymised).
class DbInspector {
  DbInspector(this.db, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  final Database db;
  final DateTime Function() _now;

  Future<int> userVersion() async {
    final r = await db.rawQuery('PRAGMA user_version');
    return (r.first.values.first as int?) ?? 0;
  }

  Future<String> integrityCheck() async {
    final r = await db.rawQuery('PRAGMA integrity_check');
    return r.map((e) => '${e.values.first}').join('; ');
  }

  Future<int> foreignKeyViolations() async {
    final r = await db.rawQuery('PRAGMA foreign_key_check');
    return r.length;
  }

  Future<List<String>> tableNames() async {
    final r = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name");
    return [for (final row in r) row['name']! as String];
  }

  Future<Map<String, int>> tableCounts() async {
    final out = <String, int>{};
    for (final t in await tableNames()) {
      final r = await db.rawQuery('SELECT COUNT(*) AS c FROM "$t"');
      out[t] = r.first['c']! as int;
    }
    return out;
  }

  Future<Map<String, List<String>>> columns() async {
    final out = <String, List<String>>{};
    for (final t in await tableNames()) {
      final r = await db.rawQuery('PRAGMA table_info("$t")');
      out[t] = [for (final c in r) c['name']! as String];
    }
    return out;
  }

  Future<List<String>> ddl() async {
    final r = await db.rawQuery(
        "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' ORDER BY type DESC, name");
    return [for (final row in r) (row['sql']! as String).trim()];
  }

  /// `kind / resolve_state / state` counts plus sent_at windows relative to now.
  Future<Map<String, Object?>> collectedAggregates() async {
    final groups = await db.rawQuery(
        'SELECT kind, resolve_state, state, COUNT(*) AS n, MIN(sent_at) AS first_sent, '
        'MAX(sent_at) AS last_sent FROM collected_items GROUP BY 1,2,3 ORDER BY 1,2,3');
    String? d(Object? ms) => ms is int ? DateTime.fromMillisecondsSinceEpoch(ms).toIso8601String() : null;
    final windows = <String, Object?>{};
    for (final kind in const ['message', 'link', 'file']) {
      final w = <String, int>{};
      for (final days in const [1, 7, 14, 30]) {
        final cutoff = _now().subtract(Duration(days: days)).millisecondsSinceEpoch;
        final r = await db.rawQuery(
            'SELECT COUNT(*) AS c FROM collected_items WHERE kind = ? AND sent_at >= ?', [kind, cutoff]);
        w['last_${days}d'] = r.first['c']! as int;
      }
      windows[kind] = w;
    }
    return {
      'groups': [
        for (final g in groups)
          {
            'kind': g['kind'],
            'resolve_state': g['resolve_state'],
            'state': g['state'],
            'count': g['n'],
            'first_sent': d(g['first_sent']),
            'last_sent': d(g['last_sent']),
          },
      ],
      'sent_windows_from_now': windows,
    };
  }

  /// File items grouped by (extension, mime, states, whether resolve_error /
  /// resolved_at are stored, extracted-text bucket). No file names.
  Future<List<Map<String, Object?>>> fileAggregates() async {
    final rows = await db.rawQuery(
        'SELECT filename, mime_type, resolve_state, state, resolve_error IS NOT NULL AS has_err, '
        'resolved_at IS NOT NULL AS has_resolved_at, LENGTH(text) AS text_len '
        "FROM collected_items WHERE kind = 'file'");
    final agg = <String, Map<String, Object?>>{};
    for (final r in rows) {
      final name = r['filename'] as String?;
      final dot = name == null ? -1 : name.lastIndexOf('.');
      final ext = (name != null && dot > 0 && name.length - dot <= 9)
          ? name.substring(dot + 1).toLowerCase()
          : '(none)';
      final len = (r['text_len'] as int?) ?? 0;
      final bucket = len == 0 ? '0' : len < 1000 ? '<1k' : len < 20000 ? '<20k' : '>=20k';
      final key = [ext, r['mime_type'], r['resolve_state'], r['state'], r['has_err'], r['has_resolved_at'], bucket].join('|');
      final cur = agg.putIfAbsent(key, () => {
            'ext': ext,
            'mime': r['mime_type'],
            'resolve_state': r['resolve_state'],
            'state': r['state'],
            'resolve_error_stored': r['has_err'] == 1,
            'resolved_at_stored': r['has_resolved_at'] == 1,
            'text_chars_bucket': bucket,
            'count': 0,
          });
      cur['count'] = (cur['count']! as int) + 1;
    }
    return agg.values.toList()..sort((a, b) => (b['count']! as int).compareTo(a['count']! as int));
  }

  /// Source configuration. Chat names and external ids are omitted unless
  /// [includeNames]; otherwise the external id is pseudonymised.
  Future<List<Map<String, Object?>>> sourcesConfig({bool includeNames = false}) async {
    final rows = await db.rawQuery(
        'SELECT s.id, s.type, s.external_id, s.display_name, s.kind, s.enabled, s.created_at, '
        's.last_imported_at, s.collect_messages, s.collect_links, s.collect_files, '
        '(SELECT COUNT(*) FROM collected_items i WHERE i.source_id = s.id) AS items '
        'FROM sources s ORDER BY s.id');
    String? d(Object? ms) => ms is int ? DateTime.fromMillisecondsSinceEpoch(ms).toIso8601String() : null;
    return [
      for (final r in rows)
        {
          'id': r['id'],
          'type': r['type'],
          'kind': r['kind'],
          'enabled': r['enabled'] == 1,
          'collect_messages': r['collect_messages'] == 1,
          'collect_links': r['collect_links'] == 1,
          'collect_files': r['collect_files'] == 1,
          'last_imported_at': d(r['last_imported_at']),
          'items': r['items'],
          'external_id': includeNames ? r['external_id'] : shortHash('${r['external_id']}'),
          if (includeNames) 'display_name': r['display_name'],
        },
    ];
  }

  Future<List<Map<String, Object?>>> outboxRecent({int limit = 25}) async {
    final rows = await db.rawQuery('SELECT * FROM sync_jobs ORDER BY id DESC LIMIT ?', [limit]);
    String? d(Object? ms) => ms is int ? DateTime.fromMillisecondsSinceEpoch(ms).toIso8601String() : null;
    final out = <Map<String, Object?>>[];
    for (final r in rows) {
      Map<String, dynamic> req = const {};
      try {
        req = jsonDecode(r['request_json']! as String) as Map<String, dynamic>;
      } on Object {
        // leave empty: the row is reported without request stats
      }
      final msgs = (req['telegram_messages'] as List<dynamic>?) ?? const [];
      final pages = (req['website_pages'] as List<dynamic>?) ?? const [];
      int bytes(Iterable<dynamic> xs, String k) =>
          xs.fold(0, (s, x) => s + (x is Map && x[k] is String ? utf8.encode(x[k] as String).length : 0));
      out.add({
        'id': r['id'],
        'state': r['state'],
        'attempts': r['attempts'],
        'server_job_id': r['server_job_id'],
        'created_at': d(r['created_at']),
        'updated_at': d(r['updated_at']),
        'last_error_code': r['last_error_code'],
        'last_error_message': r['last_error_message'],
        'request': {
          'current_datetime': req['current_datetime'],
          'timezone': req['timezone'],
          'telegram_messages': msgs.length,
          'telegram_text_bytes': bytes(msgs, 'text'),
          'website_pages': pages.length,
          'page_content_bytes': bytes(pages, 'content'),
          'max_page_content_bytes': pages.fold<int>(0, (m, x) {
            final n = x is Map && x['content'] is String ? utf8.encode(x['content'] as String).length : 0;
            return n > m ? n : m;
          }),
          'subject_hints': ((req['subject_hints'] as List<dynamic>?) ?? const []).length,
        },
      });
    }
    return out;
  }

  Future<Map<String, int>> outboxStateCounts() async {
    final r = await db.rawQuery('SELECT state, COUNT(*) AS n FROM sync_jobs GROUP BY state');
    return {for (final row in r) row['state']! as String: row['n']! as int};
  }

  Future<Map<String, Object?>> taskSummary() async {
    final total = (await db.rawQuery('SELECT COUNT(*) AS c FROM tasks')).first['c']! as int;
    final done = (await db.rawQuery('SELECT COUNT(*) AS c FROM tasks WHERE completed_at IS NOT NULL')).first['c']! as int;
    final noDeadline = (await db.rawQuery('SELECT COUNT(*) AS c FROM tasks WHERE deadline IS NULL')).first['c']! as int;
    final bySource = await db.rawQuery(
        "SELECT COALESCE(deadline_source, '(none)') AS s, COUNT(*) AS n FROM tasks GROUP BY 1");
    final origins = await db.rawQuery(
        "SELECT COALESCE(origin, '(none)') AS o, COUNT(*) AS n FROM task_sources GROUP BY 1");
    return {
      'total': total,
      'completed': done,
      'open': total - done,
      'without_deadline': noDeadline,
      'deadline_source': {for (final r in bySource) '${r['s']}': r['n']},
      'task_source_origin': {for (final r in origins) '${r['o']}': r['n']},
    };
  }

  /// kv rows with secret-looking keys/values hidden.
  Future<List<Map<String, Object?>>> kvEntries() async {
    final rows = await db.rawQuery('SELECT key, value FROM kv ORDER BY key');
    return [
      for (final r in rows)
        () {
          final k = r['key']! as String;
          final v = (r['value'] as String?) ?? '';
          final secret = k.startsWith('secret:') ||
              RegExp(r'token|secret|password|key', caseSensitive: false).hasMatch(k) ||
              v.length > 120;
          return <String, Object?>{
            // Never print the name of a secret slot: "secret:<name>" followed by
            // an identifier looks exactly like a credential to scanners.
            'key': k.startsWith('secret:') ? 'secret:<name hidden>' : k,
            'value': secret ? '<hidden, ${v.length} chars>' : _hostOnly(v),
          };
        }(),
    ];
  }

  static String _hostOnly(String v) {
    if (!v.contains('://')) return v;
    final u = Uri.tryParse(v);
    if (u == null || u.host.isEmpty) return '<url>';
    return '${u.scheme}://${u.host}${u.hasPort ? ':${u.port}' : ''}';
  }

  /// Everything above in one map (used by `status` and the bundle).
  Future<Map<String, Object?>> overview({bool includeNames = false}) async => {
        'user_version': await userVersion(),
        'integrity_check': await integrityCheck(),
        'foreign_key_violations': await foreignKeyViolations(),
        'table_counts': await tableCounts(),
        'sources': await sourcesConfig(includeNames: includeNames),
        'collected': await collectedAggregates(),
        'file_items': await fileAggregates(),
        'outbox_states': await outboxStateCounts(),
        'tasks': await taskSummary(),
        'kv': await kvEntries(),
      };
}

/// Absolute database path for display; separate from the open handle so callers
/// can print it before opening.
String describePath(String path) => p.absolute(path);
