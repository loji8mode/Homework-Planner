import 'dart:io';

import 'package:path/path.dart' as p;

import '../../data/sources/telegram_export_parser.dart' show ImportFormatException, ParsedChat;
import '../../diagnostics/diag_event.dart';
import '../../diagnostics/file_probe.dart';
import '../../domain/source.dart';
import '../../services/telegram_import_service.dart';
import '../args.dart';
import '../context.dart';
import '../runner.dart';

const _daysOpt = OptionSpec('days',
    valueName: 'N', help: 'import window: messages from the last N days (1-365, default 7; same as the GUI)');
const _chatOpt = OptionSpec('chat',
    valueName: 'ID',
    repeatable: true,
    help: 'only this chat: its external id, or #N for the N-th chat in `import preview` (repeatable)');
const _namesOpt = OptionSpec('names', flag: true, help: 'show file names in the console (they stay out of shared output by default)');
const _noProbeOpt = OptionSpec('no-probe', flag: true, help: 'skip the per-file pre-flight probe');
const _filesOpt = OptionSpec('files', flag: true, help: 'list every in-window file with its probe result');

List<CommandSpec> importCommands() => [
      CommandSpec(
        'import preview',
        'Analyse a Telegram export folder without writing anything',
        _preview,
        options: const [_daysOpt, _namesOpt, _noProbeOpt, _filesOpt],
        positionals: const ['DIR'],
        requiredPositionals: 1,
        description:
            'DIR is the export folder that directly contains result.json (not the parent). Shows chats, '
            'the date window, attachment folders and, for each in-window file, what the app will do with it.',
        examples: const [
          'import preview "/home/student/Downloads/Telegram Desktop/ChatExport_2026-09-30 (1)" --days 14 --files -v',
        ],
      ),
      CommandSpec(
        'import run',
        'Import chats from a Telegram export (same code path as the GUI)',
        _run,
        db: DbAccess.writeUnlessDryRun,
        options: const [
          _daysOpt,
          _chatOpt,
          OptionSpec('dry-run',
              flag: true, help: 'run the REAL import on a throw-away copy of the database; nothing is written'),
          _namesOpt,
          _noProbeOpt,
          _filesOpt,
        ],
        positionals: const ['DIR'],
        requiredPositionals: 1,
        description:
            'Messages, links and files inside the window are stored; re-importing is idempotent. '
            'The per-source content-type toggles do NOT filter the import: they act later, when links are '
            'resolved and when batches are built.',
        examples: const [
          'import run "/home/student/Downloads/Telegram Desktop/ChatExport_2026-09-30 (1)" --days 14 --dry-run -v',
          'import run "/home/student/Downloads/Telegram Desktop/ChatExport_2026-09-30 (1)" --days 14 -vv',
        ],
      ),
    ];

// ----------------------------------------------------------------- analysis

class _ProbeRow {
  _ProbeRow(this.chatIndex, this.chat, this.message, this.index, this.file, this.result);
  final int chatIndex;
  final ParsedChat chat;
  final ParsedMessage message;
  final int index;
  final DetectedFile file;
  final FileProbeResult result;
}

class _Analysis {
  _Analysis(this.dir, this.preview, this.cutoff, this.chats, this.probes, this.totalsInWindow);
  final String dir;
  final ExportDirectoryPreview preview;
  final DateTime cutoff;
  final List<ParsedChat> chats;
  final List<_ProbeRow> probes;
  final ({int messages, int links, int files}) totalsInWindow;
}

String _ymd(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

int _days(CliInvocation inv) {
  final d = inv.args.integer('days') ?? 7;
  if (d < 1 || d > 365) throw UsageError('--days must be between 1 and 365 (got $d)');
  return d;
}

Future<_Analysis> _analyze(
  CliInvocation inv, {
  required int days,
  required bool probe,
}) async {
  final diag = inv.diag;
  final c = inv.context;
  final dir = p.absolute(inv.positional(0, 'DIR'));

  // ---- import_read: the folder and result.json
  final read = diag.start(DiagStage.importRead, 'inspect_directory', message: 'inspecting $dir');
  if (!Directory(dir).existsSync()) {
    read.fail(DiagCode.exportDirMissing, 'the folder does not exist', data: {'path': dir});
    throw CliError('The folder "$dir" does not exist.',
        exitCode: ExitCode.environment, code: DiagCode.exportDirMissing);
  }
  final resultJson = File(p.join(dir, 'result.json'));
  if (!resultJson.existsSync()) {
    final candidates = <String>[];
    try {
      for (final e in Directory(dir).listSync().whereType<Directory>()) {
        if (File(p.join(e.path, 'result.json')).existsSync()) candidates.add(e.path);
      }
    } on FileSystemException {
      // ignore: only used for a hint
    }
    read.fail(DiagCode.resultJsonMissing, 'no result.json in this folder',
        data: {'path': dir, 'subfolders_with_result_json': candidates.length});
    throw CliError(
      'No result.json in "$dir". Pass the folder that DIRECTLY contains result.json.'
      '${candidates.isEmpty ? '' : '\nDid you mean one of:\n  ${candidates.join('\n  ')}'}',
      exitCode: ExitCode.environment,
      code: DiagCode.resultJsonMissing,
    );
  }
  final folders = <String, int>{};
  for (final e in Directory(dir).listSync(followLinks: false)) {
    if (e is Directory) {
      try {
        folders[p.basename(e.path)] = e.listSync().length;
      } on FileSystemException {
        folders[p.basename(e.path)] = -1;
      }
    }
  }
  read.ok('result.json found', data: {
    'path': resultJson.path,
    'bytes': resultJson.lengthSync(),
    'top_level_folders_entry_counts': folders,
    'has_files_folder': folders.containsKey('files'),
  });

  // ---- import_parse: the same parser/isolate the GUI uses
  final parse = diag.start(DiagStage.importParse, 'parse_result_json', message: 'parsing result.json');
  final ExportDirectoryPreview preview;
  try {
    preview = await TelegramImportService.readExportDirectory(dir);
  } on ImportFormatException catch (e) {
    parse.fail(DiagCode.resultJsonInvalid, e.message);
    throw CliError(e.message, exitCode: ExitCode.environment, code: DiagCode.resultJsonInvalid);
  }
  final pr = preview.parseResult;
  parse.ok('parsed ${pr.chats.length} chat(s)', data: {
    'chats': pr.chats.length,
    'messages': pr.totalMessages,
    'links': pr.totalLinks,
    'files_detected': pr.totalFiles,
    'skipped_by_type': pr.skipped,
    'missing_attachment_folders': (preview.missingAttachmentFolders.toList()..sort()),
    // A count of detected files is NOT a count of files that exist on disk.
    'note': 'files_detected counts file entries in result.json, not files on disk',
  });
  if (preview.attachmentsFolderMissing) {
    diag.warn(DiagStage.importParse, 'attachments_folder_missing',
        'attachment folder(s) referenced by result.json are missing: ${preview.missingAttachmentFolders.join(', ')}',
        errorCode: DiagCode.attachmentsDirMissing,
        data: {'folders': preview.missingAttachmentFolders.toList()});
  }

  // ---- import_window: exactly the importer's cutoff and comparison
  final cutoff = TelegramImportService.importCutoff(c.now(), days);
  var wm = 0, wl = 0, wf = 0;
  DateTime? newest;
  for (var i = 0; i < pr.chats.length; i++) {
    final chat = pr.chats[i];
    final inWin = chat.messages.where((m) => !m.sentAt.isBefore(cutoff)).toList();
    final links = inWin.fold<int>(0, (s, m) => s + m.links.length);
    final files = inWin.fold<int>(0, (s, m) => s + m.files.length);
    wm += inWin.length;
    wl += links;
    wf += files;
    for (final m in chat.messages) {
      if (newest == null || m.sentAt.isAfter(newest)) newest = m.sentAt;
    }
    diag.info(DiagStage.importWindow, 'chat_window',
        'chat #${i + 1}: ${inWin.length}/${chat.messages.length} message(s) inside the window',
        data: {
          'chat_index': i + 1,
          'chat_external_id': chat.externalId,
          'kind': chat.kind,
          'messages_total': chat.messages.length,
          'messages_in_window': inWin.length,
          'links_in_window': links,
          'files_in_window': files,
          'files_total': chat.messages.fold<int>(0, (s, m) => s + m.files.length),
        });
  }
  diag.info(DiagStage.importWindow, 'window',
      'window starts ${_ymd(cutoff)} (last $days day(s)); $wm message(s), $wl link(s), $wf file(s) inside',
      result: DiagResult.ok,
      data: {
        'days': days,
        'cutoff': cutoff.toIso8601String(),
        'now': c.now().toIso8601String(),
        'newest_message_in_export': newest?.toIso8601String(),
        'messages_in_window': wm,
      });
  if (wm == 0 && pr.totalMessages > 0) {
    diag.warn(DiagStage.importWindow, 'empty_window',
        'NO message falls inside the window: the newest message in the export is '
        '${newest == null ? '?' : _ymd(newest)} but the window starts ${_ymd(cutoff)}. Use a larger --days.',
        data: {'newest': newest?.toIso8601String(), 'cutoff': cutoff.toIso8601String()});
  }

  // ---- file_probe: what the importer will do with each in-window file
  final probes = <_ProbeRow>[];
  if (probe) {
    final prober = FileProbe(dir, metadataOnly: true);
    for (var ci = 0; ci < pr.chats.length; ci++) {
      final chat = pr.chats[ci];
      for (final m in chat.messages.where((m) => !m.sentAt.isBefore(cutoff))) {
        for (var fi = 0; fi < m.files.length; fi++) {
          final f = m.files[fi];
          final r = await prober.probe(f);
          probes.add(_ProbeRow(ci + 1, chat, m, fi, f, r));
          final level = r.predictedState == ResolveState.failed
              ? DiagLevel.warn
              : r.predictedState == ResolveState.unsupported
                  ? DiagLevel.info
                  : DiagLevel.debug;
          diag.log(
            level,
            DiagStage.fileProbe,
            'probe',
            'file ${r.predictedState.name} (${r.pathClass.name})',
            result: switch (r.predictedState) {
              ResolveState.resolved => DiagResult.ok,
              ResolveState.unsupported => DiagResult.unsupported,
              ResolveState.failed => DiagResult.failed,
              ResolveState.unresolved => DiagResult.skipped,
            },
            errorCode: r.diagnosticCode,
            kind: 'file',
            durationMs: r.durationMs,
            data: {
              'chat_index': ci + 1,
              'chat_external_id': chat.externalId,
              'message_id': m.messageId,
              'item_index': fi,
              'sent_on': _ymd(m.sentAt),
              'file_name': f.filename,
              'declared_path_is_placeholder': (f.path ?? '').startsWith('('),
              'mime': f.mimeType,
              ...r.toJson(),
            },
          );
        }
      }
    }
  }
  return _Analysis(dir, preview, cutoff, pr.chats, probes, (messages: wm, links: wl, files: wf));
}

String _fileLine(_ProbeRow r, {required bool names}) {
  final f = r.file;
  final dot = (f.filename ?? '').lastIndexOf('.');
  final ext = dot > 0 ? (f.filename!).substring(dot) : '(no ext)';
  final x = r.result;
  return 'chat#${r.chatIndex} msg=${r.message.messageId}[${r.index}] ${_ymd(r.message.sentAt)} '
      '${names && f.filename != null ? f.filename : ext} | ${x.pathClass.name} | '
      'size=${x.sizeBytes ?? '-'} magic=${x.magicHex ?? '-'} | => ${x.predictedState.name}'
      '${x.diagnosticCode != null ? ' <${x.diagnosticCode}>' : ''}'
      '${x.error != null ? ' "${x.error}"' : ''}';
}

void _printAnalysis(CliInvocation inv, _Analysis a, {required bool listFiles, required bool names}) {
  final o = inv.out;
  final pr = a.preview.parseResult;
  o.section('Export');
  o.kv('directory', a.dir);
  o.kv('chats', pr.chats.length);
  o.kv('messages_total', pr.totalMessages);
  o.kv('links_total', pr.totalLinks);
  o.kv('file_entries_total', pr.totalFiles, label: 'file entries (not = on disk)');
  o.kv('window_starts', _ymd(a.cutoff));
  o.kv('messages_in_window', a.totalsInWindow.messages);
  o.kv('links_in_window', a.totalsInWindow.links);
  o.kv('files_in_window', a.totalsInWindow.files);
  if (pr.skipped.isNotEmpty) o.kv('skipped_by_type', pr.skipped);
  if (a.preview.attachmentsFolderMissing) {
    o.kv('missing_attachment_folders', (a.preview.missingAttachmentFolders.toList()..sort()).join(', '));
  }
  o.section('Chats');
  o.table(
    ['#', 'kind', 'external id', 'msgs in/total', 'links', 'files', 'name'],
    [
      for (var i = 0; i < a.chats.length; i++)
        () {
          final c = a.chats[i];
          final inWin = c.messages.where((m) => !m.sentAt.isBefore(a.cutoff)).toList();
          return [
            i + 1,
            c.kind ?? '-',
            c.externalId,
            '${inWin.length}/${c.messages.length}',
            inWin.fold<int>(0, (s, m) => s + m.links.length),
            inWin.fold<int>(0, (s, m) => s + m.files.length),
            c.name,
          ];
        }(),
    ],
  );
  o.set('chats_detail', [
    for (var i = 0; i < a.chats.length; i++)
      {
        'index': i + 1,
        'external_id': a.chats[i].externalId,
        'kind': a.chats[i].kind,
        'messages_total': a.chats[i].messages.length,
        'messages_in_window':
            a.chats[i].messages.where((m) => !m.sentAt.isBefore(a.cutoff)).length,
      },
  ]);
  if (a.totalsInWindow.messages == 0 && pr.totalMessages > 0) {
    o.say('\n!! No message is inside the window. Increase --days.');
  }
  if (a.probes.isNotEmpty) {
    final byClass = <String, int>{};
    final byState = <String, int>{};
    for (final r in a.probes) {
      byClass[r.result.pathClass.name] = (byClass[r.result.pathClass.name] ?? 0) + 1;
      byState[r.result.predictedState.name] = (byState[r.result.predictedState.name] ?? 0) + 1;
    }
    o.section('In-window files: what the app will do');
    o.kv('by_path_class', byClass, label: 'path on disk');
    o.kv('predicted_state', byState, label: 'predicted state');
    if (listFiles) {
      o.say();
      for (final r in a.probes) {
        o.say(_fileLine(r, names: names));
      }
    } else {
      o.say('(add --files to list each file)');
    }
    o.set('files_detail', [
      for (final r in a.probes)
        {
          'chat_index': r.chatIndex,
          'message_id': r.message.messageId,
          'item_index': r.index,
          ...r.result.toJson(),
        },
    ]);
  }
}

// ----------------------------------------------------------------- commands

Future<int> _preview(CliInvocation inv) async {
  final days = _days(inv);
  final a = await _analyze(inv, days: days, probe: !inv.args.flag('no-probe'));
  _printAnalysis(inv, a, listFiles: inv.args.flag('files'), names: inv.args.flag('names'));
  inv.out.say('\nNothing was written. Run `import run` to import.');
  final failed = a.probes.where((r) => r.result.predictedState == ResolveState.failed).length;
  return failed > 0 ? ExitCode.problems : ExitCode.ok;
}

List<ParsedChat> _selectChats(CliInvocation inv, List<ParsedChat> all) {
  final wanted = inv.args.all('chat');
  if (wanted.isEmpty) return all;
  final picked = <ParsedChat>[];
  for (final w in wanted) {
    ParsedChat? hit;
    if (w.startsWith('#')) {
      final n = int.tryParse(w.substring(1));
      if (n != null && n >= 1 && n <= all.length) hit = all[n - 1];
    } else {
      for (final c in all) {
        if (c.externalId == w) hit = c;
      }
    }
    if (hit == null) {
      throw UsageError('--chat "$w" matches no chat. Run `import preview` to see the ids and #numbers.');
    }
    if (!picked.contains(hit)) picked.add(hit);
  }
  return picked;
}

Future<int> _run(CliInvocation inv) async {
  final days = _days(inv);
  final dry = inv.args.flag('dry-run');
  final diag = inv.diag;
  final names = inv.args.flag('names');
  final analysis = await _analyze(inv, days: days, probe: !inv.args.flag('no-probe'));
  final chats = _selectChats(inv, analysis.chats);
  final selectedIds = {for (final c in chats) c.externalId};

  final CliContext target = dry ? await inv.context.sandbox() : inv.context;
  var failedProblems = 0;
  try {
    if (dry) {
      inv.out.say('DRY RUN: the real import is executed on a throw-away copy of the database.\n'
          'Your database is not modified.\n');
    }
    final sw = Stopwatch()..start();
    final timer = diag.start(DiagStage.importPersist, 'import_chats',
        message: 'importing ${chats.length} chat(s), last $days day(s)${dry ? ' [dry-run]' : ''}');
    final ImportSummary s;
    try {
      s = await target.buildImporter().importChats(chats, lastDays: days, exportDirPath: analysis.dir);
    } catch (e, st) {
      timer.fail(DiagCode.internalError, 'the import threw', error: e, stack: st);
      rethrow;
    }
    timer.ok('import finished', data: {
      'chats': s.chats,
      'inserted': s.inserted,
      'updated': s.updated,
      'unchanged': s.unchanged,
      'outside_window': s.outsideWindow,
      'links_found': s.linksFound,
      'files_extracted': s.filesExtracted,
      'files_unsupported_or_failed': s.filesUnsupported,
      'files_skipped_no_attachments_folder': s.filesSkippedNoAttachmentsFolder,
      'dry_run': dry,
    });

    final o = inv.out;
    _printAnalysis(inv, analysis, listFiles: false, names: names);
    o.section('Import result${dry ? ' (dry-run)' : ''}');
    o.kv('chats', s.chats);
    o.kv('inserted', s.inserted);
    o.kv('updated', s.updated);
    o.kv('unchanged', s.unchanged);
    o.kv('skipped_outside_window', s.outsideWindow, label: 'skipped (outside window)');
    o.kv('links_found', s.linksFound);
    o.kv('files_resolved', s.filesExtracted, label: 'original files retained');
    o.kv('files_unsupported_or_failed', s.filesUnsupported,
        label: 'files unsupported + failed');
    o.kv('files_skipped_no_folder', s.filesSkippedNoAttachmentsFolder,
        label: 'files skipped (no attachments folder)');

    // ---- what SQLite really holds for the files of this import
    final db = target.db;
    final sources = await target.sources.all();
    final idByExternal = {
      for (final src in sources)
        if (src.type == 'telegram') src.externalId: src.id!,
    };
    final persistedByState = <String, int>{};
    final reasons = <String, int>{};
    var divergences = 0;
    final cutoff = analysis.cutoff;
    for (final r in analysis.probes.where((r) => selectedIds.contains(r.chat.externalId))) {
      if (r.message.sentAt.isBefore(cutoff)) continue;
      final sid = idByExternal[r.chat.externalId];
      if (sid == null) continue;
      final rows = await db.query(
        'collected_items',
        where: 'source_id = ? AND message_id = ? AND kind = ? AND item_index = ?',
        whereArgs: [sid, r.message.messageId, 'file', r.index],
      );
      if (rows.isEmpty) {
        diag.error(DiagStage.persistVerify, 'file_row_missing', 'no file row was stored',
            errorCode: DiagCode.persistMismatch,
            sourceId: sid,
            kind: 'file',
            data: {'message_id': r.message.messageId, 'item_index': r.index});
        failedProblems++;
        continue;
      }
      final state = rows.first['resolve_state']! as String;
      persistedByState[state] = (persistedByState[state] ?? 0) + 1;
      final code = r.result.diagnosticCode;
      if (code != null) reasons[code] = (reasons[code] ?? 0) + 1;
      final keptPriorCopy = rows.first['storage_key'] != null && r.result.predictedState != ResolveState.resolved;
      if (!keptPriorCopy && state != r.result.predictedState.name) {
        divergences++;
        diag.error(
          DiagStage.persistVerify,
          'probe_vs_database',
          'the probe predicted ${r.result.predictedState.name} but SQLite holds $state',
          errorCode: DiagCode.explainerDivergence,
          sourceId: sid,
          itemId: rows.first['id'] as int?,
          kind: 'file',
          data: {
            'message_id': r.message.messageId,
            'predicted': r.result.predictedState.name,
            'persisted': state,
            'probe': r.result.toJson(),
          },
        );
      }
    }
    if (analysis.probes.isNotEmpty) {
      o.section('Files as stored in SQLite');
      o.kv('persisted_by_state', persistedByState, label: 'by resolve_state');
      if (reasons.isNotEmpty) o.kv('reasons', reasons, label: 'why not resolved');
      o.kv('probe_vs_database_divergences', divergences, label: 'probe/database divergences');
    }
    final mismatches = diag.summary().stages.where((x) => x.errorCode == DiagCode.persistMismatch).length;
    final failedFiles = (persistedByState['failed'] ?? 0);
    o.kv('persist_mismatch_events', mismatches, label: 'persist mismatches (logged)');
    failedProblems += mismatches + divergences + failedFiles;

    final unresolvedLinks = await db.rawQuery(
      "SELECT COUNT(*) AS c FROM collected_items WHERE kind = 'link' AND resolve_state = 'unresolved'",
    );
    o.kv('links_awaiting_collection', unresolvedLinks.first['c'],
        label: 'links still unresolved');
    o.say('\nToggles (messages/links/files) are not applied at import: see `sources effective`.');
    if (mismatches > 0) {
      o.say('\n!! SQLite did not hold what the importer wrote for $mismatches item(s). '
          'See the persist_verify events in the log.');
    }
    if (divergences > 0) {
      o.say('\n!! $divergences file(s): the probe and SQLite disagree (explainer_divergence).');
    }
    o.say('\nElapsed: ${sw.elapsedMilliseconds} ms');
    return failedProblems > 0 ? ExitCode.problems : ExitCode.ok;
  } finally {
    if (dry) await target.close();
  }
}
