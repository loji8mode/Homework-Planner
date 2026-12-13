import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/telegram_evaluation.dart';
import '../services/telegram_evaluation.dart';

class TelegramEvaluationPage extends StatefulWidget {
  const TelegramEvaluationPage({
    super.key,
    required this.evaluation,
    required this.accountChanges,
    required this.settings,
  });

  final TelegramEvaluation evaluation;
  final Listenable accountChanges;
  final Future<EvaluationSettings> Function(int account) settings;

  @override
  State<TelegramEvaluationPage> createState() => _TelegramEvaluationPageState();
}

typedef _View = ({
  List<Map<String, Object?>> runs,
  Map<String, Object?>? run,
  Map<String, Object?> report,
  List<Map<String, Object?>> examples,
});

class _TelegramEvaluationPageState extends State<TelegramEvaluationPage> {
  TelegramEvaluation get _evaluation => widget.evaluation;
  int? _runId;
  int? _account;
  bool _sampleOnly = true;
  int _offset = 0;
  Future<_View>? _view;
  bool _confirming = false;
  bool _reviewing = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _evaluation.addListener(_reload);
    widget.accountChanges.addListener(_accountChanged);
    _accountChanged();
  }

  @override
  void dispose() {
    _evaluation.removeListener(_reload);
    widget.accountChanges.removeListener(_accountChanged);
    super.dispose();
  }

  void _accountChanged() {
    final account = _evaluation.activeAccount();
    if (_account == account) return;
    _account = account;
    _runId = null;
    _offset = 0;
    _reload();
  }

  void _reload() {
    if (!mounted) return;
    final account = _account;
    setState(() {
      _view = account == null
          ? null
          : _load(account, _runId, _sampleOnly, _offset);
    });
  }

  Future<_View> _load(
    int account,
    int? selected,
    bool sampleOnly,
    int offset,
  ) async {
    final store = _evaluation.store;
    final runs = await store.runs(account);
    final run =
        runs.where((run) => run['id'] == selected).firstOrNull ??
        runs.firstOrNull;
    if (run == null) {
      return (
        runs: runs,
        run: null,
        report: <String, Object?>{},
        examples: <Map<String, Object?>>[],
      );
    }
    final id = run['id'] as int;
    final report = await store.report(account, id);
    final examples = run['finished'] == null
        ? <Map<String, Object?>>[]
        : await store.examples(
            account,
            id,
            sampled: sampleOnly,
            offset: offset,
          );
    return (runs: runs, run: run, report: report, examples: examples);
  }

  Future<bool> _confirm(
    String title,
    String description,
    String button,
  ) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(description),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(button),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _start(int account) async {
    setState(() => _confirming = true);
    try {
      final confirmed = await _confirm(
        'Evaluate 30 days of Telegram history?',
        'This collects accessible messages from your enabled chats. History, attachment metadata and reviews stay on this device in a separate evaluation store. Your homework tasks are kept separate.',
        'Start evaluation',
      );
      if (!mounted || !confirmed || _account != account) return;
      _runId = null;
      _offset = 0;
      _notice = null;
      final settings = await widget.settings(account);
      if (!mounted || _account != account) return;
      unawaited(_evaluation.start(account, settings));
    } catch (_) {
      if (mounted) {
        setState(
          () => _notice = 'The evaluation settings could not be loaded.',
        );
      }
    } finally {
      if (mounted) setState(() => _confirming = false);
    }
  }

  Future<void> _delete(int account, int id) async {
    if (!await _confirm(
      'Delete this evaluation?',
      'The saved history, predictions and reviews for this run will be removed.',
      'Delete evaluation',
    )) {
      return;
    }
    if (!mounted || _account != account || _evaluation.busy) return;
    try {
      await _evaluation.store.delete(account, id);
      _runId = null;
      _offset = 0;
      _reload();
    } catch (_) {
      if (mounted) {
        setState(() => _notice = 'The evaluation could not be deleted.');
      }
    }
  }

  Future<void> _review(int account, Map<String, Object?> row) async {
    if (_reviewing) return;
    setState(() => _reviewing = true);
    try {
      final run = row['run'] as int;
      final chat = row['chat'] as int;
      final payload =
          jsonDecode(row['payload'] as String) as Map<String, dynamic>;
      final evidenceIds = (payload['evidence'] as List).cast<int>();
      final evidence = await _evaluation.store.messages(
        run,
        chat,
        ids: evidenceIds,
      );
      final parents = {
        for (final message in evidence)
          if (message.reply != null && !evidenceIds.contains(message.reply))
            message.reply!,
      };
      final contextMessages = await _evaluation.store.messages(
        run,
        chat,
        ids: parents.toList(),
      );
      await _evaluation.protectReview(true);
      if (!mounted || _account != account) return;
      final label = await showDialog<_Label>(
        context: context,
        builder: (_) => ListenableBuilder(
          listenable: widget.accountChanges,
          builder: (context, _) => _evaluation.activeAccount() == account
              ? _ReviewDialog(
                  row: row,
                  payload: payload,
                  evidence: evidence,
                  parents: contextMessages,
                )
              : const AlertDialog(
                  content: Text('This Telegram account is no longer active.'),
                ),
        ),
      );
      if (!mounted || label == null || _account != account) return;
      await _evaluation.store.review(
        account,
        run,
        row['id'] as int,
        label.decision,
        errors: label.errors,
        missed: label.missed,
      );
      _reload();
    } catch (_) {
      if (mounted) {
        setState(() => _notice = 'The review could not be loaded or saved.');
      }
    } finally {
      try {
        await _evaluation.protectReview(false);
      } finally {
        if (mounted) setState(() => _reviewing = false);
      }
    }
  }

  Future<void> _inspectFrozen(int account, int run) async {
    if (_reviewing) return;
    setState(() => _reviewing = true);
    var protected = false;
    try {
      final form = GlobalKey<FormState>();
      var chat = 0, ordinal = 0;
      final selected = await showDialog<(int, int)>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Inspect frozen message'),
          content: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (label, save) in <(String, void Function(int))>[
                  ('Chat number', (value) => chat = value),
                  ('Message ordinal', (value) => ordinal = value),
                ])
                  TextFormField(
                    decoration: InputDecoration(labelText: label),
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    validator: (value) => (int.tryParse(value ?? '') ?? 0) > 0
                        ? null
                        : 'Enter a positive number',
                    onSaved: (value) => save(int.parse(value!)),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (!form.currentState!.validate()) return;
                form.currentState!.save();
                Navigator.pop(dialog, (chat, ordinal));
              },
              child: const Text('Open message'),
            ),
          ],
        ),
      );
      if (!mounted || selected == null || _account != account) return;
      final messages = await _evaluation.store.messageContext(
        account,
        run,
        chatOrdinal: selected.$1,
        messageOrdinal: selected.$2,
      );
      if (!mounted || _account != account) return;
      if (messages.isEmpty) {
        setState(() => _notice = 'That message ordinal is not in this run.');
        return;
      }
      await _evaluation.protectReview(true);
      protected = true;
      if (!mounted || _account != account) return;
      await showDialog<void>(
        context: context,
        builder: (dialog) => ListenableBuilder(
          listenable: widget.accountChanges,
          builder: (context, _) => AlertDialog(
            title: Text('Chat ${selected.$1} · Message ${selected.$2}'),
            scrollable: true,
            content: _evaluation.activeAccount() != account
                ? const Text('This Telegram account is no longer active.')
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final entry in messages)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(
                            'Message ${entry.ordinal} · ${_day(entry.message.sent)}'
                            '${entry.message.edited > 0 ? ' · edited' : ''}'
                            '${entry.message.reply != null ? ' · reply' : ''}'
                            '\n${entry.message.body}'
                            '${entry.message.filename == null ? '' : '\n${entry.message.filename}'}',
                          ),
                        ),
                    ],
                  ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(() => _notice = 'The frozen message could not be opened.');
      }
    } finally {
      try {
        if (protected) await _evaluation.protectReview(false);
      } finally {
        if (mounted) setState(() => _reviewing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Telegram history evaluation')),
    body: _account == null
        ? const Center(
            child: Text(
              'Connect your Telegram account to evaluate its enabled chats.',
            ),
          )
        : FutureBuilder<_View>(
            key: ValueKey(_account),
            future: _view,
            builder: (context, snapshot) {
              final view = snapshot.data;
              if (snapshot.hasError) {
                return Center(
                  child: TextButton(
                    onPressed: _reload,
                    child: const Text('Retry loading evaluation'),
                  ),
                );
              }
              if (view == null) {
                return const Center(child: CircularProgressIndicator());
              }
              return _body(view, _account!);
            },
          ),
  );

  Widget _body(_View view, int account) {
    final run = view.run;
    final report = view.report;
    final id = run?['id'] as int?;
    final busy = _evaluation.busy;
    final pending = view.runs
        .where((row) => row['finished'] == null)
        .firstOrNull;
    final sampledMetrics = report['metrics'] as Map<String, Object?>?;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Review a frozen 30-day history sample on this phone. Select a candidate or a sampled conversation to label it.',
        ),
        if (view.runs.isNotEmpty)
          DropdownButton<int>(
            isExpanded: true,
            value: id,
            items: [
              for (final entry in view.runs)
                DropdownMenuItem(
                  value: entry['id'] as int,
                  child: Text(
                    'Run ${entry['id']} · ${_day(entry['start'] as int)}${entry['replay'] == 1 ? ' · replay' : ''}',
                  ),
                ),
            ],
            onChanged: busy
                ? null
                : (value) {
                    _runId = value;
                    _offset = 0;
                    _reload();
                  },
          ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            FilledButton(
              onPressed: busy || _confirming || pending != null
                  ? null
                  : () => _start(account),
              child: const Text('Start 30-day evaluation'),
            ),
            if (busy)
              OutlinedButton(
                onPressed: _evaluation.pause,
                child: const Text('Pause collection'),
              ),
            if (!busy && pending != null)
              OutlinedButton(
                onPressed: () {
                  _runId = pending['id'] as int;
                  unawaited(_evaluation.resume(account, _runId!));
                },
                child: const Text('Resume evaluation'),
              ),
            if (!busy && id != null)
              TextButton(
                onPressed: () => _delete(account, id),
                child: const Text('Delete run'),
              ),
            if (!busy &&
                pending == null &&
                id != null &&
                run?['finished'] != null)
              OutlinedButton(
                onPressed: () {
                  _runId = null;
                  _offset = 0;
                  unawaited(_evaluation.replay(account, id));
                },
                child: const Text('Replay frozen history'),
              ),
          ],
        ),
        if (_notice ?? _evaluation.status case final notice?) Text(notice),
        if (busy) const LinearProgressIndicator(),
        if (run == null)
          const ListTile(title: Text('No evaluation has been started.')),
        if (run != null) ...[
          const SizedBox(height: 8),
          Text(
            '${_day(run['cutoff'] as int)} to ${_day(run['start'] as int)} · ${_state(run['state'] as String, busy)}',
          ),
          if (run['retry_at'] case final int time)
            Text(
              'Retry after ${DateTime.fromMillisecondsSinceEpoch(time).toLocal()}',
            ),
          Text(
            '${report['chats_evaluated']}/${report['chats_selected']} chats evaluated · ${report['messages_scanned']} messages scanned · ${report['messages_evaluated']} eligible messages',
          ),
          Text(_candidateCounts(report['candidate_counts'] as Map)),
          Text(
            'Collection and processing ${_seconds(report['active_processing_ms'] as int)} s · Replay ${_seconds((report['replay_us'] as int) ~/ 1000)} s',
          ),
          if (report['replay_messages_per_second'] case final num throughput)
            Text('${throughput.toStringAsFixed(1)} messages/s during replay'),
          if (report['process_peak_rss_bytes'] case final int rss)
            Text(
              'App process peak RSS ${(rss / (1024 * 1024)).toStringAsFixed(1)} MiB',
            ),
          for (final chat
              in (report['chats'] as List).cast<Map<String, Object?>>())
            ExpansionTile(
              title: Text('${chat['chat']} · ${chat['scanned']} scanned'),
              subtitle: Text(_coverage(chat)),
              children: [_Metrics(chat['metrics'] as Map<String, Object?>)],
            ),
        ],
        if (sampledMetrics != null && run?['finished'] != null) ...[
          const Divider(),
          Text(
            'Reviewed sample',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          _Metrics(sampledMetrics),
          const Text(
            'Precision uses decided predictions. Recall and F1 describe the reviewed sample once both groups are fully labeled. The sample does not estimate accuracy for all chat history.',
          ),
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(
                  text: const JsonEncoder.withIndent('  ').convert(report),
                ),
              );
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Aggregate report copied.')),
                );
              }
            },
            icon: const Icon(Icons.copy),
            label: const Text('Copy aggregate report'),
          ),
          TextButton.icon(
            onPressed: _reviewing || id == null
                ? null
                : () => _inspectFrozen(account, id),
            icon: const Icon(Icons.article_outlined),
            label: const Text('Inspect frozen message'),
          ),
          SwitchListTile(
            title: const Text('Review sample only'),
            value: _sampleOnly,
            onChanged: (value) {
              _sampleOnly = value;
              _offset = 0;
              _reload();
            },
          ),
          for (final row in view.examples)
            ListTile(
              key: ValueKey('evaluation-example-${row['id']}'),
              title: Text(
                'Chat ${row['ordinal']} · Week ${(row['week'] as int) + 1}',
              ),
              subtitle: Text(
                '${_exampleKind(row['kind'] as String)} · ${_decisionName(row['decision'] as String?)}',
              ),
              onTap: _reviewing ? null : () => _review(account, row),
            ),
          Wrap(
            spacing: 8,
            children: [
              if (_offset > 0)
                TextButton(
                  onPressed: () {
                    _offset -= 40;
                    _reload();
                  },
                  child: const Text('Previous examples'),
                ),
              if (view.examples.length == 40)
                TextButton(
                  onPressed: () {
                    _offset += 40;
                    _reload();
                  },
                  child: const Text('Next examples'),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

String _day(int seconds) =>
    DateTime.fromMillisecondsSinceEpoch(seconds * 1000)
        .toIso8601String()
        .split('T')
        .first;
String _seconds(int milliseconds) => (milliseconds / 1000).toStringAsFixed(2);

String _state(String state, bool busy) => switch (state) {
  'collecting' =>
    busy ? 'Collecting or replaying' : 'Interrupted · ready to resume',
  'rateLimited' => 'Waiting for Telegram',
  'complete' => 'Frozen predictions',
  _ => 'Paused',
};

String _candidateCounts(Map counts) {
  final total =
      (counts['high'] as int? ?? 0) +
      (counts['medium'] as int? ?? 0) +
      (counts['low'] as int? ?? 0);
  return '$total proposals · ${counts['high'] ?? 0} high · ${counts['medium'] ?? 0} medium · ${counts['low'] ?? 0} low';
}

String _coverage(Map<String, Object?> chat) {
  final state = switch (chat['coverage']) {
    'cutoffReached' => 'Reached the 30-day boundary',
    'availableEnd' => 'TDLib returned no older history',
    'inaccessible' => 'History unavailable',
    'disabled' => 'Monitoring was disabled during this run',
    'deviceLimit' => 'Stopped at the device collection limit',
    'cursorStalled' => 'Pagination stopped advancing',
    _ => 'Waiting or collecting',
  };
  final oldest = chat['oldest_message_age_hours'];
  final newest = chat['newest_message_age_hours'];
  return oldest == null
      ? state
      : '$state · observed $newest–$oldest hours before start';
}

String _exampleKind(String kind) => switch (kind) {
  'unclassified' => 'Unclassified conversation',
  'withdrawal' => 'Detected withdrawal',
  _ => 'Homework prediction',
};

String _decisionName(String? name) => switch (name) {
  'correct' => 'Correct homework',
  'falsePositive' => 'False positive',
  'duplicate' => 'Duplicate',
  'wrongAssociation' => 'Wrong assignment association',
  'moreContext' => 'Requires more context',
  'missed' => 'Missed homework',
  'noHomework' => 'No missed homework',
  'correctWithdrawal' => 'Correct withdrawal',
  'incorrectWithdrawal' => 'Incorrect withdrawal',
  _ => 'Unreviewed',
};

class _Metrics extends StatelessWidget {
  const _Metrics(this.values);
  final Map<String, Object?> values;

  String _ratio(String field) => switch (values[field]) {
    final num value => '${(value * 100).toStringAsFixed(1)}%',
    _ => 'unavailable',
  };

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        'Predictions ${values['reviewed_predictions']}/${values['sample_predictions']} reviewed · '
        'Unclassified segments ${values['reviewed_unclassified']}/${values['sample_unclassified']} reviewed',
      ),
      Text(
        'False positives ${values['false_positives']} · Missed ${values['false_negatives']} · '
        'Duplicates ${values['duplicates']} · Needs context ${values['requires_context']}',
      ),
      Text(
        'Precision ${_ratio('precision')} · Recall ${_ratio('sample_recall')} · F1 ${_ratio('sample_f1')}',
      ),
      Text(
        'Subject ${_ratio('subject_accuracy')} · Deadline ${_ratio('deadline_accuracy')} · '
        'Attachment ${_ratio('attachment_accuracy')}',
      ),
      Text(
        'Duplicate rate ${_ratio('duplicate_rate')} · Updates ${_ratio('correction_accuracy')}',
      ),
    ],
  );
}

typedef _Label = ({EvaluationDecision decision, int errors, int missed});

class _ReviewDialog extends StatefulWidget {
  const _ReviewDialog({
    required this.row,
    required this.payload,
    required this.evidence,
    required this.parents,
  });
  final Map<String, Object?> row;
  final Map<String, dynamic> payload;
  final List<EvaluationMessage> evidence, parents;

  @override
  State<_ReviewDialog> createState() => _ReviewDialogState();
}

class _ReviewDialogState extends State<_ReviewDialog> {
  late EvaluationDecision? _decision = widget.row['decision'] == null
      ? null
      : EvaluationDecision.values.byName(widget.row['decision'] as String);
  late int _errors = widget.row['errors'] as int? ?? 0;
  late int _missed = (widget.row['missed'] as int? ?? 1).clamp(1, 20);

  @override
  Widget build(BuildContext context) {
    final kind = widget.row['kind'] as String;
    final payload = widget.payload;
    final allowed = switch (kind) {
      'unclassified' => [
        EvaluationDecision.noHomework,
        EvaluationDecision.missed,
      ],
      'withdrawal' => [
        EvaluationDecision.correctWithdrawal,
        EvaluationDecision.incorrectWithdrawal,
      ],
      _ => [
        EvaluationDecision.correct,
        EvaluationDecision.falsePositive,
        EvaluationDecision.duplicate,
        EvaluationDecision.wrongAssociation,
      ],
    };
    final attachments = (payload['attachments'] as List? ?? []).cast<int>();
    return AlertDialog(
      title: Text(_exampleKind(kind)),
      scrollable: true,
      content: SizedBox(
        width: 540,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (kind != 'unclassified') ...[
              Text(payload['title'] as String),
              Text('Subject · ${payload['subject'] ?? 'Unspecified'}'),
              Text(
                'Deadline · ${payload['deadline'] ?? 'Unspecified'} ${payload['time'] ?? ''}',
              ),
              Text('Confidence · ${payload['confidence']}'),
              Text('Rules · ${(payload['rules'] as List).join(', ')}'),
              for (final uncertainty in payload['uncertainty'] as List)
                Text(uncertainty as String),
              Text('Proposed attachments · ${attachments.length}'),
            ],
            const SizedBox(height: 12),
            const Text('Source evidence'),
            for (final message in [...widget.parents, ...widget.evidence])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  '${_day(message.sent)}${message.edited > 0 ? ' · edited' : ''}'
                  '${message.reply != null ? ' · reply' : ''}\n${message.body}'
                  '${message.filename == null ? '' : '\n${message.filename}${attachments.contains(message.id) ? ' · proposed attachment' : ''}'}',
                ),
              ),
            const SizedBox(height: 12),
            DropdownButtonFormField<EvaluationDecision>(
              initialValue: _decision,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Your review'),
              items: [
                for (final decision in [
                  ...allowed,
                  EvaluationDecision.moreContext,
                ])
                  DropdownMenuItem(
                    value: decision,
                    child: Text(_decisionName(decision.name)),
                  ),
              ],
              onChanged: (value) => setState(() => _decision = value),
            ),
            if (_decision == EvaluationDecision.correct)
              for (final (bit, label) in [
                (1, 'Incorrect subject'),
                (2, 'Incorrect deadline'),
                (4, 'Incorrect attachment'),
                if (widget.row['is_update'] == 1)
                  (8, 'Incorrect update or correction'),
              ])
                CheckboxListTile(
                  title: Text(label),
                  contentPadding: EdgeInsets.zero,
                  value: _errors & bit != 0,
                  onChanged: (_) => setState(() => _errors ^= bit),
                ),
            if (_decision == EvaluationDecision.missed)
              DropdownButtonFormField<int>(
                initialValue: _missed,
                decoration: const InputDecoration(
                  labelText: 'Distinct missed assignments in this segment',
                ),
                items: [
                  for (var n = 1; n <= 20; n++)
                    DropdownMenuItem(value: n, child: Text('$n')),
                ],
                onChanged: (value) => setState(() => _missed = value ?? 1),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        FilledButton(
          onPressed: _decision == null
              ? null
              : () => Navigator.pop(context, (
                  decision: _decision!,
                  errors: _decision == EvaluationDecision.correct ? _errors : 0,
                  missed: _decision == EvaluationDecision.missed ? _missed : 0,
                )),
          child: const Text('Save review'),
        ),
      ],
    );
  }
}
