import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/domain/task_merger.dart';
import 'package:homework_planner/domain/urgency.dart';

const merger = TaskMerger();
final now = DateTime(2026, 9, 20, 12, 0);
final earlier = DateTime(2026, 9, 19, 8, 0);

SourceRef tgRef(String msg, {String chat = 'class-10a'}) =>
    SourceRef.telegram(chatId: chat, messageId: msg);

ExtractedTask incoming({
  String id = 'srv-2',
  String? subject = 'Математика',
  String title = 'Параграф 12, номери 3-8',
  String? description,
  String? deadline = '2026-09-21',
  String? deadlineSource,
  double confidence = 0.5,
  TaskPriority? priority = TaskPriority.high,
  ServerTaskStatus? status = ServerTaskStatus.open,
  List<SourceRef>? sources,
}) =>
    ExtractedTask(
      serverTaskId: id,
      subject: subject,
      title: title,
      description: description,
      deadline: deadline,
      deadlineSource: deadlineSource,
      confidence: confidence,
      priority: priority,
      status: status,
      sources: sources ?? [tgRef('1004')],
    );

StoredTask stored({
  int id = 1,
  String? subject = 'Математика',
  String title = 'Параграф 12',
  String? description,
  String? deadline = '2026-09-21',
  double confidence = 0.5,
  DateTime? completedAt,
  List<SourceRef>? sources,
}) =>
    StoredTask(
      id: id,
      serverTaskId: 'srv-1',
      subject: subject,
      title: title,
      description: description,
      deadline: deadline,
      serverPriority: TaskPriority.medium,
      serverStatus: ServerTaskStatus.open,
      confidence: confidence,
      sources: sources ?? [tgRef('1002')],
      completedAt: completedAt,
      firstSeenAt: earlier,
      lastSeenAt: earlier,
    );

void main() {
  group('TaskMerger', () {
    test('inserts a task that matches nothing', () {
      final r = merger.merge(existing: const [], incoming: [incoming()], now: now);
      expect(r.inserted, 1);
      expect(r.updated, 0);
      expect(r.changed.single.id, isNull);
      expect(r.changed.single.firstSeenAt, now);
      expect(r.changed.single.completedAt, isNull);
    });

    test('same subject and same deadline merge (case/whitespace-insensitive)', () {
      final r = merger.merge(
        existing: [stored()],
        incoming: [incoming(subject: '  математика ', title: 'Параграф 12, номери 3-8 (письмово)')],
        now: now,
      );
      expect(r.inserted, 0);
      expect(r.updated, 1);
      final t = r.changed.single;
      expect(t.id, 1);
      expect(t.title, 'Параграф 12, номери 3-8 (письмово)'); // the longer one
      expect(t.subject, 'Математика'); // keeps the stored spelling
      expect(t.serverTaskId, 'srv-2'); // latest
      expect(t.sources.map((s) => s.key), ['tg|class-10a|1002', 'tg|class-10a|1004']);
      expect(t.firstSeenAt, earlier);
      expect(t.lastSeenAt, now);
    });

    test('a null deadline never merges by subject alone', () {
      final r = merger.merge(
        existing: [stored(deadline: null)],
        incoming: [incoming(deadline: null, title: 'Інше завдання', sources: [tgRef('2000')])],
        now: now,
      );
      expect(r.inserted, 1);
      expect(r.updated, 0);
    });

    test('different deadlines stay separate tasks', () {
      final r = merger.merge(
        existing: [stored()],
        incoming: [incoming(deadline: '2026-09-25', sources: [tgRef('2000')])],
        now: now,
      );
      expect(r.inserted, 1);
    });

    test('shared source + same title merges and adopts a newly known deadline', () {
      final r = merger.merge(
        existing: [stored(deadline: null, title: 'Параграф 12')],
        incoming: [incoming(title: ' параграф 12', deadline: '2026-09-22', sources: [tgRef('1002')])],
        now: now,
      );
      expect(r.inserted, 0);
      expect(r.changed.single.deadline, '2026-09-22');
    });

    test('one message that yields two different tasks does not collapse them', () {
      final r = merger.merge(
        existing: [stored(title: 'Математика: параграф 12', deadline: '2026-09-21')],
        incoming: [
          incoming(
            subject: 'Фізика',
            title: 'Фізика: задачі 1-5',
            deadline: '2026-09-22',
            sources: [tgRef('1002')], // same message as the stored task
          ),
        ],
        now: now,
      );
      expect(r.inserted, 1);
      expect(r.updated, 0);
    });

    test("the user's completion mark survives a re-sync", () {
      final done = DateTime(2026, 9, 19, 20, 0);
      final r = merger.merge(
        existing: [stored(completedAt: done)],
        incoming: [incoming()],
        now: now,
      );
      expect(r.changed.single.completedAt, done);
      expect(r.changed.single.isDone, isTrue);
    });

    test('duplicates inside one incoming batch collapse into one new task', () {
      final r = merger.merge(
        existing: const [],
        incoming: [
          incoming(id: 'a', sources: [tgRef('1002')]),
          incoming(id: 'b', title: 'Параграф 12 (нагадування)', sources: [tgRef('1014')]),
        ],
        now: now,
      );
      expect(r.inserted, 1);
      expect(r.updated, 0);
      expect(r.changed, hasLength(1));
      expect(r.changed.single.sources, hasLength(2));
    });

    test('confidence keeps the max, description the longer, status the newest', () {
      final r = merger.merge(
        existing: [stored(confidence: 0.8, description: 'коротко')],
        incoming: [
          incoming(
            confidence: 0.5,
            description: 'значно довший опис завдання',
            status: ServerTaskStatus.cancelled,
          ),
        ],
        now: now,
      );
      final t = r.changed.single;
      expect(t.confidence, 0.8);
      expect(t.description, 'значно довший опис завдання');
      expect(t.serverStatus, ServerTaskStatus.cancelled);
    });

    test('tasks that are not touched are not reported as changed', () {
      final r = merger.merge(
        existing: [stored(id: 1), stored(id: 2, subject: 'Фізика', deadline: '2026-09-30', sources: [tgRef('9')])],
        incoming: [incoming()],
        now: now,
      );
      expect(r.changed.map((t) => t.id), [1]);
    });
  });

  group('deadlineSource', () {
    test('explicit date replaces a conflicting timetable date on the same task', () {
      const attachment = SourceRef.website(siteId: 'attachment', pageKey: '9', attachmentId: 9);
      final existing = stored(
        completedAt: earlier, sources: [tgRef('1002'), attachment],
      ).copyWith(deadlineSource: 'timetable');
      final result = merger.merge(existing: [existing], incoming: [
        incoming(title: 'Параграф 12', deadline: '2026-09-22', sources: [tgRef('1002')]),
      ], now: now);
      expect(result.inserted, 0);
      final updated = result.changed.single;
      expect(updated.deadline, '2026-09-22');
      expect(updated.deadlineSource, isNull);
      expect(updated.completedAt, earlier);
      expect(updated.sources, contains(attachment));

      final retry = merger.merge(existing: [updated], incoming: [
        incoming(title: 'Параграф 12', deadlineSource: 'timetable', sources: [tgRef('1002')]),
      ], now: now);
      expect(retry.inserted, 0);
      expect(retry.changed.single.deadline, '2026-09-22');
      expect(retry.changed.single.deadlineSource, isNull);
    });
    test('a fresh insert keeps whatever deadlineSource the incoming task had', () {
      final r = merger.merge(
        existing: const [],
        incoming: [incoming(deadline: '2026-09-21', deadlineSource: 'timetable')],
        now: now,
      );
      expect(r.changed.single.deadline, '2026-09-21');
      expect(r.changed.single.deadlineSource, 'timetable');
    });

    test(
      'when both sides already agree on the date (matched via R1: same subject '
      '+ same deadline), the STORED provenance wins over an incoming "timetable" label',
      () {
        final r = merger.merge(
          existing: [stored(deadline: '2026-09-21')], // deadlineSource null: from the server
          // A different title and a different source than `stored()`'s
          // defaults, on purpose: this match can ONLY happen via R1 (same
          // subject + same deadline), not by sharing evidence or title -
          // confirming R1 itself is what's under test here.
          incoming: [
            incoming(
              title: 'Зовсім інша назва',
              deadline: '2026-09-21',
              deadlineSource: 'timetable',
              sources: [tgRef('9999')],
            ),
          ],
          now: now,
        );
        expect(r.inserted, 0);
        expect(r.updated, 1);
        expect(r.changed.single.deadline, '2026-09-21');
        expect(r.changed.single.deadlineSource, isNull); // not relabelled "timetable"
      },
    );

    test(
      'adopting a previously-missing deadline (matched via R2: shared evidence '
      '+ same title) also adopts its source',
      () {
        final r = merger.merge(
          existing: [stored(deadline: null, title: 'Параграф 12')],
          incoming: [
            incoming(
              title: 'Параграф 12',
              deadline: '2026-09-21',
              deadlineSource: 'timetable',
              sources: [tgRef('1002')], // shared with stored()'s default source
            ),
          ],
          now: now,
        );
        expect(r.inserted, 0);
        expect(r.updated, 1);
        expect(r.changed.single.deadline, '2026-09-21');
        expect(r.changed.single.deadlineSource, 'timetable');
      },
    );

    test('two different non-null deadlines never match in the first place (R1 and R2 both require equality)', () {
      // Documents why the "stored wins" test above has to construct equal
      // dates: TaskMerger's own rules never let two different real deadlines
      // be treated as the same task, so `_mergeInto` picking `w.deadline` over
      // `t.deadline` when they DIFFER is unreachable by design, not just by
      // this test suite's choice of fixtures.
      final r = merger.merge(
        existing: [stored(deadline: '2026-09-21', title: 'Параграф 12')],
        incoming: [
          incoming(title: 'Параграф 12', deadline: '2026-09-25', sources: [tgRef('1002')]),
        ],
        now: now,
      );
      expect(r.inserted, 1);
      expect(r.updated, 0);
    });
  });

  group('Urgency', () {
    final today = DateTime(2026, 9, 20, 23, 59); // late evening: only the date counts

    test('buckets', () {
      expect(Urgency.bucket('2026-09-19', today), DueBucket.overdue);
      expect(Urgency.bucket('2026-09-20', today), DueBucket.today);
      expect(Urgency.bucket('2026-09-21', today), DueBucket.tomorrow);
      expect(Urgency.bucket('2026-09-27', today), DueBucket.thisWeek);
      expect(Urgency.bucket('2026-09-28', today), DueBucket.later);
      expect(Urgency.bucket(null, today), DueBucket.undated);
    });

    test('days left across a month boundary', () {
      expect(Urgency.daysLeft('2026-10-02', DateTime(2026, 9, 30)), 2);
    });

    test('priority uses the PC thresholds', () {
      expect(Urgency.priority('2026-09-19', today), TaskPriority.high); // overdue
      expect(Urgency.priority('2026-09-21', today), TaskPriority.high);
      expect(Urgency.priority('2026-09-22', today), TaskPriority.medium);
      expect(Urgency.priority('2026-09-23', today), TaskPriority.medium);
      expect(Urgency.priority('2026-09-24', today), TaskPriority.low);
      expect(Urgency.priority(null, today), isNull);
    });

    test('sortForDisplay: overdue, today, ..., undated, then completed', () {
      final list = sortForDisplay([
        stored(id: 1, title: 'undated', deadline: null),
        stored(id: 2, title: 'done', deadline: '2026-09-19', completedAt: now),
        stored(id: 3, title: 'later', deadline: '2026-10-30'),
        stored(id: 4, title: 'overdue', deadline: '2026-09-15'),
        stored(id: 5, title: 'today', deadline: '2026-09-20'),
      ], today);
      expect(list.map((t) => t.title), ['overdue', 'today', 'later', 'undated', 'done']);
    });
  });
}
