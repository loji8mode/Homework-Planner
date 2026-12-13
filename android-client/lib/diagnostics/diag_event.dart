// Diagnostic event model. Pure Dart (no Flutter imports) so the CLI can run
// under a plain `dart run`.
//
// The JSON shape produced by [DiagEvent.toJson] is a STABLE, versioned format
// (see README_DIAGNOSTICS.md, "Формат подій"). Add fields freely; never rename
// or repurpose an existing one without bumping [DiagEvent.schemaVersion].

import '../data/remote/api_exception.dart';
import '../domain/source.dart';

/// Severity, most severe first. A sink with threshold T shows every event whose
/// level is at least as severe as T.
enum DiagLevel {
  error('ERROR'),
  warn('WARN'),
  info('INFO'),
  debug('DEBUG'),
  trace('TRACE');

  const DiagLevel(this.label);
  final String label;

  bool enabledAt(DiagLevel threshold) => index <= threshold.index;

  static DiagLevel? parse(String? s) {
    if (s == null) return null;
    final v = s.trim().toLowerCase();
    for (final l in values) {
      if (l.name == v) return l;
    }
    return null;
  }
}

/// Pipeline stage names. One stable vocabulary for every event.
abstract final class DiagStage {
  static const cli = 'cli';
  static const dbOpen = 'db_open';
  static const importRead = 'import_read';
  static const importParse = 'import_parse';
  static const importWindow = 'import_window';
  static const importSource = 'import_source';
  static const importPersist = 'import_persist';
  static const fileProbe = 'file_probe';
  static const documentExtraction = 'document_extraction';
  static const persistVerify = 'persist_verify';
  static const linkFetch = 'link_fetch';
  static const collect = 'collect';
  static const batchEligibility = 'batch_eligibility';
  static const batchPlan = 'batch_plan';
  static const outbox = 'outbox';
  static const pcConnect = 'pc_connect';
  static const httpSubmit = 'http_submit';
  static const jobPoll = 'job_poll';
  static const httpResult = 'http_result';
  static const resultValidate = 'result_validate';
  static const taskMerge = 'task_merge';
  static const taskPersist = 'task_persist';
  static const diagnostics = 'diagnostics';

  /// Coarse pipeline phase of a stage, used to say WHERE a run failed.
  static String phaseOf(String stage) => switch (stage) {
        importRead ||
        importParse ||
        importWindow ||
        importSource ||
        importPersist ||
        fileProbe ||
        documentExtraction ||
        persistVerify ||
        linkFetch ||
        collect =>
          'collection',
        batchEligibility || batchPlan || outbox => 'batch_creation',
        pcConnect || httpSubmit => 'http_submission',
        jobPoll || httpResult => 'server_processing',
        resultValidate => 'result_validation',
        taskMerge || taskPersist => 'task_merging',
        dbOpen => 'database',
        _ => 'other',
      };
}

/// Values of [DiagEvent.result].
abstract final class DiagResult {
  static const ok = 'ok';
  static const failed = 'failed';
  static const unsupported = 'unsupported';
  static const skipped = 'skipped';
  static const inserted = 'inserted';
  static const updated = 'updated';
  static const unchanged = 'unchanged';
}

/// Stable machine-readable error codes (snake_case). Never reuse a code for a
/// different meaning.
abstract final class DiagCode {
  // environment / input
  static const usageError = 'usage_error';
  static const dbNotFound = 'db_not_found';
  static const dbSchemaMismatch = 'db_schema_mismatch';
  static const exportDirMissing = 'export_dir_missing';
  static const resultJsonMissing = 'result_json_missing';
  static const resultJsonInvalid = 'result_json_invalid';
  static const notConfigured = 'not_configured';
  // attachments / documents
  static const attachmentsDirMissing = 'attachments_dir_missing';
  static const attachmentPlaceholder = 'attachment_placeholder';
  static const attachmentLocationUnknown = 'attachment_location_unknown';
  static const attachmentPathInvalid = 'attachment_path_invalid';
  static const attachmentNotFound = 'attachment_not_found';
  static const documentReadError = 'document_read_error';
  static const documentTooLarge = 'document_too_large';
  static const documentPdfUnsupported = 'document_pdf_unsupported';
  static const documentTypeUnsupported = 'document_type_unsupported';
  static const documentFormatError = 'document_format_error';
  static const documentDecodeError = 'document_decode_error';
  static const documentEmpty = 'document_empty';
  // persistence
  static const sqliteWriteFailed = 'sqlite_write_failed';
  static const persistMismatch = 'persist_mismatch';
  static const explainerDivergence = 'explainer_divergence';
  // links
  static const linkFetchFailed = 'link_fetch_failed';
  static const linkUnsupported = 'link_unsupported';
  // PC server
  static const authRejected = 'auth_rejected';
  static const pcUnreachable = 'pc_unreachable';
  static const pcTimeout = 'pc_timeout';
  static const pcBusy = 'pc_busy';
  static const pcInvalidRequest = 'pc_invalid_request';
  static const pcPayloadTooLarge = 'pc_payload_too_large';
  static const pcNotFound = 'pc_job_not_found';
  static const pcServerError = 'pc_server_error';
  static const pcInvalidResponse = 'pc_invalid_response';
  static const pcProtocolMismatch = 'pc_protocol_mismatch';
  static const pcJobFailed = 'pc_job_failed';
  static const llmUnavailable = 'llm_unavailable';
  static const resultInvalid = 'result_invalid';
  static const internalError = 'internal_error';

  static String fromApiKind(ApiFailureKind k) => switch (k) {
        ApiFailureKind.network => pcUnreachable,
        ApiFailureKind.timeout => pcTimeout,
        ApiFailureKind.unauthorized => authRejected,
        ApiFailureKind.invalidRequest => pcInvalidRequest,
        ApiFailureKind.payloadTooLarge => pcPayloadTooLarge,
        ApiFailureKind.queueFull => pcBusy,
        ApiFailureKind.notFound => pcNotFound,
        ApiFailureKind.notReady => pcBusy,
        ApiFailureKind.jobFailed => pcJobFailed,
        ApiFailureKind.serverError => pcServerError,
        ApiFailureKind.invalidResponse => pcInvalidResponse,
        ApiFailureKind.protocolMismatch => pcProtocolMismatch,
      };

  /// Maps the app's own `resolve_error` text (produced by DocumentExtractor and
  /// TelegramImportService) to a stable code. Matching is by phrase because the
  /// producers return free text; unknown text falls back to a state-based code.
  static String forResolveError(ResolveState state, String? error) {
    final e = (error ?? '').toLowerCase();
    if (e.contains('cannot read the file')) return documentReadError;
    if (e.contains('the limit is')) return documentTooLarge;
    if (e.contains('pdf text extraction')) return documentPdfUnsupported;
    if (e.contains('unsupported file type')) return documentTypeUnsupported;
    if (e.contains('not a readable .docx')) return documentFormatError;
    if (e.contains('word/document.xml was not found')) return documentFormatError;
    if (e.contains('could not decode word/document.xml')) return documentDecodeError;
    if (e.contains('no readable text')) return documentEmpty;
    if (e.contains('attachments folder was not found')) return attachmentsDirMissing;
    if (e.contains('location on disk is not known')) return attachmentLocationUnknown;
    if (e.contains('invalid or points outside')) return attachmentPathInvalid;
    return state == ResolveState.failed ? documentReadError : documentTypeUnsupported;
  }
}

/// One diagnostic event. Contains NO message text, extracted document text, or
/// credentials by default; see Redactor and the payload dumper for opt-in capture.
class DiagEvent {
  DiagEvent({
    required this.timestamp,
    required this.runId,
    required this.seq,
    required this.level,
    required this.stage,
    required this.operation,
    required this.message,
    this.result,
    this.errorCode,
    this.sourceId,
    this.itemId,
    this.outboxId,
    this.jobId,
    this.kind,
    this.durationMs,
    this.data = const {},
  });

  static const int schemaVersion = 1;

  final DateTime timestamp;
  final String runId;

  /// Monotonic per run; lets a reader restore order when timestamps tie.
  final int seq;
  final DiagLevel level;
  final String stage;
  final String operation;
  final String message;

  /// One of [DiagResult] (or null for purely informational events).
  final String? result;
  final String? errorCode;
  final int? sourceId;
  final int? itemId;

  /// Local outbox row id (sync_jobs.id).
  final int? outboxId;

  /// PC server job id.
  final String? jobId;
  final String? kind;
  final int? durationMs;
  final Map<String, Object?> data;

  Map<String, Object?> toJson() => {
        'v': schemaVersion,
        'ts': isoWithOffset(timestamp),
        'run_id': runId,
        'seq': seq,
        'level': level.label,
        'stage': stage,
        'op': operation,
        if (result != null) 'result': result,
        if (errorCode != null) 'error_code': errorCode,
        if (sourceId != null) 'source_id': sourceId,
        if (itemId != null) 'item_id': itemId,
        if (outboxId != null) 'outbox_id': outboxId,
        if (jobId != null) 'job_id': jobId,
        if (kind != null) 'kind': kind,
        if (durationMs != null) 'duration_ms': durationMs,
        'message': message,
        if (data.isNotEmpty) 'data': data,
      };
}

/// ISO-8601 with an explicit UTC offset, e.g. 2026-10-12T12:00:00.123+03:00.
String isoWithOffset(DateTime t) {
  final l = t.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  final off = l.timeZoneOffset;
  final sign = off.isNegative ? '-' : '+';
  final abs = off.abs();
  final base = l.toIso8601String();
  final noZone = base.endsWith('Z') ? base.substring(0, base.length - 1) : base;
  return '$noZone$sign${two(abs.inHours)}:${two(abs.inMinutes.remainder(60))}';
}
