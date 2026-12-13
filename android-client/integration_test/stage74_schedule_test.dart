import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/attachment_store.dart';
import 'package:homework_planner/data/local/sqlite_academic_store.dart';
import 'package:homework_planner/data/local/sqlite_app_language_store.dart';
import 'package:homework_planner/data/local/sqlite_task_repository.dart';
import 'package:homework_planner/data/local/sqlite_timetable_repository.dart';
import 'package:homework_planner/domain/app_language.dart';
import 'package:homework_planner/domain/schedule_deadline.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/domain/timetable.dart';
import 'package:homework_planner/presentation/app.dart';
import 'package:homework_planner/presentation/academic_schedule_page.dart';
import 'package:homework_planner/presentation/app_controller.dart';
import 'package:homework_planner/services/collection_service.dart';
import 'package:homework_planner/services/telegram_import_service.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqflite/sqflite.dart';

import '../test/support/fakes.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('fresh setup, restart, schedule and subject registry on Android', (
    tester,
  ) async {
    final directory = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('stage744-db'),
    ))!;
    final path = '${directory.path}/planner.db';
    final checkpoint = '${directory.path}/interrupted.db';
    final restartMarker = File(
      '${Directory.systemTemp.path}/stage744-restart.json',
    );
    final shots = Directory('${Directory.systemTemp.path}/stage744-shots');
    await tester.runAsync(() => shots.create(recursive: true));
    final now = DateTime.utc(2026, 12, 7, 7, 5);
    late AppDatabase db;
    late AppController c;
    Future<void> open([String? savedPath]) async {
      await tester.runAsync(() async {
        db = await AppDatabase.open(
          factory: databaseFactory,
          path: savedPath ?? path,
        );
        final h = Harness();
        c = AppController(
          academicStore: SqliteAcademicStore(db.db),
          languageStore: SqliteAppLanguageStore(db.db),
          settingsStore: h.settingsStore,
          taskRepo: SqliteTaskRepository(db.db),
          outboxRepo: h.outbox,
          sync: h.service,
          apiFactory: (_) => h.api,
          sourceRepo: h.sources,
          collectedRepo: h.collected,
          timetableRepo: SqliteTimetableRepository(db.db),
          now: () => now,
          importService: TelegramImportService(
            sources: h.sources,
            collected: h.collected,
            attachmentStore: AttachmentStore.forDatabase(path),
          ),
          collectionService: CollectionService(collected: h.collected),
        );
        await c.init();
        if (c.language == AppLanguage.system) {
          await c.setLanguage(AppLanguage.ukrainian);
        }
      });
    }

    Future<void> ui([ThemeMode theme = ThemeMode.light]) async {
      await tester.pumpWidget(HomeworkApp(controller: c, themeMode: theme));
      await tester.pumpAndSettle();
    }

    Future<void> restart({bool storeCheckpoint = false}) async {
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await tester.runAsync(() async {
        await db.close();
        if (storeCheckpoint) await File(path).copy(checkpoint);
      });
      await open();
      await ui();
    }

    Future<void> tap(Finder finder) async {
      if (finder.hitTestable().evaluate().isEmpty) {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
      }
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> waitFor(bool Function() condition, {String? reason}) async {
      for (var i = 0; !condition() && i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 65));
      }
      expect(condition(), isTrue, reason: reason);
      await tester.pumpAndSettle();
    }

    Future<void> capture(String name) async {
      await tester.pumpAndSettle();
      final bytes = await binding.takeScreenshot(name);
      await tester.runAsync(
        () => File('${shots.path}/$name.png').writeAsBytes(bytes, flush: true),
      );
    }

    Finder key(String id) => find.byKey(ValueKey(id));
    Future<void> input(String id, String value) async {
      await tester.enterText(key(id), value);
      await tester.pumpAndSettle();
    }

    final marker = await tester.runAsync(
      () async => await restartMarker.exists()
          ? await restartMarker.readAsString()
          : null,
    );
    if (marker != null) {
      final files = (jsonDecode(marker) as List).cast<String>();
      await open(files[0]);
      await ui();
      expect(find.text('Крок 2 із 4'), findsOneWidget);
      expect(c.registry.active, hasLength(18));
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await tester.runAsync(db.close);
      await open(files[1]);
      await ui();
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(c.academicPlan.complete, isTrue);
      expect(c.academicPlan.profiles, hasLength(2));
      expect(c.academicPlan.assignedSlotCount, 9);
      expect(c.academicPlan.recurrence(1, 4).alternating, isTrue);
      expect(c.academicPlan.recurrence(1, 4).oddType, LessonType.lecture);
      expect(c.academicPlan.recurrence(1, 4).evenType, LessonType.practical);
      expect(
        c.academicPlan.assigned(1, 4, WeekParity.odd),
        isNot(c.academicPlan.assigned(1, 4, WeekParity.even)),
      );
      expect(c.language, AppLanguage.english);
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await tester.runAsync(() async {
        await db.close();
        await restartMarker.delete();
      });
      return;
    }

    await open();
    await ui();
    if (Platform.isAndroid) await binding.convertFlutterSurfaceToImage();
    await tester.pumpAndSettle();
    expect(find.text('Крок 1 із 4'), findsOneWidget);
    expect(c.registry.active, isEmpty);
    expect(c.tasks, isEmpty);
    await capture('first-launch');
    const subjects = [
      'Комп’ютерні мережі',
      'Бази даних',
      'Мобільне програмування',
      'Англійська мова',
      'Фізична культура',
      'Проєктування ПЗ',
      'Вебтехнології',
      'Алгоритми',
      'Комп’ютерна графіка',
      'Операційні системи',
      'Історія України',
      'Економіка',
      'Математика',
      'Основи кібербезпеки',
      'Електроніка',
      'Інженерна графіка',
      'Охорона праці',
      'Навчальна практика',
    ];
    for (final (i, subject) in subjects.indexed) {
      final field = tester.widget<TextField>(key('new-subject'));
      if (i == 0) {
        await input('new-subject', subject);
        expect(field.controller?.text, subject);
      } else {
        // Android can deliver a delayed empty IME update after saving a cleared
        // field. Drive the remaining synthetic bulk entries after focus is gone.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        field.controller!.text = subject;
        await tester.pumpAndSettle();
      }
      await tap(find.byTooltip('Додати предмет'));
      await waitFor(
        () =>
            c.registry.active.length == i + 1 && field.controller!.text.isEmpty,
        reason: 'Subject number ${i + 1} was not confirmed by the registry',
      );
    }
    await tester.runAsync(() async {
      for (final (name, alias, color) in [
        ('Комп’ютерні мережі', 'КМ', 0xff4768d7),
        ('Бази даних', 'БД', 0xff9065d5),
        ('Мобільне програмування', 'ПМП', 0xff2b9469),
      ]) {
        final item = c.registry.active.firstWhere(
          (subject) => subject.name == name,
        );
        await c.saveSubject(
          id: item.id,
          name: name,
          aliases: [alias],
          color: color,
        );
      }
    });
    FocusManager.instance.primaryFocus?.unfocus();
    await capture('01-onboarding-subjects');
    await tap(key('setup-next'));
    await waitFor(() => c.academicPlan.step == 1);
    await restart(storeCheckpoint: true);
    expect(c.academicPlan.step, 1);
    expect(c.registry.active, hasLength(18));
    await tap(find.text('Назад'));
    await waitFor(() => c.academicPlan.step == 0);
    await tap(key('setup-next'));
    await waitFor(() => c.academicPlan.step == 1);

    Future<void> makeProfile(
      String name,
      String start,
      int slots,
      int lesson,
      int pause,
      String screenshot, {
      String? before,
    }) async {
      await tap(find.text('Додати розклад дзвінків'));
      await input('profile-name', name);
      await input('first-start', start);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tap(key('bell-slots'));
      await tap(find.text('$slots').last);
      if (before != null) await capture(before);
      await tap(find.text('Задати тривалість усім'));
      await input('bulk-lesson', '$lesson');
      await input('bulk-break', '$pause');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tap(find.text('Застосувати'));
      if (before != null) {
        final pause = key('interval-row-3');
        await tap(
          find.descendant(
            of: pause,
            matching: find.byTooltip('Час завершення'),
          ),
        );
        final editor = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        );
        await tester.enterText(editor, '10:55');
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        await tap(find.text('Застосувати'));
        expect(find.text('10:55–11:55'), findsOneWidget);
      }
      expect(find.text(start), findsWidgets);
      await capture(screenshot);
      await tap(find.text('Зберегти'));
      await waitFor(() => c.academicPlan.profiles.any((p) => p.name == name));
    }

    await makeProfile(
      'Звичайний',
      '08:30',
      8,
      60,
      10,
      'bell-editor',
      before: '02-bell-editor',
    );
    await makeProfile('Скорочений', '08:30', 4, 40, 5, '04-shortened-profile');
    expect(c.academicPlan.profiles.first.slots, 8);
    await tap(key('setup-next'));
    await waitFor(() => c.academicPlan.step == 2);

    final weekScroll = find
        .descendant(
          of: find.byType(AcademicWeekEditor),
          matching: find.byType(Scrollable),
        )
        .first;
    Future<void> editSlot(int slot) async {
      final row = key('edit-slot-$slot');
      if (row.evaluate().isEmpty) {
        await tester.scrollUntilVisible(row, 130, scrollable: weekScroll);
      }
      await tap(row);
    }

    Future<void> selectEditDay(int day) async {
      final picker = key('schedule-day-$day');
      if (picker.evaluate().isEmpty) {
        await tester.scrollUntilVisible(picker, -130, scrollable: weekScroll);
      }
      await tap(picker);
    }

    const firstSlots = [1, 3, 4, 5, 8, 8];
    for (var day = 1; day <= 6; day++) {
      final slot = firstSlots[day - 1];
      await selectEditDay(day);
      await editSlot(slot);
      await tap(key('slot-subject-primary'));
      final search = find.widgetWithText(TextField, 'Пошук предметів');
      await tester.enterText(search, day == 2 ? 'БД' : subjects[day - 1]);
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      if (day == 2) await capture('06-subject-picker');
      await tap(find.text(subjects[day - 1]).last);
      await tap(key('save-slot'));
      await waitFor(() => c.academicPlan.assigned(day, slot, null) != null);
      if (slot > 1) expect(c.academicPlan.assigned(day, 1, null), isNull);
    }
    await selectEditDay(1);
    for (final (slot, name) in [
      (2, 'Бази даних'),
      (4, 'Мобільне програмування'),
      (6, 'Англійська мова'),
    ]) {
      await editSlot(slot);
      await tap(key('slot-subject-primary'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Пошук предметів'),
        name,
      );
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tap(find.text(name).last);
      await tap(key('save-slot'));
      await waitFor(() => c.academicPlan.assigned(1, slot, null) != null);
    }
    await capture('05-week-editor');

    await editSlot(4);
    await tap(key('slot-type-primary'));
    await tap(find.text('Лекція').last);
    await tap(key('slot-alternate'));
    await tap(key('slot-subject-even'));
    final search = find.widgetWithText(TextField, 'Пошук предметів');
    await tester.enterText(search, 'БД');
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tap(find.text('Бази даних').last);
    await tap(key('slot-type-even'));
    await tap(find.text('Практична').last);
    await capture('lesson-types');
    await tap(key('save-slot'));
    await waitFor(() => c.academicPlan.hasAlternating);
    expect(find.text('Початок відліку академічних тижнів'), findsOneWidget);
    await tap(find.widgetWithText(FilledButton, 'Зберегти'));
    await waitFor(() => c.timetableAnchor != null);
    await capture('unified-timetable');
    await tap(key('setup-next'));
    await waitFor(() => c.academicPlan.step == 3);
    await tap(key('setup-next'));
    await waitFor(() => c.academicPlan.complete);
    await restart();
    expect(c.academicPlan.complete, isTrue);
    expect(c.academicPlan.hasAlternating, isTrue);
    expect(c.timetableAnchor?.parity, WeekParity.odd);
    expect(c.academicPlan.assignedSlotCount, 9);

    final subject = c.registry.active.firstWhere(
      (s) => s.name == subjects.first,
    );
    await tester.runAsync(() async {
      await c.taskRepo.save([
        StoredTask(
          id: null,
          serverTaskId: 'demo-only',
          title: 'Підготувати схему мережі',
          subjectId: subject.id,
          subject: subject.name,
          confidence: 1,
          sources: const [],
          firstSeenAt: now,
          lastSeenAt: now,
          personalStatus: TaskPersonalStatus.needsPreparation,
        ),
      ]);
      await c.reload();
    });
    await tap(find.widgetWithText(NavigationDestination, 'Розклад'));
    expect(find.textContaining('Поточна пара'), findsOneWidget);
    expect(key('current-class-progress'), findsOneWidget);
    expect(key('next-class-countdown'), findsOneWidget);
    expect(find.text('Вікно · 85 хв'), findsOneWidget);
    expect(key('daily-lesson-3'), findsNothing);
    expect(find.text('Мобільне програмування · Лекція'), findsOneWidget);
    await capture('daily-timetable');
    await tap(key('schedule-day-2'));
    expect(key('daily-lesson-1'), findsNothing);
    expect(key('daily-lesson-3'), findsOneWidget);
    expect(find.text('Початок занять · 10:55'), findsOneWidget);
    expect(key('current-class-progress'), findsNothing);
    expect(key('next-class-countdown'), findsNothing);
    await tap(key('schedule-day-1'));
    await tap(find.byTooltip('Наступний тиждень'));
    expect(find.text('Парний тиждень'), findsOneWidget);
    final changedSlot = find.descendant(
      of: key('daily-lesson-4'),
      matching: find.text('Бази даних · Практична'),
    );
    expect(changedSlot, findsOneWidget);
    await tap(find.byTooltip('Попередній тиждень'));
    await ui(ThemeMode.dark);
    await capture('09-schedule-dark');

    await tap(key('daily-lesson-1'));
    expect(find.text('Підготувати схему мережі'), findsOneWidget);
    await tap(key('homework-subject-filter'));
    expect(find.text('0'), findsWidgets);
    await capture('10-homework-subjects');
    await tester.runAsync(() => c.setLanguage(AppLanguage.english));
    await tester.pumpAndSettle();
    expect(find.text('Select subjects'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
    await tester.runAsync(() async {
      await db.close();
      await restartMarker.writeAsString(
        jsonEncode([checkpoint, path]),
        flush: true,
      );
    });
  }, timeout: const Timeout(Duration(minutes: 7)));
}
