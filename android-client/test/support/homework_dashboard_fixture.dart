import 'package:homework_planner/data/local/attachment_store.dart';
import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/data/local/sqlite_academic_store.dart';
import 'package:homework_planner/domain/app_language.dart';
import 'package:homework_planner/domain/date_utils.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/domain/timetable.dart';
import 'package:homework_planner/presentation/app_controller.dart';
import 'package:homework_planner/services/collection_service.dart';
import 'package:homework_planner/services/telegram_import_service.dart';

import 'fakes.dart';

final homeworkDemoDate = DateTime(2026, 12, 11, 12);

List<StoredTask> homeworkDemoTasks(DateTime today) {
  StoredTask task(
    int id,
    String title,
    String subject,
    int? days, {
    TaskPersonalStatus status = TaskPersonalStatus.needsPreparation,
    TaskRecordType type = TaskRecordType.assignment,
    bool done = false,
    String? description,
    List<SourceRef> sources = const [],
  }) => StoredTask(
    id: null,
    serverTaskId: 'dashboard-demo-$id',
    title: title,
    subject: subject,
    deadline: days == null
        ? null
        : formatIsoDate(DateTime(today.year, today.month, today.day + days)),
    personalStatus: status,
    recordType: type,
    description: description,
    serverStatus: ServerTaskStatus.open,
    confidence: 1,
    sources: sources,
    firstSeenAt: today,
    lastSeenAt: today.add(Duration(minutes: id)),
    completedAt: done ? today : null,
  );

  return [
    task(
      1,
      'Схема семирівневої моделі OSI',
      'Комп’ютерні мережі',
      -2,
      description: 'Додати приклад протоколу для кожного рівня.',
      sources: const [SourceRef.telegram(chatId: 'demo-chat', messageId: '1')],
    ),
    task(
      2,
      'Лабораторна робота № 4',
      'Мобільне програмування',
      0,
      status: TaskPersonalStatus.readyToSubmit,
      sources: const [SourceRef.website(siteId: 'demo', pageKey: 'lab-4')],
    ),
    task(3, 'Анотація до курсового проєкту', 'Англійська мова', 0),
    task(
      4,
      'Модульний контроль',
      'Бази даних',
      1,
      type: TaskRecordType.academicEvent,
      status: TaskPersonalStatus.unknown,
    ),
    task(
      5,
      'Перевірити умови допуску',
      'Курсова робота',
      -5,
      status: TaskPersonalStatus.unknown,
    ),
    task(6, 'Презентація до захисту', 'Курсова робота', 8),
    task(7, 'Діаграма варіантів використання', 'Проєктування ПЗ', null),
    task(
      8,
      'Практична робота № 2',
      'Бази даних',
      -3,
      status: TaskPersonalStatus.submitted,
    ),
    task(
      9,
      'Налаштування інструментів',
      'Мобільне програмування',
      -7,
      done: true,
    ),
    task(
      10,
      'Звіт з практики',
      'Практика',
      10,
      status: TaskPersonalStatus.readyToSubmit,
    ),
    task(
      11,
      'Консультація перед захистом',
      'Курсова робота',
      6,
      status: TaskPersonalStatus.unknown,
      type: TaskRecordType.academicEvent,
    ),
    task(
      12,
      'Порівняти підходи до тестування',
      'Проєктування ПЗ',
      null,
      status: TaskPersonalStatus.unknown,
    ),
    task(
      13,
      'Контрольна робота',
      'Комп’ютерні мережі',
      -12,
      status: TaskPersonalStatus.unknown,
      type: TaskRecordType.academicEvent,
    ),
  ];
}

Future<AppController> homeworkDemoController(
  Iterable<StoredTask> tasks, {
  DateTime? today,
  AppLanguageStore? languageStore,
  SqliteAcademicStore? academicStore,
}) async {
  final timetable = InMemoryTimetableRepository();
  await timetable.save(
    const TimetableSlot(
      weekday: 5,
      startMinutes: 600,
      subject: 'Мобільне програмування',
    ),
  );
  final h = Harness(timetable: timetable)..clock = today ?? homeworkDemoDate;
  await h.tasks.save(tasks.toList());
  final controller = AppController(
    settingsStore: h.settingsStore,
    languageStore: languageStore,
    academicStore: academicStore,
    taskRepo: h.tasks,
    outboxRepo: h.outbox,
    sync: h.service,
    apiFactory: (_) => h.api,
    sourceRepo: h.sources,
    collectedRepo: h.collected,
    timetableRepo: timetable,
    now: () => h.clock,
    importService: TelegramImportService(
      sources: h.sources,
      collected: h.collected,
      attachmentStore: AttachmentStore.forDatabase(
        'unused-dashboard-fixture.db',
      ),
    ),
    collectionService: CollectionService(collected: h.collected),
  );
  await controller.init();
  return controller;
}
