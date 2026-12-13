import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/attachment_store.dart';
import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/domain/timetable.dart';
import 'package:homework_planner/presentation/app.dart';
import 'package:homework_planner/presentation/app_controller.dart';
import 'package:homework_planner/services/collection_service.dart';
import 'package:homework_planner/services/telegram_import_service.dart';

import '../support/fakes.dart';

void main() {
  testWidgets(
    'Schedule edits the anchor and manages both alternating schedules',
    (tester) async {
      tester.view.physicalSize = const Size(450, 940);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final timetable = InMemoryTimetableRepository();
      await timetable.save(
        const TimetableSlot(
          weekday: 2,
          startMinutes: 600,
          subject: 'Weekly lab',
        ),
      );
      final h = Harness(timetable: timetable)
        ..clock = DateTime.utc(2026, 1, 4, 22);
      final controller = AppController(
        settingsStore: h.settingsStore,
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
            'unused-timetable-test.db',
          ),
        ),
        collectionService: CollectionService(collected: h.collected),
      );
      await controller.init();
      addTearDown(controller.dispose);
      await tester.pumpWidget(HomeworkApp(controller: controller));

      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.widgetWithText(NavigationDestination, 'Schedule'));
      expect(find.text('Current week: unknown'), findsOneWidget);
      expect(find.text('Sunday'), findsOneWidget);

      await tap(find.text('Set anchor'));
      final monday = find.widgetWithText(TextField, 'Monday (YYYY-MM-DD)');
      await tester.enterText(monday, '2025-12-30');
      await tap(find.text('Save anchor'));
      expect(find.text('Enter a Monday in YYYY-MM-DD format.'), findsOneWidget);
      await tester.enterText(monday, '2025-12-29');
      await tap(find.text('Save anchor'));
      expect(find.text('Current week: even'), findsOneWidget);

      Future<void> add(String subject, String repeats) async {
        await tap(find.byTooltip('Add lesson'));
        await tester.enterText(
          find.widgetWithText(TextField, 'Subject'),
          subject,
        );
        await tap(find.byType(DropdownButtonFormField<LessonWeeks>));
        await tap(find.text(repeats).last);
        await tap(find.text('Save').last);
      }

      await add('Mathematics', 'Odd weeks only');
      await add('Programming', 'Even weeks only');
      expect(find.text('Programming'), findsOneWidget);
      expect(find.text('Mathematics'), findsNothing);
      expect(find.text('Weekly lab'), findsOneWidget);
      await tap(find.text('Odd week'));
      expect(find.text('Mathematics'), findsOneWidget);
      expect(find.text('Programming'), findsNothing);
      expect(find.text('Weekly lab'), findsOneWidget);

      await tap(find.text('Mathematics'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Subject'),
        'Algebra',
      );
      await tap(find.text('Save').last);
      final slots = await timetable.all();
      expect(
        slots
            .where((s) => s.weekday == 1)
            .map((s) => (s.startMinutes, s.subject, s.weeks)),
        [
          (480, 'Algebra', LessonWeeks.odd),
          (480, 'Programming', LessonWeeks.even),
        ],
      );
      await tap(find.byTooltip('Delete Algebra'));
      expect(find.text('Algebra'), findsNothing);
      await tap(find.text('Even week'));
      expect(find.text('Programming'), findsOneWidget);
      await tap(find.text('Edit anchor'));
      await tap(find.text('Clear anchor'));
      expect(find.text('Current week: unknown'), findsOneWidget);
      expect(find.text('Programming'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
