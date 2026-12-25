import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/actual_rest.dart';
import '../../models/plan_models.dart';
import '../../models/review_archive_models.dart';
import '../../models/review_overview.dart';
import '../../repositories/plan_repository.dart';
import '../../repositories/review_archive_repository.dart';
import '../../services/data_service.dart';
import '../../ui/fx.dart';

class _EvidenceDetail {
  final String key;
  final String title;
  final String quoteText;
  final List<(String, String)> rows;

  const _EvidenceDetail({
    required this.key,
    required this.title,
    required this.quoteText,
    required this.rows,
  });
}

/// 回顾信件面板：承载「本周的信 | 月末长信」、句子级证据展开、收藏金句
/// 以及「试一试 / 改一下再试 → 顺手排入明天 08:00 时间线」闭环。
class ReviewLetterPanel extends StatefulWidget {
  final ReviewOverview? overview;
  final PlanRepository? planRepository;
  final ReviewArchiveRepository? archiveRepository;
  final Future<void> Function(String title, DateTime tomorrowAt8)?
      scheduleTomorrowHandler;
  final VoidCallback? onMutated;
  final ValueChanged<bool>? onModeChanged;

  const ReviewLetterPanel({
    super.key,
    this.overview,
    this.planRepository,
    this.archiveRepository,
    this.scheduleTomorrowHandler,
    this.onMutated,
    this.onModeChanged,
  });

  @override
  State<ReviewLetterPanel> createState() => _ReviewLetterPanelState();
}

class _ReviewLetterPanelState extends State<ReviewLetterPanel> {
  late final PlanRepository _planRepo =
      widget.planRepository ?? PlanRepository();
  late final ReviewArchiveRepository _archiveRepo =
      widget.archiveRepository ?? ReviewArchiveRepository();

  int _modeIndex = 0; // 0 = 本周的信, 1 = 月末长信
  String? _selectedEvidenceKey;
  List<SeasonFocus> _focuses = const [];
  List<TrialItem> _trials = const [];
  List<SavedQuote> _savedQuotes = const [];

  String? _trialDecision; // 'accepted' | 'skipped'
  String _acceptedTrialTitle = '';
  bool _scheduledTomorrow = false;
  bool _submittingTrial = false;
  bool _schedulingTomorrow = false;
  bool _editingCustomTrial = false;
  final TextEditingController _customTrialController = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(_loadContext());
  }

  @override
  void dispose() {
    _customTrialController.dispose();
    super.dispose();
  }

  Future<void> _loadContext() async {
    try {
      final quotes = await _archiveRepo.listSavedQuotes();
      if (mounted) {
        setState(() => _savedQuotes = quotes);
      }
    } catch (_) {
      // 收藏读取失败不阻塞主信件展示
    }

    try {
      final results = await Future.wait<dynamic>([
        _planRepo.listFocuses(),
        _planRepo.listTrials(),
      ]);
      if (!mounted) return;
      setState(() {
        _focuses = results[0] as List<SeasonFocus>;
        _trials = results[1] as List<TrialItem>;
      });
    } catch (_) {
      // 计划域数据不可用时仍保留纯事实信件
    }
  }

  Future<void> _saveQuote(String quote) async {
    final trimmed = quote.trim();
    if (trimmed.isEmpty) return;
    if (_savedQuotes.any((q) => q.quoteText == trimmed)) {
      FxNotice.showContent(context, const Text('这句话已在收藏金句中'));
      return;
    }
    try {
      final saved = await _archiveRepo.saveQuote(
        quoteText: trimmed,
        sourceLabel: _modeIndex == 1 ? '月末长信' : '本周的信',
        periodKey: widget.overview?.window.firstDay ?? '',
      );
      if (!mounted) return;
      setState(() => _savedQuotes = [saved, ..._savedQuotes]);
      FxNotice.showContent(
        context,
        const Text('已摘录并收藏这句话'),
        variant: FxNoticeVariant.success,
      );
    } catch (e) {
      if (!mounted) return;
      FxNotice.showContent(
        context,
        Text('收藏金句未确认：$e'),
        variant: FxNoticeVariant.warning,
      );
    }
  }

  Future<void> _removeQuote(SavedQuote quote) async {
    try {
      await _archiveRepo.deleteSavedQuote(quote.id);
      if (!mounted) return;
      setState(
        () => _savedQuotes = _savedQuotes.where((q) => q.id != quote.id).toList(),
      );
    } catch (e) {
      if (!mounted) return;
      FxNotice.showContent(
        context,
        Text('移除金句未确认：$e'),
        variant: FxNoticeVariant.warning,
      );
    }
  }

  Future<void> _acceptTrial(String title, String hypothesis) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty || _submittingTrial) return;
    setState(() => _submittingTrial = true);
    try {
      final created = await _planRepo.createTrial(
        title: trimmed,
        hypothesis: hypothesis,
      );
      if (!mounted) return;
      setState(() {
        _trials = [created, ..._trials];
        _trialDecision = 'accepted';
        _acceptedTrialTitle = created.title;
        _editingCustomTrial = false;
        _scheduledTomorrow = false;
      });
      widget.onMutated?.call();
      FxNotice.showContent(
        context,
        const Text('已加入「计划 · 正在试的事」'),
        variant: FxNoticeVariant.success,
      );
    } catch (e) {
      if (!mounted) return;
      FxNotice.showContent(
        context,
        Text('创建实验未确认：$e'),
        variant: FxNoticeVariant.warning,
      );
    } finally {
      if (mounted) setState(() => _submittingTrial = false);
    }
  }

  Future<void> _scheduleTomorrow() async {
    if (_schedulingTomorrow || _scheduledTomorrow) return;
    final title = _acceptedTrialTitle.trim().isEmpty
        ? _suggestedTrialTitle()
        : _acceptedTrialTitle.trim();
    setState(() => _schedulingTomorrow = true);
    try {
      final now = DateTime.now();
      final tomorrow8 = DateTime(now.year, now.month, now.day + 1, 8, 0);
      if (widget.scheduleTomorrowHandler != null) {
        await widget.scheduleTomorrowHandler!(title, tomorrow8);
      } else {
        await DataService().createTask(
          listId: 1,
          title: title,
          dueDate: tomorrow8,
          dueTime: '08:00',
          priority: 'medium',
        );
      }
      if (!mounted) return;
      setState(() => _scheduledTomorrow = true);
      widget.onMutated?.call();
      FxNotice.showContent(
        context,
        const Text('已同步排入明天 08:00 时间线'),
        variant: FxNoticeVariant.success,
      );
    } catch (e) {
      if (!mounted) return;
      FxNotice.showContent(
        context,
        Text('排入明天未确认：$e'),
        variant: FxNoticeVariant.warning,
      );
    } finally {
      if (mounted) setState(() => _schedulingTomorrow = false);
    }
  }

  int? _count(String kind) => widget.overview?.measure(kind).count;
  int? _seconds(String kind) => widget.overview?.measure(kind).seconds;

  int _daysRemainingInSeason() {
    final now = DateTime.now();
    final endMonth = (((now.month - 1) ~/ 3) + 1) * 3;
    final seasonEnd = DateTime(now.year, endMonth + 1, 0);
    return seasonEnd.difference(DateTime(now.year, now.month, now.day)).inDays + 1;
  }

  String _suggestedTrialTitle() {
    final activeFocus = _focuses.where((f) => f.isActive).toList();
    if (activeFocus.isNotEmpty) {
      return '明天上午先给「${activeFocus.first.title}」留 25 分钟';
    }
    return '每天先定一条今日主线，上午优先推进 25 分钟';
  }

  List<_EvidenceDetail> _buildEvidences() {
    final tasks = _count('task_completed');
    final habits = _count('habit_checked');
    final focusSec = _seconds('session_ended');
    final restSec = _seconds('rest');
    final outputs = _count('output');
    final obs = _count('observation');
    final activeFocuses = _focuses.where((f) => f.isActive).toList();

    final focusLabel =
        focusSec == null ? '待核对' : ActualRest.formatDuration(focusSec);
    final restLabel =
        restSec == null ? '待核对' : ActualRest.formatDuration(restSec);

    return [
      _EvidenceDetail(
        key: 'rhythm',
        title: '本周期行动事实',
        quoteText: tasks == null && habits == null
            ? '「数据仍在同步或显影中，先看已确认的片段。」'
            : '「这段时间留下了 ${tasks ?? 0} 件完成任务、${habits ?? 0} 次习惯记录，专注 $focusLabel。」',
        rows: [
          ('完成任务', tasks == null ? '待核对' : '$tasks 件'),
          ('习惯记录', habits == null ? '待核对' : '$habits 次'),
          ('专注时长', focusLabel),
        ],
      ),
      _EvidenceDetail(
        key: 'balance',
        title: '节奏与沉淀分布',
        quoteText: restSec == null
            ? ((obs ?? 0) > 0
                ? '「没有记录，不等于没有发生；这段时间还留下了 $obs 条观察记录，也是真实节奏的一部分。」'
                : '「没有记录，不等于没有发生；留白和停顿，也是真实节奏的一部分。」')
            : '「没有记录，不等于没有发生；留下的 $restLabel 休息与 ${obs ?? 0} 条观察，也是真实节奏的一部分。」',
        rows: [
          ('实际休息', restLabel),
          ('观察与想法', obs == null ? '待核对' : '$obs 条'),
          ('阶段成果', outputs == null ? '待核对' : '$outputs 项'),
        ],
      ),
      if (activeFocuses.isNotEmpty)
        _EvidenceDetail(
          key: 'focus',
          title: '对照本季重心',
          quoteText:
              '「本季重心只有 ${activeFocuses.length} 件：${activeFocuses.map((e) => e.title).join('、')}。」',
          rows: [
            for (final f in activeFocuses)
              (f.title, f.why.isEmpty ? '进行中' : f.why),
          ],
        ),
    ];
  }

  Widget _evidenceSpan(_EvidenceDetail detail, String text) {
    final selected = _selectedEvidenceKey == detail.key;
    final theme = Theme.of(context);
    final amber = SlowlightSemanticColor.amber(theme.brightness);
    return FxInkWell(
      key: ValueKey('review.letter.ev.${detail.key}'),
      borderRadius: BorderRadius.circular(SlowlightRadius.sm),
      onTap: () => setState(() {
        _selectedEvidenceKey = selected ? null : detail.key;
      }),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: SlowlightSpacing.xs,
          vertical: 2,
        ),
        decoration: BoxDecoration(
          color: selected ? amber.withValues(alpha: 0.12) : Colors.transparent,
          border: Border(
            bottom: BorderSide(
              color: amber,
              width: selected ? 2 : 1.2,
            ),
          ),
        ),
        child: Text(
          text,
          style: SlowlightTypography.body(context).copyWith(
            color: theme.colorScheme.onSurface,
          ),
        ),
      ),
    );
  }

  Widget _evidenceCard(_EvidenceDetail detail) {
    final theme = Theme.of(context);
    final amber = SlowlightSemanticColor.amber(theme.brightness);
    final saved = _savedQuotes.any((q) => q.quoteText == detail.quoteText);
    return FxCard(
      key: const ValueKey('review.letter.evidence'),
      expanded: true,
      color: fxSurface(context),
      border: Border.all(
        color: amber.withValues(alpha: 0.45),
      ),
      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                LucideIcons.link2,
                size: 14,
                color: amber,
              ),
              const SizedBox(width: SlowlightSpacing.xs),
              Expanded(
                child: Text(
                  detail.title,
                  style: SlowlightTypography.cardTitle(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: SlowlightSpacing.md),
          for (final row in detail.rows) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: SlowlightSpacing.xs),
              child: Row(
                children: [
                  SizedBox(
                    width: 84,
                    child: Text(
                      row.$1,
                      style: SlowlightTypography.caption(context).copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      row.$2,
                      style: SlowlightTypography.secondary(context),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: SlowlightSpacing.md),
          FxButton(
            key: const ValueKey('review.letter.save_quote'),
            label: saved ? '已收藏这句话' : '摘录并收藏这句话',
            icon: LucideIcons.quote,
            size: FxButtonSize.sm,
            variant: saved ? FxButtonVariant.ghost : FxButtonVariant.outline,
            onPressed: saved ? null : () => unawaited(_saveQuote(detail.quoteText)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final amber = SlowlightSemanticColor.amber(theme.brightness);
    final isMonthly = _modeIndex == 1;
    final evidences = _buildEvidences();
    final activeFocuses = _focuses.where((f) => f.isActive).toList();
    final activeTrials = _trials.where((t) => t.isActive).toList();
    final tasks = _count('task_completed');
    final habits = _count('habit_checked');
    final totalSignals = (tasks ?? 0) + (habits ?? 0) + (_count('observation') ?? 0);
    final selectedEv = evidences.where((e) => e.key == _selectedEvidenceKey).firstOrNull ??
        evidences.first;
    final wide = ResponsiveLayout.isDesktopOrWider(context);
    final suggestion = _suggestedTrialTitle();

    final letterBody = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: SlowlightSpacing.md,
          runSpacing: SlowlightSpacing.md,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FxSegmented(
              key: const ValueKey('review.letter.mode'),
              labels: const ['本周的信', '月末长信'],
              selectedIndex: _modeIndex,
              onChanged: (i) {
                setState(() => _modeIndex = i);
                widget.onModeChanged?.call(i == 1);
              },
            ),
            if (widget.overview != null)
              Text(
                '${widget.overview!.window.firstDay} 至 ${widget.overview!.window.lastDay}',
                style: SlowlightTypography.caption(context).copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        const SizedBox(height: SlowlightSpacing.xl),
        Text(
          isMonthly
              ? '这一月，时间替你显影出真正重要的事。'
              : totalSignals == 0
                  ? '前七天先不用急着总结，先把真实发生的留下来。'
                  : '这段时间，你留下了 $totalSignals 条真实轨迹。',
          style: SlowlightTypography.editorial(context),
        ),
        const SizedBox(height: SlowlightSpacing.md),
        if (isMonthly && activeFocuses.isNotEmpty) ...[
          FxCard(
            expanded: true,
            padding: const EdgeInsets.all(SlowlightSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '对照本季重心 · ${activeFocuses.first.title}',
                  style: SlowlightTypography.secondary(context).copyWith(
                    color: amber,
                  ),
                ),
                const SizedBox(height: SlowlightSpacing.xs),
                Text(
                  activeFocuses.first.why.isEmpty
                      ? '本季还剩 ${_daysRemainingInSeason()} 天，继续把精力留给这件最重要的事。'
                      : '${activeFocuses.first.why}（本季还剩 ${_daysRemainingInSeason()} 天）',
                  style: SlowlightTypography.secondary(context),
                ),
              ],
            ),
          ),
          const SizedBox(height: SlowlightSpacing.md),
        ] else if (!isMonthly && activeTrials.isNotEmpty) ...[
          FxCard(
            expanded: true,
            padding: const EdgeInsets.all(SlowlightSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '回看上封信你试的事 · ${activeTrials.first.title}',
                  style: SlowlightTypography.secondary(context).copyWith(
                    color: amber,
                  ),
                ),
                const SizedBox(height: SlowlightSpacing.xs),
                Text(
                  activeTrials.first.reality.isEmpty
                      ? '正在实验中，尚未补记真实观察。'
                      : activeTrials.first.reality,
                  style: SlowlightTypography.secondary(context),
                ),
              ],
            ),
          ),
          const SizedBox(height: SlowlightSpacing.md),
        ],
        if (totalSignals == 0 && widget.overview != null) ...[
          Text(
            '7 日显影进度：记录满 7 天后，这里会自动对照你的高频方向、晚间节奏与留白时刻。',
            style: SlowlightTypography.secondary(context).copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: SlowlightSpacing.md),
        ],
        Wrap(
          spacing: SlowlightSpacing.xs,
          runSpacing: SlowlightSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _evidenceSpan(
              evidences[0],
              evidences[0].quoteText.replaceAll('「', '').replaceAll('」', ''),
            ),
          ],
        ),
        const SizedBox(height: SlowlightSpacing.md),
        Wrap(
          spacing: SlowlightSpacing.xs,
          runSpacing: SlowlightSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _evidenceSpan(
              evidences[1],
              evidences[1].quoteText.replaceAll('「', '').replaceAll('」', ''),
            ),
          ],
        ),
        if (!wide && _selectedEvidenceKey != null) ...[
          const SizedBox(height: SlowlightSpacing.md),
          _evidenceCard(selectedEv),
        ],
        if (!isMonthly) ...[
          const SizedBox(height: SlowlightSpacing.xl),
          FxCard(
            expanded: true,
            padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
            child: SizedBox(
              width: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                Text(
                  '可以试试：$suggestion',
                  style: SlowlightTypography.body(context),
                ),
                const SizedBox(height: SlowlightSpacing.md),
                if (_editingCustomTrial) ...[
                  FxInput(
                    key: const ValueKey('review.letter.custom_trial_input'),
                    controller: _customTrialController,
                    placeholder: '改写成你更想试的小实验…',
                    maxLines: 2,
                  ),
                  const SizedBox(height: SlowlightSpacing.md),
                  Wrap(
                    spacing: SlowlightSpacing.md,
                    runSpacing: SlowlightSpacing.md,
                    children: [
                      FxButton(
                        label: _submittingTrial ? '保存中…' : '确认开始实验',
                        size: FxButtonSize.sm,
                        onPressed: _submittingTrial
                            ? null
                            : () => unawaited(
                                  _acceptTrial(
                                    _customTrialController.text,
                                    '来自本周的信自定义实验',
                                  ),
                                ),
                      ),
                      FxButton(
                        label: '取消',
                        size: FxButtonSize.sm,
                        variant: FxButtonVariant.ghost,
                        onPressed: () =>
                            setState(() => _editingCustomTrial = false),
                      ),
                    ],
                  ),
                ] else if (_trialDecision == 'accepted') ...[
                  Text(
                    '已开始尝试：$_acceptedTrialTitle',
                    style: SlowlightTypography.secondary(context).copyWith(
                      color: amber,
                    ),
                  ),
                  const SizedBox(height: SlowlightSpacing.md),
                  Wrap(
                    spacing: SlowlightSpacing.md,
                    runSpacing: SlowlightSpacing.md,
                    children: [
                      FxButton(
                        key: const ValueKey('review.letter.schedule_tomorrow'),
                        label: _scheduledTomorrow
                            ? '已同步排入明天 08:00 时间线'
                            : (_schedulingTomorrow
                                ? '排入中…'
                                : '顺手排入明天 08:00 时间线'),
                        icon: _scheduledTomorrow
                            ? LucideIcons.check
                            : LucideIcons.calendarPlus,
                        size: FxButtonSize.sm,
                        variant: _scheduledTomorrow
                            ? FxButtonVariant.secondary
                            : FxButtonVariant.primary,
                        onPressed: _scheduledTomorrow || _schedulingTomorrow
                            ? null
                            : () => unawaited(_scheduleTomorrow()),
                      ),
                      FxButton(
                        label: '更改决定',
                        size: FxButtonSize.sm,
                        variant: FxButtonVariant.ghost,
                        onPressed: () => setState(() {
                          _trialDecision = null;
                          _scheduledTomorrow = false;
                        }),
                      ),
                    ],
                  ),
                ] else if (_trialDecision == 'skipped') ...[
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '这次先不试。',
                          style: SlowlightTypography.secondary(context).copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      FxButton(
                        label: '更改决定',
                        size: FxButtonSize.sm,
                        variant: FxButtonVariant.ghost,
                        onPressed: () => setState(() => _trialDecision = null),
                      ),
                    ],
                  ),
                ] else
                  Wrap(
                    spacing: SlowlightSpacing.md,
                    runSpacing: SlowlightSpacing.md,
                    children: [
                      FxButton(
                        key: const ValueKey('review.letter.try'),
                        label: _submittingTrial ? '加入中…' : '试一试',
                        icon: LucideIcons.sparkles,
                        size: FxButtonSize.sm,
                        onPressed: _submittingTrial
                            ? null
                            : () => unawaited(
                                  _acceptTrial(suggestion, '来自本周的信建议'),
                                ),
                      ),
                      FxButton(
                        key: const ValueKey('review.letter.edit_try'),
                        label: '改一下再试',
                        size: FxButtonSize.sm,
                        variant: FxButtonVariant.outline,
                        onPressed: () {
                          _customTrialController.text = suggestion;
                          setState(() => _editingCustomTrial = true);
                        },
                      ),
                      FxButton(
                        key: const ValueKey('review.letter.skip_try'),
                        label: '先不了',
                        size: FxButtonSize.sm,
                        variant: FxButtonVariant.ghost,
                        onPressed: () =>
                            setState(() => _trialDecision = 'skipped'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
        if (_savedQuotes.isNotEmpty) ...[
          const SizedBox(height: SlowlightSpacing.xl),
          Text(
            '收藏的金句（${_savedQuotes.length}）',
            style: SlowlightTypography.caption(context).copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: SlowlightSpacing.xs),
          for (final quote in _savedQuotes.take(3))
            Padding(
              padding: const EdgeInsets.only(bottom: SlowlightSpacing.xs),
              child: Row(
                children: [
                  Icon(
                    LucideIcons.quote,
                    size: 13,
                    color: amber,
                  ),
                  const SizedBox(width: SlowlightSpacing.xs),
                  Expanded(
                    child: Text(
                      quote.quoteText,
                      style: SlowlightTypography.secondary(context),
                    ),
                  ),
                  FxButton(
                    label: '移除',
                    size: FxButtonSize.sm,
                    variant: FxButtonVariant.ghost,
                    onPressed: () => unawaited(_removeQuote(quote)),
                  ),
                ],
              ),
            ),
        ],
      ],
    );

    return Padding(
      key: const ValueKey('review.letter.panel'),
      padding: const EdgeInsets.only(bottom: SlowlightSpacing.page),
      child: wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: letterBody),
                const SizedBox(width: 34),
                SizedBox(width: 264, child: _evidenceCard(selectedEv)),
              ],
            )
          : letterBody,
    );
  }
}
