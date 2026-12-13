import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../domain/date_utils.dart';
import '../domain/telegram_inbox.dart';
import '../services/telegram_collection.dart';
import 'academic_editors.dart';
import 'app_controller.dart';
import 'task_detail_page.dart';
import 'sources_ui.dart';

class TelegramInboxPage extends StatefulWidget {
  const TelegramInboxPage({super.key, this.sourceId, this.importsOnly = false});

  final int? sourceId;
  final bool importsOnly;

  @override
  State<TelegramInboxPage> createState() => _TelegramInboxPageState();
}

class _TelegramInboxPageState extends State<TelegramInboxPage> {
  final _messages = <InboxMessage>[];
  bool _loading = false;
  bool _more = true;
  bool _filesOnly = false;
  bool _homeworkOnly = false;
  int? _source;
  DateTimeRange? _range;
  bool _failed = false;
  String _query = '';
  int _generation = 0;
  late final TelegramCollection? _collection;
  int? _account;

  @override
  void initState() {
    super.initState();
    _collection = context.read<AppController>().telegramCollection;
    _account = _collection?.accountId;
    if (!widget.importsOnly) _collection?.addListener(_accountChanged);
    unawaited(_load(reset: true));
  }

  @override
  void dispose() {
    _collection?.removeListener(_accountChanged);
    super.dispose();
  }

  void _accountChanged() {
    if (_account == _collection?.accountId) return;
    setState(() {
      _generation++;
      _account = _collection?.accountId;
      _messages.clear();
      _source = null;
      _loading = false;
    });
    unawaited(_load(reset: true));
  }

  Future<void> _load({bool reset = false, bool sync = false}) async {
    if (_loading) return;
    final controller = context.read<AppController>();
    final generation = _generation;
    final inbox = controller.telegramInbox!;
    final collection = controller.telegramCollection;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      if (sync) await collection?.refresh();
      final list = await inbox.messages(
        account: widget.importsOnly ? null : collection?.accountId,
        sourceId: widget.sourceId ?? _source,
        includeImports: widget.importsOnly,
        filesOnly: _filesOnly,
        homeworkOnly: _homeworkOnly,
        start: _range?.start,
        endExclusive: _range == null
            ? null
            : DateTime(
                _range!.end.year,
                _range!.end.month,
                _range!.end.day + 1,
              ),
        offset: reset ? 0 : _messages.length,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        if (reset) _messages.clear();
        _messages.addAll(list);
        _more = list.length == 50;
      });
    } catch (_) {
      if (mounted && generation == _generation) setState(() => _failed = true);
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  bool _matches(InboxMessage message) {
    if (_filesOnly && message.attachments.isEmpty) return false;
    final searchable = [
      message.chatTitle,
      message.text,
      message.replyContext ?? '',
      ...message.attachments.map((a) => a.filename),
    ].join('\n').toLowerCase();
    return _query.split(RegExp(r'\s+')).every(searchable.contains);
  }

  @override
  Widget build(BuildContext context) {
    final matches = _messages.where(_matches).toList();
    final app = context.watch<AppController>();
    final chats = widget.importsOnly
        ? {
            for (final row in app.sources)
              if (row.source.type == 'telegram' && row.source.id != null)
                row.source.id!: row.source.displayName,
          }
        : {
            for (final monitor in app.telegramCollection?.monitors ?? [])
              monitor.sourceId: monitor.title,
          };
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.importsOnly
              ? tr('Imported messages', 'Імпортовані повідомлення')
              : tr('Collected messages', 'Зібрані повідомлення'),
        ),
        actions: [
          IconButton(
            tooltip: tr('Refresh', 'Оновити'),
            onPressed: _loading
                ? null
                : () => _load(reset: true, sync: !widget.importsOnly),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: TextField(
              decoration: InputDecoration(
                labelText: tr(
                  'Search loaded messages',
                  'Пошук серед завантажених повідомлень',
                ),
                prefixIcon: const Icon(Icons.search),
              ),
              enableIMEPersonalizedLearning: false,
              onChanged: (value) =>
                  setState(() => _query = value.trim().toLowerCase()),
            ),
          ),
          if (widget.sourceId == null && chats.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: DropdownMenu<int>(
                initialSelection: _source ?? 0,
                expandedInsets: EdgeInsets.zero,
                enabled: !_loading,
                label: Text(tr('Chat', 'Чат')),
                dropdownMenuEntries: [
                  DropdownMenuEntry(
                    value: 0,
                    label: tr('All chats', 'Усі чати'),
                  ),
                  for (final chat in chats.entries)
                    DropdownMenuEntry(value: chat.key, label: chat.value),
                ],
                onSelected: (value) {
                  setState(() => _source = value == 0 ? null : value);
                  _load(reset: true);
                },
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 8,
              children: [
                FilterChip(
                  label: Text(tr('Has attachments', 'Є вкладення')),
                  selected: _filesOnly,
                  onSelected: _loading
                      ? null
                      : (value) {
                          setState(() => _filesOnly = value);
                          _load(reset: true);
                        },
                ),
                FilterChip(
                  label: Text(tr('Linked homework', 'Пов’язана домашка')),
                  selected: _homeworkOnly,
                  onSelected: _loading
                      ? null
                      : (value) {
                          setState(() => _homeworkOnly = value);
                          _load(reset: true);
                        },
                ),
                InputChip(
                  label: Text(
                    _range == null
                        ? tr('Date range', 'Період')
                        : '${formatIsoDate(_range!.start)} – ${formatIsoDate(_range!.end)}',
                  ),
                  onDeleted: _range == null || _loading
                      ? null
                      : () {
                          setState(() => _range = null);
                          _load(reset: true);
                        },
                  onPressed: _loading
                      ? null
                      : () async {
                          final picked = await showDateRangePicker(
                            context: context,
                            firstDate: DateTime(2000),
                            lastDate: DateTime.now(),
                            initialDateRange: _range,
                          );
                          if (picked == null || !mounted) return;
                          setState(() => _range = picked);
                          _load(reset: true);
                        },
                ),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_failed)
            Text(
              tr(
                'Could not load messages. Refresh to retry.',
                'Не вдалося завантажити повідомлення. Оновіть список.',
              ),
            ),
          Expanded(
            child: ListView.builder(
              itemCount: matches.length + 1,
              itemBuilder: (context, index) {
                if (index == matches.length) {
                  return Column(
                    children: [
                      if (matches.isEmpty && !_loading)
                        Text(
                          _messages.isEmpty
                              ? tr(
                                  'No messages collected yet.',
                                  'Ще немає зібраних повідомлень.',
                                )
                              : tr(
                                  'No loaded messages match.',
                                  'Серед завантажених повідомлень збігів немає.',
                                ),
                        ),
                      if (_more && !_loading)
                        TextButton(
                          onPressed: _load,
                          child: Text(
                            tr(
                              'Load older messages',
                              'Завантажити старіші повідомлення',
                            ),
                          ),
                        ),
                    ],
                  );
                }
                final message = matches[index];
                final date = formatIsoDate(message.sentAt.toLocal());
                final dateChanged =
                    index == 0 ||
                    date != formatIsoDate(matches[index - 1].sentAt.toLocal());
                final time = MaterialLocalizations.of(context).formatTimeOfDay(
                  TimeOfDay.fromDateTime(message.sentAt.toLocal()),
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (dateChanged)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 12, 2),
                        child: Text(
                          date,
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                      ),
                    ListTile(
                      leading: const Icon(Icons.chat_bubble_outline),
                      title: Text(
                        message.text.isEmpty
                            ? message.attachments.firstOrNull?.filename ??
                                  tr(
                                    'Telegram message',
                                    'Повідомлення Telegram',
                                  )
                            : message.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${message.chatTitle} · $time'
                        '${message.edited ? tr(' · edited', ' · змінено') : ''}',
                      ),
                      trailing: message.attachments.isEmpty
                          ? null
                          : const Icon(Icons.attach_file),
                      onTap: () => Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => _InboxMessagePage(message: message),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _InboxMessagePage extends StatefulWidget {
  const _InboxMessagePage({required this.message});

  final InboxMessage message;

  @override
  State<_InboxMessagePage> createState() => _InboxMessagePageState();
}

class _InboxMessagePageState extends State<_InboxMessagePage> {
  late InboxMessage message = widget.message;
  bool _downloading = false;
  late final _original = context
      .read<AppController>()
      .telegramCollection
      ?.originalLink(message);

  Future<void> _download(int id) async {
    final collection = context.read<AppController>().telegramCollection;
    setState(() => _downloading = true);
    String? key;
    try {
      key = await collection?.downloadAttachment(message, id);
    } on Exception {
      // Keep the item available for a manual retry.
    }
    if (!mounted) return;
    setState(() {
      _downloading = false;
      if (key != null) message = message.withRetainedAttachment(id, key);
    });
    if (key == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            sourceText(
              context,
              'Download unavailable. Wait for sync to finish, then retry.',
              'Завантаження недоступне. Дочекайтеся завершення синхронізації й повторіть.',
            ),
          ),
        ),
      );
    }
  }

  Future<int?> _attachmentSize(AppController app, String? key) async {
    if (key == null) return null;
    try {
      return await app.importService.attachmentStore.file(key).length();
    } catch (_) {
      return null;
    }
  }

  String _formatBytes(BuildContext context, int bytes) {
    final kb = bytes / 1024;
    return kb < 1024
        ? sourceText(
            context,
            '${kb.toStringAsFixed(1)} KB',
            '${kb.toStringAsFixed(1)} КБ',
          )
        : sourceText(
            context,
            '${(kb / 1024).toStringAsFixed(1)} MB',
            '${(kb / 1024).toStringAsFixed(1)} МБ',
          );
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.read<AppController>();
    return Scaffold(
      appBar: AppBar(title: Text(message.chatTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            '${formatIsoDate(message.sentAt)}${message.edited ? ' · edited' : ''}',
          ),
          if (message.replyTo != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  message.replyContext?.isNotEmpty == true
                      ? sourceText(
                          context,
                          'Replying to\n${message.replyContext}',
                          'Відповідь на\n${message.replyContext}',
                        )
                      : sourceText(
                          context,
                          'Reply to message',
                          'Відповідь на повідомлення',
                        ),
                ),
              ),
            ),
          if (message.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: SelectableText(message.text),
            ),
          for (final file in message.attachments)
            ListTile(
              leading: const Icon(Icons.attach_file),
              title: Text(file.filename),
              subtitle: FutureBuilder<int?>(
                future: _attachmentSize(controller, file.storageKey),
                builder: (context, snapshot) => Text(
                  [
                    ?file.mimeType,
                    if (snapshot.data case final bytes?)
                      _formatBytes(context, bytes)
                    else if (snapshot.connectionState == ConnectionState.done)
                      sourceText(
                        context,
                        'Original file unavailable',
                        'Оригінал файлу недоступний',
                      ),
                  ].join(' · '),
                ),
              ),
              trailing:
                  file.storageKey == null &&
                      (controller.telegramCollection?.monitors.any(
                            (source) =>
                                source.sourceId == message.sourceId &&
                                source.enabled,
                          ) ??
                          false)
                  ? IconButton(
                      tooltip: sourceText(
                        context,
                        'Download this attachment',
                        'Завантажити вкладення',
                      ),
                      icon: const Icon(Icons.download),
                      onPressed: _downloading ? null : () => _download(file.id),
                    )
                  : null,
              onTap: file.storageKey == null
                  ? null
                  : () => openManagedAttachment(
                      context,
                      controller.importService.attachmentStore,
                      file.storageKey!,
                    ),
            ),
          FutureBuilder<Uri?>(
            future: _original,
            builder: (context, snapshot) {
              final original = snapshot.data;
              if (original == null) return const SizedBox.shrink();
              return OutlinedButton.icon(
                onPressed: () async {
                  try {
                    await const MethodChannel('homework_planner/source_links')
                        .invokeMethod<void>('telegram', original.toString());
                  } on PlatformException {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            sourceText(
                              context,
                              'Could not open Telegram',
                              'Не вдалося відкрити Telegram',
                            ),
                          ),
                        ),
                      );
                    }
                  }
                },
                icon: const Icon(Icons.open_in_new),
                label: Text(
                  sourceText(
                    context,
                    'Open original in Telegram',
                    'Відкрити оригінал у Telegram',
                  ),
                ),
              );
            },
          ),
          FilledButton.icon(
            icon: const Icon(Icons.add_task),
            label: Text(
              sourceText(
                context,
                'Create homework task',
                'Створити домашнє завдання',
              ),
            ),
            onPressed: () async {
              final created = await Navigator.push<bool>(
                context,
                MaterialPageRoute(
                  builder: (_) => _InboxTaskPage(message: message),
                ),
              );
              if (context.mounted && created == true) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      sourceText(
                        context,
                        'Homework task created.',
                        'Домашнє завдання створено.',
                      ),
                    ),
                  ),
                );
              }
            },
          ),
        ],
      ),
    );
  }
}

class _InboxTaskPage extends StatefulWidget {
  const _InboxTaskPage({required this.message});

  final InboxMessage message;

  @override
  State<_InboxTaskPage> createState() => _InboxTaskPageState();
}

class _InboxTaskPageState extends State<_InboxTaskPage> {
  final _form = GlobalKey<FormState>();
  final _title = TextEditingController();
  String? _subject;
  SubjectChoice? _subjectChoice;
  late final _description = TextEditingController(text: widget.message.text);
  late final _files = {
    for (final file in widget.message.attachments)
      if (file.storageKey != null) file.id,
  };
  DateTime? _date;
  bool _saving = false;

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      final subject = _subject?.trim() ?? '';
      final description = _description.text.trim();
      await context.read<AppController>().createInboxTask(
        widget.message,
        title: _title.text.trim(),
        subject: subject.isEmpty ? null : subject,
        subjectChoice: _subjectChoice,
        description: description.isEmpty ? null : description,
        deadline: _date == null ? null : formatIsoDate(_date!),
        attachmentIds: _files,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            sourceText(
              context,
              'Could not save the homework task.',
              'Не вдалося зберегти домашнє завдання.',
            ),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        sourceText(context, 'New homework task', 'Нове домашнє завдання'),
      ),
    ),
    body: Form(
      key: _form,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextFormField(
            controller: _title,
            decoration: InputDecoration(
              labelText: sourceText(context, 'Title', 'Назва'),
            ),
            validator: (text) => text?.trim().isNotEmpty == true
                ? null
                : sourceText(context, 'Enter a title.', 'Введіть назву.'),
          ),
          AcademicSubjectField(
            subject: _subject,
            id: _subjectChoice?.id,
            onTextChanged: (value) => _subject = value,
            onSelected: (choice) => setState(() {
              _subjectChoice = choice;
              _subject = context
                  .read<AppController>()
                  .registry
                  .byId[choice.id]
                  ?.name;
            }),
          ),
          TextFormField(
            controller: _description,
            decoration: InputDecoration(
              labelText: sourceText(context, 'Description', 'Опис'),
            ),
            minLines: 2,
            maxLines: 6,
            enableIMEPersonalizedLearning: false,
          ),
          ListTile(
            title: Text(
              _date == null
                  ? sourceText(
                      context,
                      'Choose a deadline (optional)',
                      'Обрати дедлайн (необов’язково)',
                    )
                  : formatIsoDate(_date!),
            ),
            leading: const Icon(Icons.event),
            trailing: _date == null
                ? null
                : IconButton(
                    tooltip: sourceText(
                      context,
                      'Clear deadline',
                      'Очистити дедлайн',
                    ),
                    icon: const Icon(Icons.clear),
                    onPressed: () => setState(() => _date = null),
                  ),
            onTap: () async {
              final date = await showDatePicker(
                context: context,
                initialDate: _date ?? DateTime.now(),
                firstDate: DateTime(2000),
                lastDate: DateTime(2100),
              );
              if (mounted && date != null) setState(() => _date = date);
            },
          ),
          for (final file in widget.message.attachments.where(
            (file) => file.storageKey != null,
          ))
            CheckboxListTile(
              title: Text(file.filename),
              value: _files.contains(file.id),
              onChanged: _saving
                  ? null
                  : (value) => setState(() {
                      if (value == true) {
                        _files.add(file.id);
                      } else {
                        _files.remove(file.id);
                      }
                    }),
            ),
          Text(
            sourceText(
              context,
              'The source message stays linked as evidence.',
              'Вихідне повідомлення залишиться прикріпленим до завдання.',
            ),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(sourceText(context, 'Save task', 'Зберегти завдання')),
          ),
        ],
      ),
    ),
  );
}
