import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/plan_models.dart';
import '../models/record_draft.dart';
import '../models/review_archive_models.dart';
import '../models/task.dart';
import '../repositories/plan_repository.dart';
import '../repositories/record_repository.dart';
import '../repositories/review_archive_repository.dart';
import '../services/data_service.dart';
import '../ui/fx.dart';
import '../widgets/record_dialogs.dart';

enum MilestoneKind { highlight, turning, low, dropped }

class _MilestoneItem {
  final String id;
  final String title;
  final MilestoneKind kind;
  final String kindLabel;
  final String dateText;
  final String note;
  final RecordKind? recordKind;
  final int? recordId;

  const _MilestoneItem({
    required this.id,
    required this.title,
    required this.kind,
    required this.kindLabel,
    required this.dateText,
    this.note = '',
    this.recordKind,
    this.recordId,
  });

  String get year => dateText.length >= 4 ? dateText.substring(0, 4) : '今年';

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'kind': kind.name,
        'date_text': dateText,
        'note': note,
      };

  factory _MilestoneItem.fromJson(Map<String, dynamic> json) {
    final rawKind = (json['kind'] as String?) ?? 'highlight';
    final kind = MilestoneKind.values.firstWhere(
      (k) => k.name == rawKind,
      orElse: () => MilestoneKind.highlight,
    );
    return _MilestoneItem(
      id: (json['id'] as String?) ?? '',
      title: (json['title'] as String?) ?? '',
      kind: kind,
      kindLabel: _kindDisplayName(kind),
      dateText: (json['date_text'] as String?) ?? '',
      note: (json['note'] as String?) ?? '',
    );
  }
}

String _kindDisplayName(MilestoneKind kind) => switch (kind) {
      MilestoneKind.highlight => '高光',
      MilestoneKind.turning => '转折',
      MilestoneKind.low => '低谷',
      MilestoneKind.dropped => '放下',
    };

/// 大事记与成果页面：4 类时刻节点（高光/转折/低谷/放下）、显影档案卡、正向轻提议与年度回看。
class MilestonesOverviewScreen extends StatefulWidget {
  final int refreshTick;
  final VoidCallback onChanged;
  final PlanRepository? planRepository;
  final ReviewArchiveRepository? archiveRepository;
  final Future<List<Task>> Function()? tasksLoader;

  const MilestonesOverviewScreen({
    super.key,
    required this.refreshTick,
    required this.onChanged,
    this.planRepository,
    this.archiveRepository,
    this.tasksLoader,
  });

  @override
  State<MilestonesOverviewScreen> createState() =>
      _MilestonesOverviewScreenState();
}

class _MilestonesOverviewScreenState extends State<MilestonesOverviewScreen> {
  static const _dismissedProposalsKey = 'slowlight_dismissed_milestone_proposals_v1';

  late final PlanRepository _planRepo =
      widget.planRepository ?? PlanRepository();
  late final ReviewArchiveRepository _archiveRepo =
      widget.archiveRepository ?? ReviewArchiveRepository();

  List<_MilestoneItem> _items = const [];
  List<_MilestoneItem> _customItems = const [];
  Set<String> _dismissedProposals = const {};
  MilestoneKind? _filter;
  bool _loading = true;
  bool _hasLoaded = false;
  bool _failed = false;
  int _loadVersion = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant MilestonesOverviewScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshTick != widget.refreshTick) {
      _load();
    }
  }

  Future<void> _load() async {
    final version = ++_loadVersion;
    if (mounted) {
      setState(() {
        _loading = !_hasLoaded;
        _failed = false;
      });
    }
    try {
      final collected = <_MilestoneItem>[];

      // 1. 正式落库（SQLite / Cloud）的大事记节点
      List<_MilestoneItem> custom = const [];
      Set<String> dismissed = const {};
      try {
        final records = await _archiveRepo.listMilestones();
        custom = records.map((MilestoneRecord r) {
          final kind = MilestoneKind.values.firstWhere(
            (k) => k.name == r.kind,
            orElse: () => MilestoneKind.highlight,
          );
          return _MilestoneItem(
            id: 'custom:${r.id}',
            title: r.title,
            kind: kind,
            kindLabel: _kindDisplayName(kind),
            dateText: r.occurredOn,
            note: r.note,
          );
        }).toList();
      } catch (_) {}
      try {
        final prefs = await SharedPreferences.getInstance();
        final rawDismissed = prefs.getStringList(_dismissedProposalsKey);
        if (rawDismissed != null) {
          dismissed = rawDismissed.toSet();
        }
      } catch (_) {}
      collected.addAll(custom);

      // 2. 里程碑任务
      final tasks = await (widget.tasksLoader ?? DataService().getAllTasks)();
      for (final Task task in tasks) {
        if (!task.isMilestone) continue;
        final dt = (task.completedAt ?? task.dueDate ?? task.createdAt).toLocal();
        collected.add(
          _MilestoneItem(
            id: 'task:${task.id}',
            title: task.title,
            kind: task.isCompleted
                ? MilestoneKind.highlight
                : MilestoneKind.turning,
            kindLabel: task.isCompleted ? '高光 · 里程碑' : '转折 · 里程碑进行中',
            dateText: _formatDate(dt),
            note: task.description ?? '',
          ),
        );
      }

      // 3. 计划域已放下的本季重心与实验（归入「放下」节点）
      try {
        final focuses = await _planRepo.listFocuses();
        for (final SeasonFocus focus in focuses) {
          if (focus.status != 'dropped') continue;
          collected.add(
            _MilestoneItem(
              id: 'focus:${focus.id}',
              title: focus.title,
              kind: MilestoneKind.dropped,
              kindLabel: '放下 · 本季重心',
              dateText: _formatDate(focus.updatedAt ?? DateTime.now()),
              note: focus.dropReason.isEmpty
                  ? '主动放下，把精力留给更重要的方向。'
                  : focus.dropReason,
            ),
          );
        }
        final trials = await _planRepo.listTrials();
        for (final TrialItem trial in trials) {
          if (trial.status != 'dropped') continue;
          collected.add(
            _MilestoneItem(
              id: 'trial:${trial.id}',
              title: trial.title,
              kind: MilestoneKind.dropped,
              kindLabel: '放下 · 实验止步',
              dateText: _formatDate(trial.updatedAt ?? DateTime.now()),
              note: trial.dropReason.isEmpty ? trial.reality : trial.dropReason,
            ),
          );
        }
      } catch (_) {}

      // 4. 成果与阶段总结
      if (RecordRepository.available) {
        final repo = await RecordRepository.open();
        final outputs = await repo.list(RecordKind.output, limit: 40);
        for (final row in outputs) {
          final id = row['id'] as int?;
          final title = (row['title'] as String? ?? '').trim();
          final rawDate = (row['created_at'] as String? ?? '');
          collected.add(
            _MilestoneItem(
              id: 'output:$id',
              title: title.isEmpty ? '未命名成果' : title,
              kind: MilestoneKind.highlight,
              kindLabel: '高光 · 成果',
              dateText: rawDate.length >= 10 ? rawDate.substring(0, 10) : '',
              recordKind: RecordKind.output,
              recordId: id,
            ),
          );
        }
        final summaries = await repo.list(RecordKind.summary, limit: 20);
        for (final row in summaries) {
          final id = row['id'] as int?;
          final title = (row['title'] as String? ?? '').trim();
          final rawDate = (row['created_at'] as String? ?? '');
          collected.add(
            _MilestoneItem(
              id: 'summary:$id',
              title: title.isEmpty ? '阶段总结' : title,
              kind: MilestoneKind.turning,
              kindLabel: '转折 · 阶段总结',
              dateText: rawDate.length >= 10 ? rawDate.substring(0, 10) : '',
              recordKind: RecordKind.summary,
              recordId: id,
            ),
          );
        }
      }

      collected.sort((a, b) => b.dateText.compareTo(a.dateText));
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _items = collected;
        _customItems = custom;
        _dismissedProposals = dismissed;
        _hasLoaded = true;
        _loading = false;
        _failed = false;
      });
    } catch (_) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  String _formatDate(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';

  Future<void> _dismissProposal(String key) async {
    final next = {..._dismissedProposals, key};
    setState(() => _dismissedProposals = next);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_dismissedProposalsKey, next.toList());
    } catch (_) {}
  }

  Future<void> _acceptProposal(_MilestoneItem candidate) async {
    try {
      await _archiveRepo.createMilestone(
        kind: MilestoneKind.highlight.name,
        title: candidate.title,
        note: '经由正向提议记入大事记。',
        occurredOn: candidate.dateText.isEmpty
            ? _formatDate(DateTime.now())
            : candidate.dateText,
      );
      await _dismissProposal(candidate.id);
      if (!mounted) return;
      FxNotice.showContent(
        context,
        const Text('已记入大事记'),
        variant: FxNoticeVariant.success,
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      FxNotice.showContent(
        context,
        Text('记入大事记未确认：$e'),
        variant: FxNoticeVariant.warning,
      );
    }
  }

  Future<void> _addCustomMilestone() async {
    final titleCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    var kind = MilestoneKind.highlight;

    final saved = await FxDialog.show<bool>(
      context: context,
      title: '记下一刻',
      child: StatefulBuilder(
        builder: (context, setModalState) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FxSegmented(
              labels: const ['高光', '转折', '低谷', '放下'],
              selectedIndex: kind.index,
              onChanged: (i) =>
                  setModalState(() => kind = MilestoneKind.values[i]),
            ),
            const SizedBox(height: SlowlightSpacing.md),
            FxInput(
              key: const ValueKey('milestones.dialog.title'),
              controller: titleCtrl,
              placeholder: '这一刻发生了什么？',
            ),
            const SizedBox(height: SlowlightSpacing.md),
            FxInput(
              key: const ValueKey('milestones.dialog.note'),
              controller: noteCtrl,
              placeholder: '留下一句当时真实的感受或原因（可选）',
              maxLines: 3,
            ),
          ],
        ),
      ),
      footerBuilder: (ctx) => Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          FxButton(
            label: '取消',
            variant: FxButtonVariant.ghost,
            onPressed: () => Navigator.of(ctx).pop(false),
          ),
          const SizedBox(width: SlowlightSpacing.md),
          FxButton(
            key: const ValueKey('milestones.dialog.submit'),
            label: '记入大事记',
            onPressed: () => Navigator.of(ctx).pop(true),
          ),
        ],
      ),
    );

    final title = titleCtrl.text.trim();
    final note = noteCtrl.text.trim();
    titleCtrl.dispose();
    noteCtrl.dispose();

    if (saved != true || title.isEmpty || !mounted) return;
    try {
      await _archiveRepo.createMilestone(
        kind: kind.name,
        title: title,
        note: note,
        occurredOn: _formatDate(DateTime.now()),
      );
      widget.onChanged();
      await _load();
    } catch (e) {
      if (!mounted) return;
      FxNotice.showContent(
        context,
        Text('记入大事记未确认：$e'),
        variant: FxNoticeVariant.warning,
      );
    }
  }

  Future<void> _createRecord(RecordKind kind) async {
    final changed = await RecordDialogs.edit(context, kind);
    if (!mounted || !changed) return;
    widget.onChanged();
    await _load();
  }

  Future<void> _openArchiveCard(_MilestoneItem item) async {
    await FxDialog.show<void>(
      context: context,
      title: '显影档案 · ${item.kindLabel}',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _kindMarker(item.kind),
              const SizedBox(width: SlowlightSpacing.md),
              Expanded(
                child: Text(
                  item.title,
                  style: SlowlightTypography.cardTitle(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: SlowlightSpacing.md),
          Text(
            item.dateText.isEmpty ? '时间未记录' : '发生于 ${item.dateText}',
            style: SlowlightTypography.caption(context).copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: SlowlightSpacing.md),
          Text(
            item.note.isEmpty ? '没有附加文字，事实本身已留痕。' : item.note,
            style: SlowlightTypography.body(context),
          ),
        ],
      ),
      footerBuilder: (ctx) => Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (item.recordKind != null && item.recordId != null) ...[
            FxButton(
              label: '打开完整记录',
              variant: FxButtonVariant.outline,
              onPressed: () async {
                Navigator.of(ctx).pop();
                final changed = await RecordDialogs.detail(
                  context,
                  item.recordKind!,
                  item.recordId!,
                );
                if (mounted && changed) {
                  widget.onChanged();
                  await _load();
                }
              },
            ),
            const SizedBox(width: SlowlightSpacing.md),
          ],
          FxButton(
            label: '知道了',
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ],
      ),
    );
  }

  Future<void> _openAnnualReview() async {
    final currentYear = DateTime.now().year.toString();
    final yearItems = _items.where((i) => i.year == currentYear).toList();
    final highlights =
        yearItems.where((i) => i.kind == MilestoneKind.highlight).length;
    final turnings =
        yearItems.where((i) => i.kind == MilestoneKind.turning).length;
    final lows = yearItems.where((i) => i.kind == MilestoneKind.low).length;
    final dropped =
        yearItems.where((i) => i.kind == MilestoneKind.dropped).length;

    await FxDialog.show<void>(
      context: context,
      title: '翻看 $currentYear 这一年',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            yearItems.isEmpty
                ? '这一年还没有留下大事记节点。'
                : '这一年一共留下了 ${yearItems.length} 个时刻：高光 $highlights · 转折 $turnings · 低谷 $lows · 放下 $dropped。',
            style: SlowlightTypography.body(context),
          ),
          if (yearItems.isNotEmpty) ...[
            const SizedBox(height: SlowlightSpacing.md),
            for (final item in yearItems.take(5))
              Padding(
                padding: const EdgeInsets.only(bottom: SlowlightSpacing.xs),
                child: Row(
                  children: [
                    _kindMarker(item.kind),
                    const SizedBox(width: SlowlightSpacing.md),
                    Expanded(
                      child: Text(
                        item.title,
                        style: SlowlightTypography.secondary(context),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      item.dateText,
                      style: SlowlightTypography.caption(context).copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
      footerBuilder: (ctx) => Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          FxButton(
            label: '合上这一年',
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ],
      ),
    );
  }

  /// 正向轻提议：只从高光/成果中提议，绝不提议低谷。
  _MilestoneItem? _positiveProposal() {
    for (final item in _items) {
      if (item.kind != MilestoneKind.highlight) continue;
      if (item.id.startsWith('custom:')) continue;
      if (_dismissedProposals.contains(item.id)) continue;
      final alreadyCustom = _customItems.any((c) => c.title == item.title);
      if (!alreadyCustom) return item;
    }
    return null;
  }

  Widget _kindMarker(MilestoneKind kind) {
    final theme = Theme.of(context);
    final amber = SlowlightSemanticColor.amber(theme.brightness);
    return switch (kind) {
      MilestoneKind.highlight => Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            color: amber,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: amber.withValues(alpha: 0.35),
                blurRadius: 6,
              ),
            ],
          ),
        ),
      MilestoneKind.turning => Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: amber, width: 2),
          ),
          child: Center(
            child: Container(
              width: 4,
              height: 4,
              decoration: BoxDecoration(
                color: amber,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      MilestoneKind.low => Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.55),
            shape: BoxShape.circle,
          ),
        ),
      MilestoneKind.dropped => Container(
          width: 11,
          height: 11,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
              width: 1.4,
            ),
          ),
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_loading && !_hasLoaded) {
      return const Center(child: FxSpinner());
    }
    if (_failed && !_hasLoaded) {
      return Center(
        child: FxEmptyState(
          icon: LucideIcons.triangleAlert,
          title: '大事记读取失败',
          subtitle: '暂时无法获取成果与里程碑记录，请重试。',
          action: FxButton(label: '重试', onPressed: _load),
        ),
      );
    }

    final proposal = _positiveProposal();
    final filtered = _filter == null
        ? _items
        : _items.where((i) => i.kind == _filter).toList();

    return FxRefresh(
      onRefresh: _load,
      child: ListView(
        key: const ValueKey('milestones.overview.list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: SlowlightPageInsets.scroll(context, bottom: 72),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FxActionBar(
                    leading: Text(
                      '留下值得回看的节点与成果',
                      style: SlowlightTypography.editorial(context),
                    ),
                    actions: [
                      FxButton(
                        key: const ValueKey('milestones.annual_review'),
                        label: '翻看这一年',
                        icon: LucideIcons.bookOpen,
                        size: FxButtonSize.sm,
                        variant: FxButtonVariant.outline,
                        onPressed: () => unawaited(_openAnnualReview()),
                      ),
                      FxButton(
                        key: const ValueKey('milestones.add_custom'),
                        label: '记一刻',
                        icon: LucideIcons.plus,
                        size: FxButtonSize.sm,
                        onPressed: () => unawaited(_addCustomMilestone()),
                      ),
                      if (RecordRepository.available) ...[
                        FxButton(
                          label: '记成果',
                          size: FxButtonSize.sm,
                          variant: FxButtonVariant.outline,
                          onPressed: () =>
                              unawaited(_createRecord(RecordKind.output)),
                        ),
                        FxButton(
                          label: '写总结',
                          size: FxButtonSize.sm,
                          variant: FxButtonVariant.ghost,
                          onPressed: () =>
                              unawaited(_createRecord(RecordKind.summary)),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: SlowlightSpacing.xl),
                  Wrap(
                    spacing: SlowlightSpacing.xs,
                    runSpacing: SlowlightSpacing.xs,
                    children: [
                      FxChoiceChip(
                        key: const ValueKey('milestones.filter.all'),
                        label: '全部（${_items.length}）',
                        selected: _filter == null,
                        onTap: () => setState(() => _filter = null),
                      ),
                      for (final kind in MilestoneKind.values)
                        FxChoiceChip(
                          key: ValueKey('milestones.filter.${kind.name}'),
                          label: _kindDisplayName(kind),
                          selected: _filter == kind,
                          onTap: () => setState(() => _filter = kind),
                        ),
                    ],
                  ),
                  if (proposal != null) ...[
                    const SizedBox(height: SlowlightSpacing.xl),
                    FxCard(
                      key: const ValueKey('milestones.positive_proposal'),
                      expanded: true,
                      color: fxSurface(context),
                      border: Border.all(
                        color: SlowlightSemanticColor.amber(theme.brightness)
                            .withValues(alpha: 0.45),
                      ),
                      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
                      child: Row(
                        children: [
                          Icon(
                            LucideIcons.sparkles,
                            size: 16,
                            color: SlowlightSemanticColor.amber(theme.brightness),
                          ),
                          const SizedBox(width: SlowlightSpacing.md),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '值得留下的时刻',
                                  style: SlowlightTypography.caption(context)
                                      .copyWith(
                                    color: SlowlightSemanticColor.amber(
                                      theme.brightness,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  proposal.title,
                                  style: SlowlightTypography.body(context),
                                ),
                              ],
                            ),
                          ),
                          FxButton(
                            label: '记入大事记',
                            size: FxButtonSize.sm,
                            onPressed: () =>
                                unawaited(_acceptProposal(proposal)),
                          ),
                          const SizedBox(width: SlowlightSpacing.xs),
                          FxButton(
                            label: '先不',
                            size: FxButtonSize.sm,
                            variant: FxButtonVariant.ghost,
                            onPressed: () =>
                                unawaited(_dismissProposal(proposal.id)),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: SlowlightSpacing.xl),
                  if (filtered.isEmpty)
                    FxCard(
                      padding: const EdgeInsets.symmetric(
                        vertical: SlowlightSpacing.page,
                        horizontal: SlowlightSpacing.xxxl,
                      ),
                      color: fxSurface(context),
                      border: Border.all(color: fxBorder(context)),
                      child: FxEmptyState(
                        icon: LucideIcons.flag,
                        title: _filter == null
                            ? '还没有留下大事记或成果'
                            : '还没有「${_kindDisplayName(_filter!)}」类型的记录',
                        subtitle: '把任务标为里程碑、记下阶段成果，或点击右上角「记一刻」留下节点。',
                        action: FxButton(
                          label: '记下第一刻',
                          icon: LucideIcons.plus,
                          onPressed: () => unawaited(_addCustomMilestone()),
                        ),
                      ),
                    )
                  else
                    for (var i = 0; i < filtered.length; i++) ...[
                      if (i > 0) const SizedBox(height: SlowlightSpacing.md),
                      FxCard(
                        padding: EdgeInsets.zero,
                        color: fxSurface(context),
                        border: Border.all(color: fxBorder(context)),
                        child: FxInkWell(
                          borderRadius:
                              BorderRadius.circular(SlowlightRadius.lg),
                          onTap: () => unawaited(_openArchiveCard(filtered[i])),
                          child: Padding(
                            padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
                            child: Row(
                              children: [
                                _kindMarker(filtered[i].kind),
                                const SizedBox(width: SlowlightSpacing.md),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        filtered[i].title,
                                        style: SlowlightTypography.body(context),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        filtered[i].dateText.isEmpty
                                            ? filtered[i].kindLabel
                                            : '${filtered[i].kindLabel} · ${filtered[i].dateText}',
                                        style: SlowlightTypography.caption(
                                          context,
                                        ).copyWith(
                                          color: theme
                                              .colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  LucideIcons.chevronRight,
                                  size: 16,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
