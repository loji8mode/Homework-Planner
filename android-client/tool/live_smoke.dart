// Runs the REAL sync pipeline (planner -> POST job -> poll -> GET result ->
// validate -> merge) against a running PC server, from a terminal, using the
// same code as the app but with in-memory storage. No emulator needed.
//
//   PC_BASE_URL=http://127.0.0.1:8080 PC_TOKEN=... \
//     fvm dart run tool/live_smoke.dart
//
// Options (instead of environment variables):
//   --base-url=URL   --token=TOKEN   --timezone=Europe/Kyiv
//   --twice          run the test dataset a second time and check that the
//                    phone-side merge does not create duplicate tasks
//
// Exit code 0 = every check passed, 1 = something failed.
import 'dart:io';

import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/data/remote/pc_api_client.dart';
import 'package:homework_planner/data/sources/sample_dataset.dart';
import 'package:homework_planner/domain/pc_settings.dart';
import 'package:homework_planner/domain/repositories.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/domain/text_utils.dart';
import 'package:homework_planner/domain/urgency.dart';
import 'package:homework_planner/services/connection_probe.dart';
import 'package:homework_planner/services/sync_service.dart';

String? _arg(List<String> args, String name) {
  final prefix = '--$name=';
  for (final a in args) {
    if (a.startsWith(prefix)) return a.substring(prefix.length);
  }
  return null;
}

var _failures = 0;

/// Pairs of stored tasks that the merge rules consider the same homework
/// (same subject AND deadline, or shared source AND same title). After a
/// correct merge there must be none.
List<String> _duplicatePairs(List<StoredTask> tasks) {
  String? key(String? s) => s == null ? null : normalizeKey(s);
  final out = <String>[];
  for (var i = 0; i < tasks.length; i++) {
    for (var j = i + 1; j < tasks.length; j++) {
      final a = tasks[i];
      final b = tasks[j];
      final sameSubjectAndDeadline = key(a.subject) != null &&
          key(a.subject) == key(b.subject) &&
          a.deadline != null &&
          a.deadline == b.deadline;
      final sameSourceAndTitle =
          a.sources.any(b.sources.contains) && normalizeKey(a.title) == normalizeKey(b.title);
      if (sameSubjectAndDeadline || sameSourceAndTitle) {
        out.add('"${a.title}" and "${b.title}"');
      }
    }
  }
  return out;
}

void _printTasks(List<StoredTask> tasks) {
  final today = DateTime.now();
  stdout.writeln('\nTasks:');
  for (final t in sortForDisplay(tasks, today)) {
    stdout.writeln('  [${Urgency.bucket(t.deadline, today).name}] '
        '${t.subject ?? '-'} | ${t.title} | deadline ${t.deadline ?? '-'} | '
        'server priority ${t.serverPriority?.name ?? '-'} | '
        'confidence ${t.confidence.toStringAsFixed(2)} | '
        '${t.sources.length} source(s)');
  }
}

void _check(bool ok, String what) {
  stdout.writeln('${ok ? 'PASS' : 'FAIL'}  $what');
  if (!ok) _failures++;
}

Future<void> main(List<String> args) async {
  final baseUrl = _arg(args, 'base-url') ?? Platform.environment['PC_BASE_URL'] ?? '';
  final token = _arg(args, 'token') ?? Platform.environment['PC_TOKEN'] ?? '';
  final timezone = _arg(args, 'timezone') ?? 'Europe/Kyiv';
  final twice = args.contains('--twice');

  final settings = PcSettings(baseUrl: baseUrl, token: token, timezone: timezone);
  if (!settings.isConfigured) {
    stderr.writeln('Set PC_BASE_URL and PC_TOKEN (or --base-url= / --token=).');
    exit(2);
  }

  PcApiClient apiFactory(PcSettings s) =>
      PcApiClient(baseUrl: s.baseUri, token: s.token);

  // 1. Connection
  final probeApi = apiFactory(settings);
  final connection = await probeConnection(probeApi, DateTime.now());
  probeApi.close();
  stdout.writeln('Connection: ${connection.message}'
      '${connection.modelName != null ? ' Model: ${connection.modelName}' : ''}');
  _check(connection.serverReachable, 'server reachable (GET /api/v1/health)');
  _check(connection.tokenAccepted == true, 'token accepted');
  if (!connection.isHealthy) exit(1);

  // 2. Full pipeline with in-memory storage
  final store = InMemorySettingsStore(settings);
  final tasks = InMemoryTaskRepository();
  final outbox = InMemoryOutboxRepository();
  final service = SyncService(
    allowSyntheticTelegram: true,
    settings: store,
    outbox: outbox,
    tasks: tasks,
    apiFactory: apiFactory,
  );

  Future<SyncReport> runOnce(String label) async {
    stdout.writeln('\n--- $label ---');
    final data = SampleDataset.load(now: DateTime.now());
    final batches = await service.enqueue(
      telegram: data.telegram,
      pages: data.pages,
      subjectHints: data.subjectHints,
    );
    stdout.writeln('Planned $batches batch(es).');
    var last = '';
    final started = DateTime.now();
    final report = await service.syncPending(onStatus: (s) {
      if (s.message != last) {
        last = s.message;
        stdout.writeln('[${DateTime.now().difference(started).inSeconds}s] ${s.message}');
      }
    });
    stdout.writeln('Outcome: ${report.outcome.name} '
        '(+${report.tasksInserted} new, ${report.tasksUpdated} updated)');
    for (final n in report.notes) {
      stdout.writeln('  note: $n');
    }
    return report;
  }

  final first = await runOnce('first run');
  _check(first.outcome == SyncOutcome.completed, 'job completed and result accepted');
  var stored = await tasks.all();
  _check(stored.isNotEmpty, 'at least one task stored (${stored.length})');
  _check(
    stored.every((t) => t.sources.isNotEmpty && t.title.isNotEmpty),
    'every task has a title and at least one source',
  );

  _printTasks(stored);

  final jobs = await outbox.recent();
  _check(jobs.every((j) => j.state == OutboxState.done), 'all outbox jobs are done');

  // 3. Optional: the same content again, as a new job. The model's recall
  // differs between runs (the second run may find a task the first one missed),
  // so the COUNT may legitimately grow. What must never happen is that the same
  // homework is stored twice, or that a stored task disappears.
  if (twice) {
    final firstIds = {for (final t in stored) t.id};
    final second = await runOnce('second run (same content, new job)');
    _check(second.outcome == SyncOutcome.completed, 'second job completed');
    stored = await tasks.all();
    _printTasks(stored);
    stdout.writeln('Second run: ${second.tasksInserted} new task(s), '
        '${second.tasksUpdated} merged into existing tasks.');
    _check(
      firstIds.every((id) => stored.any((t) => t.id == id)),
      'every task from the first run is still stored',
    );
    final duplicates = _duplicatePairs(stored);
    for (final d in duplicates) {
      stdout.writeln('  duplicate: $d');
    }
    _check(duplicates.isEmpty, 'no duplicate tasks (${stored.length} stored)');
  }

  stdout.writeln(_failures == 0 ? '\nALL CHECKS PASSED' : '\n$_failures CHECK(S) FAILED');
  exit(_failures == 0 ? 0 : 1);
}
