import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/date_utils.dart';
import 'package:homework_planner/domain/text_utils.dart';

void main() {
  group('UTF-8 helpers', () {
    test('counts bytes, not characters (Cyrillic is 2 bytes per letter)', () {
      expect('Привіт'.length, 6);
      expect(utf8Length('Привіт'), 12);
    });

    test('truncateUtf8 never splits a character', () {
      expect(truncateUtf8('Привіт', 5), 'Пр');
      expect(truncateUtf8('Привіт', 12), 'Привіт');
      expect(truncateUtf8('a😀', 4), 'a');
      expect(truncateUtf8('abc', 10), 'abc');
      expect(utf8Length(truncateUtf8('я' * 3000, 4000)), 4000);
    });

    test('normalizeKey trims, collapses whitespace and lower-cases', () {
      expect(normalizeKey('  Математика \n '), 'математика');
      expect(normalizeKey('Параграф   12'), 'параграф 12');
    });
  });

  group('date helpers', () {
    test('parseIsoDate accepts only real calendar dates', () {
      expect(parseIsoDate('2026-09-20'), isNotNull);
      expect(parseIsoDate('2028-02-29'), isNotNull); // leap year
      expect(parseIsoDate('2026-02-29'), isNull);
      expect(parseIsoDate('2026-02-30'), isNull);
      expect(parseIsoDate('2026-13-01'), isNull);
      expect(parseIsoDate('2026-9-2'), isNull);
      expect(parseIsoDate('20260920'), isNull);
      expect(parseIsoDate('15.09.2026'), isNull);
      expect(parseIsoDate(''), isNull);
    });

    test('daysBetween counts whole days across month and year ends', () {
      expect(daysBetween('2026-09-20', '2026-09-21'), 1);
      expect(daysBetween('2026-09-30', '2026-10-02'), 2);
      expect(daysBetween('2026-12-31', '2027-01-01'), 1);
      expect(daysBetween('2026-09-20', '2026-09-18'), -2);
      expect(daysBetween('2026-09-20', '2026-09-20'), 0);
      expect(daysBetween('2026-09-20', 'nonsense'), isNull);
    });

    test('formatLocalIsoDateTime is local wall-clock time without an offset', () {
      final s = formatLocalIsoDateTime(DateTime(2026, 9, 5, 7, 3, 9));
      expect(s, '2026-09-05T07:03:09');
      expect(s.contains('Z'), isFalse);
      expect(s.contains('+'), isFalse);
    });

    test('formatLocalIsoDateTime converts UTC input to local time', () {
      final utc = DateTime.utc(2026, 9, 5, 23, 30);
      expect(formatLocalIsoDateTime(utc), formatLocalIsoDateTime(utc.toLocal()));
    });

    test('formatIsoDate pads month and day', () {
      expect(formatIsoDate(DateTime(2026, 1, 2)), '2026-01-02');
    });
  });
}
