import 'dart:convert';

/// Short stable pseudonym for private labels (chat ids, file names) in shareable
/// output. FNV-1a, 32 bit. This is PSEUDONYMISATION, not anonymisation: short
/// guessable inputs can be brute-forced, so treat hashed output as low-risk,
/// not as secret.
String shortHash(String s) {
  var h = 0x811c9dc5;
  for (final b in utf8.encode(s)) {
    h ^= b;
    h = (h * 0x01000193) & 0xFFFFFFFF;
  }
  return h.toRadixString(16).padLeft(8, '0');
}

/// `file#1a2b3c4d.docx` for a file name, keeping only the extension.
String pseudonymFileName(String name) {
  final i = name.lastIndexOf('.');
  final ext = (i > 0 && i < name.length - 1 && name.length - i <= 9) ? name.substring(i) : '';
  return 'file#${shortHash(name)}$ext';
}
