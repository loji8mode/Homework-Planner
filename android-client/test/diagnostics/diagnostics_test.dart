import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/sqlite_collected_repository.dart';
import 'package:homework_planner/data/local/sqlite_source_repository.dart';
import 'package:homework_planner/diagnostics/bundle.dart';
import 'package:homework_planner/diagnostics/diag.dart';
import 'package:homework_planner/diagnostics/diag_event.dart';
import 'package:homework_planner/diagnostics/diag_sinks.dart';
import 'package:homework_planner/diagnostics/hashing.dart';
import 'package:homework_planner/diagnostics/instrumented.dart';
import 'package:homework_planner/diagnostics/payload_dumper.dart';
import 'package:homework_planner/diagnostics/redaction.dart';
import 'package:homework_planner/domain/source.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../support/cli_rig.dart';

/// Writes fine, then silently loses the extraction result: stands in for any
/// persistence bug, so these tests do not depend on a particular production bug.
class _LossyRepo extends SqliteCollectedRepository {
  _LossyRepo(Database db)
      : _db = db,
        super(db);
  final Database _db;

  @override
  Future<UpsertStats> upsertMessage({
    required int sourceId,
    required String messageId,
    required DateTime sentAt,
    required DateTime now,
    required String text,
    String? sender,
    String? replyTo,
    List<DetectedLink> links = const [],
    List<ResolvedFile> files = const [],
  }) async {
    final r = await super.upsertMessage(
      sourceId: sourceId,
      messageId: messageId,
      sentAt: sentAt,
      now: now,
      text: text,
      sender: sender,
      replyTo: replyTo,
      links: links,
      files: files,
    );
    await _db.update('collected_items', {'resolve_error': null, 'text': null}, where: "kind = 'file'");
    return r;
  }
}

class _FailingRepo extends SqliteCollectedRepository {
  _FailingRepo(super.db);

  @override
  Future<UpsertStats> upsertMessage({
    required int sourceId,
    required String messageId,
    required DateTime sentAt,
    required DateTime now,
    required String text,
    String? sender,
    String? replyTo,
    List<DetectedLink> links = const [],
    List<ResolvedFile> files = const [],
  }) async =>
      throw StateError('disk I/O error');
}

void main() {
  setUp(Redactor.clearSecrets);
  tearDown(Redactor.clearSecrets);

  group('redaction', () {
    test('masks bearer tokens, keyword values, URL credentials and private keys', () {
      expect(Redactor.text('Authorization: Bearer abcdefghij1234567890'), isNot(contains('abcdefghij')));
      const fixtureValue = '0123456789abcdef0123';
      expect(Redactor.text('token=$fixtureValue'), contains('<redacted>'));
      expect(Redactor.text('PCSERVER_AUTH_TOKEN=$fixtureValue'), isNot(contains('0123456789abcdef')));
      expect(Redactor.text('http://user:hunter2@host/x'), isNot(contains('hunter2')));
      expect(Redactor.text('-----BEGIN RSA PRIVATE KEY-----'), contains('<redacted-private-key>'));
    });

    test('a registered secret is masked everywhere, even inside other text', () {
      Redactor.registerSecret('s3cr3t-value-xyz');
      expect(Redactor.text('boom: s3cr3t-value-xyz went wrong'), isNot(contains('s3cr3t-value-xyz')));
      expect(Redactor.value({'a': ['x s3cr3t-value-xyz y']}).toString(), isNot(contains('s3cr3t')));
    });

    test('credential-looking keys are masked but counters such as max_context_tokens are not', () {
      final v = Redactor.value({
        'token': 'abc',
        'Authorization': 'x',
        'nested': {'password': 'p', 'max_context_tokens': 8192, 'prompt_tokens': 5},
      })! as Map;
      expect(v['token'], '<redacted>');
      expect(v['Authorization'], '<redacted>');
      expect((v['nested'] as Map)['password'], '<redacted>');
      expect((v['nested'] as Map)['max_context_tokens'], 8192);
      expect((v['nested'] as Map)['prompt_tokens'], 5);
    });

    test('findSecrets reports kinds, never values', () {
      Redactor.registerSecret('registered-secret-1');
      final hits = Redactor.findSecrets('x registered-secret-1 y Bearer abcdefghij1234567890');
      expect(hits, containsAll(['registered-secret', 'bearer-token']));
      expect(hits.join(), isNot(contains('abcdefghij')));
    });

    test('every event is redacted at the source: message, data and error text', () {
      Redactor.registerSecret('supersecret123');
      final d = Diag.memory();
      d.error('http_submit', 'submit_job', 'failed with supersecret123',
          data: {'token': 'abc', 'note': 'Bearer abcdefghij1234567890'},
          error: Exception('supersecret123'));
      final text = jsonEncode(d.events.single.toJson());
      expect(text, isNot(contains('supersecret123')));
      expect(text, isNot(contains('abcdefghij')));
    });
  });

  group('event format', () {
    test('has the documented stable fields and an ISO timestamp with offset', () {
      final d = Diag.memory(runId: 'import-run-20261012-120000-a3f9');
      d.info('document_extraction', 'import_file', 'file resolved',
          result: 'ok', sourceId: 1, itemId: 42, kind: 'file', durationMs: 13, data: {'ext': 'docx'});
      final j = d.events.single.toJson();
      expect(j['v'], 1);
      expect(j['run_id'], 'import-run-20261012-120000-a3f9');
      expect(j['level'], 'INFO');
      expect(j['stage'], 'document_extraction');
      expect(j['op'], 'import_file');
      expect(j['result'], 'ok');
      expect(j['source_id'], 1);
      expect(j['item_id'], 42);
      expect(j['kind'], 'file');
      expect(j['duration_ms'], 13);
      expect((j['data'] as Map)['ext'], 'docx');
      expect(j['ts'], matches(RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?[+-]\d\d:\d\d$')));
      expect(j['seq'], 1);
    });

    test('absent optional fields are omitted, not null', () {
      final d = Diag.memory()..info('cli', 'start', 'x');
      final j = d.events.single.toJson();
      for (final k in ['result', 'error_code', 'source_id', 'item_id', 'outbox_id', 'job_id', 'kind', 'duration_ms', 'data']) {
        expect(j.containsKey(k), isFalse, reason: k);
      }
    });

    test('error-code mapping covers every message the extractor and importer produce', () {
      expect(DiagCode.forResolveError(ResolveState.failed, 'Cannot read the file: boom'), 'document_read_error');
      expect(DiagCode.forResolveError(ResolveState.unsupported, 'PDF text extraction is not implemented yet.'), 'document_pdf_unsupported');
      expect(DiagCode.forResolveError(ResolveState.failed, 'Not a readable .docx file: x'), 'document_format_error');
      expect(DiagCode.forResolveError(ResolveState.failed, 'word/document.xml was not found'), 'document_format_error');
      expect(DiagCode.forResolveError(ResolveState.unsupported, 'The "files" attachments folder was not found next to result.json.'), 'attachments_dir_missing');
      expect(DiagCode.forResolveError(ResolveState.unsupported, 'The attachment path is invalid or points outside the export folder.'), 'attachment_path_invalid');
      expect(DiagCode.forResolveError(ResolveState.unsupported, "The file's location on disk is not known."), 'attachment_location_unknown');
      expect(DiagCode.forResolveError(ResolveState.failed, null), 'document_read_error');
    });

    test('stage -> phase mapping is stable', () {
      expect(DiagStage.phaseOf('document_extraction'), 'collection');
      expect(DiagStage.phaseOf('batch_plan'), 'batch_creation');
      expect(DiagStage.phaseOf('http_submit'), 'http_submission');
      expect(DiagStage.phaseOf('job_poll'), 'server_processing');
      expect(DiagStage.phaseOf('result_validate'), 'result_validation');
      expect(DiagStage.phaseOf('task_merge'), 'task_merging');
    });
  });

  group('run summary', () {
    test('finds the last success BEFORE the first failure, and the failing phase', () {
      final d = Diag.memory();
      d.info('import_parse', 'parse', 'ok', result: 'ok');
      d.info('batch_plan', 'batch_created', 'ok', result: 'ok');
      d.error('http_submit', 'submit_job', 'refused', errorCode: 'pc_unreachable');
      d.info('task_merge', 'merge', 'ok later', result: 'ok');
      final s = d.summary();
      expect(s.succeeded, isFalse);
      expect(s.firstFailure!.stage, 'http_submit');
      expect(s.firstFailure!.phase, 'http_submission');
      expect(s.lastSuccess!.stage, 'batch_plan');
      expect(s.toText(), contains('First failed stage: http_submit/submit_job'));
      expect(s.toText(), contains('Last successful stage: batch_plan/batch_created'));
    });

    test('a clean run has no failure and reports its last success', () {
      final d = Diag.memory()
        ..info('import_parse', 'parse', 'ok', result: 'ok')
        ..info('task_persist', 'save_tasks', 'ok', result: 'ok');
      final s = d.summary();
      expect(s.succeeded, isTrue);
      expect(s.firstFailure, isNull);
      expect(s.lastSuccess!.stage, 'task_persist');
    });

    test('a summary rebuilt from stored JSON lines matches the live one', () {
      final d = Diag.memory(runId: 'r1')
        ..info('import_parse', 'parse', 'ok', result: 'ok')
        ..error('persist_verify', 'verify_file', 'lost', errorCode: 'persist_mismatch');
      final stored = [for (final e in d.events) jsonDecode(jsonEncode(e.toJson())) as Map<String, dynamic>];
      final rebuilt = RunSummary.fromEventMaps('r1', stored);
      expect(rebuilt.firstFailure!.errorCode, 'persist_mismatch');
      expect(rebuilt.lastSuccess!.stage, 'import_parse');
      expect(rebuilt.errorCount, 1);
    });
  });

  group('file sinks', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('hp_sink_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('JSONL sink writes one valid JSON object per line', () async {
      final f = File('${tmp.path}/a.jsonl');
      final d = Diag(runId: 'r', sinks: [FileSink.jsonl(f)]);
      d.info('cli', 'start', 'hello');
      d.warn('cli', 'x', 'careful');
      await d.close();
      final lines = f.readAsLinesSync();
      expect(lines, hasLength(2));
      for (final l in lines) {
        expect((jsonDecode(l) as Map)['run_id'], 'r');
      }
    });

    test('the size cap drops DEBUG/TRACE first, always keeps errors, and records the truncation', () async {
      final f = File('${tmp.path}/big.jsonl');
      final d = Diag(runId: 'r', sinks: [FileSink.jsonl(f, maxBytes: 1500)]);
      for (var i = 0; i < 200; i++) {
        d.debug('cli', 'noise', 'a fairly long debug message to burn through the cap quickly $i');
      }
      final sizeAfterNoise = f.lengthSync();
      d.error('cli', 'boom', 'this error must still be written');
      await d.close();
      expect(sizeAfterNoise, lessThan(1500 * 2));
      final text = f.readAsStringSync();
      expect(text, contains('this error must still be written'));
      expect(text, contains('log_truncated'));
    });

    test('the log file is created private (0600)', () async {
      final f = File('${tmp.path}/p.jsonl');
      final d = Diag(runId: 'r', sinks: [FileSink.jsonl(f)])..info('cli', 'start', 'x');
      await d.close();
      expect(f.statSync().mode & 0x1FF, 0x180); // 0600
    }, skip: !Platform.isLinux);

    test('a sink whose file cannot be written never breaks the command', () async {
      final f = File('${tmp.path}/dir-as-file');
      Directory(f.path).createSync();
      final d = Diag(runId: 'r', sinks: [FileSink.jsonl(f)]);
      expect(() => d.info('cli', 'start', 'x'), returnsNormally);
      await d.close();
    });
  });

  group('log locations', () {
    test('default location follows XDG_STATE_HOME, then ~/.local/state', () {
      final a = LogLocations.discover(env: {'XDG_STATE_HOME': '/xdg', 'HOME': '/h'});
      expect(a.logsDir.path, '/xdg/homework_planner/logs');
      final b = LogLocations.discover(env: {'HOME': '/h'});
      expect(b.logsDir.path, '/h/.local/state/homework_planner/logs');
      expect(b.payloadsDir.path, '/h/.local/state/homework_planner/payloads');
    });

    test('run ids are unique, sortable and readable', () {
      final id = newRunId('import run', DateTime(2026, 10, 12, 12, 0, 1), Random(1));
      expect(id, matches(RegExp(r'^import-run-20261012-120001-[0-9a-f]{4}$')));
    });

    test('prune keeps the newest runs only', () {
      final tmp = Directory.systemTemp.createTempSync('hp_prune_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final loc = LogLocations.discover(logDirOverride: tmp.path);
      for (var i = 0; i < 5; i++) {
        // Both files of a run get the same old timestamp, so "newest" is unambiguous.
        File('${tmp.path}/run$i.jsonl')
          ..writeAsStringSync('{}\n')
          ..setLastModifiedSync(DateTime(2026, 1, 1 + i));
        File('${tmp.path}/run$i.log')
          ..writeAsStringSync('x')
          ..setLastModifiedSync(DateTime(2026, 1, 1 + i));
      }
      loc.prune(keepRuns: 2);
      expect(loc.runIds().toSet(), {'run4', 'run3'});
      expect(File('${tmp.path}/run0.log').existsSync(), isFalse);
    });
  });

  group('persistence verification (SQLite write vs extraction)', () {
    late CliRig rig;
    setUp(() async => rig = await CliRig.create());
    tearDown(() => rig.dispose());

    Future<int> sourceId() async =>
        (await SqliteSourceRepository(rig.app.db).upsert(
          type: 'telegram',
          externalId: '1',
          displayName: 'c',
          now: DateTime(2026, 9, 30),
        ))
            .source
            .id!;

    const failedFile = ResolvedFile(
      filename: 'a.docx',
      resolveState: ResolveState.failed,
      resolveError: 'Cannot read the file: boom',
    );

    test('a repository that loses data is caught: persist_mismatch names what is missing', () async {
      final d = Diag.memory();
      final repo = LoggedCollectedRepository(_LossyRepo(rig.app.db), d, verifyDb: rig.app.db);
      await repo.upsertMessage(
        sourceId: await sourceId(),
        messageId: '1',
        sentAt: DateTime(2026, 9, 29),
        now: DateTime(2026, 9, 30),
        text: '',
        files: const [failedFile],
      );
      final bad = d.events.where((e) => e.errorCode == DiagCode.persistMismatch).toList();
      expect(bad, hasLength(1));
      expect(bad.single.stage, DiagStage.persistVerify);
      expect((bad.single.data['mismatch'] as List), contains('resolve_error'));
      expect((bad.single.data['expected'] as Map)['resolve_error_present'], isTrue);
      expect((bad.single.data['persisted'] as Map)['resolve_error_present'], isFalse);
      // The extraction itself was logged as a (correct) failure with its code.
      final extraction = d.events.where((e) => e.stage == DiagStage.documentExtraction).single;
      expect(extraction.errorCode, 'document_read_error');
      expect(extraction.result, DiagResult.failed);
    });

    test('a SQLite write failure is logged as sqlite_write_failed and rethrown', () async {
      final d = Diag.memory();
      final repo = LoggedCollectedRepository(_FailingRepo(rig.app.db), d, verifyDb: rig.app.db);
      await expectLater(
        repo.upsertMessage(
          sourceId: 1,
          messageId: '1',
          sentAt: DateTime(2026, 9, 29),
          now: DateTime(2026, 9, 30),
          text: 'x',
        ),
        throwsStateError,
      );
      final e = d.events.single;
      expect(e.errorCode, DiagCode.sqliteWriteFailed);
      expect(e.stage, DiagStage.importPersist);
      expect(e.data['error_type'], 'StateError');
      expect(e.data['stack'], isA<String>());
    });

    test('a faithful repository verifies cleanly (a resolved file with text)', () async {
      final d = Diag.memory();
      final repo = LoggedCollectedRepository(SqliteCollectedRepository(rig.app.db), d, verifyDb: rig.app.db);
      await repo.upsertMessage(
        sourceId: await sourceId(),
        messageId: '1',
        sentAt: DateTime(2026, 9, 29),
        now: DateTime(2026, 9, 30),
        text: 'x',
        files: const [ResolvedFile(filename: 'a.txt', resolveState: ResolveState.resolved, text: 'hello')],
      );
      expect(d.events.where((e) => e.errorCode == DiagCode.persistMismatch), isEmpty);
      expect(d.events.where((e) => e.stage == DiagStage.persistVerify && e.result == DiagResult.ok), hasLength(1));
    });

    test('file names stay in the structured data field, not in the message text', () async {
      final d = Diag.memory();
      final repo = LoggedCollectedRepository(SqliteCollectedRepository(rig.app.db), d, verifyDb: rig.app.db);
      await repo.upsertMessage(
        sourceId: await sourceId(),
        messageId: '1',
        sentAt: DateTime(2026, 9, 29),
        now: DateTime(2026, 9, 30),
        text: 'x',
        files: const [ResolvedFile(filename: 'Секретна.docx', resolveState: ResolveState.resolved, text: 'hello')],
      );
      for (final e in d.events) {
        expect(e.message, isNot(contains('Секретна')));
      }
    });
  });

  group('request statistics', () {
    test('sizes are measured in UTF-8 bytes and limits are reported', () {
      final req = {
        'telegram_messages': [
          {'text': 'Ж' * 100}
        ],
        'website_pages': [
          {'content': 'a' * 20001}
        ],
        'subject_hints': ['x'],
      };
      final s = RequestStats.of(req);
      expect(s.telegramTextBytes, 200);
      expect(s.maxPageContentBytes, 20001);
      expect(s.limitProblems().single, contains('page content'));
    });
  });

  group('payload capture (opt-in, private)', () {
    late CliRig rig;
    setUp(() async => rig = await CliRig.create());
    tearDown(() => rig.dispose());

    Future<void> importAndSync(List<String> extra) async {
      final dir = rig.writeExport(messages: [exportMessage(1, text: 'Математика: параграф 12')]);
      await rig.run(['import', 'run', dir.path]);
      expect(await rig.run(['sync', 'run', '--skip-collect', '--max-wait', '30', ...extra]), 0, reason: rig.stderrText);
    }

    test('nothing is captured unless --capture-payloads is given', () async {
      await importAndSync([]);
      expect(Directory('${rig.logDir.path}/payloads').existsSync(), isFalse);
    });

    test('with the flag, bodies go to a private directory, are warned about, and stay out of logs', () async {
      await importAndSync(['--capture-payloads']);
      final runDirs = Directory('${rig.logDir.path}/payloads').listSync().whereType<Directory>().toList();
      expect(runDirs, hasLength(1));
      final files = runDirs.single.listSync().whereType<File>().map((f) => f.uri.pathSegments.last).toList()..sort();
      expect(files, contains('README_PRIVATE.txt'));
      final request = runDirs.single.listSync().whereType<File>().firstWhere((f) => f.path.endsWith('-request.json'));
      expect(request.readAsStringSync(), contains('параграф 12'), reason: 'the dump holds the raw private request');
      if (Platform.isLinux) {
        expect(request.statSync().mode & 0x1FF, 0x180);
        expect(runDirs.single.statSync().mode & 0x1FF, 0x1C0); // 0700
      }
      // The run warned loudly, and the normal logs still hold no message text.
      expect(rig.eventsWhere(stage: 'diagnostics', op: 'payload_dump'), isNotEmpty);
      final logs = rig.logDir.listSync().whereType<File>().map((f) => f.readAsStringSync()).join('\n');
      expect(logs, isNot(contains('параграф 12')));
    });

    test('PayloadDumper does nothing when disabled', () {
      final d = Diag.memory();
      final dir = Directory('${rig.dir.path}/never');
      expect(PayloadDumper(enabled: false, dir: dir, diag: d).dump('x', {'a': 1}), isNull);
      expect(dir.existsSync(), isFalse);
    });
  });

  group('diagnostic bundle', () {
    late CliRig rig;
    late Directory out;
    setUp(() async {
      rig = await CliRig.create();
      out = Directory('${rig.dir.path}/bundles');
      final dir = rig.writeExport(
        messages: [
          exportMessage(1, text: 'Математика: параграф 12', file: 'files/Секретна_робота.docx', fileName: 'Секретна_робота.docx', mime: docxMime),
          exportMessage(2, text: 'інше', file: '(File not included. Change data exporting settings to download.)', fileName: 'Друга_робота.docx', mime: docxMime),
        ],
        files: {'files/Секретна_робота.docx': sampleDocxBytes()},
      );
      await rig.run(['import', 'run', dir.path, '-v']);
      await rig.run(['sync', 'run', '--skip-collect', '--max-wait', '30']);
    });
    tearDown(() => rig.dispose());

    Future<Map<String, dynamic>> export(List<String> extra) async {
      final code = await rig.run(['diagnostics', 'export', '--out', out.path, '--json', ...extra]);
      return {'code': code, 'data': (jsonDecode(rig.stdoutText) as Map<String, dynamic>)['data']};
    }

    Future<Directory> extract(String archive) async {
      final dest = await Directory('${rig.dir.path}/unpacked_${archive.hashCode}').create();
      final r = await Process.run('tar', ['-xzf', archive, '-C', dest.path]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return dest.listSync().whereType<Directory>().single;
    }

    test('is created, validated, and contains the documented files', () async {
      final r = await export([]);
      expect(r['code'], 0, reason: rig.stderrText);
      final data = r['data'] as Map<String, dynamic>;
      expect(data['valid'], isTrue);
      expect(data['archive'], endsWith('.tar.gz'));
      expect(File(data['archive'] as String).existsSync(), isTrue);
      final root = await extract(data['archive'] as String);
      for (final f in ['SUMMARY.md', 'environment.json', 'database.json', 'sync_jobs.json', 'eligibility.json', 'runs_summary.json', 'repro_commands.md', 'MANIFEST.sha256']) {
        expect(File('${root.path}/$f').existsSync(), isTrue, reason: f);
      }
      expect(Directory('${root.path}/logs').listSync(), isNotEmpty);
      expect(File('${root.path}/SUMMARY.md').readAsStringSync(), contains('Observations (mechanical, not conclusions)'));
    }, skip: !Platform.isLinux);

    test('never contains the database, the export, documents, the token or private names', () async {
      final data = (await export([]))['data'] as Map<String, dynamic>;
      final root = await extract(data['archive'] as String);
      final all = root.listSync(recursive: true).whereType<File>().toList();
      for (final f in all) {
        final n = f.path.toLowerCase();
        for (final bad in ['.db', '.sqlite', '.docx', '.pdf', '.gguf', 'result.json']) {
          expect(n.endsWith(bad), isFalse, reason: '${f.path} must not be in a bundle');
        }
        final text = f.readAsStringSync();
        expect(text, isNot(contains('test-token')), reason: f.path);
        expect(text, isNot(contains('Секретна_робота')), reason: 'file names are pseudonymised: ${f.path}');
        expect(text, isNot(contains('Друга_робота')), reason: f.path);
        expect(text, isNot(contains('Тестовий клас')), reason: 'chat names are not exported: ${f.path}');
        expect(text, isNot(contains('Вчителька')), reason: 'sender names are not exported: ${f.path}');
        expect(text, isNot(contains('параграф 12')), reason: 'message text is not exported: ${f.path}');
      }
      expect(all.where((f) => f.path.contains('PRIVATE_payloads')), isEmpty);
      // The pseudonym is what replaces a file name in the copied logs.
      final logs = Directory('${root.path}/logs').listSync().whereType<File>().map((f) => f.readAsStringSync()).join();
      expect(logs, contains('file#'));
    }, skip: !Platform.isLinux);

    test('--include-names keeps readable file names, on request only', () async {
      final data = (await export(['--include-names']))['data'] as Map<String, dynamic>;
      final root = await extract(data['archive'] as String);
      final logs = Directory('${root.path}/logs').listSync().whereType<File>().map((f) => f.readAsStringSync()).join();
      expect(logs, contains('Секретна_робота'));
    }, skip: !Platform.isLinux);

    test('payload dumps require an explicit confirmation to be included', () async {
      expect(await rig.run(['diagnostics', 'export', '--out', out.path, '--include-payloads']), 2);
      expect(rig.stderrText, contains('--i-understand-this-is-private'));
    });

    test('sanitizeEvent pseudonymises names everywhere in an event, even inside other text', () {
      final e = {
        'message': 'file Секретна.docx failed',
        'data': {'file_name': 'Секретна.docx', 'resolve_error': 'Unsupported file type (Секретна.docx)', 'external_id': '4242', 'display_name': 'Клас'},
      };
      final clean = BundleExporter.sanitizeEvent(e, includeNames: false, fileNames: {'Секретна.docx'});
      final text = jsonEncode(clean);
      expect(text, isNot(contains('Секретна')));
      expect(text, contains(pseudonymFileName('Секретна.docx')));
      expect((clean['data'] as Map)['external_id'], shortHash('4242'));
      expect((clean['data'] as Map).containsKey('display_name'), isFalse);
    });

    test('`diagnostics summary` explains where the latest failed run stopped', () async {
      rig.api.submitHandler = (_, __) async => throw StateError('unreachable in this test');
      // Make the next sync fail at submission: re-queue something to send.
      await rig.app.db.execute("UPDATE collected_items SET state = 'pending', job_id = NULL");
      await rig.run(['sync', 'run', '--skip-collect']);
      expect(await rig.run(['diagnostics', 'summary']), 0, reason: rig.stderrText);
      expect(rig.stdoutText, contains('Run:'));
      expect(rig.stdoutText, contains('Last successful stage'));
      expect(await rig.run(['logs', 'list']), 0);
      expect(await rig.run(['logs', 'show', 'latest', '--level', 'warn']), 0);
      expect(await rig.run(['logs', 'path']), 0);
      expect(rig.stdoutText, contains('payload dumps (private)'));
    });
  });
}
