import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:homework_planner/domain/deterministic_homework.dart';
import 'package:homework_planner/domain/college.dart';
import 'package:homework_planner/domain/college_homework.dart';
import 'package:homework_planner/data/sources/lcloud_parser.dart';
import 'package:homework_planner/domain/timetable.dart';

typedef Json = Map<String, dynamic>;

Json syntheticCorpus() => jsonDecode(
  File('test/fixtures/deterministic_synthetic.json').readAsStringSync(),
) as Json;

List<HomeworkCandidate> extractCase(Json scenario, DateTime reference) {
  final raw = (scenario['messages'] as List).cast<Json>();
  final messages = [
    for (final (index, message) in raw.indexed)
      HomeworkMessage(
        id: index + 1,
        sentAt: reference.add(
          Duration(seconds: (message['seconds'] as int?) ?? index),
        ),
        text: message['text'] as String,
        replyTo: message['reply'] as int?,
        attachments: {
          for (final (fileIndex, file)
              in (message['files'] as List? ?? []).cast<int>().indexed)
            file:
                (message['filenames'] as List?)?[fileIndex] as String? ??
                'coursework-$file.pdf',
        },
      ),
  ];
  final anchor = scenario['anchor'] as Json?;
  return const DeterministicHomework()
      .extract(
        messages,
        chatSubject: scenario['subject'] as String?,
        aliases: (scenario['aliases'] as Map? ?? {}).cast<String, String>(),
        timetable: [
          for (final slot in (scenario['slots'] as List? ?? []).cast<Json>())
            TimetableSlot(
              subject: slot['subject'] as String,
              weekday: slot['weekday'] as int,
              startMinutes: slot['start'] as int,
              weeks: LessonWeeks.values.byName(slot['weeks'] as String),
            ),
        ],
        anchor: anchor == null
            ? null
            : WeekAnchor(
                DateTime.parse(anchor['monday'] as String),
                WeekParity.values.byName(anchor['parity'] as String),
              ),
      )
      .where((c) => !c.cancelled && c.confidence != HomeworkConfidence.low)
      .toList();
}

void main(List<String> args) {
  if (args.contains('--website-comparison')) {
    final cases = (jsonDecode(
      File('test/fixtures/stage6_website_comparison.json').readAsStringSync(),
    ) as List).cast<Json>();
    final result = <String, String?>{};
    for (final (index, scenario) in cases.indexed) {
      final id = scenario['kind'] == 'card' ? '${index + 1}' : null;
      final page = CollegePage(
        key: id == null ? scenario['id'] as String : 'task:$id',
        url: collegeOrigin,
        title: scenario['title'] as String,
        description: scenario['body'] as String,
        subject: scenario['subject'] as String?,
        deadline: scenario['deadline'] as String?,
        assignmentId: id,
      );
      result[scenario['id'] as String] = const CollegeHomework()
          .classify(page)
          ?.confidence
          .name;
    }
    stdout.writeln(jsonEncode(result));
    return;
  }
  final heldOut = args.contains('--held-out');
  final qualityEvaluation = args.contains('--quality-evaluation');
  final corpus = heldOut
      ? jsonDecode(File('test/fixtures/stage6_heldout.json').readAsStringSync())
            as Json
      : qualityEvaluation
      ? jsonDecode(
          File('test/fixtures/stage6_quality_evaluation.json')
              .readAsStringSync(),
        ) as Json
      : syntheticCorpus();
  final reference = DateTime.parse(corpus['reference'] as String);
  final cases = ((corpus[heldOut ? 'telegram' : 'cases']) as List).cast<Json>();
  final results = <Json>[];
  for (final level in ['simple', 'medium', 'difficult']) {
    var tp = 0, fp = 0, fn = 0, negative = 0, falseAlarm = 0, duplicate = 0;
    var subject = 0,
        deadline = 0,
        attachment = 0,
        eligible = 0,
        eligibleCorrect = 0;
    for (final scenario in cases.where((s) => s['level'] == level)) {
      final expected = (scenario['expected'] as List).cast<Json>().toList();
      final found = extractCase(scenario, reference);
      final seen = <(int, String)>{};
      final errors = <String>[];
      if (expected.isEmpty) {
        negative++;
        if (found.isNotEmpty) falseAlarm++;
      }
      for (final result in found) {
        final automatic =
            result.confidence == HomeworkConfidence.high &&
            result.uncertainty.isEmpty;
        if (automatic) eligible++;
        if (!seen.add((result.root, result.variant))) duplicate++;
        final index = expected.indexWhere(
          (row) =>
              row['root'] == result.root &&
              (row['variant'] == null || row['variant'] == result.subject),
        );
        if (index == -1) {
          fp++;
          errors.add('extra:${result.root}');
          continue;
        }
        final row = expected.removeAt(index);
        tp++;
        if (result.subject == row['subject']) {
          subject++;
        } else {
          errors.add('subject:${result.root}');
        }
        if (result.deadline == row['deadline'] && result.time == row['time']) {
          deadline++;
        } else {
          errors.add(
            'deadline:${result.root} (${result.deadline} ${result.time})',
          );
        }
        final files = (row['files'] as List? ?? []).cast<int>().toSet();
        if (automatic &&
            result.subject == row['subject'] &&
            result.deadline == row['deadline'] &&
            result.time == row['time'] &&
            result.attachments.length == files.length &&
            result.attachments.every(files.contains)) {
          eligibleCorrect++;
        }
        if (result.attachments.length == files.length &&
            result.attachments.every(files.contains)) {
          attachment++;
        } else {
          errors.add('attachments:${result.root}');
        }
        if (row['contains'] case final String fragment) {
          if (!result.title.contains(fragment)) {
            errors.add('correction:${result.root}');
          }
        }
      }
      fn += expected.length;
      errors.addAll(expected.map((row) => 'missing:${row['root']}'));
      if (errors.isNotEmpty) {
        results.add({'case': scenario['id'], 'errors': errors});
      }
    }
    double ratio(int a, int b) => b == 0 ? 0 : a / b;
    results.add({
      'level': level,
      'tp': tp,
      'fp': fp,
      'fn': fn,
      'precision': ratio(tp, tp + fp),
      'recall': ratio(tp, tp + fn),
      'f1': ratio(2 * tp, 2 * tp + fp + fn),
      'negative_cases': negative,
      'false_alarm_cases': falseAlarm,
      'false_positive_rate': ratio(falseAlarm, negative),
      'subject_exact': [subject, tp],
      'deadline_date_and_time_exact': [deadline, tp],
      'attachment_set_exact': [attachment, tp],
      'duplicate_roots': duplicate,
      'fully_correct_automatic_eligible': [eligibleCorrect, eligible],
    });
  }
  final single = cases.first;
  int benchmark(int batches, void Function(int) run) {
    final watch = Stopwatch()..start();
    for (var i = 0; i < batches; i++) {
      run(i);
    }
    return watch.elapsedMicroseconds;
  }

  final sample = [
    for (var i = 0; i < 3000; i++)
      HomeworkMessage(
        id: i + 1,
        sentAt: reference.add(Duration(minutes: i * 5)),
        text:
            ((cases[i % cases.length]['messages'] as List).first
                    as Json)['text']
                as String,
      ),
  ];
  final largeSamples = <int>[
    for (var i = 0; i < 5; i++)
      benchmark(1, (_) => const DeterministicHomework().extract(sample)),
  ]..sort();
  stdout.writeln(
    const JsonEncoder.withIndent('  ').convert({
      'results': results,
      'cases': cases.length,
      if (heldOut)
        'website': _website(
          (corpus['website'] as List).cast<Json>(),
          reference,
        ),
      'single_message_mean_us':
          benchmark(1000, (_) => extractCase(single, reference)) / 1000,
      'corpus_pass_mean_us':
          benchmark(100, (_) {
            for (final scenario in cases) {
              extractCase(scenario, reference);
            }
          }) /
          100,
      '3000_message_batch_median_us':
          largeSamples[math.min(2, largeSamples.length - 1)],
      'peak_process_rss_bytes': ProcessInfo.maxRss,
    }),
  );
}

Map<String, Object?> _website(List<Json> cases, DateTime reference) {
  const parser = LcloudParser();
  const engine = CollegeHomework();
  const escape = HtmlEscape();
  var tp = 0, fp = 0, fn = 0, subject = 0, date = 0, files = 0, automatic = 0;
  final errors = <Object>[];
  final watch = Stopwatch()..start();
  for (final (index, scenario) in cases.indexed) {
    final title = escape.convert(scenario['title'] as String);
    final body = escape.convert(scenario['body'] as String);
    final subjectName = escape.convert(scenario['subject'] as String? ?? '');
    final filename = scenario['file'] as String?;
    final resource = filename == null
        ? ''
        : '<a href="/assets/$filename">$filename</a>';
    final dateParts = (scenario['deadline'] as String?)?.split('-');
    final dateLabel = dateParts == null
        ? ''
        : 'до ${dateParts.reversed.join('.')}';
    final CollegePage page;
    if (scenario['kind'] == 'card') {
      page = parser
          .assignments(
            jsonEncode({
              'list_end': true,
              'text':
                  '''
        <li class="task-todo-card" id="task${index + 1}">
          <h3 class="task_text">$title</h3>
          <div class="task-todo-meta"><span class="task_predmet">$subjectName</span>
          <span class="task_date">$dateLabel</span></div>
          <div class="task_full_text">$body $resource</div>
        </li>''',
            }),
          )
          .pages
          .single;
    } else {
      page = parser.lesson('''
        <h1 class="text-center">$title</h1>
        <nav class="breadcrumb"><a href="/ebook/123">$subjectName</a></nav>
        <div class="card-body"><h5 class="card-title">Додаткові матеріали</h5>
          <div>$body $resource</div>
        </div>''', collegeOrigin.resolve('/lesson?thema_id=T|e|s|t'));
    }
    final result = engine.classify(page, reference: reference);
    final expected = scenario['assigned'] as bool;
    if (result == null && expected) {
      fn++;
      errors.add([scenario['id'], 'miss']);
    } else if (result != null && !expected) {
      fp++;
      errors.add([scenario['id'], 'review false positive']);
    } else if (result != null) {
      tp++;
      if (result.confidence == HomeworkConfidence.high) automatic++;
      if (result.subject == scenario['subject']) subject++;
      if (result.deadline == scenario['deadline']) {
        date++;
      } else {
        errors.add([scenario['id'], 'deadline']);
      }
      final retained = result.confidence == HomeworkConfidence.high
          ? page.resources
                .where((resource) => resource.download)
                .map((resource) => resource.label)
                .toList()
          : const <String>[];
      if (filename == null
          ? retained.isEmpty
          : retained.length == 1 && retained.single == filename) {
        files++;
      }
    }
  }
  return {
    'cases': cases.length,
    'tp': tp,
    'fp': fp,
    'fn': fn,
    'automatic_true': automatic,
    'precision': tp / (tp + fp),
    'recall': tp / (tp + fn),
    'f1': 2 * tp / (2 * tp + fp + fn),
    'subject_exact': [subject, tp],
    'deadline_exact': [date, tp],
    'attachment_exact': [files, tp],
    'errors': errors,
    'html_and_classification_ms': watch.elapsedMicroseconds / 1000,
  };
}
