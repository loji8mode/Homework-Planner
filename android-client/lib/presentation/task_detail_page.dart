import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../domain/schedule_deadline.dart';
import '../domain/task.dart';
import '../domain/academic_plan.dart';
import '../l10n/generated/app_localizations.dart';
import 'academic_editors.dart';
import '../data/local/attachment_store.dart';
import '../domain/urgency.dart';
import 'app_controller.dart';
import 'formatting.dart';

class TaskDetailPage extends StatelessWidget {
  const TaskDetailPage({super.key, required this.taskId});

  final int taskId;

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    final task = c.taskById(taskId);
    if (task == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Task')),
        body: const Center(child: Text('This task no longer exists.')),
      );
    }
    final today = c.today;
    final days = Urgency.daysLeft(task.deadline, today);
    final deadlineText = task.deadline == null
        ? (task.scheduleIntent == ScheduleDeadlineIntent.either ||
                task.scheduleIntent == ScheduleDeadlineIntent.conflicting)
            ? AppLocalizations.of(context).reviewScheduleDeadline
            : task.scheduleReference != null && task.subjectId != null && c.academicPlan.adopted
            ? AppLocalizations.of(context).lessonNotFound
            : 'No deadline found'
        : '${formatDate(task.deadline)} (${formatDue(task.deadline, today)})'
            '${task.deadlineSource == 'timetable' ? ' - from your timetable' : ''}';

    final rows = <Widget>[
      Text(task.title, style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 4),
      Text(c.registry.byId[task.subjectId]?.name ?? task.subject ?? 'No subject'),
      if (c.registry.byId[task.subjectId] case final registered?
          when task.subject != null && registered.name != task.subject)
        _Row(AppLocalizations.of(context).subjectInSource, task.subject!),
      if (c.academicStore != null) TextButton.icon(
        onPressed: () async {
          final choice = await chooseAcademicSubject(context, selected: task.subjectId);
          if (choice == null || !context.mounted) return;
          String? source;
          final keys = academicSourceKeys(task.sources).toList();
          if (keys.isNotEmpty && choice.id != null) {
            final l = AppLocalizations.of(context);
            final apply = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
              title: Text(l.mapSource), actions: [
                TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: Text(l.cancel)),
                FilledButton(onPressed: () => Navigator.of(dialog).pop(true), child: Text(l.apply)),
              ],
            ));
            if (apply == true) source = keys.last;
          }
          await c.mapTaskSubject(task, choice.id, source: source);
        },
        icon: const Icon(Icons.label_outline),
        label: Text(AppLocalizations.of(context).mapSubject),
      ),
      const SizedBox(height: 16),
      _Row('Deadline', deadlineText),
      if (days != null && !task.isDone)
        _Row('Urgency', Urgency.priority(task.deadline, today)?.name ?? '-'),
      if (task.description != null) _Row('Details', task.description!),
      _Row('Confidence', '${(task.confidence * 100).round()}%'),
      if (task.serverStatus == ServerTaskStatus.cancelled)
        const _Row('Note', 'The PC saw this task marked as cancelled.'),
      const SizedBox(height: 16),
      Text('Sources', style: Theme.of(context).textTheme.titleSmall),
      for (final s in task.sources)
        _SourceTile(source: s, store: c.importService.attachmentStore),
      const SizedBox(height: 16),
      FilledButton.icon(
        onPressed: () => c.setDone(task, !task.isDone),
        icon: Icon(task.isDone ? Icons.undo : Icons.check),
        label: Text(task.isDone ? 'Mark as not done' : 'Mark as done'),
      ),
    ];

    return Scaffold(
      appBar: AppBar(title: const Text('Task')),
      body: ListView(padding: const EdgeInsets.all(16), children: rows),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 96,
              child: Text(
                label,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Expanded(child: Text(value)),
          ],
        ),
      );
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({required this.source, required this.store});

  final SourceRef source;
  final AttachmentStore? store;

  @override
  Widget build(BuildContext context) {
    final (icon, title, subtitle) = switch ((source.type, source.origin)) {
      ('telegram', _) => (
          Icons.chat_bubble_outline,
          'Telegram message ${source.messageId}',
          'Chat ${source.chatId}',
        ),
      ('website', 'telegram_link') => (
          Icons.link,
          'Linked page',
          [
            if (source.pageUrl != null) source.pageUrl!,
            if (source.viaMessageId != null) 'via message ${source.viaMessageId}',
          ].join(' · '),
        ),
      ('website', 'website_file') => (Icons.attach_file, source.filename ?? 'Attached file', 'Website attachment'),
      ('website', 'telegram_file') => (
          Icons.attach_file,
          source.filename ?? 'Attached file',
          source.viaMessageId != null
              ? 'via message ${source.viaMessageId}'
              : 'Telegram attachment',
        ),
      (_, _) => (
          Icons.language,
          'Website page ${source.assignmentId ?? source.pageKey}',
          source.pageUrl ?? 'Site ${source.siteId}',
        ),
    };
    final attachment = source.origin == 'telegram_file' || source.origin == 'website_file';
    final key = source.storageKey;
    return ListTile(
      onTap: key != null && store != null ? () => openManagedAttachment(context, store!, key) : null,
      trailing: key != null ? const Icon(Icons.open_in_new) : null,
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(attachment && key == null ? '$subtitle · Original file unavailable' : subtitle),
    );
  }
}

Future<void> openManagedAttachment(BuildContext context, AttachmentStore store, String key) async {
  try {
    final file = store.file(key);
    if (!await file.exists()) throw const FileSystemException('File unavailable');
    if (Platform.isAndroid) {
      await const MethodChannel('homework_planner/attachments').invokeMethod<void>('open', key);
    } else if (Platform.isLinux || Platform.isMacOS || Platform.isWindows) {
      final command = Platform.isLinux ? 'xdg-open' : Platform.isMacOS ? 'open' : 'explorer.exe';
      final result = await Process.run(command, [file.absolute.path]);
      if (result.exitCode != 0) throw const FileSystemException('No viewer');
    } else {
      throw UnsupportedError('No attachment viewer for this platform');
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cannot open this attachment. Check that the file and a viewer are available.')),
      );
    }
  }
}
