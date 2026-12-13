import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_uk.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'generated/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('uk'),
  ];

  /// No description provided for @navHomework.
  ///
  /// In en, this message translates to:
  /// **'Homework'**
  String get navHomework;

  /// No description provided for @homeworkHeading.
  ///
  /// In en, this message translates to:
  /// **'Homework'**
  String get homeworkHeading;

  /// No description provided for @navSchedule.
  ///
  /// In en, this message translates to:
  /// **'Schedule'**
  String get navSchedule;

  /// No description provided for @navSources.
  ///
  /// In en, this message translates to:
  /// **'Sources'**
  String get navSources;

  /// No description provided for @navSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get navSettings;

  /// No description provided for @language.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get language;

  /// No description provided for @systemDefault.
  ///
  /// In en, this message translates to:
  /// **'System default'**
  String get systemDefault;

  /// No description provided for @ukrainian.
  ///
  /// In en, this message translates to:
  /// **'Українська'**
  String get ukrainian;

  /// No description provided for @english.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get english;

  /// No description provided for @languageSaveError.
  ///
  /// In en, this message translates to:
  /// **'Could not save the language preference.'**
  String get languageSaveError;

  /// No description provided for @synchronization.
  ///
  /// In en, this message translates to:
  /// **'Synchronization'**
  String get synchronization;

  /// No description provided for @synchronizationDescription.
  ///
  /// In en, this message translates to:
  /// **'PC server, connection checks and sync controls'**
  String get synchronizationDescription;

  /// No description provided for @toPrepare.
  ///
  /// In en, this message translates to:
  /// **'To prepare'**
  String get toPrepare;

  /// No description provided for @readyToSubmit.
  ///
  /// In en, this message translates to:
  /// **'Ready to submit'**
  String get readyToSubmit;

  /// No description provided for @academicEvents.
  ///
  /// In en, this message translates to:
  /// **'Academic events'**
  String get academicEvents;

  /// No description provided for @needsVerification.
  ///
  /// In en, this message translates to:
  /// **'Needs verification'**
  String get needsVerification;

  /// No description provided for @needsPreparation.
  ///
  /// In en, this message translates to:
  /// **'Needs preparation'**
  String get needsPreparation;

  /// No description provided for @academicEvent.
  ///
  /// In en, this message translates to:
  /// **'Academic event'**
  String get academicEvent;

  /// No description provided for @submitted.
  ///
  /// In en, this message translates to:
  /// **'Submitted'**
  String get submitted;

  /// No description provided for @completed.
  ///
  /// In en, this message translates to:
  /// **'Completed'**
  String get completed;

  /// No description provided for @cancelled.
  ///
  /// In en, this message translates to:
  /// **'Cancelled'**
  String get cancelled;

  /// No description provided for @todo.
  ///
  /// In en, this message translates to:
  /// **'To do'**
  String get todo;

  /// No description provided for @all.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get all;

  /// No description provided for @searchHomework.
  ///
  /// In en, this message translates to:
  /// **'Search homework'**
  String get searchHomework;

  /// No description provided for @closeSearch.
  ///
  /// In en, this message translates to:
  /// **'Close search'**
  String get closeSearch;

  /// No description provided for @searchHomeworkHint.
  ///
  /// In en, this message translates to:
  /// **'Title, subject or description'**
  String get searchHomeworkHint;

  /// No description provided for @filtersAndSorting.
  ///
  /// In en, this message translates to:
  /// **'Filters and sorting'**
  String get filtersAndSorting;

  /// No description provided for @sortBy.
  ///
  /// In en, this message translates to:
  /// **'Sort by'**
  String get sortBy;

  /// No description provided for @deadline.
  ///
  /// In en, this message translates to:
  /// **'Deadline'**
  String get deadline;

  /// No description provided for @subject.
  ///
  /// In en, this message translates to:
  /// **'Subject'**
  String get subject;

  /// No description provided for @personalStatus.
  ///
  /// In en, this message translates to:
  /// **'Personal status'**
  String get personalStatus;

  /// No description provided for @recent.
  ///
  /// In en, this message translates to:
  /// **'Recently added or updated'**
  String get recent;

  /// No description provided for @recordType.
  ///
  /// In en, this message translates to:
  /// **'Record type'**
  String get recordType;

  /// No description provided for @assignment.
  ///
  /// In en, this message translates to:
  /// **'Assignment'**
  String get assignment;

  /// No description provided for @source.
  ///
  /// In en, this message translates to:
  /// **'Source'**
  String get source;

  /// No description provided for @telegram.
  ///
  /// In en, this message translates to:
  /// **'Telegram'**
  String get telegram;

  /// No description provided for @website.
  ///
  /// In en, this message translates to:
  /// **'Website'**
  String get website;

  /// No description provided for @noSource.
  ///
  /// In en, this message translates to:
  /// **'No source'**
  String get noSource;

  /// No description provided for @completedOrSubmitted.
  ///
  /// In en, this message translates to:
  /// **'Completed or submitted'**
  String get completedOrSubmitted;

  /// No description provided for @include.
  ///
  /// In en, this message translates to:
  /// **'Include'**
  String get include;

  /// No description provided for @hide.
  ///
  /// In en, this message translates to:
  /// **'Hide'**
  String get hide;

  /// No description provided for @useCurrentView.
  ///
  /// In en, this message translates to:
  /// **'Use current view'**
  String get useCurrentView;

  /// No description provided for @any.
  ///
  /// In en, this message translates to:
  /// **'Any'**
  String get any;

  /// No description provided for @reset.
  ///
  /// In en, this message translates to:
  /// **'Reset'**
  String get reset;

  /// No description provided for @resetFilters.
  ///
  /// In en, this message translates to:
  /// **'Reset filters'**
  String get resetFilters;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @apply.
  ///
  /// In en, this message translates to:
  /// **'Apply'**
  String get apply;

  /// No description provided for @overdue.
  ///
  /// In en, this message translates to:
  /// **'Overdue'**
  String get overdue;

  /// No description provided for @pastDeadline.
  ///
  /// In en, this message translates to:
  /// **'Past deadline'**
  String get pastDeadline;

  /// No description provided for @today.
  ///
  /// In en, this message translates to:
  /// **'Today'**
  String get today;

  /// No description provided for @tomorrow.
  ///
  /// In en, this message translates to:
  /// **'Tomorrow'**
  String get tomorrow;

  /// No description provided for @thisWeek.
  ///
  /// In en, this message translates to:
  /// **'This week'**
  String get thisWeek;

  /// No description provided for @later.
  ///
  /// In en, this message translates to:
  /// **'Later'**
  String get later;

  /// No description provided for @noDeadline.
  ///
  /// In en, this message translates to:
  /// **'No deadline'**
  String get noDeadline;

  /// No description provided for @pastEvents.
  ///
  /// In en, this message translates to:
  /// **'Past events'**
  String get pastEvents;

  /// No description provided for @closed.
  ///
  /// In en, this message translates to:
  /// **'Closed'**
  String get closed;

  /// No description provided for @noMatchingHomework.
  ///
  /// In en, this message translates to:
  /// **'No matching homework'**
  String get noMatchingHomework;

  /// No description provided for @noMatchingHomeworkHint.
  ///
  /// In en, this message translates to:
  /// **'Try a different search or reset the filters.'**
  String get noMatchingHomeworkHint;

  /// No description provided for @nothingToDo.
  ///
  /// In en, this message translates to:
  /// **'Nothing to do right now'**
  String get nothingToDo;

  /// No description provided for @nothingToVerify.
  ///
  /// In en, this message translates to:
  /// **'Nothing to verify'**
  String get nothingToVerify;

  /// No description provided for @noHomeworkYet.
  ///
  /// In en, this message translates to:
  /// **'No homework yet'**
  String get noHomeworkYet;

  /// No description provided for @checkImported.
  ///
  /// In en, this message translates to:
  /// **'Review Needs verification to check imported records.'**
  String get checkImported;

  /// No description provided for @newAssignments.
  ///
  /// In en, this message translates to:
  /// **'New assignments and upcoming events will appear here.'**
  String get newAssignments;

  /// No description provided for @unknownStatusHint.
  ///
  /// In en, this message translates to:
  /// **'Imported records with an unknown status will appear here.'**
  String get unknownStatusHint;

  /// No description provided for @addOrSync.
  ///
  /// In en, this message translates to:
  /// **'Add a task or open Synchronization in Settings.'**
  String get addOrSync;

  /// No description provided for @taskActions.
  ///
  /// In en, this message translates to:
  /// **'Task actions'**
  String get taskActions;

  /// No description provided for @markReady.
  ///
  /// In en, this message translates to:
  /// **'Mark ready to submit'**
  String get markReady;

  /// No description provided for @markSubmitted.
  ///
  /// In en, this message translates to:
  /// **'Mark submitted'**
  String get markSubmitted;

  /// No description provided for @markCompleted.
  ///
  /// In en, this message translates to:
  /// **'Mark completed'**
  String get markCompleted;

  /// No description provided for @reopenTask.
  ///
  /// In en, this message translates to:
  /// **'Reopen task'**
  String get reopenTask;

  /// No description provided for @selectSubjects.
  ///
  /// In en, this message translates to:
  /// **'Select subjects'**
  String get selectSubjects;

  /// No description provided for @allSubjects.
  ///
  /// In en, this message translates to:
  /// **'All subjects'**
  String get allSubjects;

  /// No description provided for @unknownSubject.
  ///
  /// In en, this message translates to:
  /// **'Unknown subject'**
  String get unknownSubject;

  /// No description provided for @searchSubjects.
  ///
  /// In en, this message translates to:
  /// **'Search subjects'**
  String get searchSubjects;

  /// No description provided for @noMatchingSubjects.
  ///
  /// In en, this message translates to:
  /// **'No matching subjects'**
  String get noMatchingSubjects;

  /// No description provided for @clearSubjects.
  ///
  /// In en, this message translates to:
  /// **'Clear subject filter'**
  String get clearSubjects;

  /// No description provided for @subjectCountsHint.
  ///
  /// In en, this message translates to:
  /// **'Counts reflect the current view and other filters.'**
  String get subjectCountsHint;

  /// No description provided for @subjectsSelected.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{{count} subject selected} other{{count} subjects selected}}'**
  String subjectsSelected(int count);

  /// No description provided for @homeworkCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, one{{count} record} other{{count} records}}'**
  String homeworkCount(int count);

  /// No description provided for @overdueBy.
  ///
  /// In en, this message translates to:
  /// **'{days, plural, one{Overdue by {days} day} other{Overdue by {days} days}}'**
  String overdueBy(int days);

  /// No description provided for @setupTitle.
  ///
  /// In en, this message translates to:
  /// **'Set up your semester'**
  String get setupTitle;

  /// No description provided for @setupSubjectHint.
  ///
  /// In en, this message translates to:
  /// **'Add your subjects. You can edit names and aliases any time.'**
  String get setupSubjectHint;

  /// No description provided for @setupBellHint.
  ///
  /// In en, this message translates to:
  /// **'Set the first start time and the length of classes and breaks.'**
  String get setupBellHint;

  /// No description provided for @setupWeekHint.
  ///
  /// In en, this message translates to:
  /// **'Choose a subject for each class slot.'**
  String get setupWeekHint;

  /// No description provided for @setupSummaryHint.
  ///
  /// In en, this message translates to:
  /// **'Your schedule works offline. Connect sources whenever you are ready.'**
  String get setupSummaryHint;

  /// No description provided for @finishSetup.
  ///
  /// In en, this message translates to:
  /// **'Finish setup'**
  String get finishSetup;

  /// No description provided for @continueSetup.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get continueSetup;

  /// No description provided for @setupStep.
  ///
  /// In en, this message translates to:
  /// **'Step {step} of 4'**
  String setupStep(int step);

  /// No description provided for @reviewSchedule.
  ///
  /// In en, this message translates to:
  /// **'Review your imported setup'**
  String get reviewSchedule;

  /// No description provided for @legacyNote.
  ///
  /// In en, this message translates to:
  /// **'Earlier classes keep their original times. Add a bell schedule to use numbered slots.'**
  String get legacyNote;

  /// No description provided for @legacyUnplaced.
  ///
  /// In en, this message translates to:
  /// **'Earlier classes without a matching slot'**
  String get legacyUnplaced;

  /// No description provided for @subjectsTitle.
  ///
  /// In en, this message translates to:
  /// **'Subjects'**
  String get subjectsTitle;

  /// No description provided for @addSubject.
  ///
  /// In en, this message translates to:
  /// **'Add subject'**
  String get addSubject;

  /// No description provided for @editSubject.
  ///
  /// In en, this message translates to:
  /// **'Edit subject'**
  String get editSubject;

  /// No description provided for @subjectName.
  ///
  /// In en, this message translates to:
  /// **'Subject name'**
  String get subjectName;

  /// No description provided for @aliasesLabel.
  ///
  /// In en, this message translates to:
  /// **'Aliases, separated by commas'**
  String get aliasesLabel;

  /// No description provided for @subjectConflict.
  ///
  /// In en, this message translates to:
  /// **'Use a unique name and aliases (up to 12).'**
  String get subjectConflict;

  /// No description provided for @subjectColor.
  ///
  /// In en, this message translates to:
  /// **'Subject color'**
  String get subjectColor;

  /// No description provided for @noColor.
  ///
  /// In en, this message translates to:
  /// **'No color'**
  String get noColor;

  /// No description provided for @archiveSubject.
  ///
  /// In en, this message translates to:
  /// **'Archive subject'**
  String get archiveSubject;

  /// No description provided for @restoreSubject.
  ///
  /// In en, this message translates to:
  /// **'Restore subject'**
  String get restoreSubject;

  /// No description provided for @archivedSubject.
  ///
  /// In en, this message translates to:
  /// **'Archived'**
  String get archivedSubject;

  /// No description provided for @chooseSubject.
  ///
  /// In en, this message translates to:
  /// **'Select subject'**
  String get chooseSubject;

  /// No description provided for @vacantSlot.
  ///
  /// In en, this message translates to:
  /// **'Empty slot'**
  String get vacantSlot;

  /// No description provided for @emptySlot.
  ///
  /// In en, this message translates to:
  /// **'Leave empty'**
  String get emptySlot;

  /// No description provided for @lesson.
  ///
  /// In en, this message translates to:
  /// **'Class'**
  String get lesson;

  /// No description provided for @breakLabel.
  ///
  /// In en, this message translates to:
  /// **'Break'**
  String get breakLabel;

  /// No description provided for @bellSchedules.
  ///
  /// In en, this message translates to:
  /// **'Bell schedules'**
  String get bellSchedules;

  /// No description provided for @addProfile.
  ///
  /// In en, this message translates to:
  /// **'Add bell schedule'**
  String get addProfile;

  /// No description provided for @editProfile.
  ///
  /// In en, this message translates to:
  /// **'Bell schedule'**
  String get editProfile;

  /// No description provided for @profileName.
  ///
  /// In en, this message translates to:
  /// **'Schedule name'**
  String get profileName;

  /// No description provided for @defaultProfile.
  ///
  /// In en, this message translates to:
  /// **'Set as default'**
  String get defaultProfile;

  /// No description provided for @normalProfile.
  ///
  /// In en, this message translates to:
  /// **'Default schedule'**
  String get normalProfile;

  /// No description provided for @duplicateProfile.
  ///
  /// In en, this message translates to:
  /// **'Duplicate'**
  String get duplicateProfile;

  /// No description provided for @firstStart.
  ///
  /// In en, this message translates to:
  /// **'First class starts'**
  String get firstStart;

  /// No description provided for @slotCount.
  ///
  /// In en, this message translates to:
  /// **'Classes per day'**
  String get slotCount;

  /// No description provided for @durationMinutes.
  ///
  /// In en, this message translates to:
  /// **'Minutes'**
  String get durationMinutes;

  /// No description provided for @endTime.
  ///
  /// In en, this message translates to:
  /// **'End time'**
  String get endTime;

  /// No description provided for @bulkTimes.
  ///
  /// In en, this message translates to:
  /// **'Apply durations'**
  String get bulkTimes;

  /// No description provided for @lessonMinutes.
  ///
  /// In en, this message translates to:
  /// **'Class duration (min)'**
  String get lessonMinutes;

  /// No description provided for @breakMinutes.
  ///
  /// In en, this message translates to:
  /// **'Break duration (min)'**
  String get breakMinutes;

  /// No description provided for @invalidTimes.
  ///
  /// In en, this message translates to:
  /// **'Enter valid times and positive class durations within one day.'**
  String get invalidTimes;

  /// No description provided for @weeklyTimetable.
  ///
  /// In en, this message translates to:
  /// **'Weekly timetable'**
  String get weeklyTimetable;

  /// No description provided for @editSchedule.
  ///
  /// In en, this message translates to:
  /// **'Edit schedule'**
  String get editSchedule;

  /// No description provided for @lessonRegular.
  ///
  /// In en, this message translates to:
  /// **'Regular class'**
  String get lessonRegular;

  /// No description provided for @lessonLecture.
  ///
  /// In en, this message translates to:
  /// **'Lecture'**
  String get lessonLecture;

  /// No description provided for @lessonPractical.
  ///
  /// In en, this message translates to:
  /// **'Practical'**
  String get lessonPractical;

  /// No description provided for @reviewScheduleDeadline.
  ///
  /// In en, this message translates to:
  /// **'Check which lesson the preparation or submission is due for.'**
  String get reviewScheduleDeadline;

  /// No description provided for @lessonWeekly.
  ///
  /// In en, this message translates to:
  /// **'Every week'**
  String get lessonWeekly;

  /// No description provided for @lessonAlternate.
  ///
  /// In en, this message translates to:
  /// **'Alternate by week'**
  String get lessonAlternate;

  /// No description provided for @noLessonSlot.
  ///
  /// In en, this message translates to:
  /// **'No lesson'**
  String get noLessonSlot;

  /// No description provided for @chooseWeeklySubject.
  ///
  /// In en, this message translates to:
  /// **'Which subject should repeat every week?'**
  String get chooseWeeklySubject;

  /// No description provided for @oddWeek.
  ///
  /// In en, this message translates to:
  /// **'Odd week'**
  String get oddWeek;

  /// No description provided for @evenWeek.
  ///
  /// In en, this message translates to:
  /// **'Even week'**
  String get evenWeek;

  /// No description provided for @weekUnknown.
  ///
  /// In en, this message translates to:
  /// **'Academic week unknown'**
  String get weekUnknown;

  /// No description provided for @weekAnchorLabel.
  ///
  /// In en, this message translates to:
  /// **'Academic week reference'**
  String get weekAnchorLabel;

  /// No description provided for @anchorHelp.
  ///
  /// In en, this message translates to:
  /// **'Choose a date and the academic parity of that week.'**
  String get anchorHelp;

  /// No description provided for @chooseDate.
  ///
  /// In en, this message translates to:
  /// **'Choose date'**
  String get chooseDate;

  /// No description provided for @chooseRange.
  ///
  /// In en, this message translates to:
  /// **'Choose dates'**
  String get chooseRange;

  /// No description provided for @copyDay.
  ///
  /// In en, this message translates to:
  /// **'Copy this day'**
  String get copyDay;

  /// No description provided for @clearDay.
  ///
  /// In en, this message translates to:
  /// **'Clear this day'**
  String get clearDay;

  /// No description provided for @confirmReplace.
  ///
  /// In en, this message translates to:
  /// **'Replace the current assignments?'**
  String get confirmReplace;

  /// No description provided for @moveSwap.
  ///
  /// In en, this message translates to:
  /// **'Move or swap'**
  String get moveSwap;

  /// No description provided for @moveLesson.
  ///
  /// In en, this message translates to:
  /// **'Move class'**
  String get moveLesson;

  /// No description provided for @noLessons.
  ///
  /// In en, this message translates to:
  /// **'No classes on this day'**
  String get noLessons;

  /// No description provided for @noProfile.
  ///
  /// In en, this message translates to:
  /// **'Add a bell schedule to start assigning classes.'**
  String get noProfile;

  /// No description provided for @outsideProfile.
  ///
  /// In en, this message translates to:
  /// **'This schedule has no time for this class.'**
  String get outsideProfile;

  /// No description provided for @previousWeek.
  ///
  /// In en, this message translates to:
  /// **'Previous week'**
  String get previousWeek;

  /// No description provided for @nextWeek.
  ///
  /// In en, this message translates to:
  /// **'Next week'**
  String get nextWeek;

  /// No description provided for @currentLesson.
  ///
  /// In en, this message translates to:
  /// **'Current class'**
  String get currentLesson;

  /// No description provided for @nextScheduled.
  ///
  /// In en, this message translates to:
  /// **'Next class'**
  String get nextScheduled;

  /// No description provided for @lessonsStart.
  ///
  /// In en, this message translates to:
  /// **'Classes start'**
  String get lessonsStart;

  /// No description provided for @lessonsEnd.
  ///
  /// In en, this message translates to:
  /// **'Classes finish'**
  String get lessonsEnd;

  /// No description provided for @minutesLeft.
  ///
  /// In en, this message translates to:
  /// **'{minutes} min left'**
  String minutesLeft(int minutes);

  /// No description provided for @minutesUntil.
  ///
  /// In en, this message translates to:
  /// **'In {minutes} min'**
  String minutesUntil(int minutes);

  /// No description provided for @dateChanges.
  ///
  /// In en, this message translates to:
  /// **'Changes for this date'**
  String get dateChanges;

  /// No description provided for @cancelLesson.
  ///
  /// In en, this message translates to:
  /// **'Cancel this class'**
  String get cancelLesson;

  /// No description provided for @replaceLesson.
  ///
  /// In en, this message translates to:
  /// **'Replace subject'**
  String get replaceLesson;

  /// No description provided for @restoreLesson.
  ///
  /// In en, this message translates to:
  /// **'Restore the recurring class'**
  String get restoreLesson;

  /// No description provided for @temporaryProfile.
  ///
  /// In en, this message translates to:
  /// **'Temporary bell schedule'**
  String get temporaryProfile;

  /// No description provided for @returnNormal.
  ///
  /// In en, this message translates to:
  /// **'Use the default schedule'**
  String get returnNormal;

  /// No description provided for @lessonChanged.
  ///
  /// In en, this message translates to:
  /// **'Temporary change'**
  String get lessonChanged;

  /// No description provided for @cancelledLesson.
  ///
  /// In en, this message translates to:
  /// **'Class cancelled'**
  String get cancelledLesson;

  /// No description provided for @connectSources.
  ///
  /// In en, this message translates to:
  /// **'Connect Telegram or college website'**
  String get connectSources;

  /// No description provided for @mapSubject.
  ///
  /// In en, this message translates to:
  /// **'Assign subject'**
  String get mapSubject;

  /// No description provided for @mapSource.
  ///
  /// In en, this message translates to:
  /// **'Use for this source'**
  String get mapSource;

  /// No description provided for @noSubjectsYet.
  ///
  /// In en, this message translates to:
  /// **'Add a subject to continue.'**
  String get noSubjectsYet;

  /// No description provided for @weekEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Assign a class or finish with an empty timetable.'**
  String get weekEmptyHint;

  /// No description provided for @keepEmptyWeek.
  ///
  /// In en, this message translates to:
  /// **'Finish with an empty timetable'**
  String get keepEmptyWeek;

  /// No description provided for @saveLabel.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get saveLabel;

  /// No description provided for @backLabel.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get backLabel;

  /// No description provided for @colorBlue.
  ///
  /// In en, this message translates to:
  /// **'Blue'**
  String get colorBlue;

  /// No description provided for @colorPurple.
  ///
  /// In en, this message translates to:
  /// **'Purple'**
  String get colorPurple;

  /// No description provided for @colorGreen.
  ///
  /// In en, this message translates to:
  /// **'Green'**
  String get colorGreen;

  /// No description provided for @colorAmber.
  ///
  /// In en, this message translates to:
  /// **'Amber'**
  String get colorAmber;

  /// No description provided for @removeUnusedSubject.
  ///
  /// In en, this message translates to:
  /// **'Remove unused subject'**
  String get removeUnusedSubject;

  /// No description provided for @subjectInUse.
  ///
  /// In en, this message translates to:
  /// **'This subject is already used. You can archive it.'**
  String get subjectInUse;

  /// No description provided for @subjectInSource.
  ///
  /// In en, this message translates to:
  /// **'Subject in source'**
  String get subjectInSource;

  /// No description provided for @lessonNumber.
  ///
  /// In en, this message translates to:
  /// **'{ordinal, select, other{Class {number}}}'**
  String lessonNumber(int number, String ordinal);

  /// No description provided for @classGap.
  ///
  /// In en, this message translates to:
  /// **'Free period'**
  String get classGap;

  /// No description provided for @beforeClasses.
  ///
  /// In en, this message translates to:
  /// **'Before classes'**
  String get beforeClasses;

  /// No description provided for @afterClasses.
  ///
  /// In en, this message translates to:
  /// **'Classes finished'**
  String get afterClasses;

  /// No description provided for @minutesShort.
  ///
  /// In en, this message translates to:
  /// **'{minutes} min'**
  String minutesShort(int minutes);

  /// No description provided for @scheduleEnd.
  ///
  /// In en, this message translates to:
  /// **'Schedule ends'**
  String get scheduleEnd;

  /// No description provided for @invalidEnd.
  ///
  /// In en, this message translates to:
  /// **'Enter an end time after the start and within this day.'**
  String get invalidEnd;

  /// No description provided for @appliesToAllIntervals.
  ///
  /// In en, this message translates to:
  /// **'Each field applies to all intervals of its type. Leave a field blank to keep those durations.'**
  String get appliesToAllIntervals;

  /// No description provided for @llmUnavailable.
  ///
  /// In en, this message translates to:
  /// **'The PC server is reachable, but the model is unavailable.'**
  String get llmUnavailable;

  /// No description provided for @lessonNotFound.
  ///
  /// In en, this message translates to:
  /// **'No eligible class was found within 56 days of the source date.'**
  String get lessonNotFound;

  /// No description provided for @setupSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Setup could not be saved. Try again.'**
  String get setupSaveFailed;

  /// No description provided for @setupOfflineProcessing.
  ///
  /// In en, this message translates to:
  /// **'Automatic homework processing will become available when the service reconnects. You can finish setup now.'**
  String get setupOfflineProcessing;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'uk'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'uk':
      return AppLocalizationsUk();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
