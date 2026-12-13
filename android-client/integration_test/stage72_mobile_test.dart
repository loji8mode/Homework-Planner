import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/app_language.dart';
import 'package:homework_planner/presentation/app.dart';
import 'package:homework_planner/presentation/homework_components.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/homework_dashboard_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('compact Homework, subject selection and Ukrainian on Android', (
    tester,
  ) async {
    final controller = (await tester.runAsync(
      () => homeworkDemoController(homeworkDemoTasks(homeworkDemoDate)),
    ))!;
    addTearDown(controller.dispose);
    await controller.setLanguage(AppLanguage.english);
    final shots = Directory('${Directory.systemTemp.path}/stage72-shots');
    await tester.runAsync(() => shots.create(recursive: true));

    Future<void> capture(String name) async {
      await tester.pumpAndSettle();
      final png = await binding.takeScreenshot(name);
      await tester.runAsync(
        () => File('${shots.path}/$name.png').writeAsBytes(png, flush: true),
      );
    }

    Future<void> tap(Finder finder) async {
      if (finder.hitTestable().evaluate().isEmpty) {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
      }
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(
      HomeworkApp(controller: controller, themeMode: ThemeMode.light),
    );
    if (Platform.isAndroid) await binding.convertFlutterSurfaceToImage();
    await tester.pumpAndSettle();
    expect(find.byType(HomeworkSummaryCard), findsNWidgets(4));
    expect(find.text('Prepare the assignment'), findsNothing);
    await capture('01-homework-light');

    await tester.pumpWidget(
      HomeworkApp(controller: controller, themeMode: ThemeMode.dark),
    );
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('To prepare'))).brightness,
      Brightness.dark,
    );
    await capture('02-homework-dark');

    await tester.pumpWidget(
      HomeworkApp(controller: controller, themeMode: ThemeMode.light),
    );
    await tester.pumpAndSettle();
    final picker = find.byKey(const ValueKey('homework-subject-filter'));
    await tap(picker);
    expect(
      find.widgetWithText(CheckboxListTile, 'All subjects'),
      findsOneWidget,
    );
    await capture('03-subject-selector');

    await tap(find.widgetWithText(CheckboxListTile, 'Курсова робота'));
    await tap(find.text('Apply'));
    expect(
      find.descendant(of: picker, matching: find.text('Курсова робота')),
      findsOneWidget,
    );
    expect(find.text('Схема семирівневої моделі OSI'), findsNothing);
    await capture('04-single-subject');

    await tap(picker);
    await tap(find.widgetWithText(CheckboxListTile, 'Комп’ютерні мережі'));
    await tap(find.text('Apply'));
    expect(
      find.descendant(of: picker, matching: find.text('2 subjects selected')),
      findsOneWidget,
    );
    expect(find.text('Схема семирівневої моделі OSI'), findsOneWidget);
    await capture('05-multiple-subjects');

    await tap(find.widgetWithText(NavigationDestination, 'Settings'));
    await tap(find.text('Language'));
    await tap(find.text('Українська'));
    await tap(find.widgetWithText(NavigationDestination, 'Завдання'));
    await tap(find.byTooltip('Скинути фільтр предметів'));
    expect(find.text('Усі предмети'), findsOneWidget);
    expect(find.textContaining('Прострочено на 2 дні'), findsOneWidget);
    expect(find.text('Схема семирівневої моделі OSI'), findsOneWidget);
    await capture('06-ukrainian');
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
