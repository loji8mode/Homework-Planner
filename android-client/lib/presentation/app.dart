import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/generated/app_localizations.dart';
import 'app_controller.dart';
import 'academic_schedule_page.dart';
import 'home_page.dart';
import 'settings_page.dart';
import 'sources_page.dart';
import 'timetable_page.dart';

ThemeData _plannerTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF6366F1),
    brightness: brightness,
    surface: dark ? const Color(0xFF141621) : const Color(0xFFF8F9FD),
  );
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainerLowest,
      indicatorColor: scheme.primaryContainer,
    ),
  );
}

class HomeworkApp extends StatelessWidget {
  const HomeworkApp({
    super.key,
    required this.controller,
    this.themeMode,
  });

  final AppController controller;
  final ThemeMode? themeMode;

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<AppController>.value(
      value: controller,
      child: Builder(
        builder: (context) {
          final code = context.select(
            (AppController value) => value.language.code,
          );
          return MaterialApp(
            locale: code == null ? null : Locale(code),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            title: 'Homework Planner',
            debugShowCheckedModeBanner: false,
            theme: _plannerTheme(Brightness.light),
            darkTheme: _plannerTheme(Brightness.dark),
            themeMode: themeMode ?? context.select((AppController c) => c.themeMode),
            home: const _Shell(),
          );
        },
      ),
    );
  }
}

class _Shell extends StatefulWidget {
  const _Shell();

  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> {
  int _index = 0;
  int? _requestedSubject;
  int _requestRevision = 0;
  late final AppLifecycleListener _lifecycle;
  Timer? _backendRetry;
  bool _checkingWork = false;

  @override
  void initState() {
    super.initState();
    final telegram = context.read<AppController>().telegramCollection;
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        final foreground = state == AppLifecycleState.resumed;
        telegram?.foreground(foreground);
        if (foreground) {
          _startBackendRetry();
          unawaited(_retryPending());
        } else {
          _backendRetry?.cancel();
        }
      },

    );
    _startBackendRetry();
  }

  void _startBackendRetry() {
    if (context.read<AppController>().backendSettings == null) return;
    _backendRetry?.cancel();
    _backendRetry = Timer.periodic(const Duration(minutes: 1), (_) => unawaited(_retryPending()));
  }

  Future<void> _retryPending() async {
    if (!mounted || _checkingWork) return;
    final controller = context.read<AppController>();
    if (controller.backendSettings == null) return;
    _checkingWork = true;
    try {
      await controller.checkConnection();
      if (controller.connection?.isHealthy == true && controller.connection?.llamaReachable == true) {
        await Future.wait([
          controller.resumeTelegram(),
          if ((await controller.outboxRepo.unfinished()).isNotEmpty) controller.syncNow(),
        ]);
      }
    } finally {
      _checkingWork = false;
    }
  }

  @override
  void dispose() {
    _backendRetry?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    if (!c.academicPlan.complete && !c.academicPlan.review) {
      return AcademicSetupPage(connect: () {
        if (mounted) setState(() => _index = 2);
      });
    }
    final l10n = AppLocalizations.of(context);
    final destinations = [
      (icon: Icons.checklist_rounded, label: l10n.navHomework),
      (icon: Icons.calendar_today_outlined, label: l10n.navSchedule),
      (icon: Icons.forum_outlined, label: l10n.navSources),
      (icon: Icons.settings_outlined, label: l10n.navSettings),
    ];
    final width = MediaQuery.sizeOf(context).width;
    final platform = Theme.of(context).platform;
    final rail =
        width >= 960 &&
        platform != TargetPlatform.android &&
        platform != TargetPlatform.iOS;
    return Scaffold(
      body: Row(
        children: [
          if (rail) ...[
            SafeArea(
              child: NavigationRail(
                extended: width >= 1240,
                minExtendedWidth: 192,
                labelType: width < 1240 ? NavigationRailLabelType.all : null,
                selectedIndex: _index,
                onDestinationSelected: (index) =>
                    setState(() => _index = index),
                destinations: [
                  for (final destination in destinations)
                    NavigationRailDestination(
                      icon: Icon(destination.icon),
                      label: Text(destination.label),
                    ),
                ],
              ),
            ),
            const VerticalDivider(width: 1),
          ],
          Expanded(
            key: const ValueKey('primary-content'),
            child: IndexedStack(
              index: _index,
              children: [
                HomePage(requestedSubject: _requestedSubject, requestRevision: _requestRevision),
                if (c.academicStore == null) const TimetablePage()
                else AcademicSchedulePage(active: _index == 1, openHomework: (id) => setState(() {
                  _requestedSubject = id;
                  _requestRevision++;
                  _index = 0;
                })),
                const SourcesPage(),
                const SettingsPage(),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: rail
          ? null
          : NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: (i) => setState(() => _index = i),
              destinations: [
                for (final destination in destinations)
                  NavigationDestination(
                    icon: Icon(destination.icon),
                    label: destination.label,
                  ),
              ],
            ),
    );
  }
}
