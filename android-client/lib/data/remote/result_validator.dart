import '../../domain/academic_recognition.dart';
import '../../domain/alias_map.dart';
import '../../domain/date_utils.dart';
import '../../domain/task.dart';

/// Thrown when a PC result does not satisfy the protocol. The whole result is
/// rejected (nothing is stored) and [problems] lists what was wrong.
class InvalidResultException implements Exception {
  const InvalidResultException(this.problems);

  final List<String> problems;

  @override
  String toString() => 'InvalidResultException: ${problems.join('; ')}';
}

/// Validates the JSON of GET /api/v1/jobs/{id}/result before anything is
/// accepted, and resolves the per-batch aliases in `sources` back to the
/// phone's real identifiers.
///
/// Strict on everything the schema constrains (types, enums, ranges, real
/// calendar dates, sources that must exist in the submitted batch). Unknown
/// extra keys are ignored on purpose, so an additive change of the server
/// does not break the app.
class ResultValidator {
  const ResultValidator();

  List<ExtractedTask> validate(
    Map<String, dynamic> json, {
    required String expectedJobId,
    required AliasMap aliases,
    Set<String>? approvedSubjectIds,
    Map<String, String> materialByAlias = const {},
    Set<String> approvedExistingIds = const {},
  }) {
    final problems = <String>[];
    void bad(String message) {
      if (problems.length < 25) problems.add(message);
    }

    final pv = json['protocol_version'];
    if (pv is! String || pv.split('.').first != '1') {
      bad('protocol_version must be a 1.x string');
    }
    if (aliases.attachments.isNotEmpty && pv != '1.1.0') {
      bad('attachment results require protocol 1.1.0');
    }
    if (json['job_id'] != expectedJobId) {
      bad('job_id does not match the submitted job');
    }
    if (json['status'] != 'completed') {
      bad('status must be "completed"');
    }

    final tasks = <ExtractedTask>[];
    final usedAttachments = <int>{};
    final rawTasks = json['tasks'];
    if (rawTasks is! List) {
      bad('tasks must be an array');
    } else {
      for (var i = 0; i < rawTasks.length; i++) {
        final t = _task(rawTasks[i], 'tasks[$i]', aliases, bad, approvedSubjectIds, materialByAlias, approvedExistingIds);
        if (t != null) {
          for (final source in t.sources) {
            final id = source.attachmentId;
            if (id != null && !usedAttachments.add(id)) {
              bad('an attachment is associated with multiple tasks');
            }
          }
          tasks.add(t);
        }
      }
    }

    if (problems.isNotEmpty) throw InvalidResultException(problems);
    return _collegeTasks(tasks, aliases);
  }

  List<ExtractedTask> _collegeTasks(List<ExtractedTask> tasks, AliasMap aliases) {
    final explicit = {
      for (final page in aliases.websites.values)
        if (page.collegeAssignment != null) 'web|${page.siteId}|${page.pageKey}': page,
    };
    if (explicit.isEmpty) return tasks;
    final output = <ExtractedTask>[
      for (final task in tasks)
        if (!task.sources.any((source) => explicit.containsKey(source.key))) task,
    ];
    for (final entry in explicit.entries) {
      final page = entry.value;
      final assignment = page.collegeAssignment!;
      final reported = tasks.where((t) => t.sources.any((s) => s.key == entry.key));
      final fileIds = {
        for (final file in aliases.attachments.values)
          if (file.parentKey == entry.key) file.localId,
      };
      final refs = <String, SourceRef>{};
      final source = SourceRef.website(siteId: page.siteId, pageKey: page.pageKey,
          pageUrl: page.pageUrl, assignmentId: assignment.id);
      refs[source.key] = source;
      for (final task in reported) {
        final hasOtherAssignments = task.sources.any((s) => s.key != entry.key && explicit.containsKey(s.key));
        for (final ref in task.sources) {
          // Keep only this assignment's files, even when the PC combined
          // several assignments with the same subject and deadline.
          final attachmentId = ref.attachmentId;
          if (attachmentId != null ? fileIds.contains(attachmentId)
              : !hasOtherAssignments && !explicit.containsKey(ref.key)) {
            refs[ref.key] = ref;
          }
        }
      }
      // A structured to-do card is already an assignment. Model output may
      // associate files but cannot change the site's authoritative fields.
      final model = reported.firstOrNull;
      output.add(ExtractedTask(
        serverTaskId: 'lcloud:${assignment.id}',
        subject: assignment.subject ?? model?.subject,
        subjectId: reported.length == 1 && model?.sources.where((ref) => explicit.containsKey(ref.key)).length == 1 ? model?.subjectId : null,
        title: assignment.title, description: [
          assignment.description, if (assignment.deadlineTime != null) 'Due time: ${assignment.deadlineTime}',
        ].where((line) => line.isNotEmpty).join('\n\n'),
        deadline: assignment.deadline,
        deadlineSource: assignment.deadline == null ? null : 'website',
        priority: model?.priority, status: ServerTaskStatus.open,
        confidence: model?.confidence ?? 1.0, sources: refs.values.toList(),
      ));
    }
    return output;
  }

  ExtractedTask? _task(
    Object? raw,
    String at,
    AliasMap aliases,
    void Function(String) bad,
    Set<String>? approvedSubjectIds,
    Map<String, String> materialByAlias,
    Set<String> approvedExistingIds,
  ) {
    if (raw is! Map<String, dynamic>) {
      bad('$at must be an object');
      return null;
    }
    var ok = true;
    void fail(String message) {
      ok = false;
      bad('$at.$message');
    }

    final id = raw['task_id'];
    if (id is! String || id.trim().isEmpty) {
      fail('task_id must be a non-empty string');
    }
    final title = raw['title'];
    if (title is! String || title.trim().isEmpty) {
      fail('title must be a non-empty string');
    }

    String? optionalString(String key) {
      final v = raw[key];
      if (v == null) return null;
      if (v is String) {
        final t = v.trim();
        return t.isEmpty ? null : t;
      }
      fail('$key must be a string or null');
      return null;
    }

    final subject = approvedSubjectIds == null ? optionalString('subject') : null;
    final wireId = raw['subject_id'];
    final subjectId = wireId is String && RegExp(r'^subject_[1-9][0-9]*$').hasMatch(wireId) && approvedSubjectIds?.contains(wireId) == true
        ? int.tryParse(wireId.substring('subject_'.length)) : null;
    final description = optionalString('description');
    final deadline = optionalString('deadline');
    if (deadline != null && parseIsoDate(deadline) == null) {
      fail('deadline must be a real YYYY-MM-DD date');
    }

    final priorityRaw = raw['priority'];
    final priority = TaskPriority.parse(priorityRaw);
    if (priorityRaw != null && priority == null) {
      fail('priority must be low, medium, high or null');
    }
    final statusRaw = raw['status'];
    final status = ServerTaskStatus.parse(statusRaw);
    if (statusRaw != null && status == null) {
      fail('status must be open, done, cancelled or null');
    }

    final conf = raw['confidence'];
    var confidence = 0.0;
    if (conf is num && conf >= 0 && conf <= 1) {
      confidence = conf.toDouble();
    } else {
      fail('confidence must be a number between 0 and 1');
    }

    final sources = <SourceRef>[];
    final rawSources = raw['sources'];
    if (rawSources is! List || rawSources.isEmpty) {
      fail('sources must be a non-empty array');
    } else {
      for (var i = 0; i < rawSources.length; i++) {
        final s = _source(rawSources[i], aliases, (m) => fail('sources[$i] $m'));
        if (s != null) sources.add(s);
      }
    }

    final ids = raw['attachment_ids'];
    if (aliases.attachments.isNotEmpty || raw.containsKey('attachment_ids')) {
      if (ids is! List || aliases.attachments.isEmpty) {
        fail('attachment_ids requires an attachment batch and an array');
      } else {
        final parents = {for (final source in sources) source.key: source};
        final seen = <String>{};
        for (final id in ids) {
          final ref = id is String ? aliases.attachments[id] : null;
          final parent = ref == null ? null : parents[ref.parentKey];
          if (id is! String || ref == null || parent == null || !seen.add(id)) {
            fail('attachment_ids contains an unknown, duplicate or unrelated reference');
            continue;
          }
          sources.add(SourceRef.website(
            siteId: 'attachment', pageKey: ref.localId.toString(),
            origin: parent.type == 'telegram' ? 'telegram_file' : 'website_file',
            filename: ref.filename, attachmentId: ref.localId,
            viaChatId: parent.chatId, viaMessageId: parent.messageId,
          ));
        }
      }
    }

    VerifiedAcademicEvidence? academicEvidence;
    if (raw.containsKey('academic_kind')) {
      final kind = AcademicRecognitionKind.read(raw['academic_kind']);
      final fragments = raw['evidence_text'];
      final keys = sources.map((source) => source.key).toSet();
      final texts = [
        for (final entry in aliases.websites.entries)
          if (keys.contains('web|${entry.value.siteId}|${entry.value.pageKey}') &&
              materialByAlias[entry.key] != null) materialByAlias[entry.key]!,
      ];
      if (kind == null || fragments is! List || fragments.isEmpty ||
          fragments.length > 40 || fragments.any((text) =>
            text is! String || text.trim().isEmpty ||
            !texts.any((body) => body.contains(text)))) {
        fail('academic evidence does not belong to the submitted material');
      } else {
        final phrase = optionalString('deadline_phrase');
        final span = optionalString('deadline_evidence');
        final validDeadline = span != null && phrase != null &&
            fragments.contains(span) && span.contains(phrase);
        academicEvidence = VerifiedAcademicEvidence(
          kind: kind, spans: fragments.cast<String>(),
          workId: optionalString('work_id'),
          workType: optionalString('work_type'),
          existingId: approvedExistingIds.contains(raw['existing_academic_id']) ? raw['existing_academic_id'] as String : null,
          deadlinePhrase: validDeadline ? phrase : null,
          deadlineSpan: validDeadline ? span : null,
          uncertain: raw['uncertain_deadline'] == true || (!validDeadline && (phrase != null || span != null)),
        );
      }
    }
    if (!ok) return null;
    return ExtractedTask(
      academicEvidence: academicEvidence,
      serverTaskId: (id as String).trim(),
      subject: subject,
      subjectId: subjectId,
      title: (title as String).trim(),
      description: description,
      deadline: deadline,
      priority: priority,
      status: status,
      confidence: confidence,
      sources: sources,
    );
  }

  SourceRef? _source(
    Object? raw,
    AliasMap aliases,
    void Function(String) fail,
  ) {
    if (raw is! Map<String, dynamic>) {
      fail('must be an object');
      return null;
    }
    switch (raw['source_type']) {
      case 'telegram':
        {
          final chat = raw['chat_id'];
          final msg = raw['message_id'];
          if (chat is! String || msg is! String || chat.isEmpty || msg.isEmpty) {
            fail('telegram source needs chat_id and message_id strings');
            return null;
          }
          final realChat = aliases.chats[chat];
          if (realChat == null || !aliases.hasTelegram(chat, msg)) {
            fail('points to a message that was not in the submitted batch');
            return null;
          }
          return SourceRef.telegram(chatId: realChat, messageId: msg);
        }
      case 'website':
        {
          final id = raw['website_id'];
          if (id is! String || id.isEmpty) {
            fail('website source needs a website_id string');
            return null;
          }
          final ref = aliases.websites[id];
          if (ref == null) {
            fail('points to a page that was not in the submitted batch');
            return null;
          }
          return SourceRef.website(
            siteId: ref.siteId,
            pageKey: ref.pageKey,
            pageUrl: ref.pageUrl,
            assignmentId: ref.assignmentId,
            origin: ref.origin,
            filename: ref.filename,
            viaChatId: ref.viaChatId,
            viaMessageId: ref.viaMessageId,
          );
        }
      default:
        fail('source_type must be telegram or website');
        return null;
    }
  }
}
