import 'dart:convert';

import 'package:sqflite_common/sqlite_api.dart';

import '../../domain/repositories.dart';
import '../../domain/telegram_inbox.dart';

class SqliteTelegramInbox {
  SqliteTelegramInbox(this._db, this._sources);

  final Database _db;
  final SourceRepository _sources;

  /// A portable, explicit allowlist for manual recovery of monitoring settings.
  Future<int?> attachmentLimit(int source) async {
    final rows = await _db.query('kv', where: 'key=?', whereArgs: ['telegram_attachment_limit:$source']);
    return int.tryParse(rows.firstOrNull?['value'] as String? ?? '');
  }

  Future<void> setAttachmentLimit(int source, int bytes) => _db.insert('kv',
    {'key': 'telegram_attachment_limit:$source', 'value': '$bytes'},
    conflictAlgorithm: ConflictAlgorithm.replace);

  Future<DateTime?> historyStart(int account) => readHistoryStart(_db, account);

  static Future<DateTime?> readHistoryStart(DatabaseExecutor db, int account) async {
    final rows = await db.query('kv', where: 'key = ?', whereArgs: ['telegram_history_start:$account']);
    return DateTime.tryParse(rows.firstOrNull?['value'] as String? ?? '');
  }

  Future<void> setHistoryStart(int account, DateTime? date) async {
    final key = 'telegram_history_start:$account';
    if (date == null) {
      await _db.delete('kv', where: 'key = ?', whereArgs: [key]);
    } else {
      await _db.insert('kv', {'key': key, 'value': date.toIso8601String()},
        conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<Map<int, int>> historicalAccounts(int? active) async => {
    for (final row in await _db.rawQuery("""
      SELECT c.account_id, COUNT(i.message_id) AS count FROM telegram_chat_sync c
      JOIN telegram_inbox i USING(source_id)
      WHERE c.account_id > 0 AND c.account_id <> ?
      GROUP BY c.account_id ORDER BY MAX(i.sent_at) DESC
    """, [active ?? 0]))
      row['account_id'] as int: row['count'] as int,
  };

  /// Retain evidence referenced by homework. Diagnostic databases are separate.
  Future<int> clearHistoricalMessages(int account) => _db.transaction((txn) async {
    if (account <= 0) return 0;
    final removed = await txn.rawDelete("""
      DELETE FROM telegram_inbox AS i WHERE EXISTS (
        SELECT 1 FROM telegram_chat_sync c JOIN sources s ON s.id=c.source_id
        WHERE c.source_id=i.source_id AND c.account_id=?
          AND NOT EXISTS (
            SELECT 1 FROM task_sources e WHERE e.chat_id=s.external_id
              AND e.message_id=CAST(i.message_id AS TEXT)
          )
      )
    """, [account]);
    await txn.rawDelete("""
      DELETE FROM telegram_detection_candidates WHERE task_id IS NULL
        AND source_id IN (SELECT source_id FROM telegram_chat_sync WHERE account_id=?)
    """, [account]);
    await txn.rawDelete("""
      DELETE FROM telegram_detection_queue WHERE source_id IN (
        SELECT source_id FROM telegram_chat_sync WHERE account_id=?)
    """, [account]);
    return removed;
  });

  Future<String> exportMonitorSettings() async {
    final rows = await _db.rawQuery('''
SELECT t.account_id, t.chat_id, s.display_name, s.enabled, s.collect_files
FROM telegram_chat_sync t JOIN sources s ON s.id=t.source_id
ORDER BY t.account_id, s.display_name COLLATE NOCASE, t.chat_id
''');
    return const JsonEncoder.withIndent('  ').convert({
      'version': 1,
      'telegram_monitors': [
        for (final row in rows)
          {
            'account_id': row['account_id'],
            'chat_id': row['chat_id'],
            'title': row['display_name'],
            'enabled': row['enabled'] == 1,
            'download_attachments': row['collect_files'] == 1,
          },
      ],
    });
  }

  Future<List<TelegramMonitor>> monitors(int account) async {
    final rows = await _db.rawQuery(
      '''
SELECT t.*, s.display_name, s.enabled, s.collect_files,
  (SELECT COUNT(*) FROM telegram_inbox i WHERE i.source_id=t.source_id) AS count
FROM telegram_chat_sync t JOIN sources s ON s.id=t.source_id
WHERE t.account_id=? ORDER BY s.display_name COLLATE NOCASE
''',
      [account],
    );
    return rows
        .map(
          (r) => TelegramMonitor(
            sourceId: r['source_id'] as int,
            chatId: r['chat_id'] as int,
            title: r['display_name'] as String,
            enabled: r['enabled'] == 1,
            downloadFiles: r['collect_files'] == 1,
            newestId: r['newest_id'] as int,
            scanHead: r['scan_head'] as int,
            scanFrom: r['scan_from'] as int,
            count: r['count'] as int,
            lastSynced: switch (r['last_synced']) {
              final int time => DateTime.fromMillisecondsSinceEpoch(time),
              _ => null,
            },
            error: r['error'] as String?,
          ),
        )
        .toList();
  }

  Future<void> select(int account, int chat, String title, bool enabled) async {
    final source = await _sources.upsert(
      type: 'telegram_native',
      externalId: 'tdlib:$account:$chat',
      displayName: title,
      now: DateTime.now(),
    );
    final id = source.source.id!;
    await _db.insert('telegram_chat_sync', {
      'source_id': id,
      'account_id': account,
      'chat_id': chat,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await _sources.setEnabled(id, enabled);
  }

  Future<void> downloadFiles(int sourceId, bool enabled) =>
      _sources.setContentTypes(sourceId, files: enabled);

  Future<void> checkpoint(
    int sourceId, {
    required int head,
    required int from,
  }) => _db.update(
    'telegram_chat_sync',
    {'scan_head': head, 'scan_from': from},
    where: 'source_id=?',
    whereArgs: [sourceId],
  );

  Future<void> finish(int sourceId, int newest, DateTime now) => _db.update(
    'telegram_chat_sync',
    {
      'newest_id': newest,
      'scan_head': 0,
      'scan_from': 0,
      'last_synced': now.millisecondsSinceEpoch,
      'error': null,
    },
    where: 'source_id=?',
    whereArgs: [sourceId],
  );

  Future<void> error(int sourceId, String message) => _db.update(
    'telegram_chat_sync',
    {'error': message},
    where: 'source_id=?',
    whereArgs: [sourceId],
  );

  Future<void> queueChange(
    int sourceId,
    int messageId, {
    bool deleted = false,
  }) => _db.rawInsert(
    '''
INSERT INTO telegram_changes(source_id, message_id, deleted) VALUES (?, ?, ?)
ON CONFLICT(source_id, message_id) DO UPDATE
SET revision=revision+1, deleted=MAX(deleted, excluded.deleted)
''',
    [sourceId, messageId, deleted ? 1 : 0],
  );

  Future<List<TelegramChange>> changes(int sourceId) async => [
    for (final row in await _db.query(
      'telegram_changes',
      where: 'source_id=?',
      whereArgs: [sourceId],
      orderBy: 'message_id',
      limit: 100,
    ))
      (
        messageId: row['message_id'] as int,
        revision: row['revision'] as int,
        deleted: row['deleted'] == 1,
      ),
  ];

  Future<void> acknowledge(int sourceId, TelegramChange change) => _db.delete(
    'telegram_changes',
    where: 'source_id=? AND message_id=? AND revision=?',
    whereArgs: [sourceId, change.messageId, change.revision],
  );

  Future<void> remove(int sourceId, int messageId) => _db.delete(
    'telegram_inbox',
    where: 'source_id=? AND message_id=?',
    whereArgs: [sourceId, messageId],
  );

  Future<List<int>> filesToRetry(int sourceId) async => [
    for (final row in await _db.rawQuery(
      '''
SELECT m.message_id FROM telegram_inbox m JOIN collected_items i ON i.id=m.attachment_id
WHERE m.source_id=? AND i.storage_key IS NULL AND i.resolve_state IN ('unresolved','failed')
ORDER BY COALESCE(i.resolved_at, 0), m.sent_at DESC
''',
      [sourceId],
    ))
      row['message_id'] as int,
  ];

  Future<String?> retainedKey(
    int sourceId,
    NativeTelegramMessage message,
  ) async {
    final rows = await _db.rawQuery(
      '''
SELECT i.storage_key FROM telegram_inbox m JOIN collected_items i ON i.id=m.attachment_id
WHERE m.source_id=? AND m.message_id=? AND m.asset_key=?
''',
      [sourceId, message.id, message.attachment?.key],
    );
    return rows.firstOrNull?['storage_key'] as String?;
  }

  Future<bool> retainAttachment({
    required int sourceId,
    required int messageId,
    required int attachmentId,
    required String assetKey,
    required String storageKey,
  }) async {
    final changed = await _db.rawUpdate(
      '''
UPDATE collected_items SET storage_key=?, resolve_state='resolved', resolve_error=NULL, resolved_at=?
WHERE id=? AND EXISTS (
  SELECT 1 FROM telegram_inbox
  WHERE source_id=? AND message_id=? AND attachment_id=? AND asset_key=?
)
''',
      [
        storageKey,
        DateTime.now().millisecondsSinceEpoch,
        attachmentId,
        sourceId,
        messageId,
        attachmentId,
        assetKey,
      ],
    );
    return changed == 1;
  }

  Future<bool> alreadyCollected(
    int sourceId,
    NativeTelegramMessage message,
  ) async {
    final rows = await _db.query(
      'telegram_inbox',
      columns: ['body', 'sent_at', 'edited_at', 'reply_to', 'asset_key'],
      where: 'source_id=? AND message_id=?',
      whereArgs: [sourceId, message.id],
    );
    final row = rows.firstOrNull;
    return row != null &&
        row['edited_at'] == message.edited &&
        row['sent_at'] == message.sent * 1000 &&
        row['body'] == message.text &&
        row['reply_to'] == message.replyTo &&
        row['asset_key'] == message.attachment?.key;
  }

  Future<void> put(
    int sourceId,
    NativeTelegramMessage message, {
    String? storageKey,
    String? fileStatus,
    String? fileState,
    bool attempted = false,
  }) async {
    await _db.transaction((db) async {
      final previous = (await db.query(
        'telegram_inbox',
        where: 'source_id=? AND message_id=?',
        whereArgs: [sourceId, message.id],
      )).firstOrNull;
      if ((previous?['edited_at'] as int? ?? 0) > message.edited) return;
      int? attachmentId;
      if (message.attachment case final file?) {
        final existing = previous != null && previous['asset_key'] == file.key
            ? previous['attachment_id'] as int?
            : null;
        final values = <String, Object?>{
          'source_id': sourceId,
          'message_id': '${message.id}',
          'kind': 'file',
          'sent_at': message.sent * 1000,
          'reply_to': message.replyTo?.toString(),
          'filename': file.filename,
          'mime_type': file.mimeType,
          'caption': message.text.isEmpty ? null : message.text,
          'storage_key': storageKey,
          'resolve_error': fileStatus,
          'resolve_state': fileState ?? 'unresolved',
          if (attempted) 'resolved_at': DateTime.now().millisecondsSinceEpoch,
        };
        if (existing != null) {
          attachmentId = existing;
          await db.update(
            'collected_items',
            values,
            where: 'id=?',
            whereArgs: [existing],
          );
        } else {
          final nextIndex =
              (await db.rawQuery(
                    'SELECT COALESCE(MAX(item_index)+1,0) AS next FROM collected_items '
                    "WHERE source_id=? AND message_id=? AND kind='file'",
                    [sourceId, '${message.id}'],
                  )).single['next']
                  as int;
          attachmentId = await db.insert('collected_items', {
            ...values,
            'item_index': nextIndex,
          });
        }
      }
      final values = {
        'source_id': sourceId,
        'message_id': message.id,
        'sent_at': message.sent * 1000,
        'edited_at': message.edited,
        'body': message.text,
        'reply_to': message.replyTo,
        'reply_context': message.replyContext,
        'attachment_id': attachmentId,
        'asset_key': message.attachment?.key,
      };
      if (previous == null) {
        await db.insert('telegram_inbox', values);
      } else if (values.entries.any(
        (entry) => previous[entry.key] != entry.value,
      )) {
        await db.update(
          'telegram_inbox',
          values,
          where: 'source_id=? AND message_id=?',
          whereArgs: [sourceId, message.id],
        );
      }
    });
  }

  Future<List<InboxMessage>> messages({
    int? account,
    int? sourceId,
    int offset = 0,
    DateTime? start,
    DateTime? endExclusive,
    bool filesOnly = false,
    bool homeworkOnly = false,
    bool includeImports = true,
  }) async {
    final rows = await _db.rawQuery(
      '''
WITH desktop AS (
  SELECT i.source_id, i.message_id, MAX(i.sent_at) AS sent_at,
    MAX(CASE WHEN i.kind='message' THEN i.text END) AS body,
    MAX(i.reply_to) AS reply_to
  FROM collected_items i JOIN sources s ON s.id=i.source_id
  WHERE ?=1 AND s.type='telegram' AND i.kind IN ('message','file')
  GROUP BY i.source_id, i.message_id
), inbox AS (
  SELECT d.source_id,d.message_id,d.sent_at,d.body,d.reply_to,
    p.text AS reply_context,0 AS edited_at,NULL AS attachment_id,0 AS native
  FROM desktop d LEFT JOIN collected_items p ON p.source_id=d.source_id
    AND p.message_id=d.reply_to AND p.kind='message'
  UNION ALL
  SELECT m.source_id,CAST(m.message_id AS TEXT),m.sent_at,m.body,CAST(m.reply_to AS TEXT),
    COALESCE(p.body,m.reply_context),m.edited_at,m.attachment_id,1
  FROM telegram_inbox m JOIN telegram_chat_sync t ON t.source_id=m.source_id
  LEFT JOIN telegram_inbox p ON p.source_id=m.source_id AND p.message_id=m.reply_to
  WHERE t.account_id=?
)
SELECT i.*,s.external_id,s.display_name FROM inbox i JOIN sources s ON s.id=i.source_id
WHERE (?=0 OR i.source_id=?)
 AND i.sent_at>=? AND i.sent_at<?
 AND (?=0 OR i.attachment_id IS NOT NULL OR
    (i.native=0 AND EXISTS (SELECT 1 FROM collected_items f
      WHERE f.source_id=i.source_id AND f.message_id=i.message_id AND f.kind='file')))
 AND (?=0 OR EXISTS (SELECT 1 FROM task_sources e WHERE e.source_type='telegram'
    AND e.chat_id=s.external_id AND e.message_id=i.message_id))
 ORDER BY i.sent_at DESC,i.source_id,i.message_id
LIMIT 50 OFFSET ?
''',
      [
        includeImports ? 1 : 0, account ?? 0, sourceId ?? 0, sourceId ?? 0,
        start?.millisecondsSinceEpoch ?? -8640000000000000,
        endExclusive?.millisecondsSinceEpoch ?? 8640000000000000,
        filesOnly ? 1 : 0, homeworkOnly ? 1 : 0, offset,
      ],
    );
    final messages = <InboxMessage>[];
    for (final row in rows) {
      final id = row['source_id'] as int;
      final messageId = row['message_id'] as String;
      final native = row['native'] == 1;
      final attachmentId = row['attachment_id'];
      final attachments = native && attachmentId == null
          ? const <Map<String, Object?>>[]
          : await _db.query(
              'collected_items',
              where: native
                  ? 'id=?'
                  : "source_id=? AND message_id=? AND kind='file'",
              whereArgs: native ? [attachmentId!] : [id, messageId],
              orderBy: 'item_index',
            );
      messages.add(
        InboxMessage(
          sourceId: id,
          chatKey: row['external_id'] as String,
          chatTitle: row['display_name'] as String,
          messageId: messageId,
          sentAt: DateTime.fromMillisecondsSinceEpoch(row['sent_at'] as int),
          edited: row['edited_at'] != 0,
          text: row['body'] as String? ?? '',
          replyTo: row['reply_to'] as String?,
          replyContext: row['reply_context'] as String?,
          attachments: [
            for (final a in attachments)
              InboxAttachment(
                a['id'] as int,
                a['filename'] as String? ?? 'Attachment',
                a['mime_type'] as String?,
                a['storage_key'] as String?,
                a['resolve_error'] as String?,
              ),
          ],
        ),
      );
    }
    return messages;
  }
}
