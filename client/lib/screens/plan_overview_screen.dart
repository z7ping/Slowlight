import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/habit.dart';
import '../models/plan_models.dart';
import '../models/task.dart';
import '../repositories/plan_repository.dart';
import '../ui/fx.dart';

/// 计划首页：本季重心（最多 2 件）、正在试的事（当初想的 vs 真实的对照）、
/// 行动入口，以及底部折叠「曾经放下的（N 件）」。
class PlanOverviewScreen extends StatefulWidget {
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
  final PlanRepository? repository;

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
    this.repository,
  });

  @override
  State<PlanOverviewScreen> createState() => _PlanOverviewScreenState();
}

class _PlanOverviewScreenState extends State<PlanOverviewScreen> {
  late final PlanRepository _repo = widget.repository ?? PlanRepository();
  List<SeasonFocus> _focuses = const [];
  List<TrialItem> _trials = const [];
  bool _planLoading = true;
  bool _planFailed = false;
  bool _droppedExpanded = false;
  int _loadVersion = 0;

  @override
  void initState() {
    super.initState();
    _loadPlan();
  }

  Future<void> _loadPlan() async {
    final version = ++_loadVersion;
    if (mounted) {
      setState(() {
        _planLoading = _focuses.isEmpty && _trials.isEmpty;
        _planFailed = false;
      });
    }
    try {
      final results = await Future.wait<dynamic>([
        _repo.listFocuses(),
        _repo.listTrials(),
      ]);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _focuses = results[0] as List<SeasonFocus>;
        _trials = results[1] as List<TrialItem>;
        _planLoading = false;
        _planFailed = false;
      });
    } catch (_) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _planLoading = false;
        _planFailed = true;
      });
    }
  }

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

  Future<void> _addFocus() async {
    final titleCtrl = TextEditingController();
    final whyCtrl = TextEditingController();
    var saving = false;
    String? error;

    final created = await FxDialog.show<bool>(
      context: context,
      title: '定一个本季重心',
      variant: FxDialogVariant.quick,
      child: StatefulBuilder(
        builder: (ctx, setModalState) {
          final theme = Theme.of(ctx);
          Future<void> submit() async {
            final title = titleCtrl.text.trim();
            if (title.isEmpty || saving) return;
            setModalState(() {
              saving = true;
              error = null;
            });
            try {
              await _repo.createFocus(title: title, why: whyCtrl.text.trim());
              if (ctx.mounted) FxDialog.finish(ctx, true);
            } catch (e) {
              if (ctx.mounted) {
                setModalState(() {
                  saving = false;
                  error = e is StateError ? e.message : '保存未确认，请重试';
                });
              }
            }
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FxInput(
                key: const ValueKey('plan.focus.title_input'),
                controller: titleCtrl,
                autofocus: true,
                label: '这一季最想推进的一件事',
                placeholder: '例如：写完短篇小说集、恢复每周三次运动',
              ),
              const SizedBox(height: SlowlightSpacing.xl),
              FxInput(
                key: const ValueKey('plan.focus.why_input'),
                controller: whyCtrl,
                minLines: 2,
                maxLines: 3,
                label: '为什么是它（可选）',
                placeholder: '写一句给自己的理由，以后回看时能想起来',
              ),
              if (error != null) ...[
                const SizedBox(height: SlowlightSpacing.md),
                Text(
                  error!,
                  style: SlowlightTypography.caption(ctx).copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
              const SizedBox(height: SlowlightSpacing.xl),
              FxActionBar(
                actions: [
                  FxButton(
                    key: const ValueKey('plan.focus.submit'),
                    label: saving ? '保存中…' : '确定',
                    onPressed: saving ? null : () => unawaited(submit()),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
    titleCtrl.dispose();
    whyCtrl.dispose();
    if (created == true && mounted) {
      await _loadPlan();
    }
  }

  Future<void> _dropFocus(SeasonFocus focus) async {
    final reasonCtrl = TextEditingController();
    var saving = false;
    final dropped = await FxDialog.show<bool>(
      context: context,
      title: '放下「${focus.title}」',
      variant: FxDialogVariant.confirm,
      child: StatefulBuilder(
        builder: (ctx, setModalState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FxInput(
              key: const ValueKey('plan.drop.reason_input'),
              controller: reasonCtrl,
              autofocus: true,
              minLines: 2,
              maxLines: 3,
              label: '记一句放下的原因（可选）',
              placeholder: '放下不代表失败，记下原因方便以后回看',
            ),
            const SizedBox(height: SlowlightSpacing.xl),
            FxActionBar(
              actions: [
                FxButton(
                  key: const ValueKey('plan.drop.confirm'),
                  label: saving ? '保存中…' : '确认放下',
                  onPressed: saving
                      ? null
                      : () async {
                          setModalState(() => saving = true);
                          try {
                            await _repo.updateFocus(
                              focus.id,
                              status: 'dropped',
                              dropReason: reasonCtrl.text.trim(),
                            );
                            if (ctx.mounted) FxDialog.finish(ctx, true);
                          } catch (_) {
                            if (ctx.mounted) {
                              setModalState(() => saving = false);
                            }
                          }
                        },
                ),
              ],
            ),
          ],
        ),
      ),
    );
    reasonCtrl.dispose();
    if (dropped == true && mounted) {
      await _loadPlan();
      if (!mounted) return;
      FxNotice.showContent(
        context,
        Text('已放下「${focus.title}」'),
        action: FxNoticeAction(
          label: '撤销',
          onPressed: () async {
            try {
              await _repo.updateFocus(focus.id, status: 'active');
              if (mounted) await _loadPlan();
            } catch (_) {}
          },
        ),
      );
    }
  }

  Future<void> _addTrial() async {
    final titleCtrl = TextEditingController();
    final hypCtrl = TextEditingController();
    var saving = false;
    String? error;

    final created = await FxDialog.show<bool>(
      context: context,
      title: '开始一个新实验',
      variant: FxDialogVariant.quick,
      child: StatefulBuilder(
        builder: (ctx, setModalState) {
          final theme = Theme.of(ctx);
          Future<void> submit() async {
            final title = titleCtrl.text.trim();
            if (title.isEmpty || saving) return;
            setModalState(() {
              saving = true;
              error = null;
            });
            try {
              await _repo.createTrial(
                title: title,
                hypothesis: hypCtrl.text.trim(),
              );
              if (ctx.mounted) FxDialog.finish(ctx, true);
            } catch (_) {
              if (ctx.mounted) {
                setModalState(() {
                  saving = false;
                  error = '保存未确认，请重试';
                });
              }
            }
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FxInput(
                key: const ValueKey('plan.trial.title_input'),
                controller: titleCtrl,
                autofocus: true,
                label: '想试什么',
                placeholder: '例如：把深度写作提前到早上 8 点',
              ),
              const SizedBox(height: SlowlightSpacing.xl),
              FxInput(
                key: const ValueKey('plan.trial.hypothesis_input'),
                controller: hypCtrl,
                minLines: 2,
                maxLines: 3,
                label: '当初想的（预期）',
                placeholder: '预计试一周后能更容易进入状态',
              ),
              if (error != null) ...[
                const SizedBox(height: SlowlightSpacing.md),
                Text(
                  error!,
                  style: SlowlightTypography.caption(ctx).copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
              const SizedBox(height: SlowlightSpacing.xl),
              FxActionBar(
                actions: [
                  FxButton(
                    key: const ValueKey('plan.trial.submit'),
                    label: saving ? '保存中…' : '开始试',
                    onPressed: saving ? null : () => unawaited(submit()),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
    titleCtrl.dispose();
    hypCtrl.dispose();
    if (created == true && mounted) {
      await _loadPlan();
    }
  }

  Future<void> _updateTrialReality(TrialItem trial) async {
    final realityCtrl = TextEditingController(text: trial.reality);
    var saving = false;
    final updated = await FxDialog.show<bool>(
      context: context,
      title: '记录真实感受',
      variant: FxDialogVariant.quick,
      child: StatefulBuilder(
        builder: (ctx, setModalState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FxInput(
              key: const ValueKey('plan.trial.reality_input'),
              controller: realityCtrl,
              autofocus: true,
              minLines: 3,
              maxLines: 5,
              label: '真实发生了什么',
              placeholder: '写下实际试下来的节奏、阻力或收获…',
            ),
            const SizedBox(height: SlowlightSpacing.xl),
            FxActionBar(
              actions: [
                FxButton(
                  key: const ValueKey('plan.trial.reality_save'),
                  label: saving ? '保存中…' : '保存',
                  onPressed: saving
                      ? null
                      : () async {
                          setModalState(() => saving = true);
                          try {
                            await _repo.updateTrial(
                              trial.id,
                              reality: realityCtrl.text.trim(),
                            );
                            if (ctx.mounted) FxDialog.finish(ctx, true);
                          } catch (_) {
                            if (ctx.mounted) {
                              setModalState(() => saving = false);
                            }
                          }
                        },
                ),
              ],
            ),
          ],
        ),
      ),
    );
    realityCtrl.dispose();
    if (updated == true && mounted) {
      await _loadPlan();
    }
  }

  Future<void> _setTrialStatus(TrialItem trial, String status) async {
    String reason = '';
    if (status == 'dropped') {
      final ctrl = TextEditingController();
      final confirmed = await FxDialog.show<bool>(
        context: context,
        title: '放下「${trial.title}」',
        variant: FxDialogVariant.confirm,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FxInput(
              controller: ctrl,
              minLines: 2,
              maxLines: 3,
              label: '放下原因（可选）',
              placeholder: '记录这个实验为什么不适合现在的节奏',
            ),
            const SizedBox(height: SlowlightSpacing.xl),
            FxActionBar(
              actions: [
                FxButton(
                  label: '确认放下',
                  onPressed: () {
                    reason = ctrl.text.trim();
                    FxDialog.finish(context, true);
                  },
                ),
              ],
            ),
          ],
        ),
      );
      ctrl.dispose();
      if (confirmed != true) return;
    }
    try {
      await _repo.updateTrial(trial.id, status: status, dropReason: reason);
      if (mounted) await _loadPlan();
    } catch (_) {
      if (mounted) FxNotice.showContent(context, const Text('更新未确认，请重试'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final season = _currentSeason();
    final pendingTasks =
        widget.tasks.where((t) => !t.isCompleted && !t.isCancelled).length;
    final completedTodayTasks = widget.tasks.where((t) => t.isCompleted).length;
    final checkedHabits = widget.habits.where((h) => h.checkedToday).length;

    final activeFocuses =
        _focuses.where((f) => f.isActive).toList(growable: false);
    final droppedFocuses =
        _focuses.where((f) => f.isDropped).toList(growable: false);
    final activeTrials =
        _trials.where((t) => t.isActive).toList(growable: false);
    final droppedTrials =
        _trials.where((t) => t.isDropped).toList(growable: false);
    final droppedTotal = droppedFocuses.length + droppedTrials.length;

    return FxRefresh(
      onRefresh: () async {
        widget.onRetry();
        await _loadPlan();
      },
      child: SingleChildScrollView(
        key: const ValueKey('plan.overview.scroll'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: SlowlightPageInsets.scroll(context, bottom: 72),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Column(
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
                if (widget.hasError || _planFailed) ...[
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
                            '部分计划数据读取失败，当前显示可能不是最新状态。',
                            style: SlowlightTypography.secondary(context),
                          ),
                        ),
                        FxButton(
                          label: '重试',
                          size: FxButtonSize.sm,
                          variant: FxButtonVariant.outline,
                          onPressed: () {
                            widget.onRetry();
                            unawaited(_loadPlan());
                          },
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: SlowlightSpacing.page),
                FxSectionHeader(
                  title: '本季重心',
                  trailing: '${activeFocuses.length}/2',
                  trailingWidget: activeFocuses.length < 2
                      ? FxButton(
                          key: const ValueKey('plan.focus.add'),
                          label: '定一个重心',
                          icon: LucideIcons.plus,
                          size: FxButtonSize.sm,
                          variant: FxButtonVariant.outline,
                          onPressed: () => unawaited(_addFocus()),
                        )
                      : Text(
                          '本季已满 2 项',
                          style: SlowlightTypography.caption(context).copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                ),
                const SizedBox(height: SlowlightSpacing.xl),
                if (_planLoading && activeFocuses.isEmpty)
                  const Center(child: FxSpinner())
                else if (activeFocuses.isEmpty)
                  FxCard(
                    padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
                    color: fxSurface(context),
                    border: Border.all(color: fxBorder(context)),
                    child: FxEmptyState(
                      icon: LucideIcons.compass,
                      title: '这一季还没定下重心',
                      subtitle: '最多选 2 件真正想推进的事，少一点反而更容易走远。',
                      action: FxButton(
                        label: '定第一个重心',
                        icon: LucideIcons.plus,
                        onPressed: () => unawaited(_addFocus()),
                      ),
                    ),
                  )
                else
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < activeFocuses.length; i++) ...[
                        if (i > 0) const SizedBox(height: SlowlightSpacing.xl),
                        _focusCard(context, activeFocuses[i]),
                      ],
                    ],
                  ),
                const SizedBox(height: SlowlightSpacing.page),
                FxSectionHeader(
                  title: '正在试的事',
                  trailing: '${activeTrials.length} 项进行中',
                  trailingWidget: FxButton(
                    key: const ValueKey('plan.trial.add'),
                    label: '新实验',
                    icon: LucideIcons.plus,
                    size: FxButtonSize.sm,
                    variant: FxButtonVariant.outline,
                    onPressed: () => unawaited(_addTrial()),
                  ),
                ),
                const SizedBox(height: SlowlightSpacing.xl),
                if (activeTrials.isEmpty)
                  FxCard(
                    padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
                    color: fxSurface(context),
                    border: Border.all(color: fxBorder(context)),
                    child: FxEmptyState(
                      icon: LucideIcons.sparkles,
                      title: '暂时没有进行中的小实验',
                      subtitle: '把不确定能不能坚持的想法当成一次轻量实验，对照「当初想的」和「真实的」。',
                      action: FxButton(
                        label: '开始一个实验',
                        icon: LucideIcons.plus,
                        onPressed: () => unawaited(_addTrial()),
                      ),
                    ),
                  )
                else
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < activeTrials.length; i++) ...[
                        if (i > 0) const SizedBox(height: SlowlightSpacing.xl),
                        _trialCard(context, activeTrials[i]),
                      ],
                    ],
                  ),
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
                        metric: widget.loading
                            ? '读取中…'
                            : '今日待办 $pendingTasks 项 · 已完成 $completedTodayTasks 项',
                        onTap: widget.onOpenTasks,
                      ),
                      _entryCard(
                        context,
                        key: const ValueKey('plan.card.habits'),
                        icon: LucideIcons.repeat,
                        title: '习惯',
                        metric: widget.loading
                            ? '读取中…'
                            : '共 ${widget.habits.length} 项 · 今日已记录 $checkedHabits 项',
                        onTap: widget.onOpenHabits,
                      ),
                      _entryCard(
                        context,
                        key: const ValueKey('plan.card.calendar'),
                        icon: LucideIcons.calendarDays,
                        title: '日历',
                        metric: '按月查看已发生与计划安排',
                        onTap: widget.onOpenCalendar,
                      ),
                      _entryCard(
                        context,
                        key: const ValueKey('plan.card.quadrant'),
                        icon: LucideIcons.layoutGrid,
                        title: '四象限',
                        metric: '按重要与紧急梳理优先级',
                        onTap: widget.onOpenQuadrant,
                      ),
                    ];

                    if (!wide) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < cards.length; i++) ...[
                            if (i > 0)
                              const SizedBox(height: SlowlightSpacing.xl),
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
                if (droppedTotal > 0) ...[
                  const SizedBox(height: SlowlightSpacing.page),
                  _droppedArchiveCard(
                    context,
                    droppedFocuses: droppedFocuses,
                    droppedTrials: droppedTrials,
                    total: droppedTotal,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _focusCard(BuildContext context, SeasonFocus focus) {
    final theme = Theme.of(context);
    return FxCard(
      key: ValueKey('plan.focus.card.${focus.id}'),
      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
      color: fxSurface(context),
      border: Border.all(color: fxBorder(context)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: AppTheme.amberAccent(theme.brightness),
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: SlowlightSpacing.xl),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(focus.title, style: SlowlightTypography.cardTitle(context)),
                if (focus.why.isNotEmpty) ...[
                  const SizedBox(height: SlowlightSpacing.xs),
                  Text(
                    focus.why,
                    style: SlowlightTypography.secondary(context).copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: SlowlightSpacing.md),
          FxButton(
            key: ValueKey('plan.focus.drop.${focus.id}'),
            label: '放下',
            size: FxButtonSize.sm,
            variant: FxButtonVariant.ghost,
            onPressed: () => unawaited(_dropFocus(focus)),
          ),
        ],
      ),
    );
  }

  Widget _trialCard(BuildContext context, TrialItem trial) {
    final theme = Theme.of(context);
    return FxCard(
      key: ValueKey('plan.trial.card.${trial.id}'),
      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
      color: fxSurface(context),
      border: Border.all(color: fxBorder(context)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  trial.title,
                  style: SlowlightTypography.cardTitle(context),
                ),
              ),
              FxButton(
                key: ValueKey('plan.trial.reflect.${trial.id}'),
                label: '记录真实',
                size: FxButtonSize.sm,
                variant: FxButtonVariant.outline,
                onPressed: () => unawaited(_updateTrialReality(trial)),
              ),
            ],
          ),
          const SizedBox(height: SlowlightSpacing.xl),
          LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 520;
              final expectedBox = _contrastBox(
                context,
                label: '当初想的',
                content: trial.hypothesis.isEmpty ? '暂未写预期' : trial.hypothesis,
              );
              final realityBox = _contrastBox(
                context,
                label: '真实的',
                content: trial.reality.isEmpty ? '试几天后记下真实感受' : trial.reality,
                accent: trial.reality.isNotEmpty,
              );
              if (!wide) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    expectedBox,
                    const SizedBox(height: SlowlightSpacing.md),
                    realityBox,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: expectedBox),
                  const SizedBox(width: SlowlightSpacing.xl),
                  Expanded(child: realityBox),
                ],
              );
            },
          ),
          const SizedBox(height: SlowlightSpacing.md),
          FxActionBar(
            leading: Text(
              '开始于 ${trial.startedAt.month}月${trial.startedAt.day}日',
              style: SlowlightTypography.caption(context).copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            actions: [
              FxButton(
                label: '收尾完成',
                size: FxButtonSize.sm,
                variant: FxButtonVariant.ghost,
                onPressed: () => unawaited(_setTrialStatus(trial, 'completed')),
              ),
              FxButton(
                label: '放下',
                size: FxButtonSize.sm,
                variant: FxButtonVariant.ghost,
                onPressed: () => unawaited(_setTrialStatus(trial, 'dropped')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _contrastBox(
    BuildContext context, {
    required String label,
    required String content,
    bool accent = false,
  }) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(SlowlightSpacing.xl),
      decoration: BoxDecoration(
        color: accent
            ? SlowlightSemanticColor.amberSoft(theme.brightness)
            : fxSubtleSurface(context),
        borderRadius: BorderRadius.circular(SlowlightRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: SlowlightTypography.caption(context).copyWith(
              color: accent
                  ? AppTheme.amberAccent(theme.brightness)
                  : theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: SlowlightSpacing.xs),
          Text(content, style: SlowlightTypography.secondary(context)),
        ],
      ),
    );
  }

  Widget _droppedArchiveCard(
    BuildContext context, {
    required List<SeasonFocus> droppedFocuses,
    required List<TrialItem> droppedTrials,
    required int total,
  }) {
    final theme = Theme.of(context);
    return FxCard(
      key: const ValueKey('plan.dropped.card'),
      padding: const EdgeInsets.all(SlowlightSpacing.xl),
      color: fxSurface(context),
      border: Border.all(color: fxBorder(context)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FxInkWell(
            key: const ValueKey('plan.dropped.toggle'),
            borderRadius: BorderRadius.circular(SlowlightRadius.md),
            onTap: () => setState(() => _droppedExpanded = !_droppedExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '曾经放下的（$total 件）',
                      style: SlowlightTypography.secondary(context).copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Icon(
                    _droppedExpanded
                        ? LucideIcons.chevronUp
                        : LucideIcons.chevronDown,
                    size: SlowlightIconSize.sm,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (_droppedExpanded) ...[
            const SizedBox(height: SlowlightSpacing.md),
            const FxSeparator.horizontal(),
            const SizedBox(height: SlowlightSpacing.md),
            for (final focus in droppedFocuses)
              Padding(
                padding: const EdgeInsets.only(bottom: SlowlightSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '重心 · ${focus.title}',
                      style: SlowlightTypography.secondary(context).copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (focus.dropReason.isNotEmpty)
                      Text(
                        '原因：${focus.dropReason}',
                        style: SlowlightTypography.caption(context).copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            for (final trial in droppedTrials)
              Padding(
                padding: const EdgeInsets.only(bottom: SlowlightSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '实验 · ${trial.title}',
                      style: SlowlightTypography.secondary(context).copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (trial.dropReason.isNotEmpty)
                      Text(
                        '原因：${trial.dropReason}',
                        style: SlowlightTypography.caption(context).copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _entryCard(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String title,
    required String metric,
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
          child: Row(
            children: [
              Icon(
                icon,
                size: SlowlightIconSize.md,
                color: AppTheme.amberAccent(theme.brightness),
              ),
              const SizedBox(width: SlowlightSpacing.xl),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: SlowlightTypography.cardTitle(context)),
                    const SizedBox(height: SlowlightSpacing.xs),
                    Text(
                      metric,
                      style: SlowlightTypography.caption(context).copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                LucideIcons.chevronRight,
                size: SlowlightIconSize.sm,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
