import 'dart:convert';

/// Number of bytes [s] occupies when UTF-8 encoded.
int utf8Length(String s) => utf8.encode(s).length;

/// Cuts [s] to at most [maxBytes] UTF-8 bytes without splitting a character.
String truncateUtf8(String s, int maxBytes) {
  if (utf8.encode(s).length <= maxBytes) return s;
  final buf = StringBuffer();
  var used = 0;
  for (final rune in s.runes) {
    final n = rune <= 0x7F
        ? 1
        : rune <= 0x7FF
            ? 2
            : rune <= 0xFFFF
                ? 3
                : 4;
    if (used + n > maxBytes) break;
    buf.writeCharCode(rune);
    used += n;
  }
  return buf.toString();
}

/// Lower-cased, whitespace-collapsed form. Used only to COMPARE text
/// (subjects, titles); never shown to the user.
String normalizeKey(String s) =>
    s.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

final RegExp _entityRef = RegExp('&(#x?[0-9a-fA-F]+|[a-zA-Z]+);');

const Map<String, String> _namedEntities = {
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': ' ',
  'mdash': '\u2014',
  'ndash': '\u2013',
  'hellip': '\u2026',
  'laquo': '\u00AB',
  'raquo': '\u00BB',
};

/// Decodes XML/HTML entities: the predefined and common named ones, plus
/// numeric character references (decimal and hex). An entity this does not
/// recognise is left exactly as it was rather than dropped.
String unescapeEntities(String s) {
  if (!s.contains('&')) return s;
  return s.replaceAllMapped(_entityRef, (m) {
    final body = m.group(1)!;
    final named = _namedEntities[body.toLowerCase()];
    if (named != null) return named;
    if (body.startsWith('#x') || body.startsWith('#X')) {
      final code = int.tryParse(body.substring(2), radix: 16);
      return code == null ? m.group(0)! : String.fromCharCode(code);
    }
    if (body.startsWith('#')) {
      final code = int.tryParse(body.substring(1));
      return code == null ? m.group(0)! : String.fromCharCode(code);
    }
    return m.group(0)!;
  });
}
