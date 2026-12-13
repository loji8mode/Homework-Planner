/// Date-only values in this app are ISO strings "YYYY-MM-DD" (the format the
/// PC returns in `deadline`). Comparisons use UTC midnight so that daylight
/// saving changes can never shift a day count.
final RegExp _isoDate = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

/// Strictly parses "YYYY-MM-DD"; returns null for anything else, including
/// impossible calendar dates such as 2026-02-30.
DateTime? parseIsoDate(String s) {
  final m = _isoDate.firstMatch(s);
  if (m == null) return null;
  final y = int.parse(m.group(1)!);
  final mo = int.parse(m.group(2)!);
  final d = int.parse(m.group(3)!);
  final dt = DateTime.utc(y, mo, d);
  if (dt.year != y || dt.month != mo || dt.day != d) return null;
  return dt;
}

String _pad(int v, [int width = 2]) => v.toString().padLeft(width, '0');

/// "YYYY-MM-DD" from the fields of [d] as they are (no time zone conversion).
String formatIsoDate(DateTime d) =>
    '${_pad(d.year, 4)}-${_pad(d.month)}-${_pad(d.day)}';

/// Local wall-clock time WITHOUT offset, e.g. 2026-09-10T18:30:00.
///
/// The PC resolves "today"/"tomorrow" from the first 10 characters of
/// `current_datetime` and ignores `timezone` for date maths, so this must be
/// the user's local time, never UTC.
String formatLocalIsoDateTime(DateTime d) {
  final l = d.isUtc ? d.toLocal() : d;
  return '${formatIsoDate(l)}T${_pad(l.hour)}:${_pad(l.minute)}:${_pad(l.second)}';
}

/// Whole days from [fromIso] to [toIso] (negative if [toIso] is earlier);
/// null if either is not a valid date.
int? daysBetween(String fromIso, String toIso) {
  final a = parseIsoDate(fromIso);
  final b = parseIsoDate(toIso);
  if (a == null || b == null) return null;
  return b.difference(a).inDays;
}
