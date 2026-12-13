import 'dart:io';

import '../../diagnostics/diag_event.dart';
import '../../diagnostics/redaction.dart';
import '../../domain/pc_settings.dart';
import '../../domain/task.dart';
import '../../domain/timetable.dart';
import '../args.dart';
import '../context.dart';
import '../runner.dart';

const _weekdayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

List<CommandSpec> dataCommands() => [
      CommandSpec('tasks list', 'List tasks', _tasksList,
          options: const [
            OptionSpec('all', flag: true, help: 'include completed tasks'),
            OptionSpec('subject', valueName: 'TEXT', help: 'only tasks whose subject contains TEXT'),
          ],
          examples: const ['tasks list', 'tasks list --all --subject math']),
      CommandSpec('tasks show', 'Show one task with its sources', _taskShow,
          positionals: const ['ID'], requiredPositionals: 1, examples: const ['tasks show 12']),
      CommandSpec('tasks done', 'Mark a task completed', _taskDone,
          db: DbAccess.write, positionals: const ['ID'], requiredPositionals: 1, examples: const ['tasks done 12']),
      CommandSpec('tasks undone', 'Reopen a completed task', _taskUndone,
          db: DbAccess.write, positionals: const ['ID'], requiredPositionals: 1, examples: const ['tasks undone 12']),
      CommandSpec('timetable list', 'List lessons', _ttList, examples: const ['timetable list']),
      CommandSpec('timetable add', 'Add a lesson', _ttAdd,
          db: DbAccess.write,
          options: const [
            OptionSpec('weekday', valueName: 'DAY', help: 'mon..sun or 1..7 (1 = Monday)'),
            OptionSpec('time', valueName: 'HH:MM'),
            OptionSpec('subject', valueName: 'TEXT'),
            OptionSpec('weeks', valueName: 'every|odd|even'),
          ],
          examples: const ['timetable add --weekday mon --time 08:30 --subject Math']),
      CommandSpec('timetable edit', 'Change a lesson', _ttEdit,
          db: DbAccess.write,
          positionals: const ['ID'],
          requiredPositionals: 1,
          options: const [
            OptionSpec('weekday', valueName: 'DAY'),
            OptionSpec('time', valueName: 'HH:MM'),
            OptionSpec('subject', valueName: 'TEXT'),
            OptionSpec('weeks', valueName: 'every|odd|even'),
          ],
          examples: const ['timetable edit 2 --time 09:15']),
      CommandSpec('timetable delete', 'Delete a lesson', _ttDelete,
          db: DbAccess.write, positionals: const ['ID'], requiredPositionals: 1, examples: const ['timetable delete 2']),
      CommandSpec('settings show', 'Show the app settings (the token is never printed)', _settingsShow,
          examples: const ['settings show']),
      CommandSpec('settings set', 'Change settings (same validation as the GUI)', _settingsSet,
          db: DbAccess.write,
          options: const [
            OptionSpec('url', valueName: 'URL', help: 'PC server base URL, e.g. http://127.0.0.1:8080'),
            OptionSpec('timezone', valueName: 'IANA', help: 'e.g. Europe/Kyiv'),
            OptionSpec('budget', valueName: 'BYTES', help: 'batch byte budget (2048..22528)'),
            OptionSpec('token-stdin', flag: true, help: 'read the new token from the first line of stdin'),
            OptionSpec('token-file', valueName: 'FILE', help: 'read the new token from the first line of FILE'),
            OptionSpec('allow-plaintext-token',
                flag: true,
                help: 'permit storing the token in the database when it has no secret slot yet'),
          ],
          description:
              'The token is never accepted as a command-line argument (it would land in your shell '
              'history). Use --token-stdin or --token-file. The CLI can only store it in the same '
              'plaintext slot the GUI uses when started with DEV_PLAINTEXT_SECRETS=true.',
          examples: const [
            'settings set --url http://127.0.0.1:8080 --timezone Europe/Kyiv',
            'printf %s "\$TOKEN" | fvm dart run tool/cli.dart settings set --token-stdin',
          ]),
    ];

// -------------------------------------------------------------------- tasks

String _day(DateTime? d) => d == null ? '-' : d.toIso8601String().substring(0, 16).replaceFirst('T', ' ');

Future<int> _tasksList(CliInvocation inv) async {
  final all = await inv.context.tasks.all();
  final subject = inv.args.str('subject')?.toLowerCase();
  final rows = all.where((t) {
    if (!inv.args.flag('all') && t.isDone) return false;
    if (subject != null && !(t.subject ?? '').toLowerCase().contains(subject)) return false;
    return true;
  }).toList();
  inv.out.table(
    ['id', 'done', 'subject', 'deadline', 'dl source', 'conf', 'title'],
    [
      for (final t in rows)
        [
          t.id,
          t.isDone ? 'yes' : '',
          t.subject ?? '-',
          t.deadline ?? '-',
          t.deadlineSource ?? '-',
          t.confidence.toStringAsFixed(2),
          t.title,
        ],
    ],
  );
  inv.out.set('tasks', [
    for (final t in rows)
      {
        'id': t.id,
        'done': t.isDone,
        'subject': t.subject,
        'deadline': t.deadline,
        'deadline_source': t.deadlineSource,
        'confidence': t.confidence,
        'title': t.title,
      },
  ]);
  inv.out.say('\n${rows.length} task(s)${inv.args.flag('all') ? '' : ' (open only; use --all)'}');
  return ExitCode.ok;
}

Future<StoredTask> _needTask(CliContext c, int id) async {
  final t = await c.tasks.byId(id);
  if (t == null) throw CliError('No task with id $id. Run `tasks list --all`.', exitCode: ExitCode.usage);
  return t;
}

Future<int> _taskShow(CliInvocation inv) async {
  final t = await _needTask(inv.context, inv.positionalInt(0, 'ID'));
  final o = inv.out;
  o.kv('id', t.id);
  o.kv('server_task_id', t.serverTaskId);
  o.kv('title', t.title);
  o.kv('subject', t.subject ?? '-');
  o.kv('description', t.description ?? '-');
  o.kv('deadline', t.deadline ?? '-');
  o.kv('deadline_source', t.deadlineSource ?? '-');
  o.kv('priority', t.serverPriority?.name ?? '-');
  o.kv('status', t.serverStatus?.name ?? '-');
  o.kv('confidence', t.confidence);
  o.kv('completed_at', _day(t.completedAt));
  o.kv('first_seen_at', _day(t.firstSeenAt));
  o.kv('last_seen_at', _day(t.lastSeenAt));
  o.section('Sources (${t.sources.length})');
  o.table(
    ['type', 'chat', 'message', 'site', 'page'],
    [for (final s in t.sources) [s.type, s.chatId ?? '-', s.messageId ?? '-', s.siteId ?? '-', s.pageKey ?? '-']],
  );
  return ExitCode.ok;
}

Future<int> _taskDone(CliInvocation inv) async {
  final c = inv.context;
  final t = await _needTask(c, inv.positionalInt(0, 'ID'));
  await c.tasks.setCompleted(t.id!, c.now());
  inv.out.say('Task ${t.id} marked completed.');
  return ExitCode.ok;
}

Future<int> _taskUndone(CliInvocation inv) async {
  final c = inv.context;
  final t = await _needTask(c, inv.positionalInt(0, 'ID'));
  await c.tasks.setCompleted(t.id!, null);
  inv.out.say('Task ${t.id} reopened.');
  return ExitCode.ok;
}

// ---------------------------------------------------------------- timetable

int _parseWeekday(String v) {
  final n = int.tryParse(v);
  if (n != null) {
    if (n < 1 || n > 7) throw UsageError('--weekday must be 1..7 or mon..sun (got $n)');
    return n;
  }
  final key = v.toLowerCase();
  for (var i = 0; i < 7; i++) {
    if (_weekdayNames[i].toLowerCase().startsWith(key) && key.length >= 3) return i + 1;
  }
  throw UsageError('--weekday must be 1..7 or mon..sun (got "$v")');
}

int _parseTime(String v) {
  final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(v.trim());
  if (m == null) throw UsageError('--time must look like 08:30 (got "$v")');
  final h = int.parse(m.group(1)!);
  final min = int.parse(m.group(2)!);
  if (h > 23 || min > 59) throw UsageError('--time is out of range (got "$v")');
  return h * 60 + min;
}

String _fmtTime(int minutes) =>
    '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

LessonWeeks _parseWeeks(String value) => switch (value) {
  'every' => LessonWeeks.every,
  'odd' => LessonWeeks.odd,
  'even' => LessonWeeks.even,
  _ => throw UsageError('--weeks must be every, odd, or even'),
};

Future<int> _ttList(CliInvocation inv) async {
  final slots = await inv.context.timetable.all();
  inv.out.table(
    ['id', 'day', 'time', 'subject', 'weeks'],
    [for (final s in slots) [s.id, _weekdayNames[s.weekday - 1], _fmtTime(s.startMinutes), s.subject, s.weeks.name]],
  );
  inv.out.set('slots', [
    for (final s in slots)
      {'id': s.id, 'weekday': s.weekday, 'start_minutes': s.startMinutes, 'subject': s.subject, 'weeks': s.weeks.name},
  ]);
  inv.out.say('\n${slots.length} lesson(s)');
  return ExitCode.ok;
}

Future<int> _ttAdd(CliInvocation inv) async {
  final a = inv.args;
  final day = a.str('weekday');
  final time = a.str('time');
  final subject = a.str('subject')?.trim() ?? '';
  if (day == null || time == null) throw UsageError('--weekday and --time are required');
  if (subject.isEmpty) throw UsageError('--subject must not be empty');
  final saved = await inv.context.timetable
      .save(TimetableSlot(weekday: _parseWeekday(day), startMinutes: _parseTime(time),
          subject: subject, weeks: _parseWeeks(a.str('weeks') ?? 'every')));
  inv.out.say('Added lesson ${saved.id}: ${_weekdayNames[saved.weekday - 1]} ${_fmtTime(saved.startMinutes)} ${saved.subject}');
  return ExitCode.ok;
}

Future<int> _ttEdit(CliInvocation inv) async {
  final c = inv.context;
  final id = inv.positionalInt(0, 'ID');
  final slots = await c.timetable.all();
  TimetableSlot? slot;
  for (final s in slots) {
    if (s.id == id) slot = s;
  }
  if (slot == null) throw CliError('No lesson with id $id.', exitCode: ExitCode.usage);
  final a = inv.args;
  final subject = a.str('subject')?.trim();
  if (subject != null && subject.isEmpty) throw UsageError('--subject must not be empty');
  final updated = slot.copyWith(
    weekday: a.str('weekday') == null ? null : _parseWeekday(a.str('weekday')!),
    startMinutes: a.str('time') == null ? null : _parseTime(a.str('time')!),
    subject: subject,
    weeks: a.str('weeks') == null ? null : _parseWeeks(a.str('weeks')!),
  );
  await c.timetable.save(updated);
  inv.out.say('Lesson $id updated.');
  return ExitCode.ok;
}

Future<int> _ttDelete(CliInvocation inv) async {
  final id = inv.positionalInt(0, 'ID');
  await inv.context.timetable.delete(id);
  inv.out.say('Lesson $id deleted (if it existed).');
  return ExitCode.ok;
}

// ----------------------------------------------------------------- settings

Future<int> _settingsShow(CliInvocation inv) async {
  final c = inv.context;
  final stored = await c.rawSettingsStore.load();
  final effective = await c.settingsStore.load();
  final o = inv.out;
  o.kv('base_url', Redactor.text(stored.baseUrl));
  o.kv('timezone', stored.timezone);
  o.kv('batch_byte_budget', stored.batchByteBudget);
  o.kv('budget_range', '${PcSettings.minBatchByteBudget}..${PcSettings.maxBatchByteBudget}');
  o.kv('token', stored.token.isNotEmpty
      ? 'set in the database (hidden)'
      : effective.token.isNotEmpty
          ? 'from HOMEWORK_PLANNER_TOKEN (hidden, not stored)'
          : 'NOT SET');
  o.kv('url_valid', validateBaseUrl(stored.baseUrl) == null ? 'yes' : validateBaseUrl(stored.baseUrl));
  o.kv('timezone_valid', validateTimezone(stored.timezone) == null ? 'yes' : validateTimezone(stored.timezone));
  o.kv('configured', effective.isConfigured);
  return ExitCode.ok;
}

Future<String?> _readToken(CliInvocation inv) async {
  final a = inv.args;
  if (a.flag('token-stdin') && a.str('token-file') != null) {
    throw UsageError('Use only one of --token-stdin and --token-file');
  }
  if (a.flag('token-stdin')) {
    final reader = inv.runner.env.readStdinLine;
    final line = reader != null ? await reader() : stdin.readLineSync();
    if (line == null || line.trim().isEmpty) throw UsageError('--token-stdin: no token was provided on stdin');
    return line.trim();
  }
  final path = a.str('token-file');
  if (path != null) {
    final f = File(path);
    if (!f.existsSync()) throw UsageError('--token-file: "$path" does not exist');
    final lines = f.readAsLinesSync();
    if (lines.isEmpty || lines.first.trim().isEmpty) throw UsageError('--token-file: the file is empty');
    return lines.first.trim();
  }
  return null;
}

Future<int> _settingsSet(CliInvocation inv) async {
  final c = inv.context;
  final a = inv.args;
  final token = await _readToken(inv);
  final url = a.str('url');
  final tz = a.str('timezone');
  final budget = a.integer('budget');
  if (token == null && url == null && tz == null && budget == null) {
    throw UsageError('Nothing to change: give --url, --timezone, --budget, --token-stdin or --token-file.');
  }
  if (url != null) {
    final e = validateBaseUrl(url);
    if (e != null) throw UsageError('--url: $e');
  }
  if (tz != null) {
    final e = validateTimezone(tz);
    if (e != null) throw UsageError('--timezone: $e');
  }
  if (budget != null && (budget < PcSettings.minBatchByteBudget || budget > PcSettings.maxBatchByteBudget)) {
    throw UsageError('--budget must be between ${PcSettings.minBatchByteBudget} and ${PcSettings.maxBatchByteBudget}');
  }
  if (token != null) {
    final e = validateToken(token);
    if (e != null) throw UsageError('token: $e');
    final slots = await c.db.rawQuery("SELECT COUNT(*) AS n FROM kv WHERE key LIKE 'secret:%'");
    final hasSlot = (slots.first['n']! as int) > 0;
    if (!hasSlot && !a.flag('allow-plaintext-token')) {
      throw CliError(
        'No plaintext secret slot exists in this database, so the GUI keeps its token in the system '
        'keyring, which the CLI cannot reach. Either keep using HOMEWORK_PLANNER_TOKEN for CLI runs, '
        'or pass --allow-plaintext-token to store it in the database (readable by anyone who can read the file).',
        exitCode: ExitCode.environment,
        code: DiagCode.notConfigured,
      );
    }
    Redactor.registerSecret(token);
  }
  final current = await c.rawSettingsStore.load();
  await c.rawSettingsStore.save(current.copyWith(
    baseUrl: url,
    timezone: tz,
    batchByteBudget: budget,
    token: token,
  ));
  c.diag.info(DiagStage.cli, 'settings_set', 'settings updated',
      result: DiagResult.ok,
      data: {
        'url_changed': url != null,
        'timezone_changed': tz != null,
        'budget_changed': budget != null,
        'token_changed': token != null,
      });
  inv.out.say('Settings saved${token != null ? ' (token updated, hidden)' : ''}.');
  return ExitCode.ok;
}
