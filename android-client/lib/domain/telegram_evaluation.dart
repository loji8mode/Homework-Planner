import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'date_utils.dart';
import 'deterministic_homework.dart';
import 'timetable.dart';

enum EvaluationKind { prediction, unclassified, withdrawal }

enum EvaluationDecision {
  correct,
  falsePositive,
  duplicate,
  wrongAssociation,
  moreContext,
  missed,
  noHomework,
  correctWithdrawal,
  incorrectWithdrawal,
}

class EvaluationSettings {
  const EvaluationSettings({
    required this.timezone,
    required this.timetable,
    this.anchor,
    this.aliases = const {},
    this.subjects = const {},
  });

  final String timezone;
  final List<TimetableSlot> timetable;
  final WeekAnchor? anchor;
  final Map<String, String> aliases;
  final Map<int, String> subjects;

  Map<String, Object?> toJson() => {
    'timezone': timezone,
    'slots': [
      for (final slot in timetable)
        [slot.weekday, slot.startMinutes, slot.subject, slot.weeks.name],
    ],
    'anchor': anchor == null
        ? null
        : [formatIsoDate(anchor!.monday), anchor!.parity.name],
    'aliases': aliases,
    'subjects': {
      for (final entry in subjects.entries) '${entry.key}': entry.value,
    },
  };

  factory EvaluationSettings.fromJson(Map<String, dynamic> value) {
    final anchor = value['anchor'] as List?;
    return EvaluationSettings(
      timezone: value['timezone'] as String,
      timetable: [
        for (final slot in (value['slots'] as List).cast<List>())
          TimetableSlot(
            weekday: slot[0] as int,
            startMinutes: slot[1] as int,
            subject: slot[2] as String,
            weeks: LessonWeeks.values.byName(slot[3] as String),
          ),
      ],
      anchor: anchor == null
          ? null
          : WeekAnchor(
              parseIsoDate(anchor[0] as String)!,
              WeekParity.values.byName(anchor[1] as String),
            ),
      aliases: (value['aliases'] as Map).cast<String, String>(),
      subjects: {
        for (final entry in (value['subjects'] as Map).entries)
          int.parse(entry.key as String): entry.value as String,
      },
    );
  }
}

class EvaluationMessage {
  const EvaluationMessage({
    required this.id,
    required this.sent,
    required this.edited,
    required this.body,
    this.reply,
    this.filename,
    this.mime,
    this.bytes,
  });

  final int id, sent, edited;
  final String body;
  final int? reply, bytes;
  final String? filename, mime;

  List<Object?> toJson() => [
    id,
    sent,
    edited,
    body,
    reply,
    filename,
    mime,
    bytes,
  ];

  factory EvaluationMessage.fromJson(List<dynamic> value) => EvaluationMessage(
    id: value[0] as int,
    sent: value[1] as int,
    edited: value[2] as int,
    body: value[3] as String,
    reply: value[4] as int?,
    filename: value[5] as String?,
    mime: value[6] as String?,
    bytes: value[7] as int?,
  );

  HomeworkMessage toInput() => HomeworkMessage(
    id: id,
    sentAt: DateTime.fromMillisecondsSinceEpoch(sent * 1000, isUtc: true),
    text: body,
    replyTo: reply,
    attachments: {id: ?filename},
  );
}

typedef EvaluationExample = ({
  EvaluationKind kind,
  int root,
  String variant,
  int week,
  bool sampled,
  Map<String, Object?> payload,
});

/// Deterministic sample order, stable for an immutable run. The digest never
/// includes message text or leaves the device.
String _rank(String seed, int root, String variant) =>
    sha256.convert(utf8.encode('$seed:$root:$variant')).toString();

List<EvaluationExample> evaluateTelegramChat(
  List<EvaluationMessage> history,
  EvaluationSettings settings,
  int source,
  int cutoff,
  String seed,
) {
  int week(int time) => ((time - cutoff) ~/ (7 * 86400)).clamp(0, 4);
  final input = {for (final message in history) message.id: message.toInput()};
  final byId = {for (final message in history) message.id: message};
  final predictions = const DeterministicHomework().extract(
    input.values.toList(),
    timezone: settings.timezone,
    timetable: settings.timetable,
    anchor: settings.anchor,
    aliases: settings.aliases,
    chatSubject: settings.subjects[source],
  );
  final used = <int>{};
  final buckets = <(int, String), List<EvaluationExample>>{};
  void add(EvaluationExample example, String stratum) =>
      buckets.putIfAbsent((example.week, stratum), () => []).add(example);
  for (final raw in predictions) {
    final prediction = HomeworkCandidate.fromJson(raw.toJson(), input: input);
    final evidence = prediction.evidence.keys.toList();
    used.addAll(evidence);
    final root = byId[prediction.root]!;
    final kind = prediction.cancelled
        ? EvaluationKind.withdrawal
        : EvaluationKind.prediction;
    add(
      (
        kind: kind,
        root: prediction.root,
        variant: prediction.variant,
        week: week(root.sent),
        sampled: false,
        payload: {
          'title': prediction.title,
          'subject': prediction.subject,
          'deadline': prediction.deadline,
          'time': prediction.time,
          'confidence': prediction.confidence.name,
          'evidence': evidence,
          'attachments': prediction.attachments,
          'rules': prediction.rules,
          'uncertainty': prediction.uncertainty,
          'update':
              evidence.any((id) => byId[id]!.edited > 0) ||
              prediction.rules.any(
                (rule) =>
                    rule.contains('correction') || rule.contains('repeated'),
              ),
        },
      ),
      kind == EvaluationKind.withdrawal
          ? 'withdrawal'
          : prediction.confidence.name,
    );
  }
  // Disjoint segments prevent a single unclassified message from appearing
  // in two audit examples. A time gap or prediction breaks a segment.
  var segment = <EvaluationMessage>[];
  void finishSegment() {
    if (segment.isEmpty) return;
    final first = segment.first;
    add((
      kind: EvaluationKind.unclassified,
      root: first.id,
      variant: '',
      week: week(first.sent),
      sampled: false,
      payload: {'evidence': segment.map((message) => message.id).toList()},
    ), 'unclassified');
    segment = [];
  }

  final ordered = history.toList()..sort((a, b) => a.id.compareTo(b.id));
  for (final message in ordered) {
    if (used.contains(message.id)) {
      finishSegment();
      continue;
    }
    if (segment.isNotEmpty &&
        (segment.length == 3 ||
            week(message.sent) != week(segment.first.sent) ||
            message.sent - segment.last.sent > 180)) {
      finishSegment();
    }
    segment.add(message);
  }
  finishSegment();
  return [for (final bucket in buckets.values) ..._sampleBucket(bucket, seed)];
}

Iterable<EvaluationExample> _sampleBucket(
  List<EvaluationExample> bucket,
  String seed,
) sync* {
  final ranks = {
    for (final example in bucket)
      (example.root, example.variant): _rank(
        seed,
        example.root,
        example.variant,
      ),
  };
  bucket.sort((a, b) {
    final byRank = ranks[(a.root, a.variant)]!.compareTo(
      ranks[(b.root, b.variant)]!,
    );
    if (byRank != 0) return byRank;
    return a.variant.compareTo(b.variant);
  });
  for (final (index, example) in bucket.indexed) {
    if (index >= 2 && example.kind == EvaluationKind.unclassified) break;
    yield (
      kind: example.kind,
      root: example.root,
      variant: example.variant,
      week: example.week,
      sampled: index < 2,
      payload: example.payload,
    );
  }
}

Map<String, Object?> evaluationMetrics(List<Map<String, Object?>> rows) {
  var positives = 0,
      negatives = 0,
      reviewedPositives = 0,
      reviewedNegatives = 0;
  var tp = 0, fp = 0, fn = 0, duplicate = 0, association = 0, context = 0;
  var subject = 0,
      deadline = 0,
      attachment = 0,
      updates = 0,
      correctUpdates = 0;
  final categories = <String, int>{};
  void error(String name) =>
      categories.update(name, (count) => count + 1, ifAbsent: () => 1);
  for (final row in rows) {
    final kind = row['kind'] as String;
    final label = row['decision'] as String?;
    if (kind == EvaluationKind.prediction.name) positives++;
    if (kind == EvaluationKind.unclassified.name) negatives++;
    if (label == EvaluationDecision.moreContext.name) {
      context++;
      error(label!);
    }
    if (kind == EvaluationKind.prediction.name) {
      switch (label) {
        case 'correct':
          tp++;
          reviewedPositives++;
          final flags = row['errors'] as int? ?? 0;
          if (flags & 1 == 0) {
            subject++;
          } else {
            error('subject');
          }
          if (flags & 2 == 0) {
            deadline++;
          } else {
            error('deadline');
          }
          if (flags & 4 == 0) {
            attachment++;
          } else {
            error('attachment');
          }
          if (row['is_update'] == 1) {
            updates++;
            if (flags & 8 == 0) {
              correctUpdates++;
            } else {
              error('correction');
            }
          }
        case 'falsePositive' || 'duplicate' || 'wrongAssociation':
          fp++;
          reviewedPositives++;
          if (label == 'duplicate') duplicate++;
          if (label == 'wrongAssociation') association++;
          error(label!);
          if (row['is_update'] == 1) updates++;
      }
    } else if (kind == EvaluationKind.unclassified.name) {
      if (label == 'noHomework' || label == 'missed') {
        reviewedNegatives++;
        fn += row['missed'] as int? ?? 0;
      }
    } else if (label == 'correctWithdrawal' || label == 'incorrectWithdrawal') {
      updates++;
      if (label == 'correctWithdrawal') {
        correctUpdates++;
      } else {
        error('withdrawal');
      }
    }
  }
  double? ratio(int a, int b) => b == 0 ? null : a / b;
  final complete =
      positives > 0 &&
      negatives > 0 &&
      reviewedPositives == positives &&
      reviewedNegatives == negatives;
  return {
    'sample_predictions': positives,
    'sample_unclassified': negatives,
    'reviewed_predictions': reviewedPositives,
    'reviewed_unclassified': reviewedNegatives,
    'requires_context': context,
    'true_positives': tp,
    'false_positives': fp,
    'false_negatives': fn,
    'precision': ratio(tp, tp + fp),
    'sample_recall': complete ? ratio(tp, tp + fn) : null,
    'sample_f1': complete ? ratio(2 * tp, 2 * tp + fp + fn) : null,
    'subject_accuracy': ratio(subject, tp),
    'deadline_accuracy': ratio(deadline, tp),
    'attachment_accuracy': ratio(attachment, tp),
    'duplicates': duplicate,
    'duplicate_rate': ratio(duplicate, reviewedPositives),
    'wrong_associations': association,
    'correction_accuracy': ratio(correctUpdates, updates),
    'reviewed_updates': updates,
    'error_categories': categories,
  };
}
