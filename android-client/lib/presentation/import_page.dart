import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../data/sources/telegram_export_parser.dart';
import '../services/telegram_import_service.dart';
import 'app_controller.dart';
import 'sources_ui.dart';
import 'telegram_inbox_page.dart';

class ImportPage extends StatefulWidget {
  const ImportPage({super.key});

  @override
  State<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<ImportPage> {
  static const _picker = MethodChannel('homework_planner/telegram_export');
  final _days = TextEditingController(text: '7');
  final _selected = <String>{};
  ExportDirectoryPreview? _preview;
  String? _staging;
  ImportSummary? _summary;
  String? _error;
  String _query = '';
  bool _busy = false;

  @override
  void dispose() {
    _days.dispose();
    if (_staging case final directory?) unawaited(_release(directory));
    super.dispose();
  }

  Future<void> _release(String directory) async {
    try {
      await _picker.invokeMethod<void>('release', directory);
    } on PlatformException {
      // Android may already have released the temporary copy.
    }
  }

  int? get _daysValue {
    final days = int.tryParse(_days.text.trim());
    return days != null && days >= 1 && days <= 365 ? days : null;
  }

  Future<void> _pick({bool file = false}) async {
    if (_busy) return;
    final controller = context.read<AppController>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      String? directory;
      String? staging;
      if (file) {
        final result = await FilePicker.pickFiles(
          type: FileType.custom,
          allowedExtensions: ['json'],
        );
        if (result.isEmpty) return;
        final path = result.single.path;
        if (path == null || result.single.name.toLowerCase() != 'result.json') {
          throw const FormatException();
        }
        directory = File(path).parent.path;
      } else if (Platform.isAndroid) {
        try {
          directory = staging = await _picker.invokeMethod<String>('choose');
        } on MissingPluginException {
          directory = await FilePicker.getDirectoryPath();
        }
      } else {
        directory = await FilePicker.getDirectoryPath();
      }
      if (directory == null) return;
      if (!mounted) {
        if (staging != null) await _release(staging);
        return;
      }
      if (_staging case final previous? when previous != staging) {
        await _release(previous);
      }
      _staging = staging;
      setState(() {
        _preview = null;
        _summary = null;
        _selected.clear();
      });
      final preview = await controller.previewExport(directory);
      if (mounted) setState(() => _preview = preview);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = sourceText(
            context,
            'Could not read result.json. Choose the Telegram Desktop export folder or its result.json file.',
            'Не вдалося прочитати result.json. Виберіть папку експорту Telegram Desktop або її файл result.json.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import(List<ParsedChat> chosen) async {
    final preview = _preview;
    final days = _daysValue;
    if (preview == null || days == null || chosen.isEmpty || _busy) return;
    final app = context.read<AppController>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_staging case final directory?) {
        final cutoff = TelegramImportService.importCutoff(app.today, days);
        final files = {
          for (final chat in chosen)
            for (final message in chat.messages)
              if (!message.sentAt.isBefore(cutoff))
                for (final file in message.files)
                  if (file.path case final path? when !path.startsWith('('))
                    path,
        };
        await _picker.invokeMethod<int>('copyFiles', {
          'directory': directory,
          'paths': files.toList(),
        });
      }
      final summary = await app.importChats(
        chosen,
        days,
        exportDirPath: preview.exportDirPath,
      );
      if (!mounted) return;
      setState(() {
        _preview = null;
        _summary = summary;
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = sourceText(
            context,
            'Import could not finish. Select the export again and retry.',
            'Не вдалося завершити імпорт. Виберіть експорт і повторіть спробу.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    String tr(String en, String uk) => sourceText(context, en, uk);
    final result = _preview?.parseResult;
    final days = _daysValue;
    final cutoff = TelegramImportService.importCutoff(
      context.read<AppController>().today,
      days ?? 7,
    );
    final chosen = (result?.chats ?? <ParsedChat>[])
        .where((chat) => _selected.contains(chat.externalId))
        .toList();
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: Text(tr('Import from file', 'Імпорт із файлу'))),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              tr(
                'Export the chat history as JSON in Telegram Desktop. Choose the export folder to include attachments.',
                'Експортуйте історію чату в JSON у Telegram Desktop. Щоб імпортувати вкладення, виберіть папку експорту.',
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy ? null : _pick,
                  icon: const Icon(Icons.folder_open),
                  label: Text(
                    tr('Choose export folder', 'Вибрати папку експорту'),
                  ),
                ),
                TextButton(
                  onPressed: _busy ? null : () => _pick(file: true),
                  child: Text(tr('Choose result.json', 'Вибрати result.json')),
                ),
              ],
            ),
            TextField(
              controller: _days,
              keyboardType: TextInputType.number,
              enabled: !_busy,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: tr(
                  'Import the last N days',
                  'Імпортувати за останні N днів',
                ),
                helperText: tr(
                  'Enter 1–365 days',
                  'Виберіть від 1 до 365 днів',
                ),
                errorText: days == null
                    ? tr('Enter 1–365 days', 'Виберіть від 1 до 365 днів')
                    : null,
              ),
            ),
            if (_busy) ...[
              const SizedBox(height: 8),
              const LinearProgressIndicator(),
              Text(tr('Reading the export…', 'Читаємо експорт…')),
            ],
            if (_error case final error?)
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (_summary case final summary?)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr('Import complete', 'Імпорт завершено'),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        tr(
                          'Chats ${summary.chats} · new messages ${summary.inserted} · updated ${summary.updated}',
                          'Чатів ${summary.chats} · нових повідомлень ${summary.inserted} · оновлено ${summary.updated}',
                        ),
                      ),
                      Text(
                        tr(
                          'Links ${summary.linksFound} · attachments saved ${summary.filesExtracted}',
                          'Посилань ${summary.linksFound} · збережених вкладень ${summary.filesExtracted}',
                        ),
                      ),
                      if (summary.filesUnsupported +
                              summary.filesSkippedNoAttachmentsFolder >
                          0)
                        Text(
                          tr(
                            'Some attachments were unavailable.',
                            'Деякі вкладення були недоступні.',
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            if (result != null) ...[
              const SizedBox(height: 12),
              Text(
                tr(
                  'Chats ${result.chats.length} · messages ${result.totalMessages} · links ${result.totalLinks} · files ${result.totalFiles}',
                  'Чатів ${result.chats.length} · повідомлень ${result.totalMessages} · посилань ${result.totalLinks} · файлів ${result.totalFiles}',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                enabled: !_busy,
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
                decoration: InputDecoration(
                  labelText: tr('Search chats', 'Пошук чатів'),
                  prefixIcon: const Icon(Icons.search),
                ),
              ),
              for (final chat in result.chats.where(
                (chat) => chat.name.toLowerCase().contains(_query),
              ))
                CheckboxListTile(
                  title: Text(chat.name),
                  value: _selected.contains(chat.externalId),
                  subtitle: Text(
                    tr(
                      '${chat.countSince(cutoff)} messages in range',
                      'Повідомлень за вибраний період ${chat.countSince(cutoff)}',
                    ),
                  ),
                  onChanged: _busy
                      ? null
                      : (value) => setState(() {
                          if (value == true) {
                            _selected.add(chat.externalId);
                          } else {
                            _selected.remove(chat.externalId);
                          }
                        }),
                ),
              FilledButton(
                onPressed: _busy || days == null || chosen.isEmpty
                    ? null
                    : () => _import(chosen),
                child: Text(
                  tr('Import selected chats', 'Імпортувати вибрані чати'),
                ),
              ),
            ],
            SourceLink(
              icon: Icons.inbox_outlined,
              title: tr('Imported messages', 'Імпортовані повідомлення'),
              onTap: () => openSourcePage(
                context,
                const TelegramInboxPage(importsOnly: true),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
