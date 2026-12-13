enum LessonType { regular, lecture, practical }

enum ScheduleDeadlineIntent {
  submission,
  practical,
  lecture,
  preparation,
  either,
  conflicting,
}

final _nextLesson = RegExp(
  r'(?<!\p{L})(?:наступн\p{L}*|следующ\p{L}*|next)\s+'
  r'(практичн\p{L}*|практик\p{L}*|лекц\p{L}*|пар\p{L}*|занят\p{L}*|урок\p{L}*|'
  r'practical|lab|lecture|class|lesson)(?!\p{L})',
  unicode: true,
  caseSensitive: false,
);
final _submit = RegExp(
  r"(?<!\p{L})(?:зда\p{L}*|подат\p{L}*|надісл\p{L}*|відправ\p{L}*|захис\p{L}*|принес\p{L}*|"
  r"завантаж\p{L}*|submit\p{L}*|submission|hand in|turn in|due)(?!\p{L})",
  unicode: true,
);
final _prepare = RegExp(
  r'(?<!\p{L})(?:підгот\p{L}*|прочит\p{L}*|опрацю\p{L}*|повтор\p{L}*|prepare|read|review|study)(?!\p{L})',
  unicode: true,
);

/// Reads bounded phrases in the original text. A bare "next class" is
/// deliberately ambiguous until the eligible and unrestricted dates agree.
ScheduleDeadlineIntent? readScheduleIntent(String text) {
  final intents = <ScheduleDeadlineIntent>{};
  for (final clause in text.toLowerCase().split(RegExp(r'[.!?;\n]+'))) {
    final submit = _submit.hasMatch(clause);
    final prepare = _prepare.hasMatch(clause);
    for (final match in _nextLesson.allMatches(clause)) {
      final lesson = match[1]!;
      intents.add(
        lesson.startsWith('практ') || lesson == 'practical' || lesson == 'lab'
            ? ScheduleDeadlineIntent.practical
            : lesson.startsWith('лекц') || lesson == 'lecture'
            ? ScheduleDeadlineIntent.lecture
            : submit == prepare
            ? ScheduleDeadlineIntent.either
            : submit
            ? ScheduleDeadlineIntent.submission
            : ScheduleDeadlineIntent.preparation,
      );
    }
  }
  // A title or repeated quote may have less detail than the source body.
  if (intents.length > 1) intents.remove(ScheduleDeadlineIntent.either);
  return intents.length > 1
      ? ScheduleDeadlineIntent.conflicting
      : intents.firstOrNull;
}

ScheduleDeadlineIntent? decodeScheduleIntent(Object? value) =>
    ScheduleDeadlineIntent.values
        .where((intent) => intent.name == value)
        .firstOrNull;
