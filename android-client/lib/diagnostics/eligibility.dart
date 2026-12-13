import 'package:sqflite_common/sqlite_api.dart';

import '../domain/college.dart';
import '../domain/repositories.dart';

/// Why one collected item is (not) part of the next batch.
class ItemEligibility {
  const ItemEligibility({
    required this.itemId,
    required this.sourceId,
    required this.kind,
    required this.reason,
    required this.explainerEligible,
    this.detail,
  });

  final int itemId;
  final int sourceId;
  final String kind;

  /// One of [EligibilityReason].
  final String reason;

  /// True when the explainer thinks the repository would hand this item to the
  /// batch planner.
  final bool explainerEligible;
  final String? detail;

  Map<String, Object?> toJson() => {
        'item_id': itemId,
        'source_id': sourceId,
        'kind': kind,
        'reason': reason,
        if (detail != null) 'detail': detail,
      };
}

abstract final class EligibilityReason {
  static const eligible = 'eligible';
  static const eligibleButNoText = 'eligible_but_no_text';
  static const sourceMissing = 'source_missing';
  static const sourceDisabled = 'source_disabled';
  static const contentTypeOff = 'content_type_off';
  static const alreadyQueued = 'already_queued';
  static const alreadyProcessed = 'already_processed';
  static const notResolvedPrefix = 'not_resolved_';
}

class EligibilityReport {
  const EligibilityReport({
    required this.items,
    required this.reasonCounts,
    required this.onlyExplainer,
    required this.onlyRepository,
  });

  final List<ItemEligibility> items;
  final Map<String, int> reasonCounts;

  /// Item ids the explainer calls eligible but the repository did not return.
  final List<int> onlyExplainer;

  /// Item ids the repository returned but the explainer does not call eligible.
  final List<int> onlyRepository;

  /// True when the explanation matches what the repository really does.
  bool get consistent => onlyExplainer.isEmpty && onlyRepository.isEmpty;
}

/// Explains every collected item's batching eligibility using the same rules as
/// `SqliteCollectedRepository.pendingForEnabledSources` (read from its SQL), then
/// CROSS-CHECKS against the repository's real answer. A mismatch is reported in
/// [EligibilityReport.onlyExplainer] / [EligibilityReport.onlyRepository] so a
/// wrong explanation can never pass silently.
Future<EligibilityReport> explainEligibility(
  Database db,
  CollectedRepository repository, {
  int? sourceId,
}) async {
  final columns = await db.rawQuery('PRAGMA table_info(collected_items)');
  final noFile = columns.any((column) => column['name'] == 'storage_key')
      ? '(i.storage_key IS NULL)' : '1';
  final hasCollege = (await db.rawQuery('PRAGMA table_info(college_pages)')).isNotEmpty;
  final collegeEnabled = hasCollege
      ? "(s.type != 'website' OR s.external_id != ? OR EXISTS ("
        "SELECT 1 FROM college_page_monitors pm JOIN college_monitors cm ON cm.target=pm.target "
        "WHERE pm.page_key=i.message_id AND cm.enabled=1))"
      : '1';
  final rows = await db.rawQuery(
    'SELECT i.id AS id, i.source_id AS source_id, i.kind AS kind, i.state AS state, '
    'i.resolve_state AS resolve_state, i.resolve_error AS resolve_error, '
    '$noFile AS no_file, (i.text IS NULL) AS no_text, s.id AS sid, s.enabled AS enabled, '
    's.collect_messages AS cm, s.collect_links AS cl, s.collect_files AS cf, $collegeEnabled AS selected '
    'FROM collected_items i LEFT JOIN sources s ON s.id = i.source_id '
    '${sourceId == null ? '' : 'WHERE i.source_id = ?'} ORDER BY i.id',
    [if (hasCollege) collegeOrigin.host, ?sourceId],
  );

  final items = <ItemEligibility>[];
  for (final r in rows) {
    final id = r['id']! as int;
    final src = r['source_id']! as int;
    final kind = r['kind']! as String;
    final state = r['state']! as String;
    final resolve = r['resolve_state']! as String;
    String reason;
    String? detail;
    var eligible = false;
    if (r['sid'] == null) {
      reason = EligibilityReason.sourceMissing;
    } else if (r['enabled'] != 1) {
      reason = EligibilityReason.sourceDisabled;
    } else if (r['selected'] != 1) {
      reason = 'college_selection_disabled';
    } else if (!_toggleOn(kind, r)) {
      reason = EligibilityReason.contentTypeOff;
      detail = 'collect_${kind}s is off for this source';
    } else if (state == 'queued') {
      reason = EligibilityReason.alreadyQueued;
    } else if (state == 'processed') {
      reason = EligibilityReason.alreadyProcessed;
    } else if (resolve != 'resolved') {
      reason = '${EligibilityReason.notResolvedPrefix}$resolve';
      detail = r['resolve_error'] == null ? 'no resolve_error stored' : 'has resolve_error';
    } else if (kind == 'file' && r['no_file'] == 1) {
      reason = 'original_file_unavailable';
      detail = 'Re-import the original export to store the attachment.';
    } else if (kind != 'file' && r['no_text'] == 1) {
      reason = EligibilityReason.eligibleButNoText;
      detail = 'the repository returns it but the batch adapter skips it (no text)';
      eligible = true;
    } else {
      reason = EligibilityReason.eligible;
      eligible = true;
    }
    items.add(ItemEligibility(
      itemId: id,
      sourceId: src,
      kind: kind,
      reason: reason,
      explainerEligible: eligible,
      detail: detail,
    ));
  }

  final counts = <String, int>{};
  for (final i in items) {
    counts[i.reason] = (counts[i.reason] ?? 0) + 1;
  }

  final repoIds = <int>{
    for (final i in await repository.pendingForEnabledSources())
      if (i.id != null && (sourceId == null || i.sourceId == sourceId)) i.id!,
  };
  final explainerIds = {for (final i in items) if (i.explainerEligible) i.itemId};
  return EligibilityReport(
    items: items,
    reasonCounts: counts,
    onlyExplainer: (explainerIds.difference(repoIds).toList()..sort()),
    onlyRepository: (repoIds.difference(explainerIds).toList()..sort()),
  );
}

bool _toggleOn(String kind, Map<String, Object?> r) => switch (kind) {
      'message' => r['cm'] == 1,
      'link' => r['cl'] == 1,
      'file' => r['cf'] == 1,
      _ => false,
    };
