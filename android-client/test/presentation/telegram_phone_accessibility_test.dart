import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/l10n/generated/app_localizations.dart';
import 'package:homework_planner/presentation/telegram_page.dart';
import 'package:homework_planner/services/telegram_account.dart';

class _NoSession implements TelegramStorage {
  @override
  Future<String?> readConfig() async => null;
  @override
  Future<void> writeConfig(String value) async {}
  @override
  Future<void> deleteConfig() async {}
  @override
  Future<String> sessionDirectory() async => 'unused-synthetic-session';
  @override
  Future<void> deleteSession() async {}
  @override
  Future<void> protectScreen(bool protect) async {}
}

void main() {
  final variants = [
    (
      const Locale('uk'),
      Brightness.light,
      'Введіть місцевий номер або вставте номер, що починається з +.',
    ),
    (
      const Locale('en'),
      Brightness.dark,
      'Enter your local number or paste a number starting with +.',
    ),
  ];
  for (final (locale, brightness, instructions) in variants) {
    testWidgets(
      'Telegram phone instructions at 320 dp and 200% in ${locale.languageCode}',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final account =
            TelegramAccount(
                storage: _NoSession(),
                clientFactory: () => throw StateError('No network'),
              )
              ..state = TelegramAuth.phone
              ..configured = true;
        addTearDown(account.dispose);
        await tester.pumpWidget(
          MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(brightness: brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: TelegramAccountPage(account: account),
          ),
        );
        await tester.pumpAndSettle();

        final label = find.text(instructions);
        await tester.ensureVisible(label);
        await tester.pumpAndSettle();
        final text = tester.renderObject<RenderParagraph>(label);
        expect(text.didExceedMaxLines, isFalse);
        final field = find.byType(EditableText);
        await tester.ensureVisible(field);
        await tester.tap(field);
        await tester.pumpAndSettle();
        expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
