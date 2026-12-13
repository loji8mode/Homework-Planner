import 'dart:io';

import 'package:path/path.dart' as p;

import '../data/sources/document_extractor.dart';
import '../domain/source.dart';
import '../services/telegram_import_service.dart' show resolveWithinDirectory;
import 'diag_event.dart';

/// What the attachment path points at on disk.
enum PathClass {
  /// The export has no path for this file at all.
  noPath,

  /// Telegram's placeholder text, e.g. "(File not included. Change data
  /// exporting settings to download.)" - the file was never exported.
  placeholder,

  /// Absolute, backslashed, drive-lettered or `..` path (rejected by the app).
  unsafe,

  /// The attachments folder (e.g. `files/`) is not next to result.json.
  folderMissing,

  /// The path is safe but nothing exists there.
  notFound,

  /// The path is a directory.
  directory,

  /// A regular file exists.
  file,
}

class FileProbeResult {
  const FileProbeResult({
    required this.pathClass,
    required this.predictedState,
    required this.formatHint,
    required this.durationMs,
    this.absolutePath,
    this.sizeBytes,
    this.magicHex,
    this.error,
    this.textChars = 0,
    this.topFolder,
  });

  final PathClass pathClass;

  /// The state the importer will assign (it calls the same functions).
  final ResolveState predictedState;
  final String formatHint;
  final String? absolutePath;
  final int? sizeBytes;

  /// First bytes of the file in hex (e.g. `504b0304` = ZIP, `d0cf11e0` = OLE).
  final String? magicHex;
  final String? error;
  final int textChars;
  final String? topFolder;
  final int durationMs;

  bool get exists => pathClass == PathClass.file;

  /// A precise stable code for the DIAGNOSIS (more specific than the importer's
  /// generic read error).
  String? get diagnosticCode {
    if (predictedState == ResolveState.resolved) return null;
    return switch (pathClass) {
      PathClass.placeholder => DiagCode.attachmentPlaceholder,
      PathClass.notFound => DiagCode.attachmentNotFound,
      PathClass.unsafe => DiagCode.attachmentPathInvalid,
      PathClass.folderMissing => DiagCode.attachmentsDirMissing,
      PathClass.noPath => DiagCode.attachmentLocationUnknown,
      _ => DiagCode.forResolveError(predictedState, error),
    };
  }

  Map<String, Object?> toJson() => {
        'path_class': pathClass.name,
        'predicted_state': predictedState.name,
        'format_hint': formatHint,
        'exists': exists,
        'size_bytes': sizeBytes,
        'magic_hex': magicHex,
        'text_chars': textChars,
        'top_folder': topFolder,
        'error': error,
        'diagnostic_code': diagnosticCode,
        'duration_ms': durationMs,
      };
}

/// Replays what TelegramImportService does for a file attachment, WITHOUT
/// writing anything. It reuses the importer's own public pieces
/// ([resolveWithinDirectory], [DocumentExtractor.extractFile]); the order of
/// checks mirrors `TelegramImportService._resolveFile` and the missing-folder
/// rule in `importChats`. After a real import the CLI compares these
/// predictions with what SQLite holds, so any drift is reported, not hidden.
class FileProbe {
  FileProbe(this.exportDir, {this.metadataOnly = false});

  final bool metadataOnly;

  final String exportDir;

  Future<FileProbeResult> probe(DetectedFile f) {
    return probePath(f.path, mimeType: f.mimeType, filename: f.filename);
  }

  Future<FileProbeResult> probePath(
    String? relativePath, {
    String? mimeType,
    String? filename,
  }) async {
    final sw = Stopwatch()..start();
    final hint = formatHint(mimeType, filename ?? relativePath);
    FileProbeResult result({
      required PathClass cls,
      required ResolveState state,
      String? abs,
      int? size,
      String? magic,
      String? error,
      int chars = 0,
      String? folder,
    }) =>
        FileProbeResult(
          pathClass: cls,
          predictedState: state,
          formatHint: hint,
          durationMs: sw.elapsedMilliseconds,
          absolutePath: abs,
          sizeBytes: size,
          magicHex: magic,
          error: error,
          textChars: chars,
          topFolder: folder,
        );

    if (relativePath == null || relativePath.isEmpty) {
      return result(
        cls: PathClass.noPath,
        state: ResolveState.unsupported,
        error: 'The file\'s location on disk is not known.',
      );
    }
    final abs = resolveWithinDirectory(exportDir, relativePath);
    if (abs == null) {
      return result(
        cls: PathClass.unsafe,
        state: ResolveState.unsupported,
        error: 'The attachment path is invalid or points outside the export folder.',
      );
    }
    final parts = p.split(relativePath);
    final folder = parts.length > 1 ? parts.first : null;
    if (folder != null && !Directory(p.join(exportDir, folder)).existsSync()) {
      return result(
        cls: PathClass.folderMissing,
        state: ResolveState.unsupported,
        error: 'The "$folder" attachments folder was not found next to result.json.',
        folder: folder,
      );
    }

    final type = FileSystemEntity.typeSync(abs);
    final cls = relativePath.startsWith('(')
        ? PathClass.placeholder
        : switch (type) {
            FileSystemEntityType.file => PathClass.file,
            FileSystemEntityType.directory => PathClass.directory,
            _ => PathClass.notFound,
          };
    int? size;
    String? magic;
    if (type == FileSystemEntityType.file) {
      try {
        size = File(abs).lengthSync();
        final raf = File(abs).openSync();
        try {
          final bytes = raf.readSync(8);
          magic = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
        } finally {
          raf.closeSync();
        }
      } on FileSystemException {
        // leave size/magic null; the extractor below reports the read error
      }
    }

    if (metadataOnly) {
      final available = cls == PathClass.file && size != null && magic != null;
      return result(
        cls: cls, state: available ? ResolveState.resolved : ResolveState.failed,
        abs: abs, size: size, magic: magic, folder: folder,
        error: available ? null : 'The original file is missing or unreadable.',
      );
    }

    // An explicit extraction probe reads documents to diagnose format support.
    // (including a placeholder, which fails to read).
    final r = await DocumentExtractor.extractFile(abs, mimeType: mimeType, filename: filename);
    final state = switch (r.outcome) {
      ExtractOutcome.ok => ResolveState.resolved,
      ExtractOutcome.unsupported => ResolveState.unsupported,
      ExtractOutcome.failed => ResolveState.failed,
    };
    return result(
      cls: cls,
      state: state,
      abs: abs,
      size: size,
      magic: magic,
      error: r.error,
      chars: r.text?.length ?? 0,
      folder: folder,
    );
  }

  /// Diagnostic label only (docx / pdf / txt / other); the extractor makes the
  /// real decision.
  static String formatHint(String? mime, String? nameOrPath) {
    final m = (mime ?? '').toLowerCase();
    final n = (nameOrPath ?? '').toLowerCase();
    if (m.contains('wordprocessingml') || n.endsWith('.docx')) return 'docx';
    if (m == 'application/pdf' || n.endsWith('.pdf')) return 'pdf';
    if (m.startsWith('text/') || n.endsWith('.txt')) return 'txt';
    return 'other';
  }
}
