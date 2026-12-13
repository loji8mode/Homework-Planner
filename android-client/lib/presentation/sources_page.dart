import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../domain/college.dart';
import '../domain/source_connection.dart';
import '../l10n/generated/app_localizations.dart';
import 'app_controller.dart';
import 'college_page.dart';
import 'found_assignments_page.dart';
import 'import_page.dart';
import 'sources_ui.dart';
import 'telegram_management_page.dart';

class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key});

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  bool _checked = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_checked) return;
    _checked = true;
    final service = context.read<AppController>().college;
    if (service != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && service.status == SourceConnection.disconnected) {
          unawaited(service.probe());
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    final telegram = app.telegram;
    final college = app.college;
    final collection = app.telegramCollection;
    return Scaffold(
      appBar: AppBar(title: Text(AppLocalizations.of(context).navSources)),
      body: ListenableBuilder(
        listenable: Listenable.merge([
          telegram,
          collection,
          app.telegramDetection,
          college,
        ]),
        builder: (context, _) {
          final id = collection?.accountId;
          final monitors =
              collection?.monitors.where((row) => row.enabled).toList() ?? [];
          final telegramTasks = id == null
              ? 0
              : app.tasks
                    .where(
                      (task) => task.sources.any(
                        (source) =>
                            source.chatId?.startsWith('tdlib:$id:') == true,
                      ),
                    )
                    .length;
          final dates =
              monitors.map((m) => m.lastSynced).whereType<DateTime>().toList()
                ..sort();
          final collegeStatus = college?.status ?? SourceConnection.unavailable;
          final connected = telegram != null && telegram.authorized;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              if (telegram != null)
                FutureBuilder<int>(
                  future: pendingTelegramCount(app, id),
                  builder: (context, count) => _SourceCard(
                    title: 'Telegram',
                    icon: Icons.send_rounded,
                    detail: telegram.displayName,
                    status: telegramStatus(
                      telegram,
                      syncing: collection?.syncing ?? false,
                    ),
                    summary: connected
                        ? (monitors.length, telegramTasks, count.data)
                        : null,
                    lastSync: dates.lastOrNull,
                    error:
                        collection?.error != null ||
                        monitors.any((row) => row.error != null),
                    action: () => openSourcePage(
                      context,
                      TelegramManagementPage(startAuth: !connected),
                    ),
                  ),
                ),
              if (college != null)
                FutureBuilder<({int count, int proposals, String profile})>(
                  future: collegeSourceCounts(college),
                  builder: (context, counts) {
                    final stats = counts.data;
                    final homework = stats == null
                        ? 0
                        : app.tasks
                              .where(
                                (task) => task.sources.any(
                                  (source) =>
                                      source.siteId == collegeOrigin.host &&
                                      collegeProfile(source.pageKey) ==
                                          stats.profile,
                                ),
                              )
                              .length;
                    return _SourceCard(
                      title: sourceText(
                        context,
                        'College website',
                        'Сайт коледжу',
                      ),
                      icon: Icons.school_outlined,
                      detail: collegeOrigin.host,
                      status: collegeStatus,
                      summary:
                          stats != null &&
                              const {
                                SourceConnection.connected,
                                SourceConnection.synchronizing,
                              }.contains(collegeStatus)
                          ? (stats.count, homework, stats.proposals)
                          : null,
                      lastSync: college.lastSuccessfulSync,
                      error: college.lastRefresh?.notices.isNotEmpty ?? false,
                      action: () => openSourcePage(
                        context,
                        CollegeSourcesPage(
                          service: college,
                          startAuth: !const {
                            SourceConnection.connected,
                            SourceConnection.synchronizing,
                            SourceConnection.connecting,
                          }.contains(collegeStatus),
                        ),
                      ),
                    );
                  },
                ),
              const SizedBox(height: 12),
              SourceLink(
                icon: Icons.playlist_add_check,
                title: sourceText(
                  context,
                  'Found assignments',
                  'Знайдені завдання',
                ),
                detail: sourceText(
                  context,
                  'Review homework proposals',
                  'Перевірити пропозиції домашніх завдань',
                ),
                onTap: () =>
                    openSourcePage(context, const FoundAssignmentsPage()),
              ),
              SourceLink(
                icon: Icons.upload_file_outlined,
                title: sourceText(
                  context,
                  'Import from file',
                  'Імпорт із файлу',
                ),
                detail: 'Telegram Desktop',
                onTap: () => openSourcePage(context, const ImportPage()),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({
    required this.title,
    required this.icon,
    required this.status,
    required this.action,
    this.detail,
    this.summary,
    this.lastSync,
    this.error = false,
  });
  final String title;
  final IconData icon;
  final SourceConnection status;
  final VoidCallback action;
  final String? detail;
  final (int, int, int?)? summary;
  final DateTime? lastSync;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final busy =
        status == SourceConnection.synchronizing ||
        status == SourceConnection.connecting;
    final manage =
        status == SourceConnection.connected ||
        status == SourceConnection.synchronizing;
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SourceHeading(
              title: title,
              icon: icon,
              status: status,
              detail: detail,
            ),
            if (summary case (
              final monitored,
              final tasks,
              final proposals,
            )) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  Chip(label: Text(sourceText(context, 'Selected $monitored', 'Вибрано $monitored'))),
                  Chip(label: Text(sourceText(context, 'Homework $tasks', 'Завдань $tasks'))),
                  if (proposals != null)
                    Chip(label: Text(sourceText(context, 'To review $proposals', 'До перевірки $proposals'))),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                sourceDate(context, lastSync),
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (error && !busy) ...[
              const SizedBox(height: 6),
              Text(
                sourceText(
                  context,
                  'Some items could not be updated',
                  'Деякі дані не вдалося оновити',
                ),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
            if (busy)
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: LinearProgressIndicator(),
              ),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: action,
              child: Text(
                manage
                    ? sourceText(context, 'Manage', 'Керувати')
                    : sourceText(context, 'Connect', 'Підключити'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
