import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../domain/academic_plan.dart';
import '../domain/schedule_deadline.dart';
import '../domain/timetable.dart';
import '../l10n/generated/app_localizations.dart';
import 'academic_labels.dart';
import 'app_controller.dart';

Color? subjectColor(AcademicSubject? subject) =>
    subject?.color == null ? null : Color(subject!.color!);

typedef SubjectChoice = ({int? id});

Future<SubjectChoice?> chooseAcademicSubject(
  BuildContext context, {
  int? selected,
  bool allowEmpty = true,
  String? emptyLabel,
}) => showModalBottomSheet<SubjectChoice>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => _SubjectPicker(
    selected: selected,
    allowEmpty: allowEmpty,
    emptyLabel: emptyLabel,
  ),
);

class AcademicSubjectField extends StatelessWidget {
  const AcademicSubjectField({
    super.key,
    required this.subject,
    required this.id,
    required this.onTextChanged,
    required this.onSelected,
  });

  final String? subject;
  final int? id;
  final ValueChanged<String> onTextChanged;
  final ValueChanged<SubjectChoice> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    final l = AppLocalizations.of(context);
    if (c.academicStore == null) {
      return TextFormField(
        initialValue: subject,
        decoration: InputDecoration(labelText: l.chooseSubject),
        onChanged: onTextChanged,
      );
    }
    final current = c.registry.byId[id] ?? c.registry.match(subject);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.label_outline),
      title: Text(current?.name ?? subject ?? l.chooseSubject),
      subtitle: current != null || subject != null
          ? Text(l.chooseSubject)
          : null,
      trailing: const Icon(Icons.expand_more),
      onTap: () async {
        final choice = await chooseAcademicSubject(
          context,
          selected: current?.id,
        );
        if (choice != null && context.mounted) onSelected(choice);
      },
    );
  }
}

class _SubjectPicker extends StatefulWidget {
  const _SubjectPicker({
    required this.selected,
    required this.allowEmpty,
    this.emptyLabel,
  });
  final int? selected;
  final bool allowEmpty;
  final String? emptyLabel;
  @override
  State<_SubjectPicker> createState() => _SubjectPickerState();
}

class _SubjectPickerState extends State<_SubjectPicker> {
  String _query = '';
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final subjects = context
        .watch<AppController>()
        .registry
        .subjects
        .where(
          (s) => (!s.archived || s.id == widget.selected) && s.matches(_query),
        )
        .toList();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .85,
        child: ListView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 30),
          children: [
            Text(
              l.chooseSubject,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 10),
            TextField(
              decoration: InputDecoration(
                labelText: l.searchSubjects,
                prefixIcon: const Icon(Icons.search),
                border: const OutlineInputBorder(),
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Scaffold(
                      appBar: AppBar(title: Text(l.subjectsTitle)),
                      body: const AcademicSubjectsPanel(),
                    ),
                  ),
                ),
                icon: const Icon(Icons.add),
                label: Text(l.addSubject),
              ),
            ),
            if (widget.allowEmpty)
              ListTile(
                title: Text(widget.emptyLabel ?? l.emptySlot),
                leading: const Icon(Icons.remove_circle_outline),
                onTap: () => Navigator.of(context).pop((id: null)),
              ),
            if (subjects.isEmpty) ListTile(title: Text(l.noMatchingSubjects)),
            for (final s in subjects)
              ListTile(
                leading: Icon(Icons.book_outlined, color: subjectColor(s)),
                title: Text(s.name),
                subtitle: s.aliases.isEmpty
                    ? null
                    : Text(s.aliases.join(' · ')),
                selected: s.id == widget.selected,
                trailing: s.id == widget.selected
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.of(context).pop((id: s.id)),
              ),
          ],
        ),
      ),
    );
  }
}

String slotSubjectName(AppLocalizations l, SubjectRegistry registry, int? id) =>
    id == null ? l.noLessonSlot : registry.byId[id]?.name ?? l.unknownSubject;

String lessonTypeLabel(AppLocalizations l, LessonType type) => switch (type) {
  LessonType.regular => l.lessonRegular,
  LessonType.lecture => l.lessonLecture,
  LessonType.practical => l.lessonPractical,
};

String subjectWithLessonType(
  AppLocalizations l,
  String subject,
  LessonType? type,
) => type == null || type == LessonType.regular
    ? subject
    : '$subject · ${lessonTypeLabel(l, type)}';

Future<SlotRecurrence?> editSlotRecurrence(
  BuildContext context, {
  required SlotRecurrence initial,
  required String day,
  required int slot,
  required BellInterval? interval,
  bool allowAlternating = true,
}) => showModalBottomSheet<SlotRecurrence>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => _SlotRecurrenceSheet(
    initial: initial,
    day: day,
    slot: slot,
    interval: interval,
    allowAlternating: allowAlternating,
  ),
);

class _SlotRecurrenceSheet extends StatefulWidget {
  const _SlotRecurrenceSheet({
    required this.initial,
    required this.day,
    required this.slot,
    required this.interval,
    required this.allowAlternating,
  });

  final SlotRecurrence initial;
  final String day;
  final int slot;
  final BellInterval? interval;
  final bool allowAlternating;

  @override
  State<_SlotRecurrenceSheet> createState() => _SlotRecurrenceSheetState();
}

class _SlotRecurrenceSheetState extends State<_SlotRecurrenceSheet> {
  late SlotRecurrence _entry = widget.initial;

  void _setAssignment(bool even, int? id, LessonType type) {
    setState(
      () => _entry = _entry.alternating
          ? alternatingLesson(
              even ? _entry.odd : id,
              even ? id : _entry.even,
              oddType: even ? _entry.oddType : type,
              evenType: even ? type : _entry.evenType,
            )
          : weeklyLesson(id, id == null ? LessonType.regular : type),
    );
  }

  Future<void> _toggle(bool enabled) async {
    if (enabled) {
      setState(
        () => _entry = alternatingLesson(
          _entry.odd,
          _entry.odd,
          oddType: _entry.oddType,
          evenType: _entry.oddType,
        ),
      );
      return;
    }
    var selected = weeklyLesson(_entry.odd, _entry.oddType);
    if (_entry.odd != _entry.even || _entry.oddType != _entry.evenType) {
      final l = AppLocalizations.of(context);
      final registry = context.read<AppController>().registry;
      final choice = await showDialog<SlotRecurrence>(
        context: context,
        builder: (dialog) => SimpleDialog(
          title: Text(l.chooseWeeklySubject),
          children: [
            for (final (week, id, type) in [
              (l.oddWeek, _entry.odd, _entry.oddType),
              (l.evenWeek, _entry.even, _entry.evenType),
            ])
              SimpleDialogOption(
                onPressed: () =>
                    Navigator.of(dialog).pop(weeklyLesson(id, type)),
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    subjectWithLessonType(
                      l,
                      slotSubjectName(l, registry, id),
                      type,
                    ),
                  ),
                  subtitle: Text(week),
                ),
              ),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      selected = choice;
    }
    setState(() => _entry = selected);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final registry = context.watch<AppController>().registry;
    final theme = Theme.of(context);
    final interval = widget.interval;
    Widget selector(
      String label,
      int? id,
      LessonType type, {
      required bool even,
    }) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          key: ValueKey(even ? 'slot-subject-even' : 'slot-subject-primary'),
          title: Text(label),
          subtitle: Text(slotSubjectName(l, registry, id)),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            final choice = await chooseAcademicSubject(
              context,
              selected: id,
              emptyLabel: l.noLessonSlot,
            );
            if (mounted && choice != null) {
              _setAssignment(even, choice.id, type);
            }
          },
        ),
        if (id != null)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 16, end: 16),
            child: DropdownButton<LessonType>(
              key: ValueKey(even ? 'slot-type-even' : 'slot-type-primary'),
              value: type,
              isExpanded: true,
              underline: const SizedBox.shrink(),
              items: [
                for (final lessonType in LessonType.values)
                  DropdownMenuItem(
                    value: lessonType,
                    child: Text(lessonTypeLabel(l, lessonType)),
                  ),
              ],
              onChanged: (value) {
                if (value != null) _setAssignment(even, id, value);
              },
            ),
          ),
      ],
    );

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.day, style: theme.textTheme.labelLarge),
            Text(l.classLabel(widget.slot), style: theme.textTheme.titleLarge),
            Text(
              interval == null
                  ? l.outsideProfile
                  : '${clockLabel(interval.start)}–${clockLabel(interval.end)}',
            ),
            const SizedBox(height: 4),
            if (widget.allowAlternating)
              SwitchListTile(
                key: const ValueKey('slot-alternate'),
                contentPadding: EdgeInsets.zero,
                title: Text(l.lessonAlternate),
                value: _entry.alternating,
                onChanged: _toggle,
              ),
            selector(
              _entry.alternating ? l.oddWeek : l.lessonWeekly,
              _entry.odd,
              _entry.oddType,
              even: false,
            ),
            if (_entry.alternating)
              selector(l.evenWeek, _entry.even, _entry.evenType, even: true),
            const SizedBox(height: 8),
            FilledButton(
              key: const ValueKey('save-slot'),
              onPressed: () => Navigator.of(context).pop(
                _entry.odd == null && _entry.even == null
                    ? weeklyLesson(null)
                    : _entry,
              ),
              child: Text(l.saveLabel),
            ),
          ],
        ),
      ),
    );
  }
}

class AcademicSubjectsPanel extends StatefulWidget {
  const AcademicSubjectsPanel({super.key});
  @override
  State<AcademicSubjectsPanel> createState() => _AcademicSubjectsPanelState();
}

class _AcademicSubjectsPanelState extends State<AcademicSubjectsPanel> {
  final _name = TextEditingController();
  final _nameFocus = FocusNode();
  String _query = '';
  String? _error;
  bool _saving = false;
  @override
  void dispose() {
    _name.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    if (_saving) return;
    final entry = _name.text;
    if (entry.trim().isEmpty) {
      _nameFocus.requestFocus();
      return;
    }
    final l = AppLocalizations.of(context);
    final controller = context.read<AppController>();
    _saving = true;
    try {
      await controller.saveSubject(name: entry);
      if (mounted) {
        if (_name.text == entry) _name.clear();
        setState(() => _error = null);
      }
    } catch (_) {
      if (mounted) setState(() => _error = l.subjectConflict);
    } finally {
      _saving = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    final l = AppLocalizations.of(context);
    final subjects = controller.registry.subjects
        .where((s) => s.matches(_query))
        .toList();
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: _name,
          focusNode: _nameFocus,
          key: const ValueKey('new-subject'),
          onSubmitted: (_) => _add(),
          textInputAction: TextInputAction.done,
          onEditingComplete: () {},
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          decoration: InputDecoration(
            labelText: l.subjectName,
            errorText: _error,
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              onPressed: _add,
              tooltip: l.addSubject,
              icon: const Icon(Icons.add),
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (controller.registry.subjects.length > 7)
          TextField(
            onChanged: (value) => setState(() => _query = value),
            decoration: InputDecoration(
              labelText: l.searchSubjects,
              prefixIcon: const Icon(Icons.search),
            ),
          ),
        for (final subject in subjects)
          ListTile(
            key: ValueKey('registry-${subject.id}'),
            leading: Icon(Icons.book_outlined, color: subjectColor(subject)),
            title: Text(subject.name),
            subtitle: subject.archived
                ? Text(l.archivedSubject)
                : subject.aliases.isEmpty
                ? null
                : Text(subject.aliases.join(' · ')),
            trailing: IconButton(
              icon: const Icon(Icons.edit_outlined),
              tooltip: l.editSubject,
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => _SubjectDialog(subject),
              ),
            ),
          ),
      ],
    );
  }
}

class _SubjectDialog extends StatefulWidget {
  const _SubjectDialog(this.subject);
  final AcademicSubject subject;
  @override
  State<_SubjectDialog> createState() => _SubjectDialogState();
}

class _SubjectDialogState extends State<_SubjectDialog> {
  late final _name = TextEditingController(text: widget.subject.name);
  late final _aliases = TextEditingController(
    text: widget.subject.aliases.join(', '),
  );
  late int? _color = widget.subject.color;
  late bool _archived = widget.subject.archived;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _aliases.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l.editSubject),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            decoration: InputDecoration(
              labelText: l.subjectName,
              errorText: _error,
            ),
          ),
          TextField(
            controller: _aliases,
            decoration: InputDecoration(labelText: l.aliasesLabel),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<int>(
            isExpanded: true,
            initialValue: _color,
            decoration: InputDecoration(labelText: l.subjectColor),
            items: [
              for (final (color, label) in [
                (null, l.noColor),
                (0xff4768d7, l.colorBlue),
                (0xff9065d5, l.colorPurple),
                (0xff2b9469, l.colorGreen),
                (0xffc18027, l.colorAmber),
              ])
                DropdownMenuItem(value: color, child: Text(label)),
            ],
            onChanged: (value) => _color = value,
          ),
          SwitchListTile(
            value: _archived,
            title: Text(l.archivedSubject),
            onChanged: (value) => setState(() => _archived = value),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () async {
            final controller = context.read<AppController>();
            if (!await confirmScheduleEdit(
              context,
              title: l.removeUnusedSubject,
            )) {
              return;
            }
            final removed = await controller.removeUnusedSubject(
              widget.subject.id,
            );
            if (!context.mounted) return;
            if (removed) {
              Navigator.of(context).pop();
            } else {
              setState(() => _error = l.subjectInUse);
            }
          },
          child: Text(l.removeUnusedSubject),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.cancel),
        ),
        FilledButton(
          onPressed: () async {
            try {
              await context.read<AppController>().saveSubject(
                id: widget.subject.id,
                name: _name.text,
                aliases: _aliases.text.split(','),
                color: _color,
                archived: _archived,
              );
              if (context.mounted) Navigator.of(context).pop();
            } catch (_) {
              if (mounted) setState(() => _error = l.subjectConflict);
            }
          },
          child: Text(l.saveLabel),
        ),
      ],
    );
  }
}

class BellProfilesPanel extends StatelessWidget {
  const BellProfilesPanel({super.key});
  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    final plan = controller.academicPlan;
    final l = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        FilledButton.tonalIcon(
          onPressed: () => _edit(context, controller),
          icon: const Icon(Icons.add),
          label: Text(l.addProfile),
        ),
        for (final profile in plan.profiles)
          Card(
            child: ListTile(
              title: Text(profile.name),
              subtitle: Text(
                '${clockLabel(profile.start)}–${clockLabel(profile.end)} · ${profile.slots} ${l.slotCount.toLowerCase()}${plan.normal == profile.id ? '\n${l.normalProfile}' : ''}',
              ),
              onTap: () => _edit(context, controller, profile: profile),
              trailing: PopupMenuButton<VoidCallback>(
                onSelected: (action) => action(),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: () => _edit(
                      context,
                      controller,
                      profile: profile,
                      duplicate: true,
                    ),
                    child: Text(l.duplicateProfile),
                  ),
                  if (plan.normal != profile.id)
                    PopupMenuItem(
                      value: () => controller.saveAcademicPlan(
                        plan.copyWith(normal: profile.id),
                      ),
                      child: Text(l.defaultProfile),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _edit(
    BuildContext context,
    AppController controller, {
    BellProfile? profile,
    bool duplicate = false,
  }) async {
    final plan = controller.academicPlan;
    final result = await Navigator.of(context).push<BellProfile>(
      MaterialPageRoute(
        builder: (_) => BellProfileEditor(
          id: duplicate
              ? plan.nextProfileId
              : profile?.id ?? plan.nextProfileId,
          profile: profile,
          duplicate: duplicate,
        ),
      ),
    );
    if (result == null) return;
    final current = controller.academicPlan;
    await controller.saveAcademicPlan(
      current.copyWith(
        profiles: [...current.profiles.where((p) => p.id != result.id), result],
        normal: current.normal ?? result.id,
      ),
    );
  }
}

class BellProfileEditor extends StatefulWidget {
  const BellProfileEditor({
    super.key,
    required this.id,
    this.profile,
    this.duplicate = false,
  });
  final int id;
  final BellProfile? profile;
  final bool duplicate;
  @override
  State<BellProfileEditor> createState() => _BellProfileEditorState();
}

class _BellProfileEditorState extends State<BellProfileEditor> {
  late final _name = TextEditingController(
    text: widget.duplicate ? '' : widget.profile?.name,
  );
  late final _start = TextEditingController(
    text: widget.profile == null ? '' : clockLabel(widget.profile!.start),
  );
  late List<int?> _minutes = [...?widget.profile?.durations];
  int _revision = 0;
  bool _invalid = false;

  @override
  void initState() {
    super.initState();
    if (_minutes.isEmpty) _minutes = [null];
  }

  @override
  void dispose() {
    _name.dispose();
    _start.dispose();
    super.dispose();
  }

  void _resize(int slots) => setState(() {
    _minutes = List.generate(
      slots * 2 - 1,
      (i) => i < _minutes.length ? _minutes[i] : null,
    );
    _revision++;
  });

  Future<void> _bulk() async {
    final l = AppLocalizations.of(context);
    final result = await showDialog<(int?, int?)>(
      context: context,
      builder: (dialog) {
        final form = GlobalKey<FormState>();
        var lesson = '';
        var pause = '';
        String? validate(String? input, int minimum) {
          final text = input?.trim() ?? '';
          if (text.isEmpty) return null;
          final value = int.tryParse(text);
          return value != null && value >= minimum && value < 1440
              ? null
              : l.invalidTimes;
        }

        return AlertDialog(
          title: Text(l.bulkTimes),
          scrollable: true,
          content: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.appliesToAllIntervals),
                const SizedBox(height: 8),
                TextFormField(
                  key: const ValueKey('bulk-lesson'),
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: l.lessonMinutes),
                  onChanged: (text) => lesson = text,
                  validator: (text) => validate(text, 1),
                ),
                TextFormField(
                  key: const ValueKey('bulk-break'),
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: l.breakMinutes),
                  onChanged: (text) => pause = text,
                  validator: (text) => validate(text, 0),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialog).pop(),
              child: Text(l.cancel),
            ),
            FilledButton(
              onPressed: () {
                if (!form.currentState!.validate()) return;
                Navigator.of(dialog).pop((
                  int.tryParse(lesson.trim()),
                  int.tryParse(pause.trim()),
                ));
              },
              child: Text(l.apply),
            ),
          ],
        );
      },
    );
    if (result == null || !mounted) return;
    setState(() {
      for (var i = 0; i < _minutes.length; i++) {
        _minutes[i] = (i.isEven ? result.$1 : result.$2) ?? _minutes[i];
      }
      _revision++;
    });
  }

  Future<void> _editEnd(int index, int start, int? end) async {
    final l = AppLocalizations.of(context);
    var text = end == null ? '' : clockLabel(end);
    int? parseEnd(String value) =>
        value.trim() == '24:00' ? 1440 : parseClock(value);
    final value = await showDialog<int>(
      context: context,
      builder: (dialog) {
        final form = GlobalKey<FormState>();
        return AlertDialog(
          title: Text(l.endTime),
          scrollable: true,
          content: Form(
            key: form,
            child: TextFormField(
              initialValue: text,
              keyboardType: TextInputType.datetime,
              decoration: InputDecoration(
                labelText: l.endTime,
                hintText: 'HH:MM',
              ),
              onChanged: (value) => text = value,
              validator: (input) {
                final end = parseEnd(input ?? '');
                return end == null ||
                        end < start ||
                        (index.isEven && end == start)
                    ? l.invalidEnd
                    : null;
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialog).pop(),
              child: Text(l.cancel),
            ),
            FilledButton(
              onPressed: () {
                if (form.currentState!.validate()) {
                  Navigator.of(dialog).pop(parseEnd(text));
                }
              },
              child: Text(l.apply),
            ),
          ],
        );
      },
    );
    if (value == null || !mounted) return;
    setState(() {
      _minutes[index] = value - start;
      _revision++;
    });
  }

  void _save() {
    final profile = BellProfile(
      widget.id,
      _name.text.trim(),
      parseClock(_start.text) ?? -1,
      _minutes.map((value) => value ?? -1).toList(),
    );
    if (profile.valid) {
      Navigator.of(context).pop(profile);
    } else {
      setState(() => _invalid = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    var start = parseClock(_start.text);
    final rows = <Widget>[];
    for (final (index, minutes) in _minutes.indexed) {
      final previous = start;
      final lesson = index.isEven;
      final valid = minutes != null && minutes >= (lesson ? 1 : 0);
      final end = previous != null && valid && previous + minutes <= 1440
          ? previous + minutes
          : null;
      start = end;
      final theme = Theme.of(context);
      rows.add(
        Column(
          key: ValueKey('interval-row-$index'),
          children: [
            if (lesson) const Divider(height: 1),
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: lesson ? 0 : 12,
                top: lesson ? 5 : 1,
                bottom: lesson ? 5 : 1,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          lesson ? l.classLabel(index ~/ 2 + 1) : l.breakLabel,
                          style: lesson
                              ? theme.textTheme.titleSmall
                              : theme.textTheme.labelMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                        ),
                        Text(
                          '${previous == null ? '—' : clockLabel(previous)}–${end == null ? '—' : clockLabel(end)}',
                          key: ValueKey('interval-$index'),
                          style: theme.textTheme.labelMedium,
                        ),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: 85,
                    child: TextFormField(
                      key: ValueKey('duration-$index-$_revision'),
                      initialValue: minutes?.toString(),
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: l.durationMinutes,
                        isDense: true,
                      ),
                      onChanged: (value) => setState(() {
                        _minutes[index] = int.tryParse(value.trim());
                        _invalid = false;
                      }),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.schedule, size: 20),
                    tooltip: l.endTime,
                    onPressed: previous == null
                        ? null
                        : () => _editEnd(index, previous, end),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(l.editProfile)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _name,
            key: const ValueKey('profile-name'),
            decoration: InputDecoration(labelText: l.profileName),
          ),
          TextField(
            controller: _start,
            key: const ValueKey('first-start'),
            keyboardType: TextInputType.datetime,
            decoration: InputDecoration(
              labelText: l.firstStart,
              hintText: 'HH:MM',
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<int>(
            key: const ValueKey('bell-slots'),
            initialValue: (_minutes.length + 1) ~/ 2,
            decoration: InputDecoration(labelText: l.slotCount),
            items: [
              for (var i = 1; i <= 8; i++)
                DropdownMenuItem(value: i, child: Text('$i')),
            ],
            onChanged: (value) {
              if (value != null) _resize(value);
            },
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: _bulk,
              icon: const Icon(Icons.timelapse),
              label: Text(l.bulkTimes),
            ),
          ),
          if (_invalid)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                l.invalidTimes,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '${l.scheduleEnd} · ${start == null ? '—' : clockLabel(start)}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          ...rows,
        ],
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: FilledButton(onPressed: _save, child: Text(l.saveLabel)),
      ),
    );
  }
}

Future<bool> confirmScheduleEdit(BuildContext context, {String? title}) async {
  final l = AppLocalizations.of(context);
  return await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(title ?? l.confirmReplace),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialog).pop(false),
              child: Text(l.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialog).pop(true),
              child: Text(l.apply),
            ),
          ],
        ),
      ) ??
      false;
}

Future<void> editAcademicAnchor(
  BuildContext context,
  AppController controller,
) async {
  final l = AppLocalizations.of(context);
  var parity = controller.timetableAnchor?.parity ?? WeekParity.odd;
  final now = controller.timetableToday ?? controller.today;
  var chosen = controller.timetableAnchor?.monday ?? weekMonday(now);
  final saved = await showDialog<bool>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(l.weekAnchorLabel),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l.anchorHelp),
            TextButton(
              onPressed: () async {
                final date = await showDatePicker(
                  context: context,
                  initialDate: chosen,
                  firstDate: DateTime(2000),
                  lastDate: DateTime(2100),
                );
                if (date != null) setState(() => chosen = date);
              },
              child: Text(
                MaterialLocalizations.of(context).formatShortDate(chosen),
              ),
            ),
            DropdownButtonFormField<WeekParity>(
              initialValue: parity,
              items: [
                DropdownMenuItem(value: WeekParity.odd, child: Text(l.oddWeek)),
                DropdownMenuItem(
                  value: WeekParity.even,
                  child: Text(l.evenWeek),
                ),
              ],
              onChanged: (value) {
                if (value != null) parity = value;
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(),
            child: Text(l.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l.saveLabel),
          ),
        ],
      ),
    ),
  );
  if (saved == true) {
    await controller.saveTimetableAnchor(
      WeekAnchor(weekMonday(chosen), parity),
    );
  }
}
