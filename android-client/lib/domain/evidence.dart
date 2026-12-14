import 'task.dart';

/// When the model cites a fetched link or an extracted file as evidence, the
/// Telegram message that link/file came from is not automatically part of
/// the task's sources - the model only saw the fetched content, not the
/// message. This adds the original message back as a sibling source, so the
/// UI can always show "linked page - via message 12345" and the person can
/// trace a task back to the chat it came from, per the traceability the
/// evidence model is meant to preserve.
///
/// Pure and deterministic: no network, no database. A message that is
/// already cited directly is not duplicated (SourceRef equality is by key).
List<ExtractedTask> expandParentEvidence(List<ExtractedTask> tasks) => [
      for (final t in tasks)
        if (!_needsExpansion(t))
          t
        else
          ExtractedTask(
            serverTaskId: t.serverTaskId,
    academicEvidence: t.academicEvidence,
            subject: t.subject,
    subjectId: t.subjectId,
    scheduleReference: t.scheduleReference,
    scheduleIntent: t.scheduleIntent,
            title: t.title,
            description: t.description,
            deadline: t.deadline,
            deadlineSource: t.deadlineSource,
            priority: t.priority,
            status: t.status,
            confidence: t.confidence,
            sources: _expand(t.sources),
          ),
    ];

bool _needsExpansion(ExtractedTask t) => t.sources.any(
      (s) => s.type == 'website' && s.origin != null && s.viaMessageId != null,
    );

List<SourceRef> _expand(List<SourceRef> sources) {
  final byKey = {for (final s in sources) s.key: s};
  final out = List<SourceRef>.of(sources);
  for (final s in sources) {
    if (s.type != 'website' || s.origin == null) continue;
    final chatId = s.viaChatId;
    final messageId = s.viaMessageId;
    if (chatId == null || messageId == null) continue;
    final parent = SourceRef.telegram(chatId: chatId, messageId: messageId);
    if (!byKey.containsKey(parent.key)) {
      byKey[parent.key] = parent;
      out.add(parent);
    }
  }
  return out;
}
