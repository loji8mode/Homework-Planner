import 'date_utils.dart';
import 'schedule_deadline.dart';
import 'task.dart';
import 'text_utils.dart';
import 'timetable.dart';

String subjectKey(String value) =>
    normalizeKey(value).replaceAll(RegExp('[’‘ʼ]'), "'");

class AcademicSubject {
  const AcademicSubject(
    this.id,
    this.name, {
    this.aliases = const [],
    this.color,
    this.archived = false,
  });
  final int id;
  final String name;
  final List<String> aliases;
  final int? color;
  final bool archived;

  String get wireId => 'subject_$id';
  bool matches(String query) => [
    name,
    ...aliases,
  ].any((label) => subjectKey(label).contains(subjectKey(query)));
  Map<String, Object> toWire() => {
    'id': wireId,
    'name': name,
    'aliases': aliases,
  };
}

List<String> subjectLabels(String name, List<String> aliases) {
  final distinct = <String, String>{};
  for (final value in [name, ...aliases]) {
    if (value.trim().isNotEmpty) {
      distinct.putIfAbsent(subjectKey(value), () => value.trim());
    }
  }
  return distinct.values.toList();
}

class SubjectRegistry {
  SubjectRegistry(this.subjects, {this.mappings = const {}})
    : byId = {for (final subject in subjects) subject.id: subject},
      _names = <String, Set<int>>{} {
    for (final subject in subjects) {
      for (final label in [subject.name, ...subject.aliases]) {
        _names.putIfAbsent(subjectKey(label), () => <int>{}).add(subject.id);
      }
    }
  }

  final List<AcademicSubject> subjects;
  final Map<int, AcademicSubject> byId;
  final Map<String, int> mappings;
  final Map<String, Set<int>> _names;

  Iterable<AcademicSubject> get active =>
      subjects.where((subject) => !subject.archived);

  AcademicSubject? match(
    String? evidence, {
    Iterable<String> sources = const [],
    bool historical = false,
  }) {
    final explicit = sources
        .map((source) => mappings[source])
        .whereType<int>()
        .toSet();
    if (explicit.length > 1) return null;
    final labels = _names[subjectKey(evidence ?? '')] ?? const {};
    final matches = explicit.isEmpty ? labels : explicit;
    if (matches.length != 1) return null;
    final resolved = byId[matches.single];
    return resolved != null && (!resolved.archived || historical)
        ? resolved
        : null;
  }
}

Iterable<String> academicSourceKeys(Iterable<SourceRef> refs) sync* {
  for (final source in refs) {
    if (source.type == 'telegram' && source.chatId != null) {
      yield 'telegram:${source.chatId}';
    }
    if (source.type == 'website' && source.origin == null) {
      yield 'website:${source.siteId}:${source.pageKey}';
      final url = Uri.tryParse(source.pageUrl ?? '');
      if (url != null &&
          url.host == 'college.example.com' &&
          RegExp(r'^/ebook/\d+/?$').hasMatch(url.path)) {
        yield 'college:${url.path.replaceFirst(RegExp(r'/$'), '')}';
      }
    }
  }
}

typedef BellInterval = ({int start, int end, bool lesson, int number});

class BellProfile {
  const BellProfile(this.id, this.name, this.start, this.durations);
  final int id;
  final String name;
  final int start;
  final List<int> durations;

  int get slots => (durations.length + 1) ~/ 2;
  int get end => durations.fold(start, (time, duration) => time + duration);
  bool get valid =>
      name.trim().isNotEmpty &&
      start >= 0 &&
      start < 1440 &&
      durations.isNotEmpty &&
      durations.length <= 15 &&
      durations.length.isOdd &&
      durations.indexed.every((e) => e.$1.isEven ? e.$2 > 0 : e.$2 >= 0) &&
      end <= 1440;

  List<BellInterval> get intervals {
    var minute = start;
    return [
      for (final (i, duration) in durations.indexed)
        (
          start: minute,
          end: minute += duration,
          lesson: i.isEven,
          number: i ~/ 2 + 1,
        ),
    ];
  }

  List<BellInterval> get lessons =>
      intervals.where((interval) => interval.lesson).toList();

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'start': start,
    'durations': durations,
  };
  factory BellProfile.fromJson(Map<String, dynamic> json) => BellProfile(
    json['id'] as int,
    json['name'] as String,
    json['start'] as int,
    (json['durations'] as List).cast<int>(),
  );
}

int? parseClock(String text) {
  final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(text.trim());
  if (match == null) return null;
  final hour = int.parse(match[1]!);
  final minute = int.parse(match[2]!);
  if (minute > 59 || hour > 24 || hour == 24 && minute != 0) return null;
  return 60 * hour + minute;
}

String clockLabel(int minute) =>
    '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';

typedef ProfileOverride = ({String from, String through, int profileId});
typedef DailyLesson = ({
  int slot,
  int subjectId,
  int? start,
  int? end,
  bool exception,
  LessonType? type,
});

typedef SlotRecurrence = ({
  bool alternating,
  int? odd,
  int? even,
  LessonType oddType,
  LessonType evenType,
});

SlotRecurrence weeklyLesson(
  int? subject, [
  LessonType type = LessonType.regular,
]) => (
  alternating: false,
  odd: subject,
  even: subject,
  oddType: type,
  evenType: type,
);

SlotRecurrence alternatingLesson(
  int? odd,
  int? even, {
  LessonType oddType = LessonType.regular,
  LessonType evenType = LessonType.regular,
}) => (
  alternating: true,
  odd: odd,
  even: even,
  oddType: odd == null ? LessonType.regular : oddType,
  evenType: even == null ? LessonType.regular : evenType,
);

class AcademicPlan {
  const AcademicPlan({
    this.step = 0,
    this.review = false,
    this.profiles = const [],
    this.normal,
    this.adopted = false,
    this.week = const {},
    this.lessonTypes = const {},
    this.inactiveLegacyWeek = const {},
    this.adoptedLegacy = const {},
    this.overrides = const [],
    this.exceptions = const {},
  });

  final int step;
  final bool review;
  final List<BellProfile> profiles;
  final int? normal;
  final bool adopted;
  final Set<int> adoptedLegacy;
  final Map<String, int> week;

  /// Optional per-assignment types, indexed by recurring slot or date exception.
  final Map<String, LessonType> lessonTypes;

  /// The inactive snapshot left by the old global mode switch. It stays
  /// available in exported data without replacing the previously active week.
  final Map<String, int> inactiveLegacyWeek;

  bool get hasAlternating => week.keys.any((key) => !key.startsWith('every:'));
  int get assignedSlotCount => week.keys
      .map((key) => key.substring(key.indexOf(':') + 1))
      .toSet()
      .length;
  final List<ProfileOverride> overrides;

  /// A null value explicitly cancels the corresponding recurring slot.
  final Map<String, int?> exceptions;

  bool get complete => step >= 4;
  int get nextProfileId =>
      profiles.fold(0, (high, value) => value.id > high ? value.id : high) + 1;

  AcademicPlan copyWith({
    int? step,
    bool? review,
    List<BellProfile>? profiles,
    int? normal,
    bool? adopted,
    Map<String, int>? week,
    Map<String, LessonType>? lessonTypes,
    Set<int>? adoptedLegacy,
    List<ProfileOverride>? overrides,
    Map<String, int?>? exceptions,
  }) => AcademicPlan(
    step: step ?? this.step,
    review: review ?? this.review,
    profiles: profiles ?? this.profiles,
    normal: normal ?? this.normal,
    adopted: adopted ?? this.adopted,
    week: week ?? this.week,
    lessonTypes: lessonTypes ?? this.lessonTypes,
    inactiveLegacyWeek: inactiveLegacyWeek,
    adoptedLegacy: adoptedLegacy ?? this.adoptedLegacy,
    overrides: overrides ?? this.overrides,
    exceptions: exceptions ?? this.exceptions,
  );

  BellProfile? profileOn(DateTime date) {
    final day = formatIsoDate(date);
    final override = overrides.reversed
        .where(
          (o) => o.from.compareTo(day) <= 0 && o.through.compareTo(day) >= 0,
        )
        .firstOrNull;
    return profiles
        .where((p) => p.id == (override?.profileId ?? normal))
        .firstOrNull;
  }

  String exceptionKey(DateTime date, int slot) =>
      '${formatIsoDate(date)}:$slot';

  SlotRecurrence recurrence(int day, int slot) {
    final weekly = week['every:$day:$slot'];
    if (weekly != null) return weeklyLesson(weekly, _type('every:$day:$slot'));
    final odd = week['odd:$day:$slot'];
    final even = week['even:$day:$slot'];
    return odd == null && even == null
        ? weeklyLesson(null)
        : alternatingLesson(
            odd,
            even,
            oddType: _type('odd:$day:$slot'),
            evenType: _type('even:$day:$slot'),
          );
  }

  int? assigned(int day, int slot, WeekParity? parity) {
    final entry = recurrence(day, slot);
    return switch (parity) {
      WeekParity.odd => entry.odd,
      WeekParity.even => entry.even,
      null => entry.odd == entry.even ? entry.odd : null,
    };
  }

  AcademicPlan setSlot(int day, int slot, int? subject) =>
      setRecurrence(day, slot, weeklyLesson(subject));

  AcademicPlan setRecurrence(int day, int slot, SlotRecurrence entry) {
    final slots = {...week}
      ..remove('every:$day:$slot')
      ..remove('odd:$day:$slot')
      ..remove('even:$day:$slot');
    final types = {...lessonTypes}
      ..remove('every:$day:$slot')
      ..remove('odd:$day:$slot')
      ..remove('even:$day:$slot');
    _putSlot(slots, day, slot, entry, types: types);
    return copyWith(
      week: slots,
      lessonTypes: types,
      adopted: adopted || entry.odd != null || entry.even != null,
    );
  }

  static void _putSlot(
    Map<String, int> slots,
    int day,
    int slot,
    SlotRecurrence entry, {
    Map<String, LessonType>? types,
  }) {
    void put(String key, int? id, LessonType type) {
      if (id == null) return;
      slots[key] = id;
      if (type != LessonType.regular) types?[key] = type;
    }

    if (entry.alternating) {
      put('odd:$day:$slot', entry.odd, entry.oddType);
      put('even:$day:$slot', entry.even, entry.evenType);
    } else {
      put('every:$day:$slot', entry.odd, entry.oddType);
    }
  }

  AcademicPlan clearDay(int day) => copyWith(
    week: {...week}..removeWhere((key, _) => key.split(':')[1] == '$day'),
    lessonTypes: {...lessonTypes}
      ..removeWhere(
        (key, _) =>
            (key.startsWith('every:') ||
                key.startsWith('odd:') ||
                key.startsWith('even:')) &&
            key.split(':')[1] == '$day',
      ),
  );

  AcademicPlan copyDay(int from, int to) {
    if (from == to) return this;
    final cleared = clearDay(to);
    final slots = {...cleared.week};
    final types = {...cleared.lessonTypes};
    for (var slot = 1; slot <= 8; slot++) {
      _putSlot(slots, to, slot, recurrence(from, slot), types: types);
    }
    return copyWith(week: slots, lessonTypes: types);
  }

  LessonType _type(String key) => lessonTypes[key] ?? LessonType.regular;

  LessonType? lessonTypeOn(DateTime date, int slot, WeekParity? parity) {
    final key = exceptionKey(date, slot);
    if (exceptions.containsKey(key)) return _type(key);
    final entry = recurrence(date.weekday, slot);
    return switch (parity) {
      WeekParity.odd => entry.oddType,
      WeekParity.even => entry.evenType,
      null => entry.oddType == entry.evenType ? entry.oddType : null,
    };
  }

  AcademicPlan changeDateSlot(String key, int? subject, {LessonType? type}) =>
      copyWith(
        exceptions: {...exceptions, key: subject},
        lessonTypes: {...lessonTypes}
          ..remove(key)
          ..addAll({
            if (subject != null && type != null && type != LessonType.regular)
              key: type,
          }),
        adopted: adopted || subject != null,
      );

  AcademicPlan restoreDateSlot(String key) => copyWith(
    exceptions: {...exceptions}..remove(key),
    lessonTypes: {...lessonTypes}..remove(key),
  );

  int? subjectOn(DateTime date, int slot, WeekParity? parity) {
    final key = exceptionKey(date, slot);
    if (exceptions.containsKey(key)) return exceptions[key];
    return assigned(date.weekday, slot, parity);
  }

  List<DailyLesson> lessonsOn(DateTime date, WeekParity? parity) {
    if (date.weekday > DateTime.saturday) return const [];
    final times = profileOn(date)?.lessons ?? const [];
    final rows = <DailyLesson>[];
    for (var slot = 1; slot <= 8; slot++) {
      final subject = subjectOn(date, slot, parity);
      if (subject == null) continue;
      final interval = slot <= times.length ? times[slot - 1] : null;
      rows.add((
        slot: slot,
        subjectId: subject,
        start: interval?.start,
        end: interval?.end,
        exception: exceptions.containsKey(exceptionKey(date, slot)),
        type: lessonTypeOn(date, slot, parity),
      ));
    }
    return rows;
  }

  static const nextLessonHorizonDays = 56;

  /// Find the civil date of the next lesson after the evidence timestamp.
  /// Without an anchor, both possible alternating schedules must agree.
  DateTime? nextDate(
    int subjectId,
    DateTime from,
    WeekAnchor? anchor, {
    ScheduleDeadlineIntent intent = ScheduleDeadlineIntent.preparation,
  }) {
    if (intent == ScheduleDeadlineIntent.conflicting) return null;
    if (intent == ScheduleDeadlineIntent.either) {
      final submitted = nextDate(
        subjectId,
        from,
        anchor,
        intent: ScheduleDeadlineIntent.submission,
      );
      final prepared = nextDate(subjectId, from, anchor);
      return submitted == prepared ? prepared : null;
    }
    bool eligible(LessonType? type) => switch (intent) {
      ScheduleDeadlineIntent.submission =>
        type == LessonType.regular || type == LessonType.practical,
      ScheduleDeadlineIntent.practical => type == LessonType.practical,
      ScheduleDeadlineIntent.lecture => type == LessonType.lecture,
      _ => true,
    };
    DateTime? find(bool flip) {
      final now = from.hour * 60 + from.minute;
      final base = DateTime.utc(from.year, from.month, from.day);
      for (var offset = 0; offset <= nextLessonHorizonDays; offset++) {
        final date = base.add(Duration(days: offset));
        final parity =
            anchor?.parityOn(date) ??
            WeekAnchor(
              weekMonday(base),
              flip ? WeekParity.even : WeekParity.odd,
            ).parityOn(date);
        if (lessonsOn(date, parity).any(
          (row) =>
              row.subjectId == subjectId &&
              eligible(row.type) &&
              row.start != null &&
              (offset > 0 || row.start! > now),
        )) {
          return date;
        }
      }
      return null;
    }

    final date = find(false);
    return anchor != null || !hasAlternating || date == find(true)
        ? date
        : null;
  }

  factory AcademicPlan.fromJson(Map<String, dynamic> json) {
    var week = (json['week'] as Map? ?? {}).cast<String, int>();
    var inactive = (json['inactiveLegacyWeek'] as Map? ?? {})
        .cast<String, int>();
    if (json['weekFormat'] != 2) {
      final alternating = json['alternating'] == true;
      inactive = {
        for (final row in week.entries)
          if (row.key.startsWith('every:') == alternating) row.key: row.value,
      };
      if (alternating) {
        final unified = <String, int>{};
        for (var day = 1; day <= 6; day++) {
          for (var slot = 1; slot <= 8; slot++) {
            final odd = week['odd:$day:$slot'];
            final even = week['even:$day:$slot'];
            _putSlot(
              unified,
              day,
              slot,
              odd == even ? weeklyLesson(odd) : alternatingLesson(odd, even),
            );
          }
        }
        week = unified;
      } else {
        week = {...week}..removeWhere((key, _) => !key.startsWith('every:'));
      }
    }
    return AcademicPlan(
      step: json['step'] as int? ?? 0,
      review: json['review'] == true,
      normal: json['normal'] as int?,
      adopted: json['adopted'] == true,
      profiles: [
        for (final p in json['profiles'] as List? ?? [])
          BellProfile.fromJson((p as Map).cast<String, dynamic>()),
      ],
      week: week,
      lessonTypes: {
        for (final entry in ((json['lessonTypes'] as Map?) ?? const {}).entries)
          if (LessonType.values.any((type) => type.name == entry.value))
            entry.key as String: LessonType.values.byName(
              entry.value as String,
            ),
      },
      inactiveLegacyWeek: inactive,
      adoptedLegacy: (json['adoptedLegacy'] as List? ?? []).cast<int>().toSet(),
      overrides: [
        for (final o in json['overrides'] as List? ?? [])
          (
            from: o['from'] as String,
            through: o['through'] as String,
            profileId: o['profileId'] as int,
          ),
      ],
      exceptions: (json['exceptions'] as Map? ?? {}).cast<String, int?>(),
    );
  }

  Map<String, Object?> toJson() => {
    'step': step,
    'review': review,
    'normal': normal,
    'weekFormat': 2,
    if (inactiveLegacyWeek.isNotEmpty) 'inactiveLegacyWeek': inactiveLegacyWeek,
    'adopted': adopted,
    'adoptedLegacy': adoptedLegacy.toList(),
    'profiles': profiles.map((p) => p.toJson()).toList(),
    'week': week,
    if (lessonTypes.isNotEmpty)
      'lessonTypes': lessonTypes.map((key, type) => MapEntry(key, type.name)),
    'overrides': [
      for (final o in overrides)
        {'from': o.from, 'through': o.through, 'profileId': o.profileId},
    ],
    'exceptions': exceptions,
  };
}

ExtractedTask withAcademicIdentity(
  ExtractedTask task,
  int? id, {
  AcademicPlan? plan,
  DateTime? evidenceTime,
  WeekAnchor? anchor,
  String? rawSubject,
  ScheduleDeadlineIntent? originalIntent,
  bool originalOnly = false,
  ({String date, String? time})? explicitEvidence,
  bool verifyScheduleDate = false,
}) {
  final intent =
      originalIntent ??
      task.scheduleIntent ??
      (originalOnly
          ? null
          : readScheduleIntent('${task.title}\n${task.description ?? ''}'));
  final deadline =
      explicitEvidence?.date ??
      (verifyScheduleDate && intent != null && task.deadlineSource != 'website'
          ? null
          : task.deadline);
  final source = explicitEvidence != null
      ? 'website'
      : deadline == null
      ? null
      : task.deadlineSource;
  final description = explicitEvidence?.time == null
      ? task.description
      : [?task.description, 'Due time: ${explicitEvidence!.time}'].join('\n\n');
  final derived =
      plan != null &&
      plan.adopted &&
      evidenceTime != null &&
      deadline == null &&
      intent != null;
  final date = derived && id != null
      ? plan.nextDate(id, evidenceTime, anchor, intent: intent)
      : null;
  return ExtractedTask(
    serverTaskId: task.serverTaskId,
    academicEvidence: task.academicEvidence,
    title: task.title,
    confidence: task.confidence,
    sources: task.sources,
    subject: rawSubject ?? task.subject,
    subjectId: id,
    description: description,
    deadline: date == null ? deadline : formatIsoDate(date),
    deadlineSource: date == null ? source : 'timetable',
    priority: task.priority,
    status: task.status,
    scheduleIntent: derived ? intent : task.scheduleIntent,
    scheduleReference: derived
        ? evidenceTime.millisecondsSinceEpoch
        : task.scheduleReference,
  );
}
