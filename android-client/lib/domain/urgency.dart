import 'date_utils.dart';
import 'task.dart';

enum DueBucket { overdue, today, tomorrow, thisWeek, later, undated }

/// Deterministic, phone-side urgency. The PC's `priority` is computed once at
/// job time and goes stale, so the UI derives urgency from the deadline.
abstract final class Urgency {
  static int? daysLeft(String? deadline, DateTime today) {
    if (deadline == null) return null;
    return daysBetween(formatIsoDate(today), deadline);
  }

  static DueBucket bucket(String? deadline, DateTime today) {
    final d = daysLeft(deadline, today);
    if (d == null) return DueBucket.undated;
    if (d < 0) return DueBucket.overdue;
    if (d == 0) return DueBucket.today;
    if (d == 1) return DueBucket.tomorrow;
    if (d <= 7) return DueBucket.thisWeek;
    return DueBucket.later;
  }

  /// Same thresholds as the PC's TaskPostProcessor (<=1 day high, <=3 medium).
  static TaskPriority? priority(String? deadline, DateTime today) {
    final d = daysLeft(deadline, today);
    if (d == null) return null;
    if (d <= 1) return TaskPriority.high;
    if (d <= 3) return TaskPriority.medium;
    return TaskPriority.low;
  }
}

/// Open tasks first (overdue, today, ... undated), then completed ones.
List<StoredTask> sortForDisplay(Iterable<StoredTask> tasks, DateTime today) {
  int rank(StoredTask t) =>
      t.isDone ? 100 : Urgency.bucket(t.deadline, today).index;
  final list = tasks.toList();
  list.sort((a, b) {
    final r = rank(a).compareTo(rank(b));
    if (r != 0) return r;
    final da = a.deadline ?? '9999-99-99';
    final db = b.deadline ?? '9999-99-99';
    final d = da.compareTo(db);
    if (d != 0) return d;
    return a.title.compareTo(b.title);
  });
  return list;
}
