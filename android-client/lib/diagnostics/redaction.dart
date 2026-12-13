// Secret redaction. Every event passes through [Redactor.value] before it is
// written anywhere, so a credential that leaks into an exception message or a
// URL still never reaches a log file, the console or a diagnostic bundle.

abstract final class Redactor {
  static final Set<String> _secrets = <String>{};

  /// Registers an exact secret value (e.g. the bearer token). Any occurrence of
  /// it, anywhere, is replaced by `<redacted-secret>`. Very short values are
  /// ignored because they would corrupt unrelated text.
  static void registerSecret(String? value) {
    final v = value?.trim() ?? '';
    if (v.length >= 6) _secrets.add(v);
  }

  /// For tests only.
  static void clearSecrets() => _secrets.clear();

  static final RegExp _bearer =
      RegExp(r'(Bearer\s+)[A-Za-z0-9._~+/=-]{8,}', caseSensitive: false);
  // keyword (token / secret / password / passphrase / api key) = value
  static final RegExp _keyValue = RegExp(
    r'((?:token|secret|password|passphrase|api[_-]?key)[\x22\x27]?\s*[=:]\s*[\x22\x27]?)[A-Za-z0-9+/_=.-]{12,}',
    caseSensitive: false,
  );
  static final RegExp _urlUserInfo = RegExp(r'(://[^/\s:@]+:)[^@/\s]+@');
  static final RegExp _privateKey = RegExp(r'-----BEGIN [A-Z ]*PRIVATE KEY-----');

  static const List<String> _sensitiveKeyParts = [
    'token',
    'authorization',
    'password',
    'passwd',
    'secret',
    'api_key',
    'apikey',
    'cookie',
    'session_id',
    'private_key',
  ];

  static bool isSensitiveKey(String key) {
    final k = key.toLowerCase();
    // "max_context_tokens" style counters are not credentials.
    if (k.endsWith('_count') || k.endsWith('_tokens') || k.endsWith('_len')) {
      return false;
    }
    return _sensitiveKeyParts.any(k.contains);
  }

  /// Redacts free text.
  static String text(String s) {
    var out = s;
    for (final secret in _secrets) {
      out = out.replaceAll(secret, '<redacted-secret>');
    }
    out = out.replaceAllMapped(_bearer, (m) => '${m[1]}<redacted>');
    out = out.replaceAllMapped(_keyValue, (m) => '${m[1]}<redacted>');
    out = out.replaceAllMapped(_urlUserInfo, (m) => '${m[1]}<redacted>@');
    out = out.replaceAll(_privateKey, '<redacted-private-key>');
    return out;
  }

  /// Redacts any JSON-like value recursively; values under sensitive keys are
  /// replaced wholesale.
  static Object? value(Object? v, {String? key}) {
    if (key != null && isSensitiveKey(key) && v != null) return '<redacted>';
    if (v == null || v is num || v is bool) return v;
    if (v is String) return text(v);
    if (v is Map) {
      return <String, Object?>{
        for (final e in v.entries) '${e.key}': value(e.value, key: '${e.key}'),
      };
    }
    if (v is Iterable) return [for (final x in v) value(x)];
    return text(v.toString());
  }

  /// Names (never values) of credential-looking content found in [s]. Used to
  /// validate a diagnostic bundle before it is handed out. A value that was
  /// already redacted (`<redacted>`) cannot match these patterns.
  static List<String> findSecrets(String s) {
    final found = <String>[];
    for (final secret in _secrets) {
      if (s.contains(secret)) {
        found.add('registered-secret');
        break;
      }
    }
    if (_bearer.hasMatch(s)) found.add('bearer-token');
    if (_keyValue.hasMatch(s)) found.add('keyword-value');
    if (_privateKey.hasMatch(s)) found.add('private-key');
    return found;
  }
}
