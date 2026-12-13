import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/sqlite_academic_store.dart';
import 'package:homework_planner/data/local/sqlite_task_repository.dart';
import 'package:homework_planner/data/remote/result_validator.dart';
import 'package:homework_planner/domain/academic_plan.dart';
import 'package:homework_planner/domain/schedule_deadline.dart';
import 'package:homework_planner/domain/batch_planner.dart';
import 'package:homework_planner/domain/college.dart';
import 'package:homework_planner/domain/collected_item.dart';
import 'package:homework_planner/domain/deterministic_homework.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/presentation/homework_dashboard.dart';
import 'package:homework_planner/presentation/homework_subjects.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  final now = DateTime.utc(2026, 12, 7, 7);

  test('v13 migration preserves the timetable and typed dates recalculate after restart', () async {
    final folder = await Directory.systemTemp.createTemp('typed-schedule-');
    addTearDown(() => folder.delete(recursive: true));
    final path = '${folder.path}/app.db';
    var app = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
    final subject = await SqliteAcademicStore(app.db)
        .saveSubject(name: 'Бази даних');
    const bells = BellProfile(1, 'Звичайний', 610, [60]);
    await app.db.insert('kv', {
      'key': 'academic_plan',
      'value': jsonEncode({
        'weekFormat': 2,
        'step': 4,
        'normal': 1,
        'adopted': true,
        'profiles': [bells.toJson()],
        'week': {'every:1:1': subject, 'every:2:1': subject},
      }),
    });
    await SqliteTaskRepository(app.db).save([
      for (final (key, source) in [
        ('inferred', 'timetable'),
        ('explicit', 'website'),
        ('manual', 'manual'),
      ])
        StoredTask(
          id: null,
          serverTaskId: key,
          subjectId: subject,
          title: 'Здати звіт до наступної пари',
          deadline: '2026-12-07',
          deadlineSource: source,
          scheduleReference: now.millisecondsSinceEpoch,
          confidence: 1,
          sources: const [],
          firstSeenAt: now,
          lastSeenAt: now,
        ),
    ]);
    await app.db.execute('ALTER TABLE tasks DROP COLUMN schedule_intent');
    await app.db.execute('PRAGMA user_version = 13');
    await app.close();

    app = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
    var store = SqliteAcademicStore(app.db);
    final migrated = await store.loadPlan();
    expect(migrated.recurrence(1, 1), weeklyLesson(subject));
    expect((await SqliteTaskRepository(app.db).all()).length, 3);
    await store.savePlan(
      migrated.setRecurrence(1, 1, weeklyLesson(subject, LessonType.lecture)),
      timezone: 'Europe/Kyiv',
    );
    await app.close();

    app = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
    addTearDown(app.close);
    store = SqliteAcademicStore(app.db);
    final restored = await store.loadPlan();
    expect(restored.recurrence(1, 1).oddType, LessonType.lecture);
    final tasks = {
      for (final task in await SqliteTaskRepository(app.db).all())
        task.serverTaskId: task,
    };
    expect(tasks['inferred']?.deadline, '2026-12-08');
    expect(
      tasks['inferred']?.scheduleIntent,
      ScheduleDeadlineIntent.submission,
    );
    expect(tasks['explicit']?.deadline, '2026-12-07');
    expect(tasks['manual']?.deadline, '2026-12-07');
    expect(await app.db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test(
    'subject conflicts are atomic, identities and setup persist after reopen',
    () async {
      final folder = await Directory.systemTemp.createTemp('academic_test');
      addTearDown(() => folder.delete(recursive: true));
      final path = '${folder.path}/app.db';
      var db = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
      var academic = SqliteAcademicStore(db.db);
      expect((await academic.loadPlan()).complete, isFalse);
      final id = await academic.saveSubject(
        name: 'Комп’ютерні мережі',
        aliases: ['КМ', 'Мережі'],
      );
      await expectLater(
        academic.saveSubject(name: "комп'ютерні   мережі"),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(
        academic.saveSubject(name: 'Бази даних', aliases: ['км']),
        throwsA(isA<DatabaseException>()),
      );
      final sport = await academic.saveSubject(name: 'Фізична культура');
      await academic.savePlan(const AcademicPlan(step: 2));
      final repo = SqliteTaskRepository(db.db);
      await repo.save([
        StoredTask(
          id: null,
          serverTaskId: 'demo',
          title: 'Lab',
          subject: 'Мережі',
          subjectId: id,
          confidence: 1,
          sources: const [],
          firstSeenAt: now,
          lastSeenAt: now,
          personalStatus: TaskPersonalStatus.submitted,
        ),
      ]);
      final task = (await repo.all()).single;
      await academic.mapTask(task.id!, id, source: 'college:/ebook/10');
      await academic.saveSubject(
        id: id,
        name: 'Мережеві технології',
        aliases: ['КМ'],
        archived: true,
      );
      await db.close();
      db = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
      addTearDown(db.close);
      academic = SqliteAcademicStore(db.db);
      final registry = await academic.registry();
      expect((await academic.loadPlan()).step, 2);
      expect(registry.byId[id]?.name, 'Мережеві технології');
      expect(registry.match('КМ'), isNull);
      expect(
        registry
            .match(null, sources: ['college:/ebook/10'], historical: true)
            ?.id,
        id,
      );
      final persisted = (await SqliteTaskRepository(db.db).all()).single;
      expect(persisted.subject, 'Мережі');
      expect(persisted.personalStatus, TaskPersonalStatus.submitted);
      final entries = [HomeworkEntry(persisted, now)];
      final index = HomeworkSubjects(entries, registry: registry);
      expect(
        index.options(entries).map((option) => (option.id, option.count)),
        containsAll([('subject_$id', 1), ('subject_$sport', 0)]),
      );
      expect(
        index.matches(entries.single, {'subject_$id', 'subject_$sport'}),
        isTrue,
      );
      expect(await db.db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    },
  );

  test(
    'only evidence-backed schedule deadlines change when a lesson moves',
    () async {
      final app = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: inMemoryDatabasePath,
      );
      addTearDown(app.close);
      final academic = SqliteAcademicStore(app.db);
      final id = await academic.saveSubject(name: 'Networks');
      final spare = await academic.saveSubject(name: 'Spare');
      expect(await academic.removeUnusedSubject(spare), isTrue);
      final repo = SqliteTaskRepository(app.db);
      await repo.save([
        for (final (key, provenance) in [
          ('derived', 'timetable'),
          ('explicit', 'website'),
          ('manual', 'manual'),
        ])
          StoredTask(
            id: null,
            serverTaskId: key,
            title: 'Lab',
            subjectId: id,
            deadline: '2026-12-07',
            deadlineSource: provenance,
            scheduleReference: now.millisecondsSinceEpoch,
            scheduleIntent: ScheduleDeadlineIntent.preparation,
            confidence: 1,
            sources: const [],
            firstSeenAt: now,
            lastSeenAt: now,
          ),
      ]);
      expect(await academic.removeUnusedSubject(id), isFalse);
      final plan =
          const AcademicPlan(
                profiles: [
                  BellProfile(1, 'Default', 510, [60]),
                ],
                normal: 1,
              )
              .setSlot(1, 1, id)
              .setSlot(2, 1, id)
              .copyWith(exceptions: {'2026-12-07:1': null});
      await academic.savePlan(plan, timezone: 'Europe/Kyiv');
      final records = {
        for (final task in await repo.all()) task.serverTaskId: task.deadline,
      };
      expect(records, {
        'derived': '2026-12-08',
        'explicit': '2026-12-07',
        'manual': '2026-12-07',
      });
      final tasks = {
        for (final task in await repo.all()) task.serverTaskId: task,
      };
      final alternate = await academic.saveSubject(name: 'Other');
      await academic.savePlan(
        plan.setSlot(3, 1, alternate),
        timezone: 'Europe/Kyiv',
      );
      for (final key in tasks.keys) {
        await academic.mapTask(
          tasks[key]!.id!,
          alternate,
          timezone: 'Europe/Kyiv',
        );
      }
      var adjusted = {
        for (final task in await repo.all()) task.serverTaskId: task,
      };
      expect(adjusted['derived']?.deadline, '2026-12-09');
      expect(adjusted['manual']?.deadline, '2026-12-07');
      expect(adjusted['explicit']?.deadline, '2026-12-07');
      await academic.mapTask(
        tasks['derived']!.id!,
        null,
        timezone: 'Europe/Kyiv',
      );
      adjusted = {for (final task in await repo.all()) task.serverTaskId: task};
      expect(adjusted['derived']?.deadline, isNull);
      expect(adjusted['derived']?.subjectManual, isTrue);
    },
  );

  test('allowlist is transmitted only for college pages, and invalid IDs become unresolved', () {
    const planner = BatchPlanner();
    final page = WebPageItem(
      siteId: collegeOrigin.host,
      pageKey: 'example',
      content: 'Fixture only',
      fetchedAt: now,
    );
    final batch = planner
        .plan(
          telegram: [],
          pages: [page],
          subjectHints: [],
          approvedSubjects: [const AcademicSubject(1, 'Networks').toWire()],
          timezone: 'Europe/Kyiv',
          now: now,
        )
        .single;
    expect(batch.request['subjects'], isList);
    List<ExtractedTask> parse(Object? id) => const ResultValidator().validate(
      {
        'job_id': 'mock',
        'status': 'completed',
        'protocol_version': '1.0.0',
        'tasks': [
          {
            'task_id': 'one',
            'subject': 'Invented',
            'subject_id': id,
            'title': 'Lab',
            'confidence': 1,
            'sources': [
              {'source_type': 'website', 'website_id': 'w1'},
            ],
          },
        ],
      },
      expectedJobId: 'mock',
      aliases: batch.aliases,
      approvedSubjectIds: {'subject_1'},
    );
    expect(parse('subject_1').single.subjectId, 1);
    for (final input in ['subject_12', 1, null]) {
      expect(parse(input).single.subjectId, isNull);
      expect(parse(input).single.subject, isNull);
    }
    final combined = planner.plan(
      telegram: [
        TelegramItem(
          chatId: 'local',
          messageId: '1',
          text: 'Fixture',
          timestamp: now,
        ),
      ],
      pages: [page],
      subjectHints: [],
      approvedSubjects: [const AcademicSubject(1, 'Networks').toWire()],
      timezone: 'Europe/Kyiv',
      now: now,
    );
    expect(
      combined.any(
        (job) =>
            job.request.containsKey('subjects') && job.aliases.chats.isNotEmpty,
      ),
      isFalse,
    );
  });

  test('registry-only Telegram classification uses aliases and leaves conflicting mentions unclear', () {
    final result = const DeterministicHomework().extract(
      [
        HomeworkMessage(
          id: 1,
          text: 'КМ. Підготуйте лабораторну роботу №2 до завтра.',
          sentAt: now,
        ),
        HomeworkMessage(
          id: 2,
          text: 'КМ і БД. Здати практичну роботу №4 до завтра.',
          sentAt: now.add(const Duration(minutes: 5)),
        ),
      ],
      aliases: const {'КМ': 'Комп’ютерні мережі', 'БД': 'Бази даних'},
      registryOnly: true,
    );
    expect(result.first.subject, 'Комп’ютерні мережі');
    expect(result.last.subject, isNull);
    expect(result.last.uncertainty, contains('Multiple subjects mentioned'));
  });
}
