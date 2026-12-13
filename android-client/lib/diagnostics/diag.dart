import 'dart:convert';

import 'diag_event.dart';
import 'diag_sinks.dart';
import 'redaction.dart';

/// One stage outcome, recorded whenever an event carries a `result`.
class StageRecord {
  const StageRecord({
    required this.stage,
    required this.operation,
    required this.result,
    required this.level,
    required this.timestamp,
    this.errorCode,
    this.message = '',
  });

  final String stage;
  final String operation;
  final String result;
  final DiagLevel level;
  final DateTime timestamp;
  final String? errorCode;
  final String message;

  bool get isFailure => result == DiagResult.failed;
  bool get isSuccess => result == DiagResult.ok;
  String get phase => DiagStage.phaseOf(stage);

  Map<String, Object?> toJson() => {
        'stage': stage,
        'op': operation,
        'result': result,
        'phase': phase,
        if (errorCode != null) 'error_code': errorCode,
        'ts': isoWithOffset(timestamp),
        if (message.isNotEmpty) 'message': message,
      };
}

/// What happened in a run, derived only from recorded events (evidence).
class RunSummary {
  RunSummary({
    required this.runId,
    required this.stages,
    required this.errorCount,
    required this.warnCount,
  });

  final String runId;
  final List<StageRecord> stages;
  final int errorCount;
  final int warnCount;

  StageRecord? get firstFailure {
    for (final s in stages) {
      if (s.isFailure) return s;
    }
    return null;
  }

  /// Last successful stage BEFORE the first failure (or the last success overall
  /// when nothing failed).
  StageRecord? get lastSuccess {
    final fail = firstFailure;
    StageRecord? last;
    for (final s in stages) {
      if (fail != null && identical(s, fail)) break;
      if (s.isSuccess) last = s;
    }
    return last;
  }

  bool get succeeded => firstFailure == null && errorCount == 0;

  Map<String, Object?> toJson() => {
        'run_id': runId,
        'succeeded': succeeded,
        'errors': errorCount,
        'warnings': warnCount,
        'last_successful_stage': lastSuccess?.toJson(),
        'first_failed_stage': firstFailure?.toJson(),
        'failure_phase': firstFailure?.phase,
      };

  String toText() {
    final b = StringBuffer()
      ..writeln('Run: $runId')
      ..writeln('Errors: $errorCount, warnings: $warnCount');
    final ok = lastSuccess;
    final bad = firstFailure;
    b.writeln(ok == null
        ? 'Last successful stage: (none recorded)'
        : 'Last successful stage: ${ok.stage}/${ok.operation}');
    if (bad == null) {
      b.writeln('First failed stage: (none)');
    } else {
      b.writeln('First failed stage: ${bad.stage}/${bad.operation}'
          ' [phase: ${bad.phase}]'
          '${bad.errorCode != null ? ' code=${bad.errorCode}' : ''}');
    }
    return b.toString();
  }

  /// Builds a summary from parsed JSONL events (e.g. a stored log file).
  static RunSummary fromEventMaps(String runId, Iterable<Map<String, dynamic>> events) {
    final stages = <StageRecord>[];
    var errors = 0;
    var warns = 0;
    for (final e in events) {
      final level = DiagLevel.parse((e['level'] as String?)?.toLowerCase());
      if (level == DiagLevel.error) errors++;
      if (level == DiagLevel.warn) warns++;
      final result = e['result'] as String?;
      if (result == null) continue;
      stages.add(StageRecord(
        stage: (e['stage'] as String?) ?? '',
        operation: (e['op'] as String?) ?? '',
        result: result,
        level: level ?? DiagLevel.info,
        timestamp: DateTime.tryParse((e['ts'] as String?) ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0),
        errorCode: e['error_code'] as String?,
        message: (e['message'] as String?) ?? '',
      ));
    }
    return RunSummary(runId: runId, stages: stages, errorCount: errors, warnCount: warns);
  }
}

/// Structured logger for one CLI run. Every event is redacted before it reaches
/// a sink. Correlation across the pipeline is by shared ids on events:
/// source_id -> item_id -> outbox_id -> job_id (see README_DIAGNOSTICS.md).
class Diag {
  Diag({
    required this.runId,
    List<DiagSink> sinks = const [],
    DateTime Function()? clock,
    this.command = '',
  })  : _sinks = List.of(sinks),
        _clock = clock ?? DateTime.now;

  /// A logger that records into memory only (tests).
  factory Diag.memory({String runId = 'test-run'}) {
    final mem = MemorySink();
    return Diag(runId: runId, sinks: [mem]).._memory = mem;
  }

  final String runId;
  final String command;
  final List<DiagSink> _sinks;
  final DateTime Function() _clock;
  MemorySink? _memory;
  int _seq = 0;
  int errorCount = 0;
  int warnCount = 0;
  final List<StageRecord> _stages = [];

  /// Events recorded by [Diag.memory].
  List<DiagEvent> get events => _memory?.events ?? const [];

  void addSink(DiagSink sink) => _sinks.add(sink);

  void log(
    DiagLevel level,
    String stage,
    String operation,
    String message, {
    String? result,
    String? errorCode,
    int? sourceId,
    int? itemId,
    int? outboxId,
    String? jobId,
    String? kind,
    int? durationMs,
    Map<String, Object?>? data,
    Object? error,
    StackTrace? stack,
  }) {
    final extra = <String, Object?>{...?data};
    if (error != null) {
      extra['error_type'] = error.runtimeType.toString();
      extra['error'] = error.toString();
    }
    if (stack != null) {
      final s = stack.toString();
      extra['stack'] = s.length > 4000 ? '${s.substring(0, 4000)}...' : s;
    }
    final now = _clock();
    final event = DiagEvent(
      timestamp: now,
      runId: runId,
      seq: ++_seq,
      level: level,
      stage: stage,
      operation: operation,
      message: Redactor.text(message),
      result: result,
      errorCode: errorCode,
      sourceId: sourceId,
      itemId: itemId,
      outboxId: outboxId,
      jobId: jobId,
      kind: kind,
      durationMs: durationMs,
      data: (Redactor.value(extra) as Map).cast<String, Object?>(),
    );
    if (level == DiagLevel.error) errorCount++;
    if (level == DiagLevel.warn) warnCount++;
    if (result != null) {
      _stages.add(StageRecord(
        stage: stage,
        operation: operation,
        result: result,
        level: level,
        timestamp: now,
        errorCode: errorCode,
        message: event.message,
      ));
    }
    for (final s in _sinks) {
      s.write(event);
    }
  }

  void error(String stage, String op, String message,
          {String? result,
          String? errorCode,
          int? sourceId,
          int? itemId,
          int? outboxId,
          String? jobId,
          String? kind,
          int? durationMs,
          Map<String, Object?>? data,
          Object? error,
          StackTrace? stack}) =>
      log(DiagLevel.error, stage, op, message,
          result: result ?? DiagResult.failed,
          errorCode: errorCode,
          sourceId: sourceId,
          itemId: itemId,
          outboxId: outboxId,
          jobId: jobId,
          kind: kind,
          durationMs: durationMs,
          data: data,
          error: error,
          stack: stack);

  void warn(String stage, String op, String message,
          {String? result,
          String? errorCode,
          int? sourceId,
          int? itemId,
          int? outboxId,
          String? jobId,
          String? kind,
          int? durationMs,
          Map<String, Object?>? data}) =>
      log(DiagLevel.warn, stage, op, message,
          result: result,
          errorCode: errorCode,
          sourceId: sourceId,
          itemId: itemId,
          outboxId: outboxId,
          jobId: jobId,
          kind: kind,
          durationMs: durationMs,
          data: data);

  void info(String stage, String op, String message,
          {String? result,
          int? sourceId,
          int? itemId,
          int? outboxId,
          String? jobId,
          String? kind,
          int? durationMs,
          Map<String, Object?>? data}) =>
      log(DiagLevel.info, stage, op, message,
          result: result,
          sourceId: sourceId,
          itemId: itemId,
          outboxId: outboxId,
          jobId: jobId,
          kind: kind,
          durationMs: durationMs,
          data: data);

  void debug(String stage, String op, String message,
          {String? result,
          int? sourceId,
          int? itemId,
          int? outboxId,
          String? jobId,
          String? kind,
          int? durationMs,
          Map<String, Object?>? data}) =>
      log(DiagLevel.debug, stage, op, message,
          result: result,
          sourceId: sourceId,
          itemId: itemId,
          outboxId: outboxId,
          jobId: jobId,
          kind: kind,
          durationMs: durationMs,
          data: data);

  void trace(String stage, String op, String message,
          {int? sourceId,
          int? itemId,
          int? outboxId,
          String? jobId,
          String? kind,
          Map<String, Object?>? data}) =>
      log(DiagLevel.trace, stage, op, message,
          sourceId: sourceId,
          itemId: itemId,
          outboxId: outboxId,
          jobId: jobId,
          kind: kind,
          data: data);

  /// Starts a timed operation. Call [DiagTimer.ok] or [DiagTimer.fail] once.
  DiagTimer start(
    String stage,
    String operation, {
    int? sourceId,
    int? itemId,
    int? outboxId,
    String? jobId,
    String? kind,
    String? message,
  }) {
    final t = DiagTimer._(this, stage, operation, sourceId, itemId, outboxId, jobId, kind);
    log(DiagLevel.debug, stage, operation, message ?? 'started',
        sourceId: sourceId, itemId: itemId, outboxId: outboxId, jobId: jobId, kind: kind);
    return t;
  }

  /// Runs [body], logging its duration, and a failure with the stack trace.
  Future<T> timed<T>(
    String stage,
    String operation,
    Future<T> Function() body, {
    int? sourceId,
    int? itemId,
    int? outboxId,
    String? jobId,
    String? kind,
    String failureCode = DiagCode.internalError,
  }) async {
    final t = start(stage, operation,
        sourceId: sourceId, itemId: itemId, outboxId: outboxId, jobId: jobId, kind: kind);
    try {
      final r = await body();
      t.ok('done');
      return r;
    } catch (e, st) {
      t.fail(failureCode, 'failed', error: e, stack: st);
      rethrow;
    }
  }

  RunSummary summary() => RunSummary(
        runId: runId,
        stages: List.unmodifiable(_stages),
        errorCount: errorCount,
        warnCount: warnCount,
      );

  Future<void> close() async {
    for (final s in _sinks) {
      await s.close();
    }
  }
}

class DiagTimer {
  DiagTimer._(this._d, this.stage, this.operation, this._sourceId, this._itemId,
      this._outboxId, this._jobId, this._kind);

  final Diag _d;
  final String stage;
  final String operation;
  final int? _sourceId;
  final int? _itemId;
  final int? _outboxId;
  final String? _jobId;
  final String? _kind;
  final Stopwatch _sw = Stopwatch()..start();

  int get elapsedMs => _sw.elapsedMilliseconds;

  void ok(String message,
      {Map<String, Object?>? data,
      DiagLevel level = DiagLevel.info,
      String result = DiagResult.ok}) {
    _d.log(level, stage, operation, message,
        result: result,
        sourceId: _sourceId,
        itemId: _itemId,
        outboxId: _outboxId,
        jobId: _jobId,
        kind: _kind,
        durationMs: elapsedMs,
        data: data);
  }

  void fail(String code, String message,
      {Object? error, StackTrace? stack, Map<String, Object?>? data}) {
    _d.log(DiagLevel.error, stage, operation, message,
        result: DiagResult.failed,
        errorCode: code,
        sourceId: _sourceId,
        itemId: _itemId,
        outboxId: _outboxId,
        jobId: _jobId,
        kind: _kind,
        durationMs: elapsedMs,
        data: data,
        error: error,
        stack: stack);
  }
}

/// Pretty JSON for a value (used in a few reports).
String prettyJson(Object? v) => const JsonEncoder.withIndent('  ').convert(v);
