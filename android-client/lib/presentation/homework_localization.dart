import '../domain/app_language.dart';
import '../domain/urgency.dart';
import '../l10n/generated/app_localizations.dart';
import 'homework_dashboard.dart';

extension HomeworkLocalization on AppLocalizations {
  String languageName(AppLanguage value) => switch (value) {
    AppLanguage.system => systemDefault,
    AppLanguage.ukrainian => ukrainian,
    AppLanguage.english => english,
  };

  String categoryName(HomeworkCategory value) => switch (value) {
    HomeworkCategory.toPrepare => toPrepare,
    HomeworkCategory.readyToSubmit => readyToSubmit,
    HomeworkCategory.academicEvents => academicEvents,
    HomeworkCategory.needsVerification => needsVerification,
  };

  String viewName(HomeworkView value) => switch (value) {
    HomeworkView.todo => todo,
    HomeworkView.verification => needsVerification,
    HomeworkView.all => all,
  };

  String statusName(HomeworkState value) => switch (value) {
    HomeworkState.preparation => needsPreparation,
    HomeworkState.ready => readyToSubmit,
    HomeworkState.event => academicEvent,
    HomeworkState.verification => needsVerification,
    HomeworkState.submitted => submitted,
    HomeworkState.completed => completed,
    HomeworkState.cancelled => cancelled,
  };

  String sourceName(HomeworkSource value) => switch (value) {
    HomeworkSource.telegram => telegram,
    HomeworkSource.website => website,
    HomeworkSource.noSource => noSource,
  };

  String sortName(HomeworkSort value) => switch (value) {
    HomeworkSort.deadline => deadline,
    HomeworkSort.subject => subject,
    HomeworkSort.status => personalStatus,
    HomeworkSort.recent => recent,
  };

  String sectionName(HomeworkSection value) => switch (value) {
    HomeworkSection.overdue => overdue,
    HomeworkSection.today => today,
    HomeworkSection.tomorrow => tomorrow,
    HomeworkSection.thisWeek => thisWeek,
    HomeworkSection.later => later,
    HomeworkSection.undated => noDeadline,
    HomeworkSection.verification => needsVerification,
    HomeworkSection.pastEvents => pastEvents,
    HomeworkSection.closed => closed,
  };

  String deadlineName(DueBucket value) => switch (value) {
    DueBucket.overdue => pastDeadline,
    DueBucket.today => today,
    DueBucket.tomorrow => tomorrow,
    DueBucket.thisWeek => thisWeek,
    DueBucket.later => later,
    DueBucket.undated => noDeadline,
  };
}
