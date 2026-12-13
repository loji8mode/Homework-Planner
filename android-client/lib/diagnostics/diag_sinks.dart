import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'diag_event.dart';

abstract interface class DiagSink {
  void write(DiagEvent event);
  Future<void> close();
}

/// One human-readable line for an event:
/// `12:00:01.234 WARN  document_extraction/import_file [failed] <document_read_error>  message  (source=1 item=42 13ms)  {k=v}`
String formatEventLine(DiagEvent e, {bool withDate = false}) {
  String two(int n) => n.toString().padLeft(2, '0');
  final t = e.timestamp.toLocal();
  final ms = t.millisecond.toString().padLeft(3, '0');
  final date = withDate ? '${t.year}-${two(t.month)}-${two(t.day)} ' : '';
  final b = StringBuffer(
    '$date${two(t.hour)}:${two(t.minute)}:${two(t.second)}.$ms '
    '${e.level.label.padRight(5)} ${e.stage}/${e.operation}',
  );
  if (e.result != null) b.write(' [${e.result}]');
  if (e.errorCode != null) b.write(' <${e.errorCode}>');
  b.write('  ${e.message}');
  final ids = <String>[
    if (e.sourceId != null) 'source=${e.sourceId}',
    if (e.itemId != null) 'item=${e.itemId}',
    if (e.outboxId != null) 'outbox=${e.outboxId}',
    if (e.jobId != null) 'job=${e.jobId}',
    if (e.kind != null) 'kind=${e.kind}',
    if (e.durationMs != null) '${e.durationMs}ms',
  ];
  if (ids.isNotEmpty) b.write('  (${ids.join(' ')})');
  final extras = <String>[];
  for (final en in e.data.entries) {
    final v = en.value;
    if (v is num || v is bool || (v is String && v.length <= 80)) {
      extras.add('${en.key}=$v');
    }
  }
  if (extras.isNotEmpty) b.write('  {${extras.join(', ')}}');
  return b.toString();
}

/// Collects events in memory (tests, and the end-of-run summary).
class MemorySink implements DiagSink {
  final List<DiagEvent> events = [];

  @override
  void write(DiagEvent event) => events.add(event);

  @override
  Future<void> close() async {}
}

/// Readable output on a terminal stream (normally stderr, so stdout stays clean
/// for command results and `--json`).
class ConsoleSink implements DiagSink {
  ConsoleSink(this._out, this.threshold);

  final StringSink _out;
  final DiagLevel threshold;

  @override
  void write(DiagEvent event) {
    if (event.level.enabledAt(threshold)) _out.writeln(formatEventLine(event));
  }

  @override
  Future<void> close() async {}
}

/// Appends events to a file (JSON Lines or readable text) with a size cap, so a
/// verbose trace cannot fill the disk: past [maxBytes] only INFO and above are
/// kept; past 1.5x only ERROR is kept. The file is created with mode 0600.
class FileSink implements DiagSink {
  FileSink._(this._file, this._format, this._marker, this._threshold, this._maxBytes);

  factory FileSink.jsonl(File file,
      {DiagLevel threshold = DiagLevel.debug, int maxBytes = defaultMaxBytes}) {
    return FileSink._(
      file,
      (e) => jsonEncode(e.toJson()),
      (n) => jsonEncode({
        'v': DiagEvent.schemaVersion,
        'level': 'WARN',
        'stage': DiagStage.cli,
        'op': 'log_truncated',
        'message': '$n events dropped: the log reached its size cap',
      }),
      threshold,
      maxBytes,
    );
  }

  factory FileSink.text(File file,
      {DiagLevel threshold = DiagLevel.debug, int maxBytes = defaultMaxBytes}) {
    return FileSink._(
      file,
      (e) => formatEventLine(e, withDate: true),
      (n) => '--- $n events dropped: the log reached its size cap ---',
      threshold,
      maxBytes,
    );
  }

  static const int defaultMaxBytes = 25 * 1024 * 1024;

  final File _file;
  final String Function(DiagEvent) _format;
  final String Function(int) _marker;
  final DiagLevel _threshold;
  final int _maxBytes;
  int _bytes = 0;
  int _dropped = 0;
  bool _created = false;
  bool _broken = false;

  String get path => _file.path;

  @override
  void write(DiagEvent event) {
    if (_broken || !event.level.enabledAt(_threshold)) return;
    final soft = _bytes >= _maxBytes;
    final hard = _bytes >= _maxBytes + _maxBytes ~/ 2;
    if (hard && event.level != DiagLevel.error) {
      _dropped++;
      return;
    }
    if (soft && (event.level == DiagLevel.debug || event.level == DiagLevel.trace)) {
      _dropped++;
      return;
    }
    _append(_format(event));
  }

  void _append(String line) {
    try {
      if (!_created) {
        _file.parent.createSync(recursive: true);
        _file.writeAsStringSync('');
        restrictFilePermissions(_file.path);
        _created = true;
      }
      final s = '$line\n';
      _file.writeAsStringSync(s, mode: FileMode.append);
      _bytes += utf8.encode(s).length;
    } on FileSystemException {
      // A log that cannot be written must never break the command itself.
      _broken = true;
    }
  }

  @override
  Future<void> close() async {
    if (_dropped > 0 && !_broken) _append(_marker(_dropped));
  }
}

/// Best-effort `chmod 600` (Linux/macOS). Silent where unsupported.
void restrictFilePermissions(String path) {
  if (!(Platform.isLinux || Platform.isMacOS)) return;
  try {
    Process.runSync('chmod', ['600', path]);
  } on Object {
    // ignore: permissions are best effort
  }
}

/// Makes a directory private to the user (`chmod 700`), creating it if needed.
void ensurePrivateDir(Directory dir) {
  dir.createSync(recursive: true);
  if (!(Platform.isLinux || Platform.isMacOS)) return;
  try {
    Process.runSync('chmod', ['700', dir.path]);
  } on Object {
    // ignore
  }
}

/// Where logs, payload dumps and bundles live. Default:
/// `${XDG_STATE_HOME:-~/.local/state}/homework_planner/{logs,payloads,diagnostics}`.
class LogLocations {
  LogLocations({
    required this.logsDir,
    required this.payloadsDir,
    required this.bundlesDir,
  });

  final Directory logsDir;
  final Directory payloadsDir;
  final Directory bundlesDir;

  static LogLocations discover({Map<String, String>? env, String? logDirOverride}) {
    final e = env ?? Platform.environment;
    if (logDirOverride != null && logDirOverride.isNotEmpty) {
      final d = p.absolute(logDirOverride);
      return LogLocations(
        logsDir: Directory(d),
        payloadsDir: Directory(p.join(d, 'payloads')),
        bundlesDir: Directory(p.join(d, 'bundles')),
      );
    }
    final xdg = e['XDG_STATE_HOME'];
    final home = e['HOME'] ?? '.';
    final state = (xdg != null && xdg.isNotEmpty) ? xdg : p.join(home, '.local', 'state');
    final root = p.join(state, 'homework_planner');
    return LogLocations(
      logsDir: Directory(p.join(root, 'logs')),
      payloadsDir: Directory(p.join(root, 'payloads')),
      bundlesDir: Directory(p.join(root, 'diagnostics')),
    );
  }

  File jsonlFor(String runId) => File(p.join(logsDir.path, '$runId.jsonl'));
  File textFor(String runId) => File(p.join(logsDir.path, '$runId.log'));
  Directory payloadDirFor(String runId) => Directory(p.join(payloadsDir.path, runId));

  /// Run ids that have a JSONL log, newest first.
  List<String> runIds() {
    if (!logsDir.existsSync()) return const [];
    final files = logsDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.jsonl'))
        .toList()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    return [for (final f in files) p.basenameWithoutExtension(f.path)];
  }

  /// Keeps the newest [keepRuns] runs, enforces [maxTotalBytes] across logs, and
  /// deletes payload dumps older than [payloadMaxAge] (they are sensitive, so
  /// they must not linger). Never throws: housekeeping must not break a command.
  void prune({
    int keepRuns = 100,
    int maxTotalBytes = 400 * 1024 * 1024,
    Duration payloadMaxAge = const Duration(days: 7),
  }) {
    try {
      if (logsDir.existsSync()) {
        final byRun = <String, List<File>>{};
        for (final f in logsDir.listSync().whereType<File>()) {
          if (!(f.path.endsWith('.jsonl') || f.path.endsWith('.log'))) continue;
          byRun.putIfAbsent(p.basenameWithoutExtension(f.path), () => []).add(f);
        }
        DateTime newest(List<File> fs) => fs
            .map((f) => f.statSync().modified)
            .reduce((a, b) => a.isAfter(b) ? a : b);
        int size(List<File> fs) => fs.fold(0, (s, f) => s + f.lengthSync());
        final runs = byRun.entries.toList()
          ..sort((a, b) => newest(b.value).compareTo(newest(a.value)));
        var total = runs.fold<int>(0, (s, r) => s + size(r.value));
        for (var i = runs.length - 1; i >= 1; i--) {
          if (i >= keepRuns || total > maxTotalBytes) {
            total -= size(runs[i].value);
            for (final f in runs[i].value) {
              f.deleteSync();
            }
          }
        }
      }
      if (payloadsDir.existsSync()) {
        final cutoff = DateTime.now().subtract(payloadMaxAge);
        for (final d in payloadsDir.listSync().whereType<Directory>()) {
          if (d.statSync().modified.isBefore(cutoff)) d.deleteSync(recursive: true);
        }
      }
    } on Object {
      // ignore
    }
  }
}

/// `import-run-20261012-120000-a3f9`
String newRunId(String command, DateTime now, [Random? rnd]) {
  String two(int n) => n.toString().padLeft(2, '0');
  final slug = command
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  final stamp = '${now.year}${two(now.month)}${two(now.day)}-'
      '${two(now.hour)}${two(now.minute)}${two(now.second)}';
  final hex = (rnd ?? Random()).nextInt(0x10000).toRadixString(16).padLeft(4, '0');
  return '${slug.isEmpty ? 'run' : slug}-$stamp-$hex';
}
