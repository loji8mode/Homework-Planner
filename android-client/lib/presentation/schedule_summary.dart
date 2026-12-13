import 'package:flutter/material.dart';

import '../domain/academic_plan.dart';
import '../domain/schedule_progress.dart';
import '../l10n/generated/app_localizations.dart';
import 'academic_labels.dart';
import 'academic_editors.dart';

class ScheduleSummary extends StatelessWidget {
  const ScheduleSummary({
    super.key,
    required this.progress,
    required this.registry,
  });
  final ScheduleProgress progress;
  final SubjectRegistry registry;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final current = progress.current;
    final next = progress.next;
    final phase = switch (progress.phase) {
      SchedulePhase.inClass => l.currentLesson,
      SchedulePhase.inBreak => l.breakLabel,
      SchedulePhase.freePeriod => l.classGap,
      SchedulePhase.beforeClasses => l.beforeClasses,
      SchedulePhase.finished => l.afterClasses,
      _ => null,
    };
    final accent = current == null
        ? colors.primary
        : switch (registry.byId[current.subjectId]?.color) {
            final color? => Color(color),
            _ => colors.primary,
          };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          accent.withValues(alpha: .09),
          colors.surfaceContainerLowest,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (phase != null)
              Wrap(
                spacing: 10,
                runSpacing: 3,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    current == null
                        ? phase
                        : '$phase · ${l.classLabel(current.slot)}',
                    key: const ValueKey('schedule-phase'),
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (progress.remainingMinutes case final remaining?)
                    Text(
                      l.minutesLeft(remaining),
                      style: theme.textTheme.labelMedium,
                    ),
                ],
              ),
            if (current != null) ...[
              const SizedBox(height: 3),
              Text(
                subjectWithLessonType(
                  l,
                  registry.byId[current.subjectId]?.name ?? l.unknownSubject,
                  current.type,
                ),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                '${clockLabel(current.start!)}–${clockLabel(current.end!)}',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 6),
              LinearProgressIndicator(
                key: const ValueKey('current-class-progress'),
                value: progress.fraction,
                minHeight: 5,
                borderRadius: BorderRadius.circular(3),
                color: accent,
                semanticsLabel: l.currentLesson,
              ),
              const SizedBox(height: 7),
            ] else if (phase != null)
              const SizedBox(height: 3),
            Wrap(
              spacing: 12,
              runSpacing: 3,
              children: [
                if (progress.nextMinutes case final minutes?)
                  Text(
                    '${l.nextScheduled} · ${l.minutesUntil(minutes)}',
                    key: const ValueKey('next-class-countdown'),
                    style: theme.textTheme.bodySmall,
                  ),
                if (progress.firstStart case final start?)
                  Text(
                    '${l.lessonsStart} · ${clockLabel(start)}',
                    style: theme.textTheme.bodySmall,
                  ),
                if (progress.lastEnd case final end?)
                  Text(
                    '${l.lessonsEnd} · ${clockLabel(end)}',
                    style: theme.textTheme.bodySmall,
                  ),
              ],
            ),
            if (next != null && current == null)
              Text(
                subjectWithLessonType(
                  l,
                  registry.byId[next.subjectId]?.name ?? l.unknownSubject,
                  next.type,
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class DailyScheduleGap extends StatelessWidget {
  const DailyScheduleGap({super.key, required this.gap});

  final ScheduleGap gap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final duration = l.minutesShort(gap.end - gap.start);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 12, 5),
      child: Wrap(
        spacing: 10,
        runSpacing: 2,
        children: [
          Text(
            '${gap.freePeriod ? l.classGap : l.breakLabel} · $duration',
            style: theme.textTheme.labelMedium,
          ),
          if (gap.freePeriod)
            Text(
              '${clockLabel(gap.start)}–${clockLabel(gap.end)}',
              style: theme.textTheme.bodySmall,
            ),
        ],
      ),
    );
  }
}

class DailyClassCard extends StatelessWidget {
  const DailyClassCard({
    super.key,
    required this.row,
    required this.subject,
    required this.current,
    required this.open,
  });
  final DailyLesson row;
  final AcademicSubject? subject;
  final bool current;
  final VoidCallback open;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = subject?.color == null
        ? colors.primary
        : Color(subject!.color!);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(15),
      side: BorderSide(color: current ? colors.primary : colors.outlineVariant),
    );
    return Material(
      shape: shape,
      color: current ? colors.primaryContainer : colors.surfaceContainerLowest,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: open,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 10),
            child: Row(
              children: [
                Semantics(
                  label: l.classLabel(row.slot),
                  excludeSemantics: true,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Color.alphaBlend(
                        accent.withValues(alpha: .22),
                        colors.surface,
                      ),
                      borderRadius: BorderRadius.circular(8),
                      border: Border(left: BorderSide(color: accent, width: 3)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      child: Text(
                        '${row.slot}',
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        subjectWithLessonType(
                          l,
                          subject?.name ?? l.unknownSubject,
                          row.type,
                        ),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        [
                          if (row.start == null)
                            l.outsideProfile
                          else
                            '${clockLabel(row.start!)}–${clockLabel(row.end!)}',
                          if (row.exception) l.lessonChanged,
                        ].join(' · '),
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 5),
                const Icon(Icons.chevron_right, size: 17),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
