import 'package:flutter/material.dart';

import '../domain/date_utils.dart';
import '../domain/task.dart';
import '../l10n/generated/app_localizations.dart';
import 'homework_dashboard.dart';
import 'homework_localization.dart';

const _panelRadius = BorderRadius.all(Radius.circular(18));

extension HomeworkCategoryStyle on HomeworkCategory {
  IconData get icon => switch (this) {
    HomeworkCategory.toPrepare => Icons.edit_note_rounded,
    HomeworkCategory.readyToSubmit => Icons.outbox_outlined,
    HomeworkCategory.academicEvents => Icons.event_outlined,
    HomeworkCategory.needsVerification => Icons.fact_check_outlined,
  };

  Color accent(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return switch (this) {
      HomeworkCategory.toPrepare => Color(dark ? 0xFFC4C3FF : 0xFF4945B8),
      HomeworkCategory.readyToSubmit => Color(dark ? 0xFF8BE1AD : 0xFF166639),
      HomeworkCategory.academicEvents => Color(dark ? 0xFFDCC0FF : 0xFF7238AB),
      HomeworkCategory.needsVerification => Color(
        dark ? 0xFFF8CD83 : 0xFF8A500D,
      ),
    };
  }
}

class HomeworkSummaryCard extends StatelessWidget {
  const HomeworkSummaryCard({
    super.key,
    required this.category,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final HomeworkCategory category;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = category.accent(context);
    final l10n = AppLocalizations.of(context);
    final label = l10n.categoryName(category);
    final base = colors.surfaceContainerLowest;
    final tint = Color.alphaBlend(
      accent.withValues(alpha: selected ? .19 : .07),
      base,
    );
    return Semantics(
      button: true,
      selected: selected,
      onTap: onTap,
      label: '$label, ${l10n.homeworkCount(count)}',
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: _panelRadius,
            color: tint,
            border: Border.all(
              color: selected ? accent : accent.withValues(alpha: .19),
              width: selected ? 1.6 : 1,
            ),
          ),
          child: InkWell(
            borderRadius: _panelRadius,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 71),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(11, 7, 11, 7),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 140),
                                child: Text(
                                  '$count',
                                  key: ValueKey(count),
                                  style: theme.textTheme.headlineSmall
                                      ?.copyWith(
                                        height: 1.02,
                                        fontWeight: FontWeight.w700,
                                        color: accent,
                                      ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Icon(category.icon, color: accent, size: 21),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      style: theme.textTheme.labelMedium?.copyWith(
                        height: 1.08,
                        fontWeight: FontWeight.w700,
                        color: colors.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class HomeworkTaskCard extends StatelessWidget {
  const HomeworkTaskCard({
    super.key,
    required this.entry,
    this.subjectLabel,
    required this.onTap,
    required this.setDone,
    required this.setStatus,
  });

  final HomeworkEntry entry;
  final String? subjectLabel;
  final VoidCallback onTap;
  final ValueChanged<bool> setDone;
  final ValueChanged<TaskPersonalStatus> setStatus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final statusAccent =
        entry.category?.accent(context) ?? colors.onSurfaceVariant;
    final deadlineAccent = entry.overdue
        ? colors.error
        : colors.onSurfaceVariant;
    final l10n = AppLocalizations.of(context);
    final date = parseIsoDate(entry.task.deadline ?? '');
    final due = switch (entry.days) {
      final days? when entry.overdue => l10n.overdueBy(-days),
      0 => l10n.today,
      1 => l10n.tomorrow,
      _ when date != null => MaterialLocalizations.of(
        context,
      ).formatShortMonthDay(date),
      _ => l10n.noDeadline,
    };
    final subject = subjectLabel ?? entry.task.subject?.trim();
    return Material(
      color: colors.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: _panelRadius,
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: .70)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 0, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.task.title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        height: 1.22,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          subject == null || subject.isEmpty
                              ? l10n.unknownSubject
                              : subject,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        Text.rich(
                          TextSpan(
                            children: [
                              WidgetSpan(
                                alignment: PlaceholderAlignment.middle,
                                child: Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    end: 5,
                                  ),
                                  child: Icon(
                                    Icons.schedule_rounded,
                                    size: 15,
                                    color: deadlineAccent,
                                  ),
                                ),
                              ),
                              TextSpan(text: due),
                            ],
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: deadlineAccent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: statusAccent.withValues(alpha: .10),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            child: Text(
                              l10n.statusName(entry.state),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: statusAccent,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          _TaskActions(entry: entry, setDone: setDone, setStatus: setStatus),
        ],
      ),
    );
  }
}

class _TaskActions extends StatelessWidget {
  const _TaskActions({
    required this.entry,
    required this.setDone,
    required this.setStatus,
  });

  final HomeworkEntry entry;
  final ValueChanged<bool> setDone;
  final ValueChanged<TaskPersonalStatus> setStatus;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return PopupMenuButton<VoidCallback>(
      tooltip: l10n.taskActions,
      icon: const Icon(Icons.more_horiz_rounded),
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        if (!entry.task.isDone &&
            entry.task.recordType == TaskRecordType.assignment &&
            entry.state != HomeworkState.cancelled)
          for (final (status, label) in [
            (TaskPersonalStatus.needsPreparation, l10n.needsPreparation),
            (TaskPersonalStatus.readyToSubmit, l10n.markReady),
            (TaskPersonalStatus.submitted, l10n.markSubmitted),
            (TaskPersonalStatus.unknown, l10n.needsVerification),
          ])
            if (entry.task.personalStatus != status)
              PopupMenuItem(value: () => setStatus(status), child: Text(label)),
        PopupMenuItem(
          value: () => setDone(!entry.task.isDone),
          child: Text(entry.task.isDone ? l10n.reopenTask : l10n.markCompleted),
        ),
      ],
    );
  }
}
