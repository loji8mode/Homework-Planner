import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common/sqlite_api.dart';

import '../data/local/app_database.dart';
import '../domain/repositories.dart';
import '../domain/server_limits.dart';
import 'db_inspect.dart';
import 'diag.dart';
import 'diag_event.dart';
import 'diag_sinks.dart';
import 'eligibility.dart';
import 'hashing.dart';
import 'redaction.dart';

/// Runs an external command and returns its first [maxLines] lines of output, or
/// a marker if it is missing / slow. Never throws.
Future<String> runTool(
  String exe,
  List<String> args, {
  Duration timeout = const Duration(seconds: 8),
  int maxLines = 6,
  String? workingDirectory,
}) async {
  try {
    final r = await Process.run(exe, args, workingDirectory: workingDirectory).timeout(timeout);
    final out = '${r.stdout}${r.stderr}'.trim();
    return out.split('\n').take(maxLines).join('\n');
  } on ProcessException {
    return '<not installed>';
  } on TimeoutException {
    return '<timed out>';
  } on Object catch (e) {
    return '<error: ${e.runtimeType}>';
  }
}

/// Versions and session facts. Facts about the environment only; no secrets
/// (display / D-Bus values are reduced to "is it set").
class EnvironmentCollector {
  EnvironmentCollector({required this.projectRoot, this.skipToolProbes = false});

  final String projectRoot;

  /// Skip running external tools (flutter, g++, ...): used by tests.
  final bool skipToolProbes;

  Future<Map<String, Object?>> collect() async {
    final env = Platform.environment;
    final flutterBin = skipToolProbes ? null : await _flutterBinary();
    return {
      'collected_at': isoWithOffset(DateTime.now()),
      'dart': Platform.version,
      'os': '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
      'uname': await runTool('uname', ['-a']),
      'os_release': await _osRelease(),
      'locale': env['LANG'],
      'cwd': Directory.current.path,
      'project_root': projectRoot,
      'tools': skipToolProbes
          ? {'skipped': true}
          : {
        'flutter': flutterBin == null
            ? '<not found in the pinned SDK or PATH>'
            : await runTool(flutterBin, ['--no-version-check', '--suppress-analytics', '--version'],
                timeout: const Duration(seconds: 60)),
        'fvm': await runTool('fvm', ['--version']),
        'g++': await runTool('g++', ['--version'], maxLines: 1),
        'cmake': await runTool('cmake', ['--version'], maxLines: 1),
        'git': await runTool('git', ['--version']),
        'sqlite3_cli': await runTool('sqlite3', ['--version']),
      },
      'app': {
        'db_schema_version_expected': AppDatabase.currentVersion,
        'pc_protocol_version': ServerLimits.protocolVersion,
        'packages': _lockVersions(),
      },
      'session_and_portal': await _portalFacts(env),
    };
  }

  Future<String?> _flutterBinary() async {
    final pinned = File(p.join(projectRoot, '.fvm', 'flutter_sdk', 'bin', 'flutter'));
    if (pinned.existsSync()) return pinned.path;
    final which = await runTool('which', ['flutter'], maxLines: 1);
    return which.startsWith('/') ? which : null;
  }

  Future<String> _osRelease() async {
    try {
      final f = File('/etc/os-release');
      if (!f.existsSync()) return '<n/a>';
      final keep = f
          .readAsLinesSync()
          .where((l) => l.startsWith('PRETTY_NAME=') || l.startsWith('ID=') || l.startsWith('VERSION_ID='));
      return keep.join('; ');
    } on Object {
      return '<unreadable>';
    }
  }

  Map<String, String> _lockVersions() {
    final out = <String, String>{};
    try {
      final lock = File(p.join(projectRoot, 'pubspec.lock'));
      if (!lock.existsSync()) return {'pubspec.lock': '<not found>'};
      const wanted = {
        'archive', 'file_picker', 'file_picker_linux', 'http', 'path', 'sqflite',
        'sqflite_common', 'sqflite_common_ffi', 'sqlite3', 'flutter_secure_storage',
        'flutter_secure_storage_linux', 'dbus',
      };
      String? current;
      for (final line in lock.readAsLinesSync()) {
        final m = RegExp(r'^  ([A-Za-z0-9_]+):$').firstMatch(line);
        if (m != null) {
          current = m.group(1);
          continue;
        }
        final v = RegExp(r'^    version: "(.+)"$').firstMatch(line);
        if (v != null && current != null && wanted.contains(current)) out[current] = v.group(1)!;
      }
    } on Object {
      // ignore: best effort
    }
    return out;
  }

  /// Distinguishes a GUI / XDG-portal problem from an app problem: records ONLY
  /// whether display variables are set, never their values.
  Future<Map<String, Object?>> _portalFacts(Map<String, String> env) async {
    final userEnv = await runTool('systemctl', ['--user', 'show-environment'],
        maxLines: 400, timeout: const Duration(seconds: 8));
    bool userHas(String k) => RegExp('^$k=', multiLine: true).hasMatch(userEnv);
    final gtk = await runTool('systemctl', ['--user', 'is-active', 'xdg-desktop-portal-gtk'], maxLines: 1);
    final front = await runTool('systemctl', ['--user', 'is-active', 'xdg-desktop-portal'], maxLines: 1);
    return {
      'xdg_session_type': env['XDG_SESSION_TYPE'],
      'xdg_current_desktop': env['XDG_CURRENT_DESKTOP'],
      'shell_has_DISPLAY': (env['DISPLAY'] ?? '').isNotEmpty,
      'shell_has_WAYLAND_DISPLAY': (env['WAYLAND_DISPLAY'] ?? '').isNotEmpty,
      'user_systemd_has_DISPLAY': userHas('DISPLAY'),
      'user_systemd_has_XAUTHORITY': userHas('XAUTHORITY'),
      'user_systemd_has_WAYLAND_DISPLAY': userHas('WAYLAND_DISPLAY'),
      'xdg_desktop_portal': front,
      'xdg_desktop_portal_gtk': gtk,
      'note': 'The CLI never uses a folder picker, so these only matter for the GUI.',
    };
  }
}

class BundleOptions {
  const BundleOptions({
    required this.outDir,
    this.includeNames = false,
    this.includePayloads = false,
    this.logRuns = 5,
  });

  final Directory outDir;

  /// Keep file names and chat identifiers readable (default: pseudonymised).
  final bool includeNames;

  /// Copy payload dumps (PRIVATE message / document content) into the bundle.
  final bool includePayloads;
  final int logRuns;
}

class BundleResult {
  const BundleResult({
    required this.directory,
    required this.archive,
    required this.fileCount,
    required this.archiveBytes,
    required this.archiveSha256,
    required this.problems,
  });

  final String directory;
  final String? archive;
  final int fileCount;
  final int archiveBytes;
  final String? archiveSha256;

  /// Validation failures. Empty means the bundle passed every check.
  final List<String> problems;
  bool get valid => problems.isEmpty;
}

/// Builds a shareable diagnostic bundle. It NEVER includes: the database, Telegram
/// exports, document binaries, model weights, tokens, or (by default) message /
/// document text, real file names or chat names.
class BundleExporter {
  BundleExporter({
    required this.db,
    required this.collected,
    required this.diag,
    required this.locations,
    required this.projectRoot,
    DateTime Function()? now,
    this.skipToolProbes = false,
  }) : _now = now ?? DateTime.now;

  final Database db;
  final CollectedRepository collected;
  final Diag diag;
  final LogLocations locations;
  final String projectRoot;
  final DateTime Function() _now;
  final bool skipToolProbes;

  static const _forbiddenExt = [
    '.db', '.sqlite', '.sqlite3', '.gguf', '.safetensors', '.docx', '.doc', '.pdf', '.pem', '.key',
  ];

  Future<BundleResult> export(BundleOptions o) async {
    // Name the folder from the REAL clock (not --now) and never reuse an existing one.
    final base = p.join(o.outDir.path, 'hp-diag-${_stamp(DateTime.now())}');
    var dir = Directory(base);
    for (var n = 1; dir.existsSync(); n++) {
      dir = Directory('$base-$n');
    }
    final timer = diag.start(DiagStage.diagnostics, 'bundle', message: 'building bundle in ${dir.path}');
    ensurePrivateDir(o.outDir);
    dir.createSync(recursive: true);
    Directory(p.join(dir.path, 'logs')).createSync();

    final env = await EnvironmentCollector(projectRoot: projectRoot, skipToolProbes: skipToolProbes).collect();
    _json(dir, 'environment.json', env);

    final inspector = DbInspector(db, now: _now);
    final overview = await inspector.overview(includeNames: o.includeNames);
    _json(dir, 'database.json', overview);
    final outbox = await inspector.outboxRecent(limit: 40);
    _json(dir, 'sync_jobs.json', outbox);

    final elig = await explainEligibility(db, collected);
    _json(dir, 'eligibility.json', {
      'reason_counts': elig.reasonCounts,
      'explainer_consistent_with_repository': elig.consistent,
      'only_explainer': elig.onlyExplainer,
      'only_repository': elig.onlyRepository,
      'items_by_reason': {
        for (final reason in elig.reasonCounts.keys)
          reason: [for (final i in elig.items) if (i.reason == reason) i.itemId],
      },
    });

    final runIds = locations.runIds().take(o.logRuns).toList();
    final summaries = <RunSummary>[];
    final argvByRun = <String, String>{};
    for (final id in runIds) {
      final file = locations.jsonlFor(id);
      if (!file.existsSync()) continue;
      final sanitized = <String>[];
      final events = <Map<String, dynamic>>[];
      final names = <String>{};
      for (final line in file.readAsLinesSync()) {
        if (line.trim().isEmpty) continue;
        try {
          final m = jsonDecode(line) as Map<String, dynamic>;
          events.add(m);
          final fn = (m['data'] is Map ? (m['data'] as Map)['file_name'] : null);
          if (fn is String) names.add(fn);
          if (m['stage'] == DiagStage.cli && m['op'] == 'start') {
            final a = m['data'] is Map ? (m['data'] as Map)['argv'] : null;
            if (a is List) argvByRun[id] = a.join(' ');
          }
        } on FormatException {
          // skip a damaged line
        }
      }
      for (final m in events) {
        sanitized.add(jsonEncode(sanitizeEvent(m, includeNames: o.includeNames, fileNames: names)));
      }
      File(p.join(dir.path, 'logs', '$id.jsonl')).writeAsStringSync('${sanitized.join('\n')}\n');
      summaries.add(RunSummary.fromEventMaps(id, events));
    }
    _json(dir, 'runs_summary.json', [for (final s in summaries) s.toJson()]);

    if (o.includePayloads) {
      for (final id in runIds) {
        final pd = locations.payloadDirFor(id);
        if (!pd.existsSync()) continue;
        final target = Directory(p.join(dir.path, 'PRIVATE_payloads', id))..createSync(recursive: true);
        for (final f in pd.listSync().whereType<File>()) {
          f.copySync(p.join(target.path, p.basename(f.path)));
        }
      }
    }

    File(p.join(dir.path, 'repro_commands.md')).writeAsStringSync(_repro(argvByRun));
    File(p.join(dir.path, 'SUMMARY.md')).writeAsStringSync(
        _summaryMarkdown(o, env, overview, outbox, elig, summaries));

    _manifest(dir);
    final problems = await _validate(dir, includePayloads: o.includePayloads);

    String? archive;
    int bytes = 0;
    String? sha;
    if (problems.isEmpty) {
      archive = '${dir.path}.tar.gz';
      final r = await Process.run('tar', ['-czf', archive, '-C', o.outDir.path, p.basename(dir.path)]);
      if (r.exitCode != 0) {
        problems.add('tar failed: ${r.stderr}');
        archive = null;
      } else {
        restrictFilePermissions(archive);
        final list = await Process.run('tar', ['-tzf', archive]);
        final entries = '${list.stdout}'.split('\n').where((l) => l.isNotEmpty && !l.endsWith('/')).length;
        final onDisk = dir.listSync(recursive: true).whereType<File>().length;
        if (list.exitCode != 0 || entries != onDisk) {
          problems.add('archive listing has $entries files, the directory has $onDisk');
        }
        bytes = File(archive).lengthSync();
        sha = (await runTool('sha256sum', [archive], maxLines: 1)).split(' ').first;
      }
    }

    if (problems.isEmpty) {
      timer.ok('bundle valid', data: {'archive': archive, 'bytes': bytes, 'sha256': sha});
    } else {
      timer.fail(DiagCode.internalError, 'bundle validation failed', data: {'problems': problems});
    }
    return BundleResult(
      directory: dir.path,
      archive: archive,
      fileCount: dir.listSync(recursive: true).whereType<File>().length,
      archiveBytes: bytes,
      archiveSha256: sha,
      problems: problems,
    );
  }

  /// Applies the sharing policy to one stored event. Visible for tests.
  static Map<String, dynamic> sanitizeEvent(
    Map<String, dynamic> event, {
    required bool includeNames,
    Set<String> fileNames = const {},
  }) {
    var text = jsonEncode(event);
    if (!includeNames) {
      for (final name in fileNames) {
        // Replace the JSON-escaped form of the name wherever it appears.
        final escaped = jsonEncode(name);
        final inner = escaped.substring(1, escaped.length - 1);
        text = text.replaceAll(inner, pseudonymFileName(name));
      }
    }
    final m = jsonDecode(text) as Map<String, dynamic>;
    final data = m['data'];
    if (data is Map<String, dynamic> && !includeNames) {
      final ext = data['external_id'];
      if (ext is String) data['external_id'] = shortHash(ext);
      data.remove('display_name');
      data.remove('chat_name');
    }
    return (Redactor.value(m) as Map).cast<String, dynamic>();
  }

  // ----------------------------------------------------------- validation

  Future<List<String>> _validate(Directory dir, {required bool includePayloads}) async {
    final problems = <String>[];
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      final rel = p.relative(f.path, from: dir.path);
      final lower = rel.toLowerCase();
      if (_forbiddenExt.any(lower.endsWith) || lower.endsWith('result.json')) {
        problems.add('forbidden file in bundle: $rel');
      }
      if (rel.startsWith('PRIVATE_payloads') && !includePayloads) {
        problems.add('payload dump present without opt-in: $rel');
      }
      if (rel.startsWith('PRIVATE_payloads')) continue; // opted-in content is not secret-scanned
      final text = f.readAsStringSync();
      final hits = Redactor.findSecrets(text);
      if (hits.isNotEmpty) problems.add('credential-like content ($hits) in $rel');
    }
    final manifest = File(p.join(dir.path, 'MANIFEST.sha256'));
    final r = await Process.run('sha256sum', ['-c', '--quiet', manifest.path], workingDirectory: dir.path);
    if (r.exitCode != 0) problems.add('manifest check failed: ${'${r.stdout}${r.stderr}'.trim()}');
    for (final required in const ['SUMMARY.md', 'environment.json', 'database.json']) {
      if (!File(p.join(dir.path, required)).existsSync()) problems.add('missing $required');
    }
    return problems;
  }

  void _manifest(Directory dir) {
    final files = dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => p.basename(f.path) != 'MANIFEST.sha256')
        .map((f) => p.relative(f.path, from: dir.path))
        .toList()
      ..sort();
    final result = Process.runSync('sha256sum', ['--', ...files], workingDirectory: dir.path);
    File(p.join(dir.path, 'MANIFEST.sha256')).writeAsStringSync('${result.stdout}');
  }

  // -------------------------------------------------------------- content

  static String _stamp(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }

  void _json(Directory dir, String name, Object? value) {
    File(p.join(dir.path, name)).writeAsStringSync('${prettyJson(Redactor.value(value))}\n');
  }

  String _repro(Map<String, String> argvByRun) {
    final b = StringBuffer()
      ..writeln('# Commands used in the included runs')
      ..writeln()
      ..writeln('Run from the project root (the CLI uses the same database as the app).')
      ..writeln()
      ..writeln('```bash');
    argvByRun.forEach((id, argv) => b.writeln('# $id\nfvm dart run tool/cli.dart ${Redactor.text(argv)}'));
    b
      ..writeln('```')
      ..writeln()
      ..writeln('# Generic diagnostic sequence')
      ..writeln()
      ..writeln('```bash')
      ..writeln('fvm dart run tool/cli.dart status')
      ..writeln('fvm dart run tool/cli.dart items explain')
      ..writeln('fvm dart run tool/cli.dart sync plan')
      ..writeln('fvm dart run tool/cli.dart diagnostics export')
      ..writeln('```');
    return b.toString();
  }

  String _summaryMarkdown(
    BundleOptions o,
    Map<String, Object?> env,
    Map<String, Object?> overview,
    List<Map<String, Object?>> outbox,
    EligibilityReport elig,
    List<RunSummary> summaries,
  ) {
    final b = StringBuffer()
      ..writeln('# Homework Planner diagnostic bundle')
      ..writeln()
      ..writeln('Created ${isoWithOffset(_now())}. Names ${o.includeNames ? 'INCLUDED' : 'pseudonymised'}; '
          'payload dumps ${o.includePayloads ? 'INCLUDED (private)' : 'not included'}.')
      ..writeln()
      ..writeln('Evidence below is taken from the files in this bundle. Anything marked '
          '"observation" is derived mechanically and is NOT a conclusion.')
      ..writeln()
      ..writeln('## Runs (newest first)')
      ..writeln();
    if (summaries.isEmpty) {
      b.writeln('No stored CLI runs were found in the log directory.');
    }
    for (final s in summaries) {
      final bad = s.firstFailure;
      final ok = s.lastSuccess;
      b.writeln('- `${s.runId}`: ${s.succeeded ? 'no failures' : 'FAILED'}; '
          'errors=${s.errorCount}, warnings=${s.warnCount}; '
          'last success: ${ok == null ? 'none' : '${ok.stage}/${ok.operation}'}; '
          'first failure: ${bad == null ? 'none' : '${bad.stage}/${bad.operation} [${bad.phase}] ${bad.errorCode ?? ''}'}');
    }
    final counts = overview['table_counts'] as Map<String, Object?>? ?? const {};
    b
      ..writeln()
      ..writeln('## Database')
      ..writeln()
      ..writeln('- schema version: ${overview['user_version']} (expected ${AppDatabase.currentVersion})')
      ..writeln('- integrity_check: ${overview['integrity_check']}')
      ..writeln('- row counts: ${jsonEncode(counts)}')
      ..writeln('- outbox states: ${jsonEncode(overview['outbox_states'])}')
      ..writeln('- eligibility reasons: ${jsonEncode(elig.reasonCounts)}')
      ..writeln('- explainer agrees with repository: ${elig.consistent}')
      ..writeln()
      ..writeln('## Observations (mechanical, not conclusions)')
      ..writeln();
    final obs = <String>[];
    final fileAgg = (overview['file_items'] as List<Object?>? ?? const []).cast<Map<String, Object?>>();
    final lostErr = fileAgg.where((r) =>
        (r['resolve_state'] == 'failed' || r['resolve_state'] == 'unsupported') &&
        r['resolve_error_stored'] == false);
    if (lostErr.isNotEmpty) {
      final n = lostErr.fold<int>(0, (s, r) => s + (r['count']! as int));
      obs.add('$n file item(s) are unsupported/failed but have NO resolve_error stored, so the '
          'reason is not in the database. Look for `persist_mismatch` events in the logs, or re-run '
          '`import run` with `-v` and compare `document_extraction` with `persist_verify`.');
    }
    final mismatches = summaries.expand((s) => s.stages).where((s) => s.errorCode == DiagCode.persistMismatch).length;
    if (mismatches > 0) {
      obs.add('$mismatches persist_mismatch stage record(s): SQLite did not hold what was written.');
    }
    final failedJobs = outbox.where((j) => j['state'] == 'failed').length;
    if (failedJobs > 0) obs.add('$failedJobs outbox job(s) are in state `failed` (needs attention).');
    if (!elig.consistent) {
      obs.add('The eligibility explainer DISAGREES with the repository for some items '
          '(see eligibility.json); treat the explanation as unreliable until resolved.');
    }
    final portal = env['session_and_portal'];
    if (portal is Map && portal['user_systemd_has_DISPLAY'] == false) {
      obs.add('The user systemd environment has no DISPLAY: D-Bus-activated portal backends '
          '(xdg-desktop-portal-gtk) cannot open a display, which affects only the GUI folder picker.');
    }
    if (obs.isEmpty) obs.add('No mechanical observations.');
    for (final x in obs) {
      b.writeln('- $x');
    }
    b
      ..writeln()
      ..writeln('## What this bundle cannot show')
      ..writeln()
      ..writeln('- Message and document text, real file names and chat names are withheld. If a '
          'conclusion depends on them, ask the user to run `collect probe <file>` locally and '
          'paste the (name-free) result, or to opt in with `--include-names`.')
      ..writeln('- The Telegram export itself and the database are never included.')
      ..writeln()
      ..writeln('## Files')
      ..writeln()
      ..writeln('`environment.json`, `database.json`, `sync_jobs.json`, `eligibility.json`, '
          '`runs_summary.json`, `logs/*.jsonl` (sanitised), `repro_commands.md`, `MANIFEST.sha256`.');
    return b.toString();
  }
}
