import 'package:sqflite_common/sqlite_api.dart';

import '../../domain/college.dart';
import '../../domain/repositories.dart';
import '../../domain/source.dart';

class SqliteCollectedRepository implements CollectedRepository {
  SqliteCollectedRepository(this._db);

  final Database _db;

  @override
  Future<UpsertStats> upsertMessage({
    required int sourceId,
    required String messageId,
    required DateTime sentAt,
    required DateTime now,
    required String text,
    String? sender,
    String? replyTo,
    List<DetectedLink> links = const [],
    List<ResolvedFile> files = const [],
  }) async {
    var inserted = 0;
    var updated = 0;
    var unchanged = 0;
    void tally(_UpsertOutcome o) {
      switch (o) {
        case _UpsertOutcome.inserted:
          inserted++;
        case _UpsertOutcome.updated:
          updated++;
        case _UpsertOutcome.unchanged:
          unchanged++;
      }
    }

    await _db.transaction((txn) async {
      // A message with no text of its own (only a link or a file) has nothing
      // to send as a message; its link/file items carry the content.
      if (text.trim().isNotEmpty) {
        tally(await _upsertRow(
          txn,
          sourceId: sourceId,
          messageId: messageId,
          itemIndex: 0,
          kind: ItemKind.message,
          sentAt: sentAt,
          sender: sender,
          replyTo: replyTo,
          identity: text,
          values: {'text': text, 'resolve_state': ResolveState.resolved.name},
        ));
      }
      for (var i = 0; i < links.length; i++) {
        final l = links[i];
        tally(await _upsertRow(
          txn,
          sourceId: sourceId,
          messageId: messageId,
          itemIndex: i,
          kind: ItemKind.link,
          sentAt: sentAt,
          sender: sender,
          replyTo: replyTo,
          identity: l.url,
          values: {'url': l.url, 'text': null, 'resolve_state': ResolveState.unresolved.name},
        ));
      }
      for (var i = 0; i < files.length; i++) {
        final f = files[i];
        tally(await _upsertRow(
          txn,
          sourceId: sourceId,
          messageId: messageId,
          itemIndex: i,
          kind: ItemKind.file,
          sentAt: sentAt,
          sender: sender,
          replyTo: replyTo,
          identity: '${f.filename}|${f.mimeType}|${f.caption}|${f.resolveState.name}|'
              '${f.text}|${f.resolveError}|${f.storageKey}|${f.attachmentContext}|$replyTo',
          values: {
            'filename': f.filename,
            'storage_key': f.storageKey,
            'attachment_context': f.attachmentContext,
            'mime_type': f.mimeType,
            'caption': f.caption,
            'text': f.text,
            'resolve_state': f.resolveState.name,
            'resolved_at': now.millisecondsSinceEpoch,
            'resolve_error': f.resolveError,
          },
        ));
      }
    });
    return UpsertStats(inserted: inserted, updated: updated, unchanged: unchanged);
  }

  /// Inserts or updates one (source, message, kind, index) row. [identity] is
  /// compared against the same-shaped value stored last time (kept in the
  /// `resolve_error` column is NOT used for this - a dedicated in-row
  /// comparison is done via the row's own current content) to decide whether
  /// anything actually changed.
  Future<_UpsertOutcome> _upsertRow(
    Transaction txn, {
    required int sourceId,
    required String messageId,
    required int itemIndex,
    required ItemKind kind,
    required DateTime sentAt,
    required String identity,
    required Map<String, Object?> values,
    String? sender,
    String? replyTo,
  }) async {
    final existing = await txn.query(
      'collected_items',
      where: 'source_id = ? AND message_id = ? AND kind = ? AND item_index = ?',
      whereArgs: [sourceId, messageId, kind.name, itemIndex],
    );
    final common = <String, Object?>{
      'source_id': sourceId,
      'message_id': messageId,
      'item_index': itemIndex,
      'kind': kind.name,
      'sender': sender,
      'sent_at': sentAt.millisecondsSinceEpoch,
      'reply_to': replyTo,
    };
    if (existing.isEmpty) {
      await txn.insert('collected_items', {
        ...common,
        // Defaults FIRST so `values` can override them: a file row carries its
        // own resolve_error, and (Dart map literals: later keys win) putting
        // these nulls after the spread silently threw that error away.
        'resolve_error': null,
        ...values,
        'state': CollectedState.pending.name,
        'job_id': null,
        // resolved_at is deliberately still forced to NULL for every kind (as
        // before this fix): BatchInputAdapter then falls back to sent_at, which
        // keeps a file in its message's day-batch. Persisting it for files is a
        // separate batching decision.
        'resolved_at': null,
      });
      return _UpsertOutcome.inserted;
    }
    final row = existing.single;
    if (_currentIdentity(row, kind) == identity ||
        (kind == ItemKind.file && row['storage_key'] != null && values['storage_key'] == null)) {
      return _UpsertOutcome.unchanged;
    }
    await txn.update(
      'collected_items',
      {
        ...common,
        'resolve_error': null,
        ...values,
        'state': CollectedState.pending.name,
        'job_id': null,
        'resolved_at': null,
      },
      where: 'id = ?',
      whereArgs: [row['id']],
    );
    return _UpsertOutcome.updated;
  }

  static String _currentIdentity(Map<String, Object?> row, ItemKind kind) {
    switch (kind) {
      case ItemKind.message:
        return (row['text'] as String?) ?? '';
      case ItemKind.link:
        return (row['url'] as String?) ?? '';
      case ItemKind.file:
        return '${row['filename']}|${row['mime_type']}|${row['caption']}|'
            '${row['resolve_state']}|${row['text']}|${row['resolve_error']}|'
            '${row['storage_key']}|${row['attachment_context']}|${row['reply_to']}';
    }
  }

  @override
  Future<List<CollectedItem>> unresolvedForEnabledSources({
    required ItemKind kind,
    int limit = 20,
    DateTime? retryFailedBefore,
  }) async {
    final column = kind == ItemKind.link ? 'collect_links' : 'collect_files';
    final cutoffMs = retryFailedBefore?.millisecondsSinceEpoch;
    final rows = await _db.rawQuery(
      'SELECT i.* FROM collected_items i JOIN sources s ON s.id = i.source_id '
      'WHERE i.kind = ? AND s.enabled = 1 AND s.$column = 1 '
      "AND (i.resolve_state = 'unresolved'"
      "${cutoffMs != null ? " OR (i.resolve_state = 'failed' AND i.resolved_at <= ?)" : ''}) "
      "ORDER BY (i.resolve_state = 'failed') ASC, i.sent_at ASC, i.id ASC LIMIT ?",
      [
        kind.name,
        ?cutoffMs,
        limit,
      ],
    );
    return [for (final r in rows) _fromRow(r)];
  }

  @override
  Future<void> markResolved(int itemId, {required String text, required DateTime resolvedAt}) =>
      _db.update(
        'collected_items',
        {
          'text': text,
          'resolve_state': ResolveState.resolved.name,
          'resolved_at': resolvedAt.millisecondsSinceEpoch,
          'resolve_error': null,
        },
        where: 'id = ?',
        whereArgs: [itemId],
      );

  @override
  Future<void> markUnsupported(int itemId, {required String reason, required DateTime resolvedAt}) =>
      _db.update(
        'collected_items',
        {
          'resolve_state': ResolveState.unsupported.name,
          'resolved_at': resolvedAt.millisecondsSinceEpoch,
          'resolve_error': reason,
        },
        where: 'id = ?',
        whereArgs: [itemId],
      );

  @override
  Future<void> markFailed(int itemId, {required String error, required DateTime resolvedAt}) =>
      _db.update(
        'collected_items',
        {
          'resolve_state': ResolveState.failed.name,
          'resolved_at': resolvedAt.millisecondsSinceEpoch,
          'resolve_error': error,
        },
        where: 'id = ?',
        whereArgs: [itemId],
      );

  @override
  Future<List<CollectedItem>> pendingForEnabledSources() async {
    final columns = await _db.rawQuery('PRAGMA table_info(collected_items)');
    final fileAvailable = columns.any((column) => column['name'] == 'storage_key')
        ? 'i.storage_key IS NOT NULL' : '0';
    final collegeColumns = await _db.rawQuery('PRAGMA table_info(college_pages)');
    final hasCollege = collegeColumns.isNotEmpty;
    final hasDeadlineTime = collegeColumns.any((column) => column['name'] == 'deadline_time');
    final extraColumns = hasCollege
        ? ', p.url AS college_url, p.title AS college_title, p.subject AS college_subject, '
          'p.description AS college_description, p.assignment_id AS college_assignment, p.deadline AS college_deadline'
          '${hasDeadlineTime ? ', p.deadline_time AS college_deadline_time' : ''}'
        : '';
    final collegeJoin = hasCollege
        ? "LEFT JOIN college_pages p ON s.type='website' AND s.external_id=? AND p.page_key=i.message_id "
        : '';
    final collegeEligibility = hasCollege
        ? "AND (s.type != 'website' OR s.external_id != ? OR EXISTS ("
          "SELECT 1 FROM college_page_monitors pm JOIN college_monitors cm ON cm.target=pm.target "
          "WHERE pm.page_key=p.page_key AND cm.enabled=1)) "
        : '';
    final rows = await _db.rawQuery(
      'SELECT i.*$extraColumns FROM collected_items i JOIN sources s ON s.id = i.source_id '
      '$collegeJoin'
      "WHERE i.state = 'pending' AND i.resolve_state = 'resolved' AND s.enabled = 1 "
      'AND ((i.kind = ? AND s.collect_messages = 1) '
      'OR (i.kind = ? AND s.collect_links = 1) '
      'OR (i.kind = ? AND s.collect_files = 1 AND $fileAvailable)) '
      '$collegeEligibility'
      'ORDER BY i.sent_at ASC, i.id ASC',
      [if (hasCollege) collegeOrigin.host, ItemKind.message.name, ItemKind.link.name, ItemKind.file.name,
        if (hasCollege) collegeOrigin.host],
    );
    return [for (final r in rows) _fromRow(r)];
  }

  @override
  Future<void> markQueued(List<int> itemIds, int jobId) async {
    if (itemIds.isEmpty) return;
    final placeholders = List.filled(itemIds.length, '?').join(',');
    await _db.rawUpdate(
      "UPDATE collected_items SET state = 'queued', job_id = ? "
      'WHERE id IN ($placeholders)',
      [jobId, ...itemIds],
    );
  }

  @override
  Future<void> markJobProcessed(int jobId) => _db.rawUpdate(
        "UPDATE collected_items SET state = 'processed' WHERE job_id = ?",
        [jobId],
      );

  @override
  Future<Map<int, SourceCounts>> countsBySource() async {
    final rows = await _db.rawQuery(
      'SELECT source_id, state, resolve_state, COUNT(*) AS n FROM collected_items '
      'GROUP BY source_id, state, resolve_state',
    );
    final acc = <int, Map<String, int>>{};
    for (final r in rows) {
      final bucket = acc.putIfAbsent(r['source_id'] as int, () => {});
      final resolveState = r['resolve_state'] as String;
      final state = r['state'] as String;
      final key = resolveState == 'resolved' ? state : resolveState;
      bucket[key] = (bucket[key] ?? 0) + (r['n'] as int);
    }
    return {
      for (final e in acc.entries)
        e.key: SourceCounts(
          pending: e.value['pending'] ?? 0,
          queued: e.value['queued'] ?? 0,
          processed: e.value['processed'] ?? 0,
          unresolved: e.value['unresolved'] ?? 0,
          unsupported: e.value['unsupported'] ?? 0,
          failed: e.value['failed'] ?? 0,
        ),
    };
  }

  static CollectedItem _fromRow(Map<String, Object?> r) {
    final resolved = r['resolved_at'];
    return CollectedItem(
      id: r['id'] as int,
      sourceId: r['source_id'] as int,
      messageId: r['message_id'] as String,
      itemIndex: r['item_index'] as int,
      kind: ItemKind.parse(r['kind'])!,
      sender: r['sender'] as String?,
      sentAt: DateTime.fromMillisecondsSinceEpoch(r['sent_at'] as int),
      replyTo: r['reply_to'] as String?,
      url: r['url'] as String?,
      filename: r['filename'] as String?,
      storageKey: r['storage_key'] as String?,
      attachmentContext: r['attachment_context'] as String?,
      collegePageUrl: r['college_url'] as String?,
      collegeAssignment: r['college_assignment'] is String ? CollegeAssignment(
        r['college_assignment'] as String, r['college_title'] as String,
        r['college_subject'] as String?, r['college_description'] as String, r['college_deadline'] as String?,
        deadlineTime: r['college_deadline_time'] as String?,
      ) : null,
      mimeType: r['mime_type'] as String?,
      caption: r['caption'] as String?,
      text: r['text'] as String?,
      resolveState: ResolveState.parse(r['resolve_state'])!,
      resolvedAt: resolved == null ? null : DateTime.fromMillisecondsSinceEpoch(resolved as int),
      resolveError: r['resolve_error'] as String?,
      state: CollectedState.parse(r['state'])!,
      jobId: r['job_id'] as int?,
    );
  }
}

enum _UpsertOutcome { inserted, updated, unchanged }
