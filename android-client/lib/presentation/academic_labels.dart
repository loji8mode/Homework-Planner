import '../l10n/generated/app_localizations.dart';

extension AcademicLabels on AppLocalizations {
  String classLabel(int number) {
    const ordinals = [
      'first',
      'second',
      'third',
      'fourth',
      'fifth',
      'sixth',
      'seventh',
      'eighth',
    ];
    return lessonNumber(
      number,
      number >= 1 && number <= 8 ? ordinals[number - 1] : 'other',
    );
  }
}
