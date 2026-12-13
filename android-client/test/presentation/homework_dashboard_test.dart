import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/domain/urgency.dart';
import 'package:homework_planner/presentation/app.dart';
import 'package:homework_planner/presentation/homework_components.dart';
import 'package:homework_planner/presentation/homework_dashboard.dart';
import 'package:homework_planner/presentation/task_detail_page.dart';

import '../support/homework_dashboard_fixture.dart';

List<HomeworkEntry> selectHomework(
  Iterable<HomeworkEntry> entries, {
  required HomeworkView view,
  HomeworkCategory? category,
  String search = '',
  HomeworkFilters filters = const HomeworkFilters(),
}) => sortHomework(
  matchHomework(
    entries,
    view: view,
    category: category,
    search: search,
    filters: filters,
  ),
  filters.sort,
);

void main() {
  final today = homeworkDemoDate;
  final tasks = homeworkDemoTasks(today);
  final entries = tasks.map((task) => HomeworkEntry(task, today)).toList();

  test('counts actual categories and excludes closed and past events', () {
    expect(homeworkCounts(entries), {
      HomeworkCategory.toPrepare: 4,
      HomeworkCategory.readyToSubmit: 2,
      HomeworkCategory.academicEvents: 2,
      HomeworkCategory.needsVerification: 2,
    });
    for (final category in HomeworkCategory.values) {
      expect(
        selectHomework(entries, view: HomeworkView.all, category: category),
        hasLength(homeworkCounts(entries)[category]!),
      );
    }
    expect(entries[4].overdue, isFalse);
    expect(entries[12].overdue, isFalse);
    expect(
      HomeworkEntry(
        tasks[4].copyWith(serverStatus: ServerTaskStatus.done),
        today,
      ).state,
      HomeworkState.verification,
    );
    expect(
      selectHomework(
        entries,
        view: HomeworkView.todo,
      ).map((entry) => entry.state),
      everyElement(
        isIn([
          HomeworkState.preparation,
          HomeworkState.ready,
          HomeworkState.event,
        ]),
      ),
    );
    expect(
      selectHomework(
        entries,
        view: HomeworkView.all,
      ).where((entry) => entry.state.closed),
      hasLength(2),
    );
    expect(
      selectHomework(
        entries,
        view: HomeworkView.all,
        filters: const HomeworkFilters(showClosed: false),
      ),
      hasLength(11),
    );
  });

  test(
    'groups dates in chronological order and keeps historical records separate',
    () {
      final monday = DateTime(2026, 12, 7);
      final task = tasks.first;
      final rows = [
        for (final date in [
          null,
          '2026-12-09',
          '2026-12-07',
          '2026-12-06',
          '2026-12-08',
          '2026-12-14',
          '2026-12-05',
        ])
          HomeworkEntry(
            task.copyWith(deadline: date, clearDeadline: date == null),
            monday,
          ),
        ...entries.where(
          (row) =>
              row.state.closed ||
              row.pastEvent ||
              row.state == HomeworkState.verification,
        ),
      ];
      final sorted = selectHomework(rows, view: HomeworkView.all);
      expect(
        sorted.map((entry) => entry.section).toSet(),
        HomeworkSection.values.toSet(),
      );
      expect(
        sorted.map((entry) => entry.section.index),
        orderedEquals(
          sorted.map((entry) => entry.section.index).toList()..sort(),
        ),
      );
      expect(sorted.take(2).map((entry) => entry.task.deadline), [
        '2026-12-05',
        '2026-12-06',
      ]);
      expect(
        HomeworkEntry(task.copyWith(deadline: '2026-12-14'), today).section,
        HomeworkSection.later,
      );
    },
  );

  test(
    'search, advanced filters and all sort orders combine deterministically',
    () {
      for (final search in [
        'СХЕМА',
        'Комп’ютерні мережі',
        'приклад протоколу',
      ]) {
        expect(
          selectHomework(
            entries,
            view: HomeworkView.all,
            search: search,
            filters: const HomeworkFilters(
              deadline: DueBucket.overdue,
              status: HomeworkState.preparation,
              source: HomeworkSource.telegram,
              type: TaskRecordType.assignment,
              sort: HomeworkSort.subject,
            ),
          ).single,
          entries.first,
        );
      }
      List<HomeworkEntry> sorted(HomeworkSort sort) => selectHomework(
        entries.reversed,
        view: HomeworkView.all,
        filters: HomeworkFilters(sort: sort),
      );
      final bySubject = sorted(HomeworkSort.subject)
          .map((entry) => entry.subjectKey)
          .toList();
      expect(bySubject, bySubject.toList()..sort());
      final byStatus = sorted(HomeworkSort.status)
          .map((entry) => entry.state.index)
          .toList();
      expect(byStatus, byStatus.toList()..sort());
      expect(sorted(HomeworkSort.recent).first, entries.last);
      expect(sorted(HomeworkSort.deadline).first, entries.first);
      expect(
        selectHomework(entries, view: HomeworkView.all, search: 'unmatched'),
        isEmpty,
      );
    },
  );

  void viewport(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'bottom navigation exposes Schedule, the synchronization dashboard, and automatic AI status',
    (tester) async {
      viewport(tester, const Size(430, 930));
      final controller = await homeworkDemoController(tasks);
      addTearDown(controller.dispose);
      await tester.pumpWidget(HomeworkApp(controller: controller));
      final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
      expect(
        bar.destinations.cast<NavigationDestination>().map(
          (destination) => destination.label,
        ),
        ['Homework', 'Schedule', 'Sources', 'Settings'],
      );
      await tap(tester, find.widgetWithText(NavigationDestination, 'Schedule'));
      expect(find.text('Current week: unknown'), findsOneWidget);
      await tap(tester, find.widgetWithText(NavigationDestination, 'Settings'));
      await tap(tester, find.text('Synchronization'));
      expect(find.text('Source collection'), findsOneWidget);
      expect(find.text('Synchronize sources'), findsOneWidget);
      expect(find.text('Homework recognition'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Server URL'), findsNothing);
      expect(find.widgetWithText(TextField, 'API token'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap(tester, find.text('Artificial intelligence'));
      expect(find.text('Service unavailable'), findsOneWidget);
      expect(find.text('Refresh status'), findsOneWidget);
    },
  );

  testWidgets(
    'category cards, search, empty state, detail and status actions work',
    (tester) async {
      viewport(tester, const Size(435, 1000));
      final controller = await homeworkDemoController(tasks);
      addTearDown(controller.dispose);
      await tester.pumpWidget(HomeworkApp(controller: controller));
      final prepare = find.byKey(const ValueKey(HomeworkCategory.toPrepare));
      expect(tester.widget<HomeworkSummaryCard>(prepare).count, 4);
      expect(find.text(tasks[4].title), findsNothing);
      await tap(
        tester,
        find.byKey(const ValueKey(HomeworkCategory.needsVerification)),
      );
      expect(find.text(tasks[4].title), findsOneWidget);
      expect(find.text('Overdue'), findsNothing);
      await tap(tester, find.byTooltip('Reset filters'));
      await tap(tester, find.byTooltip('Search homework'));
      await tester.enterText(find.byType(TextField), 'приклад протоколу');
      await tester.pumpAndSettle();
      expect(find.text(tasks[0].title), findsOneWidget);
      expect(find.text(tasks[1].title), findsNothing);
      await tester.enterText(find.byType(TextField), 'нічого');
      await tester.pumpAndSettle();
      expect(find.text('No matching homework'), findsOneWidget);
      await tap(tester, find.byTooltip('Reset filters'));
      await tap(tester, find.text(tasks[0].title));
      expect(find.byType(TaskDetailPage), findsOneWidget);
      await tap(tester, find.byTooltip('Back'));
      await tap(tester, find.byTooltip('Task actions').first);
      await tap(tester, find.text('Mark submitted'));
      expect(
        controller.tasks.first.personalStatus,
        TaskPersonalStatus.submitted,
      );
      expect(find.text('Overdue'), findsNothing);
    },
  );

  testWidgets(
    'filters dialog works and switching nav layouts preserves search',
    (tester) async {
      viewport(tester, const Size(1360, 900));
      final controller = await homeworkDemoController(tasks);
      addTearDown(controller.dispose);
      await tester.pumpWidget(HomeworkApp(controller: controller));
      final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      expect(rail.destinations.map((item) => (item.label as Text).data), [
        'Homework',
        'Schedule',
        'Sources',
        'Settings',
      ]);
      expect(find.byType(NavigationBar), findsNothing);

      await tap(tester, find.byTooltip('Filters and sorting'));
      await tap(
        tester,
        find.widgetWithText(DropdownButtonFormField<HomeworkSort>, 'Sort by'),
      );
      await tap(tester, find.text('Recently added or updated').last);
      await tap(tester, find.text('Apply'));
      expect(find.text('Overdue'), findsNothing);
      await tap(tester, find.byTooltip('Search homework'));
      await tester.enterText(find.byType(TextField), 'моделі OSI');
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(490, 900);
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsNothing);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text(tasks.first.title), findsOneWidget);
      expect(find.text('моделі OSI'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  for (final (size, mode) in [
    (const Size(320, 740), ThemeMode.light),
    (const Size(400, 825), ThemeMode.dark),
  ]) {
    testWidgets('500 tasks on ${size.width} with ${mode.name} and 200% font', (
      tester,
    ) async {
      viewport(tester, size);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final controller = await homeworkDemoController([
        for (var i = 0; i < 500; i++)
          tasks[i % tasks.length].copyWith(
            serverTaskId: 'task-$i',
            title: 'Завдання $i',
          ),
      ]);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        HomeworkApp(controller: controller, themeMode: mode),
      );
      final card = find.byKey(const ValueKey(HomeworkCategory.toPrepare));
      expect(
        Theme.of(tester.element(card)).brightness,
        mode == ThemeMode.light ? Brightness.light : Brightness.dark,
      );
      await tester.pumpAndSettle();
      final scrollable = find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('Завдання 0'),
        180,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      expect(find.byType(HomeworkTaskCard), findsWidgets);
      expect(find.byType(HomeworkTaskCard).evaluate().length, lessThan(20));
      expect(tester.takeException(), isNull);
    });
  }
}
