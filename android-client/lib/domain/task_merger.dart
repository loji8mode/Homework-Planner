import 'college.dart';
import 'task.dart';
import 'text_utils.dart';

class MergeResult {
  const MergeResult({
    required this.changed,
    required this.inserted,
    required this.updated,
  });

  /// Tasks to save: new ones (id == null) and updated existing ones.
  final List<StoredTask> changed;
  final int inserted;
  final int updated;
}

/// Deterministic phone-side de-duplication.
///
/// The PC's task_id is random per job, so the same homework mentioned again in
/// a later batch comes back as a "new" task. Two tasks are the same when
///   (R2) they share at least one source (same message / page), have the same
///        title, and their subject and deadline are compatible; or
///   (R1) they have the same subject AND the same deadline, both non-null -
///        the rule the PC itself uses inside one job.
/// Known limitation (inherited from the PC): R1 also merges two genuinely
/// different assignments of one subject that are due on the same day. The
/// merged task keeps the sources of both, so the evidence stays visible.
///
/// The user's own state (completedAt) is never touched.
class TaskMerger {
  const TaskMerger();

  MergeResult merge({
    required List<StoredTask> existing,
    required List<ExtractedTask> incoming,
    required DateTime now,
  }) {
    final working = List<StoredTask>.of(existing);
    final changedIndexes = <int>{};

    for (final task in incoming) {
      final idx = _findMatch(working, task);
      if (idx == -1) {
        working.add(StoredTask(
          id: null,
          serverTaskId: task.serverTaskId,
          subject: task.subject,
          subjectId: task.subjectId,
          scheduleReference: task.scheduleReference,
          scheduleIntent: task.scheduleIntent,
          title: task.title,
          description: task.description,
          deadline: task.deadline,
          deadlineSource: task.deadlineSource,
          serverPriority: task.priority,
          serverStatus: task.status,
          confidence: task.confidence,
          sources: List<SourceRef>.of(task.sources),
          completedAt: null,
          firstSeenAt: now,
          lastSeenAt: now,
        ));
        changedIndexes.add(working.length - 1);
      } else {
        working[idx] = _mergeInto(working[idx], task, now);
        changedIndexes.add(idx);
      }
    }

    final sorted = changedIndexes.toList()..sort();
    return MergeResult(
      changed: [for (final i in sorted) working[i]],
      inserted: working.length - existing.length,
      updated: sorted.where((i) => i < existing.length).length,
    );
  }

  String? _subjectKey(String? s) {
    if (s == null) return null;
    final k = normalizeKey(s);
    return k.isEmpty ? null : k;
  }

  String? _collegeAssignment(List<SourceRef> sources) {
    final reference = sources.where(
      (s) => s.siteId == collegeOrigin.host && s.assignmentId != null,
    ).firstOrNull;
    return reference == null ? null : collegeProfile(reference.pageKey) + reference.assignmentId!;
  }

  Set<String> _collegeProfiles(List<SourceRef> sources) => {
    for (final source in sources)
      if (source.siteId == collegeOrigin.host) collegeProfile(source.pageKey),
  };

  int _findMatch(List<StoredTask> working, ExtractedTask t) {
    final assignment = _collegeAssignment(t.sources);
    if (assignment != null) {
      return working.indexWhere((w) => _collegeAssignment(w.sources) == assignment);
    }
    final subjectKey = t.subjectId == null ? _subjectKey(t.subject) : 'id:${t.subjectId}';
    final titleKey = normalizeKey(t.title);
    final incomingSources = t.sources.where((s) => s.attachmentId == null).map((s) => s.key).toSet();

    // R2: shared evidence + same title + compatible subject/deadline.
    for (var i = 0; i < working.length; i++) {
      final w = working[i];
      final wSubject = w.subjectId == null ? _subjectKey(w.subject) : 'id:${w.subjectId}';
      final subjectOk = t.subjectId == null || w.subjectId == null
          ? (_subjectKey(t.subject) == null || _subjectKey(w.subject) == null ||
             _subjectKey(t.subject) == _subjectKey(w.subject))
          : subjectKey == wSubject;
      final deadlineOk =
          t.deadline == null || w.deadline == null || t.deadline == w.deadline ||
          ((t.deadlineSource == 'timetable') != (w.deadlineSource == 'timetable'));
      final sharesSource = w.sources.any((s) => incomingSources.contains(s.key));
      if (sharesSource && subjectOk && deadlineOk && normalizeKey(w.title) == titleKey) {
        return i;
      }
    }

    // R1: same subject and same deadline (both known).
    if (subjectKey != null && t.deadline != null) {
      final profile = _collegeProfiles(t.sources);
      for (var i = 0; i < working.length; i++) {
        final w = working[i];
        final hasAttachments = [...w.sources, ...t.sources].any((s) => s.attachmentId != null);
        final existingProfile = _collegeProfiles(w.sources);
        if (profile.isNotEmpty && existingProfile.isNotEmpty &&
            !existingProfile.any(profile.contains)) {
          continue;
        }
        if (_collegeAssignment(w.sources) == null &&
            (w.subjectId == null ? _subjectKey(w.subject) : 'id:${w.subjectId}') == subjectKey && w.deadline == t.deadline &&
            (!hasAttachments || normalizeKey(w.title) == titleKey)) {
          return i;
        }
      }
    }
    return -1;
  }

  StoredTask _mergeInto(StoredTask w, ExtractedTask t, DateTime now) {
    final sources = List<SourceRef>.of(w.sources);
    final known = sources.map((s) => s.key).toSet();
    for (final s in t.sources) {
      if (known.add(s.key)) sources.add(s);
    }

    final authoritative = _collegeAssignment(t.sources) != null;
    final title = authoritative || t.title.length > w.title.length ? t.title : w.title;

    var description = w.description;
    final incomingDescription = t.description;
    if (incomingDescription != null && (authoritative ||
        (incomingDescription.isNotEmpty &&
         (description == null || incomingDescription.length > description.length)))) {
      description = incomingDescription;
    }

    // Keep the stored deadline unless absent or superseded by an explicit
    // server date. Carry the date's provenance along with it.
    final useIncoming = w.deadline == null ||
        (authoritative && w.deadlineSource != 'manual' &&
            (t.deadlineSource == 'website' || w.deadlineSource == 'website')) ||
        (w.deadlineSource == 'timetable' &&
            (t.deadline != null && t.deadlineSource != 'timetable' ||
             t.scheduleIntent != null && t.scheduleReference != null));
    final deadline = useIncoming ? t.deadline : w.deadline;
    final deadlineSource = useIncoming ? t.deadlineSource : w.deadlineSource;

    return w.copyWith(
      serverTaskId: t.serverTaskId,
      subjectId: w.subjectId ?? t.subjectId,
      scheduleReference: t.scheduleIntent != null && useIncoming
          ? t.scheduleReference
          : w.scheduleReference ?? t.scheduleReference,
      scheduleIntent: useIncoming ? t.scheduleIntent : w.scheduleIntent ?? t.scheduleIntent,
      subject: authoritative ? t.subject ?? w.subject : w.subject ?? t.subject,
      title: title,
      description: description,
      deadline: deadline,
      deadlineSource: deadlineSource,
      clearDeadlineSource: useIncoming && deadlineSource == null,
      clearDeadline: useIncoming && deadline == null,
      serverPriority: t.priority,
      serverStatus: t.status,
      confidence: t.confidence > w.confidence ? t.confidence : w.confidence,
      sources: sources,
      lastSeenAt: now,
    );
  }
}
