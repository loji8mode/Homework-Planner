import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/sqlite_academic_store.dart';
import 'package:homework_planner/domain/app_language.dart';
import 'package:homework_planner/domain/academic_plan.dart';
import 'package:homework_planner/presentation/app.dart';
import 'package:homework_planner/presentation/academic_editors.dart';
import 'package:homework_planner/presentation/academic_schedule_page.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/homework_dashboard_fixture.dart';

void main() {
  sqfliteFfiInit();
  testWidgets('subject entry survives the keyboard resize and plus saves it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(384, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    final (database, controller) = (await tester.runAsync(() async {
      final app = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: inMemoryDatabasePath,
      );
      final c = await homeworkDemoController(
        const [],
        academicStore: SqliteAcademicStore(app.db),
      );
      await c.setLanguage(AppLanguage.ukrainian);
      return (app, c);
    }))!;
    addTearDown(database.close);
    addTearDown(controller.dispose);

    await tester.pumpWidget(HomeworkApp(controller: controller));
    await tester.pumpAndSettle();
    final name = find.byKey(const ValueKey('new-subject'));
    final editable = find.descendant(
      of: name,
      matching: find.byType(EditableText),
    );
    final focus = tester.widget<EditableText>(editable).focusNode;
    final add = find.byTooltip('Додати предмет');
    await tester.tap(name);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);

    tester.view.viewInsets = const FakeViewPadding(bottom: 365);
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editable).focusNode, same(focus));
    expect(focus.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();

    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    expect(controller.registry.active, isEmpty);
    tester.view.viewInsets = const FakeViewPadding(bottom: 365);
    await tester.pumpAndSettle();
    await tester.enterText(name, 'Комп’ютерні мережі');
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(add);
      for (var i = 0; i < 100 && controller.registry.active.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(controller.registry.active.single.name, 'Комп’ютерні мережі');
    expect(find.text('Комп’ютерні мережі'), findsOneWidget);
    expect(tester.widget<EditableText>(editable).controller.text, isEmpty);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('setup-next')))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('fresh academic setup and bell editor at 320px with 200% font', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 850);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final (database, store, controller) = (await tester.runAsync(() async {
      final app = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: inMemoryDatabasePath,
      );
      final store = SqliteAcademicStore(app.db);
      final c = await homeworkDemoController(const [], academicStore: store);
      await c.setLanguage(AppLanguage.ukrainian);
      return (app, store, c);
    }))!;
    addTearDown(database.close);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      HomeworkApp(controller: controller, themeMode: ThemeMode.dark),
    );
    await tester.pumpAndSettle();
    expect(find.text('Крок 1 із 4'), findsOneWidget);
    final next = find.byKey(const ValueKey('setup-next'));
    expect(tester.widget<FilledButton>(next).onPressed, isNull);
    expect(tester.takeException(), isNull);

    await tester.runAsync(() async {
      await controller.saveSubject(name: 'Комп’ютерні мережі', aliases: ['КМ']);
      await store.savePlan(controller.academicPlan.copyWith(step: 1));
      await controller.init();
      await controller.setLanguage(AppLanguage.ukrainian);
    });
    await tester.pumpAndSettle();
    expect(find.text('Крок 2 із 4'), findsOneWidget);
    final button = find.text('Додати розклад дзвінків');
    final outerScroll = find
        .descendant(
          of: find.byType(NestedScrollView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(button, 125, scrollable: outerScroll);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byType(BellProfileEditor), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Android timetable edits later slots independently and shows only internal windows',
    (tester) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final (database, controller, networks, databases) = (await tester
          .runAsync(() async {
            final app = await AppDatabase.open(
              factory: databaseFactoryFfi,
              path: inMemoryDatabasePath,
            );
            final c = await homeworkDemoController(
              const [],
              today: DateTime.utc(2026, 12, 7, 11, 20),
              academicStore: SqliteAcademicStore(app.db),
            );
            await c.setLanguage(AppLanguage.ukrainian);
            await c.saveSubject(name: 'Мережі');
            await c.saveSubject(name: 'Бази даних');
            final networks = c.registry.match('Мережі')!.id;
            final databases = c.registry.match('Бази даних')!.id;
            const plan = AcademicPlan(
              step: 2,
              normal: 1,
              profiles: [
                BellProfile(1, 'Дзвінки', 510, [
                  60,
                  10,
                  60,
                  10,
                  60,
                  10,
                  60,
                  10,
                  60,
                  10,
                  60,
                  10,
                  60,
                  10,
                  60,
                ]),
              ],
            );
            await c.saveAcademicPlan(plan);
            return (app, c, networks, databases);
          }))!;
      addTearDown(database.close);
      addTearDown(controller.dispose);

      Finder key(String value) => find.byKey(ValueKey(value));
      Future<void> tap(Finder finder) async {
        if (finder.evaluate().isEmpty) {
          final editor = find.byType(AcademicWeekEditor);
          final scrollable = editor.evaluate().isEmpty
              ? find.byType(Scrollable).first
              : find
                    .descendant(of: editor, matching: find.byType(Scrollable))
                    .first;
          await tester.scrollUntilVisible(finder, 145, scrollable: scrollable);
        }
        if (finder.hitTestable().evaluate().isEmpty) {
          await tester.ensureVisible(finder);
        }
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      Future<void> pickAndSave(
        String label,
        bool Function() saved, {
        bool recurring = false,
      }) async {
        if (recurring) await tap(key('slot-subject-primary'));
        await tap(find.text(label).last);
        if (recurring) await tap(key('save-slot'));
        for (var i = 0; i < 60 && !saved(); i++) {
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 15));
          });
          await tester.pump(const Duration(milliseconds: 15));
        }
        expect(
          saved(),
          isTrue,
          reason: 'Schedule did not persist the selection: $label',
        );
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(HomeworkApp(controller: controller));
      await tester.pumpAndSettle();
      expect(find.text('Крок 3 із 4'), findsOneWidget);
      await tap(key('edit-slot-8'));
      await pickAndSave(
        'Мережі',
        () => controller.academicPlan.assigned(1, 8, null) == networks,
        recurring: true,
      );
      await tap(key('edit-slot-8'));
      await tap(key('slot-alternate'));
      expect(find.text('Мережі'), findsNWidgets(2));
      await tap(key('slot-subject-even'));
      await tap(find.text('Бази даних').last);
      await tap(key('slot-alternate'));
      expect(find.text('Який предмет залишити щотижня?'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        tester.widget<SwitchListTile>(key('slot-alternate')).value,
        isTrue,
      );
      await tap(key('slot-alternate'));
      final choice = find.descendant(
        of: find.byType(SimpleDialog),
        matching: find.text('Бази даних'),
      );
      await tap(choice);
      await tap(key('save-slot'));
      for (
        var i = 0;
        controller.academicPlan.assigned(1, 8, null) != databases && i < 60;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump();
      }
      expect(controller.academicPlan.assigned(1, 8, null), databases);
      expect(controller.academicPlan.assigned(1, 1, null), isNull);
      await tap(key('edit-slot-8'));
      await pickAndSave(
        'Немає пари',
        () => controller.academicPlan.assigned(1, 8, null) == null,
        recurring: true,
      );

      await tester.runAsync(() async {
        await controller.saveAcademicPlan(
          controller.academicPlan
              .setSlot(1, 3, networks)
              .setSlot(1, 4, databases)
              .setSlot(1, 6, networks)
              .setSlot(1, 8, databases)
              .copyWith(step: 4),
        );
      });
      await tester.pumpAndSettle();
      await tap(find.widgetWithText(NavigationDestination, 'Розклад'));
      expect(key('daily-lesson-1'), findsNothing);
      expect(key('daily-lesson-2'), findsNothing);
      expect(key('daily-lesson-3'), findsOneWidget);
      expect(key('daily-lesson-5'), findsNothing);
      expect(key('daily-lesson-6'), findsOneWidget);
      expect(find.text('Початок занять · 10:50'), findsOneWidget);
      expect(find.text('Закінчення занять · 17:40'), findsOneWidget);
      expect(find.text('Вікно · 80 хв'), findsNWidgets(2));
      expect(find.text('13:00–14:20'), findsOneWidget);
      expect(find.text('Перерва · 10 хв'), findsOneWidget);

      await tap(key('schedule-day-2'));
      expect(find.text('Цього дня пар немає'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tap(find.byTooltip('Зміни на цю дату'));
      await tap(key('date-slot-8'));
      await pickAndSave(
        'Бази даних',
        () => controller.academicPlan.exceptions['2026-12-08:8'] == databases,
        recurring: true,
      );
      await tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(key('daily-lesson-8'), findsOneWidget);
      expect(key('daily-lesson-1'), findsNothing);
      expect(find.text('Початок занять · 16:40'), findsOneWidget);
      await tap(find.byTooltip('Зміни на цю дату'));
      await tap(key('date-slot-8'));
      await pickAndSave(
        'Немає пари',
        () =>
            controller.academicPlan.exceptions.containsKey('2026-12-08:8') &&
            controller.academicPlan.exceptions['2026-12-08:8'] == null,
        recurring: true,
      );
      await tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Цього дня пар немає'), findsOneWidget);
      expect(key('daily-lesson-8'), findsNothing);
    },
  );
}
