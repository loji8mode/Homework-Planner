import 'academic_recognition.dart';
import 'schedule_deadline.dart';

enum TaskPriority {
  low,
  medium,
  high;

  static TaskPriority? parse(Object? v) {
    if (v is! String) return null;
    for (final p in values) {
      if (p.name == v) return p;
    }
    return null;
  }
}

enum ServerTaskStatus {
  open,
  done,
  cancelled;

  static ServerTaskStatus? parse(Object? v) {
    if (v is! String) return null;
    for (final s in values) {
      if (s.name == v) return s;
    }
    return null;
  }
}

enum TaskPersonalStatus {
  unknown,
  needsPreparation,
  readyToSubmit,
  submitted;

  static TaskPersonalStatus parse(Object? value) =>
      values.where((status) => status.name == value).firstOrNull ?? unknown;
}

enum TaskRecordType {
  assignment,
  academicEvent;

  static TaskRecordType parse(Object? value) =>
      values.where((type) => type.name == value).firstOrNull ?? assignment;
}

/// Evidence for a task, expressed with the phone's REAL identifiers (the
/// per-batch aliases sent to the PC are resolved before a task is stored).
class SourceRef {
  const SourceRef({
    required this.type,
    this.chatId,
    this.messageId,
    this.siteId,
    this.pageKey,
    this.pageUrl,
    this.assignmentId,
    this.origin,
    this.filename,
    this.viaChatId,
    this.viaMessageId,
    this.attachmentId,
    this.storageKey,
  });

  const SourceRef.telegram({required this.chatId, required this.messageId})
      : type = 'telegram',
        siteId = null,
        pageKey = null,
        pageUrl = null,
        assignmentId = null,
        origin = null,
        filename = null,
        viaChatId = null,
        viaMessageId = null,
        attachmentId = null,
        storageKey = null;

  const SourceRef.website({
    required this.siteId,
    required this.pageKey,
    this.pageUrl,
    this.assignmentId,
    this.origin,
    this.filename,
    this.viaChatId,
    this.viaMessageId,
    this.attachmentId,
    this.storageKey,
  })  : type = 'website',
        chatId = null,
        messageId = null;

  /// 'telegram' or 'website'.
  final String type;
  final String? chatId;
  final String? messageId;
  final String? siteId;
  final String? pageKey;
  final String? pageUrl;
  final String? assignmentId;

  /// Set only for a 'website' source that did not come from a real
  /// educational site: 'telegram_link' (a page fetched from a link found in
  /// a Telegram message) or 'telegram_file' (text extracted from a Telegram
  /// attachment). Null for a real website page or a plain telegram source.
  final String? origin;

  /// [origin] 'telegram_file' only: the original file name.
  final String? filename;

  /// [origin] set: the real Telegram chat/message this evidence was found
  /// in, so the UI can show "linked page, from message 12345" and the
  /// original message stays traceable even though it is a separate source.
  final String? viaChatId;
  final String? viaMessageId;
  final int? attachmentId;
  final String? storageKey;

  /// Identity of the evidence, used for de-duplication.
  String get key =>
      type == 'telegram' ? 'tg|$chatId|$messageId' : 'web|$siteId|$pageKey';

  @override
  bool operator ==(Object other) => other is SourceRef && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

/// A task exactly as the PC returned it, after validation and alias
/// resolution. Not yet merged with anything stored on the phone.
class ExtractedTask {
  const ExtractedTask({
    required this.serverTaskId,
    required this.title,
    required this.confidence,
    required this.sources,
    this.subject,
    this.subjectId,
    this.scheduleReference,
    this.academicEvidence,
    this.scheduleIntent,
    this.description,
    this.deadline,
    this.deadlineSource,
    this.priority,
    this.status,
  });

  /// Random per job on the PC - NOT stable across jobs. Never use as identity.
  final String serverTaskId;
  final VerifiedAcademicEvidence? academicEvidence;
  final String? subject;
  final int? subjectId;
  final int? scheduleReference;
  final ScheduleDeadlineIntent? scheduleIntent;
  final String title;
  final String? description;

  /// "YYYY-MM-DD" or null.
  final String? deadline;

  /// null = as returned by the PC (or absent). 'timetable' = filled in on the
  /// phone by [applyTimetable], never by the LLM.
  final String? deadlineSource;
  final TaskPriority? priority;
  final ServerTaskStatus? status;
  final double confidence;
  final List<SourceRef> sources;
}

/// A task in the phone's own database.
class StoredTask {
  const StoredTask({
    required this.id,
    required this.serverTaskId,
    required this.title,
    required this.confidence,
    required this.sources,
    required this.firstSeenAt,
    required this.lastSeenAt,
    this.subject,
    this.subjectId,
    this.subjectManual = false,
    this.scheduleReference,
    this.scheduleIntent,
    this.description,
    this.deadline,
    this.deadlineSource,
    this.serverPriority,
    this.serverStatus,
    this.completedAt,
    this.personalStatus = TaskPersonalStatus.unknown,
    this.recordType = TaskRecordType.assignment,
  });

  /// Null until the task has been inserted.
  final int? id;
  final String serverTaskId;
  final String? subject;
  final int? subjectId;
  final bool subjectManual;
  final int? scheduleReference;
  final ScheduleDeadlineIntent? scheduleIntent;
  final String title;
  final String? description;
  final String? deadline;

  /// null when [deadline] came from the PC (or is null); 'timetable' when it
  /// was filled in on the phone by [applyTimetable]. Only meaningful together
  /// with [deadline] - it is null whenever [deadline] is null.
  final String? deadlineSource;

  /// Informational only: computed by the PC at job time, so it goes stale.
  /// The UI derives urgency from [deadline] instead.
  final TaskPriority? serverPriority;
  final ServerTaskStatus? serverStatus;
  final TaskPersonalStatus personalStatus;
  final TaskRecordType recordType;
  final double confidence;
  final List<SourceRef> sources;

  /// Set by the USER (checkbox). A re-sync never changes it.
  final DateTime? completedAt;
  final DateTime firstSeenAt;
  final DateTime lastSeenAt;

  bool get isDone => completedAt != null;

  /// Replaces fields with the given NON-NULL values; a null argument means
  /// "keep the current value". Use [withCompletedAt] to clear completion.
  StoredTask copyWith({
    int? id,
    String? serverTaskId,
    String? subject,
    int? subjectId,
    int? scheduleReference,
    ScheduleDeadlineIntent? scheduleIntent,
    String? title,
    String? description,
    String? deadline,
    String? deadlineSource,
    TaskPriority? serverPriority,
    ServerTaskStatus? serverStatus,
    double? confidence,
    List<SourceRef>? sources,
    DateTime? lastSeenAt,
    TaskPersonalStatus? personalStatus,
    TaskRecordType? recordType,
    bool clearDeadlineSource = false,
    bool clearDeadline = false,
  }) =>
      StoredTask(
        id: id ?? this.id,
        serverTaskId: serverTaskId ?? this.serverTaskId,
        subject: subject ?? this.subject,
        subjectId: subjectId ?? this.subjectId,
        subjectManual: subjectManual,
        scheduleReference: scheduleReference ?? this.scheduleReference,
        scheduleIntent: scheduleIntent ?? this.scheduleIntent,
        title: title ?? this.title,
        description: description ?? this.description,
        deadline: clearDeadline ? null : deadline ?? this.deadline,
        deadlineSource: clearDeadlineSource ? null : deadlineSource ?? this.deadlineSource,
        serverPriority: serverPriority ?? this.serverPriority,
        serverStatus: serverStatus ?? this.serverStatus,
        confidence: confidence ?? this.confidence,
        sources: sources ?? this.sources,
        completedAt: completedAt,
        personalStatus: personalStatus ?? this.personalStatus,
        recordType: recordType ?? this.recordType,
        firstSeenAt: firstSeenAt,
        lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      );

  StoredTask withCompletedAt(DateTime? value) => StoredTask(
        id: id,
        serverTaskId: serverTaskId,
        subject: subject,
        subjectId: subjectId,
        subjectManual: subjectManual,
        scheduleReference: scheduleReference,
        scheduleIntent: scheduleIntent,
        title: title,
        description: description,
        deadline: deadline,
        deadlineSource: deadlineSource,
        serverPriority: serverPriority,
        serverStatus: serverStatus,
        confidence: confidence,
        sources: sources,
        completedAt: value,
        personalStatus: personalStatus,
        recordType: recordType,
        firstSeenAt: firstSeenAt,
        lastSeenAt: lastSeenAt,
      );
}
