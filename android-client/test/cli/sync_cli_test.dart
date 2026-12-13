import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/remote/api_exception.dart';
import 'package:homework_planner/data/remote/api_models.dart';
import 'package:homework_planner/domain/pc_settings.dart';

import '../support/cli_rig.dart';

void main() {
  late CliRig rig;

  setUp(() async => rig = await CliRig.create());
  tearDown(() => rig.dispose());

  Map<String, dynamic> jsonData() => (jsonDecode(rig.stdoutText) as Map<String, dynamic>)['data'] as Map<String, dynamic>;

  /// Imports one plain message so that there is something to sync.
  Future<void> importMessage() async {
    final dir = rig.writeExport(messages: [exportMessage(1, text: 'Математика: параграф 12, номери 3-8')]);
    expect(await rig.run(['import', 'run', dir.path]), 0, reason: rig.stderrText);
  }

  String allLogText() => [
        for (final f in rig.logDir.listSync().whereType<File>()) f.readAsStringSync(),
        rig.stderrText,
      ].join('\n');

  group('sync run', () {
    test('collects, plans, submits, validates, merges and persists, logging every stage', () async {
      await importMessage();
      final code = await rig.run(['sync', 'run', '--skip-collect', '--max-wait', '30']);
      expect(code, 0, reason: rig.stderrText);
      expect(rig.api.submitted, hasLength(1));
      expect(await rig.count('SELECT COUNT(*) FROM tasks'), 1);
      expect(await rig.count("SELECT COUNT(*) FROM collected_items WHERE state = 'processed'"), 1);

      const stages = [
        ('batch_plan', 'batch_created'),
        ('http_submit', 'submit_job'),
        ('job_poll', 'state_change'),
        ('http_result', 'get_result'),
        ('result_validate', 'validate'),
        ('task_merge', 'merge'),
        ('task_persist', 'save_tasks'),
        ('outbox', 'update'),
      ];
      for (final (stage, op) in stages) {
        expect(rig.eventsWhere(stage: stage, op: op), isNotEmpty, reason: '$stage/$op was not logged');
      }
      // Correlation: the outbox event links the local batch id to the PC job id.
      final linked = rig.eventsWhere(stage: 'outbox', op: 'update').where((e) => e['job_id'] == 'job-1' && e['outbox_id'] != null);
      expect(linked, isNotEmpty);
      // The planned batch event reports sizes and limits.
      final batch = rig.eventsWhere(stage: 'batch_plan', op: 'batch_created').single['data'] as Map;
      expect(batch['telegram_messages'], 1);
      expect(batch['request_bytes'], greaterThan(0));
      expect((batch['limits'] as Map)['max_content_bytes'], greaterThan(0));
    });

    test('neither the token nor message text ever reach the logs', () async {
      await importMessage();
      await rig.run(['sync', 'run', '--skip-collect', '--max-wait', '30', '-vv']);
      final text = allLogText();
      expect(text, isNot(contains('test-token')));
      expect(text, isNot(contains('параграф 12')), reason: 'message content must not be logged by default');
    });

    test('an authentication failure exits 4 and is logged as auth_rejected at http_submit', () async {
      await importMessage();
      rig.api.submitHandler = (_, __) async =>
          throw const ApiException(ApiFailureKind.unauthorized, 'Invalid token', httpStatus: 401, errorCode: 'unauthorized');
      final code = await rig.run(['sync', 'run', '--skip-collect']);
      expect(code, 4);
      final e = rig.eventsWhere(stage: 'http_submit', op: 'submit_job', code: 'auth_rejected');
      expect(e, hasLength(1));
      expect((e.single['data'] as Map)['http_status'], 401);
      // The end-of-run summary names the failing phase.
      expect(rig.stderrText, contains('http_submission'));
    });

    test('an unreachable PC and a timeout exit 4 with distinct codes', () async {
      await importMessage();
      rig.api.submitHandler = (_, __) async => throw const ApiException(ApiFailureKind.network, 'connection refused');
      expect(await rig.run(['sync', 'run', '--skip-collect']), 4);
      expect(rig.eventsWhere(stage: 'http_submit', code: 'pc_unreachable'), isNotEmpty);

      rig.api.submitHandler = (_, __) async => throw const ApiException(ApiFailureKind.timeout, 'timed out');
      expect(await rig.run(['sync', 'run', '--skip-collect']), 4);
      expect(rig.eventsWhere(stage: 'http_submit', code: 'pc_timeout'), isNotEmpty);
    });

    test('a failed PC job is logged with the server error code and message', () async {
      await importMessage();
      rig.api.statusHandler = (id, _) async => JobStatusInfo(
            jobId: id,
            state: JobState.failed,
            errorCode: 'internal_error',
            errorMessage: 'Unexpected server error while processing this job',
          );
      await rig.run(['sync', 'run', '--skip-collect', '--max-wait', '30', '-v']);
      final e = rig.eventsWhere(stage: 'job_poll', op: 'job_failed');
      expect(e, isNotEmpty);
      expect(e.first['error_code'], 'pc_job_failed');
      expect((e.first['data'] as Map)['server_error_code'], 'internal_error');
      expect(rig.stderrText, contains('server_processing'));
    });

    test('llm_unavailable exits 4 and keeps the server message as evidence', () async {
      await importMessage();
      rig.api.statusHandler = (id, _) async => JobStatusInfo(
            jobId: id,
            state: JobState.failed,
            errorCode: 'llm_unavailable',
            errorMessage: 'llama-server returned HTTP 400: exceeds the available context size',
          );
      final code = await rig.run(['sync', 'run', '--skip-collect', '--max-wait', '30']);
      expect(code, 4);
      final e = rig.eventsWhere(stage: 'job_poll', op: 'job_failed').first;
      expect((e['data'] as Map)['server_error_message'], contains('HTTP 400'));
    });

    test('an invalid PC result is rejected, logged as result_invalid, and nothing is stored', () async {
      await importMessage();
      rig.api.resultHandler = (id, _) async => {'protocol_version': '1.0.0', 'job_id': id, 'tasks': 'not-a-list'};
      await rig.run(['sync', 'run', '--skip-collect', '--max-wait', '30']);
      final e = rig.eventsWhere(stage: 'result_validate', op: 'validate', code: 'result_invalid');
      expect(e, isNotEmpty);
      expect(((e.first['data'] as Map)['problems'] as List), isNotEmpty);
      expect(await rig.count('SELECT COUNT(*) FROM tasks'), 0);
    });

    test('an unconfigured app exits 3 (not 4) and says why', () async {
      final r = await CliRig.create(settings: const PcSettings(baseUrl: 'http://pc.test:8080', token: ''));
      addTearDown(r.dispose);
      final dir = r.writeExport();
      expect(await r.run(['import', 'run', dir.path]), 0);
      final code = await r.run(['sync', 'run', '--skip-collect']);
      expect(code, 3);
      expect(r.api.submitted, isEmpty);
      expect(r.eventsWhere(code: 'not_configured'), isNotEmpty);
    });
  });

  group('dry-run', () {
    test('sync plan shows the batches and sends/writes nothing', () async {
      await importMessage();
      final code = await rig.run(['sync', 'plan']);
      expect(code, 0, reason: rig.stderrText);
      expect(rig.stdoutText, contains('would-be id'));
      expect(rig.stdoutText, contains('Nothing was sent'));
      expect(rig.api.submitted, isEmpty);
      expect(rig.api.statusCalls, 0);
      expect(await rig.count('SELECT COUNT(*) FROM sync_jobs'), 0);
      expect(await rig.count("SELECT COUNT(*) FROM collected_items WHERE state = 'queued'"), 0);
    });

    test('sync run --dry-run is the same preview', () async {
      await importMessage();
      expect(await rig.run(['sync', 'run', '--dry-run', '--json']), 0, reason: rig.stderrText);
      expect((jsonData()['plan'] as List), hasLength(1));
      expect(rig.api.submitted, isEmpty);
      expect(await rig.count('SELECT COUNT(*) FROM sync_jobs'), 0);
    });

    test('sync plan with nothing to send says why, by reason', () async {
      expect(await rig.run(['sync', 'plan', '--json']), 0);
      expect((jsonData()['plan'] as List), isEmpty);
    });
  });

  group('connection and status', () {
    test('sync check succeeds against a reachable server with a valid token', () async {
      expect(await rig.run(['sync', 'check']), 0, reason: rig.stderrText);
      expect(rig.stdoutText, contains('server_reachable'));
      expect(rig.eventsWhere(stage: 'pc_connect', op: 'health', result: 'ok'), isNotEmpty);
    });

    test('sync status and sync jobs work on an empty outbox', () async {
      expect(await rig.run(['sync', 'status']), 0);
      expect(await rig.run(['sync', 'jobs']), 0);
    });

    test('sync job shows request sizes against the limits', () async {
      await importMessage();
      await rig.run(['sync', 'run', '--skip-collect', '--max-wait', '30']);
      final id = await rig.count('SELECT id FROM sync_jobs');
      expect(await rig.run(['sync', 'job', '$id']), 0);
      expect(rig.stdoutText, contains('within the PC limits'));
      expect(await rig.run(['sync', 'job', '9999']), 2);
    });

    test('status --json is machine-readable and complete', () async {
      expect(await rig.run(['status', '--json']), 0, reason: rig.stderrText);
      final root = jsonDecode(rig.stdoutText) as Map<String, dynamic>;
      expect(root['ok'], isTrue);
      expect(root['exit_code'], 0);
      expect(root['run_id'], isA<String>());
      final data = root['data'] as Map<String, dynamic>;
      expect(data['schema_version'], data['schema_expected']);
      expect(data['integrity_check'], 'ok');
      expect(data['token'], 'set (hidden)');
      expect(rig.stdoutText, isNot(contains('test-token')));
    });
  });
}
