import 'dart:convert';

import '../../data/sources/sample_dataset.dart';
import '../../diagnostics/db_inspect.dart';
import '../../diagnostics/diag_event.dart';
import '../../diagnostics/eligibility.dart';
import '../../diagnostics/instrumented.dart';
import '../../diagnostics/payload_dumper.dart';
import '../../domain/pc_settings.dart';
import '../../domain/repositories.dart';
import '../../services/connection_probe.dart';
import '../../services/sync_service.dart';
import '../args.dart';
import '../context.dart';
import '../runner.dart';

List<CommandSpec> syncCommands() => [
      CommandSpec('sync status', 'Outbox state, queued/pending work and configuration', _status,
          examples: const ['sync status']),
      CommandSpec('sync jobs', 'Recent sync jobs (outbox) with errors and request sizes', _jobs,
          options: const [OptionSpec('limit', valueName: 'N', help: 'default 15')],
          examples: const ['sync jobs']),
      CommandSpec('sync job', 'Details of one outbox job', _job,
          positionals: const ['OUTBOX_ID'],
          requiredPositionals: 1,
          options: const [
            OptionSpec('dump-request',
                flag: true, help: 'SENSITIVE: write this job\'s request body (private content) to a 0700 directory'),
          ],
          examples: const ['sync job 9']),
      CommandSpec('sync plan', 'DRY-RUN: show exactly what the next sync would send (no network, no writes)',
          _plan,
          description:
              'Runs the real enqueue step on a throw-away copy of the database, so the batches shown are '
              'exactly what `sync run` would create. Nothing is sent and your database is not modified.',
          examples: const ['sync plan -v']),
      CommandSpec('sync run',
          'Collect links, build batches and sync with the PC server (same as the GUI "Sync now")', _run,
          db: DbAccess.writeUnlessDryRun,
          options: const [
            OptionSpec('dry-run', flag: true, help: 'same as `sync plan`: nothing is sent or written'),
            OptionSpec('skip-collect', flag: true, help: 'do not fetch links first'),
            OptionSpec('max-wait', valueName: 'SECONDS', help: 'how long to wait for the PC job (default: the app\'s)'),
          ],
          description:
              'Sequence identical to the GUI: resolve pending links, enqueue pending items into batches, '
              'submit, poll, validate, merge. Exit code 4 means the PC server was the problem.',
          examples: const ['sync run -vv', 'sync run --dry-run']),
      CommandSpec('sync retry', 'Put a failed outbox job back to pending', _retry,
          db: DbAccess.write,
          positionals: const ['OUTBOX_ID'],
          requiredPositionals: 1,
          examples: const ['sync retry 10']),
      CommandSpec('sync check', 'Probe the PC server and the token', _check,
          examples: const ['sync check -v']),
      CommandSpec('sync test-dataset', 'Run the built-in noisy test dataset (the GUI\'s test-data button)',
          _testDataset,
          db: DbAccess.writeUnlessDryRun,
          options: const [
            OptionSpec('dry-run', flag: true, help: 'show the batches without sending'),
            OptionSpec('max-wait', valueName: 'SECONDS'),
          ],
          examples: const ['sync test-dataset --dry-run']),
    ];

// ------------------------------------------------------------------- helpers

int _exitFor(SyncOutcome o) => switch (o) {
      SyncOutcome.nothingToDo || SyncOutcome.completed => ExitCode.ok,
      SyncOutcome.notConfigured => ExitCode.environment,
      SyncOutcome.authRejected ||
      SyncOutcome.unreachable ||
      SyncOutcome.serverBusy ||
      SyncOutcome.llmUnavailable ||
      SyncOutcome.stillProcessing =>
        ExitCode.pcServer,
      SyncOutcome.needsAttention => ExitCode.problems,
    };

SyncPolicy _policy(CliInvocation inv) {
  final secs = inv.args.integer('max-wait');
  if (secs == null) return const SyncPolicy();
  if (secs < 1) throw UsageError('--max-wait must be at least 1 second');
  return SyncPolicy(maxWait: Duration(seconds: secs));
}

void _printReport(CliInvocation inv, SyncReport r) {
  final o = inv.out;
  o.section('Sync result');
  o.kv('outcome', r.outcome.name);
  o.kv('jobs_completed', r.jobsCompleted);
  o.kv('tasks_inserted', r.tasksInserted);
  o.kv('tasks_updated', r.tasksUpdated);
  for (final n in r.notes) {
    o.say('  note: $n');
  }
  o.set('notes', r.notes);
}

void _explainOutcome(CliInvocation inv, SyncReport r) {
  final d = inv.diag;
  switch (r.outcome) {
    case SyncOutcome.notConfigured:
      d.error(DiagStage.pcConnect, 'configuration', 'the server URL or token is missing or invalid',
          errorCode: DiagCode.notConfigured);
    case SyncOutcome.stillProcessing:
      d.error(DiagStage.jobPoll, 'wait_timeout', 'the PC job was still running when the wait ended',
          errorCode: DiagCode.pcTimeout);
    case SyncOutcome.llmUnavailable:
      d.warn(DiagStage.jobPoll, 'llm_unavailable',
          'the PC reported llm_unavailable. See the job_failed event: its server_error_message says '
          'whether llama-server was really down.',
          errorCode: DiagCode.llmUnavailable);
    case SyncOutcome.needsAttention:
      d.warn(DiagStage.outbox, 'needs_attention', 'a job exhausted its retries or was rejected',
          errorCode: DiagCode.pcJobFailed);
    default:
      break;
  }
}

class _PlannedBatch {
  _PlannedBatch(this.outboxId, this.stats, this.currentDatetime, this.itemsByKind, this.itemIds);
  final int outboxId;
  final RequestStats stats;
  final String? currentDatetime;
  final Map<String, int> itemsByKind;
  final List<int> itemIds;
}

/// Executes the REAL enqueue on a sandbox copy and reports the batches it made.
Future<List<_PlannedBatch>> _planOnSandbox(
  CliContext real, {
  Future<int> Function(CliContext sandbox)? prepare,
}) async {
  final sb = await real.sandbox();
  try {
    final maxBefore =
        (await sb.db.rawQuery('SELECT COALESCE(MAX(id), 0) AS m FROM sync_jobs')).first['m']! as int;
    if (prepare != null) {
      await prepare(sb);
    } else {
      await sb.buildSync().enqueuePending();
    }
    final jobs = await sb.db.rawQuery('SELECT * FROM sync_jobs WHERE id > ? ORDER BY id', [maxBefore]);
    final out = <_PlannedBatch>[];
    for (final j in jobs) {
      final id = j['id']! as int;
      final req = jsonDecode(j['request_json']! as String) as Map<String, dynamic>;
      final items = await sb.db.rawQuery(
          'SELECT id, kind FROM collected_items WHERE job_id = ? ORDER BY id', [id]);
      final byKind = <String, int>{};
      for (final i in items) {
        byKind['${i['kind']}'] = (byKind['${i['kind']}'] ?? 0) + 1;
      }
      out.add(_PlannedBatch(id, RequestStats.of(req), req['current_datetime'] as String?, byKind,
          [for (final i in items) i['id']! as int]));
    }
    return out;
  } finally {
    await sb.close();
  }
}

Future<int> _printPlan(CliInvocation inv, List<_PlannedBatch> batches, {required String title}) async {
  final c = inv.context;
  final o = inv.out;
  final settings = await c.loadSettings();
  final rep = await explainEligibility(c.db, c.collected);
  o.section(title);
  o.kv('batch_byte_budget', settings.batchByteBudget);
  o.kv('batches', batches.length);
  if (batches.isEmpty) {
    o.say('Nothing would be sent. Reasons (items by eligibility):');
  } else {
    o.table(
      ['#', 'would-be id', 'message contexts', 'pages', 'attachments', 'request bytes', 'items (by kind)', 'current_datetime', 'limits'],
      [
        for (var i = 0; i < batches.length; i++)
          [
            i + 1,
            batches[i].outboxId,
            batches[i].stats.telegramCount,
            batches[i].stats.pageCount,
            batches[i].stats.attachmentCount,
            batches[i].stats.bytes,
            batches[i].itemsByKind.entries.map((e) => '${e.key}:${e.value}').join(' '),
            batches[i].currentDatetime ?? '-',
            batches[i].stats.limitProblems().isEmpty ? 'ok' : batches[i].stats.limitProblems().join('; '),
          ],
      ],
    );
  }
  o.say();
  o.table(['reason', 'items'], [for (final e in rep.reasonCounts.entries) [e.key, e.value]]);
  o.set('plan', [
    for (final b in batches)
      {
        'would_be_outbox_id': b.outboxId,
        ...b.stats.toJson(),
        'current_datetime': b.currentDatetime,
        'items_by_kind': b.itemsByKind,
        'item_ids': b.itemIds,
      },
  ]);
  o.set('eligibility_reasons', rep.reasonCounts);
  if (!rep.consistent) {
    o.say('\n!! The eligibility explanation disagrees with the repository (explainer_divergence).');
    c.diag.error(DiagStage.batchEligibility, 'plan', 'explainer disagrees with the repository',
        errorCode: DiagCode.explainerDivergence,
        data: {'only_explainer': rep.onlyExplainer, 'only_repository': rep.onlyRepository});
    return ExitCode.problems;
  }
  o.say('\nNothing was sent and your database was not modified.');
  return batches.any((b) => b.stats.limitProblems().isNotEmpty) ? ExitCode.problems : ExitCode.ok;
}

// ------------------------------------------------------------------ commands

Future<int> _status(CliInvocation inv) async {
  final c = inv.context;
  final o = inv.out;
  final insp = DbInspector(c.db, now: c.now);
  final states = await insp.outboxStateCounts();
  final settings = await c.loadSettings();
  final unfinished = await c.outbox.unfinished();
  final rep = await explainEligibility(c.db, c.collected);
  o.kv('configured', settings.isConfigured);
  o.kv('base_url_host', Uri.tryParse(settings.baseUrl.trim())?.host ?? '-');
  o.kv('token', settings.token.isEmpty ? 'NOT SET' : 'set (hidden)');
  o.kv('outbox_states', states.isEmpty ? 'none' : states.entries.map((e) => '${e.key}:${e.value}').join(' '));
  o.kv('unfinished_jobs', unfinished.length);
  o.kv('eligible_now', rep.items.where((i) => i.explainerEligible).length);
  o.set('eligibility_reasons', rep.reasonCounts);
  o.say('\nEligibility: ${rep.reasonCounts.entries.map((e) => '${e.key}=${e.value}').join(', ')}');
  if (unfinished.isNotEmpty) {
    o.say('\nUnfinished jobs (processed oldest first, which matters if one is stuck):');
    o.table(
      ['id', 'state', 'attempts', 'last_error_code', 'server job'],
      [
        for (final j in unfinished) [j.id, j.state.name, j.attempts, j.lastErrorCode ?? '-', j.serverJobId ?? '-'],
      ],
    );
  }
  return ExitCode.ok;
}

Future<int> _jobs(CliInvocation inv) async {
  final limit = inv.args.integer('limit') ?? 15;
  final rows = await DbInspector(inv.context.db, now: inv.context.now).outboxRecent(limit: limit);
  inv.out.table(
    ['id', 'state', 'attempts', 'msgs', 'pages', 'bytes(text+pages)', 'error code', 'created'],
    [
      for (final r in rows)
        [
          r['id'],
          r['state'],
          r['attempts'],
          (r['request'] as Map)['telegram_messages'],
          (r['request'] as Map)['website_pages'],
          ((r['request'] as Map)['telegram_text_bytes'] as int) + ((r['request'] as Map)['page_content_bytes'] as int),
          r['last_error_code'] ?? '-',
          '${r['created_at']}'.replaceFirst('T', ' ').substring(0, 16),
        ],
    ],
  );
  inv.out.set('jobs', rows);
  return ExitCode.ok;
}

Future<int> _job(CliInvocation inv) async {
  final c = inv.context;
  final id = inv.positionalInt(0, 'OUTBOX_ID');
  final rows = await c.db.query('sync_jobs', where: 'id = ?', whereArgs: [id]);
  if (rows.isEmpty) throw CliError('No outbox job $id. Run `sync jobs`.', exitCode: ExitCode.usage);
  final r = rows.first;
  final req = jsonDecode(r['request_json']! as String) as Map<String, dynamic>;
  final stats = RequestStats.of(req);
  final o = inv.out;
  o.kv('id', r['id']);
  o.kv('state', r['state']);
  o.kv('attempts', r['attempts']);
  o.kv('server_job_id', r['server_job_id'] ?? '-');
  o.kv('last_error_code', r['last_error_code'] ?? '-');
  o.kv('last_error_message', r['last_error_message'] ?? '-');
  o.kv('created_at', DateTime.fromMillisecondsSinceEpoch(r['created_at']! as int).toIso8601String());
  o.kv('updated_at', DateTime.fromMillisecondsSinceEpoch(r['updated_at']! as int).toIso8601String());
  o.kv('current_datetime', req['current_datetime']);
  o.kv('timezone', req['timezone']);
  o.set('request_stats', stats.toJson());
  o.say('messages ${stats.telegramCount}, pages ${stats.pageCount}, request ${stats.bytes} bytes, '
      'largest page ${stats.maxPageContentBytes} bytes');
  final problems = stats.limitProblems();
  o.say(problems.isEmpty ? 'within the PC limits' : 'EXCEEDS LIMITS: ${problems.join('; ')}');
  final items = await c.db.rawQuery(
      'SELECT kind, COUNT(*) AS n FROM collected_items WHERE job_id = ? GROUP BY kind', [id]);
  o.say('items in this batch: ${items.map((i) => '${i['kind']}:${i['n']}').join(' ')}');
  if (inv.args.flag('dump-request')) {
    final path = PayloadDumper(
      enabled: true,
      dir: c.locations.payloadDirFor(inv.diag.runId),
      diag: inv.diag,
    ).dump('outbox-$id-request', req);
    o.say('\nPRIVATE request written to: $path');
  }
  return ExitCode.ok;
}

Future<int> _plan(CliInvocation inv) async {
  final batches = await _planOnSandbox(inv.context);
  return _printPlan(inv, batches, title: 'Dry-run: batches the next sync would create');
}

Future<int> _syncSequence(
  CliInvocation inv, {
  required CliContext ctx,
  required bool collect,
  int Function()? afterEnqueue,
  Future<int> Function(SyncService)? enqueue,
}) async {
  final d = inv.diag;
  final sync = ctx.buildSync(policy: _policy(inv));
  if (collect) {
    final (collector, fetcher) = ctx.buildCollector();
    try {
      final rep = await collector.resolvePending();
      d.info(DiagStage.collect, 'resolve_pending',
          'links attempted ${rep.attempted}: ${rep.resolved} resolved, ${rep.unsupported} unsupported, ${rep.failed} failed',
          result: DiagResult.ok,
          data: {'resolved': rep.resolved, 'unsupported': rep.unsupported, 'failed': rep.failed});
    } finally {
      fetcher.close();
    }
  }
  final enqueued = enqueue != null ? await enqueue(sync) : await sync.enqueuePending();
  d.info(DiagStage.batchPlan, 'enqueue', '$enqueued batch(es) created', result: DiagResult.ok,
      data: {'batches': enqueued});
  final report = await sync.syncPending(onStatus: (s) {
    d.debug(DiagStage.jobPoll, 'status', s.message, data: {
      'phase': s.phase.name,
      'server_state': s.serverState?.name,
      'waited_ms': s.waited?.inMilliseconds,
    });
  });
  _printReport(inv, report);
  inv.out.kv('batches_created', enqueued);
  _explainOutcome(inv, report);
  return _exitFor(report.outcome);
}

Future<int> _run(CliInvocation inv) async {
  if (inv.args.flag('dry-run')) {
    final batches = await _planOnSandbox(inv.context);
    return _printPlan(inv, batches, title: 'Dry-run: batches `sync run` would create');
  }
  return _syncSequence(inv, ctx: inv.context, collect: !inv.args.flag('skip-collect'));
}

Future<int> _retry(CliInvocation inv) async {
  final c = inv.context;
  final id = inv.positionalInt(0, 'OUTBOX_ID');
  final jobs = await c.outbox.recent(limit: 500);
  OutboxJob? job;
  for (final j in jobs) {
    if (j.id == id) job = j;
  }
  if (job == null) throw CliError('No outbox job $id among the 500 most recent.', exitCode: ExitCode.usage);
  await c.buildSync().retry(job);
  inv.out.say('Job $id set back to pending. Run `sync run` to send it.');
  return ExitCode.ok;
}

Future<int> _check(CliInvocation inv) async {
  final c = inv.context;
  final s = await c.loadSettings();
  if (!s.isConfigured) {
    inv.diag.error(DiagStage.pcConnect, 'configuration', 'the server URL or token is missing or invalid',
        errorCode: DiagCode.notConfigured,
        data: {
          'url_problem': validateBaseUrl(s.baseUrl),
          'token_problem': validateToken(s.token),
        });
    throw CliError(
      'Not configured: URL ${validateBaseUrl(s.baseUrl) ?? 'ok'}; token ${validateToken(s.token) ?? 'ok'}. '
      'Use `settings set`.',
      exitCode: ExitCode.environment,
      code: DiagCode.notConfigured,
    );
  }
  final api = c.apiFor(s);
  try {
    final st = await probeConnection(api, c.now());
    final o = inv.out;
    o.kv('server_reachable', st.serverReachable);
    o.kv('token_accepted', st.tokenAccepted ?? 'unknown');
    o.kv('model', st.modelName ?? '-');
    o.kv('message', st.message);
    if (!st.serverReachable) return ExitCode.pcServer;
    if (st.tokenAccepted == false) return ExitCode.pcServer;
    return ExitCode.ok;
  } finally {
    api.close();
  }
}

Future<int> _testDataset(CliInvocation inv) async {
  Future<int> enqueue(SyncService sync, CliContext ctx) {
    final d = SampleDataset.load(now: ctx.now());
    return sync.enqueue(telegram: d.telegram, pages: d.pages, subjectHints: d.subjectHints);
  }

  if (inv.args.flag('dry-run')) {
    final batches = await _planOnSandbox(inv.context, prepare: (sb) => enqueue(sb.buildSync(), sb));
    return _printPlan(inv, batches, title: 'Dry-run: batches the test dataset would create');
  }
  return _syncSequence(inv,
      ctx: inv.context, collect: false, enqueue: (sync) => enqueue(sync, inv.context));
}
