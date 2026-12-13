enum AppLanguage {
  system(null),
  ukrainian('uk'),
  english('en');

  const AppLanguage(this.code);
  final String? code;

  static AppLanguage fromCode(String? code) => values.firstWhere(
    (language) => language.code == code,
    orElse: () => system,
  );
}

abstract interface class AppLanguageStore {
  Future<AppLanguage> load();
  Future<void> save(AppLanguage language);
}
