import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/habit.dart';
import '../models/task.dart';
import '../ui/fx.dart';

/// 计划首页（本季重心与行动入口）。
class PlanOverviewScreen extends StatelessWidget {
  final List<Task> tasks;
  final List<Habit> habits;
  final bool loading;
  final bool hasError;
  final VoidCallback onRetry;
  final VoidCallback onOpenTasks;
  final VoidCallback onOpenQuadrant;
  final VoidCallback onOpenHabits;
  final VoidCallback onOpenCalendar;
  final VoidCallback onCreateTask;
  final VoidCallback onCreateHabit;

  const PlanOverviewScreen({
    super.key,
    required this.tasks,
    required this.habits,
    required this.loading,
    required this.hasError,
    required this.onRetry,
    required this.onOpenTasks,
    required this.onOpenQuadrant,
    required this.onOpenHabits,
    required this.onOpenCalendar,
    required this.onCreateTask,
    required this.onCreateHabit,
  });

  ({String label, int remainingDays}) _currentSeason() {
    final now = DateTime.now();
    final quarter = ((now.month - 1) ~/ 3) + 1;
    final endMonth = quarter * 3;
    final seasonEnd = DateTime(now.year, endMonth + 1, 0);
    final today = DateUtils.dateOnly(now);
    final remaining = seasonEnd.difference(today).inDays + 1;
    return (
      label: '${now.year} 年第 $quarter 季',
      remainingDays: remaining < 0 ? 0 : remaining,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final season = _currentSeason();
    final pendingTasks = tasks.where((t) => !t.isCompleted && !t.isCancelled).length;
    final completedTodayTasks = tasks.where((t) => t.isCompleted).length;
    final checkedHabits = habits.where((h) => h.checkedToday).length;

    return SingleChildScrollView(
      key: const ValueKey('plan.overview.scroll'),
      padding: SlowlightPageInsets.scroll(context, bottom: 72),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${season.label} · 还剩 ${season.remainingDays} 天',
                          style: SlowlightTypography.caption(context).copyWith(
                            color: AppTheme.amberAccent(theme.brightness),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: SlowlightSpacing.xs),
                        Text(
                          '把注意力留在真正重要的事上',
                          style: SlowlightTypography.editorial(context),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: SlowlightSpacing.xl),
                  FxButton(
                    label: '新建任务',
                    icon: LucideIcons.plus,
                    size: FxButtonSize.sm,
                    onPressed: onCreateTask,
                  ),
                ],
              ),
              if (hasError) ...[
                const SizedBox(height: SlowlightSpacing.xl),
                FxCard(
                  padding: const EdgeInsets.all(SlowlightSpacing.xl),
                  color: fxSubtleSurface(context),
                  border: Border.all(color: fxBorder(context)),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.triangleAlert,
                        size: SlowlightIconSize.md,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: SlowlightSpacing.md),
                      Expanded(
                        child: Text(
                          '部分计划数据读取失败，当前数字可能不是最新结果。',
                          style: SlowlightTypography.secondary(context),
                        ),
                      ),
                      FxButton(
                        label: '重试',
                        size: FxButtonSize.sm,
                        variant: FxButtonVariant.outline,
                        onPressed: onRetry,
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: SlowlightSpacing.page),
              const FxSectionHeader(title: '行动入口'),
              const SizedBox(height: SlowlightSpacing.xl),
              LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 680;
                  final cards = [
                    _entryCard(
                      context,
                      key: const ValueKey('plan.card.tasks'),
                      icon: LucideIcons.listTodo,
                      title: '任务',
                      metric: loading
                          ? '读取中…'
                          : '今日待办 $pendingTasks 项 · 已完成 $completedTodayTasks 项',
                      actionLabel: '打开任务',
                      onTap: onOpenTasks,
                    ),
                    _entryCard(
                      context,
                      key: const ValueKey('plan.card.habits'),
                      icon: LucideIcons.repeat,
                      title: '习惯',
                      metric: loading
                          ? '读取中…'
                          : '共 ${habits.length} 项 · 今日已记录 $checkedHabits 项',
                      actionLabel: '打开习惯',
                      onTap: onOpenHabits,
                    ),
                    _entryCard(
                      context,
                      key: const ValueKey('plan.card.calendar'),
                      icon: LucideIcons.calendarDays,
                      title: '日历',
                      metric: '按月查看已发生与计划安排',
                      actionLabel: '打开日历',
                      onTap: onOpenCalendar,
                    ),
                    _entryCard(
                      context,
                      key: const ValueKey('plan.card.quadrant'),
                      icon: LucideIcons.layoutGrid,
                      title: '四象限',
                      metric: '按重要与紧急梳理优先级',
                      actionLabel: '打开四象限',
                      onTap: onOpenQuadrant,
                    ),
                  ];

                  if (!wide) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < cards.length; i++) ...[
                          if (i > 0) const SizedBox(height: SlowlightSpacing.xl),
                          cards[i],
                        ],
                      ],
                    );
                  }

                  return Column(
                    children: [
                      Row(
                        children: [
                          Expanded(child: cards[0]),
                          const SizedBox(width: SlowlightSpacing.xl),
                          Expanded(child: cards[1]),
                        ],
                      ),
                      const SizedBox(height: SlowlightSpacing.xl),
                      Row(
                        children: [
                          Expanded(child: cards[2]),
                          const SizedBox(width: SlowlightSpacing.xl),
                          Expanded(child: cards[3]),
                        ],
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: SlowlightSpacing.page),
              FxCard(
                padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
                color: fxSurface(context),
                border: Border.all(color: fxBorder(context)),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.compass,
                      size: SlowlightIconSize.lg,
                      color: AppTheme.amberAccent(theme.brightness),
                    ),
                    const SizedBox(width: SlowlightSpacing.xl),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '日常节奏从最小一步开始',
                            style: SlowlightTypography.cardTitle(context),
                          ),
                          const SizedBox(height: SlowlightSpacing.xs),
                          Text(
                            '新增习惯或安排任务后，都会自动汇聚到今天时间线与日历轨迹。',
                            style: SlowlightTypography.secondary(context).copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: SlowlightSpacing.xl),
                    FxButton(
                      label: '添加习惯',
                      size: FxButtonSize.sm,
                      variant: FxButtonVariant.outline,
                      onPressed: onCreateHabit,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _entryCard(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String title,
    required String metric,
    required String actionLabel,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return FxCard(
      key: key,
      padding: EdgeInsets.zero,
      color: fxSurface(context),
      border: Border.all(color: fxBorder(context)),
      child: FxInkWell(
        borderRadius: BorderRadius.circular(SlowlightRadius.lg),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    icon,
                    size: SlowlightIconSize.md,
                    color: AppTheme.amberAccent(theme.brightness),
                  ),
                  const SizedBox(width: SlowlightSpacing.md),
                  Expanded(
                    child: Text(
                      title,
                      style: SlowlightTypography.cardTitle(context),
                    ),
                  ),
                  Icon(
                    LucideIcons.chevronRight,
                    size: SlowlightIconSize.sm,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
              const SizedBox(height: SlowlightSpacing.md),
              Text(
                metric,
                style: SlowlightTypography.secondary(context).copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: SlowlightSpacing.xl),
              Text(
                actionLabel,
                style: SlowlightTypography.compactAction(context).copyWith(
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
