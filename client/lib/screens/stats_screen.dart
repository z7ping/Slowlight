import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/read_state.dart';
import '../theme/app_theme.dart';
import '../ui/fx.dart';
import 'stats/stats_snapshot.dart';

/// Targets mirror the established mobile prototype's KPI actions.
enum StatsDestination { tasks, habits, focus, review, timeDistribution }

class StatsScreen extends StatefulWidget {
  final bool embedded;
  final int refreshTick;
  final ValueChanged<StatsDestination>? onNavigate;
  /// Test seam; the real screen continues to use StatsSnapshot.load.
  final Future<StatsSnapshot> Function()? snapshotLoader;

  const StatsScreen({
    super.key,
    this.embedded = false,
    this.onNavigate,
    this.snapshotLoader,
    this.refreshTick = 0,
  });

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  final _read = ReadState<StatsSnapshot>();
  StatsSnapshot? get _snapshot => _read.value;
  String? get _error => _read.error?.toString();
  int _periodDays = 7;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant StatsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refreshTick != oldWidget.refreshTick) _load();
  }

  Future<void> _load() async {
    final version = _read.begin('statistics');
    setState(() {});
    try {
      final data = await (widget.snapshotLoader ?? StatsSnapshot.load)();
      if (!mounted || !_read.accepts(version)) return;
      setState(() => _read.complete(version, data,
          partial: data.unavailableSources.isNotEmpty));
    } catch (e) {
      if (!mounted || !_read.accepts(version)) return;
      setState(() => _read.fail(version, e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = _snapshot != null
        ? _content(_snapshot!)
        : _read.loading
            ? const FxSkeletonPage(kind: FxSkeletonPageKind.stats)
            : _errorView();
    if (widget.embedded || !Navigator.of(context).canPop()) return body;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [const FxPageHeader(title: '统计'), Expanded(child: body)],
        ),
      ),
    );
  }

  Widget _content(StatsSnapshot data) {
    final theme = Theme.of(context);
    final desktop = ResponsiveLayout.isDesktopOrWider(context);
    // Android has the prototype's Today / last-7-calendar-days switch.
    // Windows retains the established 7-day compact dashboard.
    final days = desktop ? 7 : _periodDays;
    // Desktop titles use the current calendar week; mobile toggles a
    // rolling 7-day window or today, as specified by the prototype.
    final countDays = desktop ? DateTime.now().weekday : days;
    final completed = data.countInDays('task_completed', countDays);
    final habitChecks = data.countInDays('habit_checked', countDays);
    final focusMinutes = data.focusMinutesInDays(days);
    final observations = data.observationCountInDays(days);
    final restMinutes = _restMinutes(data);
    final outputsCount = _outputsCount(data);

    return FxRefresh(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(24, 22, 24, 40),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
            _summarySentence(
              completed: completed,
              habitChecks: habitChecks,
              focusMinutes: focusMinutes,
              days: days,
              desktop: desktop,
            ),
            key: const ValueKey('stats.summary.sentence'),
            style: SlowlightTypography.editorial(context),
          ),
          const SizedBox(height: SlowlightSpacing.md),
          if (!desktop) ...[
            FxSegmented(
              labels: const ['近 7 天', '今天'],
              selectedIndex: _periodDays == 7 ? 0 : 1,
              onChanged: (index) => setState(
                () => _periodDays = index == 0 ? 7 : 1,
              ),
              expanded: true,
            ),
            const SizedBox(height: SlowlightSpacing.md),
          ],
          if (_error != null || data.unavailableSources.isNotEmpty) ...[
            FxCard(
              padding: const EdgeInsets.all(12),
              expanded: true,
              child: Row(
                children: [
                  const Icon(LucideIcons.triangleAlert, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _error != null
                          ? '刷新未确认，以下仍是上次已确认的数据。'
                          : '部分统计来源未读取，未确认的数据以「—」表示。',
                      style: SlowlightTypography.secondary(context),
                    ),
                  ),
                  FxButton(
                    label: '重试',
                    variant: FxButtonVariant.ghost,
                    size: FxButtonSize.sm,
                    onPressed: _load,
                  ),
                ],
              ),
            ),
            const SizedBox(height: SlowlightSpacing.md),
          ],
          // 3 主大数（完成任务 / 习惯记录 / 专注时长）
          LayoutBuilder(
            builder: (context, constraints) {
              final textScale = MediaQuery.textScalerOf(context).scale(1);
              final minCellWidth =
                  (156 + (textScale - 1) * 40).clamp(156, 200).toDouble();
              var columns = desktop ? 3 : 2;
              double cellWidth(int count) =>
                  (constraints.maxWidth - 12 * (count - 1)) / count;
              if (columns == 3 && cellWidth(3) < minCellWidth) columns = 2;
              if (columns == 2 && cellWidth(2) < minCellWidth) columns = 1;

              final width = cellWidth(columns);
              final primaryCells = <({StatsDestination target, FxStatCell cell})>[
                (
                  target: StatsDestination.tasks,
                  cell: FxStatCell(
                    value: completed?.toString() ?? '—',
                    label: desktop ? '本周完成任务' : '完成任务',
                  ),
                ),
                (
                  target: StatsDestination.habits,
                  cell: FxStatCell(
                    value: habitChecks?.toString() ?? '—',
                    label: desktop ? '习惯打卡次数' : '习惯记录',
                  ),
                ),
                (
                  target: StatsDestination.focus,
                  cell: FxStatCell(
                    value: focusMinutes == null ? '—' : _focusText(focusMinutes),
                    label: desktop ? '专注总时长'
                        : days == 7 ? '近 7 天专注' : '今日专注',
                  ),
                ),
              ];
              return Wrap(
                key: const ValueKey('stats.primary.grid'),
                spacing: 12,
                runSpacing: 12,
                children: primaryCells.map((item) {
                  final cell = widget.onNavigate == null
                      ? item.cell
                      : FxInkWell(
                          key: ValueKey('stats.kpi.${item.target.name}'),
                          borderRadius:
                              BorderRadius.circular(SlowlightRadius.lg),
                          onTap: () => widget.onNavigate!(item.target),
                          child: Semantics(
                            button: true,
                            child: item.cell,
                          ),
                        );
                  return SizedBox(width: width, child: cell);
                }).toList(growable: false),
              );
            },
          ),
          const SizedBox(height: SlowlightSpacing.md),
          // 1 行 3 次级轻条（休息 / 想法 / 成果）
          FxCard(
            key: const ValueKey('stats.secondary.strip'),
            expanded: true,
            padding: const EdgeInsets.symmetric(
              horizontal: SlowlightSpacing.xxxl,
              vertical: SlowlightSpacing.md,
            ),
            child: SizedBox(
              width: double.infinity,
              child: Wrap(
                spacing: SlowlightSpacing.page,
                runSpacing: SlowlightSpacing.md,
                children: [
                  _secondaryMetric(
                    label: '休息',
                    value: restMinutes == null ? '—' : _focusText(restMinutes),
                  ),
                  _secondaryMetric(
                    key: const ValueKey('stats.kpi.review'),
                    label: '想法与观察',
                    value: observations?.toString() ?? '—',
                    onTap: widget.onNavigate == null
                        ? null
                        : () => widget.onNavigate!(StatsDestination.review),
                  ),
                  _secondaryMetric(
                    label: '阶段成果',
                    value: outputsCount?.toString() ?? '—',
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              final chart = FxCard(
                padding: const EdgeInsets.all(16),
                expanded: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const FxSectionHeader(title: '每日专注时长', trailing: '分钟'),
                    const SizedBox(height: 18),
                    desktop ? _bars(data) : _focusHistory(data),
                    const SizedBox(height: 10),
                    Text(
                      _factNote(data),
                      style: SlowlightTypography.caption(
                        context,
                      ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              );
              final distribution = FxCard(
                padding: const EdgeInsets.all(16),
                expanded: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const FxSectionHeader(title: '时间分配', trailing: '近 7 天'),
                    const SizedBox(height: 12),
                    _timeDistribution(data),
                    if (widget.onNavigate != null) ...[
                      const SizedBox(height: 6),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FxButton(
                          label: '查看详细时间分配',
                          variant: FxButtonVariant.link,
                          size: FxButtonSize.sm,
                          expanded:
                              SlowlightPlatformDensity.usesMobileTouchTargets,
                          onPressed: () => widget.onNavigate!(
                            StatsDestination.timeDistribution,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
              if (!desktop) {
                return Column(
                  children: [
                    chart,
                    const SizedBox(height: 14),
                    distribution,
                    const SizedBox(height: 14),
                    FxCard(
                      padding: const EdgeInsets.all(16),
                      expanded: true,
                      child: _recordFacts(data, days),
                    ),
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 13, child: chart),
                  const SizedBox(width: 16),
                  Expanded(flex: 10, child: distribution),
                ],
              );
            },
          ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _focusHistory(StatsSnapshot data) {
    final points = data.focusLast7;
    if (!data.hasSource('session_stats') || points.isEmpty) {
      return const SizedBox(
        height: 132,
        child: Center(child: Text('近 7 天专注记录暂不可用')),
      );
    }
    final maximum = points.fold<int>(
      1, (value, point) => point.minutes > value ? point.minutes : value,
    );
    const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
    return Column(
      children: points.map((point) {
        final day = point.day;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            children: [
              SizedBox(
                width: 82,
                child: Text(
                  '${day.month}/${day.day} · 周${weekdays[day.weekday - 1]}',
                  style: SlowlightTypography.caption(context),
                ),
              ),
              Expanded(
                child: FxProgress(
                  value: point.minutes / maximum,
                  height: 7,
                  color: AppTheme.chartBlue,
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 48,
                child: Text(
                  '${point.minutes} 分',
                  textAlign: TextAlign.end,
                  style: SlowlightTypography.caption(context),
                ),
              ),
            ],
          ),
        );
      }).toList(growable: false),
    );
  }

  Widget _recordFacts(StatsSnapshot data, int days) {
    final now = DateTime.now();
    final dates = List.generate(days, (index) =>
        DateTime(now.year, now.month, now.day - days + index + 1));
    final hasObservations = dates.every((day) =>
        data.countOn(day, 'reflection_count') != null ||
        data.countOn(day, 'observation_count') != null);
    final values = dates.map((day) {
      final tasks = data.countOn(day, 'task_completed');
      final habits = data.countOn(day, 'habit_checked');
      if (tasks == null || habits == null) return null;
      final observations = hasObservations
          ? (data.countOn(day, 'reflection_count') ??
              data.countOn(day, 'observation_count')!)
          : 0;
      return tasks + habits + observations;
    }).toList(growable: false);
    final known = values.whereType<int>().toList(growable: false);
    final maximum = known.fold<int>(1,
        (largest, current) => current > largest ? current : largest);
    const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FxSectionHeader(
          title: hasObservations ? '记录事实' : '任务与习惯记录',
          trailing: days == 7 ? '近 7 天' : '今天',
        ),
        const SizedBox(height: 12),
        if (known.isEmpty)
          Text('记录来源暂不可用',
              style: SlowlightTypography.secondary(context))
        else if (known.every((value) => value == 0))
          Text(
            hasObservations ? '这段时间还没有记录' : '暂无任务或习惯记录',
            style: SlowlightTypography.secondary(context),
          )
        else
          ...List.generate(dates.length, (index) {
            final day = dates[index];
            final count = values[index];
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  SizedBox(
                    width: 82,
                    child: Text(
                      '${day.month}/${day.day} · 周${weekdays[day.weekday - 1]}',
                      style: SlowlightTypography.caption(context),
                    ),
                  ),
                  Expanded(
                    child: count == null
                        ? const SizedBox(height: 7)
                        : FxProgress(
                            value: count / maximum,
                            height: 7,
                            color: AppTheme.chartBlue,
                          ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 32,
                    child: Text(
                      count?.toString() ?? '—',
                      textAlign: TextAlign.end,
                      style: SlowlightTypography.caption(context),
                    ),
                  ),
                ],
              ),
            );
          }),
        if (!hasObservations) ...[
          const SizedBox(height: 8),
          Text(
            '观察数量未纳入趋势（当前来源未提供每日观察事实）',
            style: SlowlightTypography.caption(context),
          ),
        ],
      ],
    );
  }

  Widget _bars(StatsSnapshot data) {
    final points = data.focusLast7;
    if (!data.hasSource('session_stats') || points.isEmpty) {
      return const SizedBox(
        height: 132,
        child: Center(child: Text('近 7 天专注记录暂不可用')),
      );
    }
    final values = points
        .map((row) => row.minutes.toDouble())
        .toList(growable: false);
    final max = values.fold<double>(1, (a, b) => b > a ? b : a);
    const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
    return SizedBox(
      height: 166,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: List.generate(values.length, (index) {
          final value = values[index];
          final isPeak = value > 0 && value >= max;
          final label = weekdays[points[index].day.weekday - 1];
          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Container(
                        width: 18,
                        height: value <= 0 ? 4 : 108 * value / max,
                        decoration: BoxDecoration(
                          color: isPeak
                              ? SlowlightSemanticColor.amber(
                                  Theme.of(context).brightness,
                                )
                              : Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant
                                  .withValues(alpha: value <= 0 ? 0.16 : 0.36),
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(SlowlightRadius.md),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    label,
                    style: SlowlightTypography.caption(context).copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _timeDistribution(StatsSnapshot data) {
    final raw = data.timeDistribution['tags'];
    if (!data.hasSource('time_distribution') || raw is! List || raw.isEmpty) {
      final total = data.timeDistribution['total_min'];
      final fallback = !data.hasSource('time_distribution') || raw is! List
          ? '时间分配暂不可用'
          : total is num && total > 0
              ? '已记录 ${_focusText(total.toInt())} · 暂无分类'
              : total == 0
                  ? '暂无时间分配记录'
                  : '时间分配统计待核对';
      return Text(
        fallback,
        style: SlowlightTypography.secondary(
          context,
        ).copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      );
    }
    final items = raw
        .take(4)
        .map((value) => Map<String, dynamic>.from(value as Map))
        .toList(growable: false);
    final colors = [
      SlowlightSemanticColor.amber(Theme.of(context).brightness),
      AppTheme.chartBlue,
      AppTheme.chartGreen,
      AppTheme.chartPurple,
    ];
    return Column(
      children: List.generate(items.length, (index) {
        final item = items[index];
        final percent =
            ((item['percent'] as num?)?.toDouble() ?? 0)
                .clamp(0, 100)
                .toDouble();
        final minutes = (item['total_min'] as num?)?.toInt() ?? 0;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${item['icon'] ?? ''} ${item['name'] ?? ''}'.trim(),
                      style: SlowlightTypography.secondary(context),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _focusText(minutes),
                      textAlign: TextAlign.end,
                      style: SlowlightTypography.caption(context).copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              FxProgress(
                value: percent / 100,
                height: 7,
                color: colors[index % colors.length],
              ),
            ],
          ),
        );
      }),
    );
  }

  int? _restMinutes(StatsSnapshot data) {
    if (!data.hasSource('reminder_stats')) return null;
    final seconds = data.reminderStats['total_rest_seconds'] ??
        data.reminderStats['rest_seconds'];
    if (seconds is num) return seconds.toInt() ~/ 60;
    final minutes = data.reminderStats['total_rest_minutes'];
    if (minutes is num) return minutes.toInt();
    return 0;
  }

  int? _outputsCount(StatsSnapshot data) {
    if (!data.hasSource('output_stats')) return null;
    final total = data.outputStats['total'] ?? data.outputStats['count'];
    return total is num ? total.toInt() : 0;
  }

  String _summarySentence({
    required int? completed,
    required int? habitChecks,
    required int? focusMinutes,
    required int days,
    required bool desktop,
  }) {
    final prefix = desktop ? '这周' : (days == 1 ? '今天' : '近 7 天');
    if (completed == null && habitChecks == null && focusMinutes == null) {
      return '$prefix的事实仍在核对中。';
    }
    final parts = <String>[];
    if (completed != null) parts.add('完成了 $completed 件任务');
    if (habitChecks != null) parts.add('$habitChecks 次习惯记录');
    if (focusMinutes != null && focusMinutes > 0) {
      parts.add('专注 ${_focusText(focusMinutes)}');
    }
    if (parts.isEmpty) return '$prefix还没有留下的记录。';
    return '$prefix${parts.join('，')}。';
  }

  Widget _secondaryMetric({
    Key? key,
    required String label,
    required String value,
    VoidCallback? onTap,
  }) {
    final theme = Theme.of(context);
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: SlowlightTypography.caption(context).copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: SlowlightSpacing.md),
        Text(
          value,
          style: SlowlightTypography.secondary(context).copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
    if (onTap == null) return KeyedSubtree(key: key, child: row);
    return FxInkWell(
      key: key,
      borderRadius: BorderRadius.circular(SlowlightRadius.sm),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: SlowlightSpacing.xs,
          vertical: 2,
        ),
        child: Semantics(button: true, child: row),
      ),
    );
  }

  String _focusText(int minutes) {
    if (minutes < 60) return '$minutes 分';
    final hours = minutes / 60;
    final value = hours.toStringAsFixed(hours == hours.roundToDouble() ? 0 : 1);
    return '$value 小时';
  }

  String _factNote(StatsSnapshot data) {
    final points = data.focusLast7;
    if (!data.hasSource('session_stats') || points.isEmpty) {
      return '↳ 专注事实尚未确认，不使用任务数代替专注时长';
    }
    var best = points.first;
    for (final point in points.skip(1)) {
      if (point.minutes > best.minutes) best = point;
    }
    if (best.minutes == 0) return '↳ 近 7 天没有已记录的专注时长';
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return '↳ ${weekdays[best.day.weekday - 1]}专注最多：${best.minutes} 分钟';
  }

  Widget _errorView() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(LucideIcons.chartNoAxesColumn, size: 24),
          const SizedBox(height: 8),
          Text('统计数据加载失败', style: SlowlightTypography.cardTitle(context)),
          const SizedBox(height: 12),
          FxButton(
            label: '重试',
            variant: FxButtonVariant.secondary,
            onPressed: _load,
          ),
        ],
      ),
    );
  }
}
