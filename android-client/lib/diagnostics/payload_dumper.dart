import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'diag.dart';
import 'diag_event.dart';
import 'diag_sinks.dart';

/// Opt-in capture of raw request / response bodies for debugging
/// (`--capture-payloads`).
///
/// SENSITIVE: the files contain private chat messages and document text. They
/// are written to a private directory (mode 0700) with mode 0600, are never
/// copied into a diagnostic bundle unless the user explicitly asks, and are
/// deleted automatically after 7 days (see LogLocations.prune). The bearer token
/// is never part of a payload (it travels in an HTTP header that is not dumped).
class PayloadDumper {
  PayloadDumper({required this.enabled, required this.dir, required this.diag});

  final bool enabled;
  final Directory dir;
  final Diag diag;
  int _n = 0;

  /// Writes [payload] as pretty JSON and returns the file path (or null when
  /// disabled or on failure).
  String? dump(String name, Object? payload) {
    if (!enabled) return null;
    try {
      ensurePrivateDir(dir);
      final readme = File(p.join(dir.path, 'README_PRIVATE.txt'));
      if (!readme.existsSync()) {
        readme.writeAsStringSync(
          'PRIVATE: these files may contain private academic messages and the '
          'text of documents. Do not share them. They are deleted automatically '
          'after 7 days.\n',
        );
        restrictFilePermissions(readme.path);
      }
      final file = File(p.join(dir.path, '${(++_n).toString().padLeft(3, '0')}-$name.json'));
      file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(payload));
      restrictFilePermissions(file.path);
      diag.warn(DiagStage.diagnostics, 'payload_dump',
          'PRIVATE payload written (contains message / document content): ${file.path}',
          data: {'path': file.path, 'bytes': file.lengthSync()});
      return file.path;
    } on Object catch (e) {
      diag.warn(DiagStage.diagnostics, 'payload_dump', 'could not write payload: $e');
      return null;
    }
  }
}
