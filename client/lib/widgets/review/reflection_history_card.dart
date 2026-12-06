import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/dimension.dart';
import '../../models/reflection_entry.dart';
import '../../repositories/reflection_repository.dart';
import '../../ui/fx.dart';
import '../reflection_composer.dart';

class ReflectionHistoryCard extends StatefulWidget {
  const ReflectionHistoryCard({super.key});

  @override
  State<ReflectionHistoryCard> createState() => _ReflectionHistoryCardState();
}

class _ReflectionHistoryCardState extends State<ReflectionHistoryCard> {
  bool _loading = true;
  bool _hasLoaded = false;
  bool _loadFailed = false;
  int _loadVersion = 0;
  List<ReflectionEntry> _items = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final version = ++_loadVersion;
    setState(() { _loading = true; _loadFailed = false; });
    try {
      final items = await ReflectionRepository().recent(limit: 5);
      if (mounted && version == _loadVersion) {
        setState(() {
          _items = items;
          _loading = false;
          _hasLoaded = true;
        });
      }
    } catch (_) {
      if (mounted && version == _loadVersion) {
        setState(() { _loading = false; _loadFailed = true; });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return FxCard(
      color: Theme.of(context).colorScheme.surfaceContainerLowest,
      borderRadius: 16,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                LucideIcons.pencil,
                size: 19,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '我的观察',
                  style: SlowlightTypography.secondary(
                    context,
                  ).copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              FxButton(
                label: '记录',
                size: FxButtonSize.sm,
                variant: FxButtonVariant.secondary,
                onPressed: () async {
                  final saved = await ReflectionComposer.show(
                    context,
                    entryType: 'observation',
                  );
                  if (saved) await _load();
                },
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_loadFailed)
            FxButton(label: '记录读取失败 · 重试', variant: FxButtonVariant.ghost,
                size: FxButtonSize.sm, onPressed: _load),
          if (_loading && !_hasLoaded)
            const FxSkeletonGroup(child: FxSkeletonList(kind: FxSkeletonRowKind.timeline, count: 2))
          else if (_hasLoaded && _items.isEmpty && !_loading && !_loadFailed)
            Text(
              '还没有自己的记录。这里保存的是你的解释，不是系统给你的结论。',
              style: SlowlightTypography.caption(context).copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                height: 1.5,
              ),
            )
          else
            ..._items.map(_buildItem),
        ],
      ),
    );
  }

  Widget _buildItem(ReflectionEntry item) {
    final dimension = DimensionCatalog.byKey(item.dimensionKey);
    final local = item.createdAt.toLocal();
    final time =
        '${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')} '
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            item.content,
            style: SlowlightTypography.caption(context).copyWith(height: 1.5),
          ),
          const SizedBox(height: 3),
          Text(
            '${dimension == null ? '' : '${dimension.icon} ${dimension.name} · '}$time',
            style: SlowlightTypography.caption(
              context,
            ).copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
