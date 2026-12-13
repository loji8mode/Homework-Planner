import '../../diagnostics/eligibility.dart';
import '../../diagnostics/diag_event.dart';
import '../../domain/source.dart';
import '../args.dart';
import '../context.dart';
import '../runner.dart';

const _onOff = ['on', 'off'];

List<CommandSpec> sourceCommands() => [
      CommandSpec('sources list', 'List sources (chats) with toggles and item counts', _list,
          examples: const ['sources list']),
      CommandSpec('sources show', 'Show one source in detail', _show,
          positionals: const ['ID'], requiredPositionals: 1, examples: const ['sources show 3']),
      CommandSpec('sources enable', 'Enable a source (batches may include it)', _enable,
          db: DbAccess.write,
          positionals: const ['ID'],
          requiredPositionals: 1,
          examples: const ['sources enable 3']),
      CommandSpec('sources disable', 'Disable a source (its data is kept, never deleted)', _disable,
          db: DbAccess.write,
          positionals: const ['ID'],
          requiredPositionals: 1,
          examples: const ['sources disable 3']),
      CommandSpec('sources set', 'Set the messages / links / files toggles independently', _set,
          db: DbAccess.write,
          positionals: const ['ID'],
          requiredPositionals: 1,
          options: const [
            OptionSpec('messages', valueName: 'on|off', allowed: _onOff, help: 'collect messages'),
            OptionSpec('links', valueName: 'on|off', allowed: _onOff, help: 'collect links'),
            OptionSpec('files', valueName: 'on|off', allowed: _onOff, help: 'collect files'),
          ],
          description: 'Turning a toggle off never deletes collected data; it only stops that kind from '
              'being resolved and batched.',
          examples: const ['sources set 3 --files on --links off']),
      CommandSpec('sources effective', 'What the next batch will use, per source', _effective,
          positionals: const ['ID'], examples: const ['sources effective', 'sources effective 3']),
      CommandSpec('items list', 'List collected items (no message text)', _itemsList,
          options: const [
            OptionSpec('source', valueName: 'ID', help: 'only this source'),
            OptionSpec('kind', valueName: 'KIND', allowed: ['message', 'link', 'file']),
            OptionSpec('resolve', valueName: 'STATE', allowed: ['unresolved', 'resolved', 'unsupported', 'failed']),
            OptionSpec('state', valueName: 'STATE', allowed: ['pending', 'queued', 'processed']),
            OptionSpec('limit', valueName: 'N', help: 'default 50'),
          ],
          examples: const ['items list --kind file', 'items list --resolve failed']),
      CommandSpec('items show', 'Inspect one collected item (secrets and text are never printed)', _itemShow,
          positionals: const ['ITEM_ID'],
          requiredPositionals: 1,
          options: const [OptionSpec('names', flag: true, help: 'show the file name')],
          examples: const ['items show 42']),
      CommandSpec('items explain', 'Why each item is (not) part of the next batch',
          _itemsExplain,
          options: const [OptionSpec('source', valueName: 'ID', help: 'only this source')],
          description: 'The explanation is cross-checked against the repository; a disagreement is reported '
              'as explainer_divergence instead of being hidden.',
          examples: const ['items explain', 'items explain --source 3']),
    ];

Future<MonitoredSource> _need(CliContext c, int id) async {
  final all = await c.sources.all();
  for (final s in all) {
    if (s.id == id) return s;
  }
  throw CliError('No source with id $id. Run `sources list`.', exitCode: ExitCode.usage, code: DiagCode.usageError);
}

Map<String, Object?> _sourceJson(MonitoredSource s, SourceCounts? n, {required bool names}) => {
      'id': s.id,
      'type': s.type,
      'kind': s.kind,
      'enabled': s.enabled,
      'collect_messages': s.collectMessages,
      'collect_links': s.collectLinks,
      'collect_files': s.collectFiles,
      'last_imported_at': s.lastImportedAt?.toIso8601String(),
      'external_id': s.externalId,
      if (names) 'display_name': s.displayName,
      if (n != null)
        'counts': {
          'pending': n.pending,
          'queued': n.queued,
          'processed': n.processed,
          'unresolved': n.unresolved,
          'unsupported': n.unsupported,
          'failed': n.failed,
        },
    };

Future<int> _list(CliInvocation inv) async {
  final c = inv.context;
  final all = await c.sources.all();
  final counts = await c.collected.countsBySource();
  inv.out.table(
    ['id', 'kind', 'enabled', 'msgs', 'links', 'files', 'pend', 'queued', 'done', 'unres', 'unsup', 'fail', 'name'],
    [
      for (final s in all)
        [
          s.id,
          s.kind ?? '-',
          s.enabled ? 'yes' : 'no',
          s.collectMessages ? 'on' : 'off',
          s.collectLinks ? 'on' : 'off',
          s.collectFiles ? 'on' : 'off',
          counts[s.id]?.pending ?? 0,
          counts[s.id]?.queued ?? 0,
          counts[s.id]?.processed ?? 0,
          counts[s.id]?.unresolved ?? 0,
          counts[s.id]?.unsupported ?? 0,
          counts[s.id]?.failed ?? 0,
          s.displayName,
        ],
    ],
  );
  inv.out.set('sources', [for (final s in all) _sourceJson(s, counts[s.id], names: false)]);
  return ExitCode.ok;
}

Future<int> _show(CliInvocation inv) async {
  final c = inv.context;
  final s = await _need(c, inv.positionalInt(0, 'ID'));
  final n = (await c.collected.countsBySource())[s.id];
  final o = inv.out;
  o.kv('id', s.id);
  o.kv('type', s.type);
  o.kv('kind', s.kind ?? '-');
  o.kv('external_id', s.externalId);
  o.kv('name', s.displayName);
  o.kv('enabled', s.enabled);
  o.kv('collect_messages', s.collectMessages);
  o.kv('collect_links', s.collectLinks);
  o.kv('collect_files', s.collectFiles);
  o.kv('last_imported_at', s.lastImportedAt?.toIso8601String() ?? '-');
  if (n != null) {
    o.kv('counts', 'pending ${n.pending}, queued ${n.queued}, processed ${n.processed}, '
        'unresolved ${n.unresolved}, unsupported ${n.unsupported}, failed ${n.failed}');
  }
  return ExitCode.ok;
}

Future<int> _enable(CliInvocation inv) async {
  final c = inv.context;
  final s = await _need(c, inv.positionalInt(0, 'ID'));
  await c.sources.setEnabled(s.id!, true);
  inv.out.say('Source ${s.id} enabled.');
  return ExitCode.ok;
}

Future<int> _disable(CliInvocation inv) async {
  final c = inv.context;
  final s = await _need(c, inv.positionalInt(0, 'ID'));
  await c.sources.setEnabled(s.id!, false);
  inv.out.say('Source ${s.id} disabled. Collected data was kept.');
  return ExitCode.ok;
}

Future<int> _set(CliInvocation inv) async {
  final c = inv.context;
  final s = await _need(c, inv.positionalInt(0, 'ID'));
  final m = inv.args.onOff('messages');
  final l = inv.args.onOff('links');
  final f = inv.args.onOff('files');
  if (m == null && l == null && f == null) {
    throw UsageError('Give at least one of --messages, --links, --files (on|off).');
  }
  await c.sources.setContentTypes(s.id!, messages: m, links: l, files: f);
  final after = await _need(c, s.id!);
  inv.out.kv('collect_messages', after.collectMessages);
  inv.out.kv('collect_links', after.collectLinks);
  inv.out.kv('collect_files', after.collectFiles);
  inv.out.say('Collected data was not touched.');
  return ExitCode.ok;
}

Future<int> _effective(CliInvocation inv) async {
  final c = inv.context;
  final only = inv.args.positionals.isEmpty ? null : inv.positionalInt(0, 'ID');
  final all = (await c.sources.all()).where((s) => only == null || s.id == only).toList();
  if (only != null && all.isEmpty) throw CliError('No source with id $only.', exitCode: ExitCode.usage);
  final settings = await c.loadSettings();
  final report = await explainEligibility(c.db, c.collected, sourceId: only);
  final o = inv.out;
  o.kv('batch_byte_budget', settings.batchByteBudget);
  o.say();
  final rows = <List<Object?>>[];
  final detail = <Map<String, Object?>>[];
  for (final s in all) {
    final mine = report.items.where((i) => i.sourceId == s.id);
    int n(String kind) => mine.where((i) => i.kind == kind && i.explainerEligible).length;
    rows.add([
      s.id,
      s.enabled ? 'yes' : 'NO',
      s.collectMessages ? 'on' : 'OFF',
      s.collectLinks ? 'on' : 'OFF',
      s.collectFiles ? 'on' : 'OFF',
      n('message'),
      n('link'),
      n('file'),
    ]);
    detail.add({
      'id': s.id,
      'enabled': s.enabled,
      'messages_eligible': n('message'),
      'links_eligible': n('link'),
      'files_eligible': n('file'),
    });
  }
  o.table(['id', 'enabled', 'msgs', 'links', 'files', 'msg ready', 'link ready', 'file ready'], rows);
  o.set('effective', detail);
  o.say('\n"ready" = would be handed to the batch planner right now. See `items explain` for the reasons.');
  if (!report.consistent) {
    c.diag.error(DiagStage.batchEligibility, 'effective', 'explainer disagrees with the repository',
        errorCode: DiagCode.explainerDivergence,
        data: {'only_explainer': report.onlyExplainer, 'only_repository': report.onlyRepository});
    return ExitCode.problems;
  }
  return ExitCode.ok;
}

Future<int> _itemsList(CliInvocation inv) async {
  final c = inv.context;
  final where = <String>[];
  final args = <Object?>[];
  void add(String col, String? v) {
    if (v != null) {
      where.add('$col = ?');
      args.add(v);
    }
  }

  final src = inv.args.integer('source');
  if (src != null) {
    where.add('source_id = ?');
    args.add(src);
  }
  add('kind', inv.args.str('kind'));
  add('resolve_state', inv.args.str('resolve'));
  add('state', inv.args.str('state'));
  final limit = inv.args.integer('limit') ?? 50;
  final rows = await c.db.rawQuery(
    'SELECT id, source_id, message_id, item_index, kind, resolve_state, state, job_id, sent_at, '
    'LENGTH(text) AS text_len, resolve_error IS NOT NULL AS has_err FROM collected_items '
    '${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'} ORDER BY id DESC LIMIT ?',
    [...args, limit],
  );
  inv.out.table(
    ['item', 'src', 'msg', 'idx', 'kind', 'resolve', 'state', 'job', 'sent', 'text chars', 'err?'],
    [
      for (final r in rows)
        [
          r['id'],
          r['source_id'],
          r['message_id'],
          r['item_index'],
          r['kind'],
          r['resolve_state'],
          r['state'],
          r['job_id'] ?? '-',
          DateTime.fromMillisecondsSinceEpoch(r['sent_at']! as int).toIso8601String().substring(0, 16),
          r['text_len'] ?? 0,
          r['has_err'] == 1 ? 'yes' : 'no',
        ],
    ],
  );
  inv.out.set('items', rows.map((r) => Map<String, Object?>.from(r)).toList());
  inv.out.say('\n${rows.length} row(s) (limit $limit)');
  return ExitCode.ok;
}

Future<int> _itemShow(CliInvocation inv) async {
  final c = inv.context;
  final id = inv.positionalInt(0, 'ITEM_ID');
  final rows = await c.db.query('collected_items', where: 'id = ?', whereArgs: [id]);
  if (rows.isEmpty) throw CliError('No collected item with id $id.', exitCode: ExitCode.usage);
  final r = rows.first;
  final o = inv.out;
  final names = inv.args.flag('names');
  o.kv('id', r['id']);
  o.kv('source_id', r['source_id']);
  o.kv('message_id', r['message_id']);
  o.kv('item_index', r['item_index']);
  o.kv('kind', r['kind']);
  o.kv('sent_at', DateTime.fromMillisecondsSinceEpoch(r['sent_at']! as int).toIso8601String());
  o.kv('resolve_state', r['resolve_state']);
  o.kv('resolved_at', r['resolved_at'] == null
      ? 'NULL'
      : DateTime.fromMillisecondsSinceEpoch(r['resolved_at']! as int).toIso8601String());
  o.kv('resolve_error', r['resolve_error'] ?? 'NULL');
  o.kv('state', r['state']);
  o.kv('job_id', r['job_id'] ?? 'NULL');
  o.kv('mime_type', r['mime_type'] ?? '-');
  if (r['filename'] != null) o.kv('file', names ? r['filename'] : '(hidden, use --names)');
  if (r['url'] != null) o.kv('url_host', Uri.tryParse('${r['url']}')?.host ?? '?');
  final text = r['text'] as String?;
  o.kv('text_chars', text?.length ?? 0, label: 'text length (chars)');
  o.say('(message and document text is never printed)');
  final rep = await explainEligibility(c.db, c.collected);
  final mine = rep.items.where((i) => i.itemId == id);
  if (mine.isNotEmpty) {
    o.kv('batching', mine.first.reason + (mine.first.detail == null ? '' : ' - ${mine.first.detail}'));
  }
  return ExitCode.ok;
}

Future<int> _itemsExplain(CliInvocation inv) async {
  final c = inv.context;
  final src = inv.args.integer('source');
  final rep = await explainEligibility(c.db, c.collected, sourceId: src);
  final o = inv.out;
  o.section('Eligibility for the next batch');
  o.table(['reason', 'items'], [for (final e in rep.reasonCounts.entries) [e.key, e.value]]);
  o.set('reason_counts', rep.reasonCounts);
  o.set('items', [for (final i in rep.items) i.toJson()]);
  c.diag.info(DiagStage.batchEligibility, 'explain', 'eligibility explained for ${rep.items.length} item(s)',
      sourceId: src, result: DiagResult.ok, data: {'reason_counts': rep.reasonCounts});
  if (!rep.consistent) {
    o.say('\n!! The explanation DISAGREES with the repository: '
        'only-explainer=${rep.onlyExplainer}, only-repository=${rep.onlyRepository}');
    c.diag.error(DiagStage.batchEligibility, 'explain', 'explainer disagrees with the repository',
        errorCode: DiagCode.explainerDivergence,
        data: {'only_explainer': rep.onlyExplainer, 'only_repository': rep.onlyRepository});
    return ExitCode.problems;
  }
  o.say('\nExplanation matches what the repository returns.');
  return ExitCode.ok;
}
