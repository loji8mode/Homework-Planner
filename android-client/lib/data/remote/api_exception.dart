enum ApiFailureKind {
  /// No connection, DNS/TLS failure, connection reset.
  network,
  timeout,

  /// HTTP 401: token missing or rejected.
  unauthorized,

  /// HTTP 400: the server rejected our request body (a client bug).
  invalidRequest,
  payloadTooLarge,

  /// HTTP 429: the PC's job queue is full.
  queueFull,

  /// HTTP 404 (unknown job, or a job owned by someone else).
  notFound,

  /// HTTP 409: the result was requested before the job completed.
  notReady,

  /// HTTP 422 on the result endpoint: the job failed.
  jobFailed,

  /// HTTP 5xx, including gateway errors from a tunnel whose origin is down.
  serverError,

  /// The reply was not what the protocol says (not JSON, missing fields...).
  invalidResponse,

  /// The server speaks a protocol major version this app does not support.
  protocolMismatch,
}

class ApiException implements Exception {
  const ApiException(
    this.kind,
    this.message, {
    this.httpStatus,
    this.errorCode,
    this.details = const [],
  });

  final ApiFailureKind kind;
  final String message;
  final int? httpStatus;

  /// The server's error.code, when the reply carried an error envelope.
  final String? errorCode;

  /// The server's error.details.errors[] (validation messages), if any.
  final List<String> details;

  /// Worth retrying later without changing anything: PC off, tunnel down, busy.
  bool get isTransient =>
      kind == ApiFailureKind.network ||
      kind == ApiFailureKind.timeout ||
      kind == ApiFailureKind.serverError ||
      kind == ApiFailureKind.queueFull;

  @override
  String toString() {
    final parts = <String>[kind.name];
    if (httpStatus != null) parts.add('HTTP $httpStatus');
    if (errorCode != null) parts.add(errorCode!);
    return 'ApiException(${parts.join(', ')}): $message';
  }
}
