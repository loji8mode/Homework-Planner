// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Ukrainian (`uk`).
class AppLocalizationsUk extends AppLocalizations {
  AppLocalizationsUk([String locale = 'uk']) : super(locale);

  @override
  String get navHomework => 'Завдання';

  @override
  String get homeworkHeading => 'Домашні завдання';

  @override
  String get navSchedule => 'Розклад';

  @override
  String get navSources => 'Джерела';

  @override
  String get navSettings => 'Налаштування';

  @override
  String get language => 'Мова';

  @override
  String get systemDefault => 'Системна мова';

  @override
  String get ukrainian => 'Українська';

  @override
  String get english => 'English';

  @override
  String get languageSaveError => 'Не вдалося зберегти вибрану мову.';

  @override
  String get synchronization => 'Синхронізація';

  @override
  String get synchronizationDescription =>
      'Сервер на ПК, перевірка з’єднання та синхронізація';

  @override
  String get toPrepare => 'До підготовки';

  @override
  String get readyToSubmit => 'Готове до здачі';

  @override
  String get academicEvents => 'Навчальні події';

  @override
  String get needsVerification => 'На перевірку';

  @override
  String get needsPreparation => 'Потрібно підготувати';

  @override
  String get academicEvent => 'Навчальна подія';

  @override
  String get submitted => 'Здано';

  @override
  String get completed => 'Виконано';

  @override
  String get cancelled => 'Скасовано';

  @override
  String get todo => 'До виконання';

  @override
  String get all => 'Усі';

  @override
  String get searchHomework => 'Пошук завдань';

  @override
  String get closeSearch => 'Закрити пошук';

  @override
  String get searchHomeworkHint => 'Назва, предмет або опис';

  @override
  String get filtersAndSorting => 'Фільтри й сортування';

  @override
  String get sortBy => 'Сортувати за';

  @override
  String get deadline => 'Термін';

  @override
  String get subject => 'Предмет';

  @override
  String get personalStatus => 'Особистий статус';

  @override
  String get recent => 'Нещодавно додані або оновлені';

  @override
  String get recordType => 'Тип запису';

  @override
  String get assignment => 'Завдання';

  @override
  String get source => 'Джерело';

  @override
  String get telegram => 'Telegram';

  @override
  String get website => 'Вебсайт';

  @override
  String get noSource => 'Без джерела';

  @override
  String get completedOrSubmitted => 'Виконані або здані';

  @override
  String get include => 'Показувати';

  @override
  String get hide => 'Приховувати';

  @override
  String get useCurrentView => 'Як у поточному списку';

  @override
  String get any => 'Будь-який варіант';

  @override
  String get reset => 'Скинути';

  @override
  String get resetFilters => 'Скинути фільтри';

  @override
  String get cancel => 'Скасувати';

  @override
  String get apply => 'Застосувати';

  @override
  String get overdue => 'Прострочені';

  @override
  String get pastDeadline => 'Термін минув';

  @override
  String get today => 'Сьогодні';

  @override
  String get tomorrow => 'Завтра';

  @override
  String get thisWeek => 'Цього тижня';

  @override
  String get later => 'Пізніше';

  @override
  String get noDeadline => 'Без терміну';

  @override
  String get pastEvents => 'Минулі події';

  @override
  String get closed => 'Закриті';

  @override
  String get noMatchingHomework => 'Немає відповідних завдань';

  @override
  String get noMatchingHomeworkHint =>
      'Змініть пошуковий запит або скиньте фільтри.';

  @override
  String get nothingToDo => 'Зараз немає завдань до виконання';

  @override
  String get nothingToVerify => 'Немає завдань на перевірку';

  @override
  String get noHomeworkYet => 'Завдань поки немає';

  @override
  String get checkImported =>
      'Перевірте імпортовані записи в розділі «На перевірку».';

  @override
  String get newAssignments => 'Тут з’являться нові завдання й майбутні події.';

  @override
  String get unknownStatusHint =>
      'Тут з’являться імпортовані записи з невідомим статусом.';

  @override
  String get addOrSync =>
      'Додайте завдання або відкрийте «Синхронізація» в налаштуваннях.';

  @override
  String get taskActions => 'Дії із завданням';

  @override
  String get markReady => 'Позначити готовим до здачі';

  @override
  String get markSubmitted => 'Позначити зданим';

  @override
  String get markCompleted => 'Позначити виконаним';

  @override
  String get reopenTask => 'Повернути до списку завдань';

  @override
  String get selectSubjects => 'Виберіть предмети';

  @override
  String get allSubjects => 'Усі предмети';

  @override
  String get unknownSubject => 'Невідомий предмет';

  @override
  String get searchSubjects => 'Пошук предметів';

  @override
  String get noMatchingSubjects => 'Немає відповідних предметів';

  @override
  String get clearSubjects => 'Скинути фільтр предметів';

  @override
  String get subjectCountsHint =>
      'Лічильники враховують поточний список та інші фільтри.';

  @override
  String subjectsSelected(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Вибрано $count предмета',
      many: 'Вибрано $count предметів',
      few: 'Вибрано $count предмети',
      one: 'Вибрано $count предмет',
    );
    return '$_temp0';
  }

  @override
  String homeworkCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count запису',
      many: '$count записів',
      few: '$count записи',
      one: '$count запис',
    );
    return '$_temp0';
  }

  @override
  String overdueBy(int days) {
    String _temp0 = intl.Intl.pluralLogic(
      days,
      locale: localeName,
      other: 'Прострочено на $days дня',
      many: 'Прострочено на $days днів',
      few: 'Прострочено на $days дні',
      one: 'Прострочено на $days день',
    );
    return '$_temp0';
  }

  @override
  String get setupTitle => 'Налаштуйте семестр';

  @override
  String get setupSubjectHint =>
      'Додайте свої предмети. Назви й скорочення можна змінити пізніше.';

  @override
  String get setupBellHint =>
      'Укажіть початок першої пари й тривалість пар і перерв.';

  @override
  String get setupWeekHint => 'Виберіть предмети для кожної пари.';

  @override
  String get setupSummaryHint =>
      'Розклад працює офлайн. Підключіть джерела, коли будете готові.';

  @override
  String get finishSetup => 'Завершити налаштування';

  @override
  String get continueSetup => 'Продовжити';

  @override
  String setupStep(int step) {
    return 'Крок $step із 4';
  }

  @override
  String get reviewSchedule => 'Перевірте перенесені налаштування';

  @override
  String get legacyNote =>
      'Попередні пари збережено з початковим часом. Додайте розклад дзвінків, щоб призначати пари за номерами.';

  @override
  String get legacyUnplaced => 'Попередні пари без відповідного слота';

  @override
  String get subjectsTitle => 'Предмети';

  @override
  String get addSubject => 'Додати предмет';

  @override
  String get editSubject => 'Редагувати предмет';

  @override
  String get subjectName => 'Назва предмета';

  @override
  String get aliasesLabel => 'Альтернативні назви через кому';

  @override
  String get subjectConflict =>
      'Вкажіть унікальні назву й альтернативні назви (до 12).';

  @override
  String get subjectColor => 'Колір предмета';

  @override
  String get noColor => 'Без кольору';

  @override
  String get archiveSubject => 'Архівувати предмет';

  @override
  String get restoreSubject => 'Відновити предмет';

  @override
  String get archivedSubject => 'В архіві';

  @override
  String get chooseSubject => 'Вибрати предмет';

  @override
  String get vacantSlot => 'Порожня пара';

  @override
  String get emptySlot => 'Залишити порожнім';

  @override
  String get lesson => 'Пара';

  @override
  String get breakLabel => 'Перерва';

  @override
  String get bellSchedules => 'Розклад дзвінків';

  @override
  String get addProfile => 'Додати розклад дзвінків';

  @override
  String get editProfile => 'Розклад дзвінків';

  @override
  String get profileName => 'Назва розкладу';

  @override
  String get defaultProfile => 'Зробити основним';

  @override
  String get normalProfile => 'Основний розклад';

  @override
  String get duplicateProfile => 'Дублювати';

  @override
  String get firstStart => 'Початок першої пари';

  @override
  String get slotCount => 'Пар на день';

  @override
  String get durationMinutes => 'Хвилини';

  @override
  String get endTime => 'Час завершення';

  @override
  String get bulkTimes => 'Задати тривалість усім';

  @override
  String get lessonMinutes => 'Тривалість пари, хв';

  @override
  String get breakMinutes => 'Тривалість перерви, хв';

  @override
  String get invalidTimes =>
      'Укажіть коректний час і додатну тривалість пар у межах доби.';

  @override
  String get weeklyTimetable => 'Тижневий розклад';

  @override
  String get editSchedule => 'Редагувати розклад';

  @override
  String get lessonRegular => 'Звичайна пара';

  @override
  String get lessonLecture => 'Лекція';

  @override
  String get lessonPractical => 'Практична';

  @override
  String get reviewScheduleDeadline =>
      'Уточніть, до якої пари потрібно підготуватися або здати завдання.';

  @override
  String get lessonWeekly => 'Щотижня';

  @override
  String get lessonAlternate => 'Чергування за тижнями';

  @override
  String get noLessonSlot => 'Немає пари';

  @override
  String get chooseWeeklySubject => 'Який предмет залишити щотижня?';

  @override
  String get oddWeek => 'Непарний тиждень';

  @override
  String get evenWeek => 'Парний тиждень';

  @override
  String get weekUnknown => 'Академічний тиждень невідомий';

  @override
  String get weekAnchorLabel => 'Початок відліку академічних тижнів';

  @override
  String get anchorHelp => 'Виберіть дату та парність її академічного тижня.';

  @override
  String get chooseDate => 'Вибрати дату';

  @override
  String get chooseRange => 'Вибрати діапазон дат';

  @override
  String get copyDay => 'Копіювати цей день';

  @override
  String get clearDay => 'Очистити цей день';

  @override
  String get confirmReplace => 'Замінити поточні призначення?';

  @override
  String get moveSwap => 'Перемістити або поміняти місцями';

  @override
  String get moveLesson => 'Перенести пару';

  @override
  String get noLessons => 'Цього дня пар немає';

  @override
  String get noProfile => 'Додайте розклад дзвінків, щоб призначати пари.';

  @override
  String get outsideProfile => 'У цьому розкладі для пари не задано час.';

  @override
  String get previousWeek => 'Попередній тиждень';

  @override
  String get nextWeek => 'Наступний тиждень';

  @override
  String get currentLesson => 'Поточна пара';

  @override
  String get nextScheduled => 'Наступна пара';

  @override
  String get lessonsStart => 'Початок занять';

  @override
  String get lessonsEnd => 'Закінчення занять';

  @override
  String minutesLeft(int minutes) {
    return 'Залишилось $minutes хв';
  }

  @override
  String minutesUntil(int minutes) {
    return 'Через $minutes хв';
  }

  @override
  String get dateChanges => 'Зміни на цю дату';

  @override
  String get cancelLesson => 'Скасувати цю пару';

  @override
  String get replaceLesson => 'Замінити предмет';

  @override
  String get restoreLesson => 'Відновити пару за тижневим розкладом';

  @override
  String get temporaryProfile => 'Тимчасовий розклад дзвінків';

  @override
  String get returnNormal => 'Повернути основний розклад';

  @override
  String get lessonChanged => 'Тимчасова зміна';

  @override
  String get cancelledLesson => 'Пару скасовано';

  @override
  String get connectSources => 'Підключити Telegram або сайт коледжу';

  @override
  String get mapSubject => 'Призначити предмет';

  @override
  String get mapSource => 'Застосувати до цього джерела';

  @override
  String get noSubjectsYet => 'Додайте предмет, щоб продовжити.';

  @override
  String get weekEmptyHint =>
      'Призначте хоча б одну пару або завершіть із порожнім розкладом.';

  @override
  String get keepEmptyWeek => 'Завершити з порожнім розкладом';

  @override
  String get saveLabel => 'Зберегти';

  @override
  String get backLabel => 'Назад';

  @override
  String get colorBlue => 'Синій';

  @override
  String get colorPurple => 'Фіолетовий';

  @override
  String get colorGreen => 'Зелений';

  @override
  String get colorAmber => 'Бурштиновий';

  @override
  String get removeUnusedSubject => 'Видалити невикористаний предмет';

  @override
  String get subjectInUse =>
      'Цей предмет уже використано. Його можна архівувати.';

  @override
  String get subjectInSource => 'Предмет у джерелі';

  @override
  String lessonNumber(int number, String ordinal) {
    String _temp0 = intl.Intl.selectLogic(ordinal, {
      'first': '1-ша пара',
      'second': '2-га пара',
      'third': '3-тя пара',
      'fourth': '4-та пара',
      'fifth': '5-та пара',
      'sixth': '6-та пара',
      'seventh': '7-ма пара',
      'eighth': '8-ма пара',
      'other': 'Пара $number',
    });
    return '$_temp0';
  }

  @override
  String get classGap => 'Вікно';

  @override
  String get beforeClasses => 'До початку занять';

  @override
  String get afterClasses => 'Заняття завершилися';

  @override
  String minutesShort(int minutes) {
    return '$minutes хв';
  }

  @override
  String get scheduleEnd => 'Кінець розкладу';

  @override
  String get invalidEnd =>
      'Укажіть час завершення в межах доби, після початку пари або перерви.';

  @override
  String get appliesToAllIntervals =>
      'Кожне поле задає тривалість усім інтервалам свого типу. Порожнє поле зберігає поточні значення.';

  @override
  String get llmUnavailable =>
      'Сервер на ПК доступний, але модель не відповідає.';

  @override
  String get lessonNotFound =>
      'Протягом 56 днів від дати джерела не знайдено відповідної пари.';

  @override
  String get setupSaveFailed =>
      'Не вдалося зберегти налаштування. Спробуйте ще раз.';

  @override
  String get setupOfflineProcessing =>
      'Автоматичний пошук завдань запрацює після відновлення зв’язку. Ви можете завершити налаштування зараз.';
}
