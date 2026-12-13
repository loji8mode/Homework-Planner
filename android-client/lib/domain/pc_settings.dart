/// Connection settings for the PC server. Nothing here is hard-coded to a
/// domain or IP: the user enters the base URL (LAN address in development,
/// the HTTPS tunnel URL in production).
class PcSettings {
  const PcSettings({
    this.baseUrl = '',
    this.token = '',
    this.timezone = 'Europe/Kyiv',
    this.batchByteBudget = defaultBatchByteBudget,
  });

  /// Conservative share of the server's ~24 KB prompt budget (which also has
  /// to hold per-message prefixes). Tune on the real machine.
  static const int defaultBatchByteBudget = 16 * 1024;
  static const int minBatchByteBudget = 2 * 1024;
  static const int maxBatchByteBudget = 22 * 1024;

  final String baseUrl;
  final String token;

  /// IANA name, e.g. Europe/Kyiv. Only informational for the PC (it is put
  /// into the prompt; date maths uses the local wall-clock time we send).
  final String timezone;
  final int batchByteBudget;

  bool get isConfigured =>
      validateBaseUrl(baseUrl) == null && validateToken(token) == null;

  Uri get baseUri => Uri.parse(baseUrl.trim());

  PcSettings copyWith({
    String? baseUrl,
    String? token,
    String? timezone,
    int? batchByteBudget,
  }) =>
      PcSettings(
        baseUrl: baseUrl ?? this.baseUrl,
        token: token ?? this.token,
        timezone: timezone ?? this.timezone,
        batchByteBudget: batchByteBudget ?? this.batchByteBudget,
      );
}

String? validateBaseUrl(String value) {
  final s = value.trim();
  if (s.isEmpty) return 'Enter the server URL';
  final u = Uri.tryParse(s);
  if (u == null ||
      !(u.scheme == 'http' || u.scheme == 'https') ||
      u.host.isEmpty) {
    return 'Use a full URL such as https://pc.example.com or http://192.168.1.10:8080';
  }
  // A host that consists only of digits and dots must be a real IPv4 address.
  // This catches the easy typo of a dot instead of a colon before the port
  // (http://127.0.0.1.8080), which would otherwise fail later as a host lookup.
  if (RegExp(r'^[0-9.]+$').hasMatch(u.host) && !_isIpv4(u.host)) {
    return 'That is not a valid IP address. Put a colon before the port, '
        'e.g. http://127.0.0.1:8080';
  }
  return null;
}

bool _isIpv4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return false;
  for (final part in parts) {
    final n = int.tryParse(part);
    if (n == null || n > 255) return false;
  }
  return true;
}

String? validateToken(String value) {
  final s = value.trim();
  if (s.isEmpty) return 'Enter the API token';
  if (!RegExp(r'^[\x21-\x7E]+$').hasMatch(s)) {
    return 'The token must not contain spaces or non-ASCII characters';
  }
  return null;
}

String? validateTimezone(String value) {
  final ok = RegExp(r'^[A-Za-z][A-Za-z0-9_+\-]*(/[A-Za-z0-9_+\-]+)*$')
      .hasMatch(value.trim());
  return ok ? null : 'Use an IANA name such as Europe/Kyiv';
}
