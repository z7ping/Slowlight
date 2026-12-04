part of 'feishu_screen.dart';

extension _FeishuScreenSections on _FeishuScreenState {
  Widget _card({
    Key? key,
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.all(16),
    Color? color,
    Border? border,
  }) {
    return FxCard(
      key: key,
      padding: padding,
      color: color ?? fxSurface(context),
      borderRadius: SlowlightRadius.lg,
      border: border ?? Border.all(color: fxBorder(context)),
      expanded: true,
      child: child,
    );
  }

  Widget _chip(String label, {bool accent = false}) {
    final theme = Theme.of(context);
    return FxChip(
      label: label,
      backgroundColor:
          accent
              ? activePalette.accent.withValues(alpha: .12)
              : fxSubtleSurface(context),
      foregroundColor:
          accent ? activePalette.accent : theme.colorScheme.onSurfaceVariant,
      borderRadius: SlowlightRadius.pill,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
    );
  }

  Widget _buildLoadError() {
    final theme = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                LucideIcons.cloudOff,
                size: 34,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: SlowlightSpacing.md),
              const Text(
                '无法读取飞书配置',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              SizedBox(
                width: double.infinity,
                child: Text(
                  _loadError!,
                  textAlign: TextAlign.start,
                  style: SlowlightTypography.caption(
                    context,
                  ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
              const SizedBox(height: SlowlightSpacing.xl),
              FxButton(
                label: '重新加载',
                icon: LucideIcons.refreshCw,
                variant: FxButtonVariant.outline,
                onPressed: () {
                  setState(() {
                    _isLoading = true;
                    _loadError = null;
                  });
                  _loadConfig();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildContent() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 920;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            SlowlightSpacing.xl,
            SlowlightSpacing.xl,
            SlowlightSpacing.xl,
            SlowlightSpacing.page,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildOverview(),
                  const SizedBox(height: SlowlightSpacing.xl),
                  _card(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const FxSectionHeader(title: '每日 TODO 同步'),
                        Text(
                          _cloud
                              ? '按字段映射同步习惯排期与打卡到已有待办表。'
                              : '每日 TODO 目前仅支持云端执行；本机标准表同步不受影响。',
                          style: SlowlightTypography.caption(context),
                        ),
                        const SizedBox(height: SlowlightSpacing.md),
                        FxButton(
                          label: '进入同步工作区',
                          variant: FxButtonVariant.outline,
                          onPressed: !_cloud || !_isConfigured ||
                                  _hasConfigurationDraft || _busyWithFeishu
                              ? null
                              : () => Navigator.of(context).push<void>(
                                    MaterialPageRoute(
                                      builder: (_) => DailyTodoScreen(
                                        repository: _integration,
                                      ),
                                    ),
                                  ),
                        ),
                        if (_cloud && !_isConfigured)
                          Text('请先保存云端飞书应用凭据。',
                              style: SlowlightTypography.caption(context)),
                      ],
                    ),
                  ),
                  const SizedBox(height: SlowlightSpacing.xl),
                  if (wide)
                    // One shared header row: text wrapping and right actions
                    // cannot push just one column's first card down.
                    Column(
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 5, child: _configurationHeader()),
                            const SizedBox(width: SlowlightSpacing.xxxl),
                            Expanded(flex: 6, child: _operationsHeader()),
                          ],
                        ),
                        const SizedBox(height: SlowlightSpacing.xs),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 5,
                              child: _buildConfigurationColumn(showHeader: false),
                            ),
                            const SizedBox(width: SlowlightSpacing.xxxl),
                            Expanded(
                              flex: 6,
                              child: _buildOperationsColumn(showHeader: false),
                            ),
                          ],
                        ),
                      ],
                    )
                  else if (_tablesReady) ...[
                    _buildOperationsColumn(),
                    const SizedBox(height: SlowlightSpacing.xl),
                    _buildConfigurationColumn(),
                  ] else ...[
                    _buildConfigurationColumn(),
                    const SizedBox(height: SlowlightSpacing.xl),
                    _buildOperationsColumn(),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildOverview() {
    final theme = Theme.of(context);
    return _card(
      padding: const EdgeInsets.all(SlowlightSpacing.md),
      child: LayoutBuilder(
        builder: (context, _) {
          final identity = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer.withValues(
                    alpha: .55,
                  ),
                  borderRadius: BorderRadius.circular(SlowlightRadius.md),
                ),
                child: Icon(
                  LucideIcons.table2,
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(width: SlowlightSpacing.md),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '飞书多维表格',
                      style: SlowlightTypography.cardTitle(
                        context,
                      ).copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _tablesReady ? '表格映射已识别，可同步已支持的数据类型' :
                          _isConfigured ? '凭据已保存，请创建或绑定数据表' : '先填写应用凭据，再创建或绑定表格',
                      style: SlowlightTypography.caption(
                        context,
                      ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          );
          final badges = Wrap(
            spacing: SlowlightSpacing.xs,
            runSpacing: SlowlightSpacing.xs,
            children: [
              _chip(_cloud ? '云端配置' : '本机配置'),
              _chip(_isConfigured ? '凭据已保存' : '未配置', accent: _isConfigured),
              if (_tables.isNotEmpty) _chip('已识别 ${_tables.length} 张表'),
            ],
          );
          // Identity and badges take the same line whenever their measured
          // widths fit; the previous 620dp cutoff stacked them prematurely.
          return OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.start,
            spacing: SlowlightSpacing.xl,
            overflowSpacing: SlowlightSpacing.md,
            children: [identity, badges],
          );
        },
      ),
    );
  }

  Widget _configurationHeader() => const FxSectionHeader(
    title: '连接配置',
    trailing: '密钥保存在当前数据模式对应的安全存储中',
  );

  Widget _buildConfigurationColumn({bool showHeader = true}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showHeader) ...[
          _configurationHeader(),
          const SizedBox(height: SlowlightSpacing.xs),
        ],
        if (_isConfigured && !_editingConfiguration)
          _card(
            key: const ValueKey('feishu.config.primaryCard'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '应用标识：${_savedAppId.isEmpty ? '未提供' : _savedAppId}',
                  style: SlowlightTypography.secondary(context),
                ),
                const SizedBox(height: SlowlightSpacing.xs),
                Text(
                  _savedTableUrl.isEmpty
                      ? '多维表格链接尚未设置'
                      : '已保存多维表格链接',
                  style: SlowlightTypography.caption(context).copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: SlowlightSpacing.md),
                Align(
                  alignment: Alignment.centerRight,
                  child: FxButton(
                    label: '修改配置',
                    variant: FxButtonVariant.outline,
                    onPressed: _busyWithFeishu
                        ? null
                        : () => setState(() => _editingConfiguration = true),
                  ),
                ),
              ],
            ),
          )
        else
          _card(
          key: const ValueKey('feishu.config.primaryCard'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FxInput(
                controller: _appIdController,
                label: '应用标识',
                placeholder: 'cli_xxxxxxxxxxxxxxxx',
                leading: const Icon(LucideIcons.keyRound, size: 18),
              ),
              const SizedBox(height: SlowlightSpacing.md),
              FxInput(
                controller: _appSecretController,
                label: '应用密钥',
                placeholder: _isConfigured ? '重新保存配置时需要填写' : '请输入应用密钥',
                obscureText: !_showSecret,
                leading: const Icon(LucideIcons.lock, size: 18),
                trailing: FxIconButton(
                  tooltip: _showSecret ? '隐藏密钥' : '显示密钥',
                  onPressed: () => setState(() => _showSecret = !_showSecret),
                  icon:
                      _showSecret
                          ? LucideIcons.eyeOff
                          : LucideIcons.eye,
                ),
              ),
              const SizedBox(height: SlowlightSpacing.md),
              FxInput(
                controller: _tableUrlController,
                label: '多维表格链接',
                placeholder: 'https://my.feishu.cn/base/xxxxx',
                leading: const Icon(LucideIcons.link2, size: 18),
              ),
              const SizedBox(height: SlowlightSpacing.xl),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: SlowlightSpacing.xs,
                runSpacing: SlowlightSpacing.xs,
                children: [
                  if (_isConfigured)
                    FxButton(
                      label: '取消修改',
                      variant: FxButtonVariant.outline,
                      onPressed: _busyWithFeishu
                          ? null
                          : () async {
                              if (_hasConfigurationDraft) {
                                final confirmed = await FxDialog.confirm(
                                  context: context,
                                  title: '放弃飞书配置修改？',
                                  content: '未保存的输入将丢失。',
                                  confirmText: '放弃修改',
                                );
                                if (!mounted || confirmed != true) return;
                              }
                              setState(() {
                                _appIdController.text = _savedAppId;
                                _tableUrlController.text = _savedTableUrl;
                                _appSecretController.clear();
                                _showSecret = false;
                                _editingConfiguration = false;
                              });
                            },
                    ),
                  FxButton(
                    label: _isSaving ? '保存中…' : '保存配置',
                    icon: LucideIcons.save,
                    onPressed: _busyWithFeishu ? null : _saveConfig,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: SlowlightSpacing.xl),
        const FxSectionHeader(title: '数据模板', trailing: '首次连接建议从这里开始'),
        const SizedBox(height: SlowlightSpacing.xs),
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    LucideIcons.sparkles,
                    size: 20,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: SlowlightSpacing.xs),
                  Expanded(
                    child: Text(
                      '创建标准的 8 张数据表',
                      style: SlowlightTypography.secondary(
                        context,
                      ).copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: SlowlightSpacing.xs),
              Text(
                '任务、子任务、清单、习惯、习惯记录、专注、休息记录和标签。创建后会自动填入表格链接。',
                style: SlowlightTypography.caption(context).copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: SlowlightSpacing.md),
              Wrap(
                spacing: SlowlightSpacing.xs,
                runSpacing: SlowlightSpacing.xs,
                children: const [
                  FxChip(label: '任务', variant: FxChipVariant.outline),
                  FxChip(label: '子任务', variant: FxChipVariant.outline),
                  FxChip(label: '清单', variant: FxChipVariant.outline),
                  FxChip(label: '习惯', variant: FxChipVariant.outline),
                  FxChip(label: '习惯记录', variant: FxChipVariant.outline),
                  FxChip(label: '专注', variant: FxChipVariant.outline),
                  FxChip(label: '休息记录', variant: FxChipVariant.outline),
                  FxChip(label: '标签', variant: FxChipVariant.outline),
                ],
              ),
              const SizedBox(height: SlowlightSpacing.md),
              Wrap(
                spacing: SlowlightSpacing.xs,
                runSpacing: SlowlightSpacing.xs,
                children: [
                  FxButton(
                    label: _cloud ? '配置已有待办表映射' : (_isConnecting ? '绑定中…' : '绑定现有表格'),
                    icon: LucideIcons.link2,
                    variant: FxButtonVariant.outline,
                    onPressed: !_isConfigured || _busyWithFeishu ? null : _connectExisting,
                  ),
                  FxButton(
                    label: _isCreatingTemplate ? '创建中…' : '创建数据模板',
                    icon: LucideIcons.sparkles,
                    onPressed: !_isConfigured || _busyWithFeishu ? null : _createTemplate,
                  ),
                ],
              ),
              if (!_isConfigured) ...[
                const SizedBox(height: SlowlightSpacing.xs),
                Text(
                  '请先保存应用凭据，才能创建或绑定数据表。',
                  style: SlowlightTypography.caption(context),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: SlowlightSpacing.xl),
        _buildGuide(),
      ],
    );
  }

  Widget _operationsHeader() => FxSectionHeader(
    title: '数据同步',
    trailing: _cloud ? '通过 Slowlight Server' : '从本机 SQLite 单向导出',
    trailingWidget: FxButton(
      label: _isSyncingAll ? '同步中…' : '同步全部',
      icon: LucideIcons.refreshCw,
      size: FxButtonSize.sm,
      onPressed: !_canSyncAll || _busyWithFeishu ? null : _syncAll,
    ),
  );

  Widget _buildOperationsColumn({bool showHeader = true}) {
    final disabled = !_tablesReady;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showHeader) ...[
          _operationsHeader(),
          const SizedBox(height: SlowlightSpacing.xs),
        ],
        _card(
          key: const ValueKey('feishu.sync.primaryCard'),
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              _FeishuActionTile(
                icon: LucideIcons.circleCheck,
                title: '任务与清单',
                subtitle: '同步任务、子任务、清单与习惯数据',
                busy: _isSyncing,
                enabled: _hasTable('任务表') && !_busyWithFeishu,
                onTap: _syncToFeishu,
              ),
              _FeishuActionTile(
                icon: LucideIcons.timer,
                title: '专注记录',
                subtitle: '同步已结束的专注会话与关联任务',
                busy: _isSyncingSessions,
                enabled: _hasTable('番茄钟表') && !_busyWithFeishu,
                onTap: _syncSessionsToFeishu,
              ),
              _FeishuActionTile(
                icon: LucideIcons.sprout,
                title: '休息记录',
                subtitle: '同步工作与休息行为事实',
                busy: _isSyncingReminders,
                enabled: _hasTable('休息提醒表') && !_busyWithFeishu,
                onTap: _syncRemindersToFeishu,
              ),
              _FeishuActionTile(
                icon: LucideIcons.tag,
                title: '标签',
                subtitle: '同步观察标签及关联信息',
                busy: _isSyncingTags,
                enabled: _hasTable('标签表') && !_busyWithFeishu,
                onTap: _syncTagsToFeishu,
                last: !_cloud,
              ),
              if (_cloud)
                _FeishuActionTile(
                  icon: LucideIcons.cloudDownload,
                  title: '从飞书导入',
                  subtitle: '仅云端模式可用；导入前请确认表格内容',
                  busy: _isImporting,
                  enabled: _hasTable('任务表') && !_busyWithFeishu,
                  onTap: _importFromFeishu,
                  last: true,
                ),
            ],
          ),
        ),
        if (!disabled && !_canSyncAll) ...[
          const SizedBox(height: SlowlightSpacing.xs),
          Text('部分数据表尚未识别：仅可同步已准备的分类。',
            style: SlowlightTypography.caption(context)),
        ],
        if (disabled) ...[
          const SizedBox(height: SlowlightSpacing.xs),
          Text('先创建或绑定并识别数据表，才能同步。',
            style: SlowlightTypography.caption(context)),
        ],
        if (!_cloud) ...[
          const SizedBox(height: SlowlightSpacing.xs),
          Text(
            '本机模式当前只支持导出，不支持从飞书导入或双向冲突处理。',
            style: SlowlightTypography.caption(
              context,
            ).copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ],
        if (_cloud) ...[
          const SizedBox(height: SlowlightSpacing.xxxl),
          _buildCalendarSection(),
        ],
      ],
    );
  }

  Widget _buildCalendarSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FxSectionHeader(
          title: '飞书日历',
          trailing: '把有截止日期的任务创建为日历事件',
          trailingWidget: FxButton(
            key: const ValueKey('feishu.calendar.refresh'),
            label: '刷新',
            variant: FxButtonVariant.ghost,
            size: FxButtonSize.sm,
            onPressed: !_isConfigured || _isLoadingCalendars ? null : _loadCalendars,
          ),
        ),
        const SizedBox(height: SlowlightSpacing.xs),
        _card(
          child:
              _isLoadingCalendars
                  ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(SlowlightSpacing.xl),
                      child: FxCircularProgress(),
                    ),
                  )
                  : !_isConfigured
                  ? _calendarEmpty('请先保存飞书应用配置，再读取日历。')
                  : _calendarReadError != null
                  ? _calendarEmpty('读取日历失败：$_calendarReadError。请检查权限后刷新。')
                  : !_calendarLoaded
                  ? _calendarEmpty('尚未读取日历列表，请点击刷新。')
                  : _calendars.isEmpty
                  ? _calendarEmpty('当前没有可用日历，请检查应用权限后刷新。')
                  : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      FxSelect<String>(
                        value: _selectedCalendarId,
                        placeholder: '选择飞书日历',
                        options:
                            _calendars
                                .map(
                                  (item) => FxSelectOption<String>(
                                    value: item['id']?.toString() ?? '',
                                    label:
                                        '${item['name'] ?? '未命名'}${item['is_primary'] == true ? ' · 主日历' : ''}',
                                  ),
                                )
                                .toList(),
                        onChanged:
                            (value) =>
                                setState(() => _selectedCalendarId = value),
                      ),
                      const SizedBox(height: SlowlightSpacing.md),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FxButton(
                          label: _isSyncingCalendar ? '同步中…' : '同步到日历',
                          icon: LucideIcons.calendarCheck,
                          onPressed:
                              _busyWithFeishu ? null : _syncToCalendar,
                        ),
                      ),
                    ],
                  ),
        ),
      ],
    );
  }

  Widget _calendarEmpty(String message) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
      child: Row(
        children: [
          Icon(
            LucideIcons.calendarX,
            size: 20,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: SlowlightSpacing.xs),
          Expanded(
            child: Text(
              message,
              style: SlowlightTypography.caption(
                context,
              ).copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGuide() {
    final theme = Theme.of(context);
    const steps = [
      '在飞书开放平台创建企业自建应用',
      '开通多维表格读写权限，并将应用加入表格协作者',
      '填写应用标识和密钥，创建模板或绑定已有表格',
      '按数据类型同步；首次操作建议先检查目标表格',
    ];
    if (!_guideExpanded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const FxSectionHeader(title: '连接步骤'),
          FxButton(
            label: '查看配置步骤',
            variant: FxButtonVariant.outline,
            onPressed: () => setState(() => _guideExpanded = true),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FxSectionHeader(title: '连接步骤',
          trailingWidget: FxButton(
            label: '收起步骤',
            variant: FxButtonVariant.ghost,
            onPressed: () => setState(() => _guideExpanded = false),
          ),
        ),
        const SizedBox(height: SlowlightSpacing.xs),
        _card(
          color: theme.colorScheme.primaryContainer.withValues(alpha: .22),
          border: Border.all(
            color: theme.colorScheme.primary.withValues(alpha: .12),
          ),
          child: Column(
            children: List.generate(
              steps.length,
              (index) => Padding(
                padding: EdgeInsets.only(
                  bottom: index == steps.length - 1 ? 0 : SlowlightSpacing.md,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 22,
                      height: 22,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary,
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        '${index + 1}',
                        style: SlowlightTypography.caption(context).copyWith(
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.onPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: SlowlightSpacing.xs),
                    Expanded(
                      child: Text(
                        steps[index],
                        style: SlowlightTypography.caption(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _FeishuActionTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final bool busy;
  final bool enabled;
  final VoidCallback onTap;
  final bool last;

  const _FeishuActionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.busy,
    required this.enabled,
    required this.onTap,
    this.last = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Opacity(
      opacity: enabled ? 1 : .55,
      child: FxInkWell(
        onTap: enabled && !busy ? onTap : null,
        child: Container(
          constraints: const BoxConstraints(minHeight: 68),
          padding: const EdgeInsets.symmetric(
            horizontal: SlowlightSpacing.md,
            vertical: SlowlightSpacing.xs,
          ),
          decoration: BoxDecoration(
            border:
                last
                    ? null
                    : Border(bottom: BorderSide(color: fxDivider(context))),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer.withValues(
                    alpha: .42,
                  ),
                  borderRadius: BorderRadius.circular(SlowlightRadius.md),
                ),
                child: Icon(icon, size: 19, color: theme.colorScheme.primary),
              ),
              const SizedBox(width: SlowlightSpacing.md),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: SlowlightTypography.secondary(
                        context,
                      ).copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: SlowlightTypography.caption(
                        context,
                      ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: SlowlightSpacing.xs),
              if (busy)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: FxCircularProgress(strokeWidth: 2),
                )
              else
                Icon(
                  LucideIcons.chevronRight,
                  size: 20,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
