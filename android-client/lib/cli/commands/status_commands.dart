import 'dart:io';

import '../../data/local/app_database.dart';
import '../../diagnostics/db_inspect.dart';
import '../../diagnostics/diag_event.dart';
import '../../diagnostics/redaction.dart';
import '../../domain/server_limits.dart';
import '../context.dart';
import '../runner.dart';

List<CommandSpec> statusCommands() => [
      CommandSpec(
        'status',
        'Application, database and settings overview (read-only)',
        _status,
        description: 'Safe to run while the GUI is open: the database is opened read-only.',
        examples: const ['status', 'status --json'],
      ),
      CommandSpec(
        'db check',
        'Schema version, migration status, integrity and foreign-key check',
        _dbCheck,
        examples: const ['db check'],
      ),
      CommandSpec(
        'db schema',
        'Print the table definitions (DDL) and columns',
        _dbSchema,
        examples: const ['db schema'],
      ),
    ];

String _migrationText(int found) {
  final expected = AppDatabase.currentVersion;
  if (found == expected) return 'up to date';
  if (found < expected) {
    return 'PENDING: the file is at v$found, this build is v$expected. The next writable open '
        '(the GUI, or any command that writes) will migrate it.';
  }
  return 'NEWER than this build (v$found > v$expected): do not write with this build.';
}

Future<int> _status(CliInvocation inv) async {
  final c = inv.context;
  final o = inv.out;
  final insp = DbInspector(c.db, now: c.now);
  final version = await insp.userVersion();
  final integrity = await insp.integrityCheck();
  final fk = await insp.foreignKeyViolations();
  final counts = await insp.tableCounts();
  final settings = await c.loadSettings();

  o.section('Application');
  o.kv('cli_version', cliVersion);
  o.kv('pc_protocol_version', ServerLimits.protocolVersion);
  o.kv('dart', Platform.version.split(' ').first);
  o.kv('cwd', Directory.current.path);
  o.kv('log_dir', c.locations.logsDir.path);

  o.section('Database');
  o.kv('path', c.dbPath);
  o.kv('size_bytes', File(c.dbPath).existsSync() ? File(c.dbPath).lengthSync() : 0);
  o.kv('mode', c.readOnly ? 'read-only' : 'read-write');
  o.kv('schema_version', version);
  o.kv('schema_expected', AppDatabase.currentVersion);
  o.kv('migration', _migrationText(version));
  o.kv('integrity_check', integrity);
  o.kv('foreign_key_violations', fk);

  o.section('Row counts');
  o.table(['table', 'rows'], [for (final e in counts.entries) [e.key, e.value]]);
  o.set('table_counts', counts);

  final agg = await insp.collectedAggregates();
  o.section('Collected items (kind / resolve_state / state)');
  final groups = (agg['groups'] as List<Object?>).cast<Map<String, Object?>>();
  if (groups.isEmpty) {
    o.say('(none)');
  } else {
    o.table(
      ['kind', 'resolve_state', 'state', 'count', 'last sent'],
      [
        for (final g in groups)
          [g['kind'], g['resolve_state'], g['state'], g['count'], g['last_sent'] ?? '-'],
      ],
    );
  }
  o.set('collected', agg);

  final outbox = await insp.outboxStateCounts();
  o.section('Outbox (sync jobs)');
  o.say(outbox.isEmpty ? '(none)' : outbox.entries.map((e) => '${e.key}: ${e.value}').join(', '));
  o.set('outbox_states', outbox);

  final tasks = await insp.taskSummary();
  o.section('Tasks');
  o.say('total ${tasks['total']}, open ${tasks['open']}, completed ${tasks['completed']}, '
      'without deadline ${tasks['without_deadline']}');
  o.set('tasks', tasks);

  o.section('Settings (secrets are never shown)');
  o.kv('base_url', Redactor.text(settings.baseUrl));
  o.kv('timezone', settings.timezone);
  o.kv('batch_byte_budget', settings.batchByteBudget);
  o.kv('token', settings.token.isEmpty ? 'NOT SET' : 'set (hidden)');
  o.kv('configured', settings.isConfigured);

  final bad = integrity != 'ok' || fk > 0 || version > AppDatabase.currentVersion;
  if (bad) {
    c.diag.error(DiagStage.dbOpen, 'status', 'database health check failed',
        errorCode: DiagCode.dbSchemaMismatch,
        data: {'integrity': integrity, 'fk_violations': fk, 'version': version});
  }
  return bad ? ExitCode.problems : ExitCode.ok;
}

Future<int> _dbCheck(CliInvocation inv) async {
  final c = inv.context;
  final o = inv.out;
  final insp = DbInspector(c.db, now: c.now);
  final version = await insp.userVersion();
  final integrity = await insp.integrityCheck();
  final fk = await insp.foreignKeyViolations();
  o.kv('path', c.dbPath);
  o.kv('schema_version', version);
  o.kv('schema_expected', AppDatabase.currentVersion);
  o.kv('migration', _migrationText(version));
  o.kv('integrity_check', integrity);
  o.kv('foreign_key_violations', fk);
  final cols = await insp.columns();
  final missing = <String>[];
  const expectedCols = {
    'collected_items': ['resolve_state', 'resolve_error', 'resolved_at', 'state', 'job_id', 'text'],
    'sources': ['collect_messages', 'collect_links', 'collect_files'],
    'tasks': ['deadline_source'],
    'task_sources': ['origin', 'filename', 'via_chat_id', 'via_message_id'],
  };
  expectedCols.forEach((table, want) {
    for (final w in want) {
      if (!(cols[table]?.contains(w) ?? false)) missing.add('$table.$w');
    }
  });
  o.kv('missing_columns', missing.isEmpty ? 'none' : missing.join(', '));
  o.set('missing_columns_list', missing);
  final ok = integrity == 'ok' && fk == 0 && missing.isEmpty && version == AppDatabase.currentVersion;
  if (!ok) {
    c.diag.error(DiagStage.dbOpen, 'db_check', 'database check found problems',
        errorCode: DiagCode.dbSchemaMismatch,
        data: {'integrity': integrity, 'fk': fk, 'missing_columns': missing, 'version': version});
  }
  o.say(ok ? '\nOK' : '\nPROBLEMS FOUND');
  return ok ? ExitCode.ok : ExitCode.problems;
}

Future<int> _dbSchema(CliInvocation inv) async {
  final insp = DbInspector(inv.context.db, now: inv.context.now);
  final ddl = await insp.ddl();
  for (final d in ddl) {
    inv.out.say('$d;\n');
  }
  inv.out.set('ddl', ddl);
  inv.out.set('columns', await insp.columns());
  return ExitCode.ok;
}
