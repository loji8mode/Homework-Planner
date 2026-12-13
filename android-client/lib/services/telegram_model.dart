import 'dart:convert';

import '../domain/academic_plan.dart';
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
  TelegramModel(this.request);

  final TelegramModelRequest request;

  Future<TelegramRecognition> recognize({
    required int focus,
    required Map<int, HomeworkMessage> context,
    required SubjectRegistry? registry,
    required String timezone,
    Future<bool> Function()? canRecheck,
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
      for (final message in order) message.id: _clip(message.text, 1150),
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
