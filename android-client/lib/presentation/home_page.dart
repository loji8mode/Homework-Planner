import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../domain/task.dart';
import '../domain/urgency.dart';
import '../l10n/generated/app_localizations.dart';
import 'app_controller.dart';
import 'homework_components.dart';
import 'homework_dashboard.dart';
import 'homework_localization.dart';
import 'homework_subject_picker.dart';
import 'homework_subjects.dart';
import 'task_detail_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.requestedSubject, this.requestRevision = 0});
  final int? requestedSubject;
  final int requestRevision;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  bool _showSearch = false;
  HomeworkView _view = HomeworkView.todo;
  HomeworkCategory? _category;
  Set<String> _selectedSubjects = {};
  HomeworkFilters _filters = const HomeworkFilters();

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.requestRevision != oldWidget.requestRevision && widget.requestedSubject != null) {
      _reset();
      _view = HomeworkView.all;
      _selectedSubjects = {'subject_${widget.requestedSubject}'};
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _reset() {
    _search.clear();
    setState(() {
      _showSearch = false;
      _view = HomeworkView.todo;
      _category = null;
      _filters = const HomeworkFilters();
      _selectedSubjects = {};
    });
  }

  void _toggleSearch() {
    if (_showSearch) _search.clear();
    setState(() => _showSearch = !_showSearch);
    if (_showSearch) _searchFocus.requestFocus();
  }

  Future<void> _openFilters() async {
    final filters = await showDialog<HomeworkFilters>(
      context: context,
      builder: (_) => _HomeworkFiltersDialog(filters: _filters),
    );
    if (!mounted || filters == null) return;
    setState(() {
      _filters = filters;
      // An explicitly selected status should be reachable from any tab.
      if (_category == null &&
          (filters.status != null || filters.showClosed == true)) {
        _view = HomeworkView.all;
      }
    });
  }

  Future<void> _chooseSubjects(
    HomeworkSubjects subjects,
    List<HomeworkEntry> relevant,
  ) async {
    final selection = await showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => HomeworkSubjectPicker(
        options: subjects.options(relevant),
        selected: _selectedSubjects,
        total: relevant.length,
        matches: (option, query) => subjects.optionMatches(option, query, AppLocalizations.of(context).unknownSubject),
      ),
    );
    if (!mounted || selection == null) return;
    setState(() => _selectedSubjects = selection);
  }

  void _selectCategory(HomeworkCategory category) {
    setState(() {
      _category = _category == category ? null : category;
      _view = _category == HomeworkCategory.needsVerification
          ? HomeworkView.verification
          : HomeworkView.todo;
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppController>();
    final today = controller.today;
    final entries = [
      for (final task in controller.tasks)
        HomeworkEntry(task, today, subjectName: controller.registry.byId[task.subjectId]?.name),
    ];
    final l10n = AppLocalizations.of(context);
    final subjects = HomeworkSubjects(
      entries,
      college: controller.collegeSubjects,
      registry: controller.academicStore == null ? null : controller.registry,
      timetable: controller.timetable.map((slot) => slot.subject),
    );
    final subjectScope = matchHomework(
      entries,
      view: _view,
      category: _category,
      search: _search.text,
      filters: _filters,
    ).toList();
    bool selected(HomeworkEntry entry) =>
        subjects.matches(entry, _selectedSubjects);
    final counts = homeworkCounts(
      matchHomework(
        entries.where(selected),
        view: HomeworkView.all,
        search: _search.text,
        filters: _filters,
      ),
    );
    final visible = sortHomework(subjectScope.where(selected), _filters.sort);
    final subjectLabel = switch (_selectedSubjects.length) {
      0 => l10n.allSubjects,
      1 => subjects.nameOf(_selectedSubjects.single) ?? l10n.unknownSubject,
      _ => l10n.subjectsSelected(_selectedSubjects.length),
    };
    final rows = <(HomeworkSection?, HomeworkEntry?)>[];
    HomeworkSection? lastSection;
    for (final entry in visible) {
      if (_filters.sort == HomeworkSort.deadline &&
          entry.section != lastSection) {
        rows.add((entry.section, null));
        lastSection = entry.section;
      }
      rows.add((null, entry));
    }
    final constrained =
        _category != null ||
        _selectedSubjects.isNotEmpty ||
        _filters.active ||
        _search.text.trim().isNotEmpty;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final available = constraints.maxWidth;
            // The Android view can briefly report zero width during startup.
            if (available < 56) return const SizedBox.shrink();
            final gutter = available >= 760 ? 28.0 : 16.0;
            final horizontal = available > 1016
                ? (available - 960) / 2
                : gutter;
            final contentWidth = available - horizontal * 2;
            final desktop =
                theme.platform != TargetPlatform.android &&
                theme.platform != TargetPlatform.iOS;
            final columns =
                desktop &&
                    contentWidth >= 700 &&
                    MediaQuery.textScalerOf(context).scale(14) < 20
                ? 4
                : 2;
            const gap = 8.0;
            final tileWidth = (contentWidth - gap * (columns - 1)) / columns;

            return CustomScrollView(
              key: const PageStorageKey('homework-scroll'),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(horizontal, 12, horizontal, 2),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          MaterialLocalizations.of(context)
                              .formatFullDate(today),
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: colors.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Expanded(
                              child: Semantics(
                                header: true,
                                child: Text(
                                  l10n.homeworkHeading,
                                  style: theme.textTheme.headlineMedium
                                      ?.copyWith(
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: -.8,
                                      ),
                                ),
                              ),
                            ),
                            IconButton(
                              isSelected: _showSearch,
                              tooltip: _showSearch
                                  ? l10n.closeSearch
                                  : l10n.searchHomework,
                              icon: const Icon(Icons.search_rounded),
                              selectedIcon: const Icon(Icons.close_rounded),
                              onPressed: _toggleSearch,
                            ),
                            IconButton.filledTonal(
                              tooltip: l10n.filtersAndSorting,
                              icon: Badge(
                                isLabelVisible: _filters.active,
                                child: const Icon(Icons.tune_rounded),
                              ),
                              onPressed: _openFilters,
                            ),
                          ],
                        ),
                        AnimatedSize(
                          duration: const Duration(milliseconds: 160),
                          alignment: Alignment.topCenter,
                          child: _showSearch
                              ? Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child: TextField(
                                    controller: _search,
                                    focusNode: _searchFocus,
                                    onChanged: (_) => setState(() {}),
                                    textInputAction: TextInputAction.search,
                                    decoration: InputDecoration(
                                      labelText: l10n.searchHomework,
                                      hintText: l10n.searchHomeworkHint,
                                      border: const OutlineInputBorder(),
                                      prefixIcon: const Icon(
                                        Icons.search_rounded,
                                      ),
                                    ),
                                  ),
                                )
                              : const SizedBox(width: double.infinity),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: gap,
                          runSpacing: gap,
                          children: [
                            for (final category in HomeworkCategory.values)
                              SizedBox(
                                width: tileWidth,
                                child: HomeworkSummaryCard(
                                  key: ValueKey(category),
                                  category: category,
                                  count: counts[category]!,
                                  selected: _category == category,
                                  onTap: () => _selectCategory(category),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Wrap(
                          spacing: 8,
                          runSpacing: 2,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            for (final view in HomeworkView.values)
                              ChoiceChip(
                                key: ValueKey(view),
                                label: Text(l10n.viewName(view)),
                                selected: _view == view,
                                showCheckmark: false,
                                onSelected: (_) => setState(() {
                                  _view = view;
                                  _category = null;
                                }),
                              ),
                          ],
                        ),
                        _SubjectFilterRow(
                          label: subjectLabel,
                          open: () => _chooseSubjects(subjects, subjectScope),
                          clear: _selectedSubjects.isEmpty
                              ? null
                              : () => setState(_selectedSubjects.clear),
                          reset: constrained || _view != HomeworkView.todo
                              ? _reset
                              : null,
                        ),
                      ],
                    ),
                  ),
                ),
                if (visible.isEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontal,
                      18,
                      horizontal,
                      32,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: _EmptyHomework(
                        title: constrained
                            ? l10n.noMatchingHomework
                            : switch (_view) {
                                HomeworkView.todo => l10n.nothingToDo,
                                HomeworkView.verification =>
                                  l10n.nothingToVerify,
                                HomeworkView.all => l10n.noHomeworkYet,
                              },
                        message: constrained
                            ? l10n.noMatchingHomeworkHint
                            : switch (_view) {
                                HomeworkView.todo =>
                                  counts[HomeworkCategory.needsVerification]! >
                                          0
                                      ? l10n.checkImported
                                      : l10n.newAssignments,
                                HomeworkView.verification =>
                                  l10n.unknownStatusHint,
                                HomeworkView.all => l10n.addOrSync,
                              },
                      ),
                    ),
                  ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, 24),
                  sliver: SliverList.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, index) {
                      final (section, entry) = rows[index];
                      if (section != null) {
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(2, 8, 2, 4),
                          child: Semantics(
                            key: ValueKey(section),
                            header: true,
                            child: Text(
                              l10n.sectionName(section),
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: section == HomeworkSection.overdue
                                    ? colors.error
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        );
                      }
                      final row = entry!;
                      final task = row.task;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: HomeworkTaskCard(
                          key: ValueKey(task.id ?? task.serverTaskId),
                          entry: row,
                          subjectLabel: controller.registry.byId[task.subjectId]?.name,
                          onTap: () {
                            final id = task.id;
                            if (id == null) return;
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => TaskDetailPage(taskId: id),
                              ),
                            );
                          },
                          setDone: (done) => controller.setDone(task, done),
                          setStatus: (status) =>
                              controller.setPersonalStatus(task, status),
                        ),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _SubjectFilterRow extends StatelessWidget {
  const _SubjectFilterRow({
    required this.label,
    required this.open,
    required this.clear,
    required this.reset,
  });

  final String label;
  final VoidCallback open;
  final VoidCallback? clear;
  final VoidCallback? reset;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton(
              key: const ValueKey('homework-subject-filter'),
              onPressed: open,
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.book_outlined, size: 18),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.expand_more_rounded, size: 18),
                ],
              ),
            ),
          ),
        ),
        if (clear != null)
          IconButton(
            tooltip: l10n.clearSubjects,
            icon: const Icon(Icons.close_rounded, size: 20),
            onPressed: clear,
          ),
        if (reset != null)
          IconButton(
            tooltip: l10n.resetFilters,
            icon: const Icon(Icons.filter_alt_off_outlined, size: 21),
            onPressed: reset,
          ),
      ],
    );
  }
}

class _EmptyHomework extends StatelessWidget {
  const _EmptyHomework({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 25),
      child: Column(
        children: [
          Icon(
            Icons.inbox_outlined,
            size: 30,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(height: 10),
          Text(
            title,
            style: theme.textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 4),
          Text(
            message,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

class _HomeworkFiltersDialog extends StatefulWidget {
  const _HomeworkFiltersDialog({required this.filters});

  final HomeworkFilters filters;

  @override
  State<_HomeworkFiltersDialog> createState() => _HomeworkFiltersDialogState();
}

class _HomeworkFiltersDialogState extends State<_HomeworkFiltersDialog> {
  late DueBucket? _deadline = widget.filters.deadline;
  late HomeworkState? _status = widget.filters.status;
  late TaskRecordType? _type = widget.filters.type;
  late HomeworkSource? _source = widget.filters.source;
  late bool? _showClosed = widget.filters.showClosed;
  late HomeworkSort _sort = widget.filters.sort;

  Widget _field<T extends Object>(
    String label,
    T? value,
    Iterable<T> options,
    String Function(T) describe,
    ValueChanged<T?> onChanged, {
    String? anyLabel,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<T>(
        initialValue: value,
        isExpanded: true,
        itemHeight: null,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        hint: anyLabel != null ? Text(anyLabel) : null,
        items: [
          if (anyLabel != null)
            DropdownMenuItem<T>(value: null, child: Text(anyLabel)),
          for (final option in options)
            DropdownMenuItem<T>(value: option, child: Text(describe(option))),
        ],
        onChanged: onChanged,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.filtersAndSorting),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _field(l10n.sortBy, _sort, HomeworkSort.values, l10n.sortName, (
              value,
            ) {
              if (value != null) _sort = value;
            }, anyLabel: null),
            _field(
              l10n.deadline,
              _deadline,
              DueBucket.values,
              l10n.deadlineName,
              (value) => _deadline = value,
              anyLabel: l10n.any,
            ),
            _field(
              l10n.personalStatus,
              _status,
              HomeworkState.values,
              l10n.statusName,
              (value) => _status = value,
              anyLabel: l10n.any,
            ),
            _field(
              l10n.recordType,
              _type,
              TaskRecordType.values,
              (option) => option == TaskRecordType.assignment
                  ? l10n.assignment
                  : l10n.academicEvent,
              (value) => _type = value,
              anyLabel: l10n.any,
            ),
            _field(
              l10n.source,
              _source,
              HomeworkSource.values,
              l10n.sourceName,
              (value) => _source = value,
              anyLabel: l10n.any,
            ),
            _field(
              l10n.completedOrSubmitted,
              _showClosed,
              const [true, false],
              (option) => option ? l10n.include : l10n.hide,
              (value) => _showClosed = value,
              anyLabel: l10n.useCurrentView,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(const HomeworkFilters()),
          child: Text(l10n.reset),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(
            HomeworkFilters(
              deadline: _deadline,
              status: _status,
              type: _type,
              source: _source,
              showClosed: _showClosed,
              sort: _sort,
            ),
          ),
          child: Text(l10n.apply),
        ),
      ],
    );
  }
}
