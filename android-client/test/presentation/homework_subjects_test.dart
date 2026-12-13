import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/app_language.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/presentation/app.dart';
import 'package:homework_planner/presentation/homework_components.dart';
import 'package:homework_planner/presentation/homework_dashboard.dart';
import 'package:homework_planner/presentation/homework_subjects.dart';
import 'package:homework_planner/presentation/task_detail_page.dart';

import '../support/homework_dashboard_fixture.dart';

const _picker = ValueKey('homework-subject-filter');

void main() {
  final tasks = homeworkDemoTasks(homeworkDemoDate);
  final unknown = StoredTask(
    id: null,
    serverTaskId: 'unknown-subject-demo',
    title: 'Заповнити анкету для практики',
    subject: '  ',
    confidence: 1,
    sources: const [],
    personalStatus: TaskPersonalStatus.needsPreparation,
    firstSeenAt: homeworkDemoDate,
    lastSeenAt: homeworkDemoDate,
  );

  test('stable college links group renamed tasks and aliases with counts', () {
    final entries = [
      HomeworkEntry(
        tasks[0].copyWith(
          subject: 'Початкова назва',
          sources: const [
            SourceRef.website(
              siteId: 'college.example.com',
              pageKey: 'task:1',
            ),
          ],
        ),
        homeworkDemoDate,
      ),
      HomeworkEntry(
        tasks[1].copyWith(
          subject: 'Поточна назва',
          sources: const [
            SourceRef.website(
              siteId: 'college.example.com',
              pageKey: 'task:2',
            ),
          ],
        ),
        homeworkDemoDate,
      ),
      HomeworkEntry(
        tasks[2].copyWith(subject: '   ПОЧАТКОВА  НАЗВА '),
        homeworkDemoDate,
      ),
      HomeworkEntry(unknown, homeworkDemoDate),
    ];
    final index = HomeworkSubjects(
      entries,
      college: const [
        (id: 'assigned:17', name: 'Поточна назва', pageKey: 'task:1'),
        (id: 'assigned:17', name: 'Поточна назва', pageKey: 'task:2'),
        (id: 'assigned:19', name: 'Предмет без завдань', pageKey: null),
      ],
      timetable: const ['Поточна назва', 'Окремий предмет'],
    );
    expect(
      index.options(entries).map((option) => (option.name, option.count)),
      [
        ('Окремий предмет', 0),
        ('Поточна назва', 3),
        ('Предмет без завдань', 0),
        (null, 1),
      ],
    );
    expect(
      index
          .options(entries.take(1))
          .firstWhere((row) => row.id == 'college:assigned:17')
          .count,
      1,
    );
    expect(
      entries
          .where((entry) => index.matches(entry, {'college:assigned:17'}))
          .length,
      3,
    );
    expect(
      entries
          .where((entry) => index.matches(entry, {HomeworkSubjects.unknown}))
          .single
          .task,
      unknown,
    );
    expect(entries[0].task.subject, 'Початкова назва');
  });

  test('legacy evidence uses the stable college subject URL and normalizes apostrophes', () {
    final entries = [
      HomeworkEntry(
        tasks[0].copyWith(
          sources: const [
            SourceRef.website(
              siteId: 'tfklntu',
              pageKey: 'legacy-key',
              pageUrl: 'https://college.example.com/ebook/123/',
            ),
          ],
        ),
        homeworkDemoDate,
      ),
      HomeworkEntry(
        tasks[2].copyWith(subject: "КОМП'ЮТЕРНІ МЕРЕЖІ"),
        homeworkDemoDate,
      ),
    ];
    final index = HomeworkSubjects(entries);
    expect(index.options(entries).single.id, 'college:/ebook/123');
    expect(index.options(entries).single.count, 2);
  });

  void viewport(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Finder option(String name) => find.widgetWithText(CheckboxListTile, name);
  Finder subjectFilter() => find.byKey(_picker);
  Finder active(String name) =>
      find.descendant(of: subjectFilter(), matching: find.text(name));

  testWidgets(
    'subject search, single and multiple filters and detail back navigation',
    (tester) async {
      viewport(tester, const Size(400, 900));
      final controller = await homeworkDemoController([...tasks, unknown]);
      addTearDown(controller.dispose);
      await tester.pumpWidget(HomeworkApp(controller: controller));
      expect(active('All subjects'), findsOneWidget);

      await tap(tester, subjectFilter());
      final search = find.widgetWithText(TextField, 'Search subjects');
      await tester.enterText(search, 'мЕрЕжІ');
      await tester.pumpAndSettle();
      expect(option('Комп’ютерні мережі'), findsOneWidget);
      expect(option('Курсова робота'), findsNothing);
      await tap(tester, option('Комп’ютерні мережі'));
      await tap(tester, find.text('Apply'));
      expect(active('Комп’ютерні мережі'), findsOneWidget);
      expect(find.text(tasks[0].title), findsOneWidget);
      expect(find.text(tasks[1].title), findsNothing);

      await tap(tester, find.text(tasks[0].title));
      expect(find.byType(TaskDetailPage), findsOneWidget);
      await tap(tester, find.byTooltip('Back'));
      expect(active('Комп’ютерні мережі'), findsOneWidget);

      await tap(tester, subjectFilter());
      expect(
        tester.widget<CheckboxListTile>(option('Комп’ютерні мережі')).value,
        isTrue,
      );
      await tap(tester, option('Мобільне програмування'));
      await tap(tester, find.text('Apply'));
      expect(active('2 subjects selected'), findsOneWidget);
      expect(find.text(tasks[0].title), findsOneWidget);
      expect(find.text(tasks[1].title), findsOneWidget);

      await tap(
        tester,
        find.byKey(const ValueKey(HomeworkCategory.readyToSubmit)),
      );
      expect(active('2 subjects selected'), findsOneWidget);
      expect(find.text(tasks[0].title), findsNothing);
      expect(find.text(tasks[1].title), findsOneWidget);
      await tap(tester, subjectFilter());
      expect(
        find.descendant(
          of: option('Комп’ютерні мережі'),
          matching: find.text('0'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: option('Мобільне програмування'),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
      await tap(tester, option('All subjects'));
      await tap(tester, find.text('Apply'));
      expect(active('All subjects'), findsOneWidget);
      expect(find.text(tasks[9].title), findsOneWidget);
    },
  );

  testWidgets(
    'unknown subjects, combined search and clear without losing search',
    (tester) async {
      viewport(tester, const Size(390, 900));
      final controller = await homeworkDemoController([...tasks, unknown]);
      addTearDown(controller.dispose);
      await tester.pumpWidget(HomeworkApp(controller: controller));
      await tap(tester, subjectFilter());
      await tester.enterText(
        find.widgetWithText(TextField, 'Search subjects'),
        'unknown',
      );
      await tester.pumpAndSettle();
      await tap(tester, option('Unknown subject'));
      await tap(tester, find.text('Apply'));
      expect(active('Unknown subject'), findsOneWidget);
      expect(find.text(unknown.title), findsOneWidget);
      expect(find.text(tasks[0].title), findsNothing);

      await tap(tester, find.byTooltip('Search homework'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Search homework'),
        'приклад протоколу',
      );
      await tester.pumpAndSettle();
      expect(find.text('No matching homework'), findsOneWidget);
      await tap(tester, find.byTooltip('Clear subject filter'));
      expect(active('All subjects'), findsOneWidget);
      expect(find.text(tasks[0].title), findsOneWidget);
      expect(find.text(unknown.title), findsNothing);
      expect(
        find.widgetWithText(TextField, 'приклад протоколу'),
        findsOneWidget,
      );
      await tap(tester, find.byTooltip('Reset filters'));
      expect(find.byType(TextField), findsNothing);
    },
  );

  testWidgets('language switches in Settings and system locale is honored', (
    tester,
  ) async {
    viewport(tester, const Size(400, 900));
    tester.platformDispatcher.localesTestValue = const [Locale('uk', 'UA')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final controller = await homeworkDemoController(tasks);
    addTearDown(controller.dispose);
    await tester.pumpWidget(HomeworkApp(controller: controller));
    expect(
      find.widgetWithText(NavigationDestination, 'Розклад'),
      findsOneWidget,
    );
    expect(find.textContaining('Прострочено на 2 дні'), findsOneWidget);
    expect(find.text(tasks[0].title), findsOneWidget);
    await tap(
      tester,
      find.widgetWithText(NavigationDestination, 'Налаштування'),
    );
    await tap(tester, find.text('Мова'));
    await tap(tester, find.text('English'));
    expect(controller.language, AppLanguage.english);
    expect(
      find.widgetWithText(NavigationDestination, 'Settings'),
      findsOneWidget,
    );
    await tap(tester, find.widgetWithText(NavigationDestination, 'Homework'));
    expect(active('All subjects'), findsOneWidget);
    expect(find.textContaining('Overdue by 2 days'), findsOneWidget);
    await tap(tester, find.widgetWithText(NavigationDestination, 'Settings'));
    await tap(tester, find.text('Language'));
    await tap(tester, find.text('Українська'));
    expect(controller.language, AppLanguage.ukrainian);
    await tap(tester, find.widgetWithText(NavigationDestination, 'Завдання'));
    await tap(tester, subjectFilter());
    expect(find.widgetWithText(TextField, 'Пошук предметів'), findsOneWidget);
    expect(find.text(tasks[0].subject!), findsWidgets);
  });

  for (final (width, theme, scale) in [
    (320.0, ThemeMode.light, 1.0),
    (384.0, ThemeMode.dark, 1.0),
    (430.0, ThemeMode.light, 1.0),
    (320.0, ThemeMode.dark, 2.0),
  ]) {
    testWidgets('mobile $width at scale $scale in ${theme.name}', (
      tester,
    ) async {
      viewport(tester, Size(width, 890));
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final controller = await homeworkDemoController(tasks);
      await controller.setLanguage(AppLanguage.ukrainian);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        HomeworkApp(controller: controller, themeMode: theme),
      );
      final cards = find.byType(HomeworkSummaryCard);
      expect(cards, findsNWidgets(4));
      expect(
        tester.getTopLeft(cards.at(0)).dy,
        tester.getTopLeft(cards.at(1)).dy,
      );
      expect(
        tester.getTopLeft(cards.at(2)).dy,
        tester.getTopLeft(cards.at(3)).dy,
      );
      expect(tester.getSize(cards.first).height, greaterThanOrEqualTo(48));
      if (scale == 1) {
        expect(
          tester.getSize(cards.first).height,
          lessThanOrEqualTo(width <= 320 ? 85 : 76),
        );
      }
      await tap(tester, subjectFilter());
      final search = find.widgetWithText(TextField, 'Пошук предметів');
      await tester.enterText(search, 'мережі');
      await tester.pumpAndSettle();
      await tap(tester, option('Комп’ютерні мережі'));
      await tap(tester, find.text('Застосувати'));
      expect(active('Комп’ютерні мережі'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
