import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../support/cli_rig.dart';

// Needs the system SQLite library (libsqlite3), like the other database tests.

void main() {
  late CliRig rig;

  setUp(() async => rig = await CliRig.create());
  tearDown(() => rig.dispose());

  Map<String, dynamic> jsonData() => (jsonDecode(rig.stdoutText) as Map<String, dynamic>)['data'] as Map<String, dynamic>;

  Future<Map<String, Object?>> fileRow() async {
    final rows = await rig.app.db.query('collected_items', where: 'kind = ?', whereArgs: ['file']);
    expect(rows, hasLength(1));
    return rows.single;
  }

  group('import preview', () {
    test('analyses the export, probes the file, and writes nothing', () async {
      final dir = rig.writeExport(
        messages: [exportMessage(1, file: 'files/hw.docx', fileName: 'hw.docx', mime: docxMime)],
        files: {'files/hw.docx': sampleDocxBytes()},
      );
      final code = await rig.run(['import', 'preview', dir.path, '--days', '7', '--files']);
      expect(code, 0);
      expect(rig.stdoutText, contains('In-window files'));
      expect(rig.stdoutText, contains('resolved'));
      expect(await rig.count('SELECT COUNT(*) FROM collected_items'), 0);
      expect(await rig.count('SELECT COUNT(*) FROM sources'), 0);
      final parse = rig.eventsWhere(stage: 'import_parse', op: 'parse_result_json', result: 'ok');
      expect(parse, hasLength(1));
      expect((parse.single['data'] as Map)['files_detected'], 1);
      // A file entry is not proof of a file on disk, and the log says so.
      expect((parse.single['data'] as Map)['note'], contains('not files on disk'));
    });

    test('a missing export folder exits 3 with a stable error code', () async {
      final code = await rig.run(['import', 'preview', '${rig.dir.path}/does-not-exist']);
      expect(code, 3);
      expect(rig.stderrText, contains('does not exist'));
      expect(rig.eventsWhere(code: 'export_dir_missing'), isNotEmpty);
    });

    test('a folder without result.json exits 3 and suggests the right subfolder', () async {
      rig.writeExport(name: 'parent/ChatExport_2026');
      final code = await rig.run(['import', 'preview', '${rig.dir.path}/parent']);
      expect(code, 3);
      expect(rig.stderrText, contains('result.json'));
      expect(rig.stderrText, contains('Did you mean'));
      expect(rig.eventsWhere(code: 'result_json_missing'), isNotEmpty);
    });

    test('an unreadable result.json exits 3 as result_json_invalid', () async {
      final d = Directory('${rig.dir.path}/bad')..createSync();
      File('${d.path}/result.json').writeAsStringSync('{ not json');
      final code = await rig.run(['import', 'preview', d.path]);
      expect(code, 3);
      expect(rig.eventsWhere(code: 'result_json_invalid'), isNotEmpty);
    });

    test('an empty window is reported, not silently ignored', () async {
      final dir = rig.writeExport(messages: [exportMessage(1, date: '2026-08-01T10:00:00')]);
      final code = await rig.run(['import', 'preview', dir.path, '--days', '7']);
      expect(code, 0);
      final warn = rig.eventsWhere(stage: 'import_window', op: 'empty_window');
      expect(warn, hasLength(1));
      expect(warn.single['message'], contains('Use a larger --days'));
      expect(rig.stderrText, contains('NO message falls inside the window'));
    });
  });

  group('import run', () {
    test('stores messages, resolves a real DOCX and verifies what SQLite holds', () async {
      final dir = rig.writeExport(
        messages: [exportMessage(1, file: 'files/hw.docx', fileName: 'hw.docx', mime: docxMime)],
        files: {'files/hw.docx': sampleDocxBytes()},
      );
      final code = await rig.run(['import', 'run', dir.path, '--days', '7']);
      expect(code, 0, reason: rig.stderrText);

      final row = await fileRow();
      expect(row['resolve_state'], 'resolved');
      expect(row['text'], isNull);
      expect(row['storage_key'], isNotNull);
      expect(await rig.count("SELECT COUNT(*) FROM collected_items WHERE kind = 'message'"), 1);

      // Every stage left evidence.
      expect(rig.eventsWhere(stage: 'file_probe', result: 'ok'), hasLength(1));
      expect(rig.eventsWhere(stage: 'document_extraction', result: 'ok'), hasLength(1));
      expect(rig.eventsWhere(stage: 'persist_verify', op: 'verify_file', result: 'ok'), hasLength(1));
      expect(rig.eventsWhere(code: 'persist_mismatch'), isEmpty);
      expect(rig.eventsWhere(code: 'explainer_divergence'), isEmpty);
    });

    test('a missing attachments folder: files are unsupported with a precise probe code', () async {
      final dir = rig.writeExport(
        messages: [exportMessage(1, file: 'files/hw.docx', fileName: 'hw.docx', mime: docxMime)],
      ); // no files/ folder at all
      await rig.run(['import', 'run', dir.path]);
      final probe = rig.eventsWhere(stage: 'file_probe', op: 'probe').single;
      expect((probe['data'] as Map)['path_class'], 'folderMissing');
      expect(probe['error_code'], 'attachments_dir_missing');
      expect((await fileRow())['resolve_state'], 'unsupported');
      expect(rig.eventsWhere(code: 'explainer_divergence'), isEmpty);
    });

    test('a Telegram placeholder path is detected; the probe agrees with the importer', () async {
      final dir = rig.writeExport(messages: [
        exportMessage(1,
            file: '(File not included. Change data exporting settings to download.)',
            fileName: 'hw.docx',
            mime: docxMime),
      ]);
      await rig.run(['import', 'run', dir.path]);
      final probe = rig.eventsWhere(stage: 'file_probe', op: 'probe').single;
      expect((probe['data'] as Map)['path_class'], 'placeholder');
      expect((probe['data'] as Map)['declared_path_is_placeholder'], isTrue);
      expect(probe['error_code'], 'attachment_placeholder');
      expect((await fileRow())['resolve_state'], 'failed');
      // The probe's prediction matched what the importer really stored.
      expect(rig.eventsWhere(code: 'explainer_divergence'), isEmpty);
    });

    test('a referenced file that is not on disk is reported as not found', () async {
      final dir = rig.writeExport(
        messages: [exportMessage(1, file: 'files/gone.docx', fileName: 'gone.docx', mime: docxMime)],
        files: {'files/other.txt': utf8.encode('x')}, // the folder exists, the file does not
      );
      await rig.run(['import', 'run', dir.path]);
      final probe = rig.eventsWhere(stage: 'file_probe', op: 'probe').single;
      expect((probe['data'] as Map)['path_class'], 'notFound');
      expect(probe['error_code'], 'attachment_not_found');
      expect((await fileRow())['resolve_state'], 'failed');
    });

    test('an available PDF is retained regardless of extraction support', () async {
      final dir = rig.writeExport(
        messages: [exportMessage(1, file: 'files/a.pdf', fileName: 'a.pdf', mime: 'application/pdf')],
        files: {'files/a.pdf': utf8.encode('%PDF-1.7 fake')},
      );
      await rig.run(['import', 'run', dir.path]);
      final probe = rig.eventsWhere(stage: 'file_probe', op: 'probe').single;
      expect((probe['data'] as Map)['format_hint'], 'pdf');
      expect(probe['error_code'], isNull);
      expect((await fileRow())['resolve_state'], 'resolved');
    });

    test('an unsafe path is rejected and nothing outside the export is read', () async {
      File('${rig.dir.path}/secret.txt').writeAsStringSync('top secret');
      final dir = rig.writeExport(
        messages: [exportMessage(1, file: '../secret.txt', fileName: 'secret.txt', mime: 'text/plain')],
      );
      await rig.run(['import', 'run', dir.path]);
      final probe = rig.eventsWhere(stage: 'file_probe', op: 'probe').single;
      expect((probe['data'] as Map)['path_class'], 'unsafe');
      expect(probe['error_code'], 'attachment_path_invalid');
      final row = await fileRow();
      expect(row['resolve_state'], 'unsupported');
      expect(row['text'], isNull);
    });

    test('every probed file is verified against SQLite, with no divergence', () async {
      final dir = rig.writeExport(
        messages: [
          exportMessage(1, file: 'files/hw.docx', fileName: 'hw.docx', mime: docxMime),
          exportMessage(2, file: 'files/a.pdf', fileName: 'a.pdf', mime: 'application/pdf'),
        ],
        files: {'files/hw.docx': sampleDocxBytes(), 'files/a.pdf': utf8.encode('%PDF-1.7')},
      );
      await rig.run(['import', 'run', dir.path]);
      expect(rig.eventsWhere(stage: 'persist_verify', op: 'verify_file'), hasLength(2));
      expect(rig.eventsWhere(stage: 'persist_verify', op: 'probe_vs_database'), isEmpty);
    });

    test('re-importing is idempotent and the second run reports unchanged', () async {
      final dir = rig.writeExport(
        messages: [exportMessage(1, file: 'files/hw.docx', fileName: 'hw.docx', mime: docxMime)],
        files: {'files/hw.docx': sampleDocxBytes()},
      );
      await rig.run(['import', 'run', dir.path, '--json']);
      expect(jsonData()['inserted'], greaterThan(0));
      final before = await rig.count('SELECT COUNT(*) FROM collected_items');
      await rig.run(['import', 'run', dir.path, '--json']);
      expect(jsonData()['inserted'], 0);
      expect(jsonData()['updated'], 0);
      expect(jsonData()['unchanged'], greaterThan(0));
      expect(await rig.count('SELECT COUNT(*) FROM collected_items'), before);
    });

    test('--dry-run executes the real import on a copy and leaves the database untouched', () async {
      final dir = rig.writeExport(
        messages: [exportMessage(1, file: 'files/hw.docx', fileName: 'hw.docx', mime: docxMime)],
        files: {'files/hw.docx': sampleDocxBytes()},
      );
      final code = await rig.run(['import', 'run', dir.path, '--dry-run']);
      expect(code, 0, reason: rig.stderrText);
      expect(rig.stdoutText, contains('DRY RUN'));
      expect(rig.stdoutText, contains('Import result (dry-run)'));
      expect(await rig.count('SELECT COUNT(*) FROM collected_items'), 0);
      expect(await rig.count('SELECT COUNT(*) FROM sources'), 0);
      expect(rig.eventsWhere(stage: 'db_open', op: 'sandbox'), hasLength(1));
    });

    test('--chat selects a chat by id or #N; an unknown chat exits 2', () async {
      final dir = rig.writeExport();
      expect(await rig.run(['import', 'run', dir.path, '--chat', '4242']), 0);
      expect(await rig.run(['import', 'run', dir.path, '--chat', '#1']), 0);
      expect(await rig.run(['import', 'run', dir.path, '--chat', '999']), 2);
      expect(rig.stderrText, contains('matches no chat'));
    });

    test('--days outside 1..365 exits 2', () async {
      final dir = rig.writeExport();
      expect(await rig.run(['import', 'run', dir.path, '--days', '0']), 2);
      expect(await rig.run(['import', 'run', dir.path, '--days', '366']), 2);
      expect(await rig.run(['import', 'run', dir.path, '--days', 'abc']), 2);
    });
  });

  group('content-type toggles', () {
    Future<void> importDocx() async {
      final dir = rig.writeExport(
        messages: [exportMessage(1, file: 'files/hw.docx', fileName: 'hw.docx', mime: docxMime)],
        files: {'files/hw.docx': sampleDocxBytes()},
      );
      expect(await rig.run(['import', 'run', dir.path]), 0, reason: rig.stderrText);
    }

    Map<String, String> reasonsByKind() {
      final items = (jsonData()['items'] as List<dynamic>).cast<Map<String, dynamic>>();
      return {for (final i in items) i['kind'] as String: i['reason'] as String};
    }

    test('toggles do not filter the import; they decide what is batched', () async {
      await importDocx();
      // The file was imported and resolved even though the Files toggle is off...
      expect((await fileRow())['resolve_state'], 'resolved');
      // ...but it is not eligible for a batch, while the message is.
      await rig.run(['items', 'explain', '--json']);
      expect(reasonsByKind()['file'], 'content_type_off');
      expect(reasonsByKind()['message'], 'eligible');
    });

    test('turning Files on makes the file eligible and puts it in the planned batch', () async {
      await importDocx();
      final id = await rig.count('SELECT id FROM sources');
      expect(await rig.run(['sources', 'set', '$id', '--files', 'on']), 0);
      await rig.run(['items', 'explain', '--json']);
      expect(reasonsByKind()['file'], 'eligible');
      await rig.run(['sync', 'plan', '--json']);
      final plan = (jsonData()['plan'] as List<dynamic>).cast<Map<String, dynamic>>();
      expect(plan, hasLength(1));
      expect(plan.single['website_pages'], 0);
      expect(plan.single['attachments'], 1);
      expect(plan.single['telegram_messages'], 1);
    });

    test('disabling a toggle or a source never deletes collected data', () async {
      await importDocx();
      final id = await rig.count('SELECT id FROM sources');
      final before = await rig.count('SELECT COUNT(*) FROM collected_items');
      expect(await rig.run(['sources', 'set', '$id', '--messages', 'off', '--links', 'off', '--files', 'off']), 0);
      expect(await rig.run(['sources', 'disable', '$id']), 0);
      expect(await rig.count('SELECT COUNT(*) FROM collected_items'), before);
      await rig.run(['items', 'explain', '--json']);
      expect(reasonsByKind().values.toSet(), {'source_disabled'});
    });

    test('`sources set` with no toggle given exits 2', () async {
      await importDocx();
      final id = await rig.count('SELECT id FROM sources');
      expect(await rig.run(['sources', 'set', '$id']), 2);
    });

    test('the eligibility explanation agrees with the repository', () async {
      await importDocx();
      expect(await rig.run(['items', 'explain']), 0);
      expect(rig.stdoutText, contains('matches what the repository returns'));
      expect(rig.eventsWhere(code: 'explainer_divergence'), isEmpty);
    });
  });

  group('collect probe', () {
    test('tests a real DOCX without the GUI or the database', () async {
      final f = File('${rig.dir.path}/homework.docx')..writeAsBytesSync(sampleDocxBytes());
      final code = await rig.run(['collect', 'probe', f.path, '--mime', docxMime]);
      expect(code, 0, reason: rig.stderrText);
      expect(rig.stdoutText, contains('predicted_state'));
      expect(rig.stdoutText, contains('resolved'));
      expect(rig.stdoutText, contains('504b0304')); // ZIP magic bytes
      expect(rig.stdoutText, isNot(contains('homework.docx')), reason: 'names are hidden without --names');
      expect(await rig.count('SELECT COUNT(*) FROM collected_items'), 0);
    });

    test('a file that is not a readable DOCX is reported as failed with its magic bytes', () async {
      final f = File('${rig.dir.path}/legacy.docx')
        ..writeAsBytesSync([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 1, 2, 3]);
      final code = await rig.run(['collect', 'probe', f.path, '--mime', docxMime]);
      expect(code, 1);
      expect(rig.stdoutText, contains('d0cf11e0'));
      expect(rig.stdoutText, contains('document_format_error'));
    });
  });
}
