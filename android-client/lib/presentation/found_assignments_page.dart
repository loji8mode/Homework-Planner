import '../domain/academic_recognition.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/local/sqlite_college_repository.dart';
import '../domain/date_utils.dart';
import '../services/college_service.dart';
import '../services/telegram_detection.dart';
import 'academic_editors.dart';
import 'app_controller.dart';
import 'sources_ui.dart';

enum AssignmentSource { all, telegram, college }

bool _awaitsReview(String status) =>
    const {'pending', 'inbox only', 'review', 'revised'}.contains(status);

Future<int> pendingTelegramCount(AppController app, int? account) async =>
    account == null
    ? 0
    : (await app.telegramDetection?.list(account) ?? [])
          .where((entry) => _awaitsReview(entry.state))
          .length;

Future<({int count, int proposals, String profile})> collegeSourceCounts(
  CollegeService college,
) async {
  final scope = await SqliteCollegeRepository.session(college.repository.db);
  return (
    count: (await college.repository.monitors()).where((m) => m.enabled).length,
    proposals:
        (await college.detection?.reviews() ?? []).length +
        (await college.detection?.remoteReviews() ?? []).length,
    profile: scope.prefix,
  );
}

class FoundAssignmentsPage extends StatefulWidget {
  const FoundAssignmentsPage({
    super.key,
    this.initialSource = AssignmentSource.all,
  });
  final AssignmentSource initialSource;

  @override
  State<FoundAssignmentsPage> createState() => _FoundAssignmentsPageState();
}

class _FoundAssignmentsPageState extends State<FoundAssignmentsPage> {
  late AssignmentSource _source = widget.initialSource;
  bool _onlyPending = true;
  SubjectChoice? _subject;
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppController>();
    String tr(String en, String uk) => sourceText(context, en, uk);
    return Scaffold(
      appBar: AppBar(title: Text(tr('Found assignments', 'Знайдені завдання'))),
      body: ListenableBuilder(
        listenable: Listenable.merge([
          app.telegramCollection,
          app.telegramDetection,
          app.college,
        ]),
        builder: (context, _) => FutureBuilder<List<_Proposal>>(
          key: ValueKey(app.telegramCollection?.accountId),
          future: _load(app),
          builder: (context, snapshot) {
            final proposals = (snapshot.data ?? [])
                .where(
                  (row) =>
                      (_source == AssignmentSource.all ||
                          row.source == _source) &&
                      (!_onlyPending || row.pending) &&
                      (_subject == null || _subject!.id == row.subjectId),
                )
                .toList();
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    for (final (source, label) in [
                      (AssignmentSource.all, tr('All sources', 'Усі джерела')),
                      (AssignmentSource.telegram, 'Telegram'),
                      (
                        AssignmentSource.college,
                        tr('College website', 'Сайт коледжу'),
                      ),
                    ])
                      ChoiceChip(
                        label: Text(label),
                        selected: _source == source,
                        onSelected: (_) => setState(() => _source = source),
                      ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    FilterChip(
                      label: Text(tr('Awaiting review', 'Очікують перевірки')),
                      selected: _onlyPending,
                      onSelected: (value) =>
                          setState(() => _onlyPending = value),
                    ),
                    if (app.academicStore != null)
                      ActionChip(
                        label: Text(
                          _subject == null
                              ? tr('Filter by subject', 'Фільтр за предметом')
                              : app.registry.byId[_subject!.id]?.name ??
                                    tr('Unknown subject', 'Невідомий предмет'),
                        ),
                        onPressed: () async {
                          final subject = await chooseAcademicSubject(
                            context,
                            selected: _subject?.id,
                            emptyLabel: tr(
                              'Unknown subject',
                              'Невідомий предмет',
                            ),
                          );
                          if (subject != null && mounted) {
                            setState(() => _subject = subject);
                          }
                        },
                      ),
                    if (_subject != null)
                      TextButton(
                        onPressed: () => setState(() => _subject = null),
                        child: Text(tr('All subjects', 'Усі предмети')),
                      ),
                  ],
                ),
                if (snapshot.connectionState == ConnectionState.waiting ||
                    _saving)
                  const LinearProgressIndicator(),
                if (snapshot.hasError)
                  Text(
                    tr(
                      'The proposals could not be loaded.',
                      'Не вдалося завантажити пропозиції.',
                    ),
                  ),
                if (snapshot.hasData && proposals.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Text(
                      tr(
                        'No matching proposals',
                        'Немає відповідних пропозицій',
                      ),
                    ),
                  ),
                for (final row in proposals)
                  Card(
                    child: ListTile(
                      leading: Icon(
                        row.source == AssignmentSource.telegram
                            ? Icons.send_outlined
                            : Icons.school_outlined,
                      ),
                      title: Text(row.title),
                      subtitle: Text(
                        [
                          row.source == AssignmentSource.telegram
                              ? 'Telegram'
                              : tr('College website', 'Сайт коледжу'),
                          row.subjectName ??
                              tr('Unknown subject', 'Невідомий предмет'),
                          if (row.deadline != null)
                            sourceDeadline(context, row.deadline!),
                          if (row.attachments > 0)
                            tr(
                              'Attachments ${row.attachments}',
                              'Вкладення ${row.attachments}',
                            ),
                          row.pending
                              ? tr('Review required', 'Потрібна перевірка')
                              : tr('Reviewed', 'Переглянуто'),
                        ].join(' · '),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _saving ? null : () => _review(row),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _review(_Proposal row) async {
    final app = context.read<AppController>();
    final result = await openSourcePage(context, _ProposalEditor(row: row));
    if (result == null || !mounted) return;
    setState(() => _saving = true);
    try {
      if (!await row.save(result)) throw StateError('Proposal changed');
      await app.reload();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            sourceText(
              context,
              'The proposal changed or could not be saved. Open it again.',
              'Пропозиція змінилася або її не вдалося зберегти. Відкрийте її ще раз.',
            ),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<List<_Proposal>> _load(AppController app) async {
    final service = app.telegramDetection;
    final account = app.telegramCollection?.accountId;
    final college = app.college?.detection;
    final rows = <_Proposal>[];
    if (service != null) {
      for (final owner in [?account, TelegramDetection.importAccount]) {
        final sources = {
          for (final m in app.telegramCollection!.monitors)
            m.sourceId: 'tdlib:$account:${m.chatId}',
        };
        for (final entry in await service.list(owner)) {
          final candidate = entry.candidate;
          final subject = app.registry.match(
            candidate.subject,
            sources: ['telegram:${sources[entry.source]}'],
          );
          rows.add(
            _Proposal(
              source: AssignmentSource.telegram,
              title: candidate.title,
              subjectName: subject?.name,
              subjectId: subject?.id,
              description: TelegramDetection.candidateDescription(candidate),
              deadline: candidate.deadline,
              evidence: candidate.recognitionEvidence.isEmpty ? candidate.evidence.values.toList() : candidate.recognitionEvidence,
              canAccept: candidate.academicKind == null || candidate.academicKind == AcademicRecognitionKind.assignment || entry.taskId != null,
              rules: [...candidate.rules, ...candidate.uncertainty],
              pending: _awaitsReview(entry.state),
              taskId: entry.taskId,
              attachments: candidate.attachments.length,
              canApplyDeadline:
                  entry.taskId != null &&
                  entry.state == 'revised' &&
                  candidate.deadlineSource == 'explicit' &&
                  candidate.deadline != null,
              save: (edit) =>
                  owner != TelegramDetection.importAccount &&
                      app.telegramCollection?.accountId != owner
                  ? Future.value(false)
                  : service.decide(
                      owner,
                      entry,
                      edit.action,
                      title: edit.title,
                      subject:
                          app.registry.byId[edit.subject?.id]?.name ??
                          candidate.subject,
                      subjectChoice: edit.subject,
                      description: edit.description,
                      deadline: edit.deadline,
                      applyExplicitDeadline: edit.applyDeadline,
                    ),
            ),
          );
        }
      }
    }
    if (college != null) {
      for (final entry in await college.remoteReviews()) {
        final payload = entry.payload;
        final subject = app.registry.byId[payload['subject_id']];
        final kind = AcademicRecognitionKind.read(payload['academic_kind']);
        final target = int.tryParse((payload['existing_id'] as String? ?? '').replaceFirst('task_',''));
        rows.add(
          _Proposal(
            source: AssignmentSource.college,
            title: payload['title'] as String,
            subjectName: subject?.name,
            subjectId: subject?.id,
            description: payload['description'] as String,
            deadline: payload['deadline'] as String?,
            evidence: {...entry.evidence, ...(payload['recognition_evidence'] as List? ?? const []).whereType<String>()}.toList(),
            rules: [
              if (kind != null && kind != AcademicRecognitionKind.assignment) kind.reviewLabel,
              if (payload['uncertain_deadline'] == true || payload['deadline_conflict'] == true) 'Потрібно уточнити термін',
            ],
            canAccept: kind == null || kind == AcademicRecognitionKind.assignment || target != null,
            canApplyDeadline: target != null && payload['deadline_source']=='explicit' && payload['deadline']!=null,
            pending: true,
            taskId: target,
            attachments: 0,
            save: (edit) => college.decideRemote(
              entry.key,
              edit.action,
              title: edit.title,
              description: edit.description,
              deadline: edit.deadline,
              subjectChoice: edit.subject,
              applyExplicitDeadline: edit.applyDeadline,
            ),
          ),
        );
      }
      for (final entry in await college.reviews()) {
        final payload = (jsonDecode(entry['payload'] as String) as Map)
            .cast<String, dynamic>();
        final page = entry['page_key'] as String;
        final subject = app.registry.match(
          payload['subject'] as String?,
          sources: ['website:college.example.com:$page'],
        );
        final resources = (payload['resources'] as List).cast<String>();
        rows.add(
          _Proposal(
            source: AssignmentSource.college,
            title: payload['title'] as String,
            subjectName: subject?.name,
            subjectId: subject?.id,
            description: payload['description'] as String,
            deadline: payload['deadline'] as String?,
            evidence: [
              payload['url'] as String,
              payload['description'] as String,
              ...resources,
            ],
            rules: [
              ...(payload['rules'] as List).cast<String>(),
              ...(payload['uncertainty'] as List).cast<String>(),
            ],
            pending: true,
            taskId: entry['task_id'] as int?,
            attachments: (payload['attachment_ids'] as List?)?.length ?? 0,
            save: (edit) => college.decide(
              page,
              entry['fingerprint'] as String,
              edit.action,
              title: edit.title,
              subject:
                  app.registry.byId[edit.subject?.id]?.name ??
                  payload['subject'] as String?,
              subjectChoice: edit.subject,
              description: edit.description,
              deadline: edit.deadline,
            ),
          ),
        );
      }
    }
    return rows;
  }
}

class _Proposal {
  const _Proposal({
    required this.source,
    required this.title,
    required this.subjectName,
    required this.subjectId,
    required this.description,
    required this.deadline,
    required this.evidence,
    required this.rules,
    required this.pending,
    required this.taskId,
    required this.attachments,
    required this.save,
    this.canApplyDeadline = false,
    this.canAccept = true,
  });
  final AssignmentSource source;
  final String title, description;
  final String? subjectName, deadline;
  final int? subjectId, taskId;
  final int attachments;
  final List<String> evidence, rules;
  final bool pending, canApplyDeadline, canAccept;
  final Future<bool> Function(_ProposalEdit) save;
}

class _ProposalEdit {
  const _ProposalEdit(
    this.action, {
    this.title,
    this.subject,
    this.description,
    this.deadline,
    this.applyDeadline = false,
  });
  final String action;
  final String? title, description, deadline;
  final SubjectChoice? subject;
  final bool applyDeadline;
}

class _ProposalEditor extends StatefulWidget {
  const _ProposalEditor({required this.row});
  final _Proposal row;

  @override
  State<_ProposalEditor> createState() => _ProposalEditorState();
}

class _ProposalEditorState extends State<_ProposalEditor> {
  final _form = GlobalKey<FormState>();
  late final _date = TextEditingController(text: widget.row.deadline);
  late String _title = widget.row.title;
  late String _description = widget.row.description;
  SubjectChoice? _subject;
  bool _applyDeadline = false;

  @override
  void dispose() {
    _date.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final c = context.watch<AppController>();
    String tr(String en, String uk) => sourceText(context, en, uk);
    final editing = row.pending && row.canAccept && row.taskId == null;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          tr('Review proposed homework', 'Перевірка знайденого завдання'),
        ),
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (editing) ...[
              TextFormField(
                initialValue: _title,
                maxLength: 240,
                decoration: InputDecoration(labelText: tr('Title', 'Назва')),
                onChanged: (value) => _title = value,
                validator: (value) => value?.trim().isNotEmpty == true
                    ? null
                    : tr('Enter a title', 'Введіть назву'),
              ),
              AcademicSubjectField(
                subject: _subject == null
                    ? row.subjectName
                    : c.registry.byId[_subject!.id]?.name,
                id: _subject == null ? row.subjectId : _subject!.id,
                onTextChanged: (_) {},
                onSelected: (value) => setState(() => _subject = value),
              ),
              const SizedBox(height: 6),
              TextFormField(
                controller: _date,
                keyboardType: TextInputType.datetime,
                decoration: InputDecoration(
                  labelText: tr('Deadline', 'Дедлайн'),
                  hintText: 'YYYY-MM-DD',
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.event),
                    tooltip: tr('Choose a date', 'Обрати дату'),
                    onPressed: () async {
                      final now = DateTime.now();
                      final initial = parseIsoDate(_date.text);
                      final chosen = await showDatePicker(
                        context: context,
                        firstDate: DateTime(1900),
                        lastDate: DateTime(2200),
                        initialDate: initial ?? now,
                      );
                      if (chosen != null && mounted) {
                        _date.text = formatIsoDate(chosen);
                      }
                    },
                  ),
                ),
                validator: (value) =>
                    (value ?? '').trim().isEmpty ||
                        parseIsoDate(value!.trim()) != null
                    ? null
                    : tr('Enter a valid date', 'Введіть коректну дату'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: _description,
                minLines: 2,
                maxLines: 5,
                decoration: InputDecoration(
                  labelText: tr('Description', 'Опис'),
                ),
                onChanged: (value) => _description = value,
              ),
            ] else ...[
              Text(row.title, style: Theme.of(context).textTheme.titleLarge),
              if (row.description.isNotEmpty) Text(row.description),
              if (row.deadline != null)
                Text(sourceDeadline(context, row.deadline!)),
              if (row.canApplyDeadline)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    tr(
                      'Apply the proposed deadline',
                      'Застосувати запропонований дедлайн',
                    ),
                  ),
                  value: _applyDeadline,
                  onChanged: (value) =>
                      setState(() => _applyDeadline = value == true),
                ),
            ],
            if (row.attachments > 0)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.attach_file),
                title: Text(
                  tr(
                    'Attachments · ${row.attachments}',
                    'Вкладення · ${row.attachments}',
                  ),
                ),
              ),
            const SizedBox(height: 12),
            Text(
              tr('Evidence from the source', 'Матеріали з джерела'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final evidence in row.evidence)
              if (evidence.trim().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: SelectableText(evidence),
                ),
            if (row.rules.isNotEmpty)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(tr('Advanced details', 'Технічні подробиці')),
                children: [
                  for (final rule in row.rules) ListTile(title: Text(rule)),
                ],
              ),
            if (row.pending) ...[
              const SizedBox(height: 12),
              if (row.canAccept) FilledButton(
                onPressed: () {
                  if (!_form.currentState!.validate()) return;
                  Navigator.pop(
                    context,
                    _ProposalEdit(
                      'accepted',
                      title: _title.trim(),
                      subject: _subject,
                      description: _description.trim(),
                      deadline: _date.text.trim().isEmpty
                          ? null
                          : _date.text.trim(),
                      applyDeadline: _applyDeadline,
                    ),
                  );
                },
                child: Text(
                  editing
                      ? tr('Create homework', 'Створити завдання')
                      : tr(
                          'Keep existing homework',
                          'Залишити наявне завдання',
                        ),
                ),
              ),
              Wrap(
                alignment: WrapAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(
                      context,
                      const _ProposalEdit('dismissed'),
                    ),
                    child: Text(tr('Dismiss', 'Приховати')),
                  ),
                  TextButton(
                    onPressed: () =>
                        Navigator.pop(context, const _ProposalEdit('rejected')),
                    child: Text(tr('Reject proposal', 'Відхилити пропозицію')),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
