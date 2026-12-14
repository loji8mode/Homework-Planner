import 'dart:convert';

import '../domain/academic_plan.dart';
import '../domain/academic_recognition.dart';
import '../domain/date_utils.dart';
import '../domain/deterministic_homework.dart';
import '../domain/timetable.dart';

typedef TelegramModelRequest = Future<Map<String, dynamic>> Function(
  Map<String, Object?> evidence,
);
typedef TelegramRecheckFailure = ({String title, bool unavailable});
typedef TelegramRecognition = ({
  List<HomeworkCandidate> proposals,
  List<TelegramRecheckFailure> unconfirmed,
});

class TelegramModel {
  TelegramModel(this.request, {this.academicProtocol = false});

  final bool academicProtocol;

  final TelegramModelRequest request;

  Future<TelegramRecognition> recognize({
    required int focus,
    required Map<int, HomeworkMessage> context,
    required SubjectRegistry? registry,
    required String timezone,
    Future<bool> Function()? canRecheck,
    AcademicPlan? plan,
    WeekAnchor? anchor,
    List<TimetableSlot> timetable = const [],
    List<Map<String, String>> existing = const [],
  }) async {
    final original = context[focus];
    if (original == null || original.text.trim().isEmpty) {
      return (
        proposals: const <HomeworkCandidate>[],
        unconfirmed: const <TelegramRecheckFailure>[],
      );
    }
    final parents = <int>[];
    var parent = original.replyTo;
    while (parent != null && parents.length < 5 && !parents.contains(parent)) {
      final previous = context[parent];
      if (previous == null) break;
      parents.add(parent);
      parent = previous.replyTo;
    }
    final nearby = context.values.toList()
      ..sort(
        (a, b) => a.sentAt
            .difference(original.sentAt)
            .abs()
            .compareTo(b.sentAt.difference(original.sentAt).abs()),
      );
    final shortlist = {
      focus,
      ...parents,
      ...nearby.map((message) => message.id),
    }.take(16).toSet();
    final order = shortlist.map((id) => context[id]!).toList()
      ..sort((a, b) {
        final time = a.sentAt.compareTo(b.sentAt);
        return time == 0 ? a.id.compareTo(b.id) : time;
      });
    final shown = {
      for (final message in order) message.id: _clip(message.text, academicProtocol && message.id == focus ? 3000 : 1150),
    };
    final dates = {
      for (final message in order)
        message.id: formatIsoDate(
          timetableLocalTime(message.sentAt, timezone) ?? message.sentAt,
        ),
    };
    final subjects = {
      for (final subject
          in (registry?.active ?? const <AcademicSubject>[]).take(70))
        subject.id: _clip([subject.name, ...subject.aliases].join(' / '), 160),
    };
    final input = <String, Object?>{
      'focus': focus,
      if (academicProtocol) 'recognition_version': 2,
      if (academicProtocol && existing.isNotEmpty) 'existing': existing.take(8).toList(),
      'subjects': [
        for (final row in subjects.entries) {'id': row.key, 'name': row.value},
      ],
      'messages': [
        for (final id in shown.keys)
          {
            'id': id,
            'text': shown[id],
            'date': dates[id],
            'reply_to': shown.containsKey(context[id]!.replyTo)
                ? context[id]!.replyTo
                : null,
          },
      ],
    };
    final messages = input['messages']! as List<Map<String, Object?>>;
    final subjectList = input['subjects']! as List<Map<String, Object?>>;
    while (utf8.encode(jsonEncode(input)).length > 26000) {
      final extra = messages.lastIndexWhere(
        (m) => m['id'] != focus && !parents.contains(m['id']),
      );
      if (extra >= 0) {
        shown.remove(messages.removeAt(extra)['id']);
      } else if (subjectList.isNotEmpty) {
        subjects.remove(subjectList.removeLast()['id']);
      } else {
        throw const FormatException('Telegram evidence exceeds its limit');
      }
    }

    if (academicProtocol) {
      final response = await request(input);
      return _recognizeAcademic(
        response, shown, context, focus, subjects.keys.toSet(), registry,
        timezone, plan, anchor, timetable, existing.map((x) => x['id']).toSet(),
      );
    }

    final unique = <(int, String), HomeworkCandidate>{};
    bool addVerified(Object? row) {
      if (row is! Map) return false;
      final root = row['root'];
      final quote = row['quote'];
      final title = row['title'];
      if (root is! int ||
          (root != focus && !parents.contains(root)) ||
          quote is! String ||
          !_containsQuote(shown[root], quote) ||
          title is! String ||
          title.trim().isEmpty ||
          title.length > 240) {
        return false;
      }
      final evidence = <int, String>{root: quote};
      final extra = row['evidence'];
      if (extra is! List || extra.length > 4) return false;
      for (final citation in extra) {
        if (citation is! Map ||
            citation['id'] is! int ||
            citation['quote'] is! String ||
            !_containsQuote(
              shown[citation['id']],
              citation['quote'] as String,
            )) {
          return false;
        }
        evidence.putIfAbsent(
          citation['id'] as int,
          () => citation['quote'] as String,
        );
      }
      if (!evidence.containsKey(focus)) return false;
      final rawSubject = row['subject_id'];
      final subject = rawSubject is int && subjects.containsKey(rawSubject)
          ? registry?.byId[rawSubject]?.name
          : null;
      final deadlineId = row['deadline_id'];
      final deadlineQuote = row['deadline_quote'];
      final hasDateClaim = deadlineId != null || deadlineQuote != null;
      final deadline =
          deadlineId is int &&
              evidence.containsKey(deadlineId) &&
              deadlineQuote is String &&
              _containsQuote(shown[deadlineId], deadlineQuote)
          ? _deadline(deadlineQuote, dates[deadlineId]!)
          : null;
      final variant = 'qwen:${shown[root]!.indexOf(quote)}';
      final candidate = HomeworkCandidate(
        root: root,
        variant: variant,
        title: title.trim(),
        description: evidence.values.toSet().join('\n\n'),
        subject: subject,
        deadline: deadline,
        deadlineSource: deadline == null ? null : 'explicit',
        confidence: HomeworkConfidence.medium,
        evidence: {for (final id in evidence.keys) id: shown[id]!},
        rules: const ['Qwen · exact source quotes validated'],
        uncertainty: [
          if (hasDateClaim && deadline == null) 'Deadline needs confirmation',
          if (rawSubject != null && subject == null)
            'Subject needs confirmation',
        ],
        attachments: {
          for (final id in evidence.keys) ...context[id]!.attachments.keys,
        }.toList(),
      );
      unique.putIfAbsent((root, variant), () => candidate);
      return true;
    }

    final rejectedTitles = <String>[];
    for (final row in _proposals(await request(input))) {
      if (addVerified(row)) continue;
      final title = row is Map ? row['title'] : null;
      if (title is String && title.trim().isNotEmpty) {
        rejectedTitles.add(_clip(title.trim(), 120));
      }
    }
    if (rejectedTitles.isEmpty || canRecheck != null && !await canRecheck()) {
      return (
        proposals: unique.values.toList(),
        unconfirmed: const <TelegramRecheckFailure>[],
      );
    }

    final confirmed = <int>{};
    var unavailable = false;
    try {
      final response = await request({
        ...input,
        'recheck_titles': [
          for (final title in rejectedTitles)
            _clip(title.replaceAll(RegExp(r'[\x00-\x1f]'), ' '), 48),
        ],
      });
      for (final row in _proposals(response)) {
        final index = row is Map ? row['review_index'] : null;
        if (index is int &&
            index >= 0 &&
            index < rejectedTitles.length &&
            !confirmed.contains(index) &&
            addVerified(row)) {
          confirmed.add(index);
        }
      }
    } on Exception {
      // A failed second request must not stall the other messages in the queue.
      unavailable = true;
    }
    return (
      proposals: unique.values.toList(),
      unconfirmed: [
        for (var i = 0; i < rejectedTitles.length; i++)
          if (!confirmed.contains(i))
            (title: rejectedTitles[i], unavailable: unavailable),
      ],
    );
  }

  TelegramRecognition _recognizeAcademic(
    Map<String, dynamic> response, Map<int, String> shown,
    Map<int, HomeworkMessage> original, int focus, Set<int> subjects,
    SubjectRegistry? registry, String timezone, AcademicPlan? plan,
    WeekAnchor? anchor, List<TimetableSlot> timetable, Set<String?> existing,
  ) {
    final items = response['items'];
    if (items is! List || items.length > 10) {
      throw const FormatException('Invalid academic recognition batch');
    }
    final out = <String, HomeworkCandidate>{};
    final rejected = <TelegramRecheckFailure>[];
    final originRejected = response['evidence_rejected'];
    if (originRejected is int && originRejected > 0) {
      for (var i = 0; i < originRejected.clamp(0,10); i++) {
        rejected.add((title:'Пропозиція без підтвердженого джерела', unavailable:false));
      }
    }
    for (final row in items) {
      if (row is! Map) continue;
      final kind = AcademicRecognitionKind.read(row['kind']);
      if (kind == null || !kind.reviewable) continue;
      final title = row['title'];
      final evidence = row['evidence'];
      if (title is! String || title.trim().isEmpty ||
          title.length > 240 || evidence is! List || evidence.isEmpty || evidence.length > 10) continue;
      final spans = <int, (int, String)>{};
      final ids = <int>{};
      for (final span in evidence) {
        if (span is! Map || span['source'] is! int ||
            span['ref'] is! int || span['text'] is! String) break;
        final id = span['source'] as int;
        final ref = span['ref'] as int;
        final text = span['text'] as String;
        if (text.trim().isEmpty || shown[id]?.contains(text) != true ||
            !original[id]!.text.contains(text) || spans.containsKey(ref)) break;
        spans[ref] = (id,text);
        ids.add(id);
      }
      if (spans.length != evidence.length || !ids.contains(focus)) {
        rejected.add((title:title,unavailable:false));
        continue;
      }
      final id = int.tryParse('${row['subject_id']}');
      final subject = subjects.contains(id) ? registry?.byId[id]?.name : null;
      final claim = row['deadline'];
      final cited = claim is Map && claim['ref'] is int ? spans[claim['ref']] : null;
      final phrase = cited != null && claim is Map && cited.$1 == claim['source'] && claim['phrase'] is String
          ? claim['phrase'] as String : null;
      final others = {
        for (final item in items.whereType<Map>())
          if (!identical(item,row) && item['kind'] == 'new_assignment' && item['evidence'] is List)
            for (final cite in (item['evidence'] as List).whereType<Map>())
              if (cite['ref'] is int) cite['ref'] as int,
      };
      final deadline = claim == null && row['uncertain_deadline'] != true
          ? recoverRecognitionDeadline(
              evidence: [for (final entry in spans.entries)
                if (!others.contains(entry.key)) (entry.value.$2, original[entry.value.$1]?.sentAt)],
              timezone:timezone,plan:plan,anchor:anchor,slots:timetable,subjectId:subject==null?null:id,subject:subject,
            )
          : resolveRecognitionDeadline(
              phrase:phrase,span:cited?.$2,reference:original[cited?.$1]?.sentAt,
              timezone:timezone,plan:plan,anchor:anchor,slots:timetable,subjectId:subject==null?null:id,subject:subject,
            );
      final work = row['work_id'];
      final safeWork = work is String && work.length <= 80 &&
          spans.values.any((span) => academicWorkKey(span.$2).contains(academicWorkKey(work))) ? work : null;
      final identity = academicWorkKey(safeWork ?? title);
      if (identity.isEmpty) continue;
      final key = '${kind.wire}:${id ?? ''}:$identity';
      // Requirements are the original spans selected by the model. Model
      // paraphrases can omit or invent deliverables, so they are not saved.
      final description = spans.values.map((span) => span.$2).toSet().join('\n');
      final target = row['existing_id'];
      out.putIfAbsent(key, () => HomeworkCandidate(
        root: focus, variant: 'qwen:${_clip(key, 145)}', title: title.trim(),
        description: _clip(description, 12000),
        subject: subject, deadline: deadline.date, time: deadline.time, deadlineSource: deadline.source,
        scheduleIntent: deadline.intent, scheduleReference: deadline.reference,
        academicKind: kind, workId: safeWork, workType: row['work_type'] is String ? row['work_type'] as String : null,
        existingRecognitionId: target is String && existing.contains(target) ? target : null,
        confidence: HomeworkConfidence.medium,
        evidence: {for (final id in ids) id: shown[id]!},
        recognitionEvidence: spans.values.map((span) => span.$2).toSet().toList(),
        rules: const ['Qwen · перевірені джерельні фрагменти'],
        uncertainty: [
          if (kind != AcademicRecognitionKind.assignment) kind.reviewLabel,
          if ((claim != null || row['uncertain_deadline'] == true) && deadline.date == null)
            'Потрібно уточнити термін',
        ],
        attachments: {for (final id in ids) ...original[id]!.attachments.keys}.toList(),
      ));
    }
    return (proposals:out.values.toList(),unconfirmed:rejected);
  }

  static List<Object?> _proposals(Map<String, dynamic> response) {
    final proposals = response['proposals'];
    if (proposals is! List || proposals.length > 6) {
      throw const FormatException('Invalid Telegram proposal batch');
    }
    return proposals;
  }

  static bool _containsQuote(String? text, String quote) =>
      quote.trim().length >= 2 &&
      quote.length <= 550 &&
      text?.contains(quote) == true;

  static String _clip(String text, int runes) =>
      String.fromCharCodes(text.runes.take(runes));

  static String? _deadline(String quote, String sentDate) {
    // Only resolve dates explicitly cited to the model. Ambiguous dates and
    // deadlines that depend on a timetable are left for the student.
    final value = quote.trim().toLowerCase();
    final iso = RegExp(
      r'^(?:до\s+)?(\d{4}-\d{2}-\d{2})(?:\s+о\s+\d{1,2}:\d{2})?[.!]?$',
    ).firstMatch(value)?.group(1);
    if (iso != null && parseIsoDate(iso) != null) return iso;
    final dayFirst = RegExp(
      r'^(?:до\s+)?(\d{1,2})\.(\d{1,2})\.(\d{4})(?:\s+о\s+\d{1,2}:\d{2})?[.!]?$',
    ).firstMatch(value);
    if (dayFirst != null) {
      final date =
          '${dayFirst[3]}-${dayFirst[2]!.padLeft(2, '0')}-${dayFirst[1]!.padLeft(2, '0')}';
      return parseIsoDate(date) == null ? null : date;
    }
    final word = RegExp(
      r'^(?:до\s+)?(сьогодні|завтра|післязавтра)(?:\s+о\s+\d{1,2}:\d{2})?[.!]?$',
    ).firstMatch(value)?.group(1);
    final base = parseIsoDate(sentDate);
    if (word == null || base == null) return null;
    final days = {'сьогодні': 0, 'завтра': 1, 'післязавтра': 2};
    return formatIsoDate(
      DateTime(base.year, base.month, base.day + days[word]!),
    );
  }
}
