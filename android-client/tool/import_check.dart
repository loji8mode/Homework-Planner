// Checks a Telegram Desktop export with the app's own parser, without sending
// anything anywhere. Use it to see what the importer keeps and what it skips.
//
//   fvm dart run tool/import_check.dart path/to/result.json
//   fvm dart run tool/import_check.dart path/to/result.json --days=7 --show=3
//
//   --days=N   count the messages inside the last N days (default 7)
//   --show=N   also print the first N kept messages of every chat (default 0:
//              structure and counts only, no message text)
import 'dart:io';

import 'package:homework_planner/data/sources/telegram_export_parser.dart';
import 'package:homework_planner/domain/text_utils.dart';
import 'package:homework_planner/services/telegram_import_service.dart';

int _intArg(List<String> args, String name, int fallback) {
  final prefix = '--$name=';
  for (final a in args) {
    if (a.startsWith(prefix)) return int.tryParse(a.substring(prefix.length)) ?? fallback;
  }
  return fallback;
}

void main(List<String> args) {
  final paths = args.where((a) => !a.startsWith('--')).toList();
  if (paths.isEmpty) {
    stderr.writeln('Usage: dart run tool/import_check.dart <result.json> [--days=7] [--show=0]');
    exit(2);
  }
  final days = _intArg(args, 'days', 7);
  final show = _intArg(args, 'show', 0);

  final ExportParseResult result;
  try {
    result = TelegramExportParser.parse(File(paths.first).readAsStringSync());
  } on ImportFormatException catch (e) {
    stderr.writeln('Not usable: ${e.message}');
    exit(1);
  } on FileSystemException catch (e) {
    stderr.writeln('Cannot read the file: ${e.message}');
    exit(1);
  }

  final cutoff = TelegramImportService.importCutoff(DateTime.now(), days);
  stdout.writeln(
    '${result.chats.length} chat(s), ${result.totalMessages} message(s), '
    '${result.totalLinks} link(s), ${result.totalFiles} file(s) kept.',
  );
  if (result.skipped.isEmpty) {
    stdout.writeln('Nothing was skipped.');
  } else {
    stdout.writeln('Skipped:');
    for (final e in result.skipped.entries) {
      stdout.writeln('  ${e.value}  ${e.key}');
    }
  }
  for (final chat in result.chats) {
    final dates = chat.messages.map((m) => m.sentAt).toList()..sort();
    final range = dates.isEmpty ? 'no messages' : '${dates.first} .. ${dates.last}';
    final links = chat.messages.fold(0, (sum, m) => sum + m.links.length);
    final files = chat.messages.fold(0, (sum, m) => sum + m.files.length);
    stdout.writeln('\n[${chat.kind ?? 'chat'}] "${chat.name}" id=${chat.externalId}');
    stdout.writeln('  ${chat.messages.length} messages, ${chat.countSince(cutoff)} in the last $days days');
    stdout.writeln('  $range');
    stdout.writeln('  $links link(s), $files file(s)');
    final withSender = chat.messages.where((m) => m.sender != null).length;
    final withReply = chat.messages.where((m) => m.replyTo != null).length;
    stdout.writeln('  with sender: $withSender, replies: $withReply');
    for (final m in chat.messages.take(show)) {
      final text = truncateUtf8(m.text.replaceAll('\n', ' '), 120);
      final extra = <String>[
        for (final l in m.links) 'link:${l.url}',
        for (final f in m.files) 'file:${f.filename ?? f.path ?? '?'}',
      ];
      final suffix = extra.isEmpty ? '' : ' [${extra.join(', ')}]';
      stdout.writeln('  - #${m.messageId} ${m.sentAt} ${m.sender ?? '-'}: $text$suffix');
    }
  }
}
