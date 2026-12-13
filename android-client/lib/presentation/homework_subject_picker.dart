import 'package:flutter/material.dart';

import '../l10n/generated/app_localizations.dart';
import 'homework_dashboard.dart';
import 'homework_subjects.dart';

class HomeworkSubjectPicker extends StatefulWidget {
  const HomeworkSubjectPicker({
    super.key,
    required this.options,
    required this.selected,
    required this.total,
    this.matches,
  });

  final List<HomeworkSubjectOption> options;
  final Set<String> selected;
  final int total;
  final bool Function(HomeworkSubjectOption, String)? matches;

  @override
  State<HomeworkSubjectPicker> createState() => _HomeworkSubjectPickerState();
}

class _HomeworkSubjectPickerState extends State<HomeworkSubjectPicker> {
  late final _selected = {...widget.selected};
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final choices = widget.options
        .where(
          (option) => widget.matches?.call(option, _query) ??
              homeworkSubjectKey(option.name ?? l10n.unknownSubject)
                  .contains(_query),
        )
        .toList();
    return AnimatedPadding(
      duration: const Duration(milliseconds: 150),
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .86,
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              Expanded(
                child: CustomScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.selectSubjects,
                              style: theme.textTheme.titleLarge,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              l10n.subjectCountsHint,
                              style: theme.textTheme.bodySmall,
                            ),
                            const SizedBox(height: 14),
                            TextField(
                              onChanged: (text) => setState(
                                () => _query = homeworkSubjectKey(text),
                              ),
                              decoration: InputDecoration(
                                labelText: l10n.searchSubjects,
                                prefixIcon: const Icon(Icons.search_rounded),
                                border: const OutlineInputBorder(),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: _choice(
                        key: const ValueKey('all-subjects-option'),
                        label: l10n.allSubjects,
                        count: widget.total,
                        checked: _selected.isEmpty,
                        onChanged: (_) => setState(_selected.clear),
                      ),
                    ),
                    if (choices.isEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(l10n.noMatchingSubjects),
                        ),
                      ),
                    SliverList.builder(
                      itemCount: choices.length,
                      itemBuilder: (context, index) {
                        final option = choices[index];
                        return _choice(
                          key: ValueKey(option.id),
                          label: option.name ?? l10n.unknownSubject,
                          count: option.count,
                          checked: _selected.contains(option.id),
                          onChanged: (checked) => setState(() {
                            if (checked ?? false) {
                              _selected.add(option.id);
                            } else {
                              _selected.remove(option.id);
                            }
                          }),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 8),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () =>
                        Navigator.of(context).pop(Set<String>.of(_selected)),
                    child: Text(l10n.apply),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _choice({
    required Key key,
    required String label,
    required int count,
    required bool checked,
    required ValueChanged<bool?> onChanged,
  }) {
    final theme = Theme.of(context);
    return CheckboxListTile(
      key: key,
      value: checked,
      selected: checked,
      controlAffinity: ListTileControlAffinity.leading,
      onChanged: onChanged,
      title: Row(
        children: [
          Expanded(child: Text(label)),
          const SizedBox(width: 12),
          Semantics(
            label: AppLocalizations.of(context).homeworkCount(count),
            excludeSemantics: true,
            child: Text(
              '$count',
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
    );
  }
}
