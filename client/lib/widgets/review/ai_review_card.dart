import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../ai/ai_service.dart';
import '../../theme/app_theme.dart';
import '../../ui/fx.dart';

/// Review 的 AI 增强入口。
///
/// 不自动请求模型，只有用户主动点击才会发送当前 facts/patterns；
/// AiService 内部不依赖 Data Mode，因此 Local Data 也可直接使用 Local/Remote AI。
class AiReviewCard extends StatefulWidget {
  final Map<String, dynamic> review;
  final bool periodMode;
  final bool factsConfirmed;
  final Future<void> Function(String)? onSave;

  const AiReviewCard({super.key, required this.review,
    this.periodMode=false,this.factsConfirmed=true,this.onSave});

  @override
  State<AiReviewCard> createState() => _AiReviewCardState();
}

class _AiReviewCardState extends State<AiReviewCard> {
  final _service = AiService();
  bool _enabled = false;
  bool _loadingConfig = true;
  bool _running = false;
  String? _result;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  Future<void> _loadConfig() async {
    try {
      final enabled = await _service.isEnabled();
      if (!mounted) return;
      setState(() {
        _enabled = enabled;
        _loadingConfig = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingConfig = false);
    }
  }

  Future<void> _run() async {
    if(_running||!widget.factsConfirmed)return;
    setState(() {
      _running = true;
      _error = null;
      if(widget.periodMode)_result=null;
    });
    try {
      final result = await _service.reflectOnReview(widget.review,
        includeRecentReflections:!widget.periodMode);
      if(result.trim().isEmpty)throw StateError('empty AI result');
      if (!mounted) return;
      setState(() => _result = result);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'AI 请求未完成，请检查 AI 配置后重试。');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loadingConfig || !_enabled) return const SizedBox.shrink();

    final content=Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.sparkles,
                  size: 18, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.periodMode?'AI 辅助复盘':'AI 解读',
                  style: const TextStyle(
                    fontSize: SlowlightTypography.buttonSize,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              FxButton(
                label: _running ? '解读中…' : (_result == null ? '解读' : '重新解读'),
                size: FxButtonSize.sm,
                variant: FxButtonVariant.secondary,
                onPressed: _running||!widget.factsConfirmed ? null : _run,
              ),
            ],
          ),
          if (_result != null) ...[
            const SizedBox(height: 10),
            Text(_result!, style: const TextStyle(fontSize: SlowlightTypography.buttonSize, height: 1.6)),
            if(widget.periodMode&&widget.onSave!=null)
              Align(alignment:Alignment.centerRight,child:FxButton(
                label:'保存为总结',size:FxButtonSize.sm,variant:FxButtonVariant.outline,
                onPressed:_running||!widget.factsConfirmed?null:()=>widget.onSave!(_result!))),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
              style: TextStyle(
                fontSize: SlowlightTypography.captionSize,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ],
          if(widget.periodMode&&!widget.factsConfirmed)
            Text('本期统计尚未确认，暂不能生成新的复盘。',style:SlowlightTypography.caption(context)),
          if(widget.periodMode)
            Padding(padding:const EdgeInsets.only(bottom:SlowlightSpacing.md),
              child:Text('仅发送本期已确认统计，AI 内容不计作事实。',
                style:SlowlightTypography.caption(context))),
        ],
      );
    if(widget.periodMode)return content;
    return FxCard(color:Theme.of(context).colorScheme.surfaceContainerLowest,
      borderRadius:16,padding:const EdgeInsets.all(14),child:content);
  }
}
