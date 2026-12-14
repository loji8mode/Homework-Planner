import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../data/local/sqlite_task_repository.dart';
import '../data/local/sqlite_telegram_inbox.dart';
import '../domain/date_utils.dart';
import '../domain/deterministic_homework.dart';
import '../data/local/sqlite_academic_store.dart';
import '../data/local/sqlite_timetable_repository.dart';
import '../domain/academic_plan.dart';
import '../domain/academic_recognition.dart';

import '../domain/task.dart';
import '../domain/timetable.dart';
import 'telegram_model.dart';

enum DetectionMode { off, review, automatic }

class DetectionEntry {
  DetectionEntry(this.row, [this._effective]);

  final HomeworkCandidate? _effective;

  final Map<String, Object?> row;
  int get source => row['source_id'] as int;
  String get chat => row['display_name'] as String;
  String get state => row['state'] as String;
  int? get taskId => row['task_id'] as int?;
  String get payload => row['payload'] as String;
  late final candidate =
      _effective ??
      HomeworkCandidate.fromJson(jsonDecode(payload) as Map<String, Object?>);
}

/// Collects evidence from the local inbox and reconciles validated proposals.
class TelegramDetection extends ChangeNotifier {
  TelegramDetection(this._db, {
    this.academic,
    this.model,
    this.sourceTransferPermitted = true,
    this.accountActive,
    DateTime Function()? now,
  })
    : _now = now ?? DateTime.now;

  final Database _db;
  final SqliteAcademicStore? academic;
  final TelegramModel? model;
  final bool sourceTransferPermitted;
  final bool Function(int)? accountActive;
  final DateTime Function() _now;
  static const _engine = DeterministicHomework();
  static const _modelKey = 'telegram_private_model_enabled';
  static const _unconfirmedModelState = 'unconfirmed_model';
  DateTime? _retryModelAfter;
  static const _modeKey = 'telegram_detection_mode';
  static const _aliasesKey = 'telegram_detection_aliases';
  static const _window = Duration(days: 7);
  static const _adjacent = Duration(minutes: 3);
  bool processing = false;
  String? error;
  int get _cutoff => _now().subtract(_window).millisecondsSinceEpoch;

  Future<String?> _setting(DatabaseExecutor db, String key) async {
    final rows = await db.query(
      'kv',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
    );
    return rows.isEmpty ? null : rows.single['value'] as String;
  }

  Future<DetectionMode> _mode(DatabaseExecutor db) async {
    final name = await _setting(db, _modeKey);
    return DetectionMode.values.firstWhere(
      (m) => m.name == name,
      orElse: () => DetectionMode.review,
    );
  }

  Future<DetectionMode> mode() => _mode(_db);

  Future<Map<String, String>> _aliases(DatabaseExecutor db) async {
    final value = await _setting(db, _aliasesKey);
    return value == null
        ? {}
        : (jsonDecode(value) as Map).cast<String, String>();
  }

  Future<Map<String, String>> aliases() => _aliases(_db);

  /// Move unambiguous legacy mappings into the authoritative registry.
  /// Keep unresolved aliases and the original configuration for inspection.
  Future<Map<String, String>> migrateAliases() => _db.transaction((txn) async {
    final legacy = await _aliases(txn);
    if (legacy.isEmpty || academic == null) return legacy;
    final registry = await SqliteAcademicStore.readRegistry(txn);
    final conflicts = <String, String>{};
    final addedPerSubject = <int, int>{};
    for (final entry in legacy.entries) {
      final key = subjectKey(entry.key);
      final target = registry.match(entry.value);
      final existing = registry.match(entry.key, historical: true);
      if (target != null && existing?.id == target.id) continue;
      if (target == null || existing != null || key.isEmpty ||
          utf8.encode(entry.key).length > 180 ||
          target.aliases.length + (addedPerSubject[target.id] ?? 0) >= 12) {
        conflicts[entry.key] = entry.value;
        continue;
      }
      final result = await txn.insert('academic_subject_labels', {
        'label_key': key, 'subject_id': target.id, 'label': entry.key.trim(),
        'position': target.aliases.length + (addedPerSubject[target.id] ?? 0) + 1,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      if (result == 0) {
        conflicts[entry.key] = entry.value;
      } else {
        addedPerSubject.update(target.id, (value) => value + 1, ifAbsent: () => 1);
      }
    }
    return conflicts;
  });

  Future<bool> modelEnabled() async => await _setting(_db, _modelKey) == '1';

  Future<void> setModelEnabled(bool enabled) async {
    await _db.transaction((txn) async {
      final wasEnabled = await _setting(txn, _modelKey) == '1';
      await txn.insert('kv', {'key': _modelKey, 'value': enabled ? '1' : '0'},
        conflictAlgorithm: ConflictAlgorithm.replace);
      if (!enabled || wasEnabled) return;
      await txn.rawInsert("""
        INSERT OR IGNORE INTO telegram_detection_queue(source_id, message_id)
        SELECT i.source_id, i.message_id FROM telegram_inbox i
        JOIN telegram_detection_sources d ON d.source_id=i.source_id
        JOIN telegram_chat_sync c ON c.source_id=i.source_id
        JOIN sources s ON s.id=i.source_id
        WHERE s.enabled=1 AND (c.account_id = ? OR i.sent_at >= COALESCE(
          (SELECT CAST(strftime('%s',value) AS INTEGER)*1000 FROM kv
            WHERE key='telegram_history_start:' || c.account_id), ?))
        """, [importAccount, _cutoff]);
    });
    _retryModelAfter = null;
    notifyListeners();
  }

  Future<void> setMode(DetectionMode mode) async {
    await _db.insert('kv', {
      'key': _modeKey,
      'value': mode.name,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    notifyListeners();
  }

  Future<void> setAliases(int account, Map<String, String> aliases) async {
    await _db.transaction((txn) async {
      await txn.insert('kv', {
        'key': _aliasesKey,
        'value': jsonEncode(aliases),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.rawInsert(
        '''
        INSERT OR IGNORE INTO telegram_detection_queue
        SELECT i.source_id, i.message_id FROM telegram_inbox i
        JOIN telegram_detection_sources d ON d.source_id = i.source_id
        JOIN telegram_chat_sync c ON c.source_id = i.source_id
        WHERE c.account_id = ? AND i.sent_at >= ?
      ''',
        [account, _cutoff],
      );
    });
    notifyListeners();
  }

  /// Desktop exports share the local detector while remaining outside any
  /// live Telegram account. Only explicitly imported sources enter this inbox.
  static const importAccount = -1;

  Future<void> registerImported(Set<String> chats, DateTime cutoff) async {
    if (chats.isEmpty) return;
    await _db.transaction((txn) async {
      final targets = await txn.query('sources', columns: ['id', 'external_id'],
        where: "type = 'telegram'");
      for (final target in targets.where((row) => chats.contains(row['external_id']))) {
        final id = target['id'] as int;
        await txn.insert('telegram_chat_sync', {'source_id': id, 'account_id': importAccount, 'chat_id': id},
          conflictAlgorithm: ConflictAlgorithm.ignore);
        await txn.insert('telegram_detection_sources', {'source_id': id},
          conflictAlgorithm: ConflictAlgorithm.ignore);
        await txn.rawInsert("""
          INSERT INTO telegram_inbox(source_id, message_id, sent_at, body, reply_to, attachment_id)
          SELECT i.source_id, CAST(i.message_id AS INTEGER), i.sent_at, COALESCE(i.text, ''),
              CASE WHEN i.reply_to NOT GLOB '*[^0-9]*' THEN CAST(i.reply_to AS INTEGER) END,
              (SELECT f.id FROM collected_items f WHERE f.source_id=i.source_id
                 AND f.message_id=i.message_id AND f.kind='file' AND f.storage_key IS NOT NULL ORDER BY f.item_index LIMIT 1)
          FROM collected_items i WHERE i.source_id = ? AND i.kind = 'message' AND i.sent_at >= ?
            AND i.message_id <> '' AND i.message_id NOT GLOB '*[^0-9]*' AND CAST(i.message_id AS INTEGER) > 0
          ON CONFLICT(source_id, message_id) DO UPDATE SET sent_at=excluded.sent_at, body=excluded.body,
            reply_to=excluded.reply_to, attachment_id=excluded.attachment_id
          WHERE body<>excluded.body OR sent_at<>excluded.sent_at OR reply_to IS NOT excluded.reply_to
            OR attachment_id IS NOT excluded.attachment_id
        """, [id, cutoff.millisecondsSinceEpoch]);
      }
    });
  }

  Future<Map<int, String?>> selected(int account) async => {
    for (final row in await _db.rawQuery(
      '''
      SELECT d.* FROM telegram_detection_sources d JOIN telegram_chat_sync c USING(source_id)
      WHERE c.account_id = ?
    ''',
      [account],
    ))
      row['source_id'] as int: row['subject'] as String?,
  };

  Future<void> setSource(
    int account,
    int source, {
    required bool enabled,
    String? subject,
    bool includeRecent = false,
  }) async {
    await _db.transaction((txn) async {
      final rows = await txn.rawQuery(
        '''
        SELECT 1 FROM telegram_chat_sync c JOIN sources s ON s.id = c.source_id
        WHERE c.account_id = ? AND c.source_id = ? AND s.enabled = 1
      ''',
        [account, source],
      );
      if (rows.isEmpty) return;
      if (!enabled) {
        await txn.delete(
          'telegram_detection_sources',
          where: 'source_id = ?',
          whereArgs: [source],
        );
        await txn.delete(
          'telegram_detection_queue',
          where: 'source_id = ?',
          whereArgs: [source],
        );
        return;
      }
      await txn.insert('telegram_detection_sources', {
        'source_id': source,
        'subject': subject,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (includeRecent) {
        await txn.rawInsert(
          '''
          INSERT OR IGNORE INTO telegram_detection_queue
          SELECT source_id, message_id FROM telegram_inbox WHERE source_id = ? AND sent_at >= ?
        ''',
          [source, _cutoff],
        );
      }
    });
    notifyListeners();
  }

  Future<List<DetectionEntry>> list(int account) async {
    final rows = await _db.rawQuery(
      '''
      SELECT d.*, s.display_name FROM telegram_detection_candidates d
      JOIN telegram_chat_sync c USING(source_id) JOIN sources s ON s.id = d.source_id
      WHERE c.account_id = ? AND d.state != ?
      ORDER BY CASE d.state WHEN 'pending' THEN 0 WHEN 'revised' THEN 0 ELSE 1 END,
        d.updated_at DESC, d.root_id DESC LIMIT 200
     ''',
      [account, _unconfirmedModelState],
    );
    if (academic == null || rows.isEmpty) {
      return rows.map(DetectionEntry.new).toList();
    }
    final plan = await academic!.loadPlan();
    if (!plan.adopted) return rows.map(DetectionEntry.new).toList();
    final registry = await academic!.registry();
    final anchor = await SqliteTimetableRepository.readAnchor(_db);
    final timezone = await _setting(_db, 'timezone') ?? 'Europe/Kyiv';
    return [
      for (final row in rows)
        DetectionEntry(
          row,
          _scheduledCandidate(
            DetectionEntry(row).candidate,
            plan,
            registry,
            timezone,
            anchor,
          ),
        ),
    ];
  }

  HomeworkCandidate _scheduledCandidate(
    HomeworkCandidate candidate,
    AcademicPlan? plan,
    SubjectRegistry? registry,
    String timezone,
    WeekAnchor? anchor,
  ) {
    final reference = candidate.scheduleReference;
    final intent = candidate.scheduleIntent;
    if (plan?.adopted != true ||
        candidate.deadlineSource == 'explicit' ||
        reference == null ||
        intent == null) {
      return candidate;
    }
    final subject = registry?.match(candidate.subject);
    final local = timetableLocalTime(
      DateTime.fromMillisecondsSinceEpoch(reference, isUtc: true),
      timezone,
    );
    final date = subject == null || local == null
        ? null
        : plan!.nextDate(subject.id, local, anchor, intent: intent);
    const unresolved = 'Deadline could not be resolved confidently';
    return HomeworkCandidate.fromJson({
      ...candidate.toJson(),
      'deadline': date == null ? null : formatIsoDate(date),
      'deadline_source': date == null ? null : 'timetable',
      'uncertainty': [
        ...candidate.uncertainty.where((value) => value != unresolved),
        if (date == null) unresolved,
      ],
    });
  }

  Future<bool> refresh(
    int account, {
    required String timezone,
    required List<TimetableSlot> timetable,
    WeekAnchor? anchor,
  }) async {
    if (model case final recognizer?) {
      final changed = await _refreshWithModel(account, recognizer, timezone, timetable: timetable, anchor: anchor);
      if (account != importAccount) {
        return await _refreshWithModel(importAccount, recognizer, timezone, limit: 2, timetable: timetable, anchor: anchor) || changed;
      }
      return changed;
    }
    if (processing) return false;
    processing = true;
    error = null;
    notifyListeners();
    var changedTasks = false;
    final plan = await academic?.loadPlan();
    try {
      // Yield between commits so a busy chat cannot monopolize UI or database access.
      while (true) {
        final result = await _db.transaction((txn) async {
          final mode = await _mode(txn);
          if (mode == DetectionMode.off) return (0, false);
          final start = await SqliteTelegramInbox.readHistoryStart(txn, account);
          final cutoff = account == importAccount ? 0 : start?.millisecondsSinceEpoch ?? _cutoff;
          final queued = await txn.rawQuery(
            '''
            SELECT q.*, d.subject, s.external_id FROM telegram_detection_queue q
            JOIN telegram_detection_sources d USING(source_id)
            JOIN telegram_chat_sync c USING(source_id) JOIN sources s ON s.id = q.source_id
            WHERE c.account_id = ? AND s.enabled = 1 ORDER BY q.rowid LIMIT 12
          ''',
            [account],
          );
          final registry = academic == null
              ? null
              : await SqliteAcademicStore.readRegistry(txn);
          final aliases = registry == null
              ? await _aliases(txn)
              : {
                  for (final subject in registry.active)
                    for (final label in [subject.name, ...subject.aliases])
                      label: subject.name,
                };
          var changed = false;
          for (final row in queued) {
            final source = row['source_id'] as int;
            final message = row['message_id'] as int;
            final rootRows = await txn.query(
              'telegram_detection_evidence',
              columns: ['root_id'],
              where: 'source_id = ? AND message_id = ?',
              whereArgs: [source, message],
            );
            final roots = {
              message,
              for (final row in rootRows) row['root_id'] as int,
            };
            final input = await _context(txn, source, roots, cutoff);
            final candidates = _engine.extract(
              input.values.toList(),
              timezone: timezone,
              timetable: plan?.adopted == true ? const [] : timetable,
              anchor: anchor,
              aliases: aliases,
              registryOnly: registry != null,
              chatSubject: registry == null
                  ? row['subject'] as String?
                  : registry
                        .match(
                          row['subject'] as String?,
                          sources: ["telegram:${row['external_id']}"],
                        )
                        ?.name,
            );
            roots.addAll(
              candidates
                  .where((c) => c.evidence.containsKey(message))
                  .map((c) => c.root),
            );
            for (final root in roots) {
              final matches = candidates
                  .where((candidate) => candidate.root == root)
                  .toList();
              final variants = matches
                  .map((candidate) => candidate.variant)
                  .toList();
              await txn.rawUpdate(
                '''
                  UPDATE telegram_detection_candidates SET state = 'withdrawn', updated_at = ?
                  WHERE source_id = ? AND root_id = ? AND state NOT IN ('withdrawn','rejected','dismissed',?)
                  ${variants.isEmpty ? '' : 'AND variant NOT IN (${List.filled(variants.length, '?').join(',')})'}
                ''',
                [_now().millisecondsSinceEpoch, source, root, _unconfirmedModelState, ...variants],
              );
              for (final candidate in matches) {
                final validated = HomeworkCandidate.fromJson(
                  _scheduledCandidate(
                    candidate,
                    plan,
                    registry,
                    timezone,
                    anchor,
                  ).toJson(),
                  input: input,
                );
                if (await _record(
                  txn,
                  source,
                  row['external_id'] as String,
                  validated,
                  mode,
                )) {
                  changed = true;
                }
              }
            }
            await txn.delete(
              'telegram_detection_queue',
              where: 'source_id = ? AND message_id = ?',
              whereArgs: [source, message],
            );
          }
          return (queued.length, changed);
        });
        changedTasks |= result.$2;
        if (result.$1 < 12) break;
        await Future<void>.delayed(Duration.zero);
      }
    } catch (_) {
      error = 'Homework detection could not finish. Refresh to retry.';
    } finally {
      processing = false;
      notifyListeners();
    }
    return changedTasks;
  }

  Future<int> pendingModelCount(int account) async {
    if (!await modelEnabled() || await mode() == DetectionMode.off) return 0;
    final rows = await _db.rawQuery("""
      SELECT COUNT(*) AS total FROM telegram_detection_queue q
      JOIN telegram_detection_sources d USING(source_id)
      JOIN telegram_chat_sync c USING(source_id)
      JOIN sources s ON s.id = q.source_id
      WHERE c.account_id = ? AND s.enabled = 1
    """, [account]);
    return rows.single['total'] as int;
  }

  Future<({int completed, DateTime? last})> modelStatistics(int account) async {
    final raw = await _setting(_db, 'telegram_model_stats:$account');
    final values = raw?.split(',') ?? const <String>[];
    return (completed: int.tryParse(values.firstOrNull ?? '') ?? 0,
      last: DateTime.tryParse(values.lastOrNull ?? ''));
  }

  Future<List<TelegramRecheckFailure>> recheckFailures(int account) async {
    final rows = await _db.rawQuery('''
      SELECT d.payload FROM telegram_detection_candidates d
      JOIN telegram_chat_sync c USING(source_id) JOIN sources s ON s.id=d.source_id
      WHERE c.account_id IN (?, ?) AND s.enabled=1 AND d.state=?
      ORDER BY d.updated_at DESC, d.root_id DESC, d.variant
    ''', [account, importAccount, _unconfirmedModelState]);
    return rows.map((row) {
      final payload = jsonDecode(row['payload'] as String) as Map<String, dynamic>;
      return (title: payload['title'] as String, unavailable: payload['unavailable'] == true);
    }).toList();
  }

  Future<bool> _modelQueueItemActive(
    DatabaseExecutor db, int account, int source, int focus,
  ) async {
    if (!(accountActive?.call(account) ?? true) ||
        await _setting(db, _modelKey) != '1' ||
        await _mode(db) == DetectionMode.off) return false;
    final rows = await db.rawQuery('''
      SELECT 1 FROM telegram_detection_queue q
      JOIN telegram_detection_sources d USING(source_id)
      JOIN telegram_chat_sync c USING(source_id)
      JOIN sources s ON s.id=q.source_id
      WHERE q.source_id=? AND q.message_id=? AND c.account_id=? AND s.enabled=1
    ''', [source, focus, account]);
    return rows.isNotEmpty;
  }

  Future<bool> _refreshWithModel(
    int account,
    TelegramModel recognizer,
    String timezone, {
    int limit = 6,
    List<TimetableSlot> timetable = const [],
    WeekAnchor? anchor,
  }) async {
    if (!sourceTransferPermitted || processing || (_retryModelAfter?.isAfter(_now()) ?? false) ||
        !(accountActive?.call(account) ?? true)) {
      return false;
    }
    if (!await modelEnabled() || await mode() == DetectionMode.off || processing) {
      return false;
    }
    processing = true;
    error = null;
    notifyListeners();
    var changed = false;
    try {
      final start = await SqliteTelegramInbox.readHistoryStart(_db, account);
      final cutoff = account == importAccount ? 0 : start?.millisecondsSinceEpoch ?? _cutoff;
      final registry = await academic?.registry();
      final plan = await academic?.loadPlan();
      for (var index = 0; index < limit; index++) {
        if (!(accountActive?.call(account) ?? true) || !await modelEnabled() ||
            await mode() == DetectionMode.off) { break; }
        final snapshot = await _db.transaction((txn) async {
          final queued = await txn.rawQuery("""
            SELECT q.*, s.external_id FROM telegram_detection_queue q
            JOIN telegram_detection_sources d USING(source_id)
            JOIN telegram_chat_sync c USING(source_id)
            JOIN sources s ON s.id = q.source_id
            WHERE c.account_id = ? AND s.enabled = 1 ORDER BY q.rowid LIMIT 1
          """, [account]);
          if (queued.isEmpty) return null;
          final row = queued.single;
          final source = row['source_id'] as int;
          final focus = row['message_id'] as int;
          final context = await _context(txn, source, {focus}, cutoff);
          return (source: source, focus: focus, chat: row['external_id'] as String, context: context);
        });
        if (snapshot == null || !(accountActive?.call(account) ?? true) ||
            !await modelEnabled()) { break; }
        final result = await recognizer.recognize(
          focus: snapshot.focus, context: snapshot.context, registry: registry, timezone: timezone,
          plan: plan, anchor: anchor, timetable: timetable,
          existing: recognizer.academicProtocol ? await _recentRecognitionContext(snapshot.source,snapshot.focus) : const [],
          canRecheck: () => _modelQueueItemActive(
            _db, account, snapshot.source, snapshot.focus,
          ),
        );
        if (!(accountActive?.call(account) ?? true)) break;
        final applied = await _db.transaction((txn) async {
          if (!await _modelQueueItemActive(
            txn, account, snapshot.source, snapshot.focus,
          )) return (false, false);
          final current = await _context(txn, snapshot.source, {snapshot.focus}, cutoff);
          if (_evidenceSnapshot(current) != _evidenceSnapshot(snapshot.context)) {
            return (false, false);
          }
          var saved = false;
          for (final proposal in result.proposals) {
            final checked = HomeworkCandidate.fromJson(proposal.toJson(), input: current);
            saved |= await _record(txn, snapshot.source, snapshot.chat, checked, DetectionMode.review);
          }
          await txn.delete('telegram_detection_candidates',
            where: 'source_id=? AND root_id=? AND state=?',
            whereArgs: [snapshot.source, snapshot.focus, _unconfirmedModelState]);
          for (final (index, failure) in result.unconfirmed.indexed) {
            await txn.insert('telegram_detection_candidates', {
              'source_id': snapshot.source,
              'root_id': snapshot.focus,
              'variant': 'qwen-recheck:$index',
              'payload': jsonEncode({
                'title': failure.title, 'unavailable': failure.unavailable,
              }),
              'state': _unconfirmedModelState,
              'updated_at': _now().millisecondsSinceEpoch,
            });
          }
          final statsKey = 'telegram_model_stats:$account';
          final previous = await _setting(txn, statsKey);
          final completed = int.tryParse(previous?.split(',').first ?? '') ?? 0;
          await txn.insert('kv', {'key': statsKey,
            'value': '${completed + 1},${_now().toUtc().toIso8601String()}'},
            conflictAlgorithm: ConflictAlgorithm.replace);
          await txn.delete('telegram_detection_queue',
            where: 'source_id=? AND message_id=?',
            whereArgs: [snapshot.source, snapshot.focus]);
          return (true, saved);
        });
        if (!applied.$1) break;
        changed |= applied.$2;
      }
    } catch (_) {
      _retryModelAfter = _now().add(const Duration(seconds: 30));
      error = 'Qwen did not finish checking the messages. The messages are still queued.';
    } finally {
      processing = false;
      notifyListeners();
    }
    return changed;
  }

  Future<List<Map<String, String>>> _recentRecognitionContext(int source, int focus) async {
    final rows = await _db.query('telegram_detection_candidates',
      columns:['root_id','payload','task_id'], where:"source_id=? AND root_id<>? AND state IN ('pending','accepted','revised')",
      whereArgs:[source,focus], orderBy:'updated_at DESC', limit:8);
    return [
      for (final (i,row) in rows.indexed)
        (() {
          final payload=jsonDecode(row['payload'] as String) as Map;
          final title=String.fromCharCodes((payload['title'] as String).runes.take(95));
          return {'id':row['task_id']==null ? 'existing_$i' : 'task_${row['task_id']}','title':title,
            if(payload['deadline'] is String) 'deadline':payload['deadline'] as String};
        })(),
    ];
  }

  String _evidenceSnapshot(Map<int, HomeworkMessage> context) => jsonEncode([
    for (final id in context.keys.toList()..sort())
      [
        id, context[id]!.sentAt.millisecondsSinceEpoch, context[id]!.text,
        context[id]!.replyTo, context[id]!.attachments.keys.toList()..sort(),
      ],
  ]);

  Future<Map<int, HomeworkMessage>> _context(
    Transaction txn,
    int source,
    Set<int> roots,
    int cutoff,
  ) async {
    final rows = <int, Map<String, Object?>>{};
    void add(List<Map<String, Object?>> batch) {
      for (final row in batch) {
        rows[row['message_id'] as int] = row;
      }
    }

    for (final id in roots) {
      final seed = await txn.query(
        'telegram_inbox',
        where: 'source_id = ? AND message_id = ? AND sent_at >= ?',
        whereArgs: [source, id, cutoff],
      );
      if (seed.isEmpty) continue;
      add(seed);
      final time = seed.single['sent_at'] as int;
      final range = _adjacent.inMilliseconds;
      add(
        await txn.query(
          'telegram_inbox',
          where: 'source_id = ? AND sent_at >= MAX(?, ?) AND sent_at <= ?',
          whereArgs: [source, cutoff, time - range, time],
          orderBy: 'sent_at DESC, message_id DESC',
          limit: 12,
        ),
      );
      add(
        await txn.query(
          'telegram_inbox',
          where: 'source_id = ? AND sent_at >= ? AND sent_at <= ?',
          whereArgs: [source, time, time + range],
          orderBy: 'sent_at, message_id',
          limit: 12,
        ),
      );
      add(
        await txn.rawQuery(
          '''
        SELECT i.* FROM telegram_detection_evidence e JOIN telegram_inbox i USING(source_id, message_id)
        WHERE e.source_id = ? AND e.root_id = ? AND i.sent_at >= ?
      ''',
          [source, id, cutoff],
        ),
      );
    }
    for (final id in roots) {
      if (!rows.containsKey(id)) continue;
      add(
        await txn.rawQuery(
          '''
        WITH RECURSIVE replies(id, depth) AS (
          VALUES (?, 0)
          UNION
          SELECT i.message_id, r.depth + 1 FROM replies r
          JOIN telegram_inbox i ON i.reply_to = r.id
          WHERE i.source_id = ? AND r.depth < 5 AND i.sent_at >= ?
          LIMIT 24
        )
        SELECT i.* FROM replies r JOIN telegram_inbox i ON i.message_id = r.id
        WHERE r.depth > 0 AND i.source_id = ?
      ''',
          [id, source, cutoff, source],
        ),
      );
    }
    final beforeReplies = rows.values.toList();
    for (final row in beforeReplies) {
      var parent = row['reply_to'] as int?;
      for (
        var depth = 0;
        depth < 5 && parent != null && !rows.containsKey(parent);
        depth++
      ) {
        final found = await txn.query(
          'telegram_inbox',
          where: 'source_id = ? AND message_id = ? AND sent_at >= ?',
          whereArgs: [source, parent, cutoff],
        );
        if (found.isEmpty) break;
        add(found);
        parent = found.single['reply_to'] as int?;
      }
    }
    final fileNames = <int, String>{};
    final fileIds = rows.values
        .map((row) => row['attachment_id'])
        .whereType<int>()
        .toSet();
    if (fileIds.isNotEmpty) {
      final files = await txn.query(
        'collected_items',
        columns: ['id', 'filename'],
        where: 'id IN (${List.filled(fileIds.length, '?').join(',')})',
        whereArgs: fileIds.toList(),
      );
      for (final file in files) {
        fileNames[file['id'] as int] = (file['filename'] as String?) ?? '';
      }
    }
    return {
      for (final row in rows.values)
        row['message_id'] as int: HomeworkMessage(
          id: row['message_id'] as int,
          sentAt: DateTime.fromMillisecondsSinceEpoch(
            row['sent_at'] as int,
            isUtc: true,
          ),
          text: row['body'] as String,
          replyTo: row['reply_to'] as int?,
          attachments: switch (row['attachment_id']) {
            final int id => {id: ?fileNames[id]},
            _ => const {},
          },
        ),
    };
  }

  Future<bool> _record(
    Transaction txn,
    int source,
    String chatKey,
    HomeworkCandidate candidate,
    DetectionMode mode,
  ) async {
    final key = [source, candidate.root, candidate.variant];
    final previous = await txn.query(
      'telegram_detection_candidates',
      where: 'source_id = ? AND root_id = ? AND state != ?',
      whereArgs: [source, candidate.root, _unconfirmedModelState],
    );
    final old = previous
        .where((row) => row['variant'] == candidate.variant)
        .firstOrNull;
    final payload = jsonEncode(candidate.toJson());
    if (old?['payload'] == payload && old?['state'] != 'withdrawn') {
      final existing = old?['task_id'] as int?;
      if (existing != null &&
          old?['state'] == 'accepted' &&
          candidate.attachments.isNotEmpty) {
        await SqliteTaskRepository.addEvidence(
          txn,
          existing,
          await _evidence(txn, source, chatKey, candidate),
        );
        return true;
      }
      return false;
    }
    var taskId = old?['task_id'] as int?;
    if (old == null) {
      taskId = await _existingTask(
        txn,
        chatKey,
        candidate,
        bySubject: previous.isNotEmpty,
      );
    }
    var created = false;
    final oldState = old?['state'];
    final String state;
    if (oldState == 'dismissed' || oldState == 'rejected') {
      state = oldState as String;
    } else if (candidate.cancelled) {
      state = 'withdrawn';
    } else if (taskId != null) {
      state = old == null && !candidate.variant.startsWith('qwen:') ? 'accepted' : 'revised';
    } else if (old == null &&
        !previous.any((row) => row['state'] == 'withdrawn') &&
        mode == DetectionMode.automatic &&
        candidate.confidence == HomeworkConfidence.high &&
        candidate.uncertainty.isEmpty) {
      taskId = await _create(txn, source, chatKey, candidate);
      created = true;
      state = 'accepted';
    } else {
      state = candidate.confidence == HomeworkConfidence.low
          ? 'inbox only'
          : 'pending';
    }
    final values = {
      'payload': payload,
      'state': state,
      'task_id': taskId,
      'updated_at': _now().millisecondsSinceEpoch,
    };
    if (old == null) {
      await txn.insert('telegram_detection_candidates', {
        'source_id': source,
        'root_id': candidate.root,
        'variant': candidate.variant,
        ...values,
      });
    } else {
      await txn.update(
        'telegram_detection_candidates',
        values,
        where: 'source_id = ? AND root_id = ? AND variant = ?',
        whereArgs: key,
      );
      await txn.delete(
        'telegram_detection_evidence',
        where: 'source_id = ? AND root_id = ? AND variant = ?',
        whereArgs: key,
      );
    }
    for (final id in candidate.evidence.keys) {
      await txn.insert('telegram_detection_evidence', {
        'source_id': source,
        'message_id': id,
        'root_id': candidate.root,
        'variant': candidate.variant,
      });
    }
    return created;
  }

  Future<bool> decide(
    int account,
    DetectionEntry entry,
    String decision, {
    String? title,
    String? subject,
    ({int? id})? subjectChoice,
    String? description,
    String? deadline,
    bool applyExplicitDeadline = false,
  }) async {
    if (!const {'accepted', 'rejected', 'dismissed'}.contains(decision)) {
      return false;
    }
    final candidate = entry.candidate;
    final key = [entry.source, candidate.root, candidate.variant];
    final saved = await _db.transaction((txn) async {
      final rows = await txn.rawQuery(
        '''
        SELECT d.*, s.external_id FROM telegram_detection_candidates d
        JOIN telegram_chat_sync c USING(source_id) JOIN sources s ON s.id = d.source_id
        WHERE d.source_id = ? AND d.root_id = ? AND d.variant = ? AND c.account_id = ?
      ''',
        [...key, account],
      );
      if (rows.isEmpty ||
          rows.single['payload'] != entry.payload ||
          rows.single['state'] != entry.state ||
          entry.state == 'withdrawn' ||
          candidate.cancelled) {
        return false;
      }
      final row = rows.single;
      var taskId = row['task_id'] as int?;
      final chatKey = row['external_id'] as String;
      if (decision == 'accepted') {
        if (candidate.variant.startsWith('qwen:')) {
          for (final evidence in candidate.evidence.entries) {
            final current = await txn.query('telegram_inbox', columns: ['body'],
              where: 'source_id=? AND message_id=?', whereArgs: [entry.source, evidence.key]);
            final body = current.firstOrNull?['body'];
            if (body is! String || !body.startsWith(evidence.value)) {
              return false;
            }
          }
        }
        if (taskId == null) {
          if (title == null ||
              title.trim().isEmpty ||
              (deadline != null && parseIsoDate(deadline) == null)) {
            return false;
          }
          taskId = await _existingTask(
            txn,
            chatKey,
            candidate,
            bySubject: true,
          );
          if (taskId == null) {
            if (candidate.academicKind != null &&
                candidate.academicKind != AcademicRecognitionKind.assignment) return false;
            taskId = await _create(
              txn,
              entry.source,
              chatKey,
              candidate,
              title: title,
              subject: subject,
              subjectChoice: subjectChoice,
              description: description,
              deadline: deadline,
            );
          } else {
            await SqliteTaskRepository.addEvidence(
              txn,
              taskId,
              await _evidence(txn, entry.source, chatKey, candidate),
            );
          }
        } else {
          await SqliteTaskRepository.addEvidence(
            txn,
            taskId,
            await _evidence(txn, entry.source, chatKey, candidate),
          );
          if (candidate.academicKind == AcademicRecognitionKind.requirements) {
            final prior = await txn.query('tasks',columns:['description'],where:'id=?',whereArgs:[taskId]);
            final body = prior.firstOrNull?['description'] as String? ?? '';
            final note = candidate.description.trim();
            if (note.isNotEmpty && !body.contains(note)) {
              await txn.update('tasks',{'description':[if(body.isNotEmpty) body,note].join('\n\n')},
                where:'id=?',whereArgs:[taskId]);
            }
          }
          if (applyExplicitDeadline &&
              entry.state == 'revised' &&
              candidate.deadlineSource == 'explicit' &&
              candidate.deadline != null) {
            await txn.update(
              'tasks',
              {
                'deadline': candidate.deadline,
                'deadline_source': 'manual',
                'last_seen_at': _now().millisecondsSinceEpoch,
              },
              where: 'id = ?',
              whereArgs: [taskId],
            );
          }
        }
      }
      await txn.update(
        'telegram_detection_candidates',
        {'state': decision, 'task_id': taskId},
        where: 'source_id = ? AND root_id = ? AND variant = ?',
        whereArgs: key,
      );
      return true;
    });
    notifyListeners();
    return saved;
  }

  Future<int?> _existingTask(
    Transaction txn,
    String chatKey,
    HomeworkCandidate candidate, {
    required bool bySubject,
  }) async {
    final kind = candidate.academicKind;
    if (kind != null) {
      final linked = int.tryParse(candidate.existingRecognitionId?.replaceFirst('task_', '') ?? '');
      final subject = candidate.subject;
      final rows = await txn.rawQuery('''
        SELECT DISTINCT t.id, t.title, t.subject FROM tasks t
        JOIN task_sources s ON s.task_id=t.id
        WHERE s.chat_id=? AND s.via_chat_id IS NULL
          AND (t.id=? OR t.subject IS ?)
        ORDER BY t.last_seen_at DESC LIMIT 80
      ''', [chatKey,linked,subject]);
      final title = academicWorkKey(candidate.title);
      final compatible = rows.where((row) {
        if (linked != null && row['id'] == linked &&
            (subject == null || academicWorkKey(row['subject'] as String?) == academicWorkKey(subject))) return true;
        return title.isNotEmpty && academicWorkKey(row['title'] as String?) == title;
      }).toList();
      if (compatible.length == 1) return compatible.single['id'] as int;
      if (compatible.isEmpty && kind == AcademicRecognitionKind.assignment &&
          subject != null && candidate.deadline != null) {
        final others = await txn.query('tasks', columns: ['id','title'],
          where: 'subject IS ? AND deadline=?', whereArgs: [subject,candidate.deadline], limit:50);
        final same = others.where((row) => academicWorkKey(row['title'] as String?) == title).toList();
        if (same.length == 1) return same.single['id'] as int;
      }
      return null;
    }
    final matchSubject = bySubject || candidate.variant.isNotEmpty;
    final rows = await txn.rawQuery(
      '''
      SELECT t.id FROM tasks t JOIN task_sources s ON s.task_id = t.id
      WHERE s.source_key = ? ${matchSubject ? 'AND t.subject IS ?' : ''}
      ORDER BY t.id LIMIT 2
    ''',
      ['tg|$chatKey|${candidate.root}', if (matchSubject) candidate.subject],
    );
    return rows.length == 1 ? rows.single['id'] as int : null;
  }

  Future<int> _create(
    Transaction txn,
    int source,
    String chatKey,
    HomeworkCandidate candidate, {
    String? title,
    String? subject,
    ({int? id})? subjectChoice,
    String? description,
    String? deadline,
  }) async {
    final reviewed = title != null;
    final now = _now();
    final date = reviewed ? deadline : candidate.deadline;
    final body = reviewed ? description : candidateDescription(candidate);
    final registry = academic == null
        ? null
        : await SqliteAcademicStore.readRegistry(txn);
    final linked = subjectChoice == null
        ? registry?.match(reviewed ? subject : candidate.subject)
        : registry?.byId[subjectChoice.id];
    final timetableDeadline =
        !reviewed && candidate.deadlineSource == 'timetable';
    final intent = candidate.scheduleIntent;
    final scheduleReference = !reviewed || date == null
        ? candidate.scheduleReference
        : null;
    return SqliteTaskRepository.saveOne(
      txn,
      StoredTask(
        id: null,
        serverTaskId:
            'deterministic:$source:${candidate.root}:${candidate.variant}',
        title: title ?? candidate.title,
        subject: reviewed ? subject : candidate.subject,
        subjectId: linked?.id,
        subjectManual: subjectChoice != null,
        scheduleReference: scheduleReference,
        scheduleIntent: scheduleReference == null ? null : intent,
        description: body,
        deadline: date,
        deadlineSource: date == null
            ? null
            : timetableDeadline
            ? 'timetable'
            : reviewed
            ? 'manual'
            : candidate.deadlineSource,
        confidence: switch (candidate.confidence) {
          HomeworkConfidence.high => 1,
          HomeworkConfidence.medium => 0.6,
          HomeworkConfidence.low => 0.3,
        },
        sources: await _evidence(txn, source, chatKey, candidate),
        firstSeenAt: now,
        lastSeenAt: now,
      ),
    );
  }

  static String candidateDescription(HomeworkCandidate candidate) =>
      candidate.time == null
      ? candidate.description
      : '${candidate.description}\n\nDue time: ${candidate.time}';

  Future<List<SourceRef>> _evidence(
    Transaction txn,
    int source,
    String chatKey,
    HomeworkCandidate candidate,
  ) async {
    final refs = [
      for (final id in candidate.evidence.keys)
        SourceRef.telegram(chatId: chatKey, messageId: '$id'),
    ];
    for (final id in candidate.attachments) {
      final rows = await txn.rawQuery(
        '''
        SELECT i.message_id, c.filename, c.storage_key FROM telegram_inbox i
        JOIN collected_items c ON c.id = i.attachment_id
        WHERE i.source_id = ? AND c.id = ? AND c.storage_key IS NOT NULL
      ''',
        [source, id],
      );
      for (final row in rows) {
        final messageId = row['message_id'] as int;
        if (!candidate.evidence.containsKey(messageId)) continue;
        refs.add(
          SourceRef.website(
            siteId: 'telegram:$chatKey',
            pageKey: '$messageId:file:$id',
            origin: 'telegram_file',
            filename: row['filename'] as String?,
            viaChatId: chatKey,
            viaMessageId: '$messageId',
            attachmentId: id,
            storageKey: row['storage_key'] as String,
          ),
        );
      }
    }
    return refs;
  }
}
