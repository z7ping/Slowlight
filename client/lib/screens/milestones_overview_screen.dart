import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/record_draft.dart';
import '../models/task.dart';
import '../repositories/record_repository.dart';
import '../services/data_service.dart';
import '../ui/fx.dart';
import '../widgets/record_dialogs.dart';

class _MilestoneItem {
  final String title;
  final String kindLabel;
  final String dateText;
  final RecordKind? recordKind;
  final int? recordId;

  const _MilestoneItem({
    required this.title,
    required this.kindLabel,
    required this.dateText,
    this.recordKind,
    this.recordId,
  });
}

/// 大事记与成果页面：聚合现有里程碑任务与成果/总结记录。
class MilestonesOverviewScreen extends StatefulWidget {
  final int refreshTick;
  final VoidCallback onChanged;

  const MilestonesOverviewScreen({
    super.key,
    required this.refreshTick,
    required this.onChanged,
  });

  @override
  State<MilestonesOverviewScreen> createState() =>
      _MilestonesOverviewScreenState();
}

class _MilestonesOverviewScreenState extends State<MilestonesOverviewScreen> {
  List<_MilestoneItem> _items = const [];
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
      final tasks = await DataService().getAllTasks();
      for (final Task task in tasks) {
        if (!task.isMilestone) continue;
        final dt = (task.completedAt ?? task.dueDate ?? task.createdAt).toLocal();
        collected.add(
          _MilestoneItem(
            title: task.title,
            kindLabel: task.isCompleted ? '高光 · 里程碑' : '里程碑进行中',
            dateText: '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}',
          ),
        );
      }

      if (RecordRepository.available) {
        final repo = await RecordRepository.open();
        final outputs = await repo.list(RecordKind.output, limit: 40);
        for (final row in outputs) {
          final id = row['id'] as int?;
          final title = (row['title'] as String? ?? '').trim();
          final rawDate = (row['created_at'] as String? ?? '');
          collected.add(
            _MilestoneItem(
              title: title.isEmpty ? '未命名成果' : title,
              kindLabel: '成果',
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
              title: title.isEmpty ? '阶段总结' : title,
              kindLabel: '阶段总结',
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

  Future<void> _createRecord(RecordKind kind) async {
    final changed = await RecordDialogs.edit(context, kind);
    if (!mounted || !changed) return;
    widget.onChanged();
    await _load();
  }

  Future<void> _openItem(_MilestoneItem item) async {
    if (item.recordKind == null || item.recordId == null) return;
    final changed = await RecordDialogs.detail(
      context,
      item.recordKind!,
      item.recordId!,
    );
    if (!mounted || !changed) return;
    widget.onChanged();
    await _load();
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
                      if (RecordRepository.available) ...[
                        FxButton(
                          label: '记成果',
                          icon: LucideIcons.plus,
                          size: FxButtonSize.sm,
                          onPressed: () => unawaited(_createRecord(RecordKind.output)),
                        ),
                        FxButton(
                          label: '写总结',
                          size: FxButtonSize.sm,
                          variant: FxButtonVariant.outline,
                          onPressed: () => unawaited(_createRecord(RecordKind.summary)),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: SlowlightSpacing.xl),
                  if (_items.isEmpty)
                    FxCard(
                      padding: const EdgeInsets.symmetric(
                        vertical: SlowlightSpacing.page,
                        horizontal: SlowlightSpacing.xxxl,
                      ),
                      color: fxSurface(context),
                      border: Border.all(color: fxBorder(context)),
                      child: FxEmptyState(
                        icon: LucideIcons.flag,
                        title: '还没有留下大事记或成果',
                        subtitle: '把任务标为里程碑，或记下一项阶段成果，都会按时间线沉淀在这里。',
                        action: RecordRepository.available
                            ? FxButton(
                                label: '记下第一项成果',
                                icon: LucideIcons.plus,
                                onPressed: () =>
                                    unawaited(_createRecord(RecordKind.output)),
                              )
                            : null,
                      ),
                    )
                  else
                    for (var i = 0; i < _items.length; i++) ...[
                      if (i > 0) const SizedBox(height: SlowlightSpacing.xl),
                      FxCard(
                        padding: EdgeInsets.zero,
                        color: fxSurface(context),
                        border: Border.all(color: fxBorder(context)),
                        child: FxInkWell(
                          borderRadius: BorderRadius.circular(SlowlightRadius.lg),
                          onTap: _items[i].recordId != null
                              ? () => unawaited(_openItem(_items[i]))
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
                            child: Row(
                              children: [
                                Icon(
                                  LucideIcons.flag,
                                  size: SlowlightIconSize.md,
                                  color: AppTheme.amberAccent(theme.brightness),
                                ),
                                const SizedBox(width: SlowlightSpacing.xl),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _items[i].title,
                                        style: SlowlightTypography.cardTitle(context),
                                      ),
                                      const SizedBox(height: SlowlightSpacing.xs),
                                      Text(
                                        '${_items[i].kindLabel} · ${_items[i].dateText}',
                                        style: SlowlightTypography.tabular(
                                          SlowlightTypography.caption(context)
                                              .copyWith(
                                            color: theme.colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (_items[i].recordId != null)
                                  Icon(
                                    LucideIcons.chevronRight,
                                    size: SlowlightIconSize.sm,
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
