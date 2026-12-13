import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/sqlite_source_repository.dart';
import 'package:homework_planner/data/local/sqlite_collected_repository.dart';
import 'package:homework_planner/data/local/sqlite_task_repository.dart';
import 'package:homework_planner/data/local/sqlite_telegram_inbox.dart';
import 'package:homework_planner/domain/deterministic_homework.dart';
import 'package:homework_planner/domain/telegram_inbox.dart';
import 'package:homework_planner/domain/timetable.dart';
import 'package:homework_planner/services/telegram_detection.dart';
import 'package:homework_planner/services/telegram_model.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _now = DateTime.utc(2026, 11, 10, 15);
const _slot = TimetableSlot(
  weekday: 4,
  startMinutes: 600,
  subject: 'Програмування',
);

void main() {
  late Directory directory;
  late AppDatabase database;
  late SqliteTelegramInbox inbox;
  late SqliteTaskRepository tasks;
  late TelegramDetection detection;
  late int source;

  test('optional and historical work stay out of review while separate subject clauses keep their dates', () {
    final messages = [
      HomeworkMessage(
        id: 1,
        sentAt: _now,
        text: 'За бажанням: виконайте вправу 23.',
      ),
      HomeworkMessage(
        id: 2,
        sentAt: _now,
        text: 'Фізика: лабораторна 3 була минулого тижня.',
      ),
      HomeworkMessage(
        id: 3,
        sentAt: _now,
        text: 'По алгебре решить упражнения 8–9; по информатике написать программу до 23 ноября.',
      ),
    ];
    final found = const DeterministicHomework().extract(messages);
    expect(found.map((item) => item.root), [3, 3]);
    expect(found.map((item) => (item.subject, item.deadline)), [
      ('Алгебра', null),
      ('Інформатика', '2026-11-23'),
    ]);
    expect(
      found.every((item) => item.confidence == HomeworkConfidence.medium),
      isTrue,
    );
  });

  setUp(() async {
    sqfliteFfiInit();
    directory = await Directory.systemTemp.createTemp('hp_detection_test_');
    database = await AppDatabase.open(
      factory: databaseFactoryFfi,
      path: '${directory.path}/test.db',
    );
    final sources = SqliteSourceRepository(database.db);
    inbox = SqliteTelegramInbox(database.db, sources);
    tasks = SqliteTaskRepository(database.db);
    detection = TelegramDetection(database.db, now: () => _now);
    await inbox.select(1, 15, 'Fictional group', true);
    source = (await inbox.monitors(1)).single.sourceId;
  });

  tearDown(() async {
    detection.dispose();
    await database.close();
    await directory.delete(recursive: true);
  });

  test('explicit Desktop imports recognize older messages locally without entering the live inbox', () async {
    final sources = SqliteSourceRepository(database.db);
    final archived = _now.subtract(const Duration(days: 20));
    final result = await sources.upsert(type: 'telegram', externalId: 'desktop-archive',
      displayName: 'Fictional Desktop export', now: _now);
    await sources.setEnabled(result.source.id!, true);
    await SqliteCollectedRepository(database.db).upsertMessage(sourceId: result.source.id!,
      messageId: '480', sentAt: archived, now: _now, text: 'Бази даних: виконайте практичну роботу 4 до 15.11.');
    await detection.registerImported({'desktop-archive'}, archived);
    await detection.refresh(TelegramDetection.importAccount, timezone: 'Europe/Kyiv', timetable: const []);
    expect(await detection.list(TelegramDetection.importAccount), hasLength(1));
    expect(await detection.list(1), isEmpty);
    expect(await inbox.messages(account: 1, includeImports: false), isEmpty);
    expect(await inbox.messages(), hasLength(1));
  });

  NativeTelegramMessage message(
    int id,
    String text, {
    int? reply,
    int? at,
    int edited = 0,
    bool file = false,
  }) => NativeTelegramMessage(
    id: id,
    sent: _now.millisecondsSinceEpoch ~/ 1000 + (at ?? id),
    edited: edited,
    text: text,
    replyTo: reply,
    attachment: file
        ? const NativeTelegramFile(
            9,
            'synthetic-pdf',
            'practical4.pdf',
            'application/pdf',
            4,
          )
        : null,
  );

  Future<bool> refresh([int account = 1]) =>
      detection.refresh(account, timezone: 'Europe/Kyiv', timetable: [_slot]);

  test('keeps an unconfirmed model recheck separate and processes the next message', () async {
    const actual = 'Виконайте практичну роботу №4.';
    var rechecks = 0;
    detection.dispose();
    detection = TelegramDetection(
      database.db,
      now: () => _now,
      model: TelegramModel((input) async {
        if (input.containsKey('recheck_titles')) {
          rechecks++;
          return {'proposals': []};
        }
        final focus = input['focus'];
        return {
          'proposals': [
            {
              'root': focus,
              'title': focus == 1 ? 'Вигадана вправа' : 'Практична робота №4',
              'quote': actual,
              'evidence': [],
            },
          ],
        };
      }),
    );
    await detection.setModelEnabled(true);
    await detection.setSource(1, source, enabled: true);
    await inbox.put(source, message(1, 'Дякую за пояснення.'));
    await inbox.put(source, message(2, actual));
    await refresh();

    expect(rechecks, 1);
    expect(await detection.pendingModelCount(1), 0);
    expect((await detection.modelStatistics(1)).completed, 2);
    expect((await detection.list(1)).single.candidate.title, 'Практична робота №4');
    expect(await detection.recheckFailures(1), [
      (title: 'Вигадана вправа', unavailable: false),
    ]);
    expect(await tasks.all(), isEmpty);
  });

  test('review mode follows a numbered practical, adjacent filename and an explicit correction', () async {
    await detection.setMode(DetectionMode.review);
    await detection.setSource(1, source, enabled: true);
    await inbox.put(source, message(1, 'На програмування практична №4'));
    await inbox.put(
      source,
      message(2, 'Ось файл', file: true),
      storageKey: 'synthetic/worksheet.pdf',
    );
    await inbox.put(source, message(3, 'Здати до наступної пари'));
    await inbox.put(source, message(4, "Ні, викладач переніс на п’ятницю"));
    expect(await refresh(), isFalse);
    expect(detection.error, isNull);
    final entry = (await detection.list(1)).single;
    expect(entry.state, 'pending');
    expect(entry.candidate.subject, 'Програмування');
    expect(entry.candidate.deadline, '2026-11-13');
    expect(entry.candidate.evidence.keys, [1, 2, 3, 4]);
    expect(entry.candidate.attachments, hasLength(1));
    expect(entry.candidate.rules, contains('filename-work-type-and-number'));
    expect(
      await detection.decide(
        1,
        entry,
        'accepted',
        title: 'Reviewed title',
        subject: 'Програмування',
        deadline: entry.candidate.deadline,
      ),
      isTrue,
    );
    expect(await refresh(), isFalse);
    final task = (await tasks.all()).single;
    expect(task.title, 'Reviewed title');
    expect(
      task.sources
          .where((source) => source.storageKey != null)
          .single
          .storageKey,
      'synthetic/worksheet.pdf',
    );
  });

  test('auto mode respects per-source opt-in, account, and seven-day collection window', () async {
    await detection.setMode(DetectionMode.automatic);
    await inbox.put(
      source,
      message(1, 'ДЗ з алгебри: виконайте вправу 4 до завтра.'),
    );
    await inbox.put(
      source,
      message(2, 'ДЗ з алгебри: виконайте вправу 5 до завтра.', at: -86400 * 8),
    );
    expect(await refresh(), isFalse);
    expect(await tasks.all(), isEmpty);
    await detection.setSource(1, source, enabled: true, includeRecent: true);
    expect(await refresh(2), isFalse);
    expect(await refresh(), isTrue);
    expect(await refresh(), isFalse);
    expect((await tasks.all()).single.deadline, '2026-11-11');
    expect((await detection.list(1)).single.state, 'accepted');
  });

  test('queued edit survives service restart and correction preserves a completed task', () async {
    await detection.setMode(DetectionMode.automatic);
    await detection.setSource(1, source, enabled: true);
    await inbox.put(
      source,
      message(10, 'ДЗ з алгебри: виконайте вправу 4 до завтра.'),
    );
    await refresh();
    final original = (await tasks.all()).single;
    await tasks.setCompleted(original.id!, _now);
    await inbox.put(
      source,
      message(10, 'ДЗ з алгебри: виконайте вправу 4 до п’ятниці.', edited: 10),
    );
    detection.dispose();
    detection = TelegramDetection(database.db, now: () => _now);
    expect(await refresh(), isFalse);
    final revision = (await detection.list(1)).single;
    expect(revision.state, 'revised');
    expect(revision.candidate.deadline, '2026-11-13');
    expect(await detection.decide(1, revision, 'accepted'), isTrue);
    expect((await tasks.all()).single.deadline, '2026-11-11');
    await inbox.put(
      source,
      message(10, 'ДЗ з алгебри: виконайте вправу 4 до суботи.', edited: 11),
    );
    await refresh();
    final confirmed = (await detection.list(1)).single;
    expect(
      await detection.decide(
        1,
        confirmed,
        'accepted',
        applyExplicitDeadline: true,
      ),
      isTrue,
    );
    final corrected = (await tasks.all()).single;
    expect(corrected.id, original.id);
    expect(corrected.deadline, '2026-11-14');
    expect(corrected.deadlineSource, 'manual');
    expect(corrected.isDone, isTrue);
    await inbox.remove(source, 10);
    await refresh();
    expect((await detection.list(1)).single.state, 'withdrawn');
    expect((await tasks.all()).single.isDone, isTrue);
  });

  test(
    'same message has distinct stable assignments for explicit subject clauses',
    () async {
      await detection.setMode(DetectionMode.review);
      await detection.setSource(1, source, enabled: true);
      await inbox.put(
        source,
        message(1, 'Математика: №4, 5. Програмування: практична 2.'),
      );
      await refresh();
      final entries = await detection.list(1);
      expect(
        entries.map((e) => e.candidate.subject),
        unorderedEquals(['Математика', 'Програмування']),
      );
      for (final entry in entries) {
        expect(
          await detection.decide(
            1,
            entry,
            'accepted',
            title: entry.candidate.title,
            subject: entry.candidate.subject,
          ),
          isTrue,
        );
      }
      expect(await tasks.all(), hasLength(2));
      expect(await refresh(), isFalse);
    },
  );

  test('rejects a fabricated attachment reference in deterministic JSON', () {
    final root = HomeworkMessage(
      id: 1,
      sentAt: _now,
      text: 'Алгебра: виконати вправу 4.',
    );
    final candidate = const DeterministicHomework().extract([root]).single;
    expect(
      () => HomeworkCandidate.fromJson(
        {
          ...candidate.toJson(),
          'attachments': [444],
        },
        input: {1: root},
      ),
      throwsFormatException,
    );
  });

  test('late file download adds evidence to accepted task without creating another task', () async {
    await detection.setMode(DetectionMode.automatic);
    await detection.setSource(1, source, enabled: true);
    final original = message(
      1,
      'Програмування: здати практичну роботу №4 до завтра.',
      file: true,
    );
    await inbox.put(source, original);
    await refresh();
    expect(
      (await tasks.all()).single.sources.where((s) => s.attachmentId != null),
      isEmpty,
    );
    await inbox.put(source, original, storageKey: 'test/practical4.pdf');
    await refresh();
    expect(detection.error, isNull);
    expect(
      (await tasks.all()).single.sources.where((s) => s.attachmentId != null),
      hasLength(1),
    );
  });
}
