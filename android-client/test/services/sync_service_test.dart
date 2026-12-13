import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/data/remote/api_exception.dart';
import 'package:homework_planner/data/remote/api_models.dart';
import 'package:homework_planner/domain/alias_map.dart';
import 'package:homework_planner/domain/pc_settings.dart';
import 'package:homework_planner/domain/timetable.dart';
import 'package:homework_planner/domain/repositories.dart';
import 'package:homework_planner/services/connection_probe.dart';
import 'package:homework_planner/services/sync_service.dart';

import '../support/fakes.dart';

ApiException net() => const ApiException(ApiFailureKind.network, 'connection refused');

JobStatusInfo failedJob(String id, String code) =>
    JobStatusInfo(jobId: id, state: JobState.failed, errorCode: code, errorMessage: 'msg $code');

Future<OutboxJob> onlyJob(Harness h) async => (await h.outbox.recent()).single;

void main() {
  test('sync resolves from the cited message in Kyiv, not a later message or batch clock', () async {
    final timetable = InMemoryTimetableRepository();
    await timetable.saveAnchor(WeekAnchor(DateTime.utc(2025, 12, 29), WeekParity.odd));
    await timetable.save(const TimetableSlot(
      weekday: 1, startMinutes: 600, subject: 'Math', weeks: LessonWeeks.odd,
    ));
    await timetable.save(const TimetableSlot(
      weekday: 1, startMinutes: 600, subject: 'Programming', weeks: LessonWeeks.even,
    ));
    final h = Harness(timetable: timetable)..clock = DateTime.utc(2026, 1, 12, 14);
    h.api.resultHandler = (id, _) async {
      final request = h.api.requestsByJob[id]!;
      return resultEnvelope(id, [
      taskJson(id: 'a', subject: 'Math', title: 'Практична до наступної пари', sources: [tgSource(request)]),
      taskJson(id: 'b', subject: 'Math', title: 'Quiz before the next class',
        deadline: '2026-01-14', sources: [tgSource(request, 1)]),
      ]);
    };
    await h.enqueueToday([
      tg('1', 'Практична до наступної пари', DateTime.utc(2026, 1, 12, 7)),
      tg('2', 'Different assignment after class', DateTime.utc(2026, 1, 12, 11)),
    ]);
    final planned = await onlyJob(h);
    final aliases = AliasMap.fromJson(planned.aliases.toJson());
    expect(aliases.sourceTimes['tg|class-10a|1'], DateTime.utc(2026, 1, 12, 7).millisecondsSinceEpoch);
    expect(planned.request.containsKey('source_times'), isFalse);
    expect((await h.service.syncPending()).outcome, SyncOutcome.completed);
    final tasks = await h.tasks.all();
    expect(tasks.map((t) => (t.deadline, t.deadlineSource)), [
      ('2026-01-12', 'timetable'),
      ('2026-01-14', null),
    ]);
  });

  group('happy path', () {
    test('queued -> processing -> completed: task validated, merged, stored', () async {
      final h = Harness();
      h.api.statusHandler = (id, call) async => JobStatusInfo(
            jobId: id,
            state: call == 1
                ? JobState.queued
                : call == 2
                    ? JobState.processing
                    : JobState.completed,
          );

      expect(await h.enqueueToday(), 1);
      final phases = <SyncPhase>[];
      final report = await h.service.syncPending(onStatus: (s) => phases.add(s.phase));

      expect(report.outcome, SyncOutcome.completed);
      expect(report.jobsCompleted, 1);
      expect(report.tasksInserted, 1);
      expect(report.tasksUpdated, 0);

      final stored = await h.tasks.all();
      expect(stored, hasLength(1));
      expect(stored.single.subject, 'Математика');
      expect(stored.single.title, 'Параграф 12, номери 3-8');
      expect(stored.single.deadline, '2026-09-21');
      // alias c1 was resolved back to the real chat id before storing
      expect(stored.single.sources.single.chatId, 'class-10a');

      final job = await onlyJob(h);
      expect(job.state, OutboxState.done);
      expect(job.serverJobId, 'job-1');

      expect(h.api.statusCalls, 3);
      expect(h.api.resultCalls, 1);
      expect(phases, containsAllInOrder([SyncPhase.submitting, SyncPhase.waiting, SyncPhase.validating, SyncPhase.finished]));
      expect(h.api.closeCalls, 1);
    });

    test('polling backs off (2s, 3s, 4.5s, ...) and never blocks: sleeping is injected', () async {
      final h = Harness();
      h.api.statusHandler = (id, call) async => JobStatusInfo(
            jobId: id,
            state: call < 6 ? JobState.processing : JobState.completed,
          );
      await h.enqueueToday();
      await h.service.syncPending();

      expect(h.slept.map((d) => d.inMilliseconds), [2000, 3000, 4500, 6750, 10125]);
    });

    test('the request sent is the planned one: local time, aliases, hints', () async {
      final h = Harness();
      await h.enqueueToday();
      await h.service.syncPending();

      final sent = h.api.submitted.single;
      expect(sent['current_datetime'], '2026-09-20T12:00:00');
      expect(sent['subject_hints'], ['Математика', 'Фізика']);
      final m = (sent['telegram_messages'] as List<dynamic>).first as Map<String, dynamic>;
      expect(m['chat_id'], 'c1');
    });

    test('nothing to send and not configured are reported without calling the PC', () async {
      final h = Harness();
      expect((await h.service.syncPending()).outcome, SyncOutcome.nothingToDo);
      expect(h.factoryCalls, 0);

      final unconfigured = Harness(settings: const PcSettings(baseUrl: '', token: ''));
      await unconfigured.enqueueToday();
      expect((await unconfigured.service.syncPending()).outcome, SyncOutcome.notConfigured);
      expect(unconfigured.factoryCalls, 0);
      expect(await unconfigured.outbox.unfinished(), hasLength(1)); // still queued
    });
  });

  group('failed jobs', () {
    test('llm_unavailable: batch goes back to pending, no attempt counted, resumes later', () async {
      final h = Harness();
      h.api.statusHandler = (id, call) async => failedJob(id, 'llm_unavailable');
      await h.enqueueToday();

      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.llmUnavailable);
      expect(await h.tasks.all(), isEmpty);
      var job = await onlyJob(h);
      expect(job.state, OutboxState.pending);
      expect(job.serverJobId, isNull);
      expect(job.attempts, 0);
      expect(job.lastErrorCode, 'llm_unavailable');

      // The LLM comes back: the same batch is sent again and completes.
      h.api.statusHandler = null;
      final again = await h.service.syncPending();
      expect(again.outcome, SyncOutcome.completed);
      expect(h.api.submitted, hasLength(2));
      expect(await h.tasks.all(), hasLength(1));
      job = await onlyJob(h);
      expect(job.state, OutboxState.done);
      expect(job.lastErrorCode, isNull);
    });

    test('internal_error (server restarted): resubmitted within the same run', () async {
      final h = Harness();
      h.api.statusHandler = (id, call) async =>
          call <= 2 ? failedJob(id, 'internal_error') : JobStatusInfo(jobId: id, state: JobState.completed);
      await h.enqueueToday();

      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.completed);
      expect(h.api.submitted, hasLength(3));
      expect((await onlyJob(h)).attempts, 2);
    });

    test('internal_error three times: parked as needs attention, tasks untouched', () async {
      final h = Harness();
      h.api.statusHandler = (id, call) async => failedJob(id, 'internal_error');
      await h.enqueueToday();

      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.needsAttention);
      expect(h.api.submitted, hasLength(3));
      final job = await onlyJob(h);
      expect(job.state, OutboxState.failed);
      expect(job.attempts, 3);
      expect(await h.tasks.all(), isEmpty);
      expect(await h.outbox.unfinished(), isEmpty); // no automatic retry any more
    });

    test('llm_invalid_output is retried once, then needs attention', () async {
      final h = Harness();
      h.api.statusHandler = (id, call) async => failedJob(id, 'llm_invalid_output');
      await h.enqueueToday();

      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.needsAttention);
      expect(h.api.submitted, hasLength(2));
      expect((await onlyJob(h)).state, OutboxState.failed);
    });

    test('llm_timeout stops the run, is counted, and is retried on the next sync', () async {
      final h = Harness();
      h.api.statusHandler = (id, call) async =>
          call == 1 ? failedJob(id, 'llm_timeout') : JobStatusInfo(jobId: id, state: JobState.completed);
      await h.enqueueToday();

      final first = await h.service.syncPending();
      expect(first.outcome, SyncOutcome.llmUnavailable);
      final job = await onlyJob(h);
      expect(job.state, OutboxState.pending);
      expect(job.attempts, 1);

      expect((await h.service.syncPending()).outcome, SyncOutcome.completed);
    });

    test('an unknown failure code is not retried', () async {
      final h = Harness();
      h.api.statusHandler = (id, call) async => failedJob(id, 'something_new');
      await h.enqueueToday();
      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.needsAttention);
      expect(h.api.submitted, hasLength(1));
      expect((await onlyJob(h)).lastErrorCode, 'something_new');
    });

    test('a failure reported by the result endpoint (422) is handled like a failed status', () async {
      final h = Harness();
      h.api.resultHandler = (id, call) async =>
          throw const ApiException(ApiFailureKind.jobFailed, 'timed out', errorCode: 'llm_timeout');
      await h.enqueueToday();
      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.llmUnavailable);
      expect((await onlyJob(h)).state, OutboxState.pending);
    });
  });

  group('network and authentication failures', () {
    test('submit fails with a network error: batch stays pending, nothing lost', () async {
      final h = Harness();
      h.api.submitHandler = (req, n) async => throw net();
      await h.enqueueToday();

      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.unreachable);
      final job = await onlyJob(h);
      expect(job.state, OutboxState.pending);
      expect(job.lastErrorCode, 'network');
      expect(job.request['telegram_messages'], isNotEmpty); // payload kept

      h.api.submitHandler = null;
      expect((await h.service.syncPending()).outcome, SyncOutcome.completed);
    });

    test('401 on submit: run stops with authRejected, batch kept', () async {
      final h = Harness();
      h.api.submitHandler = (req, n) async =>
          throw const ApiException(ApiFailureKind.unauthorized, 'bad token', httpStatus: 401);
      await h.enqueueToday();
      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.authRejected);
      expect((await onlyJob(h)).state, OutboxState.pending);
    });

    test('401 while polling: authRejected, job stays submitted', () async {
      final h = Harness();
      h.api.statusHandler = (id, call) async =>
          throw const ApiException(ApiFailureKind.unauthorized, 'bad token', httpStatus: 401);
      await h.enqueueToday();
      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.authRejected);
      expect((await onlyJob(h)).state, OutboxState.submitted);
    });

    test('429 queue_full: serverBusy', () async {
      final h = Harness();
      h.api.submitHandler = (req, n) async =>
          throw const ApiException(ApiFailureKind.queueFull, 'queue is full', httpStatus: 429);
      await h.enqueueToday();
      expect((await h.service.syncPending()).outcome, SyncOutcome.serverBusy);
      expect((await onlyJob(h)).state, OutboxState.pending);
    });

    test('400 on submit rejects only that batch; the next batch is still sent', () async {
      final h = Harness();
      h.api.submitHandler = (req, n) async {
        if (n == 1) {
          throw const ApiException(
            ApiFailureKind.invalidRequest,
            'Request validation failed',
            httpStatus: 400,
            details: ['timezone is required'],
          );
        }
        return 'job-$n';
      };
      // two different days -> two batches
      await h.enqueueToday([
        tg('1', 'математика', DateTime(2026, 9, 19, 10, 0)),
        tg('2', 'математика: параграф 12', DateTime(2026, 9, 20, 10, 0)),
      ]);

      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.needsAttention);
      expect(report.jobsCompleted, 1);
      final jobs = await h.outbox.recent();
      expect(jobs.map((j) => j.state), [OutboxState.done, OutboxState.failed]); // newest first
      expect(jobs.last.lastErrorMessage, contains('timezone is required'));
    });

    test('transient errors while polling are retried with backoff and recover', () async {
      final h = Harness();
      h.api.statusHandler = (id, call) async {
        if (call <= 2) throw net();
        return JobStatusInfo(jobId: id, state: JobState.completed);
      };
      await h.enqueueToday();
      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.completed);
      expect(h.slept, hasLength(2));
      expect(h.api.submitted, hasLength(1)); // never resubmitted
    });

    test('losing the PC for good while polling: unreachable, job stays submitted and resumes without resubmitting', () async {
      final h = Harness();
      h.api.statusHandler = (id, call) async => throw net();
      await h.enqueueToday();

      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.unreachable);
      var job = await onlyJob(h);
      expect(job.state, OutboxState.submitted);
      expect(job.serverJobId, 'job-1');
      expect(h.api.statusCalls, 5); // maxConsecutiveErrors

      h.api.statusHandler = null;
      final again = await h.service.syncPending();
      expect(again.outcome, SyncOutcome.completed);
      expect(h.api.submitted, hasLength(1)); // same server job was picked up again
      job = await onlyJob(h);
      expect(job.state, OutboxState.done);
    });

    test('the server forgot the job (404 while polling): resubmitted', () async {
      final h = Harness();
      h.api.statusHandler = (id, call) async {
        if (id == 'job-1') {
          throw const ApiException(ApiFailureKind.notFound, 'job not found', httpStatus: 404);
        }
        return JobStatusInfo(jobId: id, state: JobState.completed);
      };
      await h.enqueueToday();
      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.completed);
      expect(h.api.submitted, hasLength(2));
      expect((await onlyJob(h)).serverJobId, 'job-2');
    });

    test('a slow PC is not a failure: stillProcessing, then picked up on the next sync', () async {
      final h = Harness(policy: const SyncPolicy(maxWait: Duration(seconds: 30)));
      h.api.statusHandler = (id, call) async => JobStatusInfo(
            jobId: id,
            state: call <= 50 ? JobState.processing : JobState.completed,
          );
      await h.enqueueToday();

      final first = await h.service.syncPending();
      expect(first.outcome, SyncOutcome.stillProcessing);
      final job = await onlyJob(h);
      expect(job.state, OutboxState.submitted);
      expect(job.serverJobId, 'job-1');

      // Later the PC has finished.
      h.api.statusHandler = null;
      final second = await h.service.syncPending();
      expect(second.outcome, SyncOutcome.completed);
      expect(h.api.submitted, hasLength(1));
      expect(await h.tasks.all(), hasLength(1));
    });

    test('result not ready yet (409) is polled again', () async {
      final h = Harness();
      h.api.resultHandler = (id, call) async {
        if (call == 1) {
          throw const ApiException(ApiFailureKind.notReady, 'not finished', httpStatus: 409);
        }
        return h.api.defaultResult(id);
      };
      await h.enqueueToday();
      expect((await h.service.syncPending()).outcome, SyncOutcome.completed);
      expect(h.api.resultCalls, 2);
    });
  });

  group('invalid responses', () {
    test('an invalid result is rejected as a whole; existing tasks stay untouched', () async {
      final h = Harness();
      // first sync stores one good task
      await h.enqueueToday();
      await h.service.syncPending();
      final before = await h.tasks.all();
      expect(before, hasLength(1));

      // second batch comes back with confidence 7 (invalid)
      h.api.resultHandler = (id, call) async => resultEnvelope(id, [
            taskJson(
              id: 'bad',
              title: 'Щось нове',
              subject: 'Фізика',
              deadline: '2026-09-25',
              confidence: 7,
              sources: [tgSource(h.api.requestsByJob[id]!)],
            ),
          ]);
      await h.enqueueToday([tg('2001', 'фізика: задачі 1-5 до п’ятниці', DateTime(2026, 9, 20, 11, 0))]);
      final report = await h.service.syncPending();

      expect(report.outcome, SyncOutcome.needsAttention);
      expect(await h.tasks.all(), hasLength(1));
      final failed = (await h.outbox.recent()).first;
      expect(failed.state, OutboxState.failed);
      expect(failed.lastErrorCode, 'invalid_result');
      expect(failed.lastErrorMessage, contains('confidence'));
    });

    test('a result pointing at a message that was never sent is rejected', () async {
      final h = Harness();
      h.api.resultHandler = (id, call) async => resultEnvelope(id, [
            taskJson(id: 't', title: 'x', sources: [
              {'source_type': 'telegram', 'chat_id': 'c1', 'message_id': 'made-up'},
            ]),
          ]);
      await h.enqueueToday();
      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.needsAttention);
      expect(await h.tasks.all(), isEmpty);
    });

    test('an unparseable reply (wrong server?) stops the run without losing the batch', () async {
      final h = Harness();
      h.api.submitHandler = (req, n) async =>
          throw const ApiException(ApiFailureKind.invalidResponse, 'Is the URL the PC server?');
      await h.enqueueToday();
      final report = await h.service.syncPending();
      expect(report.outcome, SyncOutcome.needsAttention);
      expect((await onlyJob(h)).state, OutboxState.pending);
    });
  });

  group('phone-side de-duplication and user state', () {
    test('the same homework mentioned again is merged, not duplicated', () async {
      final h = Harness();
      await h.enqueueToday();
      await h.service.syncPending();

      // Later: a reminder. The PC returns a NEW task id for the same homework.
      h.clock = DateTime(2026, 9, 20, 18, 0);
      h.api.resultHandler = (id, call) async => resultEnvelope(id, [
            taskJson(
              id: 'completely-new-id',
              subject: 'Математика',
              title: 'Параграф 12, номери 3-8 (нагадування)',
              deadline: '2026-09-21',
              confidence: 0.65,
              sources: [tgSource(h.api.requestsByJob[id]!)],
            ),
          ]);
      await h.enqueueToday([tg('1014', 'Нагадую ще раз: математика, параграф 12, здати завтра', DateTime(2026, 9, 20, 17, 45))]);
      final report = await h.service.syncPending();

      expect(report.tasksInserted, 0);
      expect(report.tasksUpdated, 1);
      final all = await h.tasks.all();
      expect(all, hasLength(1));
      expect(all.single.sources.map((s) => s.messageId), ['1002', '1014']);
      expect(all.single.confidence, 0.65);
      expect(all.single.title, 'Параграф 12, номери 3-8 (нагадування)');
    });

    test("the user's done mark survives a later sync", () async {
      final h = Harness();
      await h.enqueueToday();
      await h.service.syncPending();
      final id = (await h.tasks.all()).single.id!;
      final doneAt = DateTime(2026, 9, 20, 13, 0);
      await h.tasks.setCompleted(id, doneAt);

      await h.enqueueToday([tg('1014', 'нагадування про математику', DateTime(2026, 9, 20, 17, 45))]);
      await h.service.syncPending();

      final all = await h.tasks.all();
      expect(all, hasLength(1));
      expect(all.single.completedAt, doneAt);
    });

    test('stored subjects become hints for the next batch', () async {
      final h = Harness();
      await h.enqueueToday();
      await h.service.syncPending();

      await h.service.enqueue(
        telegram: [tg('3', 'щось нове', DateTime(2026, 9, 20, 11, 0))],
        pages: const [],
      );
      final next = (await h.outbox.unfinished()).single;
      expect(next.request['subject_hints'], ['Математика']);
    });

    test('no failure ever deletes tasks that are already stored', () async {
      final h = Harness();
      await h.enqueueToday();
      await h.service.syncPending();
      expect(await h.tasks.all(), hasLength(1));

      h.api.statusHandler = (id, call) async => throw net();
      await h.enqueueToday([tg('9', 'ще щось', DateTime(2026, 9, 20, 11, 0))]);
      await h.service.syncPending();
      expect(await h.tasks.all(), hasLength(1));
    });
  });

  group('connection probe', () {
    test('reachable and token accepted', () async {
      final s = await probeConnection(ScriptedApi(), DateTime(2026, 9, 20));
      expect(s.isHealthy, isTrue);
      expect(s.modelName, 'test-model');
    });
  });
}
