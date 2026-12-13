import 'academic_plan.dart';
import 'date_utils.dart';

enum SchedulePhase {
  otherDate,
  empty,
  beforeClasses,
  inClass,
  inBreak,
  freePeriod,
  finished,
}

typedef ScheduleGap = ({int start, int end, bool freePeriod});

/// A snapshot of the effectively scheduled lessons, independent of the UI clock.
class ScheduleProgress {
  ScheduleProgress({
    required DateTime date,
    required DateTime now,
    required List<DailyLesson> lessons,
  }) : lessons = [
         for (final row in lessons)
           if (row.start != null && row.end != null && row.end! > row.start!)
             row,
       ] {
    gapsAfter = {
      for (var i = 1; i < this.lessons.length; i++)
        if (this.lessons[i - 1].end! < this.lessons[i].start!)
          this.lessons[i - 1].slot: (
            start: this.lessons[i - 1].end!,
            end: this.lessons[i].start!,
            freePeriod: this.lessons[i].slot > this.lessons[i - 1].slot + 1,
          ),
    };
    if (formatIsoDate(date) != formatIsoDate(now)) {
      phase = SchedulePhase.otherDate;
      return;
    }
    if (this.lessons.isEmpty) {
      phase = SchedulePhase.empty;
      return;
    }
    final seconds = (now.hour * 60 + now.minute) * 60 + now.second;
    current = this.lessons
        .where((row) => row.start! * 60 <= seconds && seconds < row.end! * 60)
        .firstOrNull;
    next = this.lessons.where((row) => row.start! * 60 > seconds).firstOrNull;
    if (next case final row?) {
      nextMinutes = _ceilMinutes(row.start! * 60 - seconds);
    }
    if (current case final row?) {
      final start = row.start! * 60;
      final end = row.end! * 60;
      remainingMinutes = _ceilMinutes(end - seconds);
      fraction = (seconds - start) / (end - start);
      phase = SchedulePhase.inClass;
    } else if (seconds < firstStart! * 60) {
      phase = SchedulePhase.beforeClasses;
    } else if (seconds >= lastEnd! * 60) {
      phase = SchedulePhase.finished;
    } else {
      final gap = gapsAfter.values
          .where((gap) => gap.start * 60 <= seconds && seconds < gap.end * 60)
          .firstOrNull;
      phase = gap?.freePeriod == true
          ? SchedulePhase.freePeriod
          : SchedulePhase.inBreak;
    }
  }

  static int _ceilMinutes(int seconds) => (seconds + 59) ~/ 60;

  final List<DailyLesson> lessons;
  late final Map<int, ScheduleGap> gapsAfter;
  int? get firstStart => lessons.firstOrNull?.start;
  int? get lastEnd => lessons.lastOrNull?.end;
  late final SchedulePhase phase;
  DailyLesson? current;
  DailyLesson? next;
  int? remainingMinutes;
  int? nextMinutes;
  double? fraction;
}
