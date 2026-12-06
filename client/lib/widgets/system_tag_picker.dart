import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../services/api_service.dart';
import '../models/observation_tag.dart';
import '../models/tag.dart';
import 'tag_picker.dart';
import 'tag_choice_field.dart';
import '../ui/fx.dart';

/// 系统标签选择器弹窗。
/// 用于番茄钟结束时选择标签。
class SystemTagPicker extends StatefulWidget {
  final int? defaultTagId;
  final String title;

  const SystemTagPicker({super.key, this.defaultTagId, this.title = '选择标签'});

  /// 显示系统标签选择弹窗，返回选中的 tag ID 或 null。
  static Future<int?> show(
    BuildContext context, {
    int? defaultTagId,
    String title = '选择标签',
  }) async {
    return FxSheet.show<int?>(
      context: context,
      isScrollControlled: false,
      showDragHandle: false,
      builder: (_) => SystemTagPicker(defaultTagId: defaultTagId, title: title),
    );
  }

  /// 专注记录的 canonical 多标签选择；返回 null 表示用户未确认。
  static Future<List<int>?> showMultiple(
    BuildContext context, {
    String title = '选择本次专注的标签',
  }) {
    return FxSheet.show<List<int>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      builder: (sheetContext) {
        List<Tag> selected = [];
        return StatefulBuilder(
          builder: (context, setSheetState) => SafeArea(
            child: SingleChildScrollView(
              child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(title, style: SlowlightTypography.cardTitle(context)),
                  const SizedBox(height: 16),
                  TagPicker(
                    selectedTags: selected,
                    onChanged: (tags) => setSheetState(() => selected = tags),
                  ),
                  const SizedBox(height: 16),
                  FxButton(
                    label: '确定',
                    expanded: true,
                    onPressed: () => Navigator.pop(
                      context,
                      selected.map((tag) => tag.id).toList(growable: false),
                    ),
                  ),
                ],
              ),
            ),
            ),
          ),
        );
      },
    );
  }

  @override
  State<SystemTagPicker> createState() => _SystemTagPickerState();
}

class _SystemTagPickerState extends State<SystemTagPicker> {
  List<Map<String, dynamic>> _tags = [];
  bool _loading = true;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _loadTags();
  }

  Future<void> _loadTags() async {
    if (mounted) setState(() { _loading = true; _loadFailed = false; });
    try {
      final tags = await ApiService.getSystemTags();
      if (mounted) {
        setState(() {
          _tags = tags;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() { _loading = false; _loadFailed = true; });
        FxNotice.showContent(
          context,
          const Text('加载标签失败'),
          variant: FxNoticeVariant.destructive,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurfaceVariant.withValues(
                    alpha: 0.3,
                  ),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              widget.title,
              style: SlowlightTypography.cardTitle(
                context,
              ).copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              '为这次专注选择标签（可选）',
              style: SlowlightTypography.secondary(
                context,
              ).copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            if (_loading)
              const FxSkeletonGroup(child: FxSkeleton(width: double.infinity, height: 36))
            else if (_loadFailed)
              FxEmptyState(
                icon: LucideIcons.triangleAlert,
                title: '标签读取失败',
                padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
                action: FxButton(label: '重试', onPressed: _loadTags),
              )
            else if (_tags.isEmpty)
              Text('暂无标签', style: SlowlightTypography.body(context))
            else
              TagChoiceField(
                tags: _tags
                    .map((tag) => ObservationTag.fromJson(tag))
                    .toList(growable: false),
                selectedTagId: widget.defaultTagId,
                onChanged: (id) => Navigator.pop(context, id),
                label: '标签（可选）',
              ),
          ],
        ),
      ),
    );
  }
}
