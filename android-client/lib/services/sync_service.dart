import '../domain/academic_recognition.dart';
import 'dart:convert';
import '../data/local/sqlite_academic_store.dart';
import '../domain/academic_plan.dart';
import 'dart:math' as math;

import '../data/remote/api_exception.dart';
import '../data/remote/api_models.dart';
import '../data/remote/pc_api.dart';
import '../data/remote/result_validator.dart';
import '../domain/batch_planner.dart';
import '../domain/collected_item.dart';
import '../domain/college.dart';
import '../domain/evidence.dart';
import '../domain/deterministic_homework.dart';
import '../domain/schedule_deadline.dart';
import '../domain/pc_settings.dart';
import '../domain/repositories.dart';
import '../domain/server_limits.dart';
import '../domain/task.dart';
import '../domain/task_merger.dart';
import '../domain/text_utils.dart';
import '../domain/timetable.dart';
import 'batch_input_adapter.dart';
import 'college_detection.dart';

enum SyncPhase { idle, submitting, waiting, validating, finished }

class SyncStatus {
  const SyncStatus(this.phase, this.message, {this.serverState, this.waited});

  const SyncStatus.idle() : this(SyncPhase.idle, 'Idle');

  final SyncPhase phase;
  final String message;
  final JobState? serverState;
  final Duration? waited;
}

enum SyncOutcome {
  nothingToDo,
  completed,
  notConfigured,
  authRejected,
  unreachable,
  serverBusy,
  llmUnavailable,
  stillProcessing,
  needsAttention,
}

class SyncReport {
  const SyncReport({
    required this.outcome,
    this.jobsCompleted = 0,
    this.tasksInserted = 0,
    this.tasksUpdated = 0,
    this.notes = const [],
  });

  final SyncOutcome outcome;
  final int jobsCompleted;
  final int tasksInserted;
  final int tasksUpdated;
  final List<String> notes;
}

/// Timing and retry limits. The PC is a CPU-bound single worker, so a job can
/// legitimately take minutes: polling backs off and the wait is long.
class SyncPolicy {
  const SyncPolicy({
    this.initialPoll = const Duration(seconds: 2),
    this.maxPoll = const Duration(seconds: 15),
    this.backoffFactor = 1.5,
    this.maxWait = const Duration(minutes: 25),
    this.maxConsecutiveErrors = 5,
    this.maxAttempts = 3,
    this.maxAttemptsInvalidOutput = 2,
  });

  final Duration initialPoll;
  final Duration maxPoll;
  final double backoffFactor;

  /// After this long the run stops waiting; the job stays "submitted" and the
  /// next sync resumes polling it (it is not a failure).
  final Duration maxWait;

  /// Consecutive network/5xx errors while polling before the run gives up.
  final int maxConsecutiveErrors;

  /// Counted failures before a batch is marked "needs attention".
  final int maxAttempts;

  /// llm_invalid_output is retried once, then needs attention.
  final int maxAttemptsInvalidOutput;

  Duration delay(int pollIndex) {
    final raw = (initialPoll.inMilliseconds * math.pow(backoffFactor, pollIndex))
        .toDouble();
    final capped = math.min(raw, maxPoll.inMilliseconds.toDouble());
    return Duration(milliseconds: capped.round());
  }
}

class _JobRun {
  const _JobRun._({
    this.stopOutcome,
    this.resubmitJob,
    this.isCompleted = false,
    this.isFailed = false,
    this.inserted = 0,
    this.updated = 0,
    this.note,
  });

  factory _JobRun.done(int inserted, int updated) =>
      _JobRun._(isCompleted: true, inserted: inserted, updated: updated);
  factory _JobRun.failed(String note) => _JobRun._(isFailed: true, note: note);
  factory _JobRun.stop(SyncOutcome outcome, String note) =>
      _JobRun._(stopOutcome: outcome, note: note);
  factory _JobRun.resubmit(OutboxJob job) => _JobRun._(resubmitJob: job);

  /// Set when the whole run must end (auth rejected, PC unreachable, ...).
  final SyncOutcome? stopOutcome;

  /// Set when the job was reset to pending and should be sent again now.
  final OutboxJob? resubmitJob;
  final bool isCompleted;
  final bool isFailed;
  final int inserted;
  final int updated;
  final String? note;
}

/// The synchronisation pipeline:
///
///   enqueue: collected items -> BatchPlanner -> outbox (pending)
///   syncPending: for each outbox job
///       POST job -> poll status (backoff) -> GET result -> validate
///       -> merge into local tasks -> mark done
///
/// Foreground / manual: one job at a time, nothing runs in the background.
/// Everything that can be lost (the request) stays in the outbox until the
/// result has been accepted, so a killed app resumes where it stopped.
class SyncService {
  SyncService({
    required this.settings,
    required this.outbox,
    required this.tasks,
    required this.apiFactory,
    this.connectionSettings,
    this.collected,
    this.sourceRepo,
    this.timetable,
    this.merger = const TaskMerger(),
    this.validator = const ResultValidator(),
    this.policy = const SyncPolicy(),
    this.allowSyntheticTelegram = false,
    this.maxWebsitePagesPerBatch = ServerLimits.maxPages,
    this.collegeDetection,
    this.academicRecognition = false,
    this.academic,
    DateTime Function()? now,
    Future<void> Function(Duration)? sleep,
  })  : _now = now ?? DateTime.now,
        _sleep = sleep ?? _defaultSleep;

  final SettingsStore settings;
  final OutboxRepository outbox;
  final TaskRepository tasks;
  final PcApi Function(PcSettings) apiFactory;
  final Future<PcSettings?> Function(PcSettings)? connectionSettings;

  /// Messages/links/files collected from monitored sources (milestone 2/3).
  /// Optional: the test dataset and the smoke tool work without it.
  final CollectedRepository? collected;

  /// Needed alongside [collected] to turn a collected item's internal
  /// source id back into the source's real (external) chat id.
  final SourceRepository? sourceRepo;

  /// The user's class schedule (milestone 3). Optional; when absent (or
  /// empty), tasks are left exactly as the PC returned them.
  final TimetableRepository? timetable;
  final TaskMerger merger;
  final ResultValidator validator;
  final SyncPolicy policy;
  /// Used by synthetic protocol regression tests. Native and imported chats
  /// are local-only in the app and command line.
  final bool allowSyntheticTelegram;
  final int maxWebsitePagesPerBatch;
  final CollegeDetection? collegeDetection;
  final bool academicRecognition;
  final SqliteAcademicStore? academic;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _sleep;

  static Future<void> _defaultSleep(Duration d) => Future<void>.delayed(d);

  /// Plans batches from the given items and stores them in the outbox.
  /// Returns the number of batches created.
  Future<int> enqueue({
    required List<TelegramItem> telegram,
    required List<WebPageItem> pages,
    List<String> subjectHints = const [],
  }) async {
    final jobs = await _createJobs(
      telegram: telegram,
      pages: pages,
      subjectHints: subjectHints,
    );
    return jobs.length;
  }

  /// Turns the pending messages/links/files of ENABLED sources (and content
  /// types) into outbox batches and marks them as queued, so a later call
  /// never batches them twice. A disabled source, or a switched-off content
  /// type, is never touched. Returns the number of batches created.
  Future<int> enqueuePending() async {
    final repo = collected;
    final srcRepo = sourceRepo;
    if (repo == null || srcRepo == null) return 0;
    await collegeDetection?.process();
    final items = await repo.pendingForEnabledSources();
    if (items.isEmpty) return 0;

    final externalIdBySourceId = {
      for (final s in await srcRepo.all())
        if (s.id != null && (allowSyntheticTelegram || s.type == 'website'))
          s.id!: s.externalId,
    };
    final qwenPages = await collegeDetection?.qwenPages();
    final inputs = buildBatchInputs([
      for (final item in items)
        if (qwenPages == null || externalIdBySourceId[item.sourceId] != collegeOrigin.host ||
            qwenPages.contains(item.messageId)) item,
    ], externalIdBySourceId);
    if (inputs.telegram.isEmpty && inputs.pages.isEmpty) return 0;

    final jobs = await _createJobs(
      telegram: inputs.telegram,
      pages: inputs.pages,
      subjectHints: const [],
    );
    for (final job in jobs) {
      // The alias map of a batch says exactly which messages/pages it
      // contains; the adapter's lookups turn those back into item ids.
      final ids = <int>[];
      for (final e in job.aliases.messages.entries) {
        final realChat = job.aliases.chats[e.key]!;
        for (final messageId in e.value) {
          final id = inputs.itemIdByTelegramKey['$realChat|$messageId'];
          if (id != null) ids.add(id);
        }
      }
      for (final ref in job.aliases.websites.values) {
        final id = inputs.itemIdByPageKey['${ref.siteId}|${ref.pageKey}'];
        if (id != null) ids.add(id);
      }
      ids.addAll(job.aliases.attachments.values.map((ref) => ref.localId));
      await repo.markQueued(ids, job.id!);
    }
    return jobs.length;
  }

  /// Gives a batch that needs attention (state failed) another chance.
  Future<void> retry(OutboxJob job) => outbox.update(job.copyWith(
        state: OutboxState.pending,
        clearServerJobId: true,
        attempts: 0,
        clearError: true,
        updatedAt: _now(),
      ));

  Future<List<OutboxJob>> _createJobs({
    required List<TelegramItem> telegram,
    required List<WebPageItem> pages,
    required List<String> subjectHints,
  }) async {
    final s = await settings.load();
    final qwenPages = await collegeDetection?.qwenPages();

    // Subject hints: the caller's, then subjects already on the phone, so the
    // model keeps using the same subject names.
    final known = <String>{};
    final hints = <String>[];
    void addHint(String? v) {
      final t = v?.trim();
      if (t != null && t.isNotEmpty && known.add(normalizeKey(t))) hints.add(t);
    }

    List<Map<String, Object>>? approvedSubjects;
    if (academic != null) {
      final plan = await academic!.loadPlan();
      approvedSubjects = [];
      if (plan.complete && !plan.review) {
        var bytes = 2;
        for (final subject in (await academic!.registry()).active.take(100)) {
          final wire = subject.toWire();
          final size = utf8.encode(jsonEncode(wire)).length + 1;
          if (bytes + size > 10000) continue;
          approvedSubjects.add(wire);
          bytes += size;
        }
      }
    } else {
    subjectHints.forEach(addHint);
    for (final t in await tasks.all()) {
      if (!allowSyntheticTelegram && t.sources.any((ref) =>
          ref.type == 'telegram' || (ref.origin?.startsWith('telegram_') ?? false))) {
        continue;
      }
      addHint(t.subject);
    }
    final tt = timetable;
    if (tt != null) {
      for (final slot in await tt.all()) {
        addHint(slot.subject);
      }
    }

    }
    final now = _now();
    final existingByPage = <String,List<Map<String,String>>>{};
    if (academicRecognition && collegeDetection?.requireAiConsent == true) {
      final authorized = pages.where((page) => page.siteId==collegeOrigin.host &&
          (qwenPages?.contains(page.pageKey) ?? false)).map((page)=>page.pageKey).toSet();
      for (final task in await tasks.all()) {
        for (final ref in task.sources) {
          if (task.id == null || ref.siteId != collegeOrigin.host || !authorized.contains(ref.pageKey)) continue;
          final group = existingByPage.putIfAbsent(ref.pageKey!,()=>[]);
          if (group.length >= 6 || group.any((work)=>work['id']=='task_${task.id}')) continue;
          group.add({'id':'task_${task.id}','title':truncateUtf8(task.title,235),
            if (task.subjectId != null) 'subject_id':'subject_${task.subjectId}',
            if (task.deadline != null) 'deadline':task.deadline!,
          });
        }
      }
    }
    final batches = BatchPlanner(
      byteBudget: s.batchByteBudget,
      maxPagesPerBatch: maxWebsitePagesPerBatch,
      academicRecognition: academicRecognition && collegeDetection?.requireAiConsent == true,
    ).plan(
      telegram: allowSyntheticTelegram ? telegram : const [],
      pages: allowSyntheticTelegram ? pages : pages.where((page) =>
          !(page.origin?.startsWith('telegram_') ?? false) &&
          page.viaChatId == null && !page.siteId.startsWith('telegram:') &&
          (qwenPages == null || page.siteId != collegeOrigin.host ||
            qwenPages.contains(page.pageKey))).toList(),
      subjectHints: hints.take(ServerLimits.maxSubjectHints).toList(),
      approvedSubjects: approvedSubjects,
      existingByPage: existingByPage,
      timezone: s.timezone,
      now: now,
    );
    final created = <OutboxJob>[];
    final grouped = <String,List<OutboxJob>>{};
    for (final b in batches) {
      final group = b.aliases.documentGroup;
      if (group != null) {
        final known = grouped[group] ??= await outbox.forDocument(group);
        final contents = (b.request['website_pages'] as List).single['content'];
        final identical = known.where((job) =>
          (job.request['website_pages'] as List).single['content'] == contents).firstOrNull;
        if (identical != null) {
          created.add(identical);
          continue;
        }
      }
      created.add(await outbox.add(OutboxJob(
        state: OutboxState.pending,
        request: b.request,
        aliases: b.aliases,
        createdAt: now,
        updatedAt: now,
      )));
    }
    return created;
  }

  /// Sends pending batches and collects results. Never deletes tasks.
  Future<SyncReport> syncPending({void Function(SyncStatus)? onStatus}) async {
    final unfinished = await outbox.unfinished();
    final qwenPages = await collegeDetection?.qwenPages();
    final jobs = unfinished.where((job) => _permitsCollege(job, qwenPages)).toList();
    if (jobs.isEmpty && qwenPages != null) {
      return SyncReport(outcome: SyncOutcome.nothingToDo, notes: [
        if (unfinished.isNotEmpty) 'Older college batches are held by the current website processing mode.',
      ]);
    }
    if (jobs.isEmpty) {
      onStatus?.call(const SyncStatus(SyncPhase.finished, 'Nothing to send.'));
      return const SyncReport(outcome: SyncOutcome.nothingToDo);
    }
    final stored = await settings.load();
    final s = connectionSettings == null ? stored : await connectionSettings!(stored);
    if (s == null || !s.isConfigured) {
      return const SyncReport(outcome: SyncOutcome.notConfigured);
    }

    final api = apiFactory(s);
    try {
      var completed = 0;
      var inserted = 0;
      var updated = 0;
      var anyFailed = false;
      SyncOutcome? stopped;
      final notes = <String>[];

      for (var i = 0; i < jobs.length && stopped == null; i++) {
        final run = await _processJob(api, jobs[i], i, jobs.length, onStatus);
        if (run.note != null) notes.add(run.note!);
        if (run.isCompleted) {
          completed++;
          inserted += run.inserted;
          updated += run.updated;
        }
        if (run.isFailed) anyFailed = true;
        stopped = run.stopOutcome;
      }

      final outcome = stopped ??
          (anyFailed ? SyncOutcome.needsAttention : SyncOutcome.completed);
      onStatus?.call(SyncStatus(
        SyncPhase.finished,
        outcome == SyncOutcome.completed
            ? 'Done: $inserted new, $updated updated task(s).'
            : (notes.isNotEmpty ? notes.last : 'Stopped.'),
      ));
      return SyncReport(
        outcome: outcome,
        jobsCompleted: completed,
        tasksInserted: inserted,
        tasksUpdated: updated,
        notes: notes,
      );
    } finally {
      api.close();
    }
  }

  Future<_JobRun> _processJob(
    PcApi api,
    OutboxJob start,
    int index,
    int total,
    void Function(SyncStatus)? onStatus,
  ) async {
    var job = start;
    if (!allowSyntheticTelegram && _hasTelegram(job)) {
      const note = 'Telegram content stays on this device. This older batch cannot be sent.';
      await outbox.update(job.copyWith(state: OutboxState.failed,
        lastErrorCode: 'telegram_local_only', lastErrorMessage: note, updatedAt: _now()));
      return _JobRun.failed(note);
    }
    while (true) {
      if (!_permitsCollege(job, await collegeDetection?.qwenPages())) {
        return _JobRun.failed('This batch is held by the current website processing mode.');
      }
      if (job.state == OutboxState.pending) {
        onStatus?.call(SyncStatus(
          SyncPhase.submitting,
          'Sending batch ${index + 1} of $total to the PC...',
        ));
        try {
          if (job.aliases.websites.values.any((ref) => ref.origin == 'telegram_file')) {
            throw ApiException(ApiFailureKind.invalidRequest,
                'Legacy file body blocked. Re-import the export to collect its original files.');
          }
          if (job.aliases.attachments.isNotEmpty) {
            final health = await api.health();
            if (health.protocolVersion != ServerLimits.attachmentProtocolVersion) {
              throw ApiException(ApiFailureKind.protocolMismatch,
                  'The PC server must support protocol 1.1.0 for attachment batches.');
            }
          }
          final id = await api.submitJob(job.request);
          job = job.copyWith(
            state: OutboxState.submitted,
            serverJobId: id,
            clearError: true,
            updatedAt: _now(),
          );
          await outbox.update(job);
        } on ApiException catch (e) {
          return _submitFailed(job, e);
        }
      }

      final run = await _waitAndApply(api, job, onStatus);
      final again = run.resubmitJob;
      if (again != null) {
        job = again;
        continue;
      }
      return run;
    }
  }

  static bool _hasTelegram(OutboxJob job) =>
      job.telegramCount > 0 || job.aliases.chats.isNotEmpty ||
      job.aliases.websites.values.any((ref) =>
          (ref.origin?.startsWith('telegram_') ?? false) ||
          ref.viaChatId != null || ref.siteId.startsWith('telegram:'));

  static bool _permitsCollege(OutboxJob job, Set<String>? qwenPages) =>
      qwenPages == null || job.aliases.websites.values.every(
        (ref) => ref.siteId != collegeOrigin.host || qwenPages.contains(ref.pageKey),
      );

  String _describe(ApiException e) {
    final extra = e.details.isEmpty ? '' : ' (${e.details.take(3).join('; ')})';
    return '${e.message}$extra';
  }

  Future<void> _recordError(OutboxJob job, String code, String message) =>
      outbox.update(job.copyWith(
        lastErrorCode: code,
        lastErrorMessage: message,
        updatedAt: _now(),
      ));

  Future<_JobRun> _submitFailed(OutboxJob job, ApiException e) async {
    final code = e.errorCode ?? e.kind.name;
    switch (e.kind) {
      case ApiFailureKind.invalidRequest:
      case ApiFailureKind.payloadTooLarge:
        // Our own request was rejected: retrying the same body cannot help.
        await outbox.update(job.copyWith(
          state: OutboxState.failed,
          lastErrorCode: code,
          lastErrorMessage: _describe(e),
          updatedAt: _now(),
        ));
        return _JobRun.failed(
          'Batch #${job.id} was rejected by the server: ${_describe(e)}',
        );
      case ApiFailureKind.unauthorized:
        await _recordError(job, code, e.message);
        return _JobRun.stop(
          SyncOutcome.authRejected,
          'The PC rejected the token. Check it in Settings.',
        );
      case ApiFailureKind.queueFull:
        await _recordError(job, code, e.message);
        return _JobRun.stop(
          SyncOutcome.serverBusy,
          'The PC queue is full. Try again later.',
        );
      case ApiFailureKind.network:
      case ApiFailureKind.timeout:
      case ApiFailureKind.serverError:
        await _recordError(job, code, e.message);
        return _JobRun.stop(
          SyncOutcome.unreachable,
          'The PC is unreachable: ${e.message}',
        );
      default:
        await _recordError(job, code, e.message);
        return _JobRun.stop(SyncOutcome.needsAttention, _describe(e));
    }
  }

  Future<_JobRun> _waitAndApply(
    PcApi api,
    OutboxJob job,
    void Function(SyncStatus)? onStatus,
  ) async {
    final serverJobId = job.serverJobId!;
    final startedAt = _now();
    var pollIndex = 0;
    var consecutiveErrors = 0;

    while (true) {
      final waited = _now().difference(startedAt);
      if (waited > policy.maxWait) {
        await _recordError(
          job,
          'still_processing',
          'The PC is still working on this batch after ${waited.inMinutes} min.',
        );
        return _JobRun.stop(
          SyncOutcome.stillProcessing,
          'The PC is still processing batch #${job.id}. '
          'It will be picked up again on the next sync.',
        );
      }

      JobStatusInfo status;
      try {
        status = await api.jobStatus(serverJobId);
        consecutiveErrors = 0;
      } on ApiException catch (e) {
        if (e.kind == ApiFailureKind.unauthorized) {
          return _JobRun.stop(
            SyncOutcome.authRejected,
            'The PC rejected the token. Check it in Settings.',
          );
        }
        if (e.kind == ApiFailureKind.notFound) {
          return _countedFailure(
            job,
            'job_lost',
            'The server no longer knows this job (restart or data loss).',
            cap: policy.maxAttempts,
            stopRun: false,
          );
        }
        if (e.isTransient) {
          consecutiveErrors++;
          if (consecutiveErrors >= policy.maxConsecutiveErrors) {
            await _recordError(job, e.errorCode ?? e.kind.name, e.message);
            return _JobRun.stop(
              SyncOutcome.unreachable,
              'Lost contact with the PC while waiting: ${e.message}',
            );
          }
          await _sleep(policy.delay(pollIndex++));
          continue;
        }
        await _recordError(job, e.errorCode ?? e.kind.name, e.message);
        return _JobRun.stop(SyncOutcome.needsAttention, _describe(e));
      }

      switch (status.state) {
        case JobState.queued:
        case JobState.processing:
          onStatus?.call(SyncStatus(
            SyncPhase.waiting,
            'PC is ${status.state.name} the batch (${waited.inSeconds}s)...',
            serverState: status.state,
            waited: waited,
          ));
          await _sleep(policy.delay(pollIndex++));
          continue;
        case JobState.failed:
          return _serverFailed(job, status.errorCode, status.errorMessage);
        case JobState.completed:
          onStatus?.call(const SyncStatus(
            SyncPhase.validating,
            'Validating the result...',
          ));
          try {
            final json = await api.jobResult(serverJobId);
            return await _apply(job, json);
          } on ApiException catch (e) {
            if (e.kind == ApiFailureKind.unauthorized) {
              return _JobRun.stop(
                SyncOutcome.authRejected,
                'The PC rejected the token. Check it in Settings.',
              );
            }
            if (e.kind == ApiFailureKind.jobFailed) {
              return _serverFailed(job, e.errorCode, e.message);
            }
            if (e.kind == ApiFailureKind.notReady || e.isTransient) {
              consecutiveErrors++;
              if (consecutiveErrors >= policy.maxConsecutiveErrors) {
                await _recordError(job, e.errorCode ?? e.kind.name, e.message);
                return _JobRun.stop(
                  SyncOutcome.unreachable,
                  'Could not fetch the result: ${e.message}',
                );
              }
              await _sleep(policy.delay(pollIndex++));
              continue;
            }
            await _recordError(job, e.errorCode ?? e.kind.name, e.message);
            return _JobRun.stop(SyncOutcome.needsAttention, _describe(e));
          }
      }
    }
  }

  Future<_JobRun> _serverFailed(
    OutboxJob job,
    String? code,
    String? message,
  ) async {
    final c = code ?? 'unknown';
    final text = message ?? 'The PC reported a failure ($c).';
    switch (c) {
      case 'llm_unavailable':
        // The environment is down, not the batch: this does not count as an attempt.
        await _resetToPending(job, c, text);
        return _JobRun.stop(
          SyncOutcome.llmUnavailable,
          'The language model is not available on the PC right now.',
        );
      case 'llm_timeout':
        return _countedFailure(job, c, text,
            cap: policy.maxAttempts, stopRun: true);
      case 'internal_error':
        return _countedFailure(job, c, text,
            cap: policy.maxAttempts, stopRun: false);
      case 'llm_invalid_output':
        return _countedFailure(job, c, text,
            cap: policy.maxAttemptsInvalidOutput, stopRun: false);
      default:
        await outbox.update(job.copyWith(
          state: OutboxState.failed,
          lastErrorCode: c,
          lastErrorMessage: text,
          updatedAt: _now(),
        ));
        return _JobRun.failed('Batch #${job.id} failed on the PC ($c): $text');
    }
  }

  Future<void> _resetToPending(OutboxJob job, String code, String text) {
    return outbox.update(job.copyWith(
      state: OutboxState.pending,
      clearServerJobId: true,
      lastErrorCode: code,
      lastErrorMessage: text,
      updatedAt: _now(),
    ));
  }

  /// A failure that may be caused by the batch itself: counted, and after the
  /// cap the batch is parked as "needs attention".
  Future<_JobRun> _countedFailure(
    OutboxJob job,
    String code,
    String text, {
    required int cap,
    required bool stopRun,
  }) async {
    final attempts = job.attempts + 1;
    if (attempts >= cap) {
      await outbox.update(job.copyWith(
        state: OutboxState.failed,
        attempts: attempts,
        lastErrorCode: code,
        lastErrorMessage: text,
        updatedAt: _now(),
      ));
      return _JobRun.failed(
        'Batch #${job.id} failed $attempts time(s) ($code): $text',
      );
    }
    final reset = job.copyWith(
      state: OutboxState.pending,
      clearServerJobId: true,
      attempts: attempts,
      lastErrorCode: code,
      lastErrorMessage: text,
      updatedAt: _now(),
    );
    await outbox.update(reset);
    if (stopRun) {
      return _JobRun.stop(
        SyncOutcome.llmUnavailable,
        'The PC timed out on batch #${job.id}; it will be retried on the next sync.',
      );
    }
    return _JobRun.resubmit(reset);
  }

  Map<String, DateTime> _timetableReferences(OutboxJob job) {
    final zone = job.request['timezone'];
    if (zone is! String) return const {};
    final references = <String, DateTime>{};
    for (final entry in job.aliases.sourceTimes.entries) {
      final instant = DateTime.fromMillisecondsSinceEpoch(entry.value, isUtc: true);
      final local = timetableLocalTime(instant, zone);
      if (local != null) references[entry.key] = local;
    }
    if (job.aliases.sourceTimes.isNotEmpty || job.request['recognition_version'] == 2) return references;

    // Older jobs have timestamps on the wire but no local epoch map.
    void add(String key, Object? timestamp) {
      final local = timestamp is String ? timetableLegacyTime(timestamp, zone) : null;
      if (local != null) references[key] = local;
    }
    for (final message in job.request['telegram_messages'] as List? ?? const []) {
      if (message is! Map) continue;
      final chat = job.aliases.chats[message['chat_id']];
      final id = message['message_id'];
      if (chat != null && id is String) add('tg|$chat|$id', message['timestamp']);
    }
    for (final page in job.request['website_pages'] as List? ?? const []) {
      if (page is! Map) continue;
      final ref = job.aliases.websites[page['website_id']];
      if (ref != null && ref.viaChatId == null) {
        add('web|${ref.siteId}|${ref.pageKey}', page['fetched_at']);
      }
    }
    return references;
  }

  DateTime? _referenceFor(ExtractedTask task, Map<String, DateTime> references) {
    DateTime? firstMessage;
    DateTime? firstPage;
    for (final source in task.sources) {
      final time = references[source.key];
      if (time == null) continue;
      if (source.type == 'telegram' || source.viaChatId != null) {
        if (firstMessage == null || time.isBefore(firstMessage)) firstMessage = time;
      } else {
        if (firstPage == null || time.isBefore(firstPage)) firstPage = time;
      }
    }
    return firstMessage ?? firstPage;
  }

  ExtractedTask _resolveAcademicTask(
    ExtractedTask task, AcademicPlan? plan, int? subject, WeekAnchor? anchor,
    DateTime? reference, OutboxJob job, List<TimetableSlot> slots,
  ) {
    final verified = task.academicEvidence;
    if (verified != null) {
      return _resolveVerifiedTask(task, verified, plan, subject, anchor, reference, job, slots);
    }
    final websiteKeys = task.sources
        .where((ref) => ref.type == 'website' && ref.origin == null)
        .map((ref) => ref.key).toSet();
    final sourceTexts = <String>[];
    var exactAssignment = false;
    for (final page in (job.request['website_pages'] as List?) ?? const []) {
      if (page is! Map || page['content'] is! String) continue;
      final ref = job.aliases.websites[page['website_id']];
      if (ref?.siteId == collegeOrigin.host &&
          websiteKeys.contains('web|${ref!.siteId}|${ref.pageKey}')) {
        sourceTexts.add(page['content'] as String);
        exactAssignment |= ref.collegeAssignment != null;
      }
    }
    final proposedIntent = readScheduleIntent('${task.title}\n${task.description ?? ''}');
    final citedIntents = sourceTexts.map(readScheduleIntent).nonNulls.toSet();
    final intent = proposedIntent == null && !exactAssignment
        ? null
        : citedIntents.length == 1
        ? citedIntents.single
        : proposedIntent == null && citedIntents.isEmpty
        ? null
        : ScheduleDeadlineIntent.conflicting;
    final zone = job.request['timezone'];
    final explicit = <({String date, String? time})>{
      if (reference != null && zone is String && intent != null && task.deadlineSource != 'website')
        for (final text in sourceTexts)
          ?explicitHomeworkDeadline(text, reference, zone),
    };
    return withAcademicIdentity(
      task, subject,
      plan: plan, anchor: anchor, evidenceTime: reference, originalIntent: intent,
      originalOnly: sourceTexts.isNotEmpty,
      explicitEvidence: explicit.length == 1 ? explicit.single : null,
      verifyScheduleDate: sourceTexts.isNotEmpty,
    );
  }

  ExtractedTask _resolveVerifiedTask(
    ExtractedTask task, VerifiedAcademicEvidence verified, AcademicPlan? plan,
    int? subject, WeekAnchor? anchor, DateTime? reference, OutboxJob job, List<TimetableSlot> slots,
  ) {
    final registry = (job.request['subjects'] as List? ?? const []).whereType<Map>();
    final selected = registry.where((entry) => entry['id'] == 'subject_$subject').firstOrNull;
    final subjectName = task.subject ?? selected?['name'] as String?;
    final publication = task.sources.map((source) => job.aliases.sourceTimes[source.key]).nonNulls.firstOrNull;
    final instant = publication == null ? null : DateTime.fromMillisecondsSinceEpoch(publication, isUtc:true);
    final zone = job.request['timezone'] as String? ?? 'Europe/Kyiv';
    final due = verified.deadlinePhrase == null && !verified.uncertain
        ? recoverRecognitionDeadline(
            evidence: verified.spans.map((span) => (span,instant)),
            timezone:zone,plan:plan,anchor:anchor,slots:slots,subjectId:subject,subject:subjectName,
          )
        : resolveRecognitionDeadline(
            phrase:verified.deadlinePhrase,span:verified.deadlineSpan,reference:instant,
            timezone:zone,plan:plan,anchor:anchor,slots:slots,subjectId:subject,subject:subjectName,
          );
    return ExtractedTask(
      serverTaskId: task.serverTaskId, title: task.title,
      subjectId: subject, subject: task.subject, confidence: task.confidence,
      academicEvidence: verified, sources: task.sources, priority: task.priority, status: task.status,
      deadline: due.date, deadlineSource: due.source,
      scheduleIntent: due.intent, scheduleReference: due.reference,
      description: [...verified.spans, if(due.time != null) 'Час здачі: ${due.time}'].join('\n'),
    );
  }

  int? _subjectFor(SubjectRegistry registry, ExtractedTask task, {required bool trustedWire}) {
    final keys = academicSourceKeys(task.sources).toList();
    final explicit = keys.map((key) => registry.mappings[key]).whereType<int>().toSet();
    if (explicit.isNotEmpty) return registry.match(null, sources: keys)?.id;
    if (task.sources.any((ref) => ref.siteId == collegeOrigin.host && ref.assignmentId != null)) {
      final match = registry.match(task.subject);
      if (match != null) return match.id;
      if (task.subject != null) return null;
    }
    final subject = registry.byId[task.subjectId];
    return trustedWire && subject?.archived == false ? subject!.id : null;
  }

  Future<_JobRun> _apply(OutboxJob job, Map<String, dynamic> json) async {
    if (!_permitsCollege(job, await collegeDetection?.qwenPages())) {
      return _JobRun.failed('This result is held by the current website processing mode.');
    }
    final List<ExtractedTask> extracted;
    try {
      extracted = validator.validate(
        json,
        expectedJobId: job.serverJobId!,
        aliases: job.aliases,
        materialByAlias: {
          if (job.request['recognition_version'] == 2 && collegeDetection?.requireAiConsent == true)
            for (final page in (job.request['website_pages'] as List? ?? const []).whereType<Map>())
            if (page['website_id'] is String && page['content'] is String)
              page['website_id'] as String: page['content'] as String,
        },
        approvedExistingIds: {
          for (final entry in (job.request['existing_assignments'] as List? ?? const []).whereType<Map>())
            if (entry['id'] is String) entry['id'] as String,
        },
        approvedSubjectIds: switch (job.request['subjects']) {
          final List subjects => subjects.whereType<Map>().map((subject) => subject['id']).whereType<String>().toSet(),
          _ => null,
        },
      );
    } on InvalidResultException catch (e) {
      final text = e.problems.take(5).join('; ');
      await outbox.update(job.copyWith(
        state: OutboxState.failed,
        lastErrorCode: 'invalid_result',
        lastErrorMessage: text,
        updatedAt: _now(),
      ));
      return _JobRun.failed(
        'The PC result for batch #${job.id} was rejected by validation: $text',
      );
    }

    // Two phone-side, deterministic passes before merging: attach the
    // original Telegram message as evidence next to any fetched link/file
    // the model cited (point 4), then - only for tasks the server left with
    // no deadline - fill one in from the timetable if the task says
    // something like "next class" (point 6). Neither ever touches a
    // deadline the PC already provided.
    var toMerge = expandParentEvidence(extracted);
    final plan = await academic?.loadPlan();
    if (academic != null) {
      final registry = await academic!.registry();
      final refs = _timetableReferences(job);
      final anchor = await timetable?.loadAnchor();
      final slots = await timetable?.all() ?? const <TimetableSlot>[];
      toMerge = [
        for (final task in toMerge)
          _resolveAcademicTask(task, plan, _subjectFor(registry, task, trustedWire: job.request.containsKey('subjects')),
            anchor, _referenceFor(task, refs), job, slots),
      ];
    }
    final tt = timetable;
    if (tt != null && plan?.adopted != true) {
      final slots = await tt.all();
      if (slots.isNotEmpty) {
        final anchor = await tt.loadAnchor();
        final references = _timetableReferences(job);
        toMerge = applyTimetable(
          toMerge, slots, null, anchor: anchor,
          evidenceTime: (task) => _referenceFor(task, references),
        );
      }
    }

    final review = collegeDetection;
    if (review?.requireAiConsent == true) {
      bool isCollege(ExtractedTask task) =>
          task.sources.any((ref) => ref.siteId == collegeOrigin.host);
      await review!.recordRemoteReviews(toMerge.where(isCollege).toList());
      toMerge = toMerge.where((task) => !isCollege(task)).toList();
    }

    final existing = (await tasks.all()).where((task) => allowSyntheticTelegram ||
        !task.sources.any((ref) => ref.type == 'telegram' || ref.viaChatId != null ||
            (ref.origin?.startsWith('telegram_') ?? false))).toList();
    final merged = merger.merge(
      existing: existing,
      incoming: toMerge,
      now: _now(),
    );
    // Tasks first, then the collected messages, the outbox job last: if the app
    // dies in between, the job is still "submitted", the result is fetched
    // again, and every step is idempotent.
    await tasks.save(merged.changed);
    final jobId = job.id;
    final group = job.aliases.documentGroup;
    if (jobId != null && collected != null) {
      if (group == null) {
        await collected!.markJobProcessed(jobId);
      } else {
        final peers = await outbox.forDocument(group);
        if (peers.every((peer) => peer.id == jobId || peer.state == OutboxState.done)) {
          for (final peer in peers) {
            if (peer.id != null) await collected!.markJobProcessed(peer.id!);
          }
        }
      }
    }
    await outbox.update(job.copyWith(
      state: OutboxState.done,
      clearError: true,
      updatedAt: _now(),
    ));
    return _JobRun.done(merged.inserted, merged.updated);
  }
}
