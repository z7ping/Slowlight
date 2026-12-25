import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/reflection_entry.dart';
import '../models/todo_list.dart';
import '../repositories/reflection_repository.dart';
import '../ui/fx.dart';
import '../widgets/reflection_composer.dart';
import '../widgets/task_detail_sheet.dart';

/// 想法流页面：基于现有 ReflectionRepository (entryType = observation) 承载碎片想法与转任务。
class IdeasStreamScreen extends StatefulWidget {
  final int refreshTick;
  final List<TodoList> lists;
  final VoidCallback onChanged;

  const IdeasStreamScreen({
    super.key,
    required this.refreshTick,
    required this.lists,
    required this.onChanged,
  });

  @override
  State<IdeasStreamScreen> createState() => _IdeasStreamScreenState();
}

class _IdeasStreamScreenState extends State<IdeasStreamScreen> {
  final ReflectionRepository _repository = ReflectionRepository();
  List<ReflectionEntry> _entries = const [];
  bool _loading = true;
  bool _hasLoaded = false;
  bool _failed = false;
  int _filter = 0; // 0: 全部, 1: 未整理, 2: 已关联
  int _loadVersion = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant IdeasStreamScreen oldWidget) {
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
      final all = await _repository.recent(limit: 80);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _entries = all
            .where((entry) => entry.entryType == 'observation')
            .toList(growable: false);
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

  List<ReflectionEntry> get _visible {
    return switch (_filter) {
      1 => _entries
          .where((e) => e.dimensionKey == null || e.dimensionKey!.isEmpty)
          .toList(growable: false),
      2 => _entries
          .where((e) => e.dimensionKey != null && e.dimensionKey!.isNotEmpty)
          .toList(growable: false),
      _ => _entries,
    };
  }

  Future<void> _addIdea() async {
    final saved = await ReflectionComposer.show(
      context,
      entryType: 'observation',
      prompt: '记下一个随手想法或观察',
      contextData: const {'source': 'ideas'},
    );
    if (!mounted || !saved) return;
    FxNotice.showContent(context, const Text('想法已保存'));
    widget.onChanged();
    await _load();
  }

  Future<void> _turnIntoTask(ReflectionEntry entry) async {
    await TaskDetailSheet.showCreate(
      context,
      lists: widget.lists.isEmpty ? null : widget.lists,
      onChanged: () {
        widget.onChanged();
      },
    );
  }

  String _formatDate(DateTime dt) {
    final local = dt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.month}月${local.day}日 ${two(local.hour)}:${two(local.minute)}';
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
          title: '想法读取失败',
          subtitle: '暂时无法获取已保存的想法，请重试。',
          action: FxButton(label: '重试', onPressed: _load),
        ),
      );
    }

    final visible = _visible;

    return FxRefresh(
      onRefresh: _load,
      child: ListView(
        key: const ValueKey('ideas.stream.list'),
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
                    leading: FxSegmented(
                      labels: const ['全部', '未整理', '已关联'],
                      selectedIndex: _filter,
                      onChanged: (index) => setState(() => _filter = index),
                      backgroundColor: fxSubtleSurface(context),
                      selectedColor: fxSurface(context),
                      borderRadius: SlowlightRadius.md,
                    ),
                    actions: [
                      FxButton(
                        label: '记下想法',
                        icon: LucideIcons.plus,
                        size: FxButtonSize.sm,
                        onPressed: () => unawaited(_addIdea()),
                      ),
                    ],
                  ),
                  if (_failed) ...[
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
                              '刷新失败，当前展示的是上次读取到的想法。',
                              style: SlowlightTypography.secondary(context),
                            ),
                          ),
                          FxButton(
                            label: '重试',
                            size: FxButtonSize.sm,
                            variant: FxButtonVariant.outline,
                            onPressed: _load,
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: SlowlightSpacing.xl),
                  if (visible.isEmpty)
                    FxCard(
                      padding: const EdgeInsets.symmetric(
                        vertical: SlowlightSpacing.page,
                        horizontal: SlowlightSpacing.xxxl,
                      ),
                      color: fxSurface(context),
                      border: Border.all(color: fxBorder(context)),
                      child: FxEmptyState(
                        icon: LucideIcons.lightbulb,
                        title: _entries.isEmpty ? '还没有记下想法' : '这个分组下暂时没有想法',
                        subtitle: '灵光一闪、随手观察或想尝试的念头，都可以先放在这里。',
                        action: FxButton(
                          label: '记下第一条想法',
                          icon: LucideIcons.plus,
                          onPressed: () => unawaited(_addIdea()),
                        ),
                      ),
                    )
                  else
                    for (var i = 0; i < visible.length; i++) ...[
                      if (i > 0) const SizedBox(height: SlowlightSpacing.xl),
                      _ideaCard(context, visible[i]),
                    ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _ideaCard(BuildContext context, ReflectionEntry entry) {
    final theme = Theme.of(context);
    return FxCard(
      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
      color: fxSurface(context),
      border: Border.all(color: fxBorder(context)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            entry.content,
            style: SlowlightTypography.body(context),
          ),
          const SizedBox(height: SlowlightSpacing.xl),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: SlowlightSpacing.md,
                  runSpacing: SlowlightSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      _formatDate(entry.createdAt),
                      style: SlowlightTypography.tabular(
                        SlowlightTypography.caption(context).copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (entry.dimensionKey != null &&
                        entry.dimensionKey!.isNotEmpty)
                      FxChip(
                        label: entry.dimensionKey!,
                        variant: FxChipVariant.secondary,
                        borderRadius: SlowlightRadius.pill,
                      ),
                  ],
                ),
              ),
              FxButton(
                label: '变成任务',
                size: FxButtonSize.sm,
                variant: FxButtonVariant.ghost,
                onPressed: () => unawaited(_turnIntoTask(entry)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
