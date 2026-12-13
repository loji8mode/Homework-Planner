import 'dart:async';
import 'dart:convert';
import 'dart:io' show IOException, InternetAddress, InternetAddressType;

import 'package:http/http.dart' as http;

import '../../domain/server_limits.dart';
import 'api_exception.dart';
import 'api_models.dart';
import 'pc_api.dart';

class _Reply {
  const _Reply(this.status, this.bytes);

  final int status;
  final List<int> bytes;
}

/// HTTP client for the PC API (protocol 1.x).
///
/// Notes taken from the server source:
///  * Auth is `Authorization: Bearer <token>` (exact "Bearer ").
///  * The server only understands Content-Length request bodies; http.Client
///    sets it for byte bodies, so the body is always sent as UTF-8 bytes.
///  * Replies are decoded as UTF-8 explicitly: the server sends
///    `Content-Type: application/json` without a charset, and Ukrainian text
///    must not be decoded as Latin-1.
class PcApiClient implements PcApi {
  PcApiClient({
    required Uri baseUrl,
    required String token,
    http.Client? httpClient,
    this.authenticatedHealth = false,
    this.requestTimeout = const Duration(seconds: 20),
  })  : _base = baseUrl,
        _token = token.trim(),
        _http = httpClient ?? http.Client(),
        _ownsClient = httpClient == null;

  final Uri _base;
  final String _token;
  final http.Client _http;
  final bool _ownsClient;
  final Duration requestTimeout;
  final bool authenticatedHealth;

  @override
  void close() {
    if (_ownsClient) _http.close();
  }

  Uri _uri(String path) {
    var basePath = _base.path;
    while (basePath.endsWith('/')) {
      basePath = basePath.substring(0, basePath.length - 1);
    }
    return _base.replace(path: '$basePath$path');
  }

  Future<_Reply> _send(
    String method,
    String path, {
    List<int>? body,
    bool authenticated = true,
  }) async {
    final headers = <String, String>{'Accept': 'application/json'};
    if (authenticated) headers['Authorization'] = 'Bearer $_token';
    try {
      final request = http.Request(method, _uri(path))
        ..headers.addAll(headers)
        ..followRedirects = false;
      if (body != null) {
        request.headers['Content-Type'] = 'application/json; charset=utf-8';
        request.bodyBytes = body;
      }
      final res = await _http.send(request).then(http.Response.fromStream)
          .timeout(requestTimeout);
      return _Reply(res.statusCode, res.bodyBytes);
    } on TimeoutException {
      throw const ApiException(
        ApiFailureKind.timeout,
        'The PC did not answer in time.',
      );
    } on http.ClientException catch (e) {
      throw ApiException(
        ApiFailureKind.network,
        'Cannot reach the PC server: ${e.message}',
      );
    } on IOException catch (e) {
      throw ApiException(ApiFailureKind.network, 'Network error: $e');
    }
  }

  /// Telegram has a separate ephemeral route on the private PC address.
  Future<Map<String, dynamic>> extractTelegram(Map<String, Object?> evidence, {bool asynchronous = false}) async {
    final host = _base.host;
    final address = InternetAddress.tryParse(host);
    final bytes = address?.rawAddress;
    final local = address?.type == InternetAddressType.IPv4 && bytes != null &&
        (bytes[0] == 10 || bytes[0] == 127 ||
         (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
         (bytes[0] == 192 && bytes[1] == 168));
    if (!local || _base.userInfo.isNotEmpty || _base.hasQuery || _base.hasFragment) {
      throw const ApiException(ApiFailureKind.invalidRequest, 'Telegram inference requires a private IPv4 PC address.');
    }
    if (asynchronous) {
      final submitted = await _send('POST', '/api/v1/telegram/jobs',
        body: utf8.encode(jsonEncode(evidence)));
      if (submitted.status != 202) throw _errorFrom(submitted);
      final id = _decodeObject(submitted.bytes)?['job_id'];
      if (id is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(id)) {
        throw const ApiException(ApiFailureKind.invalidResponse, 'Invalid processing identifier.');
      }
      final elapsed = Stopwatch()..start();
      while (elapsed.elapsed < const Duration(minutes: 2)) {
        await Future<void>.delayed(const Duration(seconds: 2));
        final result = await _send('GET', '/api/v1/telegram/jobs/$id');
        if (result.status == 202) continue;
        if (result.status != 200) throw _errorFrom(result);
        final output = _decodeObject(result.bytes);
        if (output != null) return output;
        throw const ApiException(ApiFailureKind.invalidResponse, 'Invalid proposal batch.');
      }
      throw const ApiException(ApiFailureKind.timeout, 'Processing is still pending.');
    }
    final request = http.Request('POST', _uri('/api/v1/telegram/proposals'))
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer $_token'
      ..headers['Content-Type'] = 'application/json; charset=utf-8'
      ..bodyBytes = utf8.encode(jsonEncode(evidence));
    final result = await _http.send(request).then(http.Response.fromStream)
        .timeout(const Duration(seconds: 100));
    if (result.statusCode != 200) {
      throw const ApiException(ApiFailureKind.invalidResponse, 'The private Qwen server did not return a proposal batch.');
    }
    final decoded = _decodeObject(result.bodyBytes);
    if (decoded == null) {
      throw const ApiException(ApiFailureKind.invalidResponse, 'The Qwen proposal response was invalid.');
    }
    return decoded;
  }

  Map<String, dynamic>? _decodeObject(List<int> bytes) {
    try {
      final v = jsonDecode(utf8.decode(bytes));
      return v is Map<String, dynamic> ? v : null;
    } on FormatException {
      return null;
    }
  }

  static String? _string(Object? v) => v is String ? v : null;

  /// Decodes a 2xx body and checks protocol_version.
  Map<String, dynamic> _envelope(_Reply r) {
    final body = _decodeObject(r.bytes);
    if (body == null) {
      throw ApiException(
        ApiFailureKind.invalidResponse,
        'The server did not answer with a JSON object. Is the URL the PC server?',
        httpStatus: r.status,
      );
    }
    final pv = body['protocol_version'];
    if (pv is! String) {
      throw ApiException(
        ApiFailureKind.invalidResponse,
        'The reply has no protocol_version. Is the URL the PC server?',
        httpStatus: r.status,
      );
    }
    if (pv.split('.').first != '1') {
      throw ApiException(
        ApiFailureKind.protocolMismatch,
        'The server speaks protocol $pv; this app supports 1.x.',
        httpStatus: r.status,
      );
    }
    return body;
  }

  ApiException _errorFrom(_Reply r) {
    final body = _decodeObject(r.bytes);
    final err = body?['error'];
    String? code;
    String? message;
    final details = <String>[];
    if (err is Map<String, dynamic>) {
      code = _string(err['code']);
      message = _string(err['message']);
      final d = err['details'];
      if (d is Map<String, dynamic>) {
        final errors = d['errors'];
        if (errors is List) details.addAll(errors.whereType<String>());
      }
    }
    final kind = switch (r.status) {
      401 => ApiFailureKind.unauthorized,
      400 => ApiFailureKind.invalidRequest,
      413 => ApiFailureKind.payloadTooLarge,
      429 => ApiFailureKind.queueFull,
      404 => ApiFailureKind.notFound,
      409 => ApiFailureKind.notReady,
      422 => ApiFailureKind.jobFailed,
      >= 500 => ApiFailureKind.serverError,
      _ => ApiFailureKind.invalidResponse,
    };
    message ??= kind == ApiFailureKind.serverError
        ? 'The PC server is unavailable (HTTP ${r.status}).'
        : 'HTTP ${r.status}';
    return ApiException(
      kind,
      message,
      httpStatus: r.status,
      errorCode: code,
      details: details,
    );
  }

  @override
  Future<HealthInfo> health() async {
    final r = await _send('GET', authenticatedHealth ? '/api/v1/service' : '/api/v1/health', authenticated: authenticatedHealth);
    if (r.status != 200) throw _errorFrom(r);
    final body = _envelope(r);
    if (body['status'] != 'ok') {
      throw ApiException(
        ApiFailureKind.invalidResponse,
        'The health endpoint did not report status ok.',
        httpStatus: r.status,
      );
    }
    return HealthInfo(
      protocolVersion: body['protocol_version'] as String,
      modelName: _string(body['model_name']),
      llamaReachable: switch (body['llama_reachable']) {
        final bool reachable => reachable,
        _ => null,
      },
    );
  }

  @override
  Future<void> checkToken() async {
    final r = await _send('GET', '/api/v1/jobs/token-check-probe');
    if (r.status == 404) {
      // A 404 only proves the token if it is the PC's own error envelope
      // (some other web server may also answer 404).
      final body = _decodeObject(r.bytes);
      final err = body?['error'];
      if (body != null &&
          body['protocol_version'] is String &&
          err is Map<String, dynamic> &&
          err['code'] == 'not_found') {
        return;
      }
      throw ApiException(
        ApiFailureKind.invalidResponse,
        'Unexpected reply. Is the URL the PC server?',
        httpStatus: 404,
      );
    }
    throw _errorFrom(r);
  }

  @override
  Future<String> submitJob(Map<String, dynamic> request) async {
    final bytes = utf8.encode(jsonEncode(request));
    if (bytes.length > ServerLimits.maxRequestBytes) {
      throw ApiException(
        ApiFailureKind.payloadTooLarge,
        'Request is ${bytes.length} bytes; the server accepts at most '
        '${ServerLimits.maxRequestBytes}.',
      );
    }
    final r = await _send('POST', '/api/v1/jobs', body: bytes);
    if (r.status < 200 || r.status >= 300) throw _errorFrom(r);
    final body = _envelope(r);
    final id = body['job_id'];
    if (id is! String || id.isEmpty) {
      throw ApiException(
        ApiFailureKind.invalidResponse,
        'The reply to job creation has no job_id.',
        httpStatus: r.status,
      );
    }
    return id;
  }

  @override
  Future<JobStatusInfo> jobStatus(String jobId) async {
    final r = await _send('GET', '/api/v1/jobs/${Uri.encodeComponent(jobId)}');
    if (r.status != 200) throw _errorFrom(r);
    final body = _envelope(r);
    final state = JobState.parse(body['status']);
    if (state == null || body['job_id'] != jobId) {
      throw ApiException(
        ApiFailureKind.invalidResponse,
        'The job status reply is malformed.',
        httpStatus: r.status,
      );
    }
    String? code;
    String? message;
    if (state == JobState.failed) {
      final err = body['error'];
      if (err is Map<String, dynamic>) {
        code = _string(err['code']);
        message = _string(err['message']);
      }
    }
    return JobStatusInfo(
      jobId: jobId,
      state: state,
      errorCode: code,
      errorMessage: message,
    );
  }

  @override
  Future<Map<String, dynamic>> jobResult(String jobId) async {
    final r = await _send(
      'GET',
      '/api/v1/jobs/${Uri.encodeComponent(jobId)}/result',
    );
    if (r.status != 200) throw _errorFrom(r);
    return _envelope(r);
  }
}
