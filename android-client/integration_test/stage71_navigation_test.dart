import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/presentation/app.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/homework_dashboard_fixture.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('disposable Stage 7.1 dashboard and navigation', (tester) async {
    final controller = (await tester.runAsync(
      () => homeworkDemoController(homeworkDemoTasks(homeworkDemoDate)),
    ))!;
    addTearDown(controller.dispose);
    final shots = Directory('${Directory.systemTemp.path}/stage71-shots');
    await tester.runAsync(() => shots.create(recursive: true));

    Future<void> capture(String name) async {
      final png = await binding.takeScreenshot(name);
      await tester.runAsync(
        () => File('${shots.path}/$name.png').writeAsBytes(png, flush: true),
      );
    }

    await tester.pumpWidget(
      HomeworkApp(controller: controller, themeMode: ThemeMode.light),
    );
    if (Platform.isAndroid) await binding.convertFlutterSurfaceToImage();
    await tester.pumpAndSettle();
    final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(
      bar.destinations.cast<NavigationDestination>().map((item) => item.label),
      ['Homework', 'Schedule', 'Sources', 'Settings'],
    );
    expect(find.text('Overdue'), findsOneWidget);
    await capture('android-light');

    await tester.pumpWidget(
      HomeworkApp(controller: controller, themeMode: ThemeMode.dark),
    );
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('To prepare'))).brightness,
      Brightness.dark,
    );
    await capture('android-dark');

    await tester.tap(find.widgetWithText(NavigationDestination, 'Schedule'));
    await tester.pumpAndSettle();
    expect(find.text('Current week: unknown'), findsOneWidget);
    await tester.tap(find.widgetWithText(NavigationDestination, 'Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Synchronization'));
    await tester.pumpAndSettle();
    expect(find.text('Check connection'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
