import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../services/api_service.dart';
import '../theme/app_theme.dart';
import '../models/read_state.dart';
import '../ui/fx.dart';

String? validateWebhookUrl(String input) {
  final uri = Uri.tryParse(input.trim());
  if (uri == null || !uri.hasAuthority ||
      (uri.scheme != 'https' && uri.scheme != 'http')) {
    return '请输入有效的 HTTP(S) 回调地址';
  }
  return null;
}

Set<String> existingWebhookEvents(List<dynamic> records, String target) {
  final events = <String>{};
  for (final item in records) {
    if (item is Map && item['url']?.toString().trim() == target &&
        item['event'] != null) {
      events.add(item['event'].toString());
    }
  }
  return events;
}

class WebhookEventDef {
  final String key;
  final String label;
  final IconData icon;
  final String description;
  final String exampleUse;
  final String examplePayload;

  const WebhookEventDef({
    required this.key,
    required this.label,
    required this.icon,
    required this.description,
    required this.exampleUse,
    required this.examplePayload,
  });
}

const webhookEvents = [
  WebhookEventDef(
    key: 'task.completed',
    label: '任务完成',
    icon: LucideIcons.check,
    description: '用户标记任务为已完成时触发',
    exampleUse: '完成任务后自动同步到飞书、发 Slack 通知',
    examplePayload:
        '{"event":"task.completed","data":{"id":42,"title":"写周报","list_id":1}}',
  ),
  WebhookEventDef(
    key: 'task.created',
    label: '任务创建',
    icon: LucideIcons.plus,
    description: '用户创建新任务时触发',
    exampleUse: '新任务自动创建 Notion 页面、推送到 Todoist',
    examplePayload:
        '{"event":"task.created","data":{"id":43,"title":"买牛奶","list_id":2}}',
  ),
  WebhookEventDef(
    key: 'task.updated',
    label: '任务更新',
    icon: LucideIcons.pencil,
    description: '用户编辑任务标题、描述、优先级等字段时触发',
    exampleUse: '任务变更时同步到外部系统',
    examplePayload:
        '{"event":"task.updated","data":{"id":42,"title":"写周报(改)","priority":"high"}}',
  ),
  WebhookEventDef(
    key: 'task.deleted',
    label: '任务删除',
    icon: LucideIcons.trash2,
    description: '用户删除任务时触发',
    exampleUse: '删除任务时清理外部系统的对应记录',
    examplePayload: '{"event":"task.deleted","data":{"id":42,"title":"写周报"}}',
  ),
  WebhookEventDef(
    key: 'habit.checked',
    label: '习惯打卡',
    icon: LucideIcons.repeat2,
    description: '用户完成一次习惯打卡时触发',
    exampleUse: '打卡后自动写入 Google Sheets、发朋友圈文案',
    examplePayload:
        '{"event":"habit.checked","data":{"habit_id":5,"name":"早起","streak_count":7}}',
  ),
  WebhookEventDef(
    key: 'session.ended',
    label: '番茄钟结束',
    icon: LucideIcons.timer,
    description: '一次番茄钟专注或休息结束时触发',
    exampleUse: '专注结束自动记录 Toggl、更新日历',
    examplePayload:
        '{"event":"session.ended","data":{"session_type":"work","duration_sec":1500}}',
  ),
];

class WebhookScreen extends StatefulWidget {
  const WebhookScreen({super.key, this.loadWebhooks});

  final Future<List<dynamic>> Function()? loadWebhooks;

  @override
  State<WebhookScreen> createState() => _WebhookScreenState();
}

class _WebhookScreenState extends State<WebhookScreen> {
  final _read = ReadState<List<dynamic>>();
  List<dynamic> get _webhooks => _read.value ?? const [];
  bool get _isLoading => _read.phase == ReadPhase.initialLoading;
  bool get _hasLoaded => _read.confirmed;
  bool get _loadFailed => _read.error != null;
  bool _creating = false;
  final Set<int> _deletingIds = <int>{};
  final Set<int> _testingIds = <int>{};
  final Map<int, String> _testResults = <int, String>{};

  @override
  void initState() {
    super.initState();
    _loadWebhooks();
  }

  Future<void> _loadWebhooks() async {
    if (!mounted) return;
    final version = _read.begin('webhooks');
    setState(() {});
    try {
      final webhooks = await (widget.loadWebhooks ?? ApiService.getWebhooks)();
      if (!mounted || !_read.accepts(version)) return;
      setState(() => _read.complete(version, webhooks));
    } catch (error) {
      if (!mounted || !_read.accepts(version)) return;
      setState(() => _read.fail(version, error));
      if (_hasLoaded) _showMsg('事件回调刷新失败，仍显示上次加载的记录');
    }
  }

  Future<void> _addWebhook() async {
    if (_creating) return;
    final editorKey = GlobalKey<_AddWebhookDialogBodyState>();
    final mobile = Theme.of(context).platform == TargetPlatform.android ||
        Theme.of(context).platform == TargetPlatform.iOS;
    final result = mobile
        ? await FxSheet.show<Map<String, dynamic>>(
            context: context, useRootNavigator: true,
            title: const Text('添加事件回调'),
            showDragHandle: true, dismissible: false,
            onDismissRequested: () async { await editorKey.currentState?._requestClose(); },
            showCloseButton: false,
            builder: (_) => _AddWebhookDialogBody(key: editorKey, mobile: true),
          )
        : await FxDialog.raw<Map<String, dynamic>>(
            context: context, barrierDismissible: false,
            builder: (_) => _AddWebhookDialogBody(key: editorKey),
          );
    if (result == null || !mounted || _creating) return;
    setState(() => _creating = true);
    final url = (result['url'] as String).trim();
    final events = result['events'] as List<String>;
    var created = 0;
    var skipped = 0;
    try {
      // 逐次按「地址 + 事件」核对服务端已确认记录，
      // 不用旧列表推断不存在，防止批量部分成功后再次创建重复回调。
      final existing = await ApiService.getWebhooks();
      final present = existingWebhookEvents(existing, url);
      for (final event in events.toSet()) {
        if (present.contains(event)) {
          skipped++;
          continue;
        }
        try {
          await ApiService.createWebhook(
            url: url, event: event,
            name: result['name'] as String? ?? '',
          );
          created++;
          present.add(event);
        } catch (error) {
          _showMsg(
            '已确认创建 $created 条、跳过重复 $skipped 条。'
            '「$event」创建结果未确认：$error。'
            '请核对最新列表后再添加剩余事件，避免重复回调。',
          );
          await _loadWebhooks();
          return;
        }
      }
      await _loadWebhooks();
      _showMsg('已创建 $created 条，已有 $skipped 条跳过重复创建');
    } catch (error) {
      _showMsg('无法核对已有回调，未继续批量创建：$error');
      await _loadWebhooks();
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _testWebhook(int id) async {
    if (_testingIds.contains(id) || _deletingIds.contains(id)) return;
    setState(() {
      _testingIds.add(id);
      _testResults.remove(id);
    });
    try {
      final result = await ApiService.testWebhook(id);
      final message = result['success'] == true
          ? '测试成功 · 服务端已确认'
          : '测试失败：${result['error'] ?? '原因未知'}';
      if (!mounted) return;
      setState(() => _testResults[id] = message);
      _showMsg(message);
    } catch (error) {
      if (!mounted) return;
      final message = '测试结果未确认：$error';
      setState(() => _testResults[id] = message);
      _showMsg(message);
    } finally {
      if (mounted) setState(() => _testingIds.remove(id));
    }
  }

  Future<void> _deleteWebhook(int id) async {
    if (_deletingIds.contains(id) || _testingIds.contains(id)) return;
    setState(() => _deletingIds.add(id));
    try {
      final ok = await FxDialog.confirm(
        context: context,
        title: '确认删除',
        content: '删除后该事件回调将不再触发',
        confirmText: '删除',
        destructive: true,
      );
      if (ok != true || !mounted) return;
      try {
        await ApiService.deleteWebhook(id);
        if (!mounted) return;
        _testResults.remove(id);
        await _loadWebhooks();
      } catch (_) {
        if (!mounted) return;
        _showMsg('删除结果未确认，请核对最新列表');
        await _loadWebhooks();
      }
    } finally {
      if (mounted) setState(() => _deletingIds.remove(id));
    }
  }

  void _showMsg(String msg) {
    if (!mounted) return;
    FxNotice.showContent(context, Text(msg));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            FxPageHeader(
              title: '事件回调',
              trailing: FxIconButton(
                key: const ValueKey('webhook.events.help'),
                icon: LucideIcons.info,
                tooltip: '事件说明',
                onPressed: _showEventGuide,
              ),
              actionIcon: LucideIcons.plus,
              actionTooltip: '添加事件回调',
              onAction: _creating ? null : _addWebhook,
            ),
            Expanded(
              child: _isLoading
                  ? const FxSkeletonPage(kind: FxSkeletonPageKind.entities)
                  : _loadFailed && (!_hasLoaded || _webhooks.isEmpty)
                  ? FxEmptyState(
                      icon: LucideIcons.triangleAlert,
                      title: _hasLoaded ? '上次无事件回调' : '事件回调加载失败',
                      subtitle: _hasLoaded ? '刷新失败，当前配置待核对。' : '请检查连接后重试。',
                      action: FxButton(
                        label: '重新加载',
                        variant: FxButtonVariant.secondary,
                        onPressed: _loadWebhooks,
                      ),
                    )
                  : _webhooks.isEmpty && _read.loading
                  ? Center(child: Text('正在刷新 · 上次无事件回调',
                      style: SlowlightTypography.caption(context)))
                  : _webhooks.isEmpty
                  ? FxEmptyState(
                      icon: LucideIcons.link2,
                      title: '还没有事件回调',
                      action: FxButton(label: '添加事件回调', icon: LucideIcons.plus,
                        onPressed: _creating ? null : _addWebhook),
                    )
                  : _buildContent(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent() {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
      children: [
        if (_read.loading || _loadFailed) ...[
          FxCard(
            padding: const EdgeInsets.all(SlowlightSpacing.xl),
            child: Row(children: [
              const Icon(LucideIcons.triangleAlert, size: SlowlightIconSize.md),
              const SizedBox(width: SlowlightSpacing.md),
              Expanded(child: Text(_read.loading ? '正在刷新 · 上次回调'
                  : '刷新失败 · 当前显示上次已载入的回调',
                style: SlowlightTypography.caption(context))),
              FxButton(label: '重试', size: FxButtonSize.sm,
                onPressed: _read.loading ? null : _loadWebhooks),
            ]),
          ),
          const SizedBox(height: SlowlightSpacing.xl),
        ],
        Padding(
          padding: const EdgeInsets.only(bottom: SlowlightSpacing.md),
          child: Text('${_webhooks.length} 条事件回调',
            style: SlowlightTypography.secondary(context).copyWith(
              color: theme.colorScheme.onSurfaceVariant)),
        ),
        FxCard(
          padding: EdgeInsets.zero,
          child: Column(children: _webhooks
              .map(_buildWebhookCard).toList(growable: false)),
        ),
      ],
    );
  }

  Widget _buildWebhookCard(dynamic webhook) {
    final eventKey = webhook['event']?.toString() ?? '';
    final def = webhookEvents.firstWhere(
      (event) => event.key == eventKey,
      orElse: () => WebhookEventDef(
        key: eventKey, label: eventKey,
        icon: LucideIcons.link2,
        description: '', exampleUse: '', examplePayload: '',
      ),
    );
    final theme = Theme.of(context);
    final id = webhook['id'] as int;
    final url = webhook['url']?.toString() ?? '';
    final enabled = webhook['is_active'] == true;
    final result = _testResults[id];
    return FxListTile(
      key: ValueKey('webhook.row.$id'),
      density: FxListTileDensity.detailed,
      padding: const EdgeInsets.symmetric(
        horizontal: SlowlightSpacing.xl,
        vertical: SlowlightSpacing.md,
      ),
      showDivider: true,
      leading: Container(
        width: 40, height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: theme.colorScheme.primary.withValues(alpha: .10),
          borderRadius: BorderRadius.circular(SlowlightRadius.md),
        ),
        child: Icon(def.icon, size: SlowlightIconSize.lg,
          color: theme.colorScheme.primary),
      ),
      title: Text(
        webhook['name']?.toString().isNotEmpty == true
            ? webhook['name'].toString() : def.label,
        maxLines: 1, overflow: TextOverflow.ellipsis,
        style: SlowlightTypography.secondary(context).copyWith(
          fontWeight: FontWeight.w600),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${def.label} · ${enabled ? '已启用' : '未启用'}',
            style: SlowlightTypography.caption(context)),
          FxTooltip(
            message: url,
            child: Text(url, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: SlowlightTypography.caption(context)),
          ),
          if (_testingIds.contains(id))
            Text('测试中…', style: SlowlightTypography.caption(context)),
          if (result != null)
            Text(result,
              key: ValueKey('webhook.test-result.$id'),
              style: SlowlightTypography.caption(context).copyWith(
                color: result.startsWith('测试成功')
                    ? AppTheme.success : Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      trailing: FxMenu<int>(
        key: ValueKey('webhook.menu.$id'),
        tooltip: '管理事件回调',
        enabled: !_creating && !_testingIds.contains(id) && !_deletingIds.contains(id),
        onSelected: (action) {
          if (action == 0) {
            _testWebhook(id);
          } else {
            _deleteWebhook(id);
          }
        },
        itemBuilder: (_) => const [
          FxMenuItem<int>(value: 0, child: Text('发送测试')),
          FxMenuItem<int>(value: 1,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(LucideIcons.trash2, size: SlowlightIconSize.sm, color: AppTheme.error),
              const SizedBox(width: SlowlightSpacing.md),
              const Text('删除回调', style: TextStyle(color: AppTheme.error)),
            ])),
        ],
        child: const SizedBox(
          width: 44, height: 44,
          child: Center(child: Icon(LucideIcons.menu, size: 20)),
        ),
      ),
    );
  }

  Future<void> _showEventGuide() async {
    await FxDialog.show<void>(
      context: context,
      title: '事件说明',
      width: 560,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .5,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: webhookEvents.map(_buildEventGuideTile).toList(),
          ),
        ),
      ),
    );
  }

  Widget _buildEventGuideTile(WebhookEventDef def) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Icon(def.icon, size: SlowlightIconSize.md),
              Text(def.label, style: SlowlightTypography.cardTitle(context)),
              FxChip(label: def.key, variant: FxChipVariant.secondary),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '触发：${def.description}',
            style: SlowlightTypography.secondary(
              context,
            ).copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 2),
          Text(
            '用法：${def.exampleUse}',
            style: SlowlightTypography.secondary(
              context,
            ).copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 6),
          FxButton(
            label: '查看示例数据',
            icon: LucideIcons.code2,
            variant: FxButtonVariant.ghost,
            size: FxButtonSize.sm,
            onPressed: () => _showPayloadDialog(def),
          ),
          if (def != webhookEvents.last)
            const FxSeparator.horizontal(height: 24),
        ],
      ),
    );
  }

  Future<void> _showPayloadDialog(WebhookEventDef def) {
    return FxDialog.show<void>(
      context: context,
      title: '${def.label} — 示例数据',
      width: 560,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: SingleChildScrollView(
              child: SelectableText(
                def.examplePayload,
                style: SlowlightTypography.caption(
                  context,
                ).copyWith(fontFamily: 'monospace'),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: FxButton(
              label: '关闭',
              variant: FxButtonVariant.ghost,
              size: FxButtonSize.sm,
              onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
            ),
          ),
        ],
      ),
    );
  }
}

class _AddWebhookDialogBody extends StatefulWidget {
  const _AddWebhookDialogBody({super.key, this.mobile = false});
  final bool mobile;

  @override
  State<_AddWebhookDialogBody> createState() => _AddWebhookDialogBodyState();
}

class _AddWebhookDialogBodyState extends State<_AddWebhookDialogBody> {
  final _urlCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final Set<String> _selectedEvents = {'task.completed'};
  String? _validationError;

  bool get hasUnsavedChanges => _urlCtrl.text.trim().isNotEmpty ||
      _nameCtrl.text.trim().isNotEmpty ||
      _selectedEvents.length != 1 || !_selectedEvents.contains('task.completed');

  @override
  void dispose() {
    _urlCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  bool _closing = false;

  Future<void> _requestClose() async {
    if (_closing || !mounted) return;
    _closing = true;
    try {
      if (hasUnsavedChanges) {
        final discard = await FxDialog.confirm(
          context: context,
          title: '放弃未保存的事件回调？',
          content: '关闭后将丢失当前填写的地址和事件选择。',
          confirmText: '放弃', cancelText: '继续编辑',
          draftDiscard: true, destructive: true, barrierDismissible: false,
        );
        if (discard != true || !mounted) return;
      }
      FxDialog.finish<Map<String, dynamic>>(context);
    } finally { _closing = false; }
  }

  @override
  Widget build(BuildContext context) {
    final body = Column(mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            FxInput(controller: _nameCtrl, label: '名称（可选）',
              placeholder: '例如：任务完成通知'),
            const SizedBox(height: 12),
            FxInput(controller: _urlCtrl, label: '回调地址',
              placeholder: 'https://hooks.example.com/slowlight'),
            if (_validationError != null) ...[
              const SizedBox(height: SlowlightSpacing.xs),
              Text(_validationError!, style: SlowlightTypography.caption(context)
                .copyWith(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 16),
            Text('选择触发事件（可多选）', style: SlowlightTypography.cardTitle(context)),
            const SizedBox(height: 8),
            ...webhookEvents.map(_buildEventCheckbox),
      ]);
    final actions = FxDialogActions(actions: [
      FxButton(label: '取消', variant: FxButtonVariant.outline,
        onPressed: () => FxDialog.requestDismiss(context, onDismissRequested: _requestClose)),
      FxButton(label: '添加 (${_selectedEvents.length})',
        onPressed: _selectedEvents.isEmpty ? null : _submit),
    ]);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) FxDialog.requestDismiss(context, fromBack: true,
          onDismissRequested: _requestClose);
      },
      child: widget.mobile
        ? ConstrainedBox(constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .72),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [Flexible(child: SingleChildScrollView(primary: false, child: body)),
                const SizedBox(height: SlowlightSpacing.md), actions]))
        : FxDialog.surface(context, title: '添加事件回调',
            child: body, footerBuilder: (_) => actions),
    );
  }

  Widget _buildEventCheckbox(WebhookEventDef def) {
    final selected = _selectedEvents.contains(def.key);
    return FxInkWell(
      onTap: () => _setSelected(def.key, !selected),
      borderRadius: BorderRadius.circular(SlowlightRadius.md),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            FxCheckbox(
              value: selected,
              onChanged: (value) => _setSelected(def.key, value),
            ),
            const SizedBox(width: 10),
            Icon(def.icon, size: SlowlightIconSize.md),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    def.label,
                    style: SlowlightTypography.secondary(context),
                  ),
                  Text(
                    def.description,
                    style: SlowlightTypography.caption(context).copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _setSelected(String key, bool selected) {
    setState(() {
      selected ? _selectedEvents.add(key) : _selectedEvents.remove(key);
    });
  }

  void _submit() {
    final url = _urlCtrl.text.trim();
    final invalid = validateWebhookUrl(url);
    if (invalid != null || _selectedEvents.isEmpty) {
      setState(() => _validationError =
          invalid ?? '请至少选择一个触发事件');
      return;
    }
    FxDialog.finish<Map<String, dynamic>>(context, {
      'url': url,
      'events': _selectedEvents.toList(),
      'name': _nameCtrl.text.trim(),
    });
  }
}
