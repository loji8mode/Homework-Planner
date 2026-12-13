import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../domain/academic_plan.dart';
import '../domain/date_utils.dart';
import '../domain/schedule_progress.dart';
import '../domain/schedule_deadline.dart';
import '../domain/timetable.dart';
import '../l10n/generated/app_localizations.dart';
import 'academic_editors.dart';
import 'academic_labels.dart';
import 'schedule_summary.dart';
import 'app_controller.dart';

class _DayPicker extends StatelessWidget {
  const _DayPicker({
    required this.monday,
    required this.day,
    required this.select,
    this.showDates = false,
    this.today,
  });
  final DateTime monday;
  final int day;
  final ValueChanged<int> select;
  final bool showDates;
  final DateTime? today;

  @override
  Widget build(BuildContext context) {
    final label = DateFormat.E(Localizations.localeOf(context).languageCode);
    final colors = Theme.of(context).colorScheme;
    final material = MaterialLocalizations.of(context);
    return Row(
      children: [
        for (var i = 0; i < 6; i++)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Tooltip(
                message: material.formatFullDate(monday.add(Duration(days: i))),
                child: Semantics(
                  button: true,
                  selected: day == i + 1,
                  label: material.formatFullDate(monday.add(Duration(days: i))),
                  child: Material(
                    color: day == i + 1
                        ? Theme.of(context).colorScheme.primaryContainer
                        : Theme.of(context).colorScheme.surfaceContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(13),
                      side:
                          today != null &&
                              formatIsoDate(today!) ==
                                  formatIsoDate(monday.add(Duration(days: i)))
                          ? BorderSide(color: colors.primary)
                          : BorderSide.none,
                    ),
                    child: InkWell(
                      key: ValueKey('schedule-day-${i + 1}'),
                      borderRadius: BorderRadius.circular(13),
                      onTap: () => select(i + 1),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    label.format(monday.add(Duration(days: i))),
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelMedium,
                                  ),
                                ),
                                if (showDates)
                                  Text(
                                    '${monday.add(Duration(days: i)).day}',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class AcademicSchedulePage extends StatefulWidget {
  const AcademicSchedulePage({
    super.key,
    required this.active,
    required this.openHomework,
  });
  final bool active;
  final ValueChanged<int> openHomework;
  @override
  State<AcademicSchedulePage> createState() => _AcademicSchedulePageState();
}

class _AcademicSchedulePageState extends State<AcademicSchedulePage> {
  DateTime? _monday;
  int? _day;
  Timer? _ticker;
  late final AppLifecycleListener _lifecycle;
  bool _foreground = true;
  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = state == AppLifecycleState.resumed;
        _listen();
        if (_foreground && widget.active && mounted) setState(() {});
      },
    );
    _listen();
  }

  @override
  void didUpdateWidget(covariant AcademicSchedulePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _listen();
  }

  void _listen() {
    _ticker?.cancel();
    if (widget.active && _foreground) {
      final now = context.read<AppController>().today;
      _ticker = Timer(Duration(seconds: 60 - now.second), () {
        if (!mounted) return;
        setState(() {});
        _listen();
      });
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    final l = AppLocalizations.of(context);
    final m = MaterialLocalizations.of(context);
    final plan = c.academicPlan;
    final now = c.timetableToday ?? c.today;
    final monday = _monday ?? weekMonday(now);
    final day = _day ?? now.weekday;
    final date = monday.add(Duration(days: day - 1));
    final isToday = formatIsoDate(date) == formatIsoDate(now);
    final parity = c.timetableAnchor?.parityOn(date);
    final profile = plan.profileOn(date);
    final canEditDate = profile != null && day <= DateTime.saturday;
    final old = c.timetable.where(
      (slot) =>
          slot.weekday == day &&
          (parity == null || slot.weeks.includes(parity)) &&
          !plan.adoptedLegacy.contains(slot.id),
    );
    final progress = ScheduleProgress(
      date: date,
      now: now,
      lessons: plan.lessonsOn(date, parity),
    );
    final saturday = monday.add(const Duration(days: 5));
    final lang = Localizations.localeOf(context).languageCode;
    final range = monday.month != saturday.month
        ? '${m.formatShortMonthDay(monday)} – ${m.formatShortMonthDay(saturday)}'
        : lang == 'uk'
        ? '${monday.day}–${DateFormat('d MMMM', lang).format(saturday)}'
        : '${m.formatShortMonthDay(monday)}–${saturday.day}';

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 48,
        title: Text(l.navSchedule),
        actions: [
          IconButton(
            tooltip: l.dateChanges,
            icon: const Icon(Icons.event_note_outlined),
            onPressed: canEditDate
                ? () => openScheduleDateChanges(context, date, parity)
                : null,
          ),
          IconButton(
            tooltip: l.editSchedule,
            icon: const Icon(Icons.edit_calendar_outlined),
            onPressed: () => openScheduleTools(context),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 22),
        children: [
          if (plan.review)
            TextButton.icon(
              icon: const Icon(Icons.rule),
              label: Text(l.reviewSchedule),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => AcademicSetupPage(
                    review: true,
                    connect: () => Navigator.of(context).pop(),
                  ),
                ),
              ),
            ),
          Row(
            children: [
              IconButton(
                tooltip: l.previousWeek,
                icon: const Icon(Icons.chevron_left),
                onPressed: () => setState(
                  () => _monday = monday.subtract(const Duration(days: 7)),
                ),
              ),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      range,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    if (plan.hasAlternating)
                      Text(
                        parity == null
                            ? l.weekUnknown
                            : parity == WeekParity.odd
                            ? l.oddWeek
                            : l.evenWeek,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: l.nextWeek,
                icon: const Icon(Icons.chevron_right),
                onPressed: () => setState(
                  () => _monday = monday.add(const Duration(days: 7)),
                ),
              ),
            ],
          ),
          _DayPicker(
            monday: monday,
            day: day,
            showDates: true,
            today: now,
            select: (value) => setState(() => _day = value),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  isToday
                      ? '${l.today} · ${m.formatShortMonthDay(date)}'
                      : m.formatMediumDate(date),
                  key: const ValueKey('selected-schedule-date'),
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                if (profile != null)
                  TextButton.icon(
                    onPressed: canEditDate
                        ? () => openScheduleDateChanges(context, date, parity)
                        : null,
                    icon: const Icon(Icons.access_time, size: 15),
                    label: Text(profile.name),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
              ],
            ),
          ),
          if (progress.lastEnd != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ScheduleSummary(progress: progress, registry: c.registry),
            ),
          if (progress.lessons.isEmpty && old.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 30),
              child: Center(child: Text(l.noLessons)),
            ),
          for (final row in progress.lessons) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: DailyClassCard(
                key: ValueKey('daily-lesson-${row.slot}'),
                row: row,
                current: row == progress.current,
                subject: c.registry.byId[row.subjectId],
                open: () => widget.openHomework(row.subjectId),
              ),
            ),
            if (progress.gapsAfter[row.slot] case final gap?)
              DailyScheduleGap(
                key: ValueKey('daily-gap-after-${row.slot}'),
                gap: gap,
              ),
          ],
          if (old.isNotEmpty) ...[
            Text(l.legacyUnplaced),
            for (final slot in old)
              ListTile(
                title: Text(
                  c.registry.match(slot.subject, historical: true)?.name ??
                      slot.subject,
                ),
                subtitle: Text(clockLabel(slot.startMinutes)),
              ),
          ],
        ],
      ),
    );
  }
}

void openScheduleTools(BuildContext context) =>
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const _ScheduleTools()));

class _ScheduleTools extends StatelessWidget {
  const _ScheduleTools();
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    void open(String label, Widget body) => Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(label)),
          body: body,
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(l.editSchedule)),
      body: ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.book_outlined),
            title: Text(l.subjectsTitle),
            onTap: () => open(l.subjectsTitle, const AcademicSubjectsPanel()),
          ),
          ListTile(
            leading: const Icon(Icons.schedule),
            title: Text(l.bellSchedules),
            onTap: () => open(l.bellSchedules, const BellProfilesPanel()),
          ),
          ListTile(
            leading: const Icon(Icons.calendar_view_week),
            title: Text(l.weeklyTimetable),
            onTap: () => open(l.weeklyTimetable, const AcademicWeekEditor()),
          ),
        ],
      ),
    );
  }
}

class AcademicWeekEditor extends StatefulWidget {
  const AcademicWeekEditor({super.key});
  @override
  State<AcademicWeekEditor> createState() => _AcademicWeekEditorState();
}

class _AcademicWeekEditorState extends State<AcademicWeekEditor> {
  int _day = 1;
  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    final l = AppLocalizations.of(context);
    final plan = c.academicPlan;
    final profile = plan.profiles
        .where((profile) => profile.id == plan.normal)
        .firstOrNull;
    final monday = weekMonday(c.today);
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        _DayPicker(
          monday: monday,
          day: _day,
          select: (value) => setState(() => _day = value),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 7),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  DateFormat.EEEE(Localizations.localeOf(context).languageCode)
                      .format(monday.add(Duration(days: _day - 1))),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              PopupMenuButton<VoidCallback>(
                onSelected: (action) => action(),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: () => _copy(context, c, monday),
                    child: Text(l.copyDay),
                  ),
                  if (plan.hasAlternating || c.timetableAnchor != null)
                    PopupMenuItem(
                      value: () => editAcademicAnchor(context, c),
                      child: Text(l.weekAnchorLabel),
                    ),
                  PopupMenuItem(
                    value: () async {
                      if (!await confirmScheduleEdit(context)) return;
                      await c.saveAcademicPlan(c.academicPlan.clearDay(_day));
                    },
                    child: Text(l.clearDay),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (profile == null) Text(l.noProfile),
        for (final slot in _editableSlots(plan, profile))
          _slot(context, c, profile, slot),
      ],
    );
  }

  Iterable<int> _editableSlots(AcademicPlan plan, BellProfile? profile) sync* {
    for (var slot = 1; slot <= 8; slot++) {
      if (slot <= (profile?.slots ?? 0) ||
          plan.recurrence(_day, slot).odd != null ||
          plan.recurrence(_day, slot).even != null) {
        yield slot;
      }
    }
  }

  Widget _slot(
    BuildContext context,
    AppController c,
    BellProfile? profile,
    int slot,
  ) {
    final l = AppLocalizations.of(context);
    final day = _day;
    final entry = c.academicPlan.recurrence(day, slot);
    final interval = profile?.lessons.elementAtOrNull(slot - 1);
    final occupied = entry.odd != null || entry.even != null;
    String subject(int? id, LessonType type) => subjectWithLessonType(
      l,
      slotSubjectName(l, c.registry, id),
      id == null ? null : type,
    );
    return Card(
      child: ListTile(
        key: ValueKey('edit-slot-$slot'),
        leading: Icon(
          occupied ? Icons.book_outlined : Icons.add_circle_outline,
          color: subjectColor(c.registry.byId[entry.odd ?? entry.even]),
        ),
        title: Text(l.classLabel(slot)),
        subtitle: Text(
          [
            interval == null
                ? l.outsideProfile
                : '${clockLabel(interval.start)}–${clockLabel(interval.end)}',
            if (entry.alternating) ...[
              '${l.oddWeek} · ${subject(entry.odd, entry.oddType)}',
              '${l.evenWeek} · ${subject(entry.even, entry.evenType)}',
            ] else
              subject(entry.odd, entry.oddType),
          ].join('\n'),
        ),
        trailing: occupied && _editableSlots(c.academicPlan, profile).length > 1
            ? IconButton(
                tooltip: l.moveSwap,
                icon: const Icon(Icons.swap_vert),
                onPressed: () => _swap(context, c, slot, profile),
              )
            : null,
        onTap: () async {
          final choice = await editSlotRecurrence(
            context,
            initial: entry,
            day: DateFormat.EEEE(Localizations.localeOf(context).languageCode)
                .format(weekMonday(c.today).add(Duration(days: day - 1))),
            slot: slot,
            interval: interval,
          );
          if (choice == null || choice == entry || !context.mounted) return;
          final latest = c.academicPlan;
          final needsAnchor =
              choice.alternating &&
              !latest.hasAlternating &&
              c.timetableAnchor == null;
          await c.saveAcademicPlan(latest.setRecurrence(day, slot, choice));
          if (needsAnchor && context.mounted) {
            await editAcademicAnchor(context, c);
          }
        },
      ),
    );
  }

  Future<void> _copy(
    BuildContext context,
    AppController c,
    DateTime monday,
  ) async {
    final l = AppLocalizations.of(context);
    final m = MaterialLocalizations.of(context);
    final to = await showDialog<int>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(l.copyDay),
        children: [
          for (var day = 1; day <= 6; day++)
            if (day != _day)
              SimpleDialogOption(
                onPressed: () => Navigator.of(dialog).pop(day),
                child: Text(
                  m.formatFullDate(monday.add(Duration(days: day - 1))),
                ),
              ),
        ],
      ),
    );
    if (to != null && context.mounted && await confirmScheduleEdit(context)) {
      await c.saveAcademicPlan(c.academicPlan.copyDay(_day, to));
    }
  }

  Future<void> _swap(
    BuildContext context,
    AppController c,
    int from,
    BellProfile? profile,
  ) async {
    final l = AppLocalizations.of(context);
    final to = await showDialog<int>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(l.moveSwap),
        children: [
          for (final slot in _editableSlots(c.academicPlan, profile))
            if (slot != from)
              SimpleDialogOption(
                onPressed: () => Navigator.of(dialog).pop(slot),
                child: Text(l.classLabel(slot)),
              ),
        ],
      ),
    );
    if (to == null) return;
    final plan = c.academicPlan;
    final a = plan.recurrence(_day, from);
    final b = plan.recurrence(_day, to);
    await c.saveAcademicPlan(
      plan.setRecurrence(_day, from, b).setRecurrence(_day, to, a),
    );
  }
}

Future<void> openScheduleDateChanges(BuildContext context, DateTime date, WeekParity? parity) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => _DateChanges(date: date, parity: parity),
    ),
  );
}

class _DateChanges extends StatelessWidget {
  const _DateChanges({required this.date, required this.parity});
  final DateTime date;
  final WeekParity? parity;

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    final l = AppLocalizations.of(context);
    final plan = c.academicPlan;
    final profile = plan.profileOn(date);
    return Scaffold(
      appBar: AppBar(title: Text(l.dateChanges)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(MaterialLocalizations.of(context).formatFullDate(date)),
          ListTile(
            title: Text(l.temporaryProfile),
            subtitle: profile == null ? null : Text(profile.name),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => _profile(context, c),
          ),
          for (var i = 1; i <= 8; i++)
            if (i <= (profile?.slots ?? 0) ||
                plan.recurrence(date.weekday, i).odd != null ||
                plan.recurrence(date.weekday, i).even != null ||
                plan.exceptions.containsKey(plan.exceptionKey(date, i)))
              _slot(context, c, i, profile),
        ],
      ),
    );
  }

  Future<void> _profile(BuildContext context, AppController c) async {
    final l = AppLocalizations.of(context);
    final plan = c.academicPlan;
    final id = await showDialog<int>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(l.temporaryProfile),
        children: [
          if (plan.normal != null)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialog).pop(plan.normal),
              child: Text(l.returnNormal),
            ),
          for (final profile in plan.profiles.where((p) => p.id != plan.normal))
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialog).pop(profile.id),
              child: Text(profile.name),
            ),
        ],
      ),
    );
    if (id == null || !context.mounted) return;
    final useRange = await showDialog<bool>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(l.temporaryProfile),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(MaterialLocalizations.of(dialog).formatFullDate(date)),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l.chooseRange),
          ),
        ],
      ),
    );
    if (!context.mounted || useRange == null) return;
    DateTimeRange? range;
    if (useRange) {
      range = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2000),
        lastDate: DateTime(2100),
        initialDateRange: DateTimeRange(start: date, end: date),
      );
      if (range == null) return;
    }
    final override = (
      from: formatIsoDate(range?.start ?? date),
      through: formatIsoDate(range?.end ?? date),
      profileId: id,
    );
    final current = c.academicPlan;
    await c.saveAcademicPlan(
      current.copyWith(
        overrides: [
          ...current.overrides.where(
            (o) => o.from != override.from || o.through != override.through,
          ),
          override,
        ],
      ),
    );
  }

  Widget _slot(
    BuildContext context,
    AppController c,
    int slot,
    BellProfile? profile,
  ) {
    final l = AppLocalizations.of(context);
    final plan = c.academicPlan;
    final changed = plan.exceptions.containsKey(plan.exceptionKey(date, slot));
    final id = plan.subjectOn(date, slot, parity);
    final recurring = plan.recurrence(date.weekday, slot);
    final unresolved =
        !changed && parity == null && recurring.odd != recurring.even;
    final interval = profile?.lessons.elementAtOrNull(slot - 1);
    final subject = c.registry.byId[id];
    return ListTile(
      key: ValueKey('date-slot-$slot'),
      leading: Icon(
        id == null ? Icons.add_circle_outline : Icons.book_outlined,
        color: subjectColor(subject),
      ),
      title: Text(l.classLabel(slot)),
      subtitle: Text(
        [
          id == null
              ? (changed
                    ? l.cancelledLesson
                    : unresolved
                    ? l.weekUnknown
                    : l.vacantSlot)
              : subjectWithLessonType(
                  l,
                  subject?.name ?? l.unknownSubject,
                  plan.lessonTypeOn(date, slot, parity),
                ),
          interval == null
              ? l.outsideProfile
              : '${clockLabel(interval.start)}–${clockLabel(interval.end)}',
        ].join(' · '),
      ),
      onTap: () => _apply(context, c, slot, id, 'replace'),
      trailing: id == null && !changed && !unresolved
          ? null
          : PopupMenuButton<String>(
              onSelected: (value) => _apply(context, c, slot, id, value),
              itemBuilder: (_) => [
                if (id != null || unresolved)
                  PopupMenuItem(value: 'cancel', child: Text(l.cancelLesson)),
                if (id != null && plan.lessonTypeOn(date, slot, parity) != null)
                  PopupMenuItem(value: 'move', child: Text(l.moveLesson)),
                if (changed)
                  PopupMenuItem(value: 'restore', child: Text(l.restoreLesson)),
              ],
            ),
    );
  }

  Future<void> _apply(
    BuildContext context,
    AppController c,
    int slot,
    int? id,
    String action,
  ) async {
    final l = AppLocalizations.of(context);
    final plan = c.academicPlan;
    final key = plan.exceptionKey(date, slot);
    final type = plan.lessonTypeOn(date, slot, parity);
    switch (action) {
      case 'restore':
        await c.saveAcademicPlan(c.academicPlan.restoreDateSlot(key));
      case 'cancel':
        await c.saveAcademicPlan(c.academicPlan.changeDateSlot(key, null));
      case 'replace':
        final choice = await editSlotRecurrence(
          context,
          initial: weeklyLesson(id, type ?? LessonType.regular),
          day: MaterialLocalizations.of(context).formatFullDate(date),
          slot: slot,
          interval: plan.profileOn(date)?.lessons.elementAtOrNull(slot - 1),
          allowAlternating: false,
        );
        if (choice == null || !context.mounted) return;
        if (choice.odd == id && choice.oddType == type) return;
        await c.saveAcademicPlan(
          c.academicPlan.changeDateSlot(key, choice.odd, type: choice.oddType),
        );
      case 'move':
        final targetDate = await showDatePicker(
          context: context,
          initialDate: date,
          firstDate: DateTime(2000),
          lastDate: DateTime(2100),
          selectableDayPredicate: (day) => day.weekday <= 6,
        );
        if (targetDate == null || !context.mounted) return;
        final target = await showDialog<int>(
          context: context,
          builder: (dialog) => SimpleDialog(
            title: Text(l.moveLesson),
            children: [
              for (
                var i = 1;
                i <= (plan.profileOn(targetDate)?.slots ?? 0);
                i++
              )
                if (i != slot ||
                    formatIsoDate(targetDate) != formatIsoDate(date))
                  SimpleDialogOption(
                    onPressed: () => Navigator.of(dialog).pop(i),
                    child: Text(l.classLabel(i)),
                  ),
            ],
          ),
        );
        if (target == null ||
            !context.mounted ||
            !await confirmScheduleEdit(context)) {
          return;
        }
        if (type == null) return;
        final targetKey = plan.exceptionKey(targetDate, target);
        await c.saveAcademicPlan(
          c.academicPlan
              .changeDateSlot(key, null)
              .changeDateSlot(targetKey, id, type: type),
        );
    }
  }
}

class AcademicSetupPage extends StatefulWidget {
  const AcademicSetupPage({
    super.key,
    this.review = false,
    required this.connect,
  });
  final bool review;
  final VoidCallback connect;
  @override
  State<AcademicSetupPage> createState() => _AcademicSetupPageState();
}

class _AcademicSetupPageState extends State<AcademicSetupPage> {
  bool _saving = false;
  bool _saveFailed = false;

  Future<void> _step(AppController c, int value, {bool connect = false}) async {
    if (_saving) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      await c.saveAcademicPlan(
        c.academicPlan.copyWith(
          step: value,
          review: value < 4 && widget.review,
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(() {
          _saveFailed = true;
          _saving = false;
        });
      }
      return;
    }
    if (!mounted) {
      if (connect) widget.connect();
      return;
    }
    setState(() => _saving = false);
    if (value == 4 && widget.review) Navigator.of(context).pop();
    if (connect && !widget.review) widget.connect();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    final l = AppLocalizations.of(context);
    final plan = c.academicPlan;
    final step = widget.review && plan.step == 4 ? 0 : plan.step.clamp(0, 3);
    final title = [
      l.subjectsTitle,
      l.bellSchedules,
      l.weeklyTimetable,
      l.finishSetup,
    ][step];
    final help = [
      l.setupSubjectHint,
      l.setupBellHint,
      l.setupWeekHint,
      l.setupSummaryHint,
    ][step];
    final canContinue = switch (step) {
      0 => c.registry.active.isNotEmpty,
      1 => plan.normal != null,
      _ => true,
    };
    final body = switch (step) {
      0 => const AcademicSubjectsPanel(),
      1 => const BellProfilesPanel(),
      2 => const AcademicWeekEditor(),
      _ => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListTile(
            leading: const Icon(Icons.book_outlined),
            title: Text(l.subjectsTitle),
            trailing: Text('${c.registry.active.length}'),
          ),
          ListTile(
            leading: const Icon(Icons.schedule),
            title: Text(l.bellSchedules),
            trailing: Text('${plan.profiles.length}'),
          ),
          ListTile(
            leading: const Icon(Icons.calendar_view_week),
            title: Text(l.weeklyTimetable),
            subtitle: plan.week.isEmpty ? Text(l.weekEmptyHint) : null,
            trailing: Text('${plan.assignedSlotCount}'),
          ),
          if (!widget.review && c.connection?.llamaReachable != true)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(l.setupOfflineProcessing),
            ),
          if (!widget.review)
            OutlinedButton.icon(
              onPressed: _saving ? null : () => _step(c, 4, connect: true),
              label: Text(l.connectSources),
              icon: const Icon(Icons.link),
            ),
        ],
      ),
    };
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l.setupStep(step + 1),
            style: Theme.of(context).textTheme.labelMedium,
          ),
          const SizedBox(height: 5),
          LinearProgressIndicator(value: (step + 1) / 4),
          const SizedBox(height: 9),
          Text(title, style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 4),
          Text(help),
          if (!canContinue)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(step == 0 ? l.noSubjectsYet : l.noProfile),
            ),
          if (_saveFailed)
            Text(
              l.setupSaveFailed,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (widget.review && step == 1 && c.timetable.isNotEmpty)
            Text(l.legacyNote),
        ],
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(l.setupTitle)),
      body: SafeArea(
        top: false,
        bottom: false,
        // Keep the same body mounted as the keyboard changes the viewport.
        child: NestedScrollView(
          key: ValueKey(step),
          headerSliverBuilder: (_, _) => [SliverToBoxAdapter(child: header)],
          body: body,
        ),
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 4, 16, 10),
        child: Wrap(
          alignment: step == 0 ? WrapAlignment.end : WrapAlignment.spaceBetween,
          spacing: 12,
          children: [
            if (step > 0)
              TextButton(
                onPressed: _saving ? null : () => _step(c, step - 1),
                child: Text(l.backLabel),
              ),
            FilledButton(
              key: const ValueKey('setup-next'),
              onPressed: _saving || !canContinue
                  ? null
                  : () => _step(c, step + 1),
              child: Text(step == 3 ? l.finishSetup : l.continueSetup),
            ),
          ],
        ),
      ),
    );
  }
}
