import '../domain/date_utils.dart';
import '../domain/urgency.dart';
import '../services/sync_service.dart';

const List<String> _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const List<String> _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String bucketLabel(DueBucket b) => switch (b) {
      DueBucket.overdue => 'Overdue',
      DueBucket.today => 'Due today',
      DueBucket.tomorrow => 'Due tomorrow',
      DueBucket.thisWeek => 'This week',
      DueBucket.later => 'Later',
      DueBucket.undated => 'No deadline',
    };

/// "Fri 12 Sep", or null when there is no valid deadline.
String? formatDate(String? deadline) {
  if (deadline == null) return null;
  final d = parseIsoDate(deadline);
  if (d == null) return null;
  return '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';
}

/// Short human text: "Overdue by 2 days", "Today", "Tomorrow", "Fri 12 Sep".
String formatDue(String? deadline, DateTime today) {
  final days = Urgency.daysLeft(deadline, today);
  if (days == null) return 'No deadline';
  if (days < 0) return 'Overdue by ${-days} day${days == -1 ? '' : 's'}';
  if (days == 0) return 'Today';
  if (days == 1) return 'Tomorrow';
  return formatDate(deadline) ?? 'No deadline';
}

/// One-line result of a sync run, meant to follow "Last sync: ".
String syncOutcomeText(SyncReport r) => switch (r.outcome) {
      SyncOutcome.completed =>
        '${r.tasksInserted} new, ${r.tasksUpdated} updated task(s)',
      SyncOutcome.nothingToDo => 'nothing to send',
      SyncOutcome.notConfigured => 'not configured',
      SyncOutcome.authRejected => 'the PC rejected the token',
      SyncOutcome.unreachable => 'the PC is unreachable',
      SyncOutcome.serverBusy => 'the PC is busy',
      SyncOutcome.llmUnavailable => 'the model is unavailable on the PC',
      SyncOutcome.stillProcessing => 'the PC is still processing',
      SyncOutcome.needsAttention => 'a batch needs attention',
    };
