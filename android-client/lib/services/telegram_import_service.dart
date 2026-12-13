import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../data/local/attachment_store.dart';
import '../domain/text_utils.dart';
import '../data/sources/telegram_export_parser.dart';
import '../domain/repositories.dart';
import '../domain/source.dart';

class ImportSummary {
  const ImportSummary({
    required this.chats,
    required this.inserted,
    required this.updated,
    required this.unchanged,
    required this.outsideWindow,
    required this.linksFound,
    required this.filesExtracted,
    required this.filesUnsupported,
    required this.filesSkippedNoAttachmentsFolder,
    required this.attachmentsFolderMissing,
  });

  final int chats;
  final int inserted;
  final int updated;
  final int unchanged;

  /// Messages older than the chosen window; they are not stored at all.
  final int outsideWindow;

  final int linksFound;
  final int filesExtracted;

  /// A file whose bytes were present but could not be read: an unreadable
  /// format (PDF for now), a genuinely corrupt/missing individual file, etc.
  final int filesUnsupported;

  /// A file skipped because the whole attachments folder its path pointed
  /// into (e.g. "files/") was not found next to result.json - almost always
  /// because the export was made without downloading media. Counted
  /// separately from [filesUnsupported] since the reason and the fix (a
  /// different setting the export) differ.
  final int filesSkippedNoAttachmentsFolder;

  /// True when this import encountered at least one file whose attachments
  /// folder was missing. Messages and links import normally regardless -
  /// this is informational, never a reason the import itself fails.
  final bool attachmentsFolderMissing;
}

class _ReadOutcome {
  const _ReadOutcome.ok(this.result) : error = null;
  const _ReadOutcome.error(this.error) : result = null;

  final ExportDirectoryPreview? result;
  final String? error;
}

/// What reading an export DIRECTORY (not just its result.json) found: the
/// parsed chats, plus which attachment folders their file references point
/// into, and which of those folders actually exist on disk.
class ExportDirectoryPreview {
  const ExportDirectoryPreview({
    required this.exportDirPath,
    required this.parseResult,
    required this.missingAttachmentFolders,
  });

  final String exportDirPath;
  final ExportParseResult parseResult;

  /// Folder names (e.g. {"files"}) referenced by a detected attachment's
  /// path that do NOT exist under [exportDirPath]. Empty means every
  /// referenced folder is present (including the vacuous case of an export
  /// with no file attachments at all).
  final Set<String> missingAttachmentFolders;

  bool get attachmentsFolderMissing => missingAttachmentFolders.isNotEmpty;
}

/// The top-level folder component of a detected file's relative path (e.g.
/// "files" for "files/report.pdf"), or null for a path with no folder
/// component, or for a path this app already refuses to touch.
String? _attachmentFolderOf(String? relativePath) {
  if (relativePath == null) return null;
  if (!_looksSafe(relativePath)) return null;
  final parts = p.split(relativePath);
  return parts.length > 1 ? parts.first : null;
}

/// Every distinct folder name referenced by a file attachment across
/// [chats]'s messages.
Set<String> _attachmentFoldersOf(List<ParsedChat> chats) {
  final folders = <String>{};
  for (final chat in chats) {
    for (final m in chat.messages) {
      for (final f in m.files) {
        final folder = _attachmentFolderOf(f.path);
        if (folder != null) folders.add(folder);
      }
    }
  }
  return folders;
}

Future<Set<String>> _missingFoldersUnder(String exportDirPath, Set<String> folders) async {
  final missing = <String>{};
  for (final folder in folders) {
    if (!await Directory(p.join(exportDirPath, folder)).exists()) missing.add(folder);
  }
  return missing;
}

/// Structurally rejects a relative path that could escape [baseDir] or that
/// is not a plain forward-slash relative path to begin with: absolute paths
/// (POSIX `/...` or Windows `C:...`), any `..` or `.` segment, an empty
/// segment (e.g. a doubled `//`), or a backslash.
///
/// This validates the RAW string against Telegram's OWN path convention
/// (always `/`-separated) rather than the host's: it never calls into
/// `package:path`'s `split`/`isAbsolute`, which are platform-aware and would
/// parse the very same string differently depending on which platform this
/// code happens to be running on (and, for `split` specifically, can already
/// collapse a doubled separator before this check ever sees it - exactly the
/// kind of pre-normalization that would let a malformed path slip through).
/// A path is judged unsafe on its literal, unmodified text, before any
/// normalization or resolution is attempted.
bool _looksSafe(String relativePath) {
  if (relativePath.isEmpty) return false;
  if (relativePath.contains('\\')) return false; // not Telegram's separator
  if (relativePath.startsWith('/')) return false; // POSIX-style absolute
  if (RegExp(r'^[a-zA-Z]:').hasMatch(relativePath)) return false; // Windows-style absolute (e.g. "C:...")
  final segments = relativePath.split('/');
  return !segments.any((s) => s.isEmpty || s == '.' || s == '..');
}

/// Resolves [relativePath] against [baseDir], returning null if the path is
/// malformed or would resolve outside [baseDir] - the phone never reads a
/// file a Telegram export did not actually ship under its own folder.
String? resolveWithinDirectory(String baseDir, String relativePath) {
  if (!_looksSafe(relativePath)) return null;
  final base = p.normalize(p.absolute(baseDir));
  final candidate = p.normalize(p.join(base, relativePath));
  final baseWithSep = base.endsWith(p.separator) ? base : '$base${p.separator}';
  if (candidate != base && !candidate.startsWith(baseWithSep)) return null;
  try {
    final realBase = Directory(base).resolveSymbolicLinksSync();
    if (FileSystemEntity.typeSync(candidate) != FileSystemEntityType.notFound) {
      final realFile = File(candidate).resolveSymbolicLinksSync();
      if (!p.isWithin(realBase, realFile)) return null;
      return realFile;
    }
  } on FileSystemException {
    // A missing target remains a missing file for diagnostics.
  }
  return candidate;
}

/// Imports chats from a Telegram Desktop export into the phone's own storage.
///
/// Nothing is sent anywhere here: messages, links and files only become
/// input for the PC after they are stored, their chat and content type are
/// switched on, and the user runs a sync. Local file attachments
/// are retained in managed storage with bounded message context. Links are
/// left for CollectionService to fetch later.
class TelegramImportService {
  TelegramImportService({
    required this.attachmentStore,
    required this.sources,
    required this.collected,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final AttachmentStore attachmentStore;
  final SourceRepository sources;
  final CollectedRepository collected;
  final DateTime Function() _now;

  /// Reads and parses the export DIRECTORY the user selected (the folder
  /// containing result.json, not the file itself), in a background isolate
  /// so a large export does not freeze the UI, and reports which attachment
  /// folder(s) the export's own file references point into are actually
  /// present. Throws ImportFormatException, with a readable message, when
  /// the folder does not exist, has no result.json, or result.json is not a
  /// usable export.
  static Future<ExportDirectoryPreview> readExportDirectory(String exportDirPath) async {
    final outcome = await Isolate.run(() => _readAndParseDirectory(exportDirPath));
    final error = outcome.error;
    if (error != null) throw ImportFormatException(error);
    return outcome.result!;
  }

  static Future<_ReadOutcome> _readAndParseDirectory(String dirPath) async {
    try {
      final dir = Directory(dirPath);
      if (!await dir.exists()) {
        return _ReadOutcome.error('The folder "$dirPath" does not exist.');
      }
      final jsonFile = File(p.join(dirPath, 'result.json'));
      if (!await jsonFile.exists()) {
        return const _ReadOutcome.error(
          'No result.json was found in this folder. Select the folder '
          'Telegram Desktop\'s "Export chat history" created - the one that '
          'directly contains result.json.',
        );
      }
      final text = await jsonFile.readAsString();
      final parsed = TelegramExportParser.parse(text);
      final folders = _attachmentFoldersOf(parsed.chats);
      final missing = await _missingFoldersUnder(dirPath, folders);
      return _ReadOutcome.ok(ExportDirectoryPreview(
        exportDirPath: dirPath,
        parseResult: parsed,
        missingAttachmentFolders: missing,
      ));
    } on ImportFormatException catch (e) {
      return _ReadOutcome.error(e.message);
    } on FileSystemException catch (e) {
      return _ReadOutcome.error('Cannot read the export: ${e.message}');
    } on FormatException {
      return const _ReadOutcome.error('result.json is not valid UTF-8 text.');
    }
  }

  /// Local midnight at the start of a window of [lastDays] days that ends
  /// today: 1 = today only, 7 = today and the six days before.
  static DateTime importCutoff(DateTime now, int lastDays) =>
      DateTime(now.year, now.month, now.day - (lastDays - 1));

  /// Imports the chosen chats. Only messages inside the window are stored.
  /// A chat that is new to the app is enabled (the user just chose it); a
  /// chat that already exists keeps whatever the user set.
  ///
  /// [exportDirPath] is the export folder (containing result.json) the
  /// chats were read from - needed to resolve a file attachment's path
  /// (which the export gives relative to that folder) to something
  /// actually readable. Without it, attached files are recorded as
  /// unsupported rather than skipped, so they still show up as "N files
  /// could not be read" instead of disappearing. A referenced attachments
  /// folder that does not exist under [exportDirPath] is not a fatal error:
  /// messages and links import normally, and the affected files are simply
  /// marked unsupported and counted separately (see
  /// [ImportSummary.filesSkippedNoAttachmentsFolder]).
  Future<ImportSummary> importChats(
    List<ParsedChat> chats, {
    required int lastDays,
    String? exportDirPath,
  }) async {
    if (lastDays < 1) throw ArgumentError.value(lastDays, 'lastDays', 'must be >= 1');
    final now = _now();
    final cutoff = importCutoff(now, lastDays);

    final missingFolders = exportDirPath == null
        ? const <String>{}
        : await _missingFoldersUnder(exportDirPath, _attachmentFoldersOf(chats));

    var inserted = 0;
    var updated = 0;
    var unchanged = 0;
    var outside = 0;
    var linksFound = 0;
    var filesExtracted = 0;
    var filesUnsupported = 0;
    var filesSkippedNoFolder = 0;

    for (final chat in chats) {
      final inWindow = chat.messages.where((m) => !m.sentAt.isBefore(cutoff)).toList();
      outside += chat.messages.length - inWindow.length;

      final result = await sources.upsert(
        type: 'telegram',
        externalId: chat.externalId,
        displayName: chat.name,
        kind: chat.kind,
        now: now,
      );
      final sourceId = result.source.id!;
      if (result.created) await sources.setEnabled(sourceId, true);

      final byId = {for (final message in inWindow) message.messageId: message};
      for (final m in inWindow) {
        final resolvedFiles = <ResolvedFile>[];
        for (final f in m.files) {
          final folder = _attachmentFolderOf(f.path);
          if (folder != null && missingFolders.contains(folder)) {
            resolvedFiles.add(ResolvedFile(
              filename: f.filename,
              mimeType: f.mimeType,
              caption: f.caption,
              resolveState: ResolveState.unsupported,
              resolveError:
                  'The "$folder" attachments folder was not found next to '
                  'result.json. Re-export from Telegram Desktop with media '
                  'included to read this file.',
            ));
            filesSkippedNoFolder++;
            continue;
          }
          final parent = byId[m.replyTo]?.text.trim();
          final caption = f.caption?.trim();
          final context = [
            if (parent != null && parent.isNotEmpty)
              'Reply to message ${m.replyTo}: ${truncateUtf8(parent, 1000)}',
            if (m.text.trim().isNotEmpty) m.text.trim(),
            if (caption != null && caption.isNotEmpty && caption != m.text.trim()) caption,
          ].join('\n');
          final resolved = await _resolveFile(f, exportDirPath, truncateUtf8(context, 3500));
          resolvedFiles.add(resolved);
          if (resolved.resolveState == ResolveState.resolved) {
            filesExtracted++;
          } else {
            filesUnsupported++;
          }
        }
        linksFound += m.links.length;

        final stats = await collected.upsertMessage(
          sourceId: sourceId,
          messageId: m.messageId,
          sentAt: m.sentAt,
          now: now,
          text: m.text,
          sender: m.sender,
          replyTo: m.replyTo,
          links: m.links,
          files: resolvedFiles,
        );
        inserted += stats.inserted;
        updated += stats.updated;
        unchanged += stats.unchanged;
      }
    }
    return ImportSummary(
      chats: chats.length,
      inserted: inserted,
      updated: updated,
      unchanged: unchanged,
      outsideWindow: outside,
      linksFound: linksFound,
      filesExtracted: filesExtracted,
      filesUnsupported: filesUnsupported,
      filesSkippedNoAttachmentsFolder: filesSkippedNoFolder,
      attachmentsFolderMissing: missingFolders.isNotEmpty,
    );
  }

  Future<ResolvedFile> _resolveFile(DetectedFile f, String? exportDirPath, String context) async {
    final relativePath = f.path;
    if (relativePath == null || exportDirPath == null) {
      return ResolvedFile(
        filename: f.filename,
        mimeType: f.mimeType,
        caption: f.caption,
        resolveState: ResolveState.unsupported,
        resolveError: 'The file\'s location on disk is not known.',
      );
    }
    final absolutePath = resolveWithinDirectory(exportDirPath, relativePath);
    if (absolutePath == null) {
      return ResolvedFile(
        filename: f.filename,
        mimeType: f.mimeType,
        caption: f.caption,
        resolveState: ResolveState.unsupported,
        resolveError: 'The attachment path is invalid or points outside the export folder.',
      );
    }
    final filename = f.filename ?? p.basename(relativePath);
    try {
      if (relativePath.startsWith('(')) {
        throw const FileSystemException('Attachment placeholder');
      }
      final key = await attachmentStore.retain(absolutePath, filename: filename);
      return ResolvedFile(
        filename: filename,
        mimeType: f.mimeType,
        caption: f.caption,
        resolveState: ResolveState.resolved,
        storageKey: key,
        attachmentContext: context,
      );
    } on FileSystemException {
      return ResolvedFile(
        filename: f.filename,
        mimeType: f.mimeType,
        caption: f.caption,
        resolveState: ResolveState.failed,
        resolveError: 'The original file is missing or could not be copied.',
      );
    }
  }
}
