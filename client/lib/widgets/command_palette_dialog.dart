import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/todo_list.dart';
import '../repositories/record_repository.dart';
import '../repositories/reflection_repository.dart';
import '../services/data_service.dart';
import '../services/reminder_service.dart';
import '../ui/fx.dart';

enum CommandPaletteAction {
  quickCapture,
  openFocus,
  openEyeCare,
  toggleTheme,
  openSettings,
  openToday,
  openPlan,
  openTasks,
  openHabits,
  openCalendar,
  openReview,
  openMilestones,
  openStats,
  openIdeas,
  openSearch,
}

class CommandPaletteResult {
  final CommandPaletteAction action;
  final String query;

  const CommandPaletteResult(this.action, {this.query = ''});
}

class _CommandEntry {
  final CommandPaletteAction action;
  final IconData icon;
  final String title;
  final String subtitle;
  final List<String> keywords;

  const _CommandEntry({
    required this.action,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.keywords = const [],
  });
}

/// 全局命令面板（Ctrl+K / ⌘K 与搜索快捷入口）。
class CommandPaletteDialog extends StatefulWidget {
  final bool isDesktop;
  final bool isDark;

  const CommandPaletteDialog({
    super.key,
    required this.isDesktop,
    required this.isDark,
  });

  static Future<CommandPaletteResult?> show(
    BuildContext context, {
    required bool isDesktop,
    required bool isDark,
  }) {
    return FxDialog.show<CommandPaletteResult>(
      context: context,
      title: '快捷命令与跳转',
      variant: FxDialogVariant.quick,
      child: CommandPaletteDialog(isDesktop: isDesktop, isDark: isDark),
    );
  }

  @override
  State<CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<CommandPaletteDialog> {
  final TextEditingController _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  List<_CommandEntry> get _entries => [
        const _CommandEntry(
          action: CommandPaletteAction.openSearch,
          icon: LucideIcons.search,
          title: '全文搜索',
          subtitle: '搜索任务、习惯、想法与回顾记录',
          keywords: ['search', '搜索', '查找'],
        ),
        const _CommandEntry(
          action: CommandPaletteAction.quickCapture,
          icon: LucideIcons.plus,
          title: '记下一条',
          subtitle: '快速记下任务、想法或成果',
          keywords: ['add', 'new', '新建', '记下', '任务', '想法'],
        ),
        const _CommandEntry(
          action: CommandPaletteAction.openFocus,
          icon: LucideIcons.timer,
          title: '进入专注',
          subtitle: '打开静心计时舞台',
          keywords: ['focus', 'pomodoro', '专注', '番茄'],
        ),
        if (widget.isDesktop)
          const _CommandEntry(
            action: CommandPaletteAction.openEyeCare,
            icon: LucideIcons.shield,
            title: '护眼守护',
            subtitle: '查看护眼倒计时与休息节奏设置',
            keywords: ['rest', 'eye', '护眼', '休息'],
          ),
        _CommandEntry(
          action: CommandPaletteAction.toggleTheme,
          icon: widget.isDark ? LucideIcons.sun : LucideIcons.moon,
          title: widget.isDark ? '切换为浅色主题' : '切换为深色主题',
          subtitle: widget.isDark ? '暖纸浅色外观' : '暗房深色外观',
          keywords: ['theme', 'dark', 'light', '浅色', '深色', '主题'],
        ),
        const _CommandEntry(
          action: CommandPaletteAction.openToday,
          icon: LucideIcons.sun,
          title: '前往今天',
          subtitle: '今日时间线与待办',
          keywords: ['today', '今天'],
        ),
        const _CommandEntry(
          action: CommandPaletteAction.openPlan,
          icon: LucideIcons.compass,
          title: '前往计划',
          subtitle: '本季重心、任务、习惯与日历',
          keywords: ['plan', '计划', '重心'],
        ),
        const _CommandEntry(
          action: CommandPaletteAction.openTasks,
          icon: LucideIcons.listTodo,
          title: '前往任务',
          subtitle: '清单与四象限任务管理',
          keywords: ['tasks', 'todo', '任务'],
        ),
        const _CommandEntry(
          action: CommandPaletteAction.openHabits,
          icon: LucideIcons.repeat,
          title: '前往习惯',
          subtitle: '日常习惯记录与轨迹',
          keywords: ['habits', '习惯', '打卡'],
        ),
        const _CommandEntry(
          action: CommandPaletteAction.openCalendar,
          icon: LucideIcons.calendarDays,
          title: '前往日历',
          subtitle: '月历与日程记录',
          keywords: ['calendar', '日历'],
        ),
        const _CommandEntry(
          action: CommandPaletteAction.openReview,
          icon: LucideIcons.bookOpen,
          title: '前往回顾',
          subtitle: '周期复盘与回应',
          keywords: ['review', '回顾', '每周的信'],
        ),
        const _CommandEntry(
          action: CommandPaletteAction.openMilestones,
          icon: LucideIcons.flag,
          title: '前往大事记',
          subtitle: '重要时刻与成果沉淀',
          keywords: ['milestone', 'output', '大事记', '成果'],
        ),
        const _CommandEntry(
          action: CommandPaletteAction.openStats,
          icon: LucideIcons.chartColumn,
          title: '前往数一数',
          subtitle: '真实行为统计与趋势',
          keywords: ['stats', '统计', '数一数'],
        ),
        const _CommandEntry(
          action: CommandPaletteAction.openIdeas,
          icon: LucideIcons.lightbulb,
          title: '前往想法',
          subtitle: '碎片观察与随手记',
          keywords: ['ideas', 'observation', '想法', '观察'],
        ),
        const _CommandEntry(
          action: CommandPaletteAction.openSettings,
          icon: LucideIcons.settings,
          title: '打开设置',
          subtitle: '外观、账号同步、外部连接与偏好',
          keywords: ['settings', '设置', '偏好'],
        ),
      ];

  List<_CommandEntry> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _entries;
    return _entries.where((entry) {
      return entry.title.toLowerCase().contains(q) ||
          entry.subtitle.toLowerCase().contains(q) ||
          entry.keywords.any((k) => k.toLowerCase().contains(q));
    }).toList();
  }

  void _select(CommandPaletteAction action) {
    FxDialog.finish(
      context,
      CommandPaletteResult(action, query: _query.trim()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = _filtered;
    final trimmed = _query.trim();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FxInput(
          key: const ValueKey('command_palette.input'),
          controller: _controller,
          autofocus: true,
          placeholder: '输入命令、页面名称，或直接回车进入全文搜索',
          leading: Icon(
            LucideIcons.search,
            size: SlowlightIconSize.sm,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          onChanged: (value) => setState(() => _query = value),
          onSubmitted: (_) {
            if (items.isNotEmpty) {
              _select(items.first.action);
            } else {
              _select(CommandPaletteAction.openSearch);
            }
          },
        ),
        const SizedBox(height: SlowlightSpacing.xl),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 340),
          child: ListView(
            shrinkWrap: true,
            children: [
              if (trimmed.isNotEmpty) ...[
                FxListTile(
                  key: const ValueKey('command_palette.search_query'),
                  dense: true,
                  leading: Icon(
                    LucideIcons.search,
                    size: SlowlightIconSize.md,
                    color: AppTheme.amberAccent(theme.brightness),
                  ),
                  title: Text(
                    '搜索「$trimmed」',
                    style: SlowlightTypography.body(context).copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    '在任务、习惯、想法与回顾中查找',
                    style: SlowlightTypography.caption(context).copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  onTap: () => _select(CommandPaletteAction.openSearch),
                ),
                const FxSeparator.horizontal(),
              ],
              if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: SlowlightSpacing.page,
                  ),
                  child: Center(
                    child: Text(
                      '没有匹配的快捷命令，按回车直接全文搜索',
                      style: SlowlightTypography.secondary(context).copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              else
                for (final entry in items)
                  FxListTile(
                    key: ValueKey('command_palette.item.${entry.action.name}'),
                    dense: true,
                    leading: Icon(
                      entry.icon,
                      size: SlowlightIconSize.md,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    title: Text(
                      entry.title,
                      style: SlowlightTypography.secondary(context).copyWith(
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                    subtitle: Text(
                      entry.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SlowlightTypography.caption(context).copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    onTap: () => _select(entry.action),
                  ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 全局「＋ 记下」快捷采集弹窗 / 底部 Sheet（留在当前页不打断心流，带草稿退出保护）。
class QuickCaptureModal {
  static Future<String?> show(
    BuildContext context, {
    required List<TodoList> lists,
  }) async {
    final controller = TextEditingController();
    var kindIndex = 0; // 0: 打算(任务), 1: 想法
    var submitting = false;
    String? errorText;

    Future<void> handleDismiss(BuildContext modalCtx) async {
      if (submitting) return;
      if (controller.text.trim().isEmpty) {
        FxDialog.finish(modalCtx);
        return;
      }
      final discard = await FxDialog.confirm(
        context: modalCtx,
        title: '放弃未保存的内容？',
        content: '当前已输入的文字尚未保存，关闭后将不会保留。',
        confirmText: '放弃',
        cancelText: '继续输入',
      );
      if (discard == true && modalCtx.mounted) {
        FxDialog.finish(modalCtx);
      }
    }

    Widget buildBody(BuildContext modalCtx, StateSetter setModalState) {
      final theme = Theme.of(modalCtx);
      Future<void> submit() async {
        final text = controller.text.trim();
        if (text.isEmpty || submitting) return;
        setModalState(() {
          submitting = true;
          errorText = null;
        });
        try {
          if (kindIndex == 0) {
            var activeLists = lists;
            if (activeLists.isEmpty) {
              activeLists = await DataService().getLists();
            }
            if (activeLists.isEmpty) {
              throw StateError('请先创建清单');
            }
            final inbox = activeLists.firstWhere(
              (l) => l.isInbox,
              orElse: () => activeLists.first,
            );
            await DataService().createTask(
              listId: inbox.id,
              title: text,
              dueDate: DateUtils.dateOnly(DateTime.now()),
            );
            if (modalCtx.mounted) FxDialog.finish(modalCtx, 'task');
          } else {
            await ReflectionRepository().create(
              content: text,
              entryType: 'observation',
              context: const {'source': 'quick_capture'},
            );
            if (modalCtx.mounted) FxDialog.finish(modalCtx, 'idea');
          }
        } catch (_) {
          if (modalCtx.mounted) {
            setModalState(() {
              submitting = false;
              errorText = '保存未确认，请检查状态后重试';
            });
          }
        }
      }

      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FxSegmented(
            labels: const ['打算（任务）', '想法'],
            selectedIndex: kindIndex,
            onChanged: (i) => setModalState(() => kindIndex = i),
            backgroundColor: fxSubtleSurface(modalCtx),
            selectedColor: fxSurface(modalCtx),
            borderRadius: SlowlightRadius.md,
          ),
          const SizedBox(height: SlowlightSpacing.xl),
          FxInput(
            key: const ValueKey('quick_capture.input'),
            controller: controller,
            autofocus: true,
            maxLines: 3,
            minLines: 2,
            placeholder: kindIndex == 0 ? '写下一件今天或接下来的打算…' : '记下一个想法或观察…',
            onSubmitted: (_) => unawaited(submit()),
          ),
          if (errorText != null) ...[
            const SizedBox(height: SlowlightSpacing.md),
            Text(
              errorText!,
              style: SlowlightTypography.caption(modalCtx).copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
          const SizedBox(height: SlowlightSpacing.xl),
          FxActionBar(
            leading: Wrap(
              spacing: SlowlightSpacing.xs,
              runSpacing: SlowlightSpacing.xs,
              children: [
                FxButton(
                  label: '详细任务',
                  size: FxButtonSize.sm,
                  variant: FxButtonVariant.ghost,
                  onPressed: submitting
                      ? null
                      : () => FxDialog.finish(modalCtx, 'detail_task'),
                ),
                if (RecordRepository.available)
                  FxButton(
                    label: '成果/总结',
                    size: FxButtonSize.sm,
                    variant: FxButtonVariant.ghost,
                    onPressed: submitting
                        ? null
                        : () => FxDialog.finish(modalCtx, 'record'),
                  ),
              ],
            ),
            actions: [
              FxButton(
                key: const ValueKey('quick_capture.submit'),
                label: submitting ? '保存中…' : '记下',
                onPressed: submitting ? null : () => unawaited(submit()),
              ),
            ],
          ),
        ],
      );
    }

    try {
      if (ResponsiveLayout.isDesktopOrWider(context)) {
        return await FxDialog.show<String>(
          context: context,
          title: '记下一条',
          variant: FxDialogVariant.quick,
          child: StatefulBuilder(
            builder: (ctx, setModalState) => buildBody(ctx, setModalState),
          ),
        );
      }
      BuildContext? sheetRouteContext;
      return await FxSheet.show<String>(
        context: context,
        title: const Text('记下一条'),
        fixedBody: true,
        onDismissRequested: () => handleDismiss(sheetRouteContext ?? context),
        builder: (ctx) {
          sheetRouteContext = ctx;
          return StatefulBuilder(
            builder: (sheetCtx, setModalState) =>
                buildBody(sheetCtx, setModalState),
          );
        },
      );
    } finally {
      controller.dispose();
    }
  }
}

/// 桌面侧栏「护眼守护」状态弹层（无“跳过率”审判指标）。
class EyeCareStatusDialog {
  static String formatClock(int seconds) {
    final safe = seconds < 0 ? 0 : seconds;
    final m = (safe ~/ 60).toString().padLeft(2, '0');
    final s = (safe % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  static String formatMinutesLabel(int seconds) {
    final mins = seconds ~/ 60;
    if (mins < 60) return '$mins 分钟';
    final h = mins ~/ 60;
    final m = mins % 60;
    return m == 0 ? '$h 小时' : '$h 小时 $m 分';
  }

  static String subtitle(ReminderService service) {
    if (service.paused) return '已暂停守护';
    return switch (service.state) {
      'working' => '下一轮小憩 ${formatClock(service.remainingSeconds)}',
      'micro_rest' => '小憩中 ${formatClock(service.remainingSeconds)}',
      'long_rest' => '长休中 ${formatClock(service.remainingSeconds)}',
      _ => '未开始 · 点击查看',
    };
  }

  static Future<String?> show(BuildContext context, ReminderService service) {
    return FxDialog.show<String>(
      context: context,
      title: '护眼守护',
      variant: FxDialogVariant.confirm,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            subtitle(service),
            style: SlowlightTypography.tabular(
              SlowlightTypography.sectionTitle(context),
            ),
          ),
          const SizedBox(height: SlowlightSpacing.xl),
          FxCard(
            padding: const EdgeInsets.all(SlowlightSpacing.xl),
            color: fxSubtleSurface(context),
            border: Border.all(color: fxBorder(context)),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('今日用屏', style: SlowlightTypography.caption(context)),
                      const SizedBox(height: SlowlightSpacing.xs),
                      Text(
                        formatMinutesLabel(service.todayWorkSeconds),
                        style: SlowlightTypography.tabular(
                          SlowlightTypography.cardTitle(context),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('今日休息', style: SlowlightTypography.caption(context)),
                      const SizedBox(height: SlowlightSpacing.xs),
                      Text(
                        formatMinutesLabel(service.todayRestSeconds),
                        style: SlowlightTypography.tabular(
                          SlowlightTypography.cardTitle(context),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('完成轮次', style: SlowlightTypography.caption(context)),
                      const SizedBox(height: SlowlightSpacing.xs),
                      Text(
                        '${service.todayCycles} 轮',
                        style: SlowlightTypography.tabular(
                          SlowlightTypography.cardTitle(context),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: SlowlightSpacing.xl),
          FxActionBar(
            actions: [
              FxButton(
                label: '打开护眼页',
                size: FxButtonSize.sm,
                variant: FxButtonVariant.outline,
                onPressed: () => FxDialog.finish(context, 'page'),
              ),
              FxButton(
                label: '节奏设置',
                size: FxButtonSize.sm,
                variant: FxButtonVariant.ghost,
                onPressed: () => FxDialog.finish(context, 'settings'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
