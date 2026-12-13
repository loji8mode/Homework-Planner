import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/telegram_account.dart';
import '../services/telegram_collection.dart';
import 'academic_editors.dart';
import 'app_controller.dart';
import 'found_assignments_page.dart';
import 'sources_ui.dart';
import 'telegram_detection_page.dart';
import 'telegram_inbox_page.dart';
import 'telegram_page.dart';

class TelegramManagementPage extends StatefulWidget {
  const TelegramManagementPage({super.key, this.startAuth = false});
  final bool startAuth;

  @override
  State<TelegramManagementPage> createState() => _TelegramManagementPageState();
}

class _TelegramManagementPageState extends State<TelegramManagementPage> {
  String? _summary;

  @override
  void initState() {
    super.initState();
    if (widget.startAuth) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _authorize();
      });
    }
  }

  Future<void> _authorize() async {
    final app = context.read<AppController>();
    final account = app.telegram!;
    if (account.authorized) return;
    if (account.configured &&
        (account.signedOut || account.state == TelegramAuth.offline)) {
      await account.connect();
    }
    if (mounted) {
      await openSourcePage(context, TelegramAccountPage(account: account));
    }
  }

  Future<void> _sync(AppController app, TelegramCollection collection) async {
    int messages() =>
        collection.monitors.fold(0, (count, chat) => count + chat.count);
    final start = messages();
    final id = collection.accountId;
    final proposals = await pendingTelegramCount(app, id);
    if (!mounted) return;
    setState(() => _summary = null);
    await collection.refresh();
    final pending = await pendingTelegramCount(app, collection.accountId);
    if (!mounted || id != collection.accountId) return;
    final newMessages = messages() - start;
    final newProposals = pending - proposals;
    setState(
      () => _summary = sourceText(
        context,
        'Telegram updated · $newMessages added messages · $newProposals net new proposals',
        'Telegram оновлено · додано повідомлень $newMessages · зміна кількості пропозицій $newProposals',
      ),
    );
  }

  Future<void> _logout(TelegramAccount account) async {
    final action = sourceText(context, 'Log out', 'Вийти з акаунта');
    if (!await confirmSourceAction(
          context,
          action,
          sourceText(
            context,
            'Stop collecting from this Telegram account on this phone? Your saved homework and app settings are kept.',
            'Припинити збір із цього акаунта Telegram на телефоні? Збережені завдання й налаштування залишаться.',
          ),
          action,
        ) ||
        !mounted) {
      return;
    }
    setState(() => _summary = null);
    await account.logout();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    final account = app.telegram!;
    final collection = app.telegramCollection!;
    return Scaffold(
      appBar: AppBar(title: const Text('Telegram')),
      body: ListenableBuilder(
        listenable: Listenable.merge([account, collection]),
        builder: (context, _) {
          final ready = account.authorized;
          final dates =
              collection.monitors
                  .where((m) => m.enabled)
                  .map((m) => m.lastSynced)
                  .whereType<DateTime>()
                  .toList()
                ..sort();
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SourceHeading(
                        title: account.displayName ?? 'Telegram',
                        icon: Icons.send_rounded,
                        avatar: account.avatarPath == null
                            ? null
                            : FileImage(File(account.avatarPath!)),
                        status: telegramStatus(
                          account,
                          syncing: collection.syncing,
                        ),
                      ),
                      if (ready) ...[
                        const SizedBox(height: 8),
                        Text(sourceDate(context, dates.lastOrNull)),
                      ],
                      if (collection.syncing || account.disconnecting)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const LinearProgressIndicator(),
                              Text(
                                sourceText(
                                  context,
                                  'Collecting and checking Telegram messages…',
                                  'Збираємо й перевіряємо повідомлення Telegram…',
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (_summary case final result?)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(result),
                        ),
                      if (collection.error != null || account.error != null)
                        Text(
                          sourceText(
                            context,
                            'The Telegram operation could not finish. Try again.',
                            'Не вдалося завершити дію в Telegram. Спробуйте ще раз.',
                          ),
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        onPressed: collection.syncing || account.busy
                            ? null
                            : (ready
                                  ? () => _sync(app, collection)
                                  : _authorize),
                        icon: Icon(ready ? Icons.sync : Icons.login),
                        label: Text(
                          ready
                              ? sourceText(
                                  context,
                                  'Sync Telegram',
                                  'Синхронізувати Telegram',
                                )
                              : sourceText(context, 'Connect', 'Підключити'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SourceLink(
                icon: Icons.forum_outlined,
                title: sourceText(context, 'Monitored chats', 'Вибрані чати'),
                onTap: !ready
                    ? null
                    : () => openSourcePage(
                        context,
                        TelegramChatsPage(
                          account: account,
                          collection: collection,
                        ),
                      ),
              ),
              SourceLink(
                icon: Icons.inbox_outlined,
                title: sourceText(
                  context,
                  'Collected messages',
                  'Зібрані повідомлення',
                ),
                onTap: app.telegramInbox == null
                    ? null
                    : () => openSourcePage(context, const TelegramInboxPage()),
              ),
              SourceLink(
                icon: Icons.rule,
                title: sourceText(
                  context,
                  'Homework detection',
                  'Розпізнавання домашніх завдань',
                ),
                onTap: app.telegramDetection == null
                    ? null
                    : () => openSourcePage(
                        context,
                        const TelegramDetectionPage(),
                      ),
              ),
              SourceLink(
                icon: Icons.playlist_add_check,
                title: sourceText(
                  context,
                  'Found assignments',
                  'Знайдені завдання',
                ),
                onTap: () => openSourcePage(
                  context,
                  const FoundAssignmentsPage(
                    initialSource: AssignmentSource.telegram,
                  ),
                ),
              ),
              SourceLink(
                icon: Icons.tune,
                title: sourceText(
                  context,
                  'Advanced settings',
                  'Додаткові налаштування',
                ),
                onTap: () => openSourcePage(
                  context,
                  TelegramAccountPage(
                    account: account,
                    collection: collection,
                    advanced: true,
                  ),
                ),
              ),
              if (ready && collection.accountId != null)
                _TelegramHistoryRange(
                  collection: collection,
                  account: collection.accountId!,
                ),
              if (ready)
                ListTile(
                  leading: const Icon(Icons.logout),
                  title: Text(
                    sourceText(context, 'Log out', 'Вийти з акаунта'),
                  ),
                  onTap: account.busy ? null : () => _logout(account),
                ),
            ],
          );
        },
      ),
    );
  }
}

class TelegramChatSettingsPage extends StatelessWidget {
  const TelegramChatSettingsPage({
    super.key,
    required this.chat,
    required this.collection,
  });
  final TelegramChat chat;
  final TelegramCollection collection;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    return ListenableBuilder(
      listenable: collection,
      builder: (context, _) {
        final account = collection.accountId;
        final monitor = collection.monitors
            .where((m) => m.chatId == chat.id)
            .firstOrNull;
        final key = 'telegram:tdlib:$account:${chat.id}';
        return FutureBuilder<Map<int, String?>>(
          future: account == null
              ? null
              : app.telegramDetection?.selected(account),
          builder: (context, data) {
            final legacy = monitor == null
                ? null
                : data.data?[monitor.sourceId];
            final subject = app.registry.match(legacy, sources: [key]);
            final taskCount = app.tasks
                .where(
                  (task) => task.sources.any(
                    (ref) => ref.chatId == 'tdlib:$account:${chat.id}',
                  ),
                )
                .length;
            return Scaffold(
              appBar: AppBar(title: Text(chat.title)),
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  SwitchListTile(
                    title: Text(
                      sourceText(
                        context,
                        'Monitor this chat',
                        'Збирати повідомлення з чату',
                      ),
                    ),
                    value: monitor?.enabled == true,
                    onChanged: account == null || chat.kind == 'Channel'
                        ? null
                        : (enabled) => collection.monitor(chat, enabled),
                  ),
                  SourceLink(
                    icon: Icons.label_outline,
                    title: sourceText(
                      context,
                      'Assigned subject',
                      'Відповідний предмет',
                    ),
                    detail:
                        subject?.name ??
                        legacy ??
                        sourceText(
                          context,
                          'No fixed subject',
                          'Без фіксованого предмета',
                        ),
                    onTap:
                        account == null ||
                            monitor?.enabled != true ||
                            app.academicStore == null
                        ? null
                        : () async {
                            final selected = await chooseAcademicSubject(
                              context,
                              selected: subject?.id,
                            );
                            if (selected == null ||
                                !context.mounted ||
                                account != collection.accountId) {
                              return;
                            }
                            await app.mapSourceSubject(key, selected.id);
                            if (data.data?.containsKey(monitor!.sourceId) ==
                                true) {
                              await app.telegramDetection?.setSource(
                                account,
                                monitor!.sourceId,
                                enabled: true,
                                includeRecent: true,
                              );
                            }
                          },
                  ),
                  if (monitor != null) ...[
                    SwitchListTile(
                      title: Text(
                        sourceText(
                          context,
                          'Collect attachments',
                          'Збирати вкладення',
                        ),
                      ),
                      value: monitor.downloadFiles,
                      onChanged: monitor.enabled && account != null
                          ? (value) => collection.downloadFiles(monitor, value)
                          : null,
                    ),
                    FutureBuilder<int>(
                      future: collection.attachmentLimit(monitor.sourceId),
                      builder: (context, snapshot) => ListTile(
                        leading: const Icon(Icons.data_usage),
                        title: Text(
                          sourceText(
                            context,
                            'Attachment size limit',
                            'Максимальний розмір вкладення',
                          ),
                        ),
                        trailing: DropdownButton<int>(
                          value: snapshot.data == null
                              ? null
                              : snapshot.data! ~/ (1024 * 1024),
                          items: [
                            DropdownMenuItem(
                              value: 0,
                              child: Text(sourceText(context, 'Any size', 'Будь-який')),
                            ),
                            for (final size in [1, 5, 10, 20])
                              DropdownMenuItem(
                                value: size,
                                child: Text(
                                  sourceText(context, '$size MB', '$size МБ'),
                                ),
                              ),
                          ],
                          onChanged: account == null || !monitor.enabled
                              ? null
                              : (size) {
                                  if (size != null) {
                                    collection.setAttachmentLimit(
                                      monitor,
                                      size * 1024 * 1024,
                                    );
                                  }
                                },
                        ),
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.schedule),
                      title: Text(sourceDate(context, monitor.lastSynced)),
                      subtitle: monitor.error == null
                          ? null
                          : Text(
                              sourceText(
                                context,
                                'Update interrupted',
                                'Оновлення перервано',
                              ),
                            ),
                    ),
                    SourceLink(
                      icon: Icons.inbox_outlined,
                      title: sourceText(
                        context,
                        'Messages · ${monitor.count}',
                        'Повідомлення · ${monitor.count}',
                      ),
                      detail: sourceText(
                        context,
                        'Homework · $taskCount',
                        'Завдання · $taskCount',
                      ),
                      onTap: () => openSourcePage(
                        context,
                        TelegramInboxPage(sourceId: monitor.sourceId),
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _TelegramHistoryRange extends StatefulWidget {
  const _TelegramHistoryRange({
    required this.collection,
    required this.account,
  });
  final TelegramCollection collection;
  final int account;
  @override
  State<_TelegramHistoryRange> createState() => _TelegramHistoryRangeState();
}

class _TelegramHistoryRangeState extends State<_TelegramHistoryRange> {
  late Future<DateTime?> _saved = widget.collection.inbox.historyStart(
    widget.account,
  );

  @override
  void didUpdateWidget(covariant _TelegramHistoryRange oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account != widget.account) {
      _saved = widget.collection.inbox.historyStart(widget.account);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _saved,
    builder: (context, snapshot) {
      final date = snapshot.data;
      return ListTile(
        leading: const Icon(Icons.date_range_outlined),
        title: Text(
          sourceText(context, 'Initial history', 'Початкова історія'),
        ),
        subtitle: Text(
          date == null
              ? sourceText(
                  context,
                  'All available history for newly selected chats',
                  'Вся доступна історія для щойно вибраних чатів',
                )
              : MaterialLocalizations.of(context).formatMediumDate(date),
        ),
        trailing: date == null
            ? null
            : IconButton(
                icon: const Icon(Icons.restart_alt),
                tooltip: sourceText(
                  context,
                  'Use all available history',
                  'Використати всю доступну історію',
                ),
                onPressed: () => _set(null),
              ),
        onTap: () async {
          final today = DateUtils.dateOnly(DateTime.now());
          final oldest = DateTime(1970);
          final value = await showDatePicker(
            context: context,
            firstDate: oldest,
            lastDate: today,
            initialDate: date == null || date.isBefore(oldest)
                ? today.subtract(const Duration(days: 7))
                : date,
          );
          if (value != null && mounted) await _set(value);
        },
      );
    },
  );

  Future<void> _set(DateTime? date) async {
    if (widget.collection.accountId != widget.account) return;
    await widget.collection.inbox.setHistoryStart(widget.account, date);
    if (mounted) {
      setState(
        () => _saved = widget.collection.inbox.historyStart(widget.account),
      );
    }
  }
}
