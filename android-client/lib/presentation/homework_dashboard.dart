import '../domain/task.dart';
import '../domain/text_utils.dart';
import '../domain/urgency.dart';

enum HomeworkCategory {
  toPrepare,
  readyToSubmit,
  academicEvents,
  needsVerification,
}

enum HomeworkView { todo, verification, all }

enum HomeworkState {
  preparation,
  ready,
  event,
  verification,
  submitted,
  completed,
  cancelled;

  bool get closed => switch (this) {
    submitted || completed || cancelled => true,
    _ => false,
  };
}

enum HomeworkSource {
  telegram,
  website,
  noSource;

  bool matches(StoredTask task) => switch (this) {
    telegram => task.sources.any(
      (source) =>
          source.type == 'telegram' ||
          source.viaChatId != null ||
          (source.origin?.startsWith('telegram_') ?? false),
    ),
    website => task.sources.any(
      (source) =>
          source.type == 'website' &&
          !(source.origin?.startsWith('telegram_') ?? false),
    ),
    noSource => task.sources.isEmpty,
  };
}

enum HomeworkSort { deadline, subject, status, recent }

enum HomeworkSection {
  overdue,
  today,
  tomorrow,
  thisWeek,
  later,
  undated,
  verification,
  pastEvents,
  closed,
}

class HomeworkFilters {
  const HomeworkFilters({
    this.deadline,
    this.status,
    this.type,
    this.source,
    this.showClosed,
    this.sort = HomeworkSort.deadline,
  });

  final DueBucket? deadline;
  final HomeworkState? status;
  final TaskRecordType? type;
  final HomeworkSource? source;
  final bool? showClosed;
  final HomeworkSort sort;

  bool get active =>
      deadline != null ||
      status != null ||
      type != null ||
      source != null ||
      showClosed != null ||
      sort != HomeworkSort.deadline;
}

class HomeworkEntry {
  HomeworkEntry(this.task, DateTime today, {this.subjectName})
    : days = Urgency.daysLeft(task.deadline, today),
      deadlineBucket = _bucket(task.deadline, today),
      state = _state(task);

  final StoredTask task;
  final String? subjectName;
  final int? days;
  final DueBucket deadlineBucket;
  final HomeworkState state;

  static HomeworkState _state(StoredTask task) {
    if (task.isDone) return HomeworkState.completed;
    if (task.personalStatus == TaskPersonalStatus.submitted) {
      return HomeworkState.submitted;
    }
    if (task.serverStatus == ServerTaskStatus.cancelled) {
      return HomeworkState.cancelled;
    }
    if (task.recordType == TaskRecordType.academicEvent) {
      return HomeworkState.event;
    }
    return switch (task.personalStatus) {
      TaskPersonalStatus.unknown => HomeworkState.verification,
      TaskPersonalStatus.needsPreparation => HomeworkState.preparation,
      TaskPersonalStatus.readyToSubmit => HomeworkState.ready,
      TaskPersonalStatus.submitted => HomeworkState.submitted,
    };
  }

  static DueBucket _bucket(String? deadline, DateTime today) {
    final bucket = Urgency.bucket(deadline, today);
    if (bucket == DueBucket.thisWeek &&
        Urgency.daysLeft(deadline, today)! > DateTime.sunday - today.weekday) {
      return DueBucket.later;
    }
    return bucket;
  }

  bool get pastEvent => state == HomeworkState.event && (days ?? 0) < 0;

  HomeworkCategory? get category => switch (state) {
    HomeworkState.preparation => HomeworkCategory.toPrepare,
    HomeworkState.ready => HomeworkCategory.readyToSubmit,
    HomeworkState.event when !pastEvent => HomeworkCategory.academicEvents,
    HomeworkState.verification => HomeworkCategory.needsVerification,
    _ => null,
  };

  HomeworkSection get section {
    if (state.closed) return HomeworkSection.closed;
    if (pastEvent) return HomeworkSection.pastEvents;
    if (state == HomeworkState.verification) {
      return HomeworkSection.verification;
    }
    return HomeworkSection.values[deadlineBucket.index];
  }

  bool get overdue => section == HomeworkSection.overdue;

  late final String subjectKey = homeworkSubjectKey(subjectName ?? task.subject ?? '');
  late final String titleKey = normalizeKey(task.title);
  late final String searchText = homeworkSubjectKey(
    '${task.title}\n${task.subject ?? ''}\n${subjectName ?? ''}\n${task.description ?? ''}',
  );

  DateTime get updatedAt => task.lastSeenAt.isAfter(task.firstSeenAt)
      ? task.lastSeenAt
      : task.firstSeenAt;
}

Map<HomeworkCategory, int> homeworkCounts(Iterable<HomeworkEntry> entries) {
  final counts = {for (final category in HomeworkCategory.values) category: 0};
  for (final entry in entries) {
    final category = entry.category;
    if (category != null) counts[category] = counts[category]! + 1;
  }
  return counts;
}

String homeworkSubjectKey(String text) =>
    normalizeKey(text).replaceAll(RegExp('[’‘ʼ]'), "'");

Iterable<HomeworkEntry> matchHomework(
  Iterable<HomeworkEntry> entries, {
  required HomeworkView view,
  HomeworkCategory? category,
  String search = '',
  HomeworkFilters filters = const HomeworkFilters(),
}) {
  final query = homeworkSubjectKey(search);
  final showClosed = filters.showClosed ?? (view == HomeworkView.all);
  return entries.where((entry) {
    if (entry.state.closed && !showClosed) return false;
    if (category != null && entry.category != category) return false;
    if (view == HomeworkView.todo &&
        !entry.state.closed &&
        (entry.category == null ||
            entry.category == HomeworkCategory.needsVerification)) {
      return false;
    }
    if (view == HomeworkView.verification &&
        entry.state != HomeworkState.verification) {
      return false;
    }
    return (filters.deadline == null ||
            filters.deadline == entry.deadlineBucket) &&
        (filters.status == null || filters.status == entry.state) &&
        (filters.type == null || filters.type == entry.task.recordType) &&
        (filters.source?.matches(entry.task) ?? true) &&
        (query.isEmpty || entry.searchText.contains(query));
  });
}

List<HomeworkEntry> sortHomework(
  Iterable<HomeworkEntry> entries,
  HomeworkSort sort,
) {
  final visible = entries.toList();

  int deadlineOrder(HomeworkEntry a, HomeworkEntry b) {
    final section = a.section.index.compareTo(b.section.index);
    return section != 0
        ? section
        : (a.days ?? 9999999).compareTo(b.days ?? 9999999);
  }

  visible.sort((a, b) {
    final primary = switch (sort) {
      HomeworkSort.deadline => deadlineOrder(a, b),
      HomeworkSort.subject =>
        (a.subjectKey.isEmpty ? '\uFFFF' : a.subjectKey).compareTo(
          b.subjectKey.isEmpty ? '\uFFFF' : b.subjectKey,
        ),
      HomeworkSort.status => a.state.index.compareTo(b.state.index),
      HomeworkSort.recent => b.updatedAt.compareTo(a.updatedAt),
    };
    if (primary != 0) return primary;
    final deadline = deadlineOrder(a, b);
    if (deadline != 0) return deadline;
    final title = a.titleKey.compareTo(b.titleKey);
    if (title != 0) return title;
    final id = (a.task.id ?? 0).compareTo(b.task.id ?? 0);
    if (id != 0) return id;
    return a.task.serverTaskId.compareTo(b.task.serverTaskId);
  });
  return visible;
}
