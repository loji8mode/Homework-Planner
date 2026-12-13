import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../domain/app_language.dart';
import '../domain/telegram_evaluation.dart';
import '../l10n/generated/app_localizations.dart';
import 'academic_editors.dart';
import 'academic_schedule_page.dart';
import 'app_controller.dart';
import 'homework_localization.dart';
import 'import_page.dart';
import 'sources_ui.dart';
import 'sync_page.dart';
import 'telegram_evaluation_page.dart';
import 'telegram_management_page.dart';
import 'timetable_page.dart';

const _appInfo = MethodChannel('homework_planner/app_info');

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final app = context.watch<AppController>();
    String tr(String en, String uk) => sourceText(context, en, uk);
    void open(Widget page) => openSourcePage(context, page);
    void editor(String title, Widget content) => open(
      Scaffold(
        appBar: AppBar(title: Text(title)),
        body: content,
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(l.navSettings)),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            _Group(tr('Appearance', 'Вигляд'), [
              SourceLink(
                icon: Icons.language_outlined,
                title: l.language,
                detail: l.languageName(app.language),
                onTap: () => _choose(
                  context,
                  l.language,
                  app.language,
                  AppLanguage.values,
                  l.languageName,
                  app.setLanguage,
                ),
              ),
              SourceLink(
                icon: Icons.dark_mode_outlined,
                title: tr('Theme', 'Тема'),
                detail: _theme(context, app.themeMode),
                onTap: () => _choose(
                  context,
                  tr('Theme', 'Тема'),
                  app.themeMode,
                  ThemeMode.values,
                  (value) => _theme(context, value),
                  app.setTheme,
                ),
              ),
            ]),
            _Group(tr('Academic configuration', 'Навчання'), [
              if (app.academicStore != null)
                SourceLink(
                  icon: Icons.book_outlined,
                  title: l.subjectsTitle,
                  onTap: () =>
                      editor(l.subjectsTitle, const AcademicSubjectsPanel()),
                ),
              SourceLink(
                icon: Icons.calendar_view_week_outlined,
                title: l.weeklyTimetable,
                onTap: () => app.academicStore == null
                    ? open(const TimetablePage())
                    : editor(l.weeklyTimetable, const AcademicWeekEditor()),
              ),
              if (app.academicStore != null) ...[
                SourceLink(
                  icon: Icons.schedule,
                  title: l.bellSchedules,
                  onTap: () =>
                      editor(l.bellSchedules, const BellProfilesPanel()),
                ),
                SourceLink(
                  icon: Icons.event_repeat_outlined,
                  title: l.weekAnchorLabel,
                  onTap: () => editAcademicAnchor(context, app),
                ),
                SourceLink(
                  icon: Icons.event_available_outlined,
                  title: tr('Date-specific exceptions', 'Зміни на окремі дати'),
                  onTap: () async {
                    final date = await showDatePicker(
                      context: context,
                      firstDate: DateTime(2000),
                      lastDate: DateTime(2101),
                      initialDate: app.timetableToday ?? app.today,
                    );
                    if (date != null && context.mounted) {
                      await openScheduleDateChanges(
                        context,
                        date,
                        app.timetableAnchor?.parityOn(date),
                      );
                    }
                  },
                ),
              ],
            ]),
            _Group(tr('Processing', 'Обробка'), [
              SourceLink(
                icon: Icons.auto_awesome_outlined,
                title: aiTitle(context),
                detail: aiStatus(context, app),
                onTap: () => open(const AiSettingsPage()),
              ),
              SourceLink(
                icon: Icons.sync,
                title: l.synchronization,
                onTap: () => openSynchronizationSettings(context),
              ),
            ]),
            _Group(tr('Application data', 'Дані застосунку'), [
              SourceLink(
                icon: Icons.storage_outlined,
                title: tr('Storage and data', 'Сховище й дані'),
                onTap: () => open(const _StoragePage()),
              ),
              SourceLink(
                icon: Icons.import_export,
                title: tr('Import and export', 'Імпорт та експорт'),
                onTap: () => open(const _TransferPage()),
              ),
              SourceLink(
                icon: Icons.monitor_heart_outlined,
                title: tr('Diagnostics', 'Діагностика'),
                onTap: () => open(const _DiagnosticsPage()),
              ),
              SourceLink(
                icon: Icons.info_outline,
                title: tr('About', 'Про застосунок'),
                onTap: () => open(const _AboutPage()),
              ),
            ]),
          ],
        ),
      ),
    );
  }
}

String _theme(BuildContext context, ThemeMode value) => switch (value) {
  ThemeMode.system => sourceText(context, 'System', 'Системна'),
  ThemeMode.light => sourceText(context, 'Light', 'Світла'),
  ThemeMode.dark => sourceText(context, 'Dark', 'Темна'),
};

Future<void> _choose<T>(
  BuildContext context,
  String title,
  T current,
  List<T> choices,
  String Function(T) display,
  Future<bool> Function(T) save,
) async {
  final value = await showDialog<T>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(title),
      children: [
        RadioGroup<T>(
          groupValue: current,
          onChanged: (option) => Navigator.pop(context, option),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final option in choices)
                RadioListTile<T>(value: option, title: Text(display(option))),
            ],
          ),
        ),
      ],
    ),
  );
  if (value == null || value == current || !context.mounted) return;
  final saved = await save(value);
  if (!saved && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          sourceText(
            context,
            'Could not save the preference.',
            'Не вдалося зберегти налаштування.',
          ),
        ),
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group(this.title, this.rows);
  final String title;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ),
          Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            color: theme.colorScheme.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < rows.length; i++) ...[
                  if (i > 0)
                    const Divider(height: 1, indent: 52, endIndent: 12),
                  rows[i],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> openSynchronizationSettings(BuildContext context) =>
    openSourcePage<void>(context, const SyncPage());

class _DiagnosticsPage extends StatelessWidget {
  const _DiagnosticsPage();

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    final evaluation = app.telegramEvaluation;
    final accountChanges = app.telegramCollection;
    final status = app.connection;
    String tr(String en, String uk) => sourceText(context, en, uk);
    String health(bool? value) => value == null
        ? tr('Unknown', 'Невідомо')
        : value
        ? tr('Available', 'Доступний')
        : tr('Unavailable', 'Недоступний');
    final model = status?.modelName;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Diagnostics', 'Діагностика'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListTile(
            title: Text(tr('Backend', 'Сервер')),
            subtitle: Text(health(status?.serverReachable)),
          ),
          ListTile(
            title: Text(
              tr('Installation credential', 'Облікові дані встановлення'),
            ),
            subtitle: Text(health(status?.tokenAccepted)),
          ),
          ListTile(
            title: const Text('LLM'),
            subtitle: Text(health(status?.llamaReachable)),
          ),
          if (model != null &&
              RegExp(r'^[a-zA-Z0-9._-]{1,100}$').hasMatch(model))
            ListTile(title: Text(tr('Model', 'Модель')), subtitle: Text(model)),
          if (status != null)
            ListTile(
              title: Text(tr('Last check', 'Остання перевірка')),
              subtitle: Text(sourceDate(context, status.checkedAt)),
            ),
          if (status?.tokenAccepted == false)
            ListTile(
              title: Text(
                tr(
                  'The credential was rejected',
                  'Сервер відхилив облікові дані',
                ),
              ),
            ),
          SourceLink(
            icon: Icons.sync,
            title: AppLocalizations.of(context).synchronization,
            onTap: () => openSynchronizationSettings(context),
          ),
          if (evaluation != null &&
              accountChanges != null &&
              app.telegramDetection != null)
            SourceLink(
              icon: Icons.rule,
              title: tr(
                'Telegram history evaluation',
                'Оцінювання історії Telegram',
              ),
              detail: tr(
                'Historical rule-based results · Precision, Recall, F1',
                'Історичні результати правил · Precision, Recall, F1',
              ),
              onTap: () => openSourcePage(
                context,
                TelegramEvaluationPage(
                  evaluation: evaluation,
                  accountChanges: accountChanges,
                  settings: (account) async {
                    final detection = app.telegramDetection!;
                    final selected = await detection.selected(account);
                    return EvaluationSettings(
                      timezone: app.settings.timezone,
                      timetable: app.timetable,
                      anchor: app.timetableAnchor,
                      aliases: await detection.aliases(),
                      subjects: {
                        for (final entry in selected.entries)
                          if (entry.value != null) entry.key: entry.value!,
                      },
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StoragePage extends StatefulWidget {
  const _StoragePage();

  @override
  State<_StoragePage> createState() => _StoragePageState();
}

class _StoragePageState extends State<_StoragePage> {
  late final bytes = _measure(context.read<AppController>().databasePath);

  Future<({int db, int attachments})> _measure(String? path) async {
    if (path == null) return (db: 0, attachments: 0);
    var database = 0;
    for (final suffix in ['', '-wal', '-shm']) {
      final file = File('$path$suffix');
      if (await file.exists()) database += await file.length();
    }
    var attachments = 0;
    final directory = Directory('$path.attachments');
    if (await directory.exists()) {
      await for (final entry in directory.list(followLinks: false)) {
        if (entry is File) attachments += await entry.length();
      }
    }
    return (db: database, attachments: attachments);
  }

  @override
  Widget build(BuildContext context) {
    String tr(String en, String uk) => sourceText(context, en, uk);
    String size(int bytes) => bytes < 1024 * 1024
        ? '${(bytes / 1024).toStringAsFixed(1)} KiB'
        : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
    return Scaffold(
      appBar: AppBar(title: Text(tr('Storage and data', 'Сховище й дані'))),
      body: FutureBuilder(
        future: bytes,
        builder: (context, result) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (result.data case final data?) ...[
              ListTile(
                leading: const Icon(Icons.storage_outlined),
                title: Text(tr('Local database', 'Локальна база')),
                subtitle: Text(size(data.db)),
              ),
              ListTile(
                leading: const Icon(Icons.attach_file),
                title: Text(tr('Saved attachments', 'Збережені вкладення')),
                subtitle: Text(size(data.attachments)),
              ),
            ] else if (result.hasError)
              ListTile(
                title: Text(
                  tr(
                    'Storage size is unavailable',
                    'Не вдалося виміряти розмір сховища',
                  ),
                ),
              )
            else
              const LinearProgressIndicator(),
            ListTile(
              title: Text(tr('Temporary files', 'Тимчасові файли')),
              subtitle: Text(
                tr(
                  'You can clear temporary files in Android’s app settings using Clear cache.',
                  'Тимчасові файли можна прибрати в налаштуваннях Android через «Очистити кеш».',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TransferPage extends StatelessWidget {
  const _TransferPage();

  Future<void> _export(BuildContext context, AppController app) async {
    final anchor = app.timetableAnchor;
    final plan = app.academicPlan.toJson();
    final payload = {
      'schema': 1,
      'subjects': [
        for (final subject in app.registry.subjects)
          {
            'id': subject.id,
            'name': subject.name,
            'aliases': subject.aliases,
            'color': subject.color,
            'archived': subject.archived,
          },
      ],
      'timetable': {
        for (final key in [
          'normal',
          'weekFormat',
          'profiles',
          'week',
          'lessonTypes',
          'overrides',
          'exceptions',
        ])
          if (plan.containsKey(key)) key: plan[key],
      },
      if (anchor != null)
        'parity': {
          'monday': anchor.monday.toIso8601String().substring(0, 10),
          'week': anchor.parity.name,
        },
    };
    try {
      await FilePicker.saveFile(
        fileName: 'homework-planner-academic.json',
        bytes: Uint8List.fromList(
          utf8.encode(const JsonEncoder.withIndent('  ').convert(payload)),
        ),
      );
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            sourceText(
              context,
              'Could not export academic settings.',
              'Не вдалося експортувати навчальні налаштування.',
            ),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(title: Text(tr('Import and export', 'Імпорт та експорт'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SourceLink(
            icon: Icons.upload_file_outlined,
            title: tr(
              'Import Telegram Desktop history',
              'Імпортувати історію Telegram Desktop',
            ),
            onTap: () => openSourcePage(context, const ImportPage()),
          ),
          if (app.telegramCollection != null)
            SourceLink(
              icon: Icons.forum_outlined,
              title: tr(
                'Telegram chat settings',
                'Налаштування чатів Telegram',
              ),
              onTap: () =>
                  openSourcePage(context, const TelegramManagementPage()),
            ),
          if (app.academicStore != null)
            SourceLink(
              icon: Icons.download_outlined,
              title: tr(
                'Export academic settings',
                'Експортувати навчальні налаштування',
              ),
              detail: tr(
                'Subjects, timetable, and bell schedules',
                'Предмети, розклад пар і розклад дзвінків',
              ),
              onTap: () => _export(context, app),
            ),
        ],
      ),
    );
  }
}

class _AboutPage extends StatelessWidget {
  const _AboutPage();

  @override
  Widget build(BuildContext context) {
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(title: Text(tr('About', 'Про застосунок'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListTile(
            leading: const Icon(Icons.checklist_rounded),
            title: const Text('Homework Planner'),
            subtitle: Text(
              tr(
                'Keep track of homework, class times, and assignments from your sources.',
                'Плануйте домашні завдання, стежте за розкладом і переглядайте завдання зі своїх джерел.',
              ),
            ),
          ),
          FutureBuilder(
            future: _appInfo.invokeMapMethod<String, dynamic>('version'),
            builder: (context, snapshot) => ListTile(
              title: Text(tr('Installed version', 'Встановлена версія')),
              subtitle: Text(
                snapshot.hasData
                    ? tr(
                        '${snapshot.data!['version']} · build ${snapshot.data!['build']}',
                        '${snapshot.data!['version']} · збірка ${snapshot.data!['build']}',
                      )
                    : tr('Unavailable', 'Недоступна'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
