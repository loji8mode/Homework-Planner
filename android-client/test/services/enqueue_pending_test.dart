import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/remote/api_models.dart';
import 'package:homework_planner/domain/repositories.dart';
import 'package:homework_planner/domain/source.dart';
import 'package:homework_planner/services/sync_service.dart';

import '../support/fakes.dart';

Future<SourceCounts> countsOf(Harness h, MonitoredSource s) async =>
    (await h.collected.countsBySource())[s.id] ?? const SourceCounts();

void main() {
  final today10 = DateTime(2026, 9, 20, 10, 0);

  test('only messages of ENABLED sources become batches', () async {
    final h = Harness();
    final klass = await h.addSource('class-10a', [
      tg('1', 'математика: параграф 12, здати завтра', today10, chat: 'class-10a'),
      tg('2', 'номери 3-8', today10.add(const Duration(minutes: 5)), chat: 'class-10a'),
    ]);
    final friends = await h.addSource(
      'friends',
      [tg('7', 'піца сьогодні?', today10, chat: 'friends')],
      enabled: false,
    );

    expect(await h.service.enqueuePending(), 1);

    final job = (await h.outbox.unfinished()).single;
    expect(job.aliases.chats, {'c1': 'class-10a'});
    expect(job.telegramCount, 2);
    expect(job.request.toString().contains('піца'), isFalse); // never left the phone

    final classCounts = await countsOf(h, klass);
    expect(classCounts.queued, 2);
    expect(classCounts.pending, 0);
    final friendsCounts = await countsOf(h, friends);
    expect(friendsCounts.pending, 1);
    expect(friendsCounts.queued, 0);
  });

  test('a second call does not batch the same messages twice', () async {
    final h = Harness();
    await h.addSource('class-10a', [tg('1', 'математика', today10, chat: 'class-10a')]);

    expect(await h.service.enqueuePending(), 1);
    expect(await h.service.enqueuePending(), 0);
    expect(await h.outbox.recent(), hasLength(1));
  });

  test('after a successful sync the messages are processed', () async {
    final h = Harness();
    final klass = await h.addSource('class-10a', [
      tg('1', 'математика: параграф 12, здати завтра', today10, chat: 'class-10a'),
      tg('2', 'номери 3-8', today10.add(const Duration(minutes: 5)), chat: 'class-10a'),
    ]);

    await h.service.enqueuePending();
    final report = await h.service.syncPending();

    expect(report.outcome, SyncOutcome.completed);
    final counts = await countsOf(h, klass);
    expect(counts.processed, 2);
    expect(counts.queued, 0);
    expect(counts.pending, 0);
    expect(await h.tasks.all(), hasLength(1));
  });

  test('a batch that needs attention keeps its messages queued; Retry lets it finish', () async {
    final h = Harness();
    final klass = await h.addSource('class-10a', [tg('1', 'математика', today10, chat: 'class-10a')]);
    h.api.statusHandler = (id, call) async => JobStatusInfo(
          jobId: id,
          state: JobState.failed,
          errorCode: 'internal_error',
          errorMessage: 'restarted',
        );

    await h.service.enqueuePending();
    final failedRun = await h.service.syncPending();
    expect(failedRun.outcome, SyncOutcome.needsAttention);

    final failed = (await h.outbox.recent()).single;
    expect(failed.state, OutboxState.failed);
    expect((await countsOf(h, klass)).queued, 1); // not lost, not re-batched
    expect(await h.service.enqueuePending(), 0);

    // The user taps Retry; the PC works this time.
    h.api.statusHandler = null;
    await h.service.retry(failed);
    final retried = (await h.outbox.unfinished()).single;
    expect(retried.state, OutboxState.pending);
    expect(retried.attempts, 0);
    expect(retried.lastErrorCode, isNull);
    expect(retried.serverJobId, isNull);

    final report = await h.service.syncPending();
    expect(report.outcome, SyncOutcome.completed);
    final counts = await countsOf(h, klass);
    expect(counts.processed, 1);
    expect(counts.queued, 0);
  });

  test('messages of different days become one batch per day, each tracked separately', () async {
    final h = Harness();
    final klass = await h.addSource('class-10a', [
      tg('1', 'математика вчора', DateTime(2026, 9, 19, 10, 0), chat: 'class-10a'),
      tg('2', 'ще вчора', DateTime(2026, 9, 19, 11, 0), chat: 'class-10a'),
      tg('3', 'математика сьогодні', today10, chat: 'class-10a'),
    ]);

    expect(await h.service.enqueuePending(), 2);
    final jobs = await h.outbox.unfinished();
    expect(jobs.map((j) => j.telegramCount), [2, 1]);
    expect(jobs[0].request['current_datetime'], '2026-09-19T11:00:00'); // newest message of that day
    expect(jobs[1].request['current_datetime'], '2026-09-20T12:00:00'); // now (today)

    final report = await h.service.syncPending();
    expect(report.jobsCompleted, 2);
    expect((await countsOf(h, klass)).processed, 3);
  });

  test('switching a source off keeps its messages pending until it is switched on again', () async {
    final h = Harness();
    final klass = await h.addSource('class-10a', [tg('1', 'математика', today10, chat: 'class-10a')]);
    await h.sources.setEnabled(klass.id!, false);

    expect(await h.service.enqueuePending(), 0);
    expect((await countsOf(h, klass)).pending, 1);

    await h.sources.setEnabled(klass.id!, true);
    expect(await h.service.enqueuePending(), 1);
  });

  test('an edited message is batched and processed again', () async {
    final h = Harness();
    final klass = await h.addSource('class-10a', [tg('1', 'математика: параграф 12', today10, chat: 'class-10a')]);
    await h.service.enqueuePending();
    await h.service.syncPending();
    expect((await countsOf(h, klass)).processed, 1);

    final stats = await h.collected.upsertMessage(
      sourceId: klass.id!,
      messageId: '1',
      sentAt: today10,
      now: h.clock,
      text: 'математика: параграф 13',
      sender: 'Вчителька Іванова',
    );
    expect(stats.updated, 1);
    expect(await h.service.enqueuePending(), 1);
  });

  test('without a collected repository enqueuePending does nothing', () async {
    final h = Harness();
    final bare = SyncService(
      settings: h.settingsStore,
      outbox: h.outbox,
      tasks: h.tasks,
      apiFactory: (_) => h.api,
    );
    expect(await bare.enqueuePending(), 0);
  });
}
