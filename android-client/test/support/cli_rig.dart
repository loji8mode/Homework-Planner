import 'dart:convert';
import 'dart:io';

import 'package:homework_planner/cli/commands/registry.dart';
import 'package:homework_planner/cli/context.dart';
import 'package:homework_planner/cli/runner.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/sqlite_settings_store.dart';
import 'package:homework_planner/diagnostics/redaction.dart';
import 'package:homework_planner/domain/pc_settings.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'fakes.dart';

/// A real, minimal, valid .docx built with Python's zipfile (Cyrillic text:
/// "Домашнє завдання: параграф 5." / "Здати до п’ятниці.").
const String sampleDocxBase64 = 'UEsDBBQAAAAIALOhT13MVIwQ4AAAAJwBAAATAAAAW0NvbnRlbnRfVHlwZXNdLnhtbH2Qy07DMBBFf8XyFsUTukAIJekCyhJYlA+w7Eli4Zc8bil/z6QtXaDC0r6PM7rd+hC82GMhl2Ivb1UrBUaTrItTL9+3z829XA/d9isjCbZG6uVca34AIDNj0KRSxsjKmErQlZ9lgqzNh54QVm17BybFirE2demQQ/eEo975KjYH/j5hC3qS4vFkXFi91Dl7Z3RlHfbR/qI0Z4Li5NFDs8t0wwYJVwmL8jfgnHvlHYqzKN50qS86sAs+U7Fgk9kFTqr/a67cmcbRGbzkl7ZckkEiHjh4dVGCdvHnfjjOPXwDUEsDBBQAAAAIALOhT102V97cogAAABgBAAALAAAAX3JlbHMvLnJlbHONzzsOwjAMBuCrRN6pCwNCqGkXhNQVlQNEiZtGNA8l4XV7MjBQxMBo+/dnuekedmY3isl4x2Fd1cDISa+M0xzOw3G1g65tTjSLXBJpMiGxsuIShynnsEdMciIrUuUDuTIZfbQilzJqDEJehCbc1PUW46cBS5P1ikPs1RrY8Az0j+3H0Ug6eHm15PKPE1+JIouoKXO4+6hQvdtVYQHbBhcvti9QSwMEFAAAAAgAs6FPXRXGtifsAAAAQAEAABEAAAB3b3JkL2RvY3VtZW50LnhtbG2PTUoDMRSArxKydzIWKjLMTHc9gT1AnMR2YPJDEp12V4qIu26K4i2KCnbh1Cu8XMGT+CKIC91874/38V45WaqO3EjnW6MreprllEjdGNHqeUVnF9OTc0p84FrwzmhZ0ZX0dFKXfSFMc62kDgQF2hd9RRch2IIx3yyk4j4zVmqcXRmneMDSzVlvnLDONNJ79KuOjfL8jCneapqUl0asUrQJLiHUsIMjvMM+3sMQdwTeYA/P8IocsLEtCHzgcI31S2K8JeOsZGkz0X3T/pE+JkPcwIFgckTH5/opbrExwCHexYf/FOznQPb7fP0FUEsBAhQDFAAAAAgAs6FPXcxUjBDgAAAAnAEAABMAAAAAAAAAAAAAAIABAAAAAFtDb250ZW50X1R5cGVzXS54bWxQSwECFAMUAAAACACzoU9dNlfe3KIAAAAYAQAACwAAAAAAAAAAAAAAgAERAQAAX3JlbHMvLnJlbHNQSwECFAMUAAAACACzoU9dFca2J+wAAABAAQAAEQAAAAAAAAAAAAAAgAHcAQAAd29yZC9kb2N1bWVudC54bWxQSwUGAAAAAAMAAwC5AAAA9wIAAAAA';

List<int> sampleDocxBytes() => base64.decode(sampleDocxBase64);

const String docxMime =
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document';

/// A message as Telegram Desktop writes it (SYNTHETIC, see telegram_fixtures.dart).
Map<String, Object?> exportMessage(
  int id, {
  String text = 'Завдання',
  String date = '2026-09-29T19:00:00',
  String? file,
  String? fileName,
  String? mime,
}) =>
    {
      'id': id,
      'type': 'message',
      'date': date,
      'from': 'Вчителька',
      'from_id': 'user1',
      'text': text,
      if (file != null) 'file': file,
      if (fileName != null) 'file_name': fileName,
      if (mime != null) 'mime_type': mime,
    };

/// One isolated CLI environment: a FILE-backed SQLite database in a temp dir (so
/// dry-run snapshots work), a scripted PC API, a fixed clock and a private log
/// directory. It never touches the real application database.
class CliRig {
  CliRig._(this.app, this.dir, this.now);

  final AppDatabase app;
  final Directory dir;
  final DateTime now;
  final ScriptedApi api = ScriptedApi();

  String stdoutText = '';
  String stderrText = '';

  Directory get logDir => Directory('${dir.path}/logs');
  String get dbPath => '${dir.path}/test.db';

  static Future<CliRig> create({PcSettings? settings}) async {
    sqfliteFfiInit();
    Redactor.clearSecrets();
    final dir = await Directory.systemTemp.createTemp('hp_cli_test_');
    final app = await AppDatabase.open(factory: databaseFactoryFfi, path: '${dir.path}/test.db');
    final rig = CliRig._(app, dir, DateTime(2026, 9, 30, 12));
    await SqliteSettingsStore(app.db, PlaintextKvSecretStore(app.db)).save(settings ?? testSettings);
    return rig;
  }

  Future<void> dispose() async {
    await app.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    Redactor.clearSecrets();
  }

  /// Runs `argv` through the real CliRunner against this rig's database.
  Future<int> run(List<String> argv, {String? stdinLine}) async {
    final out = StringBuffer();
    final err = StringBuffer();
    final env = {'HOME': dir.path, 'HP_DIAG_SKIP_TOOLS': '1'};
    final runner = CliRunner(
      commands: allCommands(),
      environment: CliEnvironment(
        stdout: out,
        stderr: err,
        env: env,
        readStdinLine: stdinLine == null ? null : () async => stdinLine,
        contextFactory: (g, diag, loc, {required write}) async => CliContext.fromDatabase(
          db: app.db,
          dbPath: dbPath,
          readOnly: !write,
          diag: diag,
          locations: loc,
          factory: databaseFactoryFfi,
          now: () => now,
          projectRoot: dir.path,
          env: env,
          capturePayloads: g.capturePayloads,
          apiOverride: (_) => api,
          ownsDatabase: false,
        ),
      ),
    );
    final code = await runner.run([...argv, '--log-dir', logDir.path]);
    stdoutText = out.toString();
    stderrText = err.toString();
    return code;
  }

  /// The JSONL log of the most recent [run] (its path is printed on stderr).
  File? lastLog() {
    final m = RegExp(r'Log \(JSONL\): (.+)').firstMatch(stderrText);
    return m == null ? null : File(m.group(1)!.trim());
  }

  List<Map<String, dynamic>> events() {
    final f = lastLog();
    if (f == null || !f.existsSync()) return const [];
    return [
      for (final l in f.readAsLinesSync())
        if (l.trim().isNotEmpty) jsonDecode(l) as Map<String, dynamic>,
    ];
  }

  List<Map<String, dynamic>> eventsWhere({String? stage, String? op, String? code, String? result}) => [
        for (final e in events())
          if ((stage == null || e['stage'] == stage) &&
              (op == null || e['op'] == op) &&
              (code == null || e['error_code'] == code) &&
              (result == null || e['result'] == result))
            e,
      ];

  Future<int> count(String sql, [List<Object?>? args]) async {
    final r = await app.db.rawQuery(sql, args);
    return r.first.values.first! as int;
  }

  /// Writes a Telegram-style export folder and returns it.
  Directory writeExport({
    List<Map<String, Object?>>? messages,
    Map<String, List<int>> files = const {},
    bool resultJson = true,
    String name = 'ChatExport',
  }) {
    final d = Directory('${dir.path}/$name')..createSync(recursive: true);
    if (resultJson) {
      File('${d.path}/result.json').writeAsStringSync(jsonEncode({
        'name': 'Тестовий клас',
        'type': 'private_supergroup',
        'id': 4242,
        'messages': messages ?? [exportMessage(1)],
      }));
    }
    files.forEach((rel, bytes) {
      final f = File('${d.path}/$rel');
      f.parent.createSync(recursive: true);
      f.writeAsBytesSync(bytes);
    });
    return d;
  }
}
