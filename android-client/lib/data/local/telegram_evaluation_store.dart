import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../../domain/telegram_evaluation.dart';

class TelegramEvaluationStore {
  TelegramEvaluationStore(this._db);

  final Database _db;
  static const filename = 'telegram_evaluation.db';
  static const algorithm = 'stage6-quality-2';

  static Future<TelegramEvaluationStore> open(
    DatabaseFactory factory,
    String path,
  ) async {
    final db = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        await db.rawQuery('PRAGMA secure_delete = ON');
        },
        onCreate: (db, _) async {
          for (final statement in _schema) {
            await db.execute(statement);
          }
        },
      ),
    );
    return TelegramEvaluationStore(db);
  }

  static const _schema = [
    '''CREATE TABLE evaluation_runs (
      id INTEGER PRIMARY KEY, account INTEGER NOT NULL, algorithm TEXT NOT NULL,
      start INTEGER NOT NULL, cutoff INTEGER NOT NULL, settings TEXT NOT NULL,
      replay INTEGER NOT NULL DEFAULT 0,
      finished INTEGER, state TEXT NOT NULL DEFAULT 'paused', retry_at INTEGER,
      elapsed_ms INTEGER NOT NULL DEFAULT 0
    )''',
    '''CREATE TABLE evaluation_chats (
      run INTEGER NOT NULL REFERENCES evaluation_runs(id) ON DELETE CASCADE,
      chat INTEGER NOT NULL, source INTEGER NOT NULL, ordinal INTEGER NOT NULL,
      cursor INTEGER NOT NULL DEFAULT 0, pages INTEGER NOT NULL DEFAULT 0,
      scanned INTEGER NOT NULL DEFAULT 0, stored_bytes INTEGER NOT NULL DEFAULT 0,
      oldest INTEGER, newest INTEGER, coverage TEXT NOT NULL DEFAULT 'collecting',
      frozen INTEGER NOT NULL DEFAULT 0, replay_us INTEGER, peak_rss INTEGER,
      PRIMARY KEY(run, chat)
    )''',
    '''CREATE TABLE evaluation_snapshots (
      id INTEGER PRIMARY KEY, account INTEGER NOT NULL, chat INTEGER NOT NULL,
      message INTEGER NOT NULL, digest TEXT NOT NULL, payload TEXT NOT NULL,
      UNIQUE(account, chat, message, digest)
    )''',
    '''CREATE TABLE evaluation_messages (
      run INTEGER NOT NULL, chat INTEGER NOT NULL, message INTEGER NOT NULL,
      snapshot INTEGER NOT NULL REFERENCES evaluation_snapshots(id),
      PRIMARY KEY(run, chat, message),
      FOREIGN KEY(run, chat) REFERENCES evaluation_chats(run, chat) ON DELETE CASCADE
    )''',
    'CREATE INDEX eval_snapshot_references ON evaluation_messages(snapshot)',
    '''CREATE TABLE evaluation_examples (
      id INTEGER PRIMARY KEY, run INTEGER NOT NULL, chat INTEGER NOT NULL,
      root INTEGER NOT NULL, variant TEXT NOT NULL, kind TEXT NOT NULL, week INTEGER NOT NULL,
      sampled INTEGER NOT NULL, payload TEXT NOT NULL, confidence TEXT, is_update INTEGER NOT NULL,
      decision TEXT, errors INTEGER, missed INTEGER,
      UNIQUE(run, chat, root, variant, kind),
      FOREIGN KEY(run, chat) REFERENCES evaluation_chats(run, chat) ON DELETE CASCADE
    )''',
    'CREATE INDEX eval_examples_sample ON evaluation_examples(run, sampled, id)',
  ];

  Future<void> close() => _db.close();

  Future<int> copyFrozenHistory(int account, int baseline) => _db.transaction((
    txn,
  ) async {
    final rows = await txn.query(
      'evaluation_runs',
      where: 'account = ? AND id = ? AND finished IS NOT NULL',
      whereArgs: [account, baseline],
    );
    if (rows.isEmpty) throw ArgumentError('A frozen evaluation is required');
    await _requireNoPending(txn, account);
    final original = rows.single;
    final id = await txn.insert('evaluation_runs', {
      'account': account,
      'algorithm': algorithm,
      'start': original['start'],
      'cutoff': original['cutoff'],
      'settings': original['settings'],
      'replay': 1,
    });
    await txn.rawInsert(
      '''
      INSERT INTO evaluation_chats(run, chat, source, ordinal, cursor, pages, scanned,
        stored_bytes, oldest, newest, coverage)
      SELECT ?, chat, source, ordinal, cursor, pages, scanned, stored_bytes, oldest, newest, coverage
      FROM evaluation_chats WHERE run = ?
    ''',
      [id, baseline],
    );
    await txn.rawInsert(
      '''
      INSERT INTO evaluation_messages(run, chat, message, snapshot)
      SELECT ?, chat, message, snapshot FROM evaluation_messages WHERE run = ?
    ''',
      [id, baseline],
    );
    return id;
  });

  Future<void> _requireNoPending(Transaction txn, int account) async {
    final active = await txn.query(
      'evaluation_runs',
      columns: ['id'],
      where: 'account = ? AND finished IS NULL',
      whereArgs: [account],
      limit: 1,
    );
    if (active.isNotEmpty) {
      throw StateError('Resume the unfinished evaluation first');
    }
  }

  Future<int> create(
    int account,
    int start,
    Map<int, int> chats,
    EvaluationSettings settings,
  ) => _db.transaction((txn) async {
    await _requireNoPending(txn, account);
    final id = await txn.insert('evaluation_runs', {
      'account': account,
      'algorithm': algorithm,
      'start': start,
      'cutoff': start - 30 * 86400,
      'settings': jsonEncode(settings.toJson()),
    });
    var ordinal = 0;
    for (final chat in chats.entries) {
      await txn.insert('evaluation_chats', {
        'run': id,
        'chat': chat.key,
        'source': chat.value,
        'ordinal': ++ordinal,
      });
    }
    return id;
  });

  Future<List<Map<String, Object?>>> runs(int account) => _db.query(
    'evaluation_runs',
    columns: [
      'id',
      'start',
      'cutoff',
      'finished',
      'state',
      'retry_at',
      'elapsed_ms',
      'algorithm',
      'replay',
    ],
    where: 'account = ?',
    whereArgs: [account],
    orderBy: 'id DESC',
  );

  Future<Map<String, Object?>?> run(int account, int run) async =>
      (await _db.query(
        'evaluation_runs',
        where: 'account = ? AND id = ?',
        whereArgs: [account, run],
      )).firstOrNull;

  Future<List<Map<String, Object?>>> chats(int run) => _db.query(
    'evaluation_chats',
    where: 'run = ?',
    whereArgs: [run],
    orderBy: 'ordinal',
  );

  Future<void> state(int run, String state, {int? retryAt, int? finished}) =>
      _db.update(
        'evaluation_runs',
        {'state': state, 'retry_at': retryAt, 'finished': finished},
        where: 'id = ?',
        whereArgs: [run],
      );

  Future<void> addElapsed(int run, int milliseconds) => _db.rawUpdate(
    'UPDATE evaluation_runs SET elapsed_ms = elapsed_ms + ? WHERE id = ?',
    [milliseconds, run],
  );

  Future<void> page({
    required int run,
    required int account,
    required int chat,
    required int cursor,
    required int scanned,
    required int storedBytes,
    required int elapsedMs,
    required String coverage,
    required List<EvaluationMessage> messages,
    int? oldest,
    int? newest,
  }) => _db.transaction((txn) async {
    for (final message in messages) {
      final payload = jsonEncode(message.toJson());
      final digest = sha256.convert(utf8.encode(payload)).toString();
      await txn.rawInsert(
        '''
        INSERT OR IGNORE INTO evaluation_snapshots(account, chat, message, digest, payload)
        VALUES (?, ?, ?, ?, ?)
      ''',
        [account, chat, message.id, digest, payload],
      );
      await txn.rawInsert(
        '''
        INSERT OR IGNORE INTO evaluation_messages(run, chat, message, snapshot)
        SELECT ?, ?, ?, id FROM evaluation_snapshots
        WHERE account = ? AND chat = ? AND message = ? AND digest = ?
      ''',
        [run, chat, message.id, account, chat, message.id, digest],
      );
    }
    await txn.rawUpdate(
      '''
      UPDATE evaluation_chats SET cursor = ?, pages = pages + 1,
        scanned = scanned + ?, stored_bytes = stored_bytes + ?,
        oldest = COALESCE(?, oldest), newest = COALESCE(newest, ?), coverage = ?
      WHERE run = ? AND chat = ?
    ''',
      [cursor, scanned, storedBytes, oldest, newest, coverage, run, chat],
    );
    await txn.rawUpdate(
      'UPDATE evaluation_runs SET elapsed_ms = elapsed_ms + ? WHERE id = ?',
      [elapsedMs, run],
    );
  });

  Future<void> setCoverage(int run, int chat, String coverage) => _db.update(
    'evaluation_chats',
    {'coverage': coverage},
    where: 'run = ? AND chat = ?',
    whereArgs: [run, chat],
  );

  Future<List<EvaluationMessage>> messages(
    int run,
    int chat, {
    List<int>? ids,
  }) async {
    if (ids?.isEmpty ?? false) return [];
    final filter = ids == null
        ? ''
        : 'AND m.message IN (${List.filled(ids.length, '?').join(',')})';
    final rows = await _db.rawQuery(
      '''
      SELECT s.payload FROM evaluation_messages m JOIN evaluation_snapshots s ON s.id = m.snapshot
      WHERE m.run = ? AND m.chat = ? $filter ORDER BY m.message
    ''',
      [run, chat, ...?ids],
    );
    return [
      for (final row in rows)
        EvaluationMessage.fromJson(
          jsonDecode(row['payload'] as String) as List,
        ),
    ];
  }

  /// Matches the audit's one-based chronological ordinals within each chat.
  Future<List<({int ordinal, EvaluationMessage message})>> messageContext(
    int account,
    int run, {
    required int chatOrdinal,
    required int messageOrdinal,
  }) async {
    final scope = await _db.rawQuery(
      '''
      SELECT c.chat FROM evaluation_chats c
      JOIN evaluation_runs r ON r.id = c.run
      WHERE r.account = ? AND r.id = ? AND r.finished IS NOT NULL
        AND c.frozen = 1 AND c.ordinal = ?
      ''',
      [account, run, chatOrdinal],
    );
    if (scope.isEmpty || messageOrdinal < 1) return [];
    final history = await messages(run, scope.single['chat'] as int);
    history.sort((a, b) {
      final date = a.sent.compareTo(b.sent);
      return date == 0 ? a.id.compareTo(b.id) : date;
    });
    if (messageOrdinal > history.length) return [];
    final parent = history[messageOrdinal - 1].reply;
    return [
      for (final (index, message) in history.indexed)
        if ((index + 1 - messageOrdinal).abs() <= 2 || message.id == parent)
          (ordinal: index + 1, message: message),
    ];
  }

  Future<void> freeze(
    int run,
    int chat,
    List<EvaluationExample> examples,
    int micros,
    int? peakRss,
  ) => _db.transaction((txn) async {
    final batch = txn.batch();
    for (final example in examples) {
      batch.insert('evaluation_examples', {
        'run': run,
        'chat': chat,
        'root': example.root,
        'variant': example.variant,
        'kind': example.kind.name,
        'week': example.week,
        'sampled': example.sampled ? 1 : 0,
        'payload': jsonEncode(example.payload),
        'confidence': example.payload['confidence'],
        'is_update': example.payload['update'] == true ? 1 : 0,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    batch.update(
      'evaluation_chats',
      {'frozen': 1, 'replay_us': micros, 'peak_rss': peakRss},
      where: 'run = ? AND chat = ?',
      whereArgs: [run, chat],
    );
    await batch.commit(noResult: true);
  });

  Future<List<Map<String, Object?>>> examples(
    int account,
    int run, {
    bool sampled = true,
    int offset = 0,
  }) => _db.rawQuery(
    '''
      SELECT e.*, c.ordinal FROM evaluation_examples e
      JOIN evaluation_chats c ON c.run = e.run AND c.chat = e.chat
      JOIN evaluation_runs r ON r.id = e.run
      WHERE r.account = ? AND r.id = ? AND r.finished IS NOT NULL ${sampled ? 'AND e.sampled = 1' : ''}
      ORDER BY c.ordinal, e.week, e.kind, e.id LIMIT 40 OFFSET ?
    ''',
    [account, run, offset],
  );

  Future<void> review(
    int account,
    int run,
    int example,
    EvaluationDecision decision, {
    int errors = 0,
    int missed = 0,
  }) async {
    const allowed = {
      'prediction': {
        'correct',
        'falsePositive',
        'duplicate',
        'wrongAssociation',
        'moreContext',
      },
      'unclassified': {'missed', 'noHomework', 'moreContext'},
      'withdrawal': {'correctWithdrawal', 'incorrectWithdrawal', 'moreContext'},
    };
    await _db.transaction((txn) async {
      final rows = await txn.rawQuery(
        '''
        SELECT e.kind, e.is_update FROM evaluation_examples e JOIN evaluation_runs r ON r.id = e.run
        WHERE r.account = ? AND r.id = ? AND r.finished IS NOT NULL AND e.id = ?
      ''',
        [account, run, example],
      );
      if (rows.isEmpty ||
          !allowed[rows.single['kind']]!.contains(decision.name) ||
          errors < 0 ||
          errors > 15 ||
          errors != 0 && decision != EvaluationDecision.correct ||
          errors & 8 != 0 && rows.single['is_update'] != 1 ||
          (decision == EvaluationDecision.missed
              ? missed < 1 || missed > 20
              : missed != 0)) {
        throw ArgumentError('Invalid evaluation label');
      }
      await txn.update(
        'evaluation_examples',
        {'decision': decision.name, 'errors': errors, 'missed': missed},
        where: 'run = ? AND id = ?',
        whereArgs: [run, example],
      );
    });
  }

  Future<Map<String, Object?>> report(int account, int id) async {
    final current = await run(account, id);
    if (current == null) return {};
    final scopes = await chats(id);
    final labels = await _db.query(
      'evaluation_examples',
      columns: [
        'chat',
        'kind',
        'sampled',
        'decision',
        'errors',
        'missed',
        'is_update',
      ],
      where: 'run = ? AND sampled = 1',
      whereArgs: [id],
    );
    final totals = await _db.rawQuery(
      '''
      SELECT CASE WHEN kind = 'prediction' THEN confidence ELSE kind END AS category, COUNT(*) AS count
      FROM evaluation_examples WHERE run = ? GROUP BY category
    ''',
      [id],
    );
    final counts = {
      for (final row in totals) row['category'] as String: row['count'],
    };
    final replay = scopes.fold<int>(
      0,
      (sum, scope) => sum + (scope['replay_us'] as int? ?? 0),
    );
    final scanned = scopes.fold<int>(
      0,
      (sum, scope) => sum + (scope['scanned'] as int),
    );
    final evaluated =
        (await _db.rawQuery(
              'SELECT COUNT(*) AS n FROM evaluation_messages WHERE run = ?',
              [id],
            )).single['n']
            as int;
    final peak = scopes.fold<int>(0, (highest, scope) {
      final rss = scope['peak_rss'] as int? ?? 0;
      return rss > highest ? rss : highest;
    });
    return {
      'algorithm': current['algorithm'],
      'state': current['state'],
      'requested_days': 30,
      'replayed_frozen_history': current['replay'] == 1,
      'chats_selected': scopes.length,
      'chats_evaluated': scopes
          .where(
            (scope) => scope['frozen'] == 1 && (scope['scanned'] as int) > 0,
          )
          .length,
      'messages_scanned': scanned,
      'messages_evaluated': evaluated,
      'candidate_counts': counts,
      'active_processing_ms': current['elapsed_ms'],
      'replay_us': replay,
      'replay_messages_per_second': replay == 0
          ? null
          : evaluated * 1000000 / replay,
      'process_peak_rss_bytes': peak == 0 ? null : peak,
      'metrics': evaluationMetrics(labels),
      'chats': [
        for (final scope in scopes)
          {
            'chat': 'Chat ${scope['ordinal']}',
            'coverage': scope['coverage'],
            'oldest_message_age_hours': scope['oldest'] == null
                ? null
                : ((current['start'] as int) - (scope['oldest'] as int)) ~/
                      3600,
            'newest_message_age_hours': scope['newest'] == null
                ? null
                : ((current['start'] as int) - (scope['newest'] as int)) ~/
                      3600,
            'scanned': scope['scanned'],
            'pages': scope['pages'],
            'replay_us': scope['replay_us'],
            'metrics': evaluationMetrics(
              labels.where((row) => row['chat'] == scope['chat']).toList(),
            ),
          },
      ],
    };
  }

  Future<void> delete(int account, int run) => _db.transaction((txn) async {
    await txn.delete(
      'evaluation_runs',
      where: 'account = ? AND id = ?',
      whereArgs: [account, run],
    );
    await txn.rawDelete(
      '''
      DELETE FROM evaluation_snapshots WHERE account = ? AND NOT EXISTS (
        SELECT 1 FROM evaluation_messages WHERE snapshot = evaluation_snapshots.id
      )
    ''',
      [account],
    );
  });
}
