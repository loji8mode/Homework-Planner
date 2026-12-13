import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../domain/date_utils.dart';
import '../domain/timetable.dart';
import '../l10n/generated/app_localizations.dart';
import 'app_controller.dart';

const List<String> _weekdayNames = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

String _formatTime(int startMinutes) {
  final h = startMinutes ~/ 60;
  final m = startMinutes % 60;
  return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
}

/// The user's class schedule: only used, deterministically, to fill in a
/// deadline when a task says something like "before the next class" and the
/// PC left it blank - never sent to the PC, and never a substitute for it.
class TimetablePage extends StatefulWidget {
  const TimetablePage({super.key});

  @override
  State<TimetablePage> createState() => _TimetablePageState();
}

class _TimetablePageState extends State<TimetablePage> {
  WeekParity? _view;

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    final today = c.timetableToday;
    final anchor = c.timetableAnchor;
    final current = today == null ? null : anchor?.parityOn(today);
    final view = _view ?? current ?? WeekParity.odd;
    final byWeekday = <int, List<TimetableSlot>>{};
    for (final slot in c.timetable.where((slot) => slot.weeks.includes(view))) {
      byWeekday.putIfAbsent(slot.weekday, () => []).add(slot);
    }

    final weekLabel = Text(
      current == null ? 'Current week: unknown' : 'Current week: ${current.name}',
    );
    final weekInfo = Text(
      [
        if (today != null) 'Week of ${formatIsoDate(weekMonday(today))}',
        c.settings.timezone,
        if (anchor != null)
          'Anchor ${formatIsoDate(anchor.monday)} (${anchor.parity.name})',
      ].join(' · '),
    );
    final anchorButton = TextButton(
      onPressed: () => _editAnchor(context, c),
      child: Text(anchor == null ? 'Set anchor' : 'Edit anchor'),
    );
    final stackAnchor = MediaQuery.sizeOf(context).width < 420 &&
        MediaQuery.textScalerOf(context).scale(14) > 21;

    return Scaffold(
      appBar: AppBar(title: Text(AppLocalizations.of(context).navSchedule)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 88),
        children: [
          ListTile(
            title: weekLabel,
            subtitle: weekInfo,
            trailing: stackAnchor ? null : anchorButton,
          ),
          if (stackAnchor)
            Align(alignment: AlignmentDirectional.centerStart, child: anchorButton),
          Center(
            child: SegmentedButton<WeekParity>(
              segments: const [
                ButtonSegment(value: WeekParity.odd, label: Text('Odd week')),
                ButtonSegment(value: WeekParity.even, label: Text('Even week')),
              ],
              selected: {view},
              onSelectionChanged: (selection) =>
                  setState(() => _view = selection.single),
            ),
          ),
          for (var weekday = 1; weekday <= 7; weekday++) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
              child: Text(
                _weekdayNames[weekday - 1],
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            if (byWeekday[weekday] == null)
              const Padding(
                padding: EdgeInsets.all(4),
                child: Text('No lessons'),
              ),
            for (final slot in byWeekday[weekday] ?? const <TimetableSlot>[])
              Card(
                child: ListTile(
                  leading: Text(_formatTime(slot.startMinutes)),
                  title: Text(slot.subject),
                  subtitle: Text(_weeksLabel(slot.weeks)),
                  trailing: IconButton(
                    tooltip: 'Delete ${slot.subject}',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => c.deleteTimetableSlot(slot.id!),
                  ),
                  onTap: () => _editSlot(context, slot),
                ),
              ),
          ],
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: 'Add lesson',
        onPressed: () => _editSlot(context, null),
        child: const Icon(Icons.add),
      ),
    );
  }

  Future<void> _editAnchor(
    BuildContext context,
    AppController controller,
  ) async {
    final result = await showDialog<({WeekAnchor? anchor})>(
      context: context,
      builder: (_) => _AnchorDialog(
        existing: controller.timetableAnchor,
        today: controller.timetableToday,
      ),
    );
    if (result != null) await controller.saveTimetableAnchor(result.anchor);
  }

  Future<void> _editSlot(BuildContext context, TimetableSlot? existing) async {
    final controller = context.read<AppController>();
    final saved = await showDialog<TimetableSlot>(
      context: context,
      builder: (_) => _SlotDialog(existing: existing),
    );
    if (saved != null) await controller.saveTimetableSlot(saved);
  }
}

String _weeksLabel(LessonWeeks weeks) => switch (weeks) {
  LessonWeeks.every => 'Every week',
  LessonWeeks.odd => 'Odd weeks only',
  LessonWeeks.even => 'Even weeks only',
};

class _AnchorDialog extends StatefulWidget {
  const _AnchorDialog({required this.existing, required this.today});

  final WeekAnchor? existing;
  final DateTime? today;

  @override
  State<_AnchorDialog> createState() => _AnchorDialogState();
}

class _AnchorDialogState extends State<_AnchorDialog> {
  late final TextEditingController _date;
  late WeekParity _parity;
  String? _error;

  @override
  void initState() {
    super.initState();
    final today = widget.today;
    final monday =
        widget.existing?.monday ?? (today == null ? null : weekMonday(today));
    _date = TextEditingController(
      text: monday == null ? '' : formatIsoDate(monday),
    );
    _parity = widget.existing?.parity ?? WeekParity.odd;
  }

  @override
  void dispose() {
    _date.dispose();
    super.dispose();
  }

  void _save() {
    final monday = parseIsoDate(_date.text.trim());
    if (monday == null || monday.weekday != DateTime.monday) {
      setState(() => _error = 'Enter a Monday in YYYY-MM-DD format.');
      return;
    }
    Navigator.of(context).pop((anchor: WeekAnchor(monday, _parity)));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Week parity anchor'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'Choose a Monday whose week parity you know. Weeks alternate from that date.',
        ),
        TextField(
          controller: _date,
          decoration: InputDecoration(
            labelText: 'Monday (YYYY-MM-DD)',
            errorText: _error,
          ),
        ),
        DropdownButtonFormField<WeekParity>(
          initialValue: _parity,
          decoration: const InputDecoration(labelText: 'Parity of that week'),
          items: const [
            DropdownMenuItem(value: WeekParity.odd, child: Text('Odd')),
            DropdownMenuItem(value: WeekParity.even, child: Text('Even')),
          ],
          onChanged: (parity) => setState(() => _parity = parity ?? _parity),
        ),
      ],
    ),
    actions: [
      if (widget.existing != null)
        TextButton(
          onPressed: () =>
              Navigator.of(context).pop<({WeekAnchor? anchor})>((anchor: null)),
          child: const Text('Clear anchor'),
        ),
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save anchor')),
    ],
  );
}

class _SlotDialog extends StatefulWidget {
  const _SlotDialog({required this.existing});

  final TimetableSlot? existing;

  @override
  State<_SlotDialog> createState() => _SlotDialogState();
}

class _SlotDialogState extends State<_SlotDialog> {
  late int _weekday;
  late TimeOfDay _time;
  late LessonWeeks _weeks;
  late final TextEditingController _subject;
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _weekday = e?.weekday ?? 1;
    _weeks = e?.weeks ?? LessonWeeks.every;
    _time = TimeOfDay(
      hour: (e?.startMinutes ?? 8 * 60) ~/ 60,
      minute: (e?.startMinutes ?? 8 * 60) % 60,
    );
    _subject = TextEditingController(text: e?.subject ?? '');
  }

  @override
  void dispose() {
    _subject.dispose();
    super.dispose();
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(context: context, initialTime: _time);
    if (mounted && picked != null) setState(() => _time = picked);
  }

  void _save() {
    final subject = _subject.text.trim();
    if (subject.isEmpty) {
      setState(() => _error = 'Enter a subject name.');
      return;
    }
    Navigator.of(context).pop(
      TimetableSlot(
        id: widget.existing?.id,
        weekday: _weekday,
        startMinutes: _time.hour * 60 + _time.minute,
        subject: subject,
        weeks: _weeks,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? 'Add lesson' : 'Edit lesson'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DropdownButton<int>(
            value: _weekday,
            isExpanded: true,
            items: [
              for (var w = 1; w <= 7; w++)
                DropdownMenuItem(value: w, child: Text(_weekdayNames[w - 1])),
            ],
            onChanged: (w) => setState(() => _weekday = w ?? _weekday),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _pickTime,
            child: Text('Start: ${_time.format(context)}'),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<LessonWeeks>(
            initialValue: _weeks,
            decoration: const InputDecoration(labelText: 'Repeats'),
            items: [
              for (final weeks in LessonWeeks.values)
                DropdownMenuItem(value: weeks, child: Text(_weeksLabel(weeks))),
            ],
            onChanged: (weeks) => setState(() => _weeks = weeks ?? _weeks),
          ),
          TextField(
            controller: _subject,
            decoration: InputDecoration(
              labelText: 'Subject',
              errorText: _error,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
