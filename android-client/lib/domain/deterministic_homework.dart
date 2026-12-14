import 'academic_recognition.dart';
import 'dart:collection';
import 'dart:math' as math;

import 'package:unorm_dart/unorm_dart.dart' as unicode;

import 'date_utils.dart';
import 'schedule_deadline.dart';
import 'text_utils.dart';
import 'timetable.dart';

enum HomeworkConfidence { low, medium, high }

class HomeworkMessage {
  const HomeworkMessage({
    required this.id,
    required this.sentAt,
    required this.text,
    this.replyTo,
    this.attachments = const {},
    this.identifiedTeacher = false,
  });
  final int id;
  final DateTime sentAt;
  final String text;
  final int? replyTo;
  final Map<int, String> attachments;
  final bool identifiedTeacher;
}

class HomeworkCandidate {
  const HomeworkCandidate({
    required this.root,
    required this.title,
    required this.description,
    required this.confidence,
    required this.evidence,
    required this.rules,
    required this.uncertainty,
    this.subject,
    this.deadline,
    this.time,
    this.deadlineSource,
    this.scheduleIntent,
    this.scheduleReference,
    this.attachments = const [],
    this.cancelled = false,
    this.variant = '',
    this.academicKind,
    this.workId,
    this.workType,
    this.existingRecognitionId,
    this.recognitionEvidence = const [],
  });

  static const version = 1;
  final int root;
  final String variant;
  final String title;
  final String description;
  final String? subject;
  final String? deadline;
  final String? time;
  final String? deadlineSource;
  final ScheduleDeadlineIntent? scheduleIntent;
  final int? scheduleReference;
  final HomeworkConfidence confidence;
  final Map<int, String> evidence;
  final List<String> rules;
  final List<String> uncertainty;
  final List<int> attachments;
  final bool cancelled;
  final AcademicRecognitionKind? academicKind;
  final String? workId, workType, existingRecognitionId;
  final List<String> recognitionEvidence;

  Map<String, Object?> toJson() => {
    'version': version,
    'root': root,
    'variant': variant,
    'method': variant.startsWith('qwen:') ? 'telegram-qwen' : 'telegram-rules',
    'title': title,
    'description': description,
    'subject': subject,
    'deadline': deadline,
    'time': time,
    'deadline_source': deadlineSource,
    if (scheduleIntent != null) 'schedule_intent': scheduleIntent!.name,
    if (scheduleReference != null) 'schedule_reference': scheduleReference,
    'confidence': confidence.name,
    'evidence': {for (final e in evidence.entries) '${e.key}': e.value},
    'rules': rules,
    'uncertainty': uncertainty,
    'attachments': attachments,
    'cancelled': cancelled,
    if (academicKind != null) 'academic_kind': academicKind!.wire,
    if (workId != null) 'work_id': workId,
    if (workType != null) 'work_type': workType,
    if (existingRecognitionId != null) 'existing_recognition_id': existingRecognitionId,
    if (recognitionEvidence.isNotEmpty) 'recognition_evidence': recognitionEvidence,
  };

  /// Decoding also checks provenance when the caller supplies the batch.
  factory HomeworkCandidate.fromJson(
    Map<String, Object?> json, {
    Map<int, HomeworkMessage>? input,
  }) {
    final root = json['root'] as int;
    final variant = json['variant'] as String? ?? '';
    final deadline = json['deadline'] as String?;
    final time = json['time'] as String?;
    final deadlineSource = json['deadline_source'] as String?;
    final intent = decodeScheduleIntent(json['schedule_intent']);
    final reference = json['schedule_reference'] as int?;
    final title = json['title'] as String;
    final description = json['description'] as String;
    final rawEvidence = json['evidence'] as Map;
    final evidence = {
      for (final e in rawEvidence.entries)
        int.parse(e.key as String): e.value as String,
    };
    final files = (json['attachments'] as List).cast<int>();
    if (json['version'] != version ||
        root <= 0 ||
        variant.length > 160 ||
        title.trim().isEmpty ||
        title.length > 240 ||
        description.length > 18000 ||
        !evidence.containsKey(root) ||
        evidence.length > 13 ||
        evidence.keys.any((id) => id <= 0) ||
        evidence.values.any((value) => value.length > 4000) ||
        (deadline != null && parseIsoDate(deadline) == null) ||
        (json['schedule_intent'] != null && intent == null) ||
        ((reference == null) != (intent == null)) ||
        (reference != null &&
            input != null &&
            !evidence.keys.any(
              (id) => input[id]?.sentAt.millisecondsSinceEpoch == reference,
            )) ||
        (time != null &&
            !RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$').hasMatch(time)) ||
        !const {null, 'explicit', 'timetable'}.contains(deadlineSource) ||
        ((deadline == null) != (deadlineSource == null)) ||
        files.any((id) => id <= 0) ||
        files.toSet().length != files.length) {
      throw const FormatException('Invalid deterministic homework result');
    }
    if (input != null) {
      final allowedFiles = <int>{};
      for (final entry in evidence.entries) {
        final original = input[entry.key];
        if (original == null || !original.text.startsWith(entry.value)) {
          throw const FormatException('Invalid homework evidence');
        }
        allowedFiles.addAll(original.attachments.keys);
      }
      if (!files.every(allowedFiles.contains)) {
        throw const FormatException('Unknown homework attachment');
      }
    }
    return HomeworkCandidate(
      root: root,
      variant: variant,
      title: title,
      description: description,
      subject: json['subject'] as String?,
      deadline: deadline,
      time: time,
      deadlineSource: deadlineSource,
      scheduleIntent: intent,
      scheduleReference: reference,
      evidence: evidence,
      attachments: files,
      confidence: HomeworkConfidence.values.byName(
        json['confidence'] as String,
      ),
      rules: (json['rules'] as List).cast<String>(),
      uncertainty: (json['uncertainty'] as List).cast<String>(),
      cancelled: json['cancelled'] as bool,
      academicKind: AcademicRecognitionKind.read(json['academic_kind']),
      workId: json['work_id'] as String?,
      workType: json['work_type'] as String?,
      existingRecognitionId: json['existing_recognition_id'] as String?,
      recognitionEvidence: (json['recognition_evidence'] as List? ?? const []).cast<String>(),
    );
  }
}

String normalizeHomeworkText(String text) => unicode
    .nfkc(text.replaceAll('№', '#'))
    .toLowerCase()
    .replaceAll(RegExp(r"[’‘ʼ`´]"), "'")
    .replaceAll(RegExp(r'[‐‑–—]'), '-')
    .replaceAll(RegExp(r'[\u200b\u200e\u200f\ufeff]'), '')
    .replaceAllMapped(
      RegExp(r'(^|\s)д\s*[./]\s*з(?=\W|$)', unicode: true),
      (m) => "${m[1]}дз",
    )
    .replaceAll('лабаротор', 'лаборатор')
    .replaceAll('презинтац', 'презентац')
    .replaceAllMapped(
      RegExp(r'(?<=[а-яіїєґ])[aceopxy](?=[а-яіїєґ]|[^\p{L}]|$)', unicode: true),
      (m) => const {
        'a': 'а',
        'c': 'с',
        'e': 'е',
        'o': 'о',
        'p': 'р',
        'x': 'х',
        'y': 'у',
      }[m[0]]!,
    )
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

const _subjectWords = <String, String>{
  'алгебра': 'Алгебра',
  'алгебри': 'Алгебра',
  'алгебре': 'Алгебра',
  'алгебрі': 'Алгебра',
  'математика': 'Математика',
  'математики': 'Математика',
  'математиці': 'Математика',
  'математике': 'Математика',
  'математику': 'Математика',
  'math': 'Математика',
  'фізика': 'Фізика',
  'фізики': 'Фізика',
  'фізиці': 'Фізика',
  'физике': 'Фізика',
  'физики': 'Фізика',
  'фізику': 'Фізика',
  'історія': 'Історія',
  'історії': 'Історія',
  'истории': 'Історія',
  'історію': 'Історія',
  'програмування': 'Програмування',
  'програмуванню': 'Програмування',
  'програмуванням': 'Програмування',
  'програмированию': 'Програмування',
  'прога': 'Програмування',
  'інформатика': 'Інформатика',
  'інформатики': 'Інформатика',
  'информатике': 'Інформатика',
  'біологія': 'Біологія',
  'біології': 'Біологія',
  'биологии': 'Біологія',
  'хімія': 'Хімія',
  'хімії': 'Хімія',
  'химии': 'Хімія',
  'хімію': 'Хімія',
  'географія': 'Географія',
  'географії': 'Географія',
  'географии': 'Географія',
  'географію': 'Географія',
  'англійська': 'Англійська',
  'англійської': 'Англійська',
  'english': 'Англійська',
  'українська мова': 'Українська мова',
  'української мови': 'Українська мова',
  'укр. мова': 'Українська мова',
  'укр мови': 'Українська мова',
};

RegExp _pattern(String value) => RegExp(value, unicode: true);
final _homework = _pattern(
  r'(?<!\p{L})(дз|д\.з\.?|домашк\p{L}*|домашн\p{L}* завдан\p{L}*|домашнее(?: задан\p{L}*)?|homework)(?!\p{L})',
);
final _work = _pattern(
  r'вправ\p{L}*|упражнен\p{L}*|параграф\p{L}*|сторін\p{L}*|страниц\p{L}*|питан\p{L}*|вопрос\p{L}*|відповід\p{L}*|доповід\p{L}*|реферат\p{L}*|про[єе]кт\p{L}*|презентац\p{L}*|слайд\p{L}*|лаборатор\p{L}*|практичн\p{L}* роб\p{L}*|практич\p{L}* №|звіт\p{L}*|отч[её]т\p{L}*|задач\p{L}*|глав\p{L}*|exercise|worksheet|report|slides|project|§',
);
final _shortWork = _pattern(
  r'(?<!\p{L})(?:лаб[ауиеы]|лабораторн\p{L}*|практ\.|практичн\p{L}*|самостійн\p{L}*|самостоятельн\p{L}*|контрольн\p{L}*)\s*(?:(?:роб|завдан|задан)\p{L}*\s*)?[№#]?\s*\d',
);
final _action = _pattern(
  r"(?<!\p{L})(зда(?:ти|йте|ємо|вати|ча)|надішл\p{L}*|сдать|сдайте|сдача|отправьте|підготуй\p{L}*|підготувати|подготов\p{L}*|викона\p{L}*|выполн\p{L}*|зроб(?:іть|ити)|сдела(?:ть|йте)|розв'?яж\p{L}*|розв'?яз\p{L}*|виріш\p{L}*|решить|решите|прочита\p{L}*|опрацю\p{L}*|submit|complete|solve|prepare|read)(?!\p{L})",
);
final _deliverable = _pattern(
  r'(?<!\p{L})(?:запис\p{L}*|конспект\p{L}*|карт[ауиі]|таблиц\p{L}*|схем\p{L}*|черт[её]ж\p{L}*|программ?[аумиы]|скрипт\p{L}*|recording|dialogue|chapter|задани\p{L}*|завданн\p{L}*)(?!\p{L})',
);
final _produce = _pattern(
  r'(?<!\p{L})(?:поясни(?:ти|ть|те)|поясніть|знай(?:ти|діть)|написа(?:ти|ть)|напишіть|намалю\p{L}*|замалю\p{L}*|накресл\p{L}*|скла(?:діть|сти)|виписа\p{L}*|виправ\p{L}*|record|write|draw)(?!\p{L})',
);
final _obligation = _pattern(
  r'(?<!\p{L})(?:треба|потрібно|нужно|необхідно|must|required)(?!\p{L})',
);
final _assignmentHeading = _pattern(
  r'^(?:(?:нове|новое) )?завдан(?:ня|ие)\s+(?:з|по|для) ',
);
final _question = _pattern(
  r'^(?:а\s+)?(?:як|яку|які|чи|хто|хіба|коли|можна|кто|когда|как|какую|можно|what|when|who|how|could|can)(?!\p{L})',
);
final _optional = _pattern(
  r"за бажанням|лише для охочих|для тих, кому цікаво|для самоперевірки|за желанием|по желанию|необов'язков\p{L}*|необязательн\p{L}*|if (?:you are|you're) interested|\boptional\b",
);
final _contextOnly = _pattern(
  r"\b(?:old homework|previous worksheet)\b|минул(?:ого|у) (?:тижня|місяця|доповід\p{L}*)|бул[аои] минул|(?:в|у) старій програмі|неактуальн\p{L}*|стар[ау] домашк\p{L}*|(?:дз|завдання)[^.;]{0,45}(?:вказано|є|дивіться) (?:у|в) календарі|хто може,? (?:надішл|скин)|якщо хтось (?:його |її )?(?:вже )?має",
);
final _noSubmission = _pattern(
  r"нічого не здаємо|не (?:треба|потрібно|нужно) (?:зда|сда|принос)\p{L}*|не здавайте|не сдавайте|ніхто не перевірятиме|вже (?:її |його )?закрили",
);
final _onlyWork = _pattern(
  r'(?:стосується|відноситься|касается) (?:тільки|лише|только) ([^.;]+)',
);
final _unrelatedClause = _pattern(
  r'^(?:а\s+)?(?:[^,;]{0,35}\s)?(?:буде консультація|виступає інша група|у нас не буде пари)(?:\W|$)',
);
final _negation = _pattern(
  r'нема(?:є)?[,\s]+[^.!?]{0,45}?(дз|домаш)|(?:дз|домаш\p{L}*)[^.!?]{0,40} (?:немає|нема|не буде)|нет .*?(?:дз|домашн)|не (?:дз|домашн\p{L}* завдан\p{L}*)|no homework|завдання (?:немає|не було)|нічого (?:не задано|не задавали)',
);
final _historical = _pattern(
  r'цитую старе|старе завдання|минулоріч|торішн|прошлогод|old homework|last year|минулого року',
);
final _cancel = _pattern(
  r'скасова\p{L}*|відміни\p{L}*|отмен\p{L}*|cancel(?:led|ed)',
);
final _revision = _pattern(
  r'перенес\p{L}*|переніс|перенесли|відтермін\p{L}*|замість|вместо|продовжили|дедлайн|термін|дедлайн|термин|deadline|^не [^,]{1,70}, а |треба інший|не використовуйте',
);
final _files = _pattern(
  r'файл\p{L}*|вкладенн\p{L}*|прикріп\p{L}*|attachment|worksheet',
);
final _structured = _pattern(
  r'(?:[№#§]\s*\d|(?:вправ\p{L}*|параграф\p{L}*|сторін\p{L}*|exercise)\s*\d)',
);
final _workNumber = _pattern(r'(?<!\d)\d{1,3}(?!\d)');
final _segments = _pattern(
  r'\n+|;\s*|(?<![Уу][Кк][Рр])[.!](?=\s+\p{L})\s+|(?<=\?)\s+(?=\p{L})|,\s+(?=а\s+(?:звіт|завдання|вправ|в\s|у\s))',
);
final _subjectHeading = _pattern(r'^([^:]{1,80}):');
final _repeatedNotice = _pattern(
  r'^(?:нагадую|нагадування|повторюю|напоминаю|reminder)\s*:\s*',
);
final _fileTypes = [
  _pattern(r'практ|pract'),
  _pattern(r'лаб|lab'),
  _pattern(r'реферат|доповід|report'),
  _pattern(r'вправ|упражнен|exercise'),
];
final _schedule = _pattern(
  r'замість .* буде|пару перенес|урок перенес|class moved|(?:заняття|пару|урок) скасова\p{L}*',
);

final _relativeHandIn = _pattern(
  r'^(?:здати|здайте|сдать|сдайте|submit|hand in)\s+(?:сьогодні|сегодня|завтра|післязавтра|послезавтра|today|tomorrow|day after tomorrow)(?:\s+(?:(?:о|в|at)\s+)?\d{1,2}:\d{2})?[.!]?$',
);

final _numberedFileWork = _pattern(
  r'(?<![\p{L}\d])(практ\p{L}*|pract(?:ical|ice)|лаб\p{L}*|lab(?:oratory)?|реферат\p{L}*|доповід\p{L}*|report|вправ\p{L}*|упражнен\p{L}*|exercise)\.?\s*(?:(?:робот\p{L}*|работ\p{L}*|завдан\p{L}*|задан\p{L}*|work)\s*)?(?:[№#]|no\.?)?\s*(\d{1,3})(?![\d\p{L}])',
);

Set<(int, int)> _fileWorkReferences(String text) => {
  for (final match in _numberedFileWork.allMatches(text))
    (
      _fileTypes.indexWhere((kind) => kind.hasMatch(match[1]!)),
      int.parse(match[2]!),
    ),
};

List<int> _adjacentFiles(_Draft draft, HomeworkMessage message) {
  final references = _fileWorkReferences(draft.signature);
  if (references.isEmpty) return draft.matchFiles(message);
  if (references.length != 1) return const [];
  final work = references.single;
  bool matches(String name) {
    final references = _fileWorkReferences(
      normalizeHomeworkText(name.replaceAll(RegExp(r'[_–-]+'), ' ')),
    );
    return references.length == 1 && references.single == work;
  }

  return [
    for (final file in message.attachments.entries)
      if (matches(file.value)) file.key,
  ];
}

class DeterministicHomework {
  const DeterministicHomework();

  /// Batches contain messages from a single monitored chat. All contextual
  /// associations require a reply or a unique candidate in a short window.
  List<HomeworkCandidate> extract(
    List<HomeworkMessage> messages, {
    String timezone = 'Europe/Kyiv',
    List<TimetableSlot> timetable = const [],
    WeekAnchor? anchor,
    Map<String, String> aliases = const {},
    String? chatSubject,
    bool registryOnly = false,
  }) {
    final byId = {for (final m in messages) m.id: m};
    final ordered = byId.values.toList()
      ..sort((a, b) {
        final time = a.sentAt.compareTo(b.sentAt);
        return time != 0 ? time : a.id.compareTo(b.id);
      });
    final vocabulary = {
      if (!registryOnly) ..._subjectWords,
      if (!registryOnly)
        for (final slot in timetable)
          normalizeHomeworkText(slot.subject): slot.subject,
      for (final e in aliases.entries) normalizeHomeworkText(e.key): e.value,
    };
    final lookup = [
      for (final e in (registryOnly ? aliases : vocabulary).entries)
        if (normalizeHomeworkText(e.key).isNotEmpty)
          (
            e.value,
            _pattern(
              '(?<!\\p{L})${RegExp.escape(normalizeHomeworkText(e.key))}(?!\\p{L})',
            ),
          ),
    ];
    final active = <_Draft>[];
    final recent = Queue<_Draft>();
    final roots = <int, List<_Draft>>{};
    for (final message in ordered) {
      if (message.id <= 0) continue;
      while (recent.isNotEmpty &&
          message.sentAt.difference(recent.first.root.sentAt) >
              const Duration(minutes: 3)) {
        recent.removeFirst();
      }
      final normalized = normalizeHomeworkText(message.text);
      if (normalized.startsWith('>')) continue;
      var removedSubmissionQuestion = false;
      final parts = message.text.split(_segments).where((part) {
        final clause = normalizeHomeworkText(part);
        final asksAboutSubmission =
            clause.endsWith('?') &&
            (_question.hasMatch(clause) || _submit.hasMatch(clause));
        if (asksAboutSubmission) removedSubmissionQuestion = true;
        return !_historical.hasMatch(clause) &&
            !_contextOnly.hasMatch(clause) &&
            !_optional.hasMatch(clause) &&
            !_unrelatedClause.hasMatch(clause) &&
            !_schedule.hasMatch(clause) &&
            !asksAboutSubmission;
      }).toList();
      if (parts.isEmpty) continue;
      final text = normalizeHomeworkText(parts.join('. '));
      final mentions = {
        for (final (subject, pattern) in lookup)
          if (pattern.hasMatch(text)) subject,
      };
      final negative = _negation.hasMatch(text) || _noSubmission.hasMatch(text);
      final cancellation = _cancel.hasMatch(text);
      final correction = _revision.hasMatch(text) && !text.contains('?');
      final fileFollowUp =
          message.attachments.isNotEmpty &&
          (_files.hasMatch(text) || text.isEmpty);
      final submission =
          _action.hasMatch(text) &&
          !_work.hasMatch(text) &&
          (_deadlineWord.hasMatch(text) ||
              readScheduleIntent(text) != null ||
              message.replyTo != null && _relativeHandIn.hasMatch(text)) &&
          !text.contains('?');
      if (cancellation ||
          correction ||
          negative ||
          fileFollowUp ||
          submission) {
        var related = _replyRoot(message, byId, roots, mentions);
        if (related == null &&
            message.replyTo == null &&
            (cancellation ||
                correction && !_action.hasMatch(text) ||
                fileFollowUp ||
                submission)) {
          final possible = recent.where(
            (draft) =>
                !draft.cancelled &&
                (draft.confidence != HomeworkConfidence.low ||
                    draft.subject != null) &&
                (mentions.isEmpty || mentions.contains(draft.subject)) &&
                (!fileFollowUp || _adjacentFiles(draft, message).isNotEmpty) &&
                message.sentAt.difference(draft.root.sentAt) <=
                    const Duration(minutes: 3),
          );
          if (possible.length == 1) related = possible.single;
        }
        final restrictedWork = _onlyWork.firstMatch(text)?.group(1);
        final relevantWork =
            restrictedWork == null ||
            related != null &&
                related.signature.contains(
                  String.fromCharCodes(restrictedWork.runes.take(5)),
                );
        if (related != null && relevantWork && related.evidence.length < 13) {
          roots[message.id] = [related];
          related.follow(
            message,
            text,
            timezone,
            timetable,
            anchor,
            cancel: cancellation || negative,
            correction: correction || submission,
            adjacentFiles: message.replyTo == null
                ? _adjacentFiles(related, message)
                : const [],
          );
          continue;
        }
      }
      if (negative ||
          cancellation ||
          text.contains('?') && !_homework.hasMatch(text) ||
          text.startsWith('хто ') ||
          text.startsWith('хіба ')) {
        continue;
      }
      final clauses = <(String, String)>[];
      if (mentions.length > 1) {
        for (final part in parts) {
          final clause = normalizeHomeworkText(part);
          final heading = _subjectHeading.firstMatch(clause)?.group(1);
          final prefix = _pattern(r'^(?:а )?(?:з|із|по|для|на) ')
              .firstMatch(clause);
          final subject =
              (heading == null ? null : vocabulary[heading.trim()]) ??
              (prefix == null
                  ? null
                  : lookup
                        .where(
                          (entry) =>
                              entry.$2.firstMatch(clause)?.start == prefix.end,
                        )
                        .firstOrNull
                        ?.$1);
          if (subject != null &&
              (_structured.hasMatch(clause) ||
                  _shortWork.hasMatch(clause) ||
                  _work.hasMatch(clause) ||
                  _deliverable.hasMatch(clause)) &&
              !_negation.hasMatch(clause) &&
              !_cancel.hasMatch(clause)) {
            clauses.add((part.trim(), subject));
          }
        }
      }
      final split =
          clauses.length >= 2 &&
          clauses.length <= 5 &&
          clauses.map((clause) => clause.$2).toSet().length == clauses.length;
      final proposals = split
          ? clauses
          : [
              (
                removedSubmissionQuestion
                    ? parts.map((part) => part.trim()).join('. ')
                    : message.text,
                mentions.length == 1
                    ? mentions.single
                    : mentions.isEmpty
                    ? chatSubject
                    : null,
              ),
            ];
      final discovered = <_Draft>[];
      for (final (original, subject) in proposals) {
        final clause = split ? normalizeHomeworkText(original) : text;
        final homework =
            _homework.hasMatch(clause) || _assignmentHeading.hasMatch(clause);
        final action = _action.hasMatch(clause);
        final producing = _produce.hasMatch(clause);
        final abbreviated = _shortWork.hasMatch(clause);
        final structured = abbreviated || _structured.hasMatch(clause);
        final namedWork = _work.hasMatch(clause) || abbreviated;
        final work = namedWork || _deliverable.hasMatch(clause) || structured;
        final due = _deadline(
          clause,
          message.sentAt,
          timezone,
          subject,
          timetable,
          anchor,
        );
        final implicit =
            subject != null && work && due.date != null ||
            subject != null &&
                producing &&
                (_obligation.hasMatch(clause) ||
                    _deliverable.hasMatch(clause) &&
                        _deadlineWord.hasMatch(clause)) ||
            homework && producing ||
            split && namedWork;
        if (!(work && (homework || action || structured) || implicit)) continue;
        if (_onlyWork.hasMatch(clause) && !action && !producing) continue;
        final repeated = recent.where(
          (prior) =>
              !prior.cancelled &&
              prior.subject == subject &&
              prior.evidence.length < 13 &&
              message.sentAt.difference(prior.root.sentAt) <=
                  const Duration(minutes: 3) &&
              prior.signature == clause.replaceFirst(_repeatedNotice, ''),
        );
        if (!split && message.attachments.isEmpty && repeated.length == 1) {
          final prior = repeated.single;
          prior.evidence[message.id] = truncateUtf8(message.text, 3500);
          prior.rules.add('repeated-announcement');
          discovered.add(prior);
          continue;
        }
        final draft = _Draft(
          message,
          original,
          subject,
          !split && mentions.length > 1,
          homework && namedWork && (action || structured) ||
                  action && structured && namedWork ||
                  action && message.identifiedTeacher
              ? HomeworkConfidence.high
              : action ||
                    homework ||
                    implicit ||
                    split ||
                    abbreviated && subject != null
              ? HomeworkConfidence.medium
              : HomeworkConfidence.low,
          [
            if (homework) 'explicit-homework',
            if (action) 'assignment-action',
            if (implicit) 'implicit-assignment',
            if (structured) 'numbered-work',
            if (mentions.length == 1 || split) 'explicit-subject',
            if (mentions.isEmpty && subject != null) 'chat-subject',
            if (message.identifiedTeacher) 'identified-teacher',
            if (split) 'independent-subject-clause',
          ],
          variant: split ? normalizeHomeworkText(subject!) : '',
          includeRootFiles: !split,
        );
        draft.due = due;
        active.add(draft);
        recent.add(draft);
        discovered.add(draft);
      }
      if (discovered.isNotEmpty) roots[message.id] = discovered;
    }
    return [for (final draft in active) draft.finish()];
  }

  _Draft? _replyRoot(
    HomeworkMessage message,
    Map<int, HomeworkMessage> messages,
    Map<int, List<_Draft>> roots,
    Set<String> mentions,
  ) {
    var reply = message.replyTo;
    final visited = {message.id};
    for (
      var depth = 0;
      depth < 5 && reply != null && visited.add(reply);
      depth++
    ) {
      final possible = (roots[reply] ?? const <_Draft>[]).where(
        (draft) =>
            (mentions.isEmpty || mentions.contains(draft.subject)) &&
            message.sentAt.difference(draft.root.sentAt) <=
                const Duration(days: 7),
      );
      if (possible.length == 1) return possible.single;
      if (possible.length > 1) return null;
      reply = messages[reply]?.replyTo;
    }
    return null;
  }
}

class _Draft {
  _Draft(
    this.root,
    this.original,
    this.subject,
    this.ambiguousSubject,
    this.confidence,
    this.rules, {
    required this.variant,
    required bool includeRootFiles,
  }) : title = truncateUtf8(original.trim(), 190),
       evidence = {root.id: truncateUtf8(root.text, 3500)},
       attachments = includeRootFiles ? root.attachments.keys.toSet() : <int>{},
       ambiguousFiles = !includeRootFiles && root.attachments.isNotEmpty;
  final HomeworkMessage root;
  final String original;
  final String variant;
  String get signature =>
      normalizeHomeworkText(original).replaceFirst(_repeatedNotice, '');
  final String? subject;
  final bool ambiguousSubject;
  HomeworkConfidence confidence;
  final List<String> rules;
  final Map<int, String> evidence;
  final Set<int> attachments;
  String title;
  bool cancelled = false;
  bool ambiguousFiles;
  _Due due = const _Due();

  void setDue(
    String text,
    DateTime reference,
    String timezone,
    List<TimetableSlot> timetable,
    WeekAnchor? anchor,
  ) {
    final extracted = _deadline(
      text,
      reference,
      timezone,
      subject,
      timetable,
      anchor,
    );
    if (due.source == 'explicit' && extracted.intent != null) return;
    if (extracted.date != null ||
        extracted.intent != null ||
        due.date == null && due.intent == null && extracted.uncertain) {
      due = extracted;
    }
  }

  void follow(
    HomeworkMessage message,
    String text,
    String timezone,
    List<TimetableSlot> timetable,
    WeekAnchor? anchor, {
    required bool cancel,
    required bool correction,
    required List<int> adjacentFiles,
  }) {
    if (cancelled) return;
    evidence[message.id] = truncateUtf8(message.text, 3500);
    rules.add(
      message.replyTo == null ? 'unique-adjacent-follow-up' : 'reply-chain',
    );
    if (cancel) {
      cancelled = true;
      rules.add('explicit-cancellation');
      return;
    }
    if (correction) {
      final replacement = _pattern(r'^не [^,]{1,70}, а (.+)$').firstMatch(text);
      final correctedText = replacement?.group(1) ?? text;
      final oldDue = due;
      setDue(correctedText, message.sentAt, timezone, timetable, anchor);
      if (due != oldDue && due.date != null) rules.add('deadline-correction');
      if (replacement != null &&
          _work.hasMatch(correctedText) &&
          due == oldDue) {
        title = truncateUtf8(correctedText, 190);
        rules.add('work-correction');
      }
      final number = replacement == null
          ? null
          : int.tryParse(correctedText.replaceFirst(RegExp(r'[.!]$'), ''));
      if (number != null &&
          _work.hasMatch(replacement!.group(0)!) &&
          _workNumber.allMatches(title).length == 1) {
        title = title.replaceFirst(_workNumber, '$number');
        rules.add('work-correction');
      }
      if (_action.hasMatch(text) && due.date != null && subject != null) {
        confidence = HomeworkConfidence.high;
      }
      if (_files.hasMatch(text) && text.contains('не використовуйте')) {
        attachments.clear();
        rules.add('attachment-withdrawn');
      } else if (_files.hasMatch(text) && text.contains('замість')) {
        final ordinal = _pattern(r'(перш|друг|трет)\p{L}* файл')
            .firstMatch(text)
            ?.group(1);
        final index = const {'перш': 0, 'друг': 1, 'трет': 2}[ordinal];
        if (index != null && index < root.attachments.length) {
          attachments
            ..clear()
            ..add(root.attachments.keys.elementAt(index));
          rules.add('explicit-attachment-choice');
        } else {
          ambiguousFiles = true;
        }
      }
    }
    final selected = message.replyTo == null
        ? adjacentFiles
        : message.attachments.keys.toList();
    if (selected.isNotEmpty) {
      attachments.addAll(selected);
      rules.add(
        message.replyTo == null
            ? 'filename-work-type-and-number'
            : 'reply-attachment',
      );
    }
  }

  List<int> matchFiles(HomeworkMessage message) {
    final numbers = _workNumber
        .allMatches(signature)
        .map((match) => match[0])
        .toSet();
    final types = _fileTypes.where((type) => type.hasMatch(signature)).toList();
    if (numbers.length != 1 || types.isEmpty) return const [];
    return [
      for (final file in message.attachments.entries)
        if (types.any(
              (type) => type.hasMatch(normalizeHomeworkText(file.value)),
            ) &&
            _workNumber
                .allMatches(file.value)
                .any((match) => match[0] == numbers.single))
          file.key,
    ];
  }

  HomeworkCandidate finish() => HomeworkCandidate(
    root: root.id,
    variant: variant,
    title: title,
    description: truncateUtf8(
      [
        original,
        ...evidence.entries
            .where((entry) => entry.key != root.id)
            .map((entry) => entry.value),
      ].join('\n\n'),
      16000,
    ),
    subject: subject,
    deadline: due.date,
    time: due.time,
    deadlineSource: due.source,
    scheduleIntent: due.intent,
    scheduleReference: due.reference,
    confidence: confidence,
    evidence: evidence,
    attachments: attachments.toList(),
    cancelled: cancelled,
    rules: [
      ...rules.toSet(),
      if (due.source != null) '${due.source}-deadline',
      if (root.attachments.keys.any(attachments.contains))
        'same-message-attachment',
    ],
    uncertainty: [
      if (subject == null)
        ambiguousSubject
            ? 'Multiple subjects mentioned'
            : 'Subject unspecified',
      if (due.uncertain) 'Deadline could not be resolved confidently',
      if (ambiguousFiles) 'Attachment reference is ambiguous',
      if (confidence == HomeworkConfidence.low) 'Assignment intent is weak',
    ],
  );
}

class _Due {
  const _Due({
    this.date,
    this.time,
    this.source,
    this.uncertain = false,
    this.intent,
    this.reference,
  });
  final ScheduleDeadlineIntent? intent;
  final int? reference;
  final String? date;
  final String? time;
  final String? source;
  final bool uncertain;
}

final _dateIso = _pattern(r'(?<!\d)(\d{4}-\d\d-\d\d)(?!\d)');
final _dateLocal = _pattern(
  r'(?<!\d)(\d{1,2})[./](\d{1,2})(?:[./](\d{4}))?(?!\d)',
);
final _time = _pattern(r'(?<!\d)([01]?\d|2[0-3]):([0-5]\d)(?!\d)');
final _deadlineWord = _pattern(
  r"(?<!\p{L})(до|к|на|by|before|due|deadline|термін|термин|срок|дедлайн)(?!\p{L})",
);
final _nextWeek = _pattern(
  r'наступн\p{L}* тиж\p{L}*|следующ\p{L}* недел\p{L}*|next week',
);
final _weekdays = [
  _pattern(r'понеділ\p{L}*|понедель\p{L}*|monday'),
  _pattern(r'вівтор\p{L}*|вторник\p{L}*|tuesday'),
  _pattern(r'(?<!\p{L})серед[уаиі]|сред[уыае]|wednesday'),
  _pattern(r'четвер\p{L}*|четверг\p{L}*|thursday'),
  _pattern(r"п'ятниц\p{L}*|пятниц\p{L}*|friday"),
  _pattern(r'субот\p{L}*|суббот\p{L}*|saturday'),
  _pattern(r'неділ[юяі]|воскресень\p{L}*|sunday'),
];
final _nextDay = _pattern(r'(?<!\p{L})(?:next|наступн\p{L}*|следующ\p{L}*)\s+');
final _relative = _pattern(
  r"(?<!\p{L})(післязавтра|послезавтра|day after tomorrow|завтра|tomorrow|сьогодні|сегодня|today)(?!\p{L})",
);
final _submit = _pattern(
  r'(?<!\p{L})(?:зда(?:ти|йте|вати|ча)|сда(?:ть|йте|ча)|submit|hand in)(?!\p{L})',
);
final _retractedDue = _pattern(
  r'(?<!\p{L})не (?:до|к|на|by) [^,;]{1,45},\s*(?:а|но|but)\s+',
);
final _endPeriod = _pattern(
  r'до кінця (тижня|місяця)|до конца (недели|месяца)|by (?:the )?end of (?:the )?(week|month)',
);
const _months = <String, int>{
  'січня': 1,
  'января': 1,
  'лютого': 2,
  'февраля': 2,
  'березня': 3,
  'марта': 3,
  'квітня': 4,
  'апреля': 4,
  'травня': 5,
  'мая': 5,
  'червня': 6,
  'июня': 6,
  'липня': 7,
  'июля': 7,
  'серпня': 8,
  'августа': 8,
  'вересня': 9,
  'сентября': 9,
  'жовтня': 10,
  'октября': 10,
  'листопада': 11,
  'ноября': 11,
  'грудня': 12,
  'декабря': 12,
};
final _namedDate = _pattern(
  '(?<!\\d)(\\d{1,2})\\s+(${_months.keys.join('|')})(?!\\p{L})(?:\\s+(\\d{4})(?!\\d))?',
);

/// Calendar evidence parsed with the same deterministic rules as Telegram.
({String date, String? time})? explicitHomeworkDeadline(
  String text,
  DateTime reference,
  String timezone,
) {
  final due = _deadline(
    normalizeHomeworkText(text),
    reference,
    timezone,
    null,
    const [],
    null,
  );
  final date = due.date;
  return due.source == 'explicit' && date != null
      ? (date: date, time: due.time)
      : null;
}

_Due _deadline(
  String text,
  DateTime reference,
  String timezone,
  String? subject,
  List<TimetableSlot> timetable,
  WeekAnchor? anchor,
) {
  final local = timetableLocalTime(reference, timezone);
  if (local == null) return const _Due(uncertain: true);
  text = text.replaceAll(_retractedDue, '');
  final today = DateTime.utc(local.year, local.month, local.day);
  final t = _time.firstMatch(text);
  final time = t == null ? null : "${t[1]!.padLeft(2, '0')}:${t[2]}";
  _Due explicit(DateTime date) =>
      _Due(date: formatIsoDate(date), time: time, source: 'explicit');
  final marker =
      _deadlineWord.hasMatch(text) ||
      _submit.hasMatch(text) ||
      _action.hasMatch(text) && _relative.hasMatch(text);
  if (marker) {
    final iso = _dateIso.allMatches(text).map((m) => m[1]!).toSet();
    if (iso.isNotEmpty) {
      final date = iso.length == 1 ? parseIsoDate(iso.single) : null;
      return date == null ? const _Due(uncertain: true) : explicit(date);
    }
    final numeric = [
      ..._dateLocal.allMatches(text),
      ..._namedDate.allMatches(text),
    ];
    if (numeric.isNotEmpty) {
      if (numeric.length != 1) return const _Due(uncertain: true);
      final match = numeric.single;
      final day = int.parse(match[1]!);
      final month = _months[match[2]] ?? int.parse(match[2]!);
      final statedYear = int.tryParse(match[3] ?? '');
      var year = statedYear ?? today.year;
      var date = DateTime.utc(year, month, day);
      if (statedYear == null && date.isBefore(today)) {
        date = DateTime.utc(++year, month, day);
      }
      return date.day != day ||
              date.month != month ||
              statedYear == null && date.difference(today).inDays > 183
          ? const _Due(uncertain: true)
          : explicit(date);
    }
    final end = _endPeriod.firstMatch(text);
    if (end != null) {
      final unit = end[1] ?? end[2];
      return explicit(
        const {'місяця', 'месяца', 'month'}.contains(unit)
            ? DateTime.utc(today.year, today.month + 1, 0)
            : today.add(Duration(days: 7 - today.weekday)),
      );
    }
    final relative = _relative
        .allMatches(text)
        .map(
          (match) => switch (match[0]) {
            'сьогодні' || 'сегодня' || 'today' => 0,
            'завтра' || 'tomorrow' => 1,
            _ => 2,
          },
        )
        .toSet();
    final weekdays = [
      for (var i = 0; i < 7; i++)
        if (_weekdays[i].hasMatch(text)) i + 1,
    ];
    if (relative.length == 1 && weekdays.isEmpty) {
      return explicit(today.add(Duration(days: relative.single)));
    }
    if (relative.isEmpty && weekdays.length == 1) {
      final nextWeek =
          _nextWeek.hasMatch(text) ||
          _nextDay
              .allMatches(text)
              .any(
                (match) =>
                    _weekdays[weekdays.single - 1].matchAsPrefix(
                      text,
                      match.end,
                    ) !=
                    null,
              );
      final days = nextWeek
          ? 7 - today.weekday + weekdays.single
          : (weekdays.single - today.weekday + 7) % 7;
      return explicit(today.add(Duration(days: math.max(0, days))));
    }
    if (weekdays.length + relative.length > 1) {
      return const _Due(uncertain: true);
    }
  }
  final intent = readScheduleIntent(text);
  if (intent != null) {
    final legacyEligible = const {
      ScheduleDeadlineIntent.either,
      ScheduleDeadlineIntent.submission,
      ScheduleDeadlineIntent.preparation,
    }.contains(intent);
    final next = subject == null || !legacyEligible
        ? null
        : nextLessonDate(timetable, subject, local, anchor: anchor);
    return _Due(
      date: next == null ? null : formatIsoDate(next),
      source: next == null ? null : 'timetable',
      uncertain: next == null,
      reference: reference.millisecondsSinceEpoch,
      intent: intent,
    );
  }
  return _Due(
    time: time,
    uncertain: marker || time != null || _nextWeek.hasMatch(text),
  );
}
