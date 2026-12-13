import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common/sqlite_api.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../data/local/sqlite_academic_store.dart';
import '../data/local/app_database.dart';
import '../data/local/attachment_store.dart';
import '../data/local/sqlite_collected_repository.dart';
import '../data/local/sqlite_outbox_repository.dart';
import '../data/local/sqlite_settings_store.dart';
import '../data/local/sqlite_source_repository.dart';
import '../data/local/sqlite_task_repository.dart';
import '../data/local/sqlite_timetable_repository.dart';
import '../data/remote/pc_api.dart';
import '../data/remote/pc_api_client.dart';
import '../domain/pc_settings.dart';
import '../domain/repositories.dart';
import '../domain/timetable.dart';
import '../diagnostics/diag.dart';
import '../diagnostics/diag_event.dart';
import '../diagnostics/diag_sinks.dart';
import '../diagnostics/instrumented.dart';
import '../diagnostics/payload_dumper.dart';
import '../diagnostics/redaction.dart';
import '../services/collection_service.dart';
import '../services/sync_service.dart';
import '../services/college_detection.dart';
import '../services/telegram_import_service.dart';

/// Process exit codes (documented in README_DIAGNOSTICS.md).
abstract final class ExitCode {
  /// Everything the command did succeeded.
  static const ok = 0;

  /// The command ran but found/reported a problem (failed items, failed sync,
  /// persistence mismatch, ...).
  static const problems = 1;

  /// Bad command line (unknown option, missing argument, invalid value).
  static const usage = 2;

  /// Environment / input problem (database not found, export folder missing,
  /// not configured).
  static const environment = 3;

  /// The PC server was unreachable, rejected the token, or timed out.
  static const pcServer = 4;

  /// Unexpected internal error (a bug); the log has the stack trace.
  static const internal = 70;
}

/// A failure with a message for the user, an exit code and a stable error code.
class CliError implements Exception {
  CliError(this.message, {this.exitCode = ExitCode.problems, this.code});
  final String message;
  final int exitCode;
  final String? code;
  @override
  String toString() => message;
}

/// Global options shared by every command.
class CliGlobal {
  const CliGlobal({
    this.dbPath,
    this.json = false,
    this.quiet = false,
    this.verbosity = 0,
    this.trace = false,
    this.logDir,
    this.logFile,
    this.capturePayloads = false,
    this.fixedNow,
    this.allowCreate = false,
  });

  final String? dbPath;
  final bool json;
  final bool quiet;
  final int verbosity;
  final bool trace;
  final String? logDir;
  final String? logFile;
  final bool capturePayloads;
  final DateTime? fixedNow;
  final bool allowCreate;
}

/// Merges an optional `HOMEWORK_PLANNER_TOKEN` environment token over the stored
/// one (never printed) and registers whichever token is used as a secret, so the
/// redactor masks it everywhere.
class _TokenAwareSettings implements SettingsStore {
  _TokenAwareSettings(this._inner, this._env);

  final SettingsStore _inner;
  final Map<String, String> _env;

  @override
  Future<PcSettings> load() async {
    var s = await _inner.load();
    final fromEnv = _env['HOMEWORK_PLANNER_TOKEN'];
    if (s.token.trim().isEmpty && fromEnv != null && fromEnv.trim().isNotEmpty) {
      s = s.copyWith(token: fromEnv.trim());
    }
    Redactor.registerSecret(s.token);
    return s;
  }

  @override
  Future<void> save(PcSettings settings) => _inner.save(settings);
}

/// The CLI's view of the application: the SAME database, repositories and
/// services as the GUI (see `lib/main.dart`), built here with instrumented
/// collaborators. No business logic lives in the CLI.
class CliContext {
  CliContext._({
    required this.db,
    required this.dbPath,
    required this.readOnly,
    required this.diag,
    required this.now,
    required this.locations,
    required this.projectRoot,
    required this.factory,
    required this.env,
    required this.dumper,
    required this.settingsStore,
    required this.rawSettingsStore,
    required this.tasks,
    required this.sources,
    required this.collected,
    required this.outbox,
    required this.timetable,
    required PcApi Function(PcSettings)? apiOverride,
    this.sandboxDir,
    this.ownsDatabase = true,
  }) : _apiOverride = apiOverride;

  final Database db;
  final String dbPath;
  final bool readOnly;
  final Diag diag;
  final DateTime Function() now;
  final LogLocations locations;
  final String projectRoot;
  final DatabaseFactory factory;
  final Map<String, String> env;
  final PayloadDumper dumper;
  /// Settings as the services see them (a `HOMEWORK_PLANNER_TOKEN` env token fills in an
  /// empty stored token).
  final SettingsStore settingsStore;

  /// The stored settings only. `settings set` must use this one, so an env token is
  /// never copied into the database.
  final SettingsStore rawSettingsStore;
  final TaskRepository tasks;
  final SourceRepository sources;
  final CollectedRepository collected;
  final OutboxRepository outbox;
  final TimetableRepository timetable;
  final PcApi Function(PcSettings)? _apiOverride;

  /// False when the caller owns the database handle (tests reuse one database
  /// across several CLI invocations); [close] then leaves it open.
  final bool ownsDatabase;

  /// Set when this context runs on a throw-away copy of the database (dry-run).
  final Directory? sandboxDir;
  bool get isSandbox => sandboxDir != null;

  /// Builds a context around an already-open [db] (also used by tests).
  factory CliContext.fromDatabase({
    required Database db,
    required String dbPath,
    required bool readOnly,
    required Diag diag,
    required LogLocations locations,
    required DatabaseFactory factory,
    DateTime Function()? now,
    String? projectRoot,
    Map<String, String>? env,
    bool capturePayloads = false,
    SecretStore? secrets,
    PcApi Function(PcSettings)? apiOverride,
    Directory? sandboxDir,
    bool ownsDatabase = true,
  }) {
    final environment = env ?? Platform.environment;
    final raw = SqliteSettingsStore(db, secrets ?? PlaintextKvSecretStore(db));
    final settings = _TokenAwareSettings(raw, environment);
    return CliContext._(
      db: db,
      dbPath: dbPath,
      readOnly: readOnly,
      diag: diag,
      now: now ?? DateTime.now,
      locations: locations,
      projectRoot: projectRoot ?? Directory.current.path,
      factory: factory,
      env: environment,
      dumper: PayloadDumper(
        enabled: capturePayloads,
        dir: locations.payloadDirFor(diag.runId),
        diag: diag,
      ),
      settingsStore: settings,
      rawSettingsStore: raw,
      tasks: LoggedTaskRepository(SqliteTaskRepository(db), diag),
      sources: LoggedSourceRepository(SqliteSourceRepository(db), diag),
      collected: LoggedCollectedRepository(SqliteCollectedRepository(db), diag, verifyDb: db),
      outbox: LoggedOutboxRepository(SqliteOutboxRepository(db), diag),
      timetable: SqliteTimetableRepository(db),
      apiOverride: apiOverride,
      sandboxDir: sandboxDir,
      ownsDatabase: ownsDatabase,
    );
  }

  /// Where the GUI keeps its database when run from the project root:
  /// `<cwd>/.dart_tool/sqflite_common_ffi/databases/homework_planner.db`. This is
  /// the same call `openAppDatabase()` makes, so both resolve the same file.
  static Future<String> defaultDbPath() async {
    sqfliteFfiInit();
    final dir = await databaseFactoryFfi.getDatabasesPath();
    return p.absolute(p.join(dir, 'homework_planner.db'));
  }

  /// Opens the application database.
  ///
  /// * read-only (`write == false`): no migration, no writes - safe while the GUI
  ///   is running;
  /// * writable: opens through `AppDatabase.open`, i.e. applies migrations exactly
  ///   as the GUI would.
  ///
  /// The file must already exist (unless `--allow-create`): a CLI that quietly
  /// created a second, empty database would make its results disagree with the GUI.
  static Future<CliContext> open(
    CliGlobal g,
    Diag diag,
    LogLocations locations, {
    required bool write,
    Map<String, String>? env,
    PcApi Function(PcSettings)? apiOverride,
  }) async {
    sqfliteFfiInit();
    final factory = databaseFactoryFfi;
    final path = g.dbPath != null ? p.absolute(g.dbPath!) : await defaultDbPath();
    if (!File(path).existsSync() && !g.allowCreate) {
      throw CliError(
        'The database was not found at:\n  $path\n'
        'The GUI keeps it under .dart_tool/ of the directory it was started from, so run this '
        'command from the project root (cd ~/homework_planner/homework_planner), or pass '
        '--db <path>. Use --allow-create only if you really want a NEW empty database.',
        exitCode: ExitCode.environment,
        code: DiagCode.dbNotFound,
      );
    }
    final timer = diag.start(DiagStage.dbOpen, 'open',
        message: 'opening database (${write ? 'read-write' : 'read-only'})');
    try {
      final Database db;
      if (write) {
        db = (await AppDatabase.open(factory: factory, path: path)).db;
      } else {
        db = await factory.openDatabase(path, options: OpenDatabaseOptions(readOnly: true));
      }
      final version = (await db.rawQuery('PRAGMA user_version')).first.values.first as int? ?? 0;
      final size = File(path).existsSync() ? File(path).lengthSync() : 0;
      final mismatch = version != AppDatabase.currentVersion;
      if (mismatch) {
        diag.warn(DiagStage.dbOpen, 'schema_version',
            'schema version is $version, this build expects ${AppDatabase.currentVersion}',
            errorCode: DiagCode.dbSchemaMismatch,
            data: {'found': version, 'expected': AppDatabase.currentVersion});
      }
      timer.ok('database opened', data: {
        'path': path,
        'bytes': size,
        'schema_version': version,
        'expected_schema_version': AppDatabase.currentVersion,
        'mode': write ? 'read-write' : 'read-only',
      });
      return CliContext.fromDatabase(
        db: db,
        dbPath: path,
        readOnly: !write,
        diag: diag,
        locations: locations,
        factory: factory,
        now: g.fixedNow == null ? null : (() => g.fixedNow!),
        env: env,
        capturePayloads: g.capturePayloads,
        apiOverride: apiOverride,
      );
    } on CliError {
      rethrow;
    } catch (e, st) {
      timer.fail(DiagCode.sqliteWriteFailed, 'could not open the database', error: e, stack: st);
      throw CliError('Could not open the database at $path: $e',
          exitCode: ExitCode.environment, code: DiagCode.sqliteWriteFailed);
    }
  }

  /// A throw-away, writable copy of this database (consistent snapshot via
  /// `VACUUM INTO`). Dry-runs execute the REAL services against the copy, so the
  /// preview is exact and the original is never touched.
  Future<CliContext> sandbox() async {
    final dir = await Directory.systemTemp.createTemp('hp-sandbox-');
    final file = p.join(dir.path, 'sandbox.db');
    await db.execute('VACUUM INTO ?', [file]);
    final app = await AppDatabase.open(factory: factory, path: file);
    diag.info(DiagStage.dbOpen, 'sandbox', 'dry-run sandbox created (the real database is untouched)',
        data: {'sandbox_path': file});
    return CliContext.fromDatabase(
      db: app.db,
      dbPath: file,
      readOnly: false,
      diag: diag,
      locations: locations,
      factory: factory,
      now: now,
      projectRoot: projectRoot,
      env: env,
      capturePayloads: false,
      apiOverride: _apiOverride,
      sandboxDir: dir,
    );
  }

  Future<void> close() async {
    if (ownsDatabase) await db.close();
    final d = sandboxDir;
    if (d != null && d.existsSync()) d.deleteSync(recursive: true);
  }

  // ------------------------------------------------------------- services

  Future<PcSettings> loadSettings() => settingsStore.load();

  PcApi apiFor(PcSettings s) {
    final inner = _apiOverride?.call(s) ?? PcApiClient(baseUrl: s.baseUri, token: s.token);
    final host = Uri.tryParse(s.baseUrl.trim());
    return LoggedPcApi(
      inner,
      diag,
      dumper: dumper,
      host: host == null ? null : '${host.host}${host.hasPort ? ':${host.port}' : ''}',
    );
  }

  SyncService buildSync({SyncPolicy? policy}) => SyncService(
        settings: settingsStore,
        outbox: outbox,
        tasks: tasks,
        apiFactory: apiFor,
        collected: collected,
        sourceRepo: sources,
        timetable: timetable,
        academic: _apiOverride == null ? SqliteAcademicStore(db) : null,
        collegeDetection: CollegeDetection(db, academic: _apiOverride == null ? SqliteAcademicStore(db) : null),
        merger: LoggedTaskMerger(diag),
        validator: LoggedResultValidator(diag),
        policy: policy ?? const SyncPolicy(),
        allowSyntheticTelegram: _apiOverride != null,
        now: now,
        sleep: (d) async {
          diag.debug(DiagStage.jobPoll, 'wait', 'waiting ${d.inMilliseconds} ms before the next poll',
              data: {'delay_ms': d.inMilliseconds});
          await Future<void>.delayed(d);
        },
      );

  TelegramImportService buildImporter() =>
      TelegramImportService(sources: sources, collected: collected, now: now,
          attachmentStore: AttachmentStore.forDatabase(dbPath));

  /// The caller must call [LoggedLinkFetcher.close] when done (the service does
  /// not close a fetcher it was given).
  (CollectionService, LoggedLinkFetcher) buildCollector() {
    final fetcher = LoggedLinkFetcher(diag);
    return (CollectionService(collected: collected, linkFetcher: fetcher, now: now,
      websiteSources: _apiOverride == null ? sources : null), fetcher);
  }
}
