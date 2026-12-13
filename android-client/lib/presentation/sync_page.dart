import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/local/sqlite_outbox_repository.dart';
import '../domain/repositories.dart';
import '../domain/source_connection.dart';
import '../l10n/generated/app_localizations.dart';
import '../services/sync_service.dart';
import '../services/telegram_detection.dart';
import 'app_controller.dart';
import 'found_assignments_page.dart';
import 'sources_ui.dart';

class _Processing {
  const _Processing(
    this.waiting,
    this.active,
    this.completed,
    this.failed,
    this.proposals,
    this.paused,
    this.last,
  );

  final int waiting, active, completed, failed, proposals, paused;
  int get retryableWaiting => waiting - paused;
  final DateTime? last;
}

Future<_Processing> _measure(AppController app) async {
  final outbox = app.outboxRepo;
  final history = outbox is SqliteOutboxRepository
      ? await outbox.statistics()
      : null;
  final counts =
      history?.counts ??
      {
        for (final state in OutboxState.values)
          state.name: app.jobs.where((job) => job.state == state).length,
      };
  final detector = app.telegramDetection;
  final dates = <DateTime>[?history?.last];
  var remaining = 0;
  var completed = 0;
  var proposals = 0;
  for (final account in {
    ?app.telegramCollection?.accountId,
    TelegramDetection.importAccount,
  }) {
    remaining += await detector?.pendingModelCount(account) ?? 0;
    final stats = await detector?.modelStatistics(account);
    completed += stats?.completed ?? 0;
    if (stats?.last case final date?) dates.add(date);
    proposals += await pendingTelegramCount(app, account);
  }
  proposals += (await app.college?.detection?.reviews())?.length ?? 0;
  proposals += (await app.college?.detection?.remoteReviews())?.length ?? 0;
  dates.sort();
  final telegramActive = detector?.processing == true && remaining > 0 ? 1 : 0;
  return _Processing(
    (counts['pending'] ?? 0) + remaining - telegramActive,
    (counts['submitted'] ?? 0) + telegramActive,
    (counts['done'] ?? 0) + completed,
    (counts['failed'] ?? 0) +
        (detector?.error != null && remaining > 0 ? 1 : 0),
    proposals,
    detector?.sourceTransferPermitted == false ? remaining : 0,
    dates.lastOrNull,
  );
}

String aiTitle(BuildContext context) =>
    sourceText(context, 'Artificial intelligence', 'Штучний інтелект');

bool aiAvailable(AppController app) =>
    app.connection?.isHealthy == true && app.connection?.llamaReachable == true;

String aiStatus(BuildContext context, AppController app) {
  if (app.checkingConnection) {
    return sourceText(context, 'Connecting…', 'Підключення…');
  }
  if (app.backendInstallation?.approvalPending == true) {
    return sourceText(context, 'Waiting for approval', 'Очікує схвалення');
  }
  if (app.backendInstallation?.approvalDenied == true) {
    return sourceText(
      context,
      'Access needs attention',
      'Потрібно відновити доступ',
    );
  }
  if (aiAvailable(app)) {
    return sourceText(context, 'Service available', 'Сервіс доступний');
  }
  return sourceText(context, 'Service unavailable', 'Сервіс недоступний');
}

String _telegramPaused(BuildContext context) => sourceText(
  context,
  'Telegram processing is paused until participant permissions are confirmed.',
  'Обробку Telegram призупинено до підтвердження дозволів учасників.',
);

class AiSettingsPage extends StatelessWidget {
  const AiSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(title: Text(aiTitle(context))),
      body: ListenableBuilder(
        listenable: Listenable.merge([app.telegramDetection, app.college]),
        builder: (context, _) => FutureBuilder(
          future: _measure(app),
          builder: (context, snapshot) {
            final stats = snapshot.data;
            final ready = aiAvailable(app);
            final active =
                app.telegramDetection?.processing == true ||
                (app.syncing && app.syncStatus.phase == SyncPhase.waiting);
            final temporary =
                app.telegramDetection?.error != null ||
                const {
                  SyncOutcome.llmUnavailable,
                  SyncOutcome.serverBusy,
                  SyncOutcome.needsAttention,
                }.contains(app.lastReport?.outcome);
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          ready
                              ? Icons.cloud_done_outlined
                              : Icons.cloud_off_outlined,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          aiStatus(context, app),
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          app.backendInstallation?.approvalPending == true
                              ? tr(
                                  'Access will activate automatically once an administrator approves this installation.',
                                  'Доступ увімкнеться автоматично після схвалення адміністратором.',
                                )
                              : app.backendInstallation?.approvalDenied == true
                              ? tr(
                                  'Contact your administrator to restore access.',
                                  'Зверніться до адміністратора для відновлення доступу.',
                                )
                              : ready
                              ? tr(
                                  'The service looks for homework in materials you have allowed it to process.',
                                  'Сервіс шукає домашні завдання в матеріалах, які ви дозволили обробляти.',
                                )
                              : tr(
                                  'You can keep using your timetable and homework. New materials stay queued for processing.',
                                  'Розклад і домашні завдання залишаються доступними. Нові матеріали зберігаються в черзі.',
                                ),
                        ),
                        if (app.backendInstallation?.approvalCode
                            case final code?) ...[
                          const SizedBox(height: 8),
                          Text(tr('Approval code', 'Код для схвалення')),
                          SelectableText(code),
                        ],
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          icon: const Icon(Icons.refresh),
                          onPressed: app.checkingConnection
                              ? null
                              : app.checkConnection,
                          label: Text(tr('Refresh status', 'Оновити статус')),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (active) ...[
                  ListTile(
                    leading: const Icon(Icons.auto_awesome),
                    title: Text(tr('Processing', 'Триває обробка')),
                  ),
                  const LinearProgressIndicator(),
                ] else if ((stats?.waiting ?? 0) > 0)
                  ListTile(
                    leading: const Icon(Icons.hourglass_empty),
                    title: Text(
                      tr('Waiting for processing', 'Очікують обробки'),
                    ),
                    subtitle: Text('${stats!.waiting}'),
                  ),
                if ((stats?.paused ?? 0) > 0)
                  ListTile(
                    leading: const Icon(Icons.pause_circle_outline),
                    title: Text(_telegramPaused(context)),
                  ),
                if (temporary)
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(tr('Temporary error', 'Тимчасова помилка')),
                    subtitle: Text(
                      tr(
                        'Processing was interrupted. Materials are still saved.',
                        'Обробку перервано. Матеріали залишаються збереженими.',
                      ),
                    ),
                  ),
                if (stats?.last case final last?)
                  ListTile(
                    leading: const Icon(Icons.history),
                    title: Text(
                      tr(
                        'Last successful processing',
                        'Остання успішна обробка',
                      ),
                    ),
                    subtitle: Text(sourceDate(context, last)),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class SyncPage extends StatelessWidget {
  const SyncPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    final l10n = AppLocalizations.of(context);
    String tr(String en, String uk) => sourceText(context, en, uk);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.synchronization)),
      body: ListenableBuilder(
        listenable: Listenable.merge([
          app.telegram,
          app.telegramCollection,
          app.telegramDetection,
          app.college,
        ]),
        builder: (context, _) => FutureBuilder(
          future: _measure(app),
          builder: (context, snapshot) {
            final telegram = app.telegram;
            final collection = app.telegramCollection;
            final college = app.college;
            final stats = snapshot.data;
            final busy = app.collectingSources || app.syncing;
            final telegramDate =
                collection?.monitors
                    .where((monitor) => monitor.enabled)
                    .map((monitor) => monitor.lastSynced)
                    .whereType<DateTime>()
                    .toList() ??
                [];
            telegramDate.sort();
            final tgStatus = telegram == null
                ? SourceConnection.unavailable
                : telegramStatus(
                    telegram,
                    syncing: collection?.syncing ?? false,
                  );
            final websiteStatus =
                college?.status ?? SourceConnection.unavailable;
            String collectionStatus(SourceConnection status, DateTime? last) =>
                [
                  sourceStatus(context, status),
                  if (last != null) sourceDate(context, last),
                ].join('\n');
            final retryable =
                (stats?.failed ?? 0) > 0 ||
                (stats?.retryableWaiting ?? 0) > 0 ||
                (stats?.active ?? 0) > 0 ||
                app.collectionInterrupted;
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        title: Text(
                          tr('Source collection', 'Збір матеріалів'),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      ListTile(
                        leading: const Icon(Icons.send_outlined),
                        title: const Text('Telegram'),
                        subtitle: Text(
                          collectionStatus(tgStatus, telegramDate.lastOrNull),
                        ),
                      ),
                      ListTile(
                        leading: const Icon(Icons.school_outlined),
                        title: const Text('LCloud'),
                        subtitle: Text(
                          collectionStatus(
                            websiteStatus,
                            college?.lastSuccessfulSync,
                          ),
                        ),
                      ),
                      if (app.collectionInterrupted ||
                          collection?.error != null)
                        ListTile(
                          leading: const Icon(Icons.info_outline),
                          title: Text(
                            tr(
                              'Some sources could not sync',
                              'Не вдалося оновити деякі джерела',
                            ),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FilledButton.icon(
                            icon: const Icon(Icons.sync),
                            onPressed: busy ? null : app.synchronizeSources,
                            label: Text(
                              tr(
                                'Synchronize sources',
                                'Синхронізувати джерела',
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (app.collectingSources)
                        const LinearProgressIndicator(),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        title: Text(
                          tr('Homework recognition', 'Пошук домашніх завдань'),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        subtitle: Text(aiStatus(context, app)),
                      ),
                      if (stats != null) ...[
                        _Count(
                          tr('Waiting', 'Очікують'),
                          stats.waiting,
                          Icons.hourglass_empty,
                        ),
                        _Count(
                          tr(
                            'Submitted or processing',
                            'Надіслані або в обробці',
                          ),
                          stats.active,
                          Icons.sync,
                        ),
                        _Count(
                          tr('Completed', 'Завершені'),
                          stats.completed,
                          Icons.check_circle_outline,
                        ),
                        _Count(
                          tr('Need attention', 'Потребують уваги'),
                          stats.failed,
                          Icons.error_outline,
                        ),
                        _Count(
                          tr('Awaiting confirmation', 'Очікують підтвердження'),
                          stats.proposals,
                          Icons.playlist_add_check,
                          onTap: () => openSourcePage(
                            context,
                            const FoundAssignmentsPage(),
                          ),
                        ),
                      ] else if (snapshot.hasError)
                        ListTile(
                          title: Text(
                            tr(
                              'Could not read the queue',
                              'Не вдалося прочитати чергу',
                            ),
                          ),
                        )
                      else
                        const LinearProgressIndicator(),
                      if ((stats?.paused ?? 0) > 0)
                        ListTile(
                          leading: const Icon(Icons.pause_circle_outline),
                          title: Text(_telegramPaused(context)),
                        ),
                      if (!aiAvailable(app) &&
                          (stats?.retryableWaiting ?? 0) > 0)
                        ListTile(
                          title: Text(
                            tr(
                              'The queue is saved and will resume when the service reconnects.',
                              'Чергу збережено. Обробка відновиться після відновлення зв’язку.',
                            ),
                          ),
                        ),
                      if (retryable)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton(
                              onPressed: busy
                                  ? null
                                  : app.collectionInterrupted
                                  ? app.synchronizeSources
                                  : app.retryProcessing,
                              child: Text(
                                tr('Retry operations', 'Повторити операції'),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Count extends StatelessWidget {
  const _Count(this.title, this.value, this.icon, {this.onTap});
  final String title;
  final int value;
  final IconData icon;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    trailing: Text('$value'),
    onTap: onTap,
  );
}
