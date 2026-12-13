import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import '../../domain/text_utils.dart';


enum ExtractOutcome { ok, unsupported, failed }

class ExtractResult {
  const ExtractResult.ok(this.text)
      : outcome = ExtractOutcome.ok,
        error = null;
  const ExtractResult.unsupported(this.error)
      : outcome = ExtractOutcome.unsupported,
        text = null;
  const ExtractResult.failed(this.error)
      : outcome = ExtractOutcome.failed,
        text = null;

  final ExtractOutcome outcome;
  final String? text;
  final String? error;

  bool get isOk => outcome == ExtractOutcome.ok;
}

/// Extracts plain text from a small set of educational document formats
/// (point 3 of the milestone: PDF/DOCX/TXT are the priority, not a general
/// file manager). Each byte cap and format is deliberately narrow: this
/// reads a few kilobytes of homework text, not a document archive.
///
/// PDF is NOT implemented yet. Real PDF text extraction needs content-stream
/// and font-encoding parsing that deserves its own verified package rather
/// than a hand-rolled parser; until that spike happens, a PDF is reported as
/// [ExtractResult.unsupported] rather than pretending to read it.
abstract final class DocumentExtractor {
  static const int maxBytes = 5 * 1024 * 1024;

  /// Picks an extractor from [mimeType] (preferred) or, if that is missing or
  /// generic, from the file extension in [filename].
  static Future<ExtractResult> extractFile(
    String path, {
    String? mimeType,
    String? filename,
  }) async {
    final List<int> bytes;
    try {
      final file = File(path);
      final length = await file.length();
      if (length > maxBytes) {
        return ExtractResult.unsupported(
          'File is ${(length / 1024).round()} KB; the limit is '
          '${maxBytes ~/ 1024} KB.',
        );
      }
      bytes = await file.readAsBytes();
    } on FileSystemException catch (e) {
      return ExtractResult.failed('Cannot read the file: ${e.message}');
    }

    final format = _formatOf(mimeType, filename ?? path);
    switch (format) {
      case _Format.txt:
        return extractTxtBytes(bytes);
      case _Format.docx:
        return extractDocxBytes(bytes);
      case _Format.pdf:
        return const ExtractResult.unsupported(
          'PDF text extraction is not implemented yet.',
        );
      case _Format.unknown:
        return ExtractResult.unsupported(
          'Unsupported file type${filename != null ? ' ($filename)' : ''}.',
        );
    }
  }

  static ExtractResult extractTxtBytes(List<int> bytes) {
    try {
      return ExtractResult.ok(utf8.decode(bytes));
    } on FormatException {
      // Not UTF-8: fall back to Latin-1, which never throws, so a mislabeled
      // legacy-encoded file still yields readable-ish text rather than
      // nothing.
      return ExtractResult.ok(latin1.decode(bytes));
    }
  }

  static ExtractResult extractDocxBytes(List<int> bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (e) {
      return ExtractResult.failed('Not a readable .docx file: $e');
    }
    ArchiveFile? document;
    for (final f in archive) {
      if (f.isFile && f.name == 'word/document.xml') {
        document = f;
        break;
      }
    }
    if (document == null) {
      return const ExtractResult.failed(
        'word/document.xml was not found inside the file.',
      );
    }
    final String xml;
    try {
      xml = utf8.decode(document.content as List<int>);
    } catch (e) {
      return ExtractResult.failed('Could not decode word/document.xml: $e');
    }
    final text = extractTextFromWordDocumentXml(xml).trim();
    return text.isEmpty
        ? const ExtractResult.unsupported('The document has no readable text.')
        : ExtractResult.ok(text);
  }
}

enum _Format { txt, docx, pdf, unknown }

_Format _formatOf(String? mimeType, String nameOrPath) {
  switch (mimeType) {
    case 'text/plain':
      return _Format.txt;
    case 'application/vnd.openxmlformats-officedocument.wordprocessingml.document':
      return _Format.docx;
    case 'application/pdf':
      return _Format.pdf;
  }
  final lower = nameOrPath.toLowerCase();
  if (lower.endsWith('.txt')) return _Format.txt;
  if (lower.endsWith('.docx')) return _Format.docx;
  if (lower.endsWith('.pdf')) return _Format.pdf;
  return _Format.unknown;
}

/// Extracts readable text from a Word `word/document.xml` payload: the
/// content of every text run (`<w:t>`), with `<w:p>` as a paragraph break and
/// `<w:tab/>`/`<w:br/>` as a tab/line break. This is a small, dependency-free
/// reader for exactly OOXML's run/paragraph structure - not a general XML or
/// HTML parser - which keeps it predictable against real Word output. Pure
/// and independently testable without a real .docx file.
String extractTextFromWordDocumentXml(String xml) {
  final buffer = StringBuffer();
  final tagOrText = RegExp(r'<[^>]+>|[^<]+');
  var insideText = false;
  for (final m in tagOrText.allMatches(xml)) {
    final piece = m.group(0)!;
    if (!piece.startsWith('<')) {
      if (insideText) buffer.write(unescapeEntities(piece));
      continue;
    }
    final tag = piece.toLowerCase();
    if (RegExp(r'^<w:t\b').hasMatch(tag) && !tag.endsWith('/>')) {
      insideText = true;
    } else if (tag.startsWith('</w:t')) {
      insideText = false;
    } else if (tag.startsWith('<w:p ') || tag == '<w:p>' || tag.startsWith('<w:p/')) {
      buffer.write('\n');
    } else if (tag.startsWith('<w:br')) {
      buffer.write('\n');
    } else if (tag.startsWith('<w:tab')) {
      buffer.write('\t');
    }
  }
  return buffer.toString();
}
