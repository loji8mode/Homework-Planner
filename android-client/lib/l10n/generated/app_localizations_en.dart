// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get navHomework => 'Homework';

  @override
  String get homeworkHeading => 'Homework';

  @override
  String get navSchedule => 'Schedule';

  @override
  String get navSources => 'Sources';

  @override
  String get navSettings => 'Settings';

  @override
  String get language => 'Language';

  @override
  String get systemDefault => 'System default';

  @override
  String get ukrainian => 'Українська';

  @override
  String get english => 'English';

  @override
  String get languageSaveError => 'Could not save the language preference.';

  @override
  String get synchronization => 'Synchronization';

  @override
  String get synchronizationDescription =>
      'PC server, connection checks and sync controls';

  @override
  String get toPrepare => 'To prepare';

  @override
  String get readyToSubmit => 'Ready to submit';

  @override
  String get academicEvents => 'Academic events';

  @override
  String get needsVerification => 'Needs verification';

  @override
  String get needsPreparation => 'Needs preparation';

  @override
  String get academicEvent => 'Academic event';

  @override
  String get submitted => 'Submitted';

  @override
  String get completed => 'Completed';

  @override
  String get cancelled => 'Cancelled';

  @override
  String get todo => 'To do';

  @override
  String get all => 'All';

  @override
  String get searchHomework => 'Search homework';

  @override
  String get closeSearch => 'Close search';

  @override
  String get searchHomeworkHint => 'Title, subject or description';

  @override
  String get filtersAndSorting => 'Filters and sorting';

  @override
  String get sortBy => 'Sort by';

  @override
  String get deadline => 'Deadline';

  @override
  String get subject => 'Subject';

  @override
  String get personalStatus => 'Personal status';

  @override
  String get recent => 'Recently added or updated';

  @override
  String get recordType => 'Record type';

  @override
  String get assignment => 'Assignment';

  @override
  String get source => 'Source';

  @override
  String get telegram => 'Telegram';

  @override
  String get website => 'Website';

  @override
  String get noSource => 'No source';

  @override
  String get completedOrSubmitted => 'Completed or submitted';

  @override
  String get include => 'Include';

  @override
  String get hide => 'Hide';

  @override
  String get useCurrentView => 'Use current view';

  @override
  String get any => 'Any';

  @override
  String get reset => 'Reset';

  @override
  String get resetFilters => 'Reset filters';

  @override
  String get cancel => 'Cancel';

  @override
  String get apply => 'Apply';

  @override
  String get overdue => 'Overdue';

  @override
  String get pastDeadline => 'Past deadline';

  @override
  String get today => 'Today';

  @override
  String get tomorrow => 'Tomorrow';

  @override
  String get thisWeek => 'This week';

  @override
  String get later => 'Later';

  @override
  String get noDeadline => 'No deadline';

  @override
  String get pastEvents => 'Past events';

  @override
  String get closed => 'Closed';

  @override
  String get noMatchingHomework => 'No matching homework';

  @override
  String get noMatchingHomeworkHint =>
      'Try a different search or reset the filters.';

  @override
  String get nothingToDo => 'Nothing to do right now';

  @override
  String get nothingToVerify => 'Nothing to verify';

  @override
  String get noHomeworkYet => 'No homework yet';

  @override
  String get checkImported =>
      'Review Needs verification to check imported records.';

  @override
  String get newAssignments =>
      'New assignments and upcoming events will appear here.';

  @override
  String get unknownStatusHint =>
      'Imported records with an unknown status will appear here.';

  @override
  String get addOrSync => 'Add a task or open Synchronization in Settings.';

  @override
  String get taskActions => 'Task actions';

  @override
  String get markReady => 'Mark ready to submit';

  @override
  String get markSubmitted => 'Mark submitted';

  @override
  String get markCompleted => 'Mark completed';

  @override
  String get reopenTask => 'Reopen task';

  @override
  String get selectSubjects => 'Select subjects';

  @override
  String get allSubjects => 'All subjects';

  @override
  String get unknownSubject => 'Unknown subject';

  @override
  String get searchSubjects => 'Search subjects';

  @override
  String get noMatchingSubjects => 'No matching subjects';

  @override
  String get clearSubjects => 'Clear subject filter';

  @override
  String get subjectCountsHint =>
      'Counts reflect the current view and other filters.';

  @override
  String subjectsSelected(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count subjects selected',
      one: '$count subject selected',
    );
    return '$_temp0';
  }

  @override
  String homeworkCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count records',
      one: '$count record',
    );
    return '$_temp0';
  }

  @override
  String overdueBy(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Overdue by $days days',
      one: 'Overdue by $days day',
    );
    return '$_temp0';
  }

  @override
  String get setupTitle => 'Set up your semester';

  @override
  String get setupSubjectHint =>
      'Add your subjects. You can edit names and aliases any time.';

  @override
  String get setupBellHint =>
      'Set the first start time and the length of classes and breaks.';

  @override
  String get setupWeekHint => 'Choose a subject for each class slot.';

  @override
  String get setupSummaryHint =>
      'Your schedule works offline. Connect sources whenever you are ready.';

  @override
  String get finishSetup => 'Finish setup';

  @override
  String get continueSetup => 'Continue';

  @override
  String setupStep(int step) {
    return 'Step $step of 4';
  }

  @override
  String get reviewSchedule => 'Review your imported setup';

  @override
  String get legacyNote =>
      'Earlier classes keep their original times. Add a bell schedule to use numbered slots.';

  @override
  String get legacyUnplaced => 'Earlier classes without a matching slot';

  @override
  String get subjectsTitle => 'Subjects';

  @override
  String get addSubject => 'Add subject';

  @override
  String get editSubject => 'Edit subject';

  @override
  String get subjectName => 'Subject name';

  @override
  String get aliasesLabel => 'Aliases, separated by commas';

  @override
  String get subjectConflict => 'Use a unique name and aliases (up to 12).';

  @override
  String get subjectColor => 'Subject color';

  @override
  String get noColor => 'No color';

  @override
  String get archiveSubject => 'Archive subject';

  @override
  String get restoreSubject => 'Restore subject';

  @override
  String get archivedSubject => 'Archived';

  @override
  String get chooseSubject => 'Select subject';

  @override
  String get vacantSlot => 'Empty slot';

  @override
  String get emptySlot => 'Leave empty';

  @override
  String get lesson => 'Class';

  @override
  String get breakLabel => 'Break';

  @override
  String get bellSchedules => 'Bell schedules';

  @override
  String get addProfile => 'Add bell schedule';

  @override
  String get editProfile => 'Bell schedule';

  @override
  String get profileName => 'Schedule name';

  @override
  String get defaultProfile => 'Set as default';

  @override
  String get normalProfile => 'Default schedule';

  @override
  String get duplicateProfile => 'Duplicate';

  @override
  String get firstStart => 'First class starts';

  @override
  String get slotCount => 'Classes per day';

  @override
  String get durationMinutes => 'Minutes';

  @override
  String get endTime => 'End time';

  @override
  String get bulkTimes => 'Apply durations';

  @override
  String get lessonMinutes => 'Class duration (min)';

  @override
  String get breakMinutes => 'Break duration (min)';

  @override
  String get invalidTimes =>
      'Enter valid times and positive class durations within one day.';

  @override
  String get weeklyTimetable => 'Weekly timetable';

  @override
  String get editSchedule => 'Edit schedule';

  @override
  String get lessonRegular => 'Regular class';

  @override
  String get lessonLecture => 'Lecture';

  @override
  String get lessonPractical => 'Practical';

  @override
  String get reviewScheduleDeadline =>
      'Check which lesson the preparation or submission is due for.';

  @override
  String get lessonWeekly => 'Every week';

  @override
  String get lessonAlternate => 'Alternate by week';

  @override
  String get noLessonSlot => 'No lesson';

  @override
  String get chooseWeeklySubject => 'Which subject should repeat every week?';

  @override
  String get oddWeek => 'Odd week';

  @override
  String get evenWeek => 'Even week';

  @override
  String get weekUnknown => 'Academic week unknown';

  @override
  String get weekAnchorLabel => 'Academic week reference';

  @override
  String get anchorHelp =>
      'Choose a date and the academic parity of that week.';

  @override
  String get chooseDate => 'Choose date';

  @override
  String get chooseRange => 'Choose dates';

  @override
  String get copyDay => 'Copy this day';

  @override
  String get clearDay => 'Clear this day';

  @override
  String get confirmReplace => 'Replace the current assignments?';

  @override
  String get moveSwap => 'Move or swap';

  @override
  String get moveLesson => 'Move class';

  @override
  String get noLessons => 'No classes on this day';

  @override
  String get noProfile => 'Add a bell schedule to start assigning classes.';

  @override
  String get outsideProfile => 'This schedule has no time for this class.';

  @override
  String get previousWeek => 'Previous week';

  @override
  String get nextWeek => 'Next week';

  @override
  String get currentLesson => 'Current class';

  @override
  String get nextScheduled => 'Next class';

  @override
  String get lessonsStart => 'Classes start';

  @override
  String get lessonsEnd => 'Classes finish';

  @override
  String minutesLeft(int minutes) {
    return '$minutes min left';
  }

  @override
  String minutesUntil(int minutes) {
    return 'In $minutes min';
  }

  @override
  String get dateChanges => 'Changes for this date';

  @override
  String get cancelLesson => 'Cancel this class';

  @override
  String get replaceLesson => 'Replace subject';

  @override
  String get restoreLesson => 'Restore the recurring class';

  @override
  String get temporaryProfile => 'Temporary bell schedule';

  @override
  String get returnNormal => 'Use the default schedule';

  @override
  String get lessonChanged => 'Temporary change';

  @override
  String get cancelledLesson => 'Class cancelled';

  @override
  String get connectSources => 'Connect Telegram or college website';

  @override
  String get mapSubject => 'Assign subject';

  @override
  String get mapSource => 'Use for this source';

  @override
  String get noSubjectsYet => 'Add a subject to continue.';

  @override
  String get weekEmptyHint =>
      'Assign a class or finish with an empty timetable.';

  @override
  String get keepEmptyWeek => 'Finish with an empty timetable';

  @override
  String get saveLabel => 'Save';

  @override
  String get backLabel => 'Back';

  @override
  String get colorBlue => 'Blue';

  @override
  String get colorPurple => 'Purple';

  @override
  String get colorGreen => 'Green';

  @override
  String get colorAmber => 'Amber';

  @override
  String get removeUnusedSubject => 'Remove unused subject';

  @override
  String get subjectInUse =>
      'This subject is already used. You can archive it.';

  @override
  String get subjectInSource => 'Subject in source';

  @override
  String lessonNumber(int number, String ordinal) {
    String _temp0 = intl.Intl.selectLogic(ordinal, {'other': 'Class $number'});
    return '$_temp0';
  }

  @override
  String get classGap => 'Free period';

  @override
  String get beforeClasses => 'Before classes';

  @override
  String get afterClasses => 'Classes finished';

  @override
  String minutesShort(int minutes) {
    return '$minutes min';
  }

  @override
  String get scheduleEnd => 'Schedule ends';

  @override
  String get invalidEnd =>
      'Enter an end time after the start and within this day.';

  @override
  String get appliesToAllIntervals =>
      'Each field applies to all intervals of its type. Leave a field blank to keep those durations.';

  @override
  String get llmUnavailable =>
      'The PC server is reachable, but the model is unavailable.';

  @override
  String get lessonNotFound =>
      'No eligible class was found within 56 days of the source date.';

  @override
  String get setupSaveFailed => 'Setup could not be saved. Try again.';

  @override
  String get setupOfflineProcessing =>
      'Automatic homework processing will become available when the service reconnects. You can finish setup now.';
}
