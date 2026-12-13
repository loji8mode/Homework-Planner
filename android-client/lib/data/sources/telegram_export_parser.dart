import 'dart:convert';

import '../../domain/source.dart';

/// The file is not a usable Telegram Desktop export.
class ImportFormatException implements Exception {
  const ImportFormatException(this.message);

  final String message;

  @override
  String toString() => 'ImportFormatException: $message';
}

class ParsedChat {
  const ParsedChat({
    required this.externalId,
    required this.name,
    required this.messages,
    this.kind,
  });

  /// The chat id as written in the export (as a string).
  final String externalId;
  final String name;

  /// Telegram chat type (private_group, public_supergroup, ...), if present.
  final String? kind;

  final List<ParsedMessage> messages;

  int countSince(DateTime cutoff) =>
      messages.where((m) => !m.sentAt.isBefore(cutoff)).length;
}

class ExportParseResult {
  const ExportParseResult({required this.chats, required this.skipped});

  final List<ParsedChat> chats;

  /// Why messages were dropped -> how many (service messages, media without
  /// text, ...). Lets the user see what the parser ignored.
  final Map<String, int> skipped;

  int get totalMessages => chats.fold(0, (sum, c) => sum + c.messages.length);

  int get totalLinks => chats.fold(
      0, (sum, c) => sum + c.messages.fold(0, (s, m) => s + m.links.length));

  int get totalFiles => chats.fold(
      0, (sum, c) => sum + c.messages.fold(0, (s, m) => s + m.files.length));
}

final RegExp _bareUrl = RegExp(r'https?://[^\s<>"]+', caseSensitive: false);

/// Parses the JSON that Telegram Desktop writes with
/// "Export chat history" -> "Machine-readable JSON".
///
/// Two shapes are accepted:
///  * one chat:      {"name": ..., "type": ..., "id": ..., "messages": [...]}
///  * whole account: {"chats": {"list": [ <chat>, <chat>, ... ]}, ...}
///
/// Every real message is kept, even one with no text of its own, as long as
/// it has a link or a file attachment - point 3's "messages that only
/// introduce a file or link". The `text` field is either a string or a list
/// mixing strings and formatting entities ({"type": "link"/"text_link", ...});
/// the pieces are concatenated for the message's own text, and any `link`/
/// `text_link` entity is additionally recorded as a link to fetch. A bare
/// URL in plain text that Telegram did not mark as an entity is caught by a
/// regex fallback. A `file` field on a message is recorded as an attachment;
/// which formats can actually be read is decided later, by
/// DocumentExtractor, not here. Dates in the export are local wall-clock
/// time without an offset, which is exactly what the rest of the app
/// expects.
///
/// Written from knowledge of the format, not from a sample file: run
/// tool/import_check.dart on a real export to see what was kept and skipped.
abstract final class TelegramExportParser {
  static ExportParseResult parse(String jsonText) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException catch (e) {
      throw ImportFormatException(
        'The file is not valid JSON (${e.message}). In Telegram Desktop choose '
        '"Export chat history" and format "Machine-readable JSON".',
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw const ImportFormatException(
        'The JSON does not look like a Telegram export (expected an object).',
      );
    }

    final chatMaps = <Map<String, dynamic>>[];
    final chats = decoded['chats'];
    if (chats is Map<String, dynamic> && chats['list'] is List) {
      for (final c in chats['list'] as List<dynamic>) {
        if (c is Map<String, dynamic>) chatMaps.add(c);
      }
    } else if (decoded['messages'] is List) {
      chatMaps.add(decoded);
    } else {
      throw const ImportFormatException(
        'This does not look like a Telegram Desktop export: '
        'neither "messages" nor "chats.list" was found.',
      );
    }

    final skipped = <String, int>{};
    final parsed = <ParsedChat>[];
    for (final c in chatMaps) {
      final chat = _parseChat(c, skipped);
      if (chat != null) parsed.add(chat);
    }
    return ExportParseResult(chats: parsed, skipped: skipped);
  }

  static ParsedChat? _parseChat(Map<String, dynamic> c, Map<String, int> skipped) {
    final rawMessages = c['messages'];
    if (rawMessages is! List) return null; // e.g. a chat exported without history

    void skip(String reason) => skipped[reason] = (skipped[reason] ?? 0) + 1;

    final nameRaw = c['name'];
    final name = (nameRaw is String && nameRaw.trim().isNotEmpty)
        ? nameRaw.trim()
        : 'Unnamed chat';
    final idRaw = c['id'];
    final externalId =
        (idRaw is num || idRaw is String) ? idRaw.toString() : 'name:$name';
    final typeRaw = c['type'];
    final kind = typeRaw is String && typeRaw.isNotEmpty ? typeRaw : null;

    final messages = <ParsedMessage>[];
    for (final raw in rawMessages) {
      if (raw is! Map<String, dynamic>) {
        skip('malformed message entry');
        continue;
      }
      final type = raw['type'];
      if (type == 'service') {
        skip('service message');
        continue;
      }
      if (type != null && type != 'message') {
        skip('unsupported message type');
        continue;
      }
      final id = raw['id'];
      if (id == null) {
        skip('message without id');
        continue;
      }

      final textField = raw['text'];
      final text = _flatten(textField).trim();
      final links = _links(textField, text);
      final files = _files(raw, text);

      if (text.isEmpty && links.isEmpty && files.isEmpty) {
        skip('no text, link or file (media, sticker, ...)');
        continue;
      }
      final date = raw['date'];
      var when = date is String ? DateTime.tryParse(date) : null;
      if (when == null) {
        skip('missing or invalid date');
        continue;
      }
      if (when.isUtc) when = when.toLocal();

      final fromRaw = raw['from'];
      final sender =
          (fromRaw is String && fromRaw.trim().isNotEmpty) ? fromRaw.trim() : null;
      final replyRaw = raw['reply_to_message_id'];
      final reply =
          (replyRaw is num || replyRaw is String) ? replyRaw.toString() : null;

      messages.add(ParsedMessage(
        messageId: id.toString(),
        text: text,
        sentAt: when,
        sender: sender,
        replyTo: reply,
        links: links,
        files: files,
      ));
    }
    return ParsedChat(
      externalId: externalId,
      name: name,
      kind: kind,
      messages: messages,
    );
  }

  /// `text` is a string, or a list of strings and {"type", "text"} entities.
  static String _flatten(Object? text) {
    if (text is String) return text;
    if (text is List) {
      final b = StringBuffer();
      for (final part in text) {
        if (part is String) {
          b.write(part);
        } else if (part is Map<String, dynamic>) {
          final t = part['text'];
          if (t is String) b.write(t);
        }
      }
      return b.toString();
    }
    return '';
  }

  /// Links from structured `link`/`text_link` entities in [textField] (when
  /// it is the list form), plus any bare `https?://` URL still present in the
  /// flattened [flatText] that was not already captured that way. Order
  /// preserved, duplicates removed.
  static List<DetectedLink> _links(Object? textField, String flatText) {
    final seen = <String>{};
    final out = <DetectedLink>[];
    void add(String? url) {
      final u = url?.trim();
      if (u == null || u.isEmpty || !seen.add(u)) return;
      out.add(DetectedLink(u));
    }

    if (textField is List) {
      for (final part in textField) {
        if (part is! Map<String, dynamic>) continue;
        final type = part['type'];
        if (type == 'link') {
          add(part['text'] as String?);
        } else if (type == 'text_link') {
          final href = part['href'];
          add(href is String ? href : part['text'] as String?);
        }
      }
    }
    for (final m in _bareUrl.allMatches(flatText)) {
      var url = m.group(0)!;
      while (url.isNotEmpty && '.,;:!?)]}'.contains(url[url.length - 1])) {
        url = url.substring(0, url.length - 1);
      }
      add(url);
    }
    return out;
  }

  /// A `file`-bearing message is an attachment (document/PDF/DOCX/TXT/...).
  /// A bare `photo` (no `file`) is an image, out of scope for text
  /// extraction, and is not recorded here.
  static List<DetectedFile> _files(Map<String, dynamic> raw, String flatText) {
    final path = raw['file'];
    if (path is! String || path.isEmpty) return const [];
    final filenameRaw = raw['file_name'];
    return [
      DetectedFile(
        path: path,
        filename: filenameRaw is String && filenameRaw.isNotEmpty ? filenameRaw : null,
        mimeType: raw['mime_type'] is String ? raw['mime_type'] as String : null,
        caption: flatText.isEmpty ? null : flatText,
      ),
    ];
  }
}
