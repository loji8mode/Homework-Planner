import 'package:flutter/material.dart';

import '../data/local/sqlite_telegram_inbox.dart';
import '../data/local/sqlite_academic_store.dart';
import '../data/local/sqlite_app_language_store.dart';
import '../domain/source_connection.dart';
import '../data/remote/pc_api.dart';
import '../data/remote/backend_installation.dart';
import '../data/sources/sample_dataset.dart';
import '../data/sources/telegram_export_parser.dart';
import '../domain/app_language.dart';
import '../domain/academic_plan.dart';
import '../domain/college.dart';
import '../domain/pc_settings.dart';
import '../domain/repositories.dart';
import '../domain/source.dart';
import '../domain/task.dart';
import '../domain/telegram_inbox.dart';
import '../domain/timetable.dart';
import '../services/collection_service.dart';
import '../services/college_service.dart';
import '../services/connection_probe.dart';
import '../services/sync_service.dart';
import '../services/telegram_account.dart';
import '../services/telegram_collection.dart';
import '../services/telegram_detection.dart';
import '../services/telegram_evaluation.dart';
import '../services/telegram_import_service.dart';

/// The single piece of UI state. Holds no business logic: everything
/// deterministic lives in domain/ and services/.
class AppController extends ChangeNotifier {
  AppController({
    required this.settingsStore,
    required this.taskRepo,
    required this.outboxRepo,
    required this.sync,
    required this.apiFactory,
    required this.sourceRepo,
    required this.collectedRepo,
    required this.importService,
    required this.timetableRepo,
    required this.collectionService,
    this.college,
    this.languageStore,
    this.preferences,
    this.backendSettings,
    this.backendInstallation,
    this.invalidateBackend,
    this.databasePath,
    this.academicStore,
    this.telegram,
    this.telegramInbox,
    this.telegramCollection,
    this.telegramDetection,
    this.telegramEvaluation,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final SettingsStore settingsStore;
  final TaskRepository taskRepo;
  final OutboxRepository outboxRepo;
  final SyncService sync;
  final PcApi Function(PcSettings) apiFactory;
  final SourceRepository sourceRepo;
  final CollectedRepository collectedRepo;
  final TelegramImportService importService;
  final TimetableRepository timetableRepo;
  final CollectionService collectionService;
  final CollegeService? college;
  final AppLanguageStore? languageStore;
  final SqliteAppLanguageStore? preferences;
  final Future<PcSettings?> Function(PcSettings)? backendSettings;
  final BackendInstallation? backendInstallation;
  final VoidCallback? invalidateBackend;
  final String? databasePath;
  ThemeMode themeMode = ThemeMode.system;
  bool collectingSources = false;
  bool collectionInterrupted = false;

  final SqliteAcademicStore? academicStore;
  final TelegramAccount? telegram;
  final SqliteTelegramInbox? telegramInbox;
  final TelegramCollection? telegramCollection;
  final TelegramDetection? telegramDetection;
  final TelegramEvaluation? telegramEvaluation;
  final DateTime Function() _now;

  PcSettings settings = const PcSettings();
  SubjectRegistry registry = SubjectRegistry(const []);
  AcademicPlan academicPlan = const AcademicPlan(step: 4);

  AppLanguage language = AppLanguage.system;
  List<CollegeSubjectLink> collegeSubjects = const [];
  List<StoredTask> tasks = const [];
  List<OutboxJob> jobs = const [];
  List<SourceSummary> sources = const [];
  List<TimetableSlot> timetable = const [];
  WeekAnchor? timetableAnchor;

  DateTime? get timetableToday => timetableLocalTime(_now(), settings.timezone);

  ConnectionStatus? connection;
  bool checkingConnection = false;

  SyncStatus syncStatus = const SyncStatus.idle();
  bool syncing = false;
  SyncReport? lastReport;
  String? errorMessage;

  DateTime get today => _now();

  Future<void> init() async {
    settings = await settingsStore.load();
    language = await languageStore?.load() ?? AppLanguage.system;
    themeMode = await preferences?.loadTheme() ?? ThemeMode.system;
    academicPlan = await academicStore?.loadPlan() ?? academicPlan;
    await telegramDetection?.migrateAliases();
    await reload();
  }

  Future<void> reload() async {
    tasks = await taskRepo.all();
    jobs = await outboxRepo.recent(limit: 20);
    final list = await sourceRepo.all();
    final counts = await collectedRepo.countsBySource();
    sources = [
      for (final s in list) SourceSummary(s, counts[s.id] ?? const SourceCounts()),
    ]..sort((a, b) => a.source.displayName
        .toLowerCase()
        .compareTo(b.source.displayName.toLowerCase()));
    timetable = await timetableRepo.all();
    collegeSubjects = await college?.repository.homeworkSubjects() ?? const [];
    registry = await academicStore?.registry() ?? registry;
    timetableAnchor = await timetableRepo.loadAnchor();
    notifyListeners();
  }

  Future<void> saveAcademicPlan(AcademicPlan plan) async {
    if (academicPlan.normal == null && plan.normal != null && timetable.isNotEmpty && !plan.adopted) {
      final profile = plan.profiles.where((p) => p.id == plan.normal).single;
      final slots = {
        for (final row in profile.lessons) row.start: row.number,
      };
      final old = timetable.where((row) => slots.containsKey(row.startMinutes) && row.weekday <= 6);
      final adopted = <int>{};
      for (final row in old) {
        final subject = registry.match(row.subject, historical: true);
        if (subject == null) continue;
        final slot = slots[row.startMinutes]!;
        final current = plan.recurrence(row.weekday, slot);
        final odd = row.weeks.includes(WeekParity.odd);
        final even = row.weeks.includes(WeekParity.even);
        if ((odd && current.odd != null) || (even && current.even != null)) {
          continue;
        }
        final oddId = odd ? subject.id : current.odd;
        final evenId = even ? subject.id : current.even;
        plan = plan.setRecurrence(
          row.weekday, slot,
          oddId == evenId ? weeklyLesson(oddId) : alternatingLesson(oddId, evenId),
        );
        if (row.id case final id?) adopted.add(id);
      }
      plan = plan.copyWith(adoptedLegacy: adopted);
    }
    await academicStore?.savePlan(plan, anchor: timetableAnchor, timezone: settings.timezone);
    academicPlan = plan;
    if (academicStore != null) tasks = await taskRepo.all();
    notifyListeners();
  }

  Future<void> saveSubject({int? id, required String name, List<String> aliases = const [], int? color, bool archived = false}) async {
    await academicStore!.saveSubject(id: id, name: name, aliases: aliases, color: color, archived: archived);
    registry = await academicStore!.registry();
    notifyListeners();
  }

  Future<bool> removeUnusedSubject(int id) async {
    final removed = await academicStore!.removeUnusedSubject(id);
    if (removed) {
      registry = await academicStore!.registry();
      notifyListeners();
    }
    return removed;
  }

  Future<void> mapSourceSubject(String source, int? id) async {
    await academicStore?.mapSource(source, id);
    registry = await academicStore?.registry() ?? registry;
    notifyListeners();
  }

  Future<void> mapTaskSubject(StoredTask task, int? id, {String? source}) async {
    await academicStore?.mapTask(task.id!, id, source: source,
      anchor: timetableAnchor, timezone: settings.timezone);
    await reload();
  }

  /// New items from enabled website sources that no batch contains yet.
  int get pendingMessageCount => sources
      .where((s) => s.source.enabled && s.source.type == 'website')
      .fold(0, (sum, s) => sum + s.counts.pending);

  Future<void> createInboxTask(InboxMessage message, {
    required String title, String? subject, String? description, String? deadline,
    required Set<int> attachmentIds,
    ({int? id})? subjectChoice,
  }) async {
    final now = _now();
    final evidence = [
      SourceRef.telegram(chatId: message.chatKey, messageId: message.messageId),
      for (final file in message.attachments)
        if (file.storageKey != null && attachmentIds.contains(file.id))
          SourceRef.website(siteId: 'telegram:${message.chatKey}',
            pageKey: '${message.messageId}:file:${file.id}', origin: 'telegram_file',
            filename: file.filename, viaChatId: message.chatKey, viaMessageId: message.messageId,
            attachmentId: file.id, storageKey: file.storageKey),
    ];
    final academicSubject = subjectChoice == null
        ? registry.match(subject, sources: academicSourceKeys(evidence))
        : registry.byId[subjectChoice.id];
    final from = timetableLocalTime(message.sentAt, settings.timezone);
    final task = ExtractedTask(serverTaskId: 'manual:${message.sourceId}:${now.microsecondsSinceEpoch}',
      title: title, subject: subject, description: description,
      deadline: deadline, deadlineSource: deadline == null ? null : 'manual',
      confidence: 1, sources: evidence);
    final resolved = academicPlan.adopted
        ? withAcademicIdentity(task, academicSubject?.id, plan: academicPlan, evidenceTime: from, anchor: timetableAnchor)
        : applyTimetable([task], timetable, from, anchor: timetableAnchor).single;
    await taskRepo.save([StoredTask(
      id: null, serverTaskId: resolved.serverTaskId, title: resolved.title,
      subject: resolved.subject, description: resolved.description,
      deadline: resolved.deadline, deadlineSource: resolved.deadlineSource, confidence: 1,
      personalStatus: TaskPersonalStatus.needsPreparation,
      subjectId: academicSubject?.id,
      subjectManual: subjectChoice != null,
      scheduleReference: resolved.scheduleReference,
      scheduleIntent: resolved.scheduleIntent,
      sources: evidence, firstSeenAt: now, lastSeenAt: now,
    )]);
    await reload();
  }

  Future<void> setSourceEnabled(MonitoredSource source, bool enabled) async {
    final id = source.id;
    if (id == null) return;
    await sourceRepo.setEnabled(id, enabled);
    await reload();
  }

  Future<void> setSourceContentTypes(
    MonitoredSource source, {
    bool? messages,
    bool? links,
    bool? files,
  }) async {
    final id = source.id;
    if (id == null) return;
    await sourceRepo.setContentTypes(id, messages: messages, links: links, files: files);
    await reload();
  }

  Future<TimetableSlot> saveTimetableSlot(TimetableSlot slot) async {
    final saved = await timetableRepo.save(slot);
    await reload();
    return saved;
  }

  Future<void> saveTimetableAnchor(WeekAnchor? anchor) async {
    await timetableRepo.saveAnchor(anchor);
    timetableAnchor = anchor;
    await saveAcademicPlan(academicPlan);
  }

  Future<void> deleteTimetableSlot(int id) async {
    await timetableRepo.delete(id);
    await reload();
  }

  /// Reads the export DIRECTORY (the folder the user picked, containing
  /// result.json) in the background. Throws ImportFormatException with a
  /// readable message when the folder cannot be used.
  Future<ExportDirectoryPreview> previewExport(String exportDirPath) =>
      TelegramImportService.readExportDirectory(exportDirPath);

  Future<ImportSummary> importChats(
    List<ParsedChat> chats,
    int lastDays, {
    String? exportDirPath,
  }) async {
    final summary = await importService.importChats(
      chats,
      lastDays: lastDays,
      exportDirPath: exportDirPath,
    );
    final detection = telegramDetection;
    if (detection != null) {
      await detection.registerImported(chats.map((chat) => chat.externalId).toSet(),
        TelegramImportService.importCutoff(_now(), lastDays));
      await detection.refresh(TelegramDetection.importAccount, timezone: settings.timezone,
        timetable: timetable, anchor: timetableAnchor);
    }
    await reload();
    return summary;
  }

  Future<void> retryJob(OutboxJob job) async {
    await sync.retry(job);
    await reload();
  }

  Future<bool> setLanguage(AppLanguage value) async {
    try {
      await languageStore?.save(value);
    } catch (_) {
      return false;
    }
    language = value;
    notifyListeners();
    return true;
  }

  Future<bool> setTheme(ThemeMode value) async {
    try {
      await preferences?.saveTheme(value);
    } catch (_) {
      return false;
    }
    themeMode = value;
    notifyListeners();
    return true;
  }

  Future<void> synchronizeSources() async {
    if (collectingSources) return;
    collectingSources = true;
    collectionInterrupted = false;
    notifyListeners();
    final website = college;
    try {
      await Future.wait([
        if (telegram?.authorized == true && telegramCollection != null)
          telegramCollection!.refresh(),
        if (website?.status == SourceConnection.connected && website?.working == false)
          website!.refresh().then<void>((_) {}),
      ]);
    } catch (_) {
      collectionInterrupted = true;
    } finally {
      collectingSources = false;
      await reload();
    }
    await syncNow();
  }

  Future<void> retryProcessing() async {
    if (syncing || collectingSources) return;
    for (final job in jobs.where((job) => job.state == OutboxState.failed)) {
      await sync.retry(job);
    }
    await Future.wait([syncNow(), resumeTelegram()]);
  }

  Future<void> resumeTelegram() async {
    final detection = telegramDetection;
    if (detection == null || !detection.sourceTransferPermitted ||
        !await detection.modelEnabled()) {
      return;
    }
    final accounts = [telegramCollection?.accountId, TelegramDetection.importAccount];
    for (final account in accounts.whereType<int>()) {
      if (await detection.pendingModelCount(account) == 0) continue;
      if (await detection.refresh(account, timezone: settings.timezone,
          timetable: timetable, anchor: timetableAnchor)) {
        await reload();
      }
    }
  }

  StoredTask? taskById(int id) {
    for (final t in tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  /// Returns an error message, or null when the settings were saved.
  Future<String?> saveSettings(PcSettings value) async {
    try {
      await settingsStore.save(value);
    } catch (e) {
      return 'Could not save the settings: $e';
    }
    settings = value;
    connection = null;
    notifyListeners();
    return null;
  }

  Future<void> checkConnection() async {
    if (checkingConnection) return;
    checkingConnection = true;
    notifyListeners();
    try {
      final configured = backendSettings == null ? settings : await backendSettings!(settings);
      if (configured == null || !configured.isConfigured) {
        connection = ConnectionStatus(
          checkedAt: _now(),
          serverReachable: false,
          message: 'No active backend credential.',
        );
      } else {
        final api = apiFactory(configured);
        try {
          connection = await probeConnection(api, _now());
          if (connection?.tokenAccepted == false) invalidateBackend?.call();
        } finally {
          api.close();
        }
      }
    } finally {
      checkingConnection = false;
      notifyListeners();
    }
  }

  /// Milestone 1 data source: the bundled, re-dated test conversation.
  Future<void> runTestDataset() async {
    if (syncing) return;
    errorMessage = null;
    try {
      final data = SampleDataset.load(now: _now());
      await sync.enqueue(
        telegram: data.telegram,
        pages: data.pages,
        subjectHints: data.subjectHints,
      );
      await reload();
    } catch (e) {
      errorMessage = 'Could not prepare the test dataset: $e';
      notifyListeners();
      return;
    }
    await syncNow();
  }

  Future<void> syncNow() async {
    if (syncing) return;
    syncing = true;
    errorMessage = null;
    notifyListeners();
    try {
      await collectionService.resolvePending();
      await sync.enqueuePending();
      await reload();
      lastReport = await sync.syncPending(onStatus: (s) {
        syncStatus = s;
        notifyListeners();
      });
    } catch (e) {
      errorMessage = 'Sync stopped unexpectedly: $e';
    } finally {
      syncing = false;
      await reload();
    }
  }

  Future<void> setDone(StoredTask task, bool done) async {
    final id = task.id;
    if (id == null) return;
    await taskRepo.setCompleted(id, done ? _now() : null);
    await reload();
  }

  Future<void> setPersonalStatus(StoredTask task, TaskPersonalStatus status) async {
    final id = task.id;
    if (id == null) return;
    await taskRepo.setPersonalStatus(id, status);
    await reload();
  }
}
