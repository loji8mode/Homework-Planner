// Decorators that add diagnostic logging at every I/O boundary WITHOUT touching
// the services they wrap. The real SyncService / TelegramImportService /
// CollectionService run unchanged; they are simply handed these instrumented
// collaborators (all of which the services already accept by interface).

import 'dart:convert';

import 'package:sqflite_common/sqlite_api.dart';

import '../data/remote/api_exception.dart';
import '../data/remote/api_models.dart';
import '../data/remote/pc_api.dart';
import '../data/remote/result_validator.dart';
import '../data/sources/link_fetcher.dart';
import '../domain/alias_map.dart';
import '../domain/repositories.dart';
import '../domain/server_limits.dart';
import '../domain/source.dart';
import '../domain/task.dart';
import '../domain/task_merger.dart';
import 'diag.dart';
import 'diag_event.dart';
import 'payload_dumper.dart';

/// Size/shape facts about a PC request. Never includes message or page text.
class RequestStats {
  const RequestStats({
    required this.bytes,
    required this.telegramCount,
    required this.pageCount,
    required this.telegramTextBytes,
    required this.pageContentBytes,
    required this.maxTelegramTextBytes,
    required this.maxPageContentBytes,
    required this.hintCount,
    this.attachmentCount = 0,
  });

  final int bytes;
  final int telegramCount;
  final int pageCount;
  final int telegramTextBytes;
  final int pageContentBytes;
  final int maxTelegramTextBytes;
  final int maxPageContentBytes;
  final int hintCount;
  final int attachmentCount;

  static RequestStats of(Map<String, dynamic> request) {
    int utf8Len(Object? s) => s is String ? utf8.encode(s).length : 0;
    final msgs = (request['telegram_messages'] as List<dynamic>?) ?? const [];
    final pages = (request['website_pages'] as List<dynamic>?) ?? const [];
    final hints = (request['subject_hints'] as List<dynamic>?) ?? const [];
    var textBytes = 0;
    var maxText = 0;
    for (final m in msgs) {
      final n = utf8Len(m is Map ? m['text'] : null);
      textBytes += n;
      if (n > maxText) maxText = n;
    }
    var contentBytes = 0;
    var maxContent = 0;
    for (final pg in pages) {
      final n = utf8Len(pg is Map ? pg['content'] : null);
      contentBytes += n;
      if (n > maxContent) maxContent = n;
    }
    return RequestStats(
      bytes: utf8.encode(jsonEncode(request)).length,
      telegramCount: msgs.length,
      pageCount: pages.length,
      telegramTextBytes: textBytes,
      pageContentBytes: contentBytes,
      maxTelegramTextBytes: maxText,
      maxPageContentBytes: maxContent,
      hintCount: hints.length,
      attachmentCount: [...msgs, ...pages].fold<int>(0, (n, source) =>
          n + (source is Map && source['attachments'] is List ? (source['attachments'] as List).length : 0)),
    );
  }

  /// Which PC-protocol limits this request would violate.
  List<String> limitProblems() => [
        if (bytes > ServerLimits.maxRequestBytes)
          'request is $bytes bytes (limit ${ServerLimits.maxRequestBytes})',
        if (telegramCount > ServerLimits.maxMessages)
          '$telegramCount telegram messages (limit ${ServerLimits.maxMessages})',
        if (pageCount > ServerLimits.maxPages)
          '$pageCount website pages (limit ${ServerLimits.maxPages})',
        if (maxTelegramTextBytes > ServerLimits.maxTextBytes)
          'a message text is $maxTelegramTextBytes bytes (limit ${ServerLimits.maxTextBytes})',
        if (maxPageContentBytes > ServerLimits.maxContentBytes)
          'a page content is $maxPageContentBytes bytes (limit ${ServerLimits.maxContentBytes})',
        if (hintCount > ServerLimits.maxSubjectHints)
          '$hintCount subject hints (limit ${ServerLimits.maxSubjectHints})',
      ];

  Map<String, Object?> toJson() => {
        'request_bytes': bytes,
        'attachments': attachmentCount,
        'telegram_messages': telegramCount,
        'website_pages': pageCount,
        'telegram_text_bytes': telegramTextBytes,
        'page_content_bytes': pageContentBytes,
        'max_message_text_bytes': maxTelegramTextBytes,
        'max_page_content_bytes': maxPageContentBytes,
        'subject_hints': hintCount,
        'limits': {
          'max_request_bytes': ServerLimits.maxRequestBytes,
          'max_messages': ServerLimits.maxMessages,
          'max_pages': ServerLimits.maxPages,
          'max_text_bytes': ServerLimits.maxTextBytes,
          'max_content_bytes': ServerLimits.maxContentBytes,
        },
      };
}

String _ext(String? name) {
  if (name == null) return '(none)';
  final i = name.lastIndexOf('.');
  if (i <= 0 || i == name.length - 1) return '(none)';
  final e = name.substring(i + 1).toLowerCase();
  return e.length > 8 ? '(long)' : e;
}

// ---------------------------------------------------------------- sources

class LoggedSourceRepository implements SourceRepository {
  LoggedSourceRepository(this._inner, this._diag);

  final SourceRepository _inner;
  final Diag _diag;

  @override
  Future<List<MonitoredSource>> all() => _inner.all();

  @override
  Future<SourceUpsert> upsert({
    required String type,
    required String externalId,
    required String displayName,
    required DateTime now,
    String? kind,
  }) async {
    final r = await _inner.upsert(
      type: type,
      externalId: externalId,
      displayName: displayName,
      now: now,
      kind: kind,
    );
    // The chat's display name is private and is deliberately not logged.
    _diag.debug(
      DiagStage.importSource,
      'upsert_source',
      r.created ? 'source created' : 'source already known',
      sourceId: r.source.id,
      result: r.created ? DiagResult.inserted : DiagResult.unchanged,
      data: {
        'type': type,
        'external_id': externalId,
        'kind': kind,
        'enabled': r.source.enabled,
        'collect_messages': r.source.collectMessages,
        'collect_links': r.source.collectLinks,
        'collect_files': r.source.collectFiles,
      },
    );
    return r;
  }

  @override
  Future<void> setEnabled(int id, bool enabled) async {
    await _inner.setEnabled(id, enabled);
    _diag.info(DiagStage.importSource, 'set_enabled', 'source ${enabled ? 'enabled' : 'disabled'}',
        sourceId: id, result: DiagResult.ok, data: {'enabled': enabled});
  }

  @override
  Future<void> setContentTypes(int id, {bool? messages, bool? links, bool? files}) async {
    await _inner.setContentTypes(id, messages: messages, links: links, files: files);
    _diag.info(DiagStage.importSource, 'set_content_types', 'content-type toggles changed',
        sourceId: id,
        result: DiagResult.ok,
        data: {'messages': messages, 'links': links, 'files': files});
  }
}

// -------------------------------------------------------------- collected

/// Logs every call and, when [verifyDb] is given, READS BACK what SQLite actually
/// stored and compares it with what the caller asked to store. That is the
/// evidence that separates "extraction failed" from "the write lost data".
class LoggedCollectedRepository implements CollectedRepository {
  LoggedCollectedRepository(this._inner, this._diag, {Database? verifyDb}) : _db = verifyDb;

  final CollectedRepository _inner;
  final Diag _diag;
  final Database? _db;

  @override
  Future<UpsertStats> upsertMessage({
    required int sourceId,
    required String messageId,
    required DateTime sentAt,
    required DateTime now,
    required String text,
    String? sender,
    String? replyTo,
    List<DetectedLink> links = const [],
    List<ResolvedFile> files = const [],
  }) async {
    final sw = Stopwatch()..start();
    final UpsertStats stats;
    try {
      stats = await _inner.upsertMessage(
        sourceId: sourceId,
        messageId: messageId,
        sentAt: sentAt,
        now: now,
        text: text,
        sender: sender,
        replyTo: replyTo,
        links: links,
        files: files,
      );
    } catch (e, st) {
      _diag.error(DiagStage.importPersist, 'upsert_message', 'SQLite write failed',
          errorCode: DiagCode.sqliteWriteFailed,
          sourceId: sourceId,
          kind: 'message',
          data: {'message_id': messageId, 'links': links.length, 'files': files.length},
          error: e,
          stack: st);
      rethrow;
    }
    final result = stats.inserted > 0
        ? DiagResult.inserted
        : stats.updated > 0
            ? DiagResult.updated
            : DiagResult.unchanged;
    _diag.debug(DiagStage.importPersist, 'upsert_message',
        'inserted=${stats.inserted} updated=${stats.updated} unchanged=${stats.unchanged}',
        sourceId: sourceId,
        kind: 'message',
        result: result,
        durationMs: sw.elapsedMilliseconds,
        data: {
          'message_id': messageId,
          'text_bytes': utf8.encode(text).length,
          'links': links.length,
          'files': files.length,
        });
    for (var i = 0; i < files.length; i++) {
      _logFileOutcome(sourceId, messageId, i, files[i]);
    }
    if (_db != null && files.isNotEmpty) {
      await _verifyFiles(sourceId, messageId, files);
    }
    return stats;
  }

  /// What the importer decided for one file (before it reaches SQLite).
  void _logFileOutcome(int sourceId, String messageId, int index, ResolvedFile f) {
    final code = f.resolveState == ResolveState.resolved
        ? null
        : DiagCode.forResolveError(f.resolveState, f.resolveError);
    final result = switch (f.resolveState) {
      ResolveState.resolved => DiagResult.ok,
      ResolveState.unsupported => DiagResult.unsupported,
      ResolveState.failed => DiagResult.failed,
      ResolveState.unresolved => DiagResult.skipped,
    };
    final level = switch (f.resolveState) {
      ResolveState.failed => DiagLevel.warn,
      ResolveState.unsupported => DiagLevel.info,
      _ => DiagLevel.debug,
    };
    _diag.log(
      level,
      DiagStage.documentExtraction,
      'import_file',
      'file ${f.resolveState.name}',
      result: result,
      errorCode: code,
      sourceId: sourceId,
      kind: 'file',
      data: {
        'message_id': messageId,
        'item_index': index,
        'file_name': f.filename,
        'ext': _ext(f.filename),
        'mime': f.mimeType,
        'state': 'unresolved->${f.resolveState.name}',
        'text_chars': f.text?.length ?? 0,
        'resolve_error': f.resolveError,
      },
    );
  }

  Future<void> _verifyFiles(int sourceId, String messageId, List<ResolvedFile> files) async {
    final db = _db!;
    for (var i = 0; i < files.length; i++) {
      final f = files[i];
      try {
        final rows = await db.query(
          'collected_items',
          where: 'source_id = ? AND message_id = ? AND kind = ? AND item_index = ?',
          whereArgs: [sourceId, messageId, 'file', i],
        );
        if (rows.isEmpty) {
          _diag.error(DiagStage.persistVerify, 'verify_file', 'file row not found after write',
              errorCode: DiagCode.persistMismatch,
              sourceId: sourceId,
              kind: 'file',
              data: {'message_id': messageId, 'item_index': i});
          continue;
        }
        final row = rows.first;
        final persistedError = row['resolve_error'] as String?;
        final persistedText = row['text'] as String?;
        final retainedPriorCopy = f.storageKey == null && row['storage_key'] != null;
        final mismatches = <String>[
          if (!retainedPriorCopy && row['resolve_state'] != f.resolveState.name) 'resolve_state',
          if (!retainedPriorCopy && f.storageKey != row['storage_key']) 'storage_key',
          if (!retainedPriorCopy && ((f.resolveError != null) != (persistedError != null))) 'resolve_error',
          if (!retainedPriorCopy && f.resolveError != null && persistedError != null && f.resolveError != persistedError)
            'resolve_error_text',
          if ((f.text?.length ?? 0) != (persistedText?.length ?? 0)) 'text',
        ];
        final data = <String, Object?>{
          'message_id': messageId,
          'item_index': i,
          'expected': {
            'resolve_state': f.resolveState.name,
            'resolve_error_present': f.resolveError != null,
            'text_chars': f.text?.length ?? 0,
          },
          'persisted': {
            'resolve_state': row['resolve_state'],
            'resolve_error_present': persistedError != null,
            'text_chars': persistedText?.length ?? 0,
            // Informational: the repository decides whether to store this.
            'resolved_at_present': row['resolved_at'] != null,
            'state': row['state'],
          },
        };
        if (mismatches.isEmpty) {
          _diag.debug(DiagStage.persistVerify, 'verify_file', 'persisted values match',
              sourceId: sourceId,
              itemId: row['id'] as int?,
              kind: 'file',
              result: DiagResult.ok,
              data: data);
        } else {
          _diag.error(
            DiagStage.persistVerify,
            'verify_file',
            'SQLite does NOT hold what was written: ${mismatches.join(', ')}',
            errorCode: DiagCode.persistMismatch,
            sourceId: sourceId,
            itemId: row['id'] as int?,
            kind: 'file',
            data: {...data, 'mismatch': mismatches},
          );
        }
      } catch (e, st) {
        _diag.error(DiagStage.persistVerify, 'verify_file', 'could not read the row back',
            errorCode: DiagCode.sqliteWriteFailed,
            sourceId: sourceId,
            kind: 'file',
            error: e,
            stack: st);
      }
    }
  }

  @override
  Future<List<CollectedItem>> unresolvedForEnabledSources({
    required ItemKind kind,
    int limit = 20,
    DateTime? retryFailedBefore,
  }) async {
    final r = await _inner.unresolvedForEnabledSources(
        kind: kind, limit: limit, retryFailedBefore: retryFailedBefore);
    _diag.debug(DiagStage.collect, 'unresolved_items', '${r.length} ${kind.name} item(s) to resolve',
        kind: kind.name,
        data: {
          'limit': limit,
          'retry_failed_before': retryFailedBefore?.toIso8601String(),
          'item_ids': r.map((i) => i.id).toList(),
        });
    return r;
  }

  Future<String?> _stateOf(int itemId) async {
    final db = _db;
    if (db == null) return null;
    final rows = await db.query('collected_items',
        columns: ['resolve_state'], where: 'id = ?', whereArgs: [itemId]);
    return rows.isEmpty ? null : rows.first['resolve_state'] as String?;
  }

  Future<void> _transition(
    int itemId,
    String to,
    Future<void> Function() write, {
    required bool expectError,
  }) async {
    final from = await _stateOf(itemId);
    try {
      await write();
    } catch (e, st) {
      _diag.error(DiagStage.collect, 'mark_$to', 'SQLite write failed',
          errorCode: DiagCode.sqliteWriteFailed, itemId: itemId, error: e, stack: st);
      rethrow;
    }
    var persistedOk = true;
    String? persistedState;
    final db = _db;
    if (db != null) {
      final rows = await db.query('collected_items',
          columns: ['resolve_state', 'resolve_error', 'resolved_at'],
          where: 'id = ?',
          whereArgs: [itemId]);
      if (rows.isNotEmpty) {
        persistedState = rows.first['resolve_state'] as String?;
        persistedOk = persistedState == to &&
            (!expectError || rows.first['resolve_error'] != null) &&
            rows.first['resolved_at'] != null;
      }
    }
    final transition = '${from ?? '?'}->$to';
    if (persistedOk) {
      _diag.info(DiagStage.collect, 'mark_$to', 'state transition $transition',
          itemId: itemId,
          result: to == 'resolved' ? DiagResult.ok : to,
          data: {'state': transition});
    } else {
      _diag.error(DiagStage.persistVerify, 'verify_transition',
          'transition $transition was not fully persisted',
          errorCode: DiagCode.persistMismatch,
          itemId: itemId,
          data: {'state': transition, 'persisted_state': persistedState});
    }
  }

  @override
  Future<void> markResolved(int itemId, {required String text, required DateTime resolvedAt}) =>
      _transition(itemId, 'resolved',
          () => _inner.markResolved(itemId, text: text, resolvedAt: resolvedAt),
          expectError: false);

  @override
  Future<void> markUnsupported(int itemId,
          {required String reason, required DateTime resolvedAt}) =>
      _transition(itemId, 'unsupported',
          () => _inner.markUnsupported(itemId, reason: reason, resolvedAt: resolvedAt),
          expectError: true);

  @override
  Future<void> markFailed(int itemId, {required String error, required DateTime resolvedAt}) =>
      _transition(itemId, 'failed',
          () => _inner.markFailed(itemId, error: error, resolvedAt: resolvedAt),
          expectError: true);

  @override
  Future<List<CollectedItem>> pendingForEnabledSources() async {
    final r = await _inner.pendingForEnabledSources();
    final byKind = <String, int>{};
    for (final i in r) {
      byKind[i.kind.name] = (byKind[i.kind.name] ?? 0) + 1;
    }
    _diag.debug(DiagStage.batchEligibility, 'pending_for_enabled_sources',
        '${r.length} item(s) eligible for batching',
        data: {'by_kind': byKind, 'batchable': r.where((i) => i.isBatchable).length});
    return r;
  }

  @override
  Future<void> markQueued(List<int> itemIds, int jobId) async {
    await _inner.markQueued(itemIds, jobId);
    _diag.info(DiagStage.batchPlan, 'mark_queued', '${itemIds.length} item(s) queued',
        outboxId: jobId, result: DiagResult.ok, data: {'item_ids': itemIds});
  }

  @override
  Future<void> markJobProcessed(int jobId) async {
    await _inner.markJobProcessed(jobId);
    _diag.info(DiagStage.taskPersist, 'mark_processed', 'items of the batch marked processed',
        outboxId: jobId, result: DiagResult.ok);
  }

  @override
  Future<Map<int, SourceCounts>> countsBySource() => _inner.countsBySource();
}

// ----------------------------------------------------------------- outbox

class LoggedOutboxRepository implements OutboxRepository {
  LoggedOutboxRepository(this._inner, this._diag);

  final OutboxRepository _inner;
  final Diag _diag;
  final Map<int, OutboxState> _known = {};

  @override
  Future<OutboxJob> add(OutboxJob job) async {
    final added = await _inner.add(job);
    final stats = RequestStats.of(added.request);
    final problems = stats.limitProblems();
    if (added.id != null) _known[added.id!] = added.state;
    _diag.log(
      problems.isEmpty ? DiagLevel.info : DiagLevel.warn,
      DiagStage.batchPlan,
      'batch_created',
      problems.isEmpty
          ? 'batch planned: ${stats.telegramCount} message(s), ${stats.pageCount} page(s), ${stats.bytes} bytes'
          : 'batch exceeds PC limits: ${problems.join('; ')}',
      result: problems.isEmpty ? DiagResult.ok : DiagResult.failed,
      errorCode: problems.isEmpty ? null : DiagCode.pcPayloadTooLarge,
      outboxId: added.id,
      data: {
        ...stats.toJson(),
        'current_datetime': added.request['current_datetime'],
        'timezone': added.request['timezone'],
        'aliased_chats': added.aliases.chats.length,
        'aliased_websites': added.aliases.websites.length,
      },
    );
    return added;
  }

  @override
  Future<void> update(OutboxJob job) async {
    await _inner.update(job);
    final id = job.id;
    final prev = id == null ? null : _known[id];
    if (id != null) _known[id] = job.state;
    final failed = job.lastErrorCode != null;
    _diag.log(
      failed && job.state == OutboxState.failed ? DiagLevel.error : DiagLevel.info,
      DiagStage.outbox,
      'update',
      'outbox ${prev?.name ?? '?'} -> ${job.state.name}',
      result: job.state == OutboxState.failed
          ? DiagResult.failed
          : job.state == OutboxState.done
              ? DiagResult.ok
              : null,
      errorCode: job.lastErrorCode,
      outboxId: id,
      jobId: job.serverJobId,
      data: {
        'state': '${prev?.name ?? '?'}->${job.state.name}',
        'attempts': job.attempts,
        'last_error_code': job.lastErrorCode,
        'last_error_message': job.lastErrorMessage,
      },
    );
  }

  @override
  Future<List<OutboxJob>> unfinished() async {
    final r = await _inner.unfinished();
    _diag.debug(DiagStage.outbox, 'unfinished', '${r.length} unfinished job(s)',
        data: {'outbox_ids': r.map((j) => j.id).toList()});
    return r;
  }

  @override
  Future<List<OutboxJob>> forDocument(String group) => _inner.forDocument(group);

  @override
  Future<List<OutboxJob>> recent({int limit = 20}) => _inner.recent(limit: limit);
}

// ------------------------------------------------------------------ tasks

class LoggedTaskRepository implements TaskRepository {
  LoggedTaskRepository(this._inner, this._diag);

  final TaskRepository _inner;
  final Diag _diag;

  @override
  Future<List<StoredTask>> all() => _inner.all();

  @override
  Future<StoredTask?> byId(int id) => _inner.byId(id);

  @override
  Future<void> save(List<StoredTask> tasks) async {
    try {
      await _inner.save(tasks);
    } catch (e, st) {
      _diag.error(DiagStage.taskPersist, 'save_tasks', 'SQLite write failed',
          errorCode: DiagCode.sqliteWriteFailed, data: {'tasks': tasks.length}, error: e, stack: st);
      rethrow;
    }
    _diag.info(DiagStage.taskPersist, 'save_tasks', '${tasks.length} task(s) saved',
        result: DiagResult.ok,
        data: {
          'task_ids': tasks.map((t) => t.id).toList(),
          'with_deadline': tasks.where((t) => t.deadline != null).length,
          'deadline_from_timetable': tasks.where((t) => t.deadlineSource == 'timetable').length,
        });
  }

  @override
  Future<void> setCompleted(int id, DateTime? completedAt) async {
    await _inner.setCompleted(id, completedAt);
    _diag.info(DiagStage.taskPersist, 'set_completed',
        completedAt == null ? 'task reopened' : 'task completed',
        result: DiagResult.ok, data: {'task_id': id});
  }

  @override
  Future<void> setPersonalStatus(int id, TaskPersonalStatus status) =>
      _inner.setPersonalStatus(id, status);
}

class LoggedTaskMerger extends TaskMerger {
  LoggedTaskMerger(this._diag) : super();

  final Diag _diag;

  @override
  MergeResult merge({
    required List<StoredTask> existing,
    required List<ExtractedTask> incoming,
    required DateTime now,
  }) {
    final r = super.merge(existing: existing, incoming: incoming, now: now);
    _diag.info(DiagStage.taskMerge, 'merge',
        'merged ${incoming.length} incoming into ${existing.length} existing: '
        '${r.inserted} inserted, ${r.updated} updated',
        result: DiagResult.ok,
        data: {
          'existing': existing.length,
          'incoming': incoming.length,
          'inserted': r.inserted,
          'updated': r.updated,
          'changed': r.changed.length,
          'incoming_sources': incoming.fold<int>(0, (s, t) => s + t.sources.length),
        });
    for (final t in incoming) {
      _diag.trace(DiagStage.taskMerge, 'incoming_task', 'incoming task',
          data: {
            'server_task_id': t.serverTaskId,
            'sources': t.sources.length,
            'deadline_source': t.deadlineSource,
            'has_deadline': t.deadline != null,
          });
    }
    return r;
  }
}

// -------------------------------------------------------------- validator

class LoggedResultValidator extends ResultValidator {
  LoggedResultValidator(this._diag) : super();

  final Diag _diag;

  @override
  List<ExtractedTask> validate(
    Map<String, dynamic> json, {
    required String expectedJobId,
    required AliasMap aliases,
    Set<String>? approvedSubjectIds,
    Map<String, String> materialByAlias = const {},
    Set<String> approvedExistingIds = const {},
  }) {
    try {
      final tasks = super.validate(json, expectedJobId: expectedJobId, aliases: aliases, approvedSubjectIds: approvedSubjectIds);
      _diag.info(DiagStage.resultValidate, 'validate', '${tasks.length} task(s) passed validation',
          result: DiagResult.ok,
          jobId: expectedJobId,
          data: {
            'tasks': tasks.length,
            'sources': tasks.fold<int>(0, (s, t) => s + t.sources.length),
            'with_deadline': tasks.where((t) => t.deadline != null).length,
          });
      return tasks;
    } on InvalidResultException catch (e, st) {
      _diag.error(DiagStage.resultValidate, 'validate', 'the PC result failed validation',
          errorCode: DiagCode.resultInvalid,
          jobId: expectedJobId,
          data: {'problems': e.problems.take(25).toList()},
          error: e,
          stack: st);
      rethrow;
    }
  }
}

// ------------------------------------------------------------------ PC API

class LoggedPcApi implements PcApi {
  LoggedPcApi(this._inner, this._diag, {PayloadDumper? dumper, this.host})
      : _dumper = dumper;

  final PcApi _inner;
  final Diag _diag;
  final PayloadDumper? _dumper;

  /// Host (and port) of the PC server; never the token.
  final String? host;
  final Map<String, Stopwatch> _sinceSubmit = {};
  final Map<String, JobState> _lastState = {};

  static Map<String, Object?> _apiData(ApiException e) => {
        'kind': e.kind.name,
        'http_status': e.httpStatus,
        'server_error_code': e.errorCode,
        'details': e.details.take(5).toList(),
        'transient': e.isTransient,
      };

  @override
  Future<HealthInfo> health() async {
    final t = _diag.start(DiagStage.pcConnect, 'health', message: 'GET /health');
    try {
      final h = await _inner.health();
      t.ok('server reachable',
          data: {'host': host, 'protocol_version': h.protocolVersion, 'model': h.modelName});
      return h;
    } on ApiException catch (e, st) {
      t.fail(DiagCode.fromApiKind(e.kind), e.message,
          data: {'host': host, ..._apiData(e)}, error: e, stack: st);
      rethrow;
    }
  }

  @override
  Future<void> checkToken() async {
    final t = _diag.start(DiagStage.pcConnect, 'check_token', message: 'authenticated probe');
    try {
      await _inner.checkToken();
      t.ok('token accepted', data: {'host': host});
    } on ApiException catch (e, st) {
      t.fail(DiagCode.fromApiKind(e.kind), e.message,
          data: {'host': host, ..._apiData(e)}, error: e, stack: st);
      rethrow;
    }
  }

  @override
  Future<String> submitJob(Map<String, dynamic> request) async {
    final stats = RequestStats.of(request);
    final dumped = _dumper?.dump('request', request);
    final t = _diag.start(DiagStage.httpSubmit, 'submit_job',
        message: 'POST /jobs ${stats.bytes} bytes');
    try {
      final id = await _inner.submitJob(request);
      _sinceSubmit[id] = Stopwatch()..start();
      t.ok('job accepted by the PC server', data: {
        'host': host,
        'http_status': 202,
        'payload_dump': dumped,
        ...stats.toJson(),
      });
      _diag.info(DiagStage.httpSubmit, 'job_id', 'PC job id assigned',
          jobId: id, data: {'telegram_messages': stats.telegramCount, 'website_pages': stats.pageCount});
      return id;
    } on ApiException catch (e, st) {
      t.fail(DiagCode.fromApiKind(e.kind), e.message,
          data: {'host': host, ..._apiData(e), ...stats.toJson()}, error: e, stack: st);
      rethrow;
    }
  }

  @override
  Future<JobStatusInfo> jobStatus(String jobId) async {
    try {
      final info = await _inner.jobStatus(jobId);
      final prev = _lastState[jobId];
      _lastState[jobId] = info.state;
      final waited = _sinceSubmit[jobId]?.elapsedMilliseconds;
      if (prev != info.state) {
        if (info.state == JobState.failed) {
          _diag.error(DiagStage.jobPoll, 'job_failed',
              'PC job failed: ${info.errorCode ?? 'unknown'}',
              errorCode: DiagCode.pcJobFailed,
              jobId: jobId,
              data: {
                'state': '${prev?.name ?? '?'}->failed',
                'server_error_code': info.errorCode,
                'server_error_message': info.errorMessage,
                'waited_ms': waited,
              });
        } else {
          _diag.info(DiagStage.jobPoll, 'state_change',
              'PC job ${prev?.name ?? '?'} -> ${info.state.name}',
              jobId: jobId,
              result: info.state == JobState.completed ? DiagResult.ok : null,
              data: {'state': '${prev?.name ?? '?'}->${info.state.name}', 'waited_ms': waited});
        }
      } else {
        _diag.trace(DiagStage.jobPoll, 'poll', 'still ${info.state.name}',
            jobId: jobId, data: {'waited_ms': waited});
      }
      return info;
    } on ApiException catch (e, st) {
      _diag.log(DiagLevel.error, DiagStage.jobPoll, 'poll', e.message,
          result: DiagResult.failed,
          errorCode: DiagCode.fromApiKind(e.kind),
          jobId: jobId,
          data: _apiData(e),
          error: e,
          stack: st);
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> jobResult(String jobId) async {
    final t = _diag.start(DiagStage.httpResult, 'get_result', jobId: jobId, message: 'GET result');
    try {
      final r = await _inner.jobResult(jobId);
      final tasks = r['tasks'];
      final dumped = _dumper?.dump('result-$jobId', r);
      t.ok('result received', data: {
        'response_bytes': utf8.encode(jsonEncode(r)).length,
        'tasks': tasks is List ? tasks.length : null,
        'payload_dump': dumped,
      });
      return r;
    } on ApiException catch (e, st) {
      t.fail(DiagCode.fromApiKind(e.kind), e.message, data: _apiData(e), error: e, stack: st);
      rethrow;
    }
  }

  @override
  void close() => _inner.close();
}

// ----------------------------------------------------------- link fetcher

class LoggedLinkFetcher extends LinkFetcher {
  LoggedLinkFetcher(this._diag) : super();

  final Diag _diag;

  @override
  Future<FetchResult> fetch(String url) async {
    // Only the host is logged: URL paths and query strings can be private.
    final host = Uri.tryParse(url.trim())?.host ?? '(unparseable)';
    final t = _diag.start(DiagStage.linkFetch, 'fetch', kind: 'link', message: 'fetching $host');
    final r = await super.fetch(url);
    switch (r.outcome) {
      case FetchOutcome.ok:
        t.ok('fetched', data: {'host': host, 'text_chars': r.text?.length ?? 0});
      case FetchOutcome.unsupported:
        t.ok('not usable: ${r.error}',
            result: DiagResult.unsupported,
            level: DiagLevel.warn,
            data: {'host': host, 'reason': r.error});
      case FetchOutcome.failed:
        t.fail(DiagCode.linkFetchFailed, r.error ?? 'fetch failed', data: {'host': host});
    }
    return r;
  }
}
