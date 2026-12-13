import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/urgency.dart';
import 'package:homework_planner/presentation/formatting.dart';
import 'package:homework_planner/services/sync_service.dart';

void main() {
  // Monday 21 September 2026, late evening: only the date counts.
  final today = DateTime(2026, 9, 21, 23, 30);

  group('formatDue', () {
    test('relative wording for near deadlines', () {
      expect(formatDue(null, today), 'No deadline');
      expect(formatDue('2026-09-19', today), 'Overdue by 2 days');
      expect(formatDue('2026-09-20', today), 'Overdue by 1 day');
      expect(formatDue('2026-09-21', today), 'Today');
      expect(formatDue('2026-09-22', today), 'Tomorrow');
    });

    test('later deadlines show weekday, day and month', () {
      expect(formatDue('2026-09-25', today), 'Fri 25 Sep');
      expect(formatDue('2026-09-28', today), 'Mon 28 Sep');
      expect(formatDue('2027-01-05', today), 'Tue 5 Jan');
    });

    test('an invalid date is shown as no deadline', () {
      expect(formatDue('2026-02-30', today), 'No deadline');
      expect(formatDate('2026-02-30'), isNull);
      expect(formatDate(null), isNull);
    });
  });

  test('every due bucket has a label', () {
    for (final b in DueBucket.values) {
      expect(bucketLabel(b), isNotEmpty);
    }
    expect(bucketLabel(DueBucket.tomorrow), 'Due tomorrow');
    expect(bucketLabel(DueBucket.undated), 'No deadline');
  });

  test('syncOutcomeText describes every outcome in words, not enum names', () {
    for (final o in SyncOutcome.values) {
      final text = syncOutcomeText(SyncReport(outcome: o));
      expect(text, isNotEmpty, reason: o.name);
      // A leaked camelCase enum name (e.g. "nothingToDo") would match this.
      expect(RegExp(r'[a-z][A-Z]').hasMatch(text), isFalse, reason: o.name);
    }
    expect(
      syncOutcomeText(const SyncReport(
        outcome: SyncOutcome.completed,
        tasksInserted: 3,
        tasksUpdated: 1,
      )),
      '3 new, 1 updated task(s)',
    );
  });
}
