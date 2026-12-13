import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../diagnostics/bundle.dart';
import '../../diagnostics/diag.dart';
import '../../diagnostics/diag_event.dart';
import '../../diagnostics/diag_sinks.dart';
import '../args.dart';
import '../context.dart';
import '../runner.dart';

List<CommandSpec> diagCommands() => [
      CommandSpec(
        'diagnostics export',
        'Create a shareable diagnostic bundle (.tar.gz) and validate it',
        _export,
        options: const [
          OptionSpec('out', valueName: 'DIR', help: 'where to create the bundle (default: ~/.local/state/homework_planner/diagnostics)'),
          OptionSpec('runs', valueName: 'N', help: 'how many recent run logs to include (default 5)'),
          OptionSpec('include-names', flag: true, help: 'keep file names and chat identifiers readable (default: pseudonymised)'),
          OptionSpec('include-payloads', flag: true, help: 'SENSITIVE: add captured request/response dumps (needs --i-understand-this-is-private)'),
          OptionSpec('i-understand-this-is-private', flag: true, help: 'confirm that payload dumps contain private content'),
        ],
        description:
            'The bundle never contains the database, the Telegram export, document files, model weights, '
            'tokens, or (by default) message/document text, file names and chat names. It is validated '
            'after creation; if validation fails no archive is produced.',
        examples: const ['diagnostics export', 'diagnostics export --runs 10 --include-names'],
      ),
      CommandSpec(
        'diagnostics summary',
        'What succeeded and what failed in a stored run (last success / first failure)',
        _summary,
        db: DbAccess.none,
        positionals: const ['RUN'],
        description: 'RUN is a run id, a unique prefix, or omitted/`latest` for the newest earlier run.',
        examples: const ['diagnostics summary', 'diagnostics summary import-run-20261012'],
      ),
      CommandSpec(
        'diagnostics env',
        'Environment report only (versions, session, portal facts)',
        _env,
        db: DbAccess.none,
        examples: const ['diagnostics env'],
      ),
      CommandSpec('logs path', 'Where logs, payload dumps and bundles are stored', _logsPath,
          db: DbAccess.none, examples: const ['logs path']),
      CommandSpec(
        'logs list',
        'Stored runs, newest first',
        _logsList,
        db: DbAccess.none,
        options: const [OptionSpec('limit', valueName: 'N', help: 'default 20')],
        examples: const ['logs list'],
      ),
      CommandSpec(
        'logs show',
        'Print a stored run log in readable form',
        _logsShow,
        db: DbAccess.none,
        positionals: const ['RUN'],
        options: const [
          OptionSpec('level', valueName: 'LEVEL', allowed: ['error', 'warn', 'info', 'debug', 'trace'], help: 'minimum level (default debug)'),
          OptionSpec('stage', valueName: 'STAGE', help: 'only this stage, e.g. document_extraction'),
          OptionSpec('tail', valueName: 'N', help: 'last N events (default 200)'),
          OptionSpec('raw', flag: true, help: 'print the JSON lines unchanged'),
        ],
        examples: const ['logs show latest --level warn', 'logs show latest --stage persist_verify'],
      ),
    ];

LogLocations _locations(CliInvocation inv) =>
    LogLocations.discover(env: inv.runner.env.env, logDirOverride: inv.global.logDir);

/// Resolves `latest` / a prefix / an exact id, ignoring the run that is executing now.
String? _resolveRun(CliInvocation inv, LogLocations loc, String? arg) {
  final ids = loc.runIds().where((r) => r != inv.diag.runId).toList();
  if (ids.isEmpty) return null;
  if (arg == null || arg == 'latest') return ids.first;
  final exact = ids.where((r) => r == arg);
  if (exact.isNotEmpty) return exact.first;
  final pref = ids.where((r) => r.startsWith(arg)).toList();
  if (pref.length == 1) return pref.first;
  if (pref.length > 1) {
    throw UsageError('"$arg" matches ${pref.length} runs; be more specific:\n  ${pref.take(8).join('\n  ')}');
  }
  throw CliError('No stored run matches "$arg". Try `logs list`.', exitCode: ExitCode.usage);
}

List<Map<String, dynamic>> _readEvents(File f) {
  final out = <Map<String, dynamic>>[];
  for (final line in f.readAsLinesSync()) {
    if (line.trim().isEmpty) continue;
    try {
      out.add(jsonDecode(line) as Map<String, dynamic>);
    } on FormatException {
      // skip a damaged line (e.g. a run that was interrupted mid-write)
    }
  }
  return out;
}

String _line(Map<String, dynamic> m) {
  final ts = '${m['ts'] ?? ''}'.replaceFirst('T', ' ');
  final b = StringBuffer('${ts.length >= 23 ? ts.substring(11, 23) : ts} '
      '${'${m['level'] ?? ''}'.padRight(5)} ${m['stage']}/${m['op']}');
  if (m['result'] != null) b.write(' [${m['result']}]');
  if (m['error_code'] != null) b.write(' <${m['error_code']}>');
  b.write('  ${m['message']}');
  final ids = <String>[
    if (m['source_id'] != null) 'source=${m['source_id']}',
    if (m['item_id'] != null) 'item=${m['item_id']}',
    if (m['outbox_id'] != null) 'outbox=${m['outbox_id']}',
    if (m['job_id'] != null) 'job=${m['job_id']}',
    if (m['duration_ms'] != null) '${m['duration_ms']}ms',
  ];
  if (ids.isNotEmpty) b.write('  (${ids.join(' ')})');
  return b.toString();
}

// ---------------------------------------------------------------- commands

Future<int> _export(CliInvocation inv) async {
  final c = inv.context;
  final a = inv.args;
  final includePayloads = a.flag('include-payloads');
  if (includePayloads && !a.flag('i-understand-this-is-private')) {
    throw UsageError('--include-payloads copies PRIVATE message/document content into the bundle. '
        'Add --i-understand-this-is-private to confirm.');
  }
  final runs = a.integer('runs') ?? 5;
  if (runs < 1 || runs > 100) throw UsageError('--runs must be 1..100');
  final outDir = Directory(a.str('out') ?? c.locations.bundlesDir.path);
  final exporter = BundleExporter(
    db: c.db,
    collected: c.collected,
    diag: c.diag,
    locations: c.locations,
    projectRoot: c.projectRoot,
    now: c.now,
    skipToolProbes: c.env['HP_DIAG_SKIP_TOOLS'] == '1',
  );
  final r = await exporter.export(BundleOptions(
    outDir: outDir,
    includeNames: a.flag('include-names'),
    includePayloads: includePayloads,
    logRuns: runs,
  ));
  final o = inv.out;
  o.kv('bundle_directory', r.directory);
  o.kv('files', r.fileCount);
  if (r.archive != null) {
    o.kv('archive', r.archive);
    o.kv('archive_bytes', r.archiveBytes);
    o.kv('archive_sha256', r.archiveSha256 ?? '-');
  }
  o.kv('valid', r.valid);
  if (!r.valid) {
    o.say('\nVALIDATION FAILED - no archive was produced:');
    for (final x in r.problems) {
      o.say('  - $x');
    }
    o.set('problems', r.problems);
    return ExitCode.problems;
  }
  o.say('\nValidated: no forbidden files, no credential-like content, checksums match, archive listing '
      'matches the directory.');
  if (includePayloads) o.say('!! The bundle CONTAINS private payload dumps. Do not share it publicly.');
  return ExitCode.ok;
}

Future<int> _summary(CliInvocation inv) async {
  final loc = _locations(inv);
  final id = _resolveRun(inv, loc, inv.args.positionals.isEmpty ? null : inv.args.positionals.first);
  if (id == null) throw CliError('No stored runs found in ${loc.logsDir.path}.', exitCode: ExitCode.environment);
  final events = _readEvents(loc.jsonlFor(id));
  final s = RunSummary.fromEventMaps(id, events);
  final o = inv.out;
  o.say(s.toText());
  o.section('Stage records (events that carry a result)');
  o.table(
    ['stage/op', 'phase', 'result', 'error code'],
    [for (final r in s.stages) ['${r.stage}/${r.operation}', r.phase, r.result, r.errorCode ?? '']],
  );
  o.set('summary', s.toJson());
  o.set('stages', [for (final r in s.stages) r.toJson()]);
  return ExitCode.ok;
}

Future<int> _env(CliInvocation inv) async {
  final env = await EnvironmentCollector(projectRoot: Directory.current.path).collect();
  inv.out.say(prettyJson(env));
  inv.out.set('environment', env);
  return ExitCode.ok;
}

Future<int> _logsPath(CliInvocation inv) async {
  final loc = _locations(inv);
  inv.out.kv('logs', loc.logsDir.path);
  inv.out.kv('payloads', loc.payloadsDir.path, label: 'payload dumps (private)');
  inv.out.kv('bundles', loc.bundlesDir.path);
  return ExitCode.ok;
}

Future<int> _logsList(CliInvocation inv) async {
  final loc = _locations(inv);
  final limit = inv.args.integer('limit') ?? 20;
  final ids = loc.runIds().where((r) => r != inv.diag.runId).take(limit).toList();
  final rows = <List<Object?>>[];
  for (final id in ids) {
    final f = loc.jsonlFor(id);
    final s = RunSummary.fromEventMaps(id, _readEvents(f));
    rows.add([
      id,
      f.lengthSync(),
      s.errorCount,
      s.warnCount,
      s.firstFailure == null ? '-' : '${s.firstFailure!.stage}/${s.firstFailure!.operation}',
    ]);
  }
  inv.out.table(['run id', 'bytes', 'errors', 'warns', 'first failure'], rows);
  inv.out.set('runs', ids);
  return ExitCode.ok;
}

Future<int> _logsShow(CliInvocation inv) async {
  final loc = _locations(inv);
  final id = _resolveRun(inv, loc, inv.args.positionals.isEmpty ? null : inv.args.positionals.first);
  if (id == null) throw CliError('No stored runs found in ${loc.logsDir.path}.', exitCode: ExitCode.environment);
  final min = DiagLevel.parse(inv.args.str('level')) ?? DiagLevel.debug;
  final stage = inv.args.str('stage');
  final tail = inv.args.integer('tail') ?? 200;
  var events = _readEvents(loc.jsonlFor(id)).where((m) {
    final lvl = DiagLevel.parse('${m['level']}'.toLowerCase()) ?? DiagLevel.info;
    if (!lvl.enabledAt(min)) return false;
    if (stage != null && m['stage'] != stage) return false;
    return true;
  }).toList();
  if (events.length > tail) events = events.sublist(events.length - tail);
  inv.out.say('Run $id (${events.length} event(s) shown) - ${p.join(loc.logsDir.path, '$id.jsonl')}\n');
  for (final m in events) {
    inv.out.say(inv.args.flag('raw') ? jsonEncode(m) : _line(m));
  }
  inv.out.set('events', events);
  return ExitCode.ok;
}
