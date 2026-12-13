import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/telegram_detection.dart';
import '../services/telegram_model.dart';
import 'academic_editors.dart';
import 'app_controller.dart';
import 'found_assignments_page.dart';
import 'sources_ui.dart';

class TelegramDetectionPage extends StatefulWidget {
  const TelegramDetectionPage({super.key});

  @override
  State<TelegramDetectionPage> createState() => _TelegramDetectionPageState();
}

class _TelegramDetectionPageState extends State<TelegramDetectionPage> {
  bool _saving = false;

  Future<void> _change(
    AppController app,
    Future<void> Function() change,
    int account,
  ) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await change();
      final service = app.telegramDetection!;
      if ((account == TelegramDetection.importAccount ||
              app.telegramCollection?.accountId == account) &&
          await service.refresh(
            account,
            timezone: app.settings.timezone,
            timetable: app.timetable,
            anchor: app.timetableAnchor,
          )) {
        await app.reload();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              sourceText(
                context,
                'Could not save the change',
                'Не вдалося зберегти зміни',
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    final service = app.telegramDetection!;
    final collection = app.telegramCollection!;
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Homework detection', 'Розпізнавання домашніх завдань')),
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([service, collection]),
        builder: (context, _) {
          final account =
              collection.accountId ?? TelegramDetection.importAccount;
          final usingModel = service.model != null;
          return FutureBuilder(
            key: ValueKey(account),
            future: _settings(service, account),
            builder: (context, data) {
              final settings = data.data;
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text(
                    usingModel
                        ? tr(
                            'The processing service checks selected chats and Telegram Desktop imports. Review each proposal before saving.',
                            'Сервіс обробки перевіряє вибрані чати та імпорт Telegram Desktop. Перевіряйте пропозиції перед збереженням.',
                          )
                        : tr(
                            'Local rules are used for this test build.',
                            'У цій тестовій збірці використовуються локальні правила.',
                          ),
                  ),
                  if (usingModel && settings != null)
                    SwitchListTile(
                      title: Text(
                        tr(
                          'Allow AI processing for Telegram',
                          'Дозволити ШІ обробляти Telegram',
                        ),
                      ),
                      subtitle: Text(
                        tr(
                          'Enable only with the relevant participants’ permission. Attachments stay on this phone.',
                          'Увімкніть лише з дозволу відповідних учасників. Вкладення залишаються на телефоні.',
                        ),
                      ),
                      value: settings.$3,
                      onChanged: _saving || !service.sourceTransferPermitted
                          ? null
                          : (enabled) => _change(
                              app,
                              () => service.setModelEnabled(enabled),
                              account,
                            ),
                    ),
                  if (usingModel && !service.sourceTransferPermitted)
                    Text(
                      tr(
                        'Sending Telegram messages for processing is paused pending confirmation of participant permissions.',
                        'Передавання повідомлень Telegram на обробку призупинено до підтвердження дозволів учасників.',
                      ),
                    ),
                  if (usingModel && service.error != null)
                    Text(
                      tr(
                        'Processing was interrupted. The messages remain queued.',
                        'Обробку перервано. Повідомлення залишилися в черзі.',
                      ),
                    ),
                  if (_saving || service.processing || !data.hasData)
                    const LinearProgressIndicator(),
                  if (settings != null) ...[
                    RadioGroup<DetectionMode>(
                      groupValue:
                          usingModel && settings.$1 == DetectionMode.automatic
                          ? DetectionMode.review
                          : settings.$1,
                      onChanged: (mode) {
                        if (mode != null && !service.processing) {
                          _change(app, () => service.setMode(mode), account);
                        }
                      },
                      child: Column(
                        children: [
                          RadioListTile(
                            value: DetectionMode.off,
                            title: Text(tr('Disabled', 'Вимкнено')),
                            subtitle: Text(
                              tr(
                                'Only collect messages.',
                                'Лише збирати повідомлення.',
                              ),
                            ),
                          ),
                          RadioListTile(
                            value: DetectionMode.review,
                            title: Text(
                              tr('Review required', 'З підтвердженням'),
                            ),
                            subtitle: Text(
                              tr(
                                'Review proposed assignments before saving. Recommended.',
                                'Перевіряти пропозиції перед збереженням. Рекомендовано.',
                              ),
                            ),
                          ),
                          if (!usingModel)
                            RadioListTile(
                              value: DetectionMode.automatic,
                              title: Text(tr('Automatic', 'Автоматично')),
                              subtitle: Text(
                                tr(
                                  'Save high-confidence assignments. Review uncertain proposals.',
                                  'Зберігати однозначні завдання. Перевіряти невизначені пропозиції.',
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      tr(
                        'Recognize homework in',
                        'Розпізнавати завдання в чатах',
                      ),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    for (final monitor in collection.monitors.where(
                      (m) => m.enabled,
                    ))
                      SwitchListTile(
                        title: Text(monitor.title),
                        value: settings.$2.containsKey(monitor.sourceId),
                        onChanged: _saving || service.processing
                            ? null
                            : (value) => _change(
                                app,
                                () => service.setSource(
                                  account,
                                  monitor.sourceId,
                                  enabled: value,
                                  includeRecent: value,
                                ),
                                account,
                              ),
                      ),
                  ],
                  if (app.academicStore != null)
                    SourceLink(
                      icon: Icons.label_outline,
                      title: tr(
                        'Subject names and aliases',
                        'Назви й скорочення предметів',
                      ),
                      onTap: () => openSourcePage(
                        context,
                        Scaffold(
                          appBar: AppBar(
                            title: Text(
                              tr('Subject registry', 'Список предметів'),
                            ),
                          ),
                          body: const AcademicSubjectsPanel(),
                        ),
                      ),
                    ),
                  SourceLink(
                    icon: Icons.playlist_add_check,
                    title: tr('Found assignments', 'Знайдені завдання'),
                    onTap: () => openSourcePage(
                      context,
                      const FoundAssignmentsPage(
                        initialSource: AssignmentSource.telegram,
                      ),
                    ),
                  ),
                  if (usingModel)
                    SourceLink(
                      icon: Icons.fact_check_outlined,
                      title: tr(
                        'Unconfirmed proposals',
                        'Непідтверджені пропозиції',
                      ),
                      onTap: () => openSourcePage(
                        context,
                        _TelegramRecheckPage(
                          service: service,
                          account: account,
                        ),
                      ),
                    ),
                  OutlinedButton.icon(
                    onPressed: _saving || service.processing
                        ? null
                        : () => _change(app, () async {}, account),
                    icon: const Icon(Icons.refresh),
                    label: Text(
                      tr(
                        'Check collected messages',
                        'Перевірити зібрані повідомлення',
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Future<(DetectionMode, Map<int, String?>, bool)> _settings(
    TelegramDetection service,
    int account,
  ) async => (
    await service.mode(),
    await service.selected(account),
    await service.modelEnabled(),
  );
}

class _TelegramRecheckPage extends StatelessWidget {
  const _TelegramRecheckPage({required this.service, required this.account});

  final TelegramDetection service;
  final int account;

  @override
  Widget build(BuildContext context) {
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Unconfirmed proposals', 'Непідтверджені пропозиції')),
      ),
      body: ListenableBuilder(
        listenable: service,
        builder: (context, _) => FutureBuilder<List<TelegramRecheckFailure>>(
          future: service.recheckFailures(account),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(
                child: Text(
                  tr(
                    'Could not load the recheck results.',
                    'Не вдалося завантажити результати повторної перевірки.',
                  ),
                ),
              );
            }
            final rows = snapshot.data;
            if (rows == null)
              return const Center(child: CircularProgressIndicator());
            if (rows.isEmpty) {
              return Center(
                child: Text(
                  tr(
                    'No unconfirmed proposals yet.',
                    'Непідтверджених пропозицій поки немає.',
                  ),
                ),
              );
            }
            return ListView.builder(
              itemCount: rows.length,
              itemBuilder: (context, index) => ListTile(
                title: Text(rows[index].title),
                subtitle: Text(
                  rows[index].unavailable
                      ? tr(
                          'Recheck could not finish.',
                          'Повторну перевірку не завершено.',
                        )
                      : tr(
                          'The original message did not confirm this proposal.',
                          'Повторна перевірка не підтвердила завдання в тексті повідомлення.',
                        ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
