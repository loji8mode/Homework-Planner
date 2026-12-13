import 'package:sqflite_common/sqlite_api.dart';

import 'sqlite_academic_store.dart';

/// The phone's SQLite database.
///
/// tasks              final normalized homework (the phone is the main data store)
/// task_sources       evidence of each task, with the phone's real identifiers
/// sync_jobs          the outbox: batches waiting for / being processed by the PC
/// kv                 small non-secret settings (secrets live in a SecretStore)
/// sources            monitored places (Telegram chats); enabled only by the user,
///                    with independent messages/links/files toggles
/// collected_items    Telegram messages, and the links/files found inside them,
///                    each with its own fetch/extraction and batching state
/// timetable_slots    the user's class schedule (weekday, time, subject, week recurrence)
class AppDatabase {
  AppDatabase._(this.db);

  final Database db;

  /// Version 1: tasks, their sources, the outbox and small settings.
  static const List<String> schemaV1 = [
    '''
CREATE TABLE tasks (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  server_task_id TEXT NOT NULL,
  subject TEXT,
  title TEXT NOT NULL,
  description TEXT,
  deadline TEXT,
  server_priority TEXT,
  server_status TEXT,
  confidence REAL NOT NULL,
  completed_at INTEGER,
  first_seen_at INTEGER NOT NULL,
  last_seen_at INTEGER NOT NULL
)''',
    'CREATE INDEX idx_tasks_deadline ON tasks(deadline)',
    '''
CREATE TABLE task_sources (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  task_id INTEGER NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
  source_key TEXT NOT NULL,
  source_type TEXT NOT NULL,
  chat_id TEXT,
  message_id TEXT,
  site_id TEXT,
  page_key TEXT,
  page_url TEXT,
  assignment_id TEXT,
  UNIQUE(task_id, source_key)
)''',
    'CREATE INDEX idx_task_sources_key ON task_sources(source_key)',
    '''
CREATE TABLE sync_jobs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  state TEXT NOT NULL,
  request_json TEXT NOT NULL,
  aliases_json TEXT NOT NULL,
  server_job_id TEXT,
  attempts INTEGER NOT NULL DEFAULT 0,
  last_error_code TEXT,
  last_error_message TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
)''',
    '''
CREATE TABLE kv (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
)''',
  ];

  /// Version 2: monitored sources and the messages collected from them.
  /// Superseded by version 3's collected_items; kept here only so the
  /// version-2 -> version-3 migration has something concrete to read from.
  static const List<String> schemaV2 = [
    '''
CREATE TABLE sources (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  type TEXT NOT NULL,
  external_id TEXT NOT NULL,
  display_name TEXT NOT NULL,
  kind TEXT,
  enabled INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  last_imported_at INTEGER,
  UNIQUE(type, external_id)
)''',
    '''
CREATE TABLE collected_messages (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  source_id INTEGER NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
  message_id TEXT NOT NULL,
  sender TEXT,
  text TEXT NOT NULL,
  sent_at INTEGER NOT NULL,
  reply_to TEXT,
  state TEXT NOT NULL DEFAULT 'pending',
  job_id INTEGER,
  UNIQUE(source_id, message_id)
)''',
    'CREATE INDEX idx_collected_state ON collected_messages(state, source_id)',
    'CREATE INDEX idx_collected_job ON collected_messages(job_id)',
  ];

  /// Version 3: per-chat content-type toggles, the generalized
  /// collected_items table (message/link/file, each independently
  /// resolvable), and traceability columns on task_sources so a task can be
  /// traced back to the Telegram message a fetched link or file came from.
  static const List<String> schemaV3Sources = [
    'ALTER TABLE sources ADD COLUMN collect_messages INTEGER NOT NULL DEFAULT 1',
    'ALTER TABLE sources ADD COLUMN collect_links INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE sources ADD COLUMN collect_files INTEGER NOT NULL DEFAULT 0',
  ];

  static const List<String> schemaV3CollectedItems = [
    '''
CREATE TABLE collected_items (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  source_id INTEGER NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
  message_id TEXT NOT NULL,
  item_index INTEGER NOT NULL,
  kind TEXT NOT NULL,
  sender TEXT,
  sent_at INTEGER NOT NULL,
  reply_to TEXT,
  url TEXT,
  filename TEXT,
  mime_type TEXT,
  caption TEXT,
  text TEXT,
  resolve_state TEXT NOT NULL DEFAULT 'resolved',
  resolved_at INTEGER,
  resolve_error TEXT,
  state TEXT NOT NULL DEFAULT 'pending',
  job_id INTEGER,
  UNIQUE(source_id, message_id, kind, item_index)
)''',
    'CREATE INDEX idx_items_batchable ON collected_items(state, resolve_state, source_id)',
    'CREATE INDEX idx_items_unresolved ON collected_items(resolve_state, source_id)',
    'CREATE INDEX idx_items_job ON collected_items(job_id)',
  ];

  static const List<String> schemaV3TaskSources = [
    'ALTER TABLE task_sources ADD COLUMN origin TEXT',
    'ALTER TABLE task_sources ADD COLUMN filename TEXT',
    'ALTER TABLE task_sources ADD COLUMN via_chat_id TEXT',
    'ALTER TABLE task_sources ADD COLUMN via_message_id TEXT',
  ];

  static List<String> get schemaV3 => [
        ...schemaV3Sources,
        ...schemaV3CollectedItems,
        ...schemaV3TaskSources,
      ];

  /// Copies version-2 collected_messages rows into collected_items as
  /// kind='message' item_index=0, then drops the old table. A separate step
  /// (not a plain CREATE statement) because it moves data, not just shape.
  static Future<void> _migrateCollectedMessagesToItems(dynamic db) async {
    await db.execute('''
      INSERT INTO collected_items
        (source_id, message_id, item_index, kind, sender, sent_at, reply_to,
         text, resolve_state, state, job_id)
      SELECT source_id, message_id, 0, 'message', sender, sent_at, reply_to,
             text, 'resolved', state, job_id
      FROM collected_messages
    ''');
    await db.execute('DROP TABLE collected_messages');
  }

  /// Version 4: the user's class timetable.
  static const List<String> schemaV4 = [
    '''
CREATE TABLE timetable_slots (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  weekday INTEGER NOT NULL,
  start_minutes INTEGER NOT NULL,
  subject TEXT NOT NULL
)''',
    'CREATE INDEX idx_timetable_weekday ON timetable_slots(weekday, start_minutes)',
  ];

  /// Version 5: whether a task's deadline came from the PC or was filled in
  /// deterministically from the timetable.
  static const List<String> schemaV5 = [
    'ALTER TABLE tasks ADD COLUMN deadline_source TEXT',
  ];

  // Some desktop databases already report v6 with an independent
  // task_attachments table. Leave that table and its rows in place.
  static const List<String> schemaV7 = [
    'ALTER TABLE collected_items ADD COLUMN storage_key TEXT',
    'ALTER TABLE collected_items ADD COLUMN attachment_context TEXT',
    'ALTER TABLE task_sources ADD COLUMN attachment_id INTEGER '
        'REFERENCES collected_items(id) ON DELETE SET NULL',
  ];

  static const List<String> schemaV8 = [
    "ALTER TABLE timetable_slots ADD COLUMN weeks TEXT NOT NULL DEFAULT 'every' "
        "CHECK (weeks IN ('every', 'odd', 'even'))",
  ];

  static const List<String> schemaV9 = [
    '''CREATE TABLE college_monitors (
      target TEXT PRIMARY KEY,
      label TEXT NOT NULL,
      enabled INTEGER NOT NULL DEFAULT 1,
      last_checked_at INTEGER,
      error TEXT
    )''',
    '''CREATE TABLE college_pages (
      page_key TEXT PRIMARY KEY,
      url TEXT NOT NULL,
      title TEXT NOT NULL,
      subject TEXT,
      description TEXT NOT NULL,
      assignment_id TEXT,
      deadline TEXT,
      resources_json TEXT NOT NULL,
      fingerprint TEXT NOT NULL
    )''',
    '''CREATE TABLE college_page_monitors (
      page_key TEXT NOT NULL REFERENCES college_pages(page_key) ON DELETE CASCADE,
      target TEXT NOT NULL REFERENCES college_monitors(target) ON DELETE CASCADE,
      PRIMARY KEY(page_key, target)
    )''',
  ];

  static const List<String> schemaV10 = [
    '''CREATE TABLE telegram_chat_sync (
      source_id INTEGER PRIMARY KEY REFERENCES sources(id) ON DELETE CASCADE,
      account_id INTEGER NOT NULL,
      chat_id INTEGER NOT NULL,
      newest_id INTEGER NOT NULL DEFAULT 0,
      scan_head INTEGER NOT NULL DEFAULT 0,
      scan_from INTEGER NOT NULL DEFAULT 0,
      last_synced INTEGER,
      error TEXT,
      UNIQUE(account_id, chat_id)
    )''',
    '''CREATE TABLE telegram_inbox (
      source_id INTEGER NOT NULL REFERENCES telegram_chat_sync(source_id) ON DELETE CASCADE,
      message_id INTEGER NOT NULL,
      sent_at INTEGER NOT NULL,
      edited_at INTEGER NOT NULL DEFAULT 0,
      body TEXT NOT NULL,
      reply_to INTEGER,
      reply_context TEXT,
      asset_key TEXT,
      attachment_id INTEGER REFERENCES collected_items(id) ON DELETE SET NULL,
      PRIMARY KEY(source_id, message_id)
    )''',
    'CREATE INDEX idx_telegram_inbox_recent ON telegram_inbox(sent_at DESC)',
    '''CREATE TABLE telegram_changes (
      source_id INTEGER NOT NULL REFERENCES telegram_chat_sync(source_id) ON DELETE CASCADE,
      message_id INTEGER NOT NULL,
      revision INTEGER NOT NULL DEFAULT 1,
      deleted INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY(source_id, message_id)
    )''',
  ];

  static const List<String> schemaV11 = [
    'ALTER TABLE college_pages ADD COLUMN deadline_time TEXT',
    '''CREATE TABLE college_detection (
      page_key TEXT PRIMARY KEY REFERENCES college_pages(page_key) ON DELETE CASCADE,
      fingerprint TEXT NOT NULL,
      payload TEXT NOT NULL,
      state TEXT NOT NULL,
      task_id INTEGER REFERENCES tasks(id) ON DELETE SET NULL
    )''',
    '''CREATE TABLE telegram_detection_sources (
      source_id INTEGER PRIMARY KEY REFERENCES telegram_chat_sync(source_id) ON DELETE CASCADE,
      subject TEXT
    )''',
    '''CREATE TABLE telegram_detection_queue (
      source_id INTEGER NOT NULL REFERENCES telegram_chat_sync(source_id) ON DELETE CASCADE,
      message_id INTEGER NOT NULL,
      PRIMARY KEY(source_id, message_id)
    )''',
    '''CREATE TABLE telegram_detection_candidates (
      source_id INTEGER NOT NULL REFERENCES telegram_chat_sync(source_id) ON DELETE CASCADE,
      root_id INTEGER NOT NULL,
      variant TEXT NOT NULL,
      payload TEXT NOT NULL,
      state TEXT NOT NULL,
      task_id INTEGER REFERENCES tasks(id) ON DELETE SET NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY(source_id, root_id, variant)
    )''',
    '''CREATE TABLE telegram_detection_evidence (
      source_id INTEGER NOT NULL,
      message_id INTEGER NOT NULL,
      root_id INTEGER NOT NULL,
      variant TEXT NOT NULL,
      PRIMARY KEY(source_id, message_id, root_id, variant),
      FOREIGN KEY(source_id, root_id, variant)
        REFERENCES telegram_detection_candidates(source_id, root_id, variant) ON DELETE CASCADE
    )''',
    'CREATE INDEX idx_tg_inbox_time ON telegram_inbox(source_id, sent_at)',
    'CREATE INDEX idx_tg_inbox_reply ON telegram_inbox(source_id, reply_to)',
    'CREATE INDEX idx_tg_detection_root ON telegram_detection_evidence(source_id, root_id)',
    '''CREATE TRIGGER tg_detection_insert AFTER INSERT ON telegram_inbox
    WHEN EXISTS(SELECT 1 FROM telegram_detection_sources WHERE source_id = new.source_id) BEGIN
      INSERT OR IGNORE INTO telegram_detection_queue VALUES (new.source_id, new.message_id);
    END''',
    '''CREATE TRIGGER tg_detection_update AFTER UPDATE ON telegram_inbox
    WHEN EXISTS(SELECT 1 FROM telegram_detection_sources WHERE source_id = new.source_id) BEGIN
      INSERT OR IGNORE INTO telegram_detection_queue VALUES (new.source_id, new.message_id);
    END''',
    '''CREATE TRIGGER tg_detection_delete AFTER DELETE ON telegram_inbox
    WHEN EXISTS(SELECT 1 FROM telegram_detection_sources d JOIN telegram_chat_sync c USING(source_id)
                WHERE d.source_id = old.source_id) BEGIN
      INSERT OR IGNORE INTO telegram_detection_queue VALUES (old.source_id, old.message_id);
    END''',
    '''CREATE TRIGGER tg_detection_file AFTER UPDATE OF storage_key ON collected_items
    WHEN new.storage_key IS NOT NULL AND new.storage_key IS NOT old.storage_key
    BEGIN
      INSERT OR IGNORE INTO telegram_detection_queue
      SELECT i.source_id, i.message_id FROM telegram_inbox i
      JOIN telegram_detection_sources d ON d.source_id = i.source_id
      WHERE i.source_id = new.source_id AND i.attachment_id = new.id;
    END''',
  ];

  static const List<String> schemaV12 = [
    "ALTER TABLE tasks ADD COLUMN personal_status TEXT NOT NULL DEFAULT 'unknown'",
    "ALTER TABLE tasks ADD COLUMN record_type TEXT NOT NULL DEFAULT 'assignment'",
    // A manual entry is an explicit assignment created in the planner.
    "UPDATE tasks SET personal_status = 'needsPreparation' WHERE server_task_id LIKE 'manual:%'",
    // The reviewed semester import used the course/card key, a distinct website
    // namespace, and explicit title or description markers for these categories.
    // Regular PC and Telegram extraction have different IDs and source keys.
    '''
UPDATE tasks
SET record_type = CASE
      WHEN server_task_id LIKE '%-control' AND description LIKE 'За графіком · %'
      THEN 'academicEvent' ELSE record_type END,
    personal_status = CASE
      WHEN title LIKE 'Здати · %' THEN 'readyToSubmit'
      WHEN title LIKE 'Звірити · %' THEN 'unknown'
      WHEN server_task_id LIKE '%-control' THEN 'unknown'
      ELSE 'needsPreparation' END
WHERE server_task_id GLOB '[0-9][0-9][0-9][0-9]-*'
  AND EXISTS (
    SELECT 1 FROM task_sources s
    WHERE s.task_id = tasks.id AND s.site_id = 'tfklntu'
      AND s.page_url GLOB 'https://college.example.com/*'
  )
''',
  ];

  static const _scheduleIntentColumn = 'ALTER TABLE tasks ADD COLUMN schedule_intent TEXT';
  static const int currentVersion = 14;

  /// Opens (creating if necessary) the database at [path]. Tests pass
  /// [inMemoryDatabasePath] and the sqflite_common_ffi factory.
  static Future<AppDatabase> open({
    required DatabaseFactory factory,
    required String path,
  }) async {
    final db = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: currentVersion,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: (db, version) async {
          // A fresh install goes straight to the current shape - see
          // this file's onUpgrade comment for why a fresh install does not create
          // the version-2 sources/collected_messages tables.
          for (final statement in schemaV1) {
            await db.execute(statement);
          }
          await db.execute('''
CREATE TABLE sources (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  type TEXT NOT NULL,
  external_id TEXT NOT NULL,
  display_name TEXT NOT NULL,
  kind TEXT,
  enabled INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  last_imported_at INTEGER,
  collect_messages INTEGER NOT NULL DEFAULT 1,
  collect_links INTEGER NOT NULL DEFAULT 0,
  collect_files INTEGER NOT NULL DEFAULT 0,
  UNIQUE(type, external_id)
)''');
          for (final statement in [
            ...schemaV3CollectedItems,
            ...schemaV3TaskSources,
            ...schemaV4,
            ...schemaV5,
            ...schemaV7,
            ...schemaV8,
            ...schemaV9,
            ...schemaV10,
            ...schemaV11,
            ...schemaV12,
            ...SqliteAcademicStore.schema,
            _scheduleIntentColumn,
          ]) {
            await db.execute(statement);
          }
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          // Keep existing records and apply each migration in order.
          if (oldVersion < 2) {
            for (final statement in schemaV2) {
              await db.execute(statement);
            }
          }
          if (oldVersion < 3) {
            for (final statement in schemaV3Sources) {
              await db.execute(statement);
            }
            for (final statement in schemaV3CollectedItems) {
              await db.execute(statement);
            }
            await _migrateCollectedMessagesToItems(db);
            for (final statement in schemaV3TaskSources) {
              await db.execute(statement);
            }
          }
          if (oldVersion < 4) {
            for (final statement in schemaV4) {
              await db.execute(statement);
            }
          }
          if (oldVersion < 5) {
            for (final statement in schemaV5) {
              await db.execute(statement);
            }
          }
          if (oldVersion < 7) {
            for (final statement in schemaV7) {
              await db.execute(statement);
            }
          }
          if (oldVersion < 8) {
            for (final statement in schemaV8) {
              await db.execute(statement);
            }
          }
          if (oldVersion < 9) {
            for (final statement in schemaV9) {
              await db.execute(statement);
            }
          }
          if (oldVersion < 10) {
            for (final statement in schemaV10) {
              await db.execute(statement);
            }
          }
          if (oldVersion < 11) {
            for (final statement in schemaV11) {
              await db.execute(statement);
            }
          }
          if (oldVersion < 12) {
            for (final statement in schemaV12) {
              await db.execute(statement);
            }
          }
          if (oldVersion < 13) {
            for (final statement in SqliteAcademicStore.schema) {
              await db.execute(statement);
            }
            await SqliteAcademicStore.seedLegacy(db);
          }
          if (oldVersion < 14) await db.execute(_scheduleIntentColumn);
        },
      ),
    );
    return AppDatabase._(db);
  }

  Future<void> close() => db.close();
}
