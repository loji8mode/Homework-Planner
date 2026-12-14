import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import 'data/local/app_database.dart';
import 'data/local/attachment_store.dart';
import 'data/local/database_bootstrap.dart';
import 'data/local/secure_secret_store.dart';
import 'data/local/sqlite_app_language_store.dart';
import 'data/local/sqlite_academic_store.dart';
import 'data/local/sqlite_collected_repository.dart';
import 'data/local/sqlite_college_repository.dart';
import 'data/local/sqlite_outbox_repository.dart';
import 'data/local/sqlite_settings_store.dart';
import 'data/local/sqlite_source_repository.dart';
import 'data/local/sqlite_task_repository.dart';
import 'data/local/sqlite_telegram_inbox.dart';
import 'data/local/sqlite_timetable_repository.dart';
import 'data/local/telegram_evaluation_store.dart';
import 'data/remote/backend_installation.dart';
import 'data/remote/api_exception.dart';
import 'data/remote/pc_api.dart';
import 'data/remote/pc_api_client.dart';
import 'data/sources/college_transport.dart';
import 'data/sources/telegram_client.dart';
import 'domain/pc_settings.dart';
import 'domain/server_limits.dart';
import 'domain/repositories.dart';
import 'presentation/app.dart';
import 'presentation/app_controller.dart';
import 'services/collection_service.dart';
import 'services/college_service.dart';
import 'services/college_detection.dart';
import 'services/sync_service.dart';
import 'services/telegram_account.dart';
import 'services/telegram_collection.dart';
import 'services/telegram_detection.dart';
import 'services/telegram_model.dart';
import 'services/telegram_evaluation.dart';
import 'services/telegram_import_service.dart';

/// Development switch for machines without a keyring service (e.g. a desktop
/// Linux without gnome-keyring/kwallet):
///   flutter run -d linux --dart-define=DEV_PLAINTEXT_SECRETS=true
const bool _devPlaintextSecrets = bool.fromEnvironment('DEV_PLAINTEXT_SECRETS');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final AppDatabase database = await openAppDatabase();
  final SecretStore secrets = _devPlaintextSecrets && !Platform.isAndroid
      ? PlaintextKvSecretStore(database.db)
      : SecureStorageSecretStore();

  final settings = SqliteSettingsStore(database.db, secrets);
  final backend = BackendInstallation(secrets);
  final tasks = SqliteTaskRepository(database.db);
  final outbox = SqliteOutboxRepository(database.db);
  final sources = SqliteSourceRepository(database.db);
  final collected = SqliteCollectedRepository(database.db);
  final timetable = SqliteTimetableRepository(database.db);
  final academic = SqliteAcademicStore(database.db);
  final collegeDetection = CollegeDetection(database.db, academic: academic, requireAiConsent: true);

  PcApi apiFactory(PcSettings s) =>
      PcApiClient(baseUrl: s.baseUri, token: s.token, authenticatedHealth: true);

  final sync = SyncService(
    settings: settings,
    outbox: outbox,
    tasks: tasks,
    apiFactory: apiFactory,
    connectionSettings: backend.forWebsiteJobs,
    maxWebsitePagesPerBatch: ServerLimits.publicMaxPagesPerRequest,
    collected: collected,
    sourceRepo: sources,
    timetable: timetable,
    collegeDetection: collegeDetection,
    academic: academic,
    academicRecognition: const bool.fromEnvironment('HP_ACADEMIC_RECOGNITION',defaultValue:true),
  );
  final importer = TelegramImportService(sources: sources, collected: collected,
      attachmentStore: AttachmentStore.forDatabase(database.db.path));
  final collectionService = CollectionService(collected: collected, websiteSources: sources);
  final inbox = SqliteTelegramInbox(database.db, sources);
  final telegramStorage = AndroidTelegramStorage();
  final telegram = Platform.isAndroid
      ? TelegramAccount(
          storage: telegramStorage,
          clientFactory: TdLibClient.new,
          authTrace: const bool.fromEnvironment('HOMEWORK_PLANNER_AUTH_DIAGNOSTICS')
              ? (trace) => debugPrint('HP_TELEGRAM_AUTH $trace')
              : null,
        )
      : null;
  late final AppController controller;
  late final TelegramCollection? telegramCollection;
  final detection = telegram == null ? null : TelegramDetection(
    database.db,
    academic: academic,
    // Live content stays local until there is a verified, chat-specific
    // permission mechanism. The disposable fixture injects synthetic content.
    sourceTransferPermitted: internalBackendTransition &&
        const bool.fromEnvironment('HOMEWORK_PLANNER_TELEGRAM_TRANSFER'),
    accountActive: (account) => account == TelegramDetection.importAccount ||
        telegramCollection?.accountId == account,
    model: TelegramModel((evidence) async {
      if (!internalBackendTransition || !BackendInstallation.trustedTransition(controller.settings)) {
        throw StateError('Telegram processing requires the authorized private connection.');
      }
      final configured = await backend.credentials(controller.settings);
      if (configured == null) throw StateError('The processing service is unavailable.');
      final api = PcApiClient(baseUrl: configured.baseUri, token: configured.token);
      try {
        return await api.extractTelegram(evidence, asynchronous: true);
      } on ApiException catch (error) {
        if (error.kind == ApiFailureKind.unauthorized) backend.invalidateAccess();
        rethrow;
      } finally {
        api.close();
      }
    }, academicProtocol: const bool.fromEnvironment('HP_ACADEMIC_RECOGNITION',defaultValue:true)),
  );
  telegramCollection = telegram == null ? null : TelegramCollection(
    account: telegram, inbox: inbox, attachments: importer.attachmentStore,
    onCollected: (id) async {
      // Collection finishes as soon as the local inbox is updated.
      unawaited(() async {
        if (await detection!.refresh(id, timezone: controller.settings.timezone,
            timetable: controller.timetable, anchor: controller.timetableAnchor)) {
          await controller.reload();
        }
      }().catchError((Object _) {}));
    },
  );
  final evaluation = telegram == null || telegramCollection == null ? null :
      TelegramEvaluation(
        store: await TelegramEvaluationStore.open(databaseFactory,
          path.join(await telegramStorage.evaluationDirectory(), TelegramEvaluationStore.filename)),
        history: (chat, cursor, limit) => telegram.requestWhenReady('getChatHistory', {
          'chat_id': chat, 'from_message_id': cursor, 'offset': 0, 'limit': limit, 'only_local': false,
        }),
        enabledChats: (account) async => {
          for (final monitor in await inbox.monitors(account))
            if (monitor.enabled && telegram.chatListed(monitor.chatId) != false)
              monitor.chatId: monitor.sourceId,
        },
        activeAccount: () => telegram.state == TelegramAuth.ready ? telegramCollection?.accountId : null,
        holdLiveCollection: telegramCollection.holdForEvaluation,
        protectReview: telegramStorage.protectEvaluation,
      );

  controller = AppController(
    languageStore: SqliteAppLanguageStore(database.db),
    preferences: SqliteAppLanguageStore(database.db),
    backendSettings: backend.credentials,
    backendInstallation: backend,
    invalidateBackend: backend.invalidateAccess,
    databasePath: database.db.path,
    academicStore: academic,
    settingsStore: settings,
    taskRepo: tasks,
    outboxRepo: outbox,
    sync: sync,
    apiFactory: apiFactory,
    sourceRepo: sources,
    collectedRepo: collected,
    importService: importer,
    timetableRepo: timetable,
    collectionService: collectionService,
    telegram: telegram,
    telegramInbox: inbox,
    telegramCollection: telegramCollection,
    telegramDetection: detection,
    telegramEvaluation: evaluation,
    college: Platform.isAndroid ? CollegeService(
      repository: SqliteCollegeRepository(database.db), sources: sources,
      transport: AndroidCollegeTransport(), attachments: importer.attachmentStore,
      detection: collegeDetection,
    ) : null,
  );
  await controller.init();

  runApp(HomeworkApp(controller: controller));
  unawaited(controller.checkConnection());
  if (telegram != null) unawaited(telegram.connect());
}
