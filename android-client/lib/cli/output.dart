import 'dart:convert';

/// Collects a command's result as readable text AND as a JSON map, so the same
/// command serves a human and `--json` without a second code path.
class CommandOutput {
  final StringBuffer _text = StringBuffer();
  final Map<String, Object?> data = {};

  String get text => _text.toString();

  /// Human text only.
  void say([String line = '']) => _text.writeln(line);

  /// Machine data only.
  void set(String key, Object? value) => data[key] = value;

  /// Both: a `label  value` line and `data[key] = value`.
  void kv(String key, Object? value, {String? label}) {
    data[key] = value;
    _text.writeln('${(label ?? key).padRight(26)} $value');
  }

  void section(String title) {
    _text
      ..writeln()
      ..writeln(title)
      ..writeln('-' * title.length);
  }

  void table(List<String> headers, List<List<Object?>> rows) {
    final widths = [for (final h in headers) h.length];
    final cells = [
      for (final r in rows) [for (final c in r) '${c ?? ''}'],
    ];
    for (final r in cells) {
      for (var i = 0; i < r.length && i < widths.length; i++) {
        if (r[i].length > widths[i]) widths[i] = r[i].length;
      }
    }
    String line(List<String> r) => [
          for (var i = 0; i < widths.length; i++) (i < r.length ? r[i] : '').padRight(widths[i]),
        ].join('  ').trimRight();
    _text.writeln(line(headers));
    _text.writeln(line([for (final w in widths) '-' * w]));
    for (final r in cells) {
      _text.writeln(line(r));
    }
  }

  String toJsonText({
    required bool ok,
    required int exitCode,
    required String runId,
    String? logFile,
  }) =>
      const JsonEncoder.withIndent('  ').convert({
        'ok': ok,
        'exit_code': exitCode,
        'run_id': runId,
        if (logFile != null) 'log_file': logFile,
        'data': data,
      });
}
