import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ai/ai_config_store.dart';
import '../ai/ai_models.dart';
import '../models/user.dart';
import '../models/record_draft.dart';
import '../repositories/record_repository.dart';
import '../widgets/record_configuration_dialog.dart';
import '../widgets/local_record_import_dialog.dart';
import '../widgets/sync_status_badge.dart';
import '../main.dart' show AuthGate, authStateNotifier;
import '../services/auth_service.dart';
import '../services/app_error_logger.dart';
import '../services/cloud_sync_coordinator.dart';
import '../services/data_mode_manager.dart';
import '../services/github_sign_in.dart';
import '../services/reminder_service.dart';
import '../services/sync_service.dart';
import '../services/theme_settings.dart';
import '../theme/app_theme.dart';
import '../ui/fx.dart';
import '../ui/sync_status_text.dart';
import 'ai_settings_screen.dart';
import 'account_profile_editor.dart';
import 'access_token_settings.dart';
import 'about_screen.dart';
import 'diagnostics_screen.dart';
import 'conflict_screen.dart';
import 'feishu_screen.dart';
import 'caldav_screen.dart';
import 'webhook_screen.dart';
import 'login_screen.dart';
import 'migration_history_dialog.dart';
import 'migration_preview_dialog.dart';
import 'reminder_screen.dart';

/// GitHub OAuth 创建用户时服务端采用内部邮箱占位符，并非用户邮箱。
Widget githubBrandMark(BuildContext context, {double size = 44}) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  final background = dark ? Colors.white : SlowlightSemanticColor.github;
  final foreground = dark ? SlowlightSemanticColor.github : Colors.white;
  return Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: background,
    ),
    child: Text(
      'GH',
      style: TextStyle(
        color: foreground,
        fontSize: size * .30,
        fontWeight: FontWeight.w700,
        letterSpacing: -.4,
      ),
    ),
  );
}

String accountEmailLabel(String email) {
  if (email.trim().isEmpty ||
      email.toLowerCase().endsWith('@oauth.slowlight.invalid')) {
    return '未设置联系邮箱';
  }
  return email.trim();
}

class SettingsScreen extends StatefulWidget {
  final String initialSection;
  final VoidCallback? onRecordsChanged;
  // Explicit seams for validating the existing Settings data sources without
  // replacing the production AI store or cloud conflict repository.
  final Future<AiConfig> Function()? aiConfigLoader;
  final Future<List<Map<String, dynamic>>> Function()? conflictLoader;
  // Production uses AuthService.logout; injected only for failure-path tests.
  final Future<void> Function()? logoutAction;

  const SettingsScreen({
    super.key,
    this.initialSection = 'account',
    this.onRecordsChanged,
    this.aiConfigLoader,
    this.conflictLoader,
    this.logoutAction,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _aiStore = AiConfigStore();
  final _reminder = ReminderService();

  bool _loadingAi = true;
  String? _aiLoadError;
  bool _syncing = false;
  bool _savingReminder = false;
  bool _switchingMode = false;
  bool _confirmingModeSwitch = false;
  bool _linkingGitHub = false;
  bool _cancelingGitHub = false;
  int _githubBindAttempt = 0;
  bool _githubDeviceEnabled = false;
  String? _githubDeviceCode;
  Uri? _githubDeviceUri;
  String _githubLinkingStatus = "正在等待 GitHub 授权…";
  bool _loadingAccount = true;
  bool _checkingGitHub = true;
  bool _loggingOut = false;
  int _accountLoadVersion = 0;
  int _aiLoadVersion = 0;
  int _conflictLoadVersion = 0;
  bool _checkingConflicts = false;
  User? _accountUser;
  bool? _githubLinked;
  bool? _passwordLoginReady;
  String _loginUsername = '';
  String? _lastLoginMethod;
  late String _open;
  late bool _mobileDetail;
  bool _openedAsDeepLink = false;
  // The active section alone is insufficient on narrow Windows: Back may
  // leave _open == 'rest' while the category overview is visible instead.
  bool _restPanelVisible = false;
  AiConfig _ai = const AiConfig();
  bool _hasKey = false;
  bool _aiNoActive = false;
  bool _aiKeyChecked = false;
  int _conflictCount = 0;
  // 首次查询完成前不能把未知冲突状态宣称为正常。
  bool _conflictCheckFailed = true;
  SyncStatusEnum? _observedSyncStatus;

  // 通知提醒偏好（方案 A · 常规偏好）
  bool _notifyTaskDue = true;
  bool _notifyHabitDue = true;
  bool _notifyEveningPrompt = true;
  bool _notifyQuietHours = true;

  bool get _reminderSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.macOS);

  @override
  void initState() {
    super.initState();
    final openAiDirectly = widget.initialSection == 'ai';
    _open = openAiDirectly ? 'account' : widget.initialSection;
    _openedAsDeepLink = !openAiDirectly &&
        widget.initialSection != 'account' &&
        widget.initialSection != 'appearance';
    _mobileDetail = _openedAsDeepLink;
    unawaited(_loadNotificationPrefs());
    if (openAiDirectly) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openAiSettings();
      });
    }
    _reminder.addListener(_reminderChanged);
    authStateNotifier.addListener(_authenticationChanged);
    DataModeManager().addListener(_authenticationChanged);
    SyncService().addListener(_syncStatusChanged);
    CloudSyncCoordinator().standalonePendingCount.addListener(_standaloneSyncChanged);
    CloudSyncCoordinator().standalonePendingUnknown.addListener(_standaloneSyncChanged);
    CloudSyncCoordinator().isSyncing.addListener(_syncStatusChanged);
    CloudSyncCoordinator().lastIntentRun.addListener(_standaloneSyncChanged);
    if (_reminderSupported && !_reminder.isLoaded) _reminder.loadAll();
    _load();
    _loadAccount();
    // S13 must read the actual conflict state on entry. An unchecked count is
    // unknown, not a confirmed "no conflicts" badge.
    _loadConflictCount();
    GitHubSignIn.deviceFlowAvailable().then((enabled) {
      if (mounted) setState(() => _githubDeviceEnabled = enabled);
    });
    // Opening the account page must not read or mutate OAuth pending
    // storage. On affected Android devices that lookup immediately precedes
    // the loss of both access and refresh credentials. A user can start a
    // new GitHub binding explicitly from the account panel instead.
    // Normal login's pending-authorization resume path is unchanged.
  }

  @override
  void dispose() {
    _reminder.removeListener(_reminderChanged);
    authStateNotifier.removeListener(_authenticationChanged);
    DataModeManager().removeListener(_authenticationChanged);
    SyncService().removeListener(_syncStatusChanged);
    CloudSyncCoordinator().standalonePendingCount.removeListener(_standaloneSyncChanged);
    CloudSyncCoordinator().standalonePendingUnknown.removeListener(_standaloneSyncChanged);
    CloudSyncCoordinator().isSyncing.removeListener(_syncStatusChanged);
    CloudSyncCoordinator().lastIntentRun.removeListener(_standaloneSyncChanged);
    super.dispose();
  }

  void _authenticationChanged() {
    if (!mounted) return;
    _loadAccount();
    _loadConflictCount();
    setState(() {});
  }

  void _standaloneSyncChanged() {
    // 独立意图的计数或读取失败不会变更普通队列的 SyncService.status。
    if (mounted) setState(() {});
  }

  void _reminderChanged() {
    // ReminderService ticks every second. Rebuilding the entire Settings
    // workspace on Appearance/Account/Sync is expensive and can jank edits.
    // Only the visible Rest panel needs live countdown/state notifications.
    if (mounted && _restPanelVisible &&
        (ModalRoute.of(context)?.isCurrent ?? true)) {
      setState(() {});
    }
  }

  void _syncStatusChanged() {
    final status = CloudSyncCoordinator().status;
    if (status == _observedSyncStatus) return;
    _observedSyncStatus = status;
    if (status != SyncStatusEnum.syncing) _loadConflictCount();
  }

  Future<void> _load() async {
    final version = ++_aiLoadVersion;
    setState(() {
      _loadingAi = true;
      _aiKeyChecked = false;
      _aiLoadError = null;
    });
    try {
      final snapshot = widget.aiConfigLoader == null
          ? await _aiStore.loadActiveRequest(includeDisabledKey: true)
          : null;
      final ai = snapshot?.config ?? await widget.aiConfigLoader!();
      if (!mounted || version != _aiLoadVersion) return;
      setState(() {
        _ai = ai;
        _hasKey = snapshot?.apiKey.isNotEmpty == true;
        _aiNoActive = snapshot != null && !snapshot.hasActive;
        _aiKeyChecked = widget.aiConfigLoader == null;
        _loadingAi = false;
      });
    } catch (_) {
      if (!mounted || version != _aiLoadVersion) return;
      setState(() {
        _loadingAi = false;
        _aiKeyChecked = false;
        _aiLoadError = '读取 AI 配置失败';
      });
    }
  }

  Future<void> _openAiSettings() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const AiSettingsScreen()),
    );
    if (mounted) await _load();
  }

  Future<void> _loadAccount() async {
    final version = ++_accountLoadVersion;
    if (version == 1) {
      unawaited(AppErrorLogger.instance.write(
        source: 'AuthNavigation',
        error: 'account.page_loaded',
      ));
    }
    if (mounted) {
      setState(() {
        _loadingAccount = true;
        _checkingGitHub = true;
        _accountUser = null;
        _githubLinked = null;
        _passwordLoginReady = null;
        _loginUsername = '';
        _lastLoginMethod = null;
      });
    }
    if (DataModeManager().isLocal) {
      if (mounted && version == _accountLoadVersion) {
        setState(() {
          _loadingAccount = false;
          _checkingGitHub = false;
        });
      }
      return;
    }
    bool current() =>
        mounted && version == _accountLoadVersion && DataModeManager().isCloud;

    // 本机身份先显示；网络故障不应让已有身份突然变成“未登录”。
    try {
      final cached = await AuthService.getUser();
      final method = await AuthService.getLastLoginMethod();
      if (!current()) return;
      unawaited(AppErrorLogger.instance.write(
        source: 'AuthNavigation',
        error: cached == null
            ? 'account.cache status=missing'
            : 'account.cache status=present',
      ));
      setState(() {
        _accountUser = cached;
        _lastLoginMethod = method;
        _loadingAccount = false;
      });
    } catch (_) {
      if (!current()) return;
      setState(() => _loadingAccount = false);
    }

    // Cached identity is already visible. These three remote facts are
    // independent: a slow profile API must not block password/GitHub status.
    Future<void> refreshProfile() async {
      try {
        final remote = await AuthService.refreshCloudUser();
        if (!current()) return;
        setState(() => _accountUser = remote);
      } catch (_) {
        // Keep the confirmed local cache; don't claim cloud refresh.
      }
    }

    Future<void> readPasswordStatus() async {
      try {
        final status = await AuthService.passwordStatus();
        if (!current()) return;
        if (status['password_login_enabled'] is! bool) {
          throw const FormatException('密码登录状态无效');
        }
        setState(() {
          _passwordLoginReady = status['password_login_enabled'] as bool;
          _loginUsername = status['login_username'] as String? ?? '';
        });
      } catch (_) {
        // Unknown is not the same as password not configured.
      }
    }

    Future<void> readGitHubBinding() async {
      try {
        final linked = await AuthService.isGitHubLinked();
        if (!current()) return;
        setState(() => _githubLinked = linked);
      } catch (_) {
        // Unknown is not the same as unbound.
      } finally {
        if (current()) setState(() => _checkingGitHub = false);
      }
    }

    await Future.wait<void>([
      refreshProfile(),
      readPasswordStatus(),
      readGitHubBinding(),
    ]);
  }

  String _accountSummary() {
    if (DataModeManager().isLocal) return '本地使用';
    if (_loadingAccount) return '正在读取账号…';
    final user = _accountUser;
    if (user == null) return '云端账号 · 信息待确认';
    if (_githubLinked == true) {
      final name = user.nickname.trim().isNotEmpty ? user.nickname : user.username;
      return '$name · GitHub 已绑定';
    }
    final name = user.nickname.trim().isNotEmpty ? user.nickname : user.username;
    return '$name · 云端';
  }

  /// Android account settings reuse the existing Fx cards/rows and account
  /// operations. Windows keeps the established two-column settings layout.
  Widget _mobileAccountPanel() {
    final theme = Theme.of(context);
    final subtle = theme.colorScheme.onSurfaceVariant;
    final local = DataModeManager().isLocal;
    final largeText = MediaQuery.textScalerOf(context).scale(1) >= 1.3;
    final user = _accountUser;
    final name = local
        ? '本地使用'
        : user == null
            ? (_loadingAccount ? '正在读取账号…' : '账号信息待确认')
            : user.nickname.trim().isNotEmpty
                ? user.nickname.trim()
                : user.username;
    final passwordState = _passwordLoginReady == null
        ? '未确认'
        : _passwordLoginReady! ? '已设置' : '未设置';
    final githubState = _checkingGitHub
        ? '检查中'
        : _githubLinked == null
            ? '未确认'
            : _githubLinked! ? '已绑定' : '未绑定';

    // The approved Android prototype places the section caption OUTSIDE its
    // bordered panel. Keep its row surface compact and reuse FxCard/FxListTile.
    Widget group(String title, Widget content) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: SlowlightSpacing.md),
          child: Text(
            title,
            style: SlowlightTypography.secondary(context).copyWith(
              color: subtle,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        FxCard(
          expanded: true,
          padding: const EdgeInsets.symmetric(
            horizontal: SlowlightSpacing.xl,
            vertical: SlowlightSpacing.xs,
          ),
          child: content,
        ),
      ],
    );

    Widget rowIcon(IconData icon, {bool destructive = false}) =>
        CircleAvatar(
          radius: 18,
          backgroundColor: destructive
              ? theme.colorScheme.errorContainer.withValues(alpha: .40)
              : theme.colorScheme.surfaceContainerHighest,
          child: Icon(
            icon,
            size: 20,
            color: destructive ? theme.colorScheme.error : subtle,
          ),
        );

    Widget arrow() => Icon(LucideIcons.chevronRight, size: 18, color: subtle);
    Widget stateTrailing(String value) => largeText ? arrow() : Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(value, style: SlowlightTypography.caption(context)
            .copyWith(color: subtle)),
        const SizedBox(width: 4),
        arrow(),
      ],
    );

    final identity = FxCard(
      key: const ValueKey('settings.account.personal'),
      expanded: true,
      padding: const EdgeInsets.all(8),
      child: FxListTile(
        density: FxListTileDensity.detailed,
        leading: CircleAvatar(
          radius: 22,
          backgroundColor: theme.colorScheme.surfaceContainerHighest,
          child: Icon(LucideIcons.userRound, color: subtle, size: 22),
        ),
        title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: SlowlightTypography.cardTitle(context)),
        subtitle: local
            ? '无需账号'
            : accountEmailLabel(user?.email ?? ''),
        trailing: !local && user != null ? arrow() : null,
        onTap: local || _loadingAccount
            ? null
            : user == null
                ? _loadAccount
                : () async {
                    final changed = await editCloudNickname(context, user);
                    if (changed && mounted) await _loadAccount();
                  },
      ),
    );

    final data = group('数据与同步', FxListTile(
      key: const ValueKey('settings.account.open_data'),
      density: FxListTileDensity.compact,
      leading: rowIcon(local ? LucideIcons.hardDrive : LucideIcons.cloud),
      title: '数据模式',
      subtitle: largeText ? (local ? '本地' : '云端') : null,
      trailing: stateTrailing(local ? '本地' : '云端'),
      onTap: () => _openSection('data'),
    ));

    final signIn = group('登录与安全', local
        ? FxListTile(
            key: const ValueKey('settings.account.login_cloud'),
            density: FxListTileDensity.compact,
            leading: rowIcon(LucideIcons.cloud),
            title: '登录云端账号',
            subtitle: '登录不会自动迁移本地记录',
            trailing: arrow(),
            onTap: _switchingMode ? null : () => _setDataMode(1),
          )
        : Column(
            children: [
              FxListTile(
                key: const ValueKey('settings.account.github.mobile'),
                density: FxListTileDensity.compact,
                leading: githubBrandMark(context, size: 36),
                title: 'GitHub',
                subtitle: largeText ? (_linkingGitHub ? '授权中' : githubState) : null,
                trailing: stateTrailing(_linkingGitHub ? '授权中' : githubState),
                onTap: _cancelingGitHub ? null : _showMobileGitHubSheet,
              ),
              FxSeparator.horizontal(
                height: 1,
                margin: EdgeInsets.zero,
                color: fxDivider(context),
              ),
              FxListTile(
                key: const ValueKey('settings.account.password.mobile'),
                density: FxListTileDensity.compact,
                leading: rowIcon(LucideIcons.shieldCheck),
                title: '账号密码',
                // Standard density: title and status share the same
                // baseline as GitHub; the username belongs in the editor.
                // Large text: move status below the title before hiding it
                // from the trailing area to avoid overflow.
                subtitle: largeText ? passwordState : null,
                trailing: stateTrailing(passwordState),
                onTap: _linkingGitHub ? null : _openMobilePasswordEditor,
              ),
              FxSeparator.horizontal(height: 1, margin: EdgeInsets.zero, color: fxDivider(context)),
              FxListTile(
                key: const ValueKey('settings.account.authorize_cli.mobile'),
                density: FxListTileDensity.compact,
                leading: rowIcon(LucideIcons.terminal),
                title: '授权命令行', trailing: arrow(),
                onTap: user == null || _linkingGitHub ? null : () async {
                  final approved = await authorizeCliLogin(context, user);
                  if (approved && mounted) _message('已授权，请返回终端');
                },
              ),
              FxSeparator.horizontal(height: 1, margin: EdgeInsets.zero, color: fxDivider(context)),
              FxListTile(
                key: const ValueKey('settings.account.access_tokens'),
                density: FxListTileDensity.compact,
                leading: rowIcon(LucideIcons.keyRound),
                title: '访问令牌', trailing: arrow(),
                onTap: user == null || _linkingGitHub ? null : () => showAccessTokens(context, user.id),
              ),
            ],
          ));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        identity,
        const SizedBox(height: 12),
        signIn,
        const SizedBox(height: 12),
        data,
        if (!local) ...[
          const SizedBox(height: 12),
          FxCard(
            expanded: true,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: FxListTile(
              key: const ValueKey('settings.account.logout.mobile'),
              density: FxListTileDensity.compact,
              leading: rowIcon(LucideIcons.logOut, destructive: true),
              title: Text(_loggingOut ? '退出中…' : '退出登录',
                style: SlowlightTypography.body(context)
                    .copyWith(color: theme.colorScheme.error)),
              trailing: arrow(),
              onTap: _loggingOut || _linkingGitHub ? null : _logoutAccount,
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _openMobilePasswordEditor() async {
    if (_passwordLoginReady == null) {
      await _loadAccount();
      return;
    }
    if (_passwordLoginReady == false && _githubLinked != true) {
      // First password setup requires an explicitly confirmed GitHub link.
      await _showMobileGitHubSheet();
      return;
    }
    final changed = await manageAccountPassword(
      context,
      alreadySet: _passwordLoginReady!,
      username: _loginUsername,
    );
    if (changed && mounted) await _loadAccount();
  }

  Future<void> _showMobileGitHubSheet() async {
    if (DataModeManager().isLocal) return;
    final status = _checkingGitHub
        ? '正在核对云端绑定状态'
        : _githubLinked == true
            ? '已绑定当前云端账号'
            : _githubLinked == false
                ? '未绑定'
                : '状态未确认，请重新检查';
    final result = await FxSheet.show<String>(
      context: context,
      showDragHandle: true,
      showCloseButton: false,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('GitHub 账号',
              style: SlowlightTypography.cardTitle(sheetContext)),
            const SizedBox(height: 14),
            Text(status, style: SlowlightTypography.body(sheetContext)),
            const SizedBox(height: 8),
            Text(
              _linkingGitHub ? _githubLinkingStatus :
                  '绑定只影响当前云端账号的登录方式，不会迁移本地记录。',
              style: SlowlightTypography.caption(sheetContext),
            ),
            if (_linkingGitHub &&
                _githubDeviceCode != null &&
                _githubDeviceUri != null) ...[
              const SizedBox(height: 12),
              SelectableText(_githubDeviceCode!),
              const SizedBox(height: 8),
              FxButton(
                label: '复制验证码',
                variant: FxButtonVariant.outline,
                expanded: true,
                onPressed: () => Navigator.of(sheetContext).pop('copy'),
              ),
              const SizedBox(height: 8),
              FxButton(
                label: '打开 GitHub 验证页',
                variant: FxButtonVariant.outline,
                expanded: true,
                onPressed: () => Navigator.of(sheetContext).pop('open'),
              ),
            ],
            const SizedBox(height: 16),
            if (_linkingGitHub) ...[
              FxButton(
                label: '检查授权结果',
                expanded: true,
                variant: FxButtonVariant.outline,
                onPressed: () => Navigator.of(sheetContext).pop('poll'),
              ),
              const SizedBox(height: 8),
              FxButton(
                label: '取消等待',
                variant: FxButtonVariant.ghost,
                expanded: true,
                onPressed: () => Navigator.of(sheetContext).pop('cancel'),
              ),
            ] else if (!_checkingGitHub && _githubLinked == false) ...[
              FxButton(
                label: '绑定 GitHub',
                expanded: true,
                onPressed: () => Navigator.of(sheetContext).pop('bind'),
              ),
              if (_githubDeviceEnabled) ...[
                const SizedBox(height: 8),
                FxButton(
                  label: '使用验证码绑定（备用）',
                  variant: FxButtonVariant.outline,
                  expanded: true,
                  onPressed: () => Navigator.of(sheetContext).pop('device'),
                ),
              ],
            ] else ...[
              FxButton(
                label: '重新检查绑定状态',
                expanded: true,
                variant: FxButtonVariant.outline,
                onPressed: () => Navigator.of(sheetContext).pop('refresh'),
              ),
            ],
          ],
        ),
      ),
    );
    if (!mounted || result == null) return;
    switch (result) {
      case 'bind':
        await _bindGitHub();
        break;
      case 'device':
        await _bindGitHub(useDeviceCode: true);
        break;
      case 'refresh':
        await _loadAccount();
        break;
      case 'copy':
        final code = _githubDeviceCode;
        if (code != null) {
          await Clipboard.setData(ClipboardData(text: code));
          if (mounted) _message('验证码已复制');
        }
        break;
      case 'open':
        final uri = _githubDeviceUri;
        if (uri != null &&
            !await launchUrl(uri, mode: LaunchMode.externalApplication) &&
            mounted) {
          _message('请手动打开 github.com/login/device');
        }
        break;
      case 'poll':
        if (!GitHubSignIn.checkAuthorizationNow()) {
          _message('授权会话正在初始化，请稍后重试');
        }
        break;
      case 'cancel':
        ++_githubBindAttempt;
        setState(() {
          _linkingGitHub = false;
          _cancelingGitHub = true;
        });
        try {
          await GitHubSignIn.cancelPendingAuthorization();
        } catch (error) {
          if (mounted) {
            setState(() => _githubLinked = null);
            FxNotice.errorWithDetails(
              context,
              '取消授权结果未确认，请重新检查账号绑定状态',
              error.toString(),
            );
          }
        } finally {
          if (mounted) setState(() => _cancelingGitHub = false);
        }
        break;
    }
  }

  Widget _accountPanel() {
    final theme = Theme.of(context);
    final subtle = theme.colorScheme.onSurfaceVariant;
    final bodyStyle = SlowlightTypography.secondary(context);
    final captionStyle = SlowlightTypography.caption(context);
    final local = DataModeManager().isLocal;
    final user = _accountUser;
    final platform = theme.platform;
    if (platform == TargetPlatform.android || platform == TargetPlatform.iOS) {
      return _mobileAccountPanel();
    }

    Widget sectionCard({
      Key? key,
      required String title,
      String? subtitle,
      required Widget child,
      Color? color,
      Border? border,
    }) => FxCard(
      key: key,
      expanded: true,
      color: color,
      border: border,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: SlowlightTypography.cardTitle(context)),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(subtitle, style: captionStyle.copyWith(color: subtle)),
          ],
          const SizedBox(height: 16),
          child,
        ],
      ),
    );

    Widget statusChip(String label, {
      bool accent = false,
      bool warning = false,
    }) {
      if (!warning) return _statusChip(label, accent: accent);
      return FxChip(
        label: label,
        backgroundColor: theme.colorScheme.tertiaryContainer.withValues(alpha: .55),
        foregroundColor: theme.colorScheme.onTertiaryContainer,
        borderRadius: 999,
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      );
    }

    Widget responsiveRow({
      required Widget leading,
      required Widget content,
      Widget? trailing,
    }) {
      // Give the actual content its remaining width. The old 520dp /
      // font-scale switch moved short buttons onto a separate row even
      // when the text could wrap harmlessly within the left column.
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          leading,
          const SizedBox(width: 14),
          Expanded(child: content),
          if (trailing != null) ...[
            const SizedBox(width: 16),
            if (trailing is FxButton)
              trailing
            else
              Flexible(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: trailing,
                ),
              ),
          ],
        ],
      );
    }

    Widget dataModeCard() => sectionCard(
      title: '数据模式',
      child: responsiveRow(
        leading: CircleAvatar(
          radius: 24,
          backgroundColor: theme.colorScheme.surfaceContainerHighest,
          child: Icon(
            local ? LucideIcons.hardDrive : LucideIcons.cloud,
            color: local ? subtle : theme.colorScheme.primary,
            size: 22,
          ),
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  local ? '本地数据' : '云端数据',
                  style: SlowlightTypography.body(context)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
                statusChip('当前使用', accent: true),
              ],
            ),
          ],
        ),
        trailing: FxButton(
          key: const ValueKey('settings.account.open_data'),
          label: '前往数据管理',
          icon: LucideIcons.chevronRight,
          size: FxButtonSize.sm,
          variant: FxButtonVariant.outline,
          onPressed: () => _openSection('data'),
        ),
      ),
    );

    if (local) {
      return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            sectionCard(
              key: const ValueKey('settings.account.personal'),
              title: '个人信息',
              child: responsiveRow(
                leading: CircleAvatar(
                  radius: 24,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  child: Icon(LucideIcons.userRound, color: subtle, size: 22),
                ),
                content: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('本地使用',
                            style: SlowlightTypography.cardTitle(context)),
                        statusChip('本机'),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text('无需账号',
                        style: captionStyle.copyWith(color: subtle)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            sectionCard(
              title: '登录方式',
              subtitle: '登录云端账号后，可关联 GitHub 作为登录方式',
              child: responsiveRow(
                leading: githubBrandMark(context),
                content: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('GitHub',
                        style: SlowlightTypography.body(context)
                            .copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 3),
                    Text(
                      '当前没有云端身份，不能直接绑定。登录后再决定是否迁移本地记录。',
                      style: captionStyle.copyWith(color: subtle),
                    ),
                  ],
                ),
                trailing: FxButton(
                  key: const ValueKey('settings.account.login_cloud'),
                  label: _switchingMode ? '切换中…' : '登录云端账号',
                  icon: LucideIcons.cloud,
                  size: FxButtonSize.sm,
                  variant: FxButtonVariant.outline,
                  onPressed: _switchingMode ? null : () => _setDataMode(1),
                ),
              ),
            ),
            const SizedBox(height: 14),
            dataModeCard(),
          ],
        );
    }

    final displayName = user == null
        ? (_loadingAccount ? '正在读取账号…' : '账号信息待确认')
        : user.nickname.trim().isNotEmpty
            ? user.nickname.trim()
            : user.username;
    final email = accountEmailLabel(user?.email ?? '');
    final githubStatus = _checkingGitHub
        ? '检查中'
        : _githubLinked == true
            ? '已绑定'
            : _githubLinked == false
                ? '未绑定'
                : '状态未确认';

    Widget githubMessage() {
      if (_checkingGitHub) {
        return Text(
          '正在向云端核对 GitHub 绑定状态…',
          style: captionStyle.copyWith(color: subtle),
        );
      }
      if (_githubLinked == true) {
        return Text(
          '此 GitHub 身份已关联当前 SlowLight 云端账号。',
          style: captionStyle.copyWith(color: subtle),
        );
      }
      if (_githubLinked == false) {
        return Text(
          '绑定后可以使用 GitHub 登录当前云端账号；不会自动迁移本地记录。',
          style: captionStyle.copyWith(color: subtle),
        );
      }
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: theme.colorScheme.tertiaryContainer.withValues(alpha: .32),
          borderRadius: BorderRadius.circular(SlowlightRadius.md),
          border: Border.all(
            color: theme.colorScheme.tertiary.withValues(alpha: .22),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              LucideIcons.info,
              size: 16,
              color: theme.colorScheme.onTertiaryContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '暂时无法确认绑定状态，可能是网络或服务异常。为避免重复关联，请先重新检查。',
                style: captionStyle.copyWith(
                  color: theme.colorScheme.onTertiaryContainer,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          sectionCard(
            title: '个人信息',
            child: responsiveRow(
              leading: CircleAvatar(
                radius: 25,
                backgroundColor: theme.colorScheme.primary.withValues(alpha: .10),
                child: Icon(
                  LucideIcons.userRound,
                  color: theme.colorScheme.primary,
                  size: 24,
                ),
              ),
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        displayName,
                        style: SlowlightTypography.cardTitle(context),
                      ),
                      statusChip('云端账号', accent: true),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    email,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: bodyStyle.copyWith(color: subtle),
                  ),
                  if (_lastLoginMethod == 'github') ...[
                    const SizedBox(height: 4),
                    Text(
                      '最近通过 GitHub 登录 · 绑定状态以云端查询为准',
                      style: captionStyle.copyWith(color: subtle),
                    ),
                  ],
                ],
              ),
              trailing: _loadingAccount
                  ? const FxSkeletonGroup(child: FxSkeleton(width: 48, height: 12))
                  : user == null
                      ? FxButton(
                          label: '重新读取',
                          icon: LucideIcons.refreshCw,
                          size: FxButtonSize.sm,
                          variant: FxButtonVariant.outline,
                          onPressed: _loadAccount,
                        )
                      : FxButton(
                          key: const ValueKey('settings.account.edit_profile'),
                          label: '修改昵称',
                          icon: LucideIcons.pencil,
                          size: FxButtonSize.sm,
                          variant: FxButtonVariant.outline,
                          onPressed: () async {
                            final changed = await editCloudNickname(context, user);
                            if (changed && mounted) {
                              // Editing a nickname is not a login/logout.
                              // Refresh only this view; the sidebar rereads
                              // the cached name when the page is closed.
                              await _loadAccount();
                            }
                          },
                        ),
            ),
          ),
          const SizedBox(height: 14),
          sectionCard(
            title: '登录方式',
            subtitle: '使用第三方身份登录当前 SlowLight 云端账号',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                responsiveRow(
                  leading: githubBrandMark(context),
                  content: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            'GitHub',
                            style: SlowlightTypography.body(context)
                                .copyWith(fontWeight: FontWeight.w600),
                          ),
                          statusChip(
                            githubStatus,
                            accent: _githubLinked == true,
                            warning: !_checkingGitHub && _githubLinked == null,
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '用于登录同一个云端账号',
                        style: captionStyle.copyWith(color: subtle),
                      ),
                    ],
                  ),
                  trailing: _githubLinked == false && !_linkingGitHub
                      ? FxButton(
                          key: const ValueKey('settings.github_link'),
                          label: '绑定',
                          size: FxButtonSize.sm,
                          variant: FxButtonVariant.outline,
                          onPressed: _checkingGitHub || _cancelingGitHub
                              ? null : _bindGitHub,
                        )
                      : _githubLinked == null &&
                              !_checkingGitHub &&
                              !_linkingGitHub
                          ? FxButton(
                              key: const ValueKey(
                                'settings.github_recheck',
                              ),
                              label: '重新检查',
                              icon: LucideIcons.refreshCw,
                              size: FxButtonSize.sm,
                              variant: FxButtonVariant.outline,
                              onPressed: _loadAccount,
                            )
                          : null,
                ),
                const SizedBox(height: 12),
                githubMessage(),
                if (_githubDeviceEnabled && _githubLinked == false &&
                    !_linkingGitHub && !_cancelingGitHub) ...[
                  const SizedBox(height: 8),
                  FxButton(
                    label: '使用验证码绑定 GitHub（备用）',
                    size: FxButtonSize.sm,
                    variant: FxButtonVariant.ghost,
                    onPressed: () => _bindGitHub(useDeviceCode: true),
                  ),
                ],
                const SizedBox(height: 16),
                FxSeparator.horizontal(height: 1, color: fxDivider(context)),
                const SizedBox(height: 12),
                responsiveRow(
                  leading: CircleAvatar(
                    radius: 22,
                    backgroundColor: theme.colorScheme.surfaceContainerHighest,
                    child: Icon(LucideIcons.keyRound, color: subtle, size: 21),
                  ),
                  content: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text('账号密码', style: SlowlightTypography.body(context)
                              .copyWith(fontWeight: FontWeight.w600)),
                          statusChip(_passwordLoginReady == null
                              ? '状态未确认'
                              : _passwordLoginReady! ? '已设置' : '未设置',
                              accent: _passwordLoginReady == true,
                              warning: _passwordLoginReady == null),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _passwordLoginReady == true
                            ? '登录账号：${_loginUsername.isEmpty ? user?.username ?? "" : _loginUsername}'
                            : _passwordLoginReady == false
                                ? '设置后可使用账号密码登录，数据与 GitHub 共用'
                                : '无法确认密码登录状态，请重新检查',
                        style: captionStyle.copyWith(color: subtle),
                      ),
                    ],
                  ),
                  trailing: _passwordLoginReady == null
                      ? FxButton(
                          label: '重新检查',
                          size: FxButtonSize.sm,
                          variant: FxButtonVariant.outline,
                          onPressed: _loadAccount,
                        )
                      : _passwordLoginReady == false && _githubLinked != true
                          ? null
                          : FxButton(
                              key: const ValueKey('settings.account.manage_password'),
                              label: _passwordLoginReady! ? '修改密码' : '设置账号密码',
                              size: FxButtonSize.sm,
                              variant: FxButtonVariant.outline,
                              onPressed: _linkingGitHub ? null : () async {
                                final changed = await manageAccountPassword(
                                  context,
                                  alreadySet: _passwordLoginReady!,
                                  username: _loginUsername,
                                );
                                if (changed && mounted) {
                                  await _loadAccount();
                                }
                              },
                            ),
                ),
                if (user != null) ...[
                  const SizedBox(height: 16),
                  FxSeparator.horizontal(color: fxDivider(context)),
                  const SizedBox(height: 12),
                  responsiveRow(
                    leading: CircleAvatar(
                      radius: 22,
                      backgroundColor: theme.colorScheme.surfaceContainerHighest,
                      child: Icon(LucideIcons.terminal, size: 21, color: subtle),
                    ),
                    content: Text('命令行登录', style: SlowlightTypography.body(context)
                        .copyWith(fontWeight: FontWeight.w600)),
                    trailing: FxButton(
                      key: const ValueKey('settings.account.authorize_cli'),
                      label: '授权命令行',
                      size: FxButtonSize.sm,
                      variant: FxButtonVariant.outline,
                      onPressed: _linkingGitHub ? null : () async {
                        final approved = await authorizeCliLogin(context, user);
                        if (approved && mounted) _message('已授权，请返回终端');
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  FxSeparator.horizontal(color: fxDivider(context)),
                  const SizedBox(height: 12),
                  responsiveRow(
                    leading: CircleAvatar(radius: 22, backgroundColor: theme.colorScheme.surfaceContainerHighest,
                      child: Icon(LucideIcons.keyRound, color: subtle, size: 21)),
                    content: Text('访问令牌', style: SlowlightTypography.body(context).copyWith(fontWeight: FontWeight.w600)),
                    trailing: FxButton(key: const ValueKey('settings.account.access_tokens'),
                      label: '管理令牌', size: FxButtonSize.sm, variant: FxButtonVariant.outline,
                      onPressed: _linkingGitHub ? null : () => showAccessTokens(context, user.id)),
                  ),
                ],
                if (_linkingGitHub) ...[
                  if (_githubDeviceCode != null && _githubDeviceUri != null) ...[
                    const SizedBox(height: 12),
                    SelectableText(
                      _githubDeviceCode!,
                      style: SlowlightTypography.secondary(context),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        FxButton(
                          label: '复制验证码',
                          size: FxButtonSize.sm,
                          onPressed: () async {
                            await Clipboard.setData(ClipboardData(text: _githubDeviceCode!));
                            if (mounted) _message('验证码已复制');
                          },
                        ),
                        FxButton(
                          label: '打开 GitHub 验证页',
                          size: FxButtonSize.sm,
                          variant: FxButtonVariant.outline,
                          onPressed: () async {
                            final uri = _githubDeviceUri;
                            if (uri != null && !await launchUrl(uri, mode: LaunchMode.externalApplication) && mounted) {
                              _message('请手动打开 github.com/login/device');
                            }
                          },
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    _githubLinkingStatus,
                    style: captionStyle.copyWith(color: subtle),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (defaultTargetPlatform == TargetPlatform.windows ||
                          defaultTargetPlatform == TargetPlatform.android)
                        FxButton(
                          label: '检查授权结果',
                          size: FxButtonSize.sm,
                          variant: FxButtonVariant.outline,
                          onPressed: () {
                            if (!GitHubSignIn.checkAuthorizationNow()) {
                              _message('授权会话正在初始化，请稍后重试');
                            }
                          },
                        ),
                      FxButton(
                        label: '取消等待',
                        size: FxButtonSize.sm,
                        variant: FxButtonVariant.ghost,
                        onPressed: () async {
                          // Invalidate callbacks before clearing the pending
                          // authorization. A late successful poll is not an
                          // accepted binding after the user cancels.
                          ++_githubBindAttempt;
                          setState(() {
                            _linkingGitHub = false;
                            _cancelingGitHub = true;
                          });
                          try {
                            await GitHubSignIn.cancelPendingAuthorization();
                          } catch (error) {
                            if (mounted) {
                              setState(() => _githubLinked = null);
                              FxNotice.errorWithDetails(
                                context,
                                '取消授权结果未确认，请重新检查账号绑定状态',
                                error.toString(),
                              );
                            }
                          } finally {
                            if (mounted) setState(() => _cancelingGitHub = false);
                          }
                        },
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          dataModeCard(),
          const SizedBox(height: 14),
          sectionCard(
            title: '账号操作',
            color: theme.colorScheme.errorContainer.withValues(alpha: .20),
            border: Border.all(
              color: theme.colorScheme.error.withValues(alpha: .18),
            ),
            child: responsiveRow(
              leading: CircleAvatar(
                radius: 22,
                backgroundColor:
                    theme.colorScheme.errorContainer.withValues(alpha: .72),
                child: Icon(
                  LucideIcons.logOut,
                  color: theme.colorScheme.error,
                  size: 21,
                ),
              ),
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '退出登录',
                    style: SlowlightTypography.body(context).copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '退出当前账号后，需要重新登录才能继续访问云端数据。',
                    style: captionStyle.copyWith(color: subtle),
                  ),
                ],
              ),
              trailing: FxButton(
                key: const ValueKey('settings.account.logout'),
                label: _loggingOut ? '退出中…' : '退出登录',
                icon: LucideIcons.logOut,
                size: FxButtonSize.sm,
                variant: FxButtonVariant.destructive,
                onPressed: _linkingGitHub || _loggingOut ? null : _logoutAccount,
              ),
            ),
          ),
        ],
      );
  }

  Future<void> _logoutAccount() async {
    // Confirmation and storage clearing share one guard. A second tap while
    // confirmation is open must not start another logout or erase session data.
    if (_loggingOut || _linkingGitHub || DataModeManager().isLocal) return;
    setState(() => _loggingOut = true);
    try {
      final confirmed = await FxDialog.confirm(
        context: context,
        title: '退出登录',
        content: '确认退出当前云端账号？本机未同步的记录请先检查同步状态。',
      );
      if (confirmed != true || !mounted || DataModeManager().isLocal) return;
      await (widget.logoutAction?.call() ?? AuthService.logout());
      CloudSyncCoordinator().stop();
      authStateNotifier.value = !authStateNotifier.value;
      if (!mounted) return;
      // The root must remain an AuthGate after a confirmed local logout.
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const AuthGate()),
        (route) => false,
      );
    } catch (error) {
      // Secure storage and legacy preference cleanup can fail independently.
      // Do not navigate to login or declare logout complete on a partial write.
      if (mounted) {
        FxNotice.errorWithDetails(
          context,
          '退出结果未确认，请核对当前登录状态后重试',
          error.toString(),
        );
      }
    } finally {
      if (mounted) setState(() => _loggingOut = false);
    }
  }

  Future<void> _loadConflictCount() async {
    final version = ++_conflictLoadVersion;
    if (DataModeManager().isLocal) {
      if (mounted) {
        setState(() {
          _conflictCount = 0;
          _conflictCheckFailed = false;
          _checkingConflicts = false;
        });
      }
      return;
    }
    if (mounted) setState(() => _checkingConflicts = true);
    bool current() =>
        mounted && DataModeManager().isCloud &&
        version == _conflictLoadVersion;
    try {
      final conflicts = await (widget.conflictLoader?.call() ??
          SyncService().getAllConflicts());
      if (!current()) return;
      setState(() {
        _conflictCount = conflicts.length;
        _conflictCheckFailed = false;
        _checkingConflicts = false;
      });
    } catch (_) {
      if (!current()) return;
      // Retain the previous count for diagnostics, but never present it as
      // current confirmation after a failed query.
      setState(() {
        _conflictCheckFailed = true;
        _checkingConflicts = false;
      });
    }
  }

  String _sectionTitle(String id) => switch (id) {
    'account' => '账号与令牌',
    'data' => '同步与搬家',
    'sync' => '外部连接',
    'appearance' => '外观',
    'rest' => '专注与护眼',
    'notifications' => '通知提醒',
    'categories' => '清单与分类',
    'ai' => 'AI 助手',
    'privacy' => '隐私说明',
    'diagnostics' => '诊断日志',
    'about' => '关于所行映我',
    _ => '设置',
  };

  String _sectionDescription(String id) => switch (id) {
    'account' => _accountSummary(),
    'data' => DataModeManager().isLocal ? '仅本机存放' : _dataSummary(),
    'sync' => '飞书、CalDAV 与 Webhook',
    'appearance' => '主题、配色与字号',
    'rest' => _restSummary(),
    'notifications' => _notifyQuietHours ? '夜间安静开' : '常规提醒',
    'categories' => '成果、总结与来源分类',
    'ai' => _aiSummary(),
    'privacy' => '数据存放、连网与密钥隔离',
    'diagnostics' => '本机脱敏错误记录',
    'about' => '版本与项目信息',
    _ => '',
  };

  void _openSection(String id) {
    if (id == 'ai') {
      _openAiSettings();
      return;
    }
    if (id == 'diagnostics') {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const DiagnosticsScreen()));
      return;
    }
    if (id == 'about') {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const AboutScreen()));
      return;
    }
    setState(() {
      _open = id;
      _mobileDetail = true;
      _openedAsDeepLink = false;
    });
  }

  void _backFromDetail() {
    if (_openedAsDeepLink) {
      Navigator.of(context).maybePop();
    } else {
      setState(() => _mobileDetail = false);
    }
  }

  Widget _groupLabel(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 16, 10, 7),
    child: Text(label,
      style: SlowlightTypography.caption(context).copyWith(
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  Widget _category({
    required String id,
    required IconData icon,
    required bool desktop,
  }) {
    final selected = desktop && _open == id;
    final theme = Theme.of(context);
    final amber = SlowlightSemanticColor.amber(theme.brightness);
    if (desktop) {
      // Windows 方案 A：158px 无框纯文字目录，选中态左侧 2.5px 显影琥珀竖条。
      return FxInkWell(
        key: ValueKey('settings.category.$id'),
        borderRadius: BorderRadius.circular(SlowlightRadius.md),
        onTap: () => _openSection(id),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: SlowlightSpacing.md),
          decoration: BoxDecoration(
            color: selected
                ? theme.colorScheme.primary.withValues(alpha: 0.06)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(SlowlightRadius.md),
          ),
          child: Row(
            children: [
              Container(
                width: 2.5,
                height: 16,
                decoration: BoxDecoration(
                  color: selected ? amber : Colors.transparent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: SlowlightSpacing.md),
              Expanded(
                child: Text(
                  _sectionTitle(id),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SlowlightTypography.secondary(context).copyWith(
                    color: selected
                        ? theme.colorScheme.onSurface
                        : theme.colorScheme.onSurfaceVariant,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        // 单列导航的摘要靠右；空间不足或大字体时保留二行可读性。
        final stackSummary = constraints.maxWidth < 400 ||
            MediaQuery.textScalerOf(context).scale(1) >= 1.6;
        return FxListTile(
          key: ValueKey('settings.category.$id'),
          density: stackSummary
              ? FxListTileDensity.detailed
              : FxListTileDensity.standard,
          minTileHeight: 58.0,
          title: _sectionTitle(id),
          subtitle: stackSummary ? _sectionDescription(id) : null,
          leading: Icon(icon, size: 20),
          trailing: stackSummary
              ? Icon(
                  LucideIcons.chevronRight,
                  key: ValueKey('settings.chevron.$id'),
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                )
              : ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * .5,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          _sectionDescription(id),
                          key: ValueKey('settings.summary.$id'),
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SlowlightTypography.caption(context)
                              .copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        LucideIcons.chevronRight,
                        key: ValueKey('settings.chevron.$id'),
                        size: 18,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
          selected: false,
          onTap: () => _openSection(id),
        );
      },
    );
  }

  Widget _navigationList({required bool desktop}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _groupLabel('账号与数据'),
      _category(id: 'account', icon: LucideIcons.userRound, desktop: desktop),
      _category(id: 'data', icon: LucideIcons.database, desktop: desktop),
      _category(id: 'sync', icon: LucideIcons.cloud, desktop: desktop),
      _groupLabel('常规偏好'),
      _category(id: 'appearance', icon: LucideIcons.palette, desktop: desktop),
      if (_reminderSupported)
        _category(id: 'rest', icon: LucideIcons.timer, desktop: desktop),
      _category(id: 'notifications', icon: LucideIcons.bell, desktop: desktop),
      _category(id: 'categories', icon: LucideIcons.tags, desktop: desktop),
      _category(id: 'ai', icon: LucideIcons.sparkles, desktop: desktop),
      _groupLabel('系统'),
      _category(id: 'privacy', icon: LucideIcons.shieldCheck, desktop: desktop),
      _category(id: 'diagnostics', icon: LucideIcons.bug, desktop: desktop),
      _category(id: 'about', icon: LucideIcons.info, desktop: desktop),
    ],
  );

  Widget _sectionContent(String id) => switch (id) {
    'account' => _accountPanel(),
    'data' => _dataManagementPanel(),
    'sync' => _syncPanel(),
    'appearance' => _appearancePanel(),
    'rest' => _reminderSupported
        ? _restPanel()
        : Text('桌面护眼守护仅在桌面端配置',
            style: SlowlightTypography.secondary(context)),
    'notifications' => _notificationsPanel(),
    'categories' => _categoriesPanel(),
    'ai' => _aiPanel(),
    'privacy' => _privacyPanel(),
    _ => const SizedBox.shrink(),
  };

  Future<void> _loadNotificationPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _notifyTaskDue = prefs.getBool('notify_task_due') ?? true;
        _notifyHabitDue = prefs.getBool('notify_habit_due') ?? true;
        _notifyEveningPrompt = prefs.getBool('notify_evening_prompt') ?? true;
        _notifyQuietHours = prefs.getBool('notify_quiet_hours') ?? true;
      });
    } catch (_) {}
  }

  Future<void> _setNotificationPref(String key, bool value) async {
    setState(() {
      switch (key) {
        case 'notify_task_due':
          _notifyTaskDue = value;
        case 'notify_habit_due':
          _notifyHabitDue = value;
        case 'notify_evening_prompt':
          _notifyEveningPrompt = value;
        case 'notify_quiet_hours':
          _notifyQuietHours = value;
      }
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(key, value);
    } catch (_) {}
  }

  Widget _notificationsPanel() {
    return FxCard(
      key: const ValueKey('settings.notifications.panel'),
      expanded: true,
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          FxListTile(
            title: '任务到点提醒',
            subtitle: '在设定截止时间或独立提醒时间轻提示',
            trailing: FxSwitch(
              key: const ValueKey('settings.notify.task_due'),
              value: _notifyTaskDue,
              onChanged: (v) => unawaited(_setNotificationPref('notify_task_due', v)),
            ),
          ),
          const FxSeparator.horizontal(height: 1),
          FxListTile(
            title: '习惯到点提醒',
            subtitle: '按习惯计划时间轻声提醒打卡',
            trailing: FxSwitch(
              key: const ValueKey('settings.notify.habit_due'),
              value: _notifyHabitDue,
              onChanged: (v) => unawaited(_setNotificationPref('notify_habit_due', v)),
            ),
          ),
          const FxSeparator.horizontal(height: 1),
          FxListTile(
            title: '晚间留一句话',
            subtitle: '睡前轻轻提示回顾今天、收尾时间线',
            trailing: FxSwitch(
              key: const ValueKey('settings.notify.evening'),
              value: _notifyEveningPrompt,
              onChanged: (v) =>
                  unawaited(_setNotificationPref('notify_evening_prompt', v)),
            ),
          ),
          const FxSeparator.horizontal(height: 1),
          FxListTile(
            title: '夜间安静时段（22:30–07:30）',
            subtitle: '安静时段内不弹出常规提醒，避免打扰休息',
            trailing: FxSwitch(
              key: const ValueKey('settings.notify.quiet'),
              value: _notifyQuietHours,
              onChanged: (v) =>
                  unawaited(_setNotificationPref('notify_quiet_hours', v)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _categoriesPanel() {
    return FxCard(
      key: const ValueKey('settings.categories.panel'),
      expanded: true,
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (final entry in const <(RecordKind?, String, String)>[
            (RecordKind.output, '成果类型', '维护大事记与回顾中的成果分类'),
            (RecordKind.summary, '总结类型', '维护周复盘、月复盘等阶段总结类型'),
            (null, '数据来源', '维护本地导入与外部归集来源标识'),
          ]) ...[
            if (entry.$1 != RecordKind.output)
              const FxSeparator.horizontal(height: 1),
            FxListTile(
              title: entry.$2,
              subtitle: entry.$3,
              trailing: const Icon(LucideIcons.chevronRight, size: 18),
              onTap: _switchingMode
                  ? null
                  : () => RecordConfigurationDialog.show(context, entry.$1),
            ),
          ],
        ],
      ),
    );
  }

  // 桌面双栏右侧采用原型 .set-head（22px 衬线标题 + 右侧精简状态）+ 单层白卡。
  Widget _detailContent() {
    final theme = Theme.of(context);
    final summary = _sectionDescription(_open);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                _sectionTitle(_open),
                key: ValueKey('settings.desktop.heading.$_open'),
                style: SlowlightTypography.editorial(context),
              ),
            ),
            if (summary.isNotEmpty) ...[
              const SizedBox(width: SlowlightSpacing.md),
              Text(
                summary,
                style: SlowlightTypography.caption(context).copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: SlowlightSpacing.xl),
        _sectionContent(_open),
      ],
    );
  }

  String _dataSummary() {
    if (DataModeManager().isLocal) return '仅本地使用';
    final sync = SyncService();
    return cloudSyncSummary(
      status: CloudSyncCoordinator().status,
      isSyncing: _syncing,
      conflictCheckFailed: _conflictCheckFailed || _checkingConflicts,
      conflictCount: _conflictCount,
      pendingCount: sync.pendingCount +
          CloudSyncCoordinator().standalonePendingCount.value,
      lastQueueRun: CloudSyncCoordinator().lastRunEvidence,
      networkUnreachable: CloudSyncCoordinator().networkUnreachable,
      standalonePendingUnknown: CloudSyncCoordinator().standalonePendingUnknown.value,
    );
  }

  String _aiSummary() {
    if (_loadingAi) return '正在读取…';
    if (_aiLoadError != null) return '配置读取失败';
    if (_aiNoActive) return '未选择配置 · AI 已关闭';
    if (!_ai.enabled) return '${_ai.provider.label} · 未启用';
    return '${_ai.provider.label} · ${_hasKey || !_ai.provider.apiKeyRequired ? '已配置' : '缺少密钥'}';
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, viewport) {
        final android = !kIsWeb &&
            defaultTargetPlatform == TargetPlatform.android;
        final twoPane = !android && viewport.maxWidth >= 760 &&
            MediaQuery.textScalerOf(context).scale(1) < 1.8;
        final detail = !twoPane && _mobileDetail;
        _restPanelVisible = _open == 'rest' && (twoPane || detail);
        return PopScope(
          canPop: !detail || _openedAsDeepLink,
          onPopInvoked: (didPop) {
            if (!didPop && detail && !_openedAsDeepLink && mounted) {
              setState(() => _mobileDetail = false);
            }
          },
          child: Scaffold(
            body: SafeArea(
              child: Column(
                children: [
                  FxPageHeader(
                    title: detail ? _sectionTitle(_open) : '设置',
                    onBack: detail ? _backFromDetail : null,
                    centerTitle: android && detail,
                  ),
                  Expanded(
                    child: ListView(
                      key: PageStorageKey(
                        detail ? 'settings.detail.$_open' : 'settings.overview',
                      ),
                      padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
                      children: [
                        Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1180),
                            child: twoPane
                                ? Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Container(
                                        width: 158,
                                        padding: const EdgeInsets.only(right: 14),
                                        decoration: BoxDecoration(
                                          border: Border(
                                            right: BorderSide(
                                              color: fxBorder(context),
                                            ),
                                          ),
                                        ),
                                        child: _navigationList(desktop: true),
                                      ),
                                      const SizedBox(width: 24),
                                      Expanded(
                                        child: Align(
                                          alignment: Alignment.topCenter,
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              maxWidth: 720,
                                            ),
                                            child: _detailContent(),
                                          ),
                                        ),
                                      ),
                                    ],
                                  )
                                : detail
                                    ? _sectionContent(_open)
                                    : _navigationList(desktop: false),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _segmented(
    List<String> labels,
    int selected,
    ValueChanged<int> change,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(1);
        final expanded = constraints.maxWidth >= 320 && scale < 1.6;
        final segmented = FxSegmented(
          labels: labels,
          selectedIndex: selected,
          onChanged: change,
          backgroundColor: fxSubtleSurface(context),
          selectedColor: fxSurface(context),
          borderRadius: SlowlightRadius.md,
          expanded: expanded,
        );
        if (expanded) {
          return SizedBox(width: double.infinity, child: segmented);
        }
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: segmented,
        );
      },
    );
  }

  Widget _appearancePanel() {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final desktop = ResponsiveLayout.isDesktopOrWider(context);
    final settings = ThemeSettings();
    final modeIndex = switch (settings.themeMode) {
      ThemeMode.light => 1,
      ThemeMode.dark => 2,
      _ => 0,
    };
    final minScale = ThemeSettings.fontScaleOptions.keys.first;
    final maxScale = ThemeSettings.fontScaleOptions.keys.last;
    final visibleScale = settings.fontScale.clamp(minScale, maxScale).toDouble();
    final currentPalette = allPalettes.firstWhere(
      (p) => p.name == settings.palette,
      orElse: () => allPalettes.first,
    );

    Widget fieldRow({required String label, required Widget trailing}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xl),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: SlowlightTypography.body(context).copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(width: SlowlightSpacing.xxxl),
            Flexible(child: Align(alignment: Alignment.centerRight, child: trailing)),
          ],
        ),
      );
    }

    return FxCard(
      key: const ValueKey('settings.appearance.card'),
      expanded: true,
      color: fxSurface(context),
      border: Border.all(color: fxBorder(context)),
      padding: const EdgeInsets.symmetric(
        horizontal: SlowlightSpacing.xxxl,
        vertical: SlowlightSpacing.xs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          fieldRow(
            label: '主题模式',
            trailing: FxSegmented(
              labels: const ['跟随系统', '浅色', '深色'],
              selectedIndex: modeIndex,
              onChanged: (index) async {
                await _saveAppearance(() => settings.setThemeMode(
                  [ThemeMode.system, ThemeMode.light, ThemeMode.dark][index],
                ));
              },
              backgroundColor: fxSubtleSurface(context),
              selectedColor: fxSurface(context),
              borderRadius: SlowlightRadius.md,
            ),
          ),
          const FxSeparator.horizontal(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xl),
            child: Row(
              children: [
                Text(
                  '主色',
                  style: SlowlightTypography.body(context).copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(width: SlowlightSpacing.xxxl),
                Expanded(
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: SlowlightSpacing.md,
                    runSpacing: SlowlightSpacing.xs,
                    children: [
                      for (final palette in allPalettes)
                        FxInkWell(
                          key: ValueKey('settings.palette.${palette.name}'),
                          borderRadius: BorderRadius.circular(SlowlightRadius.pill),
                          onTap: () async {
                            await _saveAppearance(
                              () => settings.setPalette(palette.name),
                            );
                          },
                          child: Container(
                            width: 26,
                            height: 26,
                            padding: const EdgeInsets.all(2),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: settings.palette == palette.name
                                    ? SlowlightSemanticColor.amber(theme.brightness)
                                    : Colors.transparent,
                                width: 2,
                              ),
                            ),
                            child: Container(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: switch (palette.name) {
                                  'zinc' => isDark
                                      ? const Color(0xFF71717A)
                                      : const Color(0xFF18181B),
                                  'orange' => SlowlightSemanticColor.amber(
                                      theme.brightness,
                                    ),
                                  _ => palette.accent,
                                },
                                border: isDark
                                    ? Border.all(
                                        color: theme.colorScheme.onSurface
                                            .withValues(alpha: 0.32),
                                        width: 1,
                                      )
                                    : null,
                              ),
                            ),
                          ),
                        ),
                      Text(
                        currentPalette.label,
                        style: SlowlightTypography.caption(context).copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const FxSeparator.horizontal(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      '应用内字号',
                      style: SlowlightTypography.body(context).copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '${(visibleScale * 100).round()}%',
                      style: SlowlightTypography.tabular(
                        SlowlightTypography.caption(context).copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                FxSlider(
                  value: visibleScale,
                  min: minScale,
                  max: maxScale,
                  divisions: ((maxScale - minScale) / .05).round(),
                  label: '${(visibleScale * 100).round()}%',
                  onChanged: (value) {
                    _saveAppearance(() => settings.setFontScale(value));
                    setState(() {});
                  },
                ),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(SlowlightSpacing.xl),
                  decoration: BoxDecoration(
                    color: fxSubtleSurface(context),
                    borderRadius: BorderRadius.circular(SlowlightRadius.md),
                    border: Border.all(color: fxBorder(context)),
                  ),
                  child: Text(
                    '预览：所行映我，行为留下轨迹，时间让自我显影。',
                    style: SlowlightTypography.secondary(context),
                  ),
                ),
              ],
            ),
          ),
          if (desktop) ...[
            const FxSeparator.horizontal(height: 1),
            fieldRow(
              label: '正文字体',
              trailing: SizedBox(
                width: 220,
                child: FxSelect<String>(
                  value: settings.fontFamily,
                  options: ThemeSettings.fontFamilyOptions.entries
                      .map(
                        (entry) => FxSelectOption<String>(
                          value: entry.key,
                          label: entry.value,
                        ),
                      )
                      .toList(growable: false),
                  onChanged: (value) async {
                    if (value == null) return;
                    await _saveAppearance(() => settings.setFontFamily(value));
                  },
                ),
              ),
            ),
            const FxSeparator.horizontal(height: 1),
            fieldRow(
              label: '恢复默认外观',
              trailing: FxButton(
                label: '恢复默认',
                variant: FxButtonVariant.ghost,
                size: FxButtonSize.sm,
                onPressed: () async {
                  await _saveAppearance(settings.resetToDefaults);
                },
              ),
            ),
          ],
        ],
      ),
    );
  }


  Widget _dataManagementPanel() {
    final local = DataModeManager().isLocal;
    final theme = Theme.of(context);
    final android = theme.platform == TargetPlatform.android;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FxSectionHeader(
          title: '数据模式',
          trailingWidget: FxIconButton(
            key: const ValueKey('settings.data.help'),
            icon: LucideIcons.info,
            tooltip: '数据模式说明',
            onPressed: () => FxDialog.show<void>(
              context: context,
              title: '数据模式说明',
              fixedBody: true,
              child: const Text(
                '本地数据仅保存在此设备。云端数据保留本机离线缓存。\n\n'
                '切换模式不会自动上传、下载、合并或删除记录；'
                '如需迁移，请使用数据迁移入口。\n\n'
                '本机迁移记录与云端审计分开保存。',
              ),
            ),
          ),
        ),
        IgnorePointer(
          ignoring: _switchingMode,
          child: _segmented(
            const ['本地数据', '云端数据'],
            local ? 0 : 1,
            _setDataMode,
          ),
        ),
        if (_switchingMode) ...[
          const SizedBox(height: SlowlightSpacing.md),
          Text('正在切换数据模式…',
              style: SlowlightTypography.caption(context)),
        ],
        const SizedBox(height: SlowlightSpacing.page),
        if (android) ...[
          _label('迁移与记录'),
          FxCard(
            expanded: true,
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                FxListTile(
                  density: FxListTileDensity.standard,
                  leading: const Icon(LucideIcons.arrowLeftRight),
                  title: '数据迁移',
                  trailing: const Icon(LucideIcons.chevronRight),
                  onTap: () => MigrationPreviewDialog.show(context),
                ),
                FxSeparator.horizontal(height: 1),
                FxListTile(
                  density: FxListTileDensity.standard,
                  leading: const Icon(LucideIcons.history),
                  title: '迁移历史',
                  trailing: const Icon(LucideIcons.chevronRight),
                  onTap: () => MigrationHistoryDialog.show(context),
                ),
              ],
            ),
          ),
        ] else ...[
          _settingLine(
            '数据迁移',
            '',
            trailing: FxButton(
              label: '预览迁移',
              variant: FxButtonVariant.outline,
              size: FxButtonSize.sm,
              onPressed: () => MigrationPreviewDialog.show(context),
            ),
          ),
          _settingLine(
            '迁移历史',
            '',
            trailing: FxButton(
              label: '查看历史',
              variant: FxButtonVariant.outline,
              size: FxButtonSize.sm,
              onPressed: () => MigrationHistoryDialog.show(context),
            ),
          ),
        ],
        if (RecordRepository.available) ...[
          const SizedBox(height: SlowlightSpacing.page),
          _label('记录与分类'),
          if(android)
            FxCard(expanded:true,padding:EdgeInsets.zero,child:Column(children:[
              for(final kind in <RecordKind?>[RecordKind.output,RecordKind.summary,null]) ...[
                if(kind!=RecordKind.output)FxSeparator.horizontal(height:1),
                FxListTile(
                  key:ValueKey('settings.records.${kind?.name??'source'}'),
                  density:FxListTileDensity.detailed,
                  leading:Icon(kind==null?LucideIcons.database:LucideIcons.layers),
                  title:recordConfigurationTitle(kind),
                  subtitle:kind==null?'管理外部记录来源':'自定义分类与启用状态',
                  trailing:const Icon(LucideIcons.chevronRight),
                  onTap:_switchingMode?null:()=>RecordConfigurationDialog.show(context,kind)),
              ],
              if (DataModeManager().isLocal) ...[
                FxSeparator.horizontal(height:1),
                FxListTile(key:const ValueKey('settings.records.import'),
                  density:FxListTileDensity.detailed,
                  leading:const Icon(LucideIcons.fileText),
                  title:'导入记录', subtitle:'选择本地 JSON 文件，预览后确认',
                  trailing:const Icon(LucideIcons.chevronRight),
                  onTap:_switchingMode?null:_openRecordImport),
              ],
            ]))
          else
            Wrap(spacing:SlowlightSpacing.md,runSpacing:SlowlightSpacing.md,children:[
              for(final kind in <RecordKind?>[RecordKind.output,RecordKind.summary,null])
                FxButton(
                  key:ValueKey('settings.records.${kind?.name??'source'}'),
                  label:recordConfigurationTitle(kind),variant:FxButtonVariant.outline,
                  size:FxButtonSize.sm,
                  onPressed:_switchingMode?null:()=>RecordConfigurationDialog.show(context,kind)),
              if (DataModeManager().isLocal)
                FxButton(key:const ValueKey('settings.records.import'),
                  label:'导入记录',variant:FxButtonVariant.outline,size:FxButtonSize.sm,
                  onPressed:_switchingMode?null:_openRecordImport),
            ]),
        ],
      ],
    );
  }

  Future<void> _openRecordImport() async {
    if (_switchingMode || !DataModeManager().isLocal) return;
    final attempted = await LocalRecordImportDialog.show(context);
    if (mounted && attempted) widget.onRecordsChanged?.call();
  }

  Widget _syncPanel() => ListenableBuilder(
    listenable: SyncService(),
    builder: (context, _) => ValueListenableBuilder<int>(
      valueListenable: CloudSyncCoordinator().standalonePendingCount,
      builder: (context, _, __) {
        final local = DataModeManager().isLocal;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (local)
              Text(
                '目前为本地数据模式。云端同步不会运行，登录后可选择使用云端数据。',
                style: SlowlightTypography.secondary(context),
              )
            else ...[
              _settingLine(
                '同步状态',
                _dataSummary(),
                trailing: FxButton(
                  label: _syncing || CloudSyncCoordinator().isSyncing.value
                      ? '同步中…' : '立即同步',
                  size: FxButtonSize.sm,
                  variant: FxButtonVariant.outline,
                  onPressed: _syncing || CloudSyncCoordinator().isSyncing.value
                      ? null : _syncNow,
                ),
              ),
              _settingLine(
                '同步冲突',
                _checkingConflicts
                    ? '正在核对同步冲突…'
                    : _conflictCheckFailed
                        ? '冲突状态未确认，请重新检查'
                        : _conflictCount == 0
                            ? '无待处理冲突'
                            : '$_conflictCount 条记录需要选择保留版本',
                trailing: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (_conflictCheckFailed)
                      FxButton(
                        key: const ValueKey('settings.sync.recheck_conflicts'),
                        label: _checkingConflicts ? '检查中…' : '重新检查',
                        size: FxButtonSize.sm,
                        variant: FxButtonVariant.ghost,
                        onPressed: _checkingConflicts ? null : _loadConflictCount,
                      ),
                    FxButton(
                      key: const ValueKey('settings.sync.open_conflicts'),
                      label: '查看冲突',
                      size: FxButtonSize.sm,
                      variant: FxButtonVariant.outline,
                      onPressed: _conflictCount == 0 && !_conflictCheckFailed
                          ? null
                          : _openConflicts,
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: SlowlightSpacing.xl),
            FxCard(
              expanded: true,
              padding: EdgeInsets.zero,
              color: fxSurface(context),
              border: Border.all(color: fxBorder(context)),
              child: Column(
                children: [
                  FxListTile(
                    key: const ValueKey('settings.sync.feishu'),
                    density: FxListTileDensity.standard,
                    leading: const Icon(LucideIcons.cloud, size: 20),
                    title: '飞书多维表格',
                    subtitle: '8 表模板、分类同步与每日 TODO',
                    trailing: const Icon(LucideIcons.chevronRight, size: 18),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const FeishuScreen()),
                    ),
                  ),
                  const FxSeparator.horizontal(height: 1),
                  FxListTile(
                    key: const ValueKey('settings.sync.caldav'),
                    density: FxListTileDensity.standard,
                    leading: const Icon(LucideIcons.calendarDays, size: 20),
                    title: 'CalDAV 同步',
                    subtitle: '与系统日历双向同步日程',
                    trailing: const Icon(LucideIcons.chevronRight, size: 18),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const CalDAVScreen()),
                    ),
                  ),
                  const FxSeparator.horizontal(height: 1),
                  FxListTile(
                    key: const ValueKey('settings.sync.webhook'),
                    density: FxListTileDensity.standard,
                    leading: const Icon(LucideIcons.link2, size: 20),
                    title: '事件回调 Webhook',
                    subtitle: '按行为事件推送至外部自动化服务',
                    trailing: const Icon(LucideIcons.chevronRight, size: 18),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const WebhookScreen()),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    ),
  );

  // The privacy center shows verifiable facts from existing stores. A saved
  // endpoint is not evidence of a successful or even attempted network call.
  // Only the origin is rendered: credentials and query parameters never enter UI.
  String _privacyAiTarget() {
    if (_aiNoActive) return '尚未选择 AI 接口';
    final target = _ai.effectiveEndpoint;
    final uri = Uri.tryParse(target);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      return '目标地址待核对';
    }
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    final port = uri.hasPort ? ':${uri.port}' : '';
    return '${uri.scheme}://$host$port';
  }

  Widget _privacyPanel() {
    final local = DataModeManager().isLocal;
    final subtle = Theme.of(context).colorScheme.onSurfaceVariant;

    Widget section(String label, List<Widget> rows) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _groupLabel(label),
        FxCard(
          expanded: true,
          padding: EdgeInsets.zero,
          child: Column(children: rows),
        ),
      ],
    );

    Widget fact({
      required String keyName,
      required IconData icon,
      required String title,
      required String detail,
      String? status,
      VoidCallback? open,
      bool divider = false,
    }) => FxListTile(
      key: ValueKey('settings.privacy.$keyName'),
      density: FxListTileDensity.detailed,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      minTileHeight: 58,
      title: title,
      subtitle: detail,
      leading: Icon(icon, size: 19),
      trailing: open != null
          ? const Icon(LucideIcons.chevronRight, size: 18)
          : status != null
              ? _statusChip(status, accent: keyName == 'storage')
              : null,
      onTap: open,
      showDivider: divider,
    );

    final modeDetail = local
        ? '记录写入本机数据库；不会因使用本地模式自动上传。'
        : '记录以服务端为准，本机保留离线缓存。';
    final aiDetail = _loadingAi
        ? '正在读取当前模型设置…'
        : _aiLoadError != null
            ? '配置读取失败，无法确认请求目标。'
            : _aiNoActive
                ? 'AI 已关闭 · 尚未选择当前配置。'
                : '${_ai.enabled ? "已启用" : "未启用"} · ${_ai.provider.label}\n配置目标：${_privacyAiTarget()}';
    final githubDetail = local
        ? '本地模式不读取云端 GitHub 绑定。'
        : _checkingGitHub
            ? '正在核对云端绑定状态…'
            : _githubLinked == null
                ? '绑定状态未确认，不能推断已授权。'
                : _githubLinked!
                    ? '当前云端账号已绑定 GitHub。'
                    : '当前云端账号未绑定 GitHub。';
    final keyDetail = _loadingAi
        ? '正在读取当前服务商密钥状态…'
        : _aiLoadError != null || !_aiKeyChecked
            ? '密钥状态未确认。'
            : _aiNoActive
                ? '尚未选择当前配置。'
                : _hasKey
                    ? '当前服务商密钥已保存在系统安全存储，不显示明文。'
                : '当前服务商没有已保存的密钥。';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '展示已读取的配置和授权状态；配置目标不代表请求已经发送。',
          style: SlowlightTypography.caption(context)
              .copyWith(color: subtle),
        ),
        section('数据存储', [
          fact(
            keyName: 'storage',
            icon: LucideIcons.database,
            title: '当前记录来源',
            detail: modeDetail,
            status: local ? '本地' : '云端',
          ),
        ]),
        section('对外连接', [
          fact(
            keyName: 'ai',
            icon: LucideIcons.sparkles,
            title: 'AI 模型请求',
            detail: aiDetail,
            open: _openAiSettings,
            divider: true,
          ),
          fact(
            keyName: 'github',
            icon: LucideIcons.shieldCheck,
            title: 'GitHub 授权',
            detail: githubDetail,
            open: () => _openSection('account'),
            divider: true,
          ),
          fact(
            keyName: 'feishu',
            icon: LucideIcons.cloud,
            title: '飞书集成',
            detail: '授权和同步范围尚无统一核验结果；可在飞书页面查看配置。',
            open: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const FeishuScreen(),
              ),
            ),
          ),
        ]),
        section('本机保护', [
          fact(
            keyName: 'key',
            icon: LucideIcons.keyRound,
            title: 'API 密钥',
            detail: keyDetail,
            divider: true,
          ),
          fact(
            keyName: 'logs',
            icon: LucideIcons.bug,
            title: '错误日志',
            detail: '应用私有目录保存，默认不上传。主动导出前请检查敏感信息。',
            open: () => _openSection('diagnostics'),
          ),
        ]),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _aiPanel() {
    if (_aiLoadError != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_aiLoadError!, style: SlowlightTypography.secondary(context)),
          const SizedBox(height: 8),
          FxButton(
            label: '重试读取',
            variant: FxButtonVariant.outline,
            onPressed: _load,
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _loadingAi
              ? '正在读取 AI 服务配置…'
              : '当前服务商：${_ai.provider.label}。模型、密钥、连接测试和保存统一在配置页管理。',
          style: SlowlightTypography.secondary(context),
        ),
        const SizedBox(height: 10),
        FxButton(
          label: '配置 AI 服务',
          variant: FxButtonVariant.outline,
          onPressed: _loadingAi ? null : _openAiSettings,
        ),
      ],
    );
  }

  Widget _statusChip(String label, {bool accent = false}) {
    final theme = Theme.of(context);
    return FxChip(
      label: label,
      backgroundColor:
          accent
              ? activePalette.accent.withValues(alpha: .12)
              : fxSubtleSurface(context),
      foregroundColor:
          accent ? activePalette.accent : theme.colorScheme.onSurfaceVariant,
      borderRadius: 999,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
    );
  }

  Widget _restPanel() {
    if (!_reminderSupported) {
      return Column(
        children: [
          _settingLine(
            '桌面专属',
            '休息提醒只在桌面端采集；移动端仅在回顾中查看同步来的工作/休息事实',
            trailing: _statusChip('只读回顾'),
          ),
        ],
      );
    }

    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    final fullscreen = isWindows && _reminder.lockScreenMode == 'fullscreen';
    return Column(
      children: [
        _settingLine(
          '微休息提醒',
          _reminder.isLoaded
              ? '每 ${_reminder.workMinutes} 分钟小憩 ${_reminder.microRestSeconds} 秒'
              : _reminder.loadFailed ? '读取提醒配置失败，可重试' : '读取提醒配置中…',
          trailing: _statusChip(_reminder.loadFailed ? '读取失败' : _reminder.isLoaded ? '已配置' : '读取中…', accent: _reminder.isLoaded),
        ),
        _settingLine(
          '长休息提醒',
          _reminder.isLoaded
              ? '完成 ${_reminder.microRestsBeforeLong} 次小憩后，下一轮工作结束进入 ${_reminder.longRestMinutes} 分钟长休息'
              : _reminder.loadFailed ? '读取提醒配置失败，可重试' : '读取提醒配置中…',
          trailing: _statusChip(_reminder.loadFailed ? '读取失败' : _reminder.isLoaded ? '已配置' : '读取中…', accent: _reminder.isLoaded),
        ),
        if (isWindows) _settingLine(
          '霸屏休息',
          '休息触发时全屏接管桌面',
          trailing: FxSwitch(
            value: fullscreen,
            onChanged: isWindows && _reminder.isLoaded && !_savingReminder ? _setReminderFullscreen : null,
          ),
        ),
        _settingLine(
          '小憩严格模式',
          '小憩开始后不可跳过本轮',
          trailing: FxSwitch(
            value: _reminder.microRestStrict,
            onChanged: _reminder.isLoaded && !_savingReminder ? (value) => _setReminderStrict(micro: true, value: value) : null,
          ),
        ),
        _settingLine(
          '长休息严格模式',
          '长休息开始后不可跳过本轮',
          trailing: FxSwitch(
            value: _reminder.longRestStrict,
            onChanged: _reminder.isLoaded && !_savingReminder ? (value) => _setReminderStrict(micro: false, value: value) : null,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_reminder.loadFailed)
              FxButton(
                label: '重试读取提醒配置',
                variant: FxButtonVariant.outline,
                size: FxButtonSize.sm,
                onPressed: _savingReminder ? null : _reminder.loadAll,
              ),
            FxButton(
              label: '打开休息提醒',
              variant: FxButtonVariant.outline,
              size: FxButtonSize.sm,
              onPressed:
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const ReminderScreen()),
                  ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _settingLine(String title, String subtitle, {Widget? trailing}) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep short actions on the same row; allow the description to
        // wrap inside its remaining width instead of stacking at 360dp.
        // Only truly tiny containers (three touch targets wide) stack.
        final stackTrailing = trailing != null &&
            constraints.maxWidth < 3 * SlowlightControlSize.minTouchTarget;
        final copy = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: SlowlightTypography.secondary(
                context,
              ).copyWith(fontWeight: FontWeight.w600),
            ),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: SlowlightTypography.caption(
                  context,
                ).copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ],
        );
        return Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: fxDivider(context))),
          ),
          child: trailing == null
              ? copy
              : stackTrailing
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    copy,
                    const SizedBox(height: 8),
                    Align(alignment: Alignment.centerRight, child: trailing),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: copy),
                    const SizedBox(width: 10),
                    if (trailing is FxButton)
                      trailing
                    else
                      Flexible(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: trailing,
                        ),
                      ),
                  ],
                ),
        );
      },
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 5),
    child: Text(
      text,
      style: SlowlightTypography.caption(context).copyWith(
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  String _appearanceSummary() {
    final settings = ThemeSettings();
    final scale = settings.fontScale;
    return '${ThemeSettings.themeModeOptions[settings.themeMode]} · ${getPalette(settings.palette).label} · ${(scale * 100).round()}%';
  }

  String _restSummary() {
    if (!_reminderSupported) return '仅桌面端';
    if (!_reminder.isLoaded) return _reminder.loadFailed ? '读取失败' : '读取中…';
    final fullscreen =
        defaultTargetPlatform == TargetPlatform.windows &&
        _reminder.lockScreenMode == 'fullscreen';
    return '${_reminder.workMinutes} 分钟 · ${fullscreen ? '霸屏' : '窗口'}';
  }

  Future<void> _saveAppearance(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) FxNotice.errorWithDetails(context, '外观设置保存失败，已恢复原设置', e.toString());
    } finally {
      if (mounted) setState(() {});
    }
  }

  Future<void> _saveReminderChange({
    required String successMessage,
    required void Function() apply,
    required void Function() rollback,
  }) async {
    if (!_reminderSupported || !_reminder.isLoaded || _savingReminder) return;
    setState(() => _savingReminder = true);
    apply();
    try {
      await _reminder.saveConfig();
      if (mounted) _message(successMessage);
    } catch (e) {
      rollback();
      if (mounted) {
        FxNotice.errorWithDetails(context, '休息提醒设置保存失败，已恢复原设置', e.toString());
      }
    } finally {
      if (mounted) setState(() => _savingReminder = false);
    }
  }

  Future<void> _setReminderFullscreen(bool enabled) async {
    final before = _reminder.lockScreenMode;
    await _saveReminderChange(
      successMessage: enabled ? '已启用霸屏休息' : '已改为窗口休息',
      apply: () => _reminder.updateConfig(lockScreenMode: enabled ? 'fullscreen' : 'window'),
      rollback: () => _reminder.updateConfig(lockScreenMode: before),
    );
  }

  Future<void> _setReminderStrict({
    required bool micro,
    required bool value,
  }) async {
    final before = micro ? _reminder.microRestStrict : _reminder.longRestStrict;
    final label = micro ? '小憩严格模式' : '长休息严格模式';
    await _saveReminderChange(
      successMessage: value ? '已启用$label' : '已关闭$label',
      apply: () => _reminder.updateConfig(
        microRestStrict: micro ? value : null,
        longRestStrict: micro ? null : value,
      ),
      rollback: () => _reminder.updateConfig(
        microRestStrict: micro ? before : null,
        longRestStrict: micro ? null : before,
      ),
    );
  }

  Future<void> _bindGitHub({
    bool resumePending = false,
    bool useDeviceCode = false,
  }) async {
    if (_linkingGitHub || _cancelingGitHub || DataModeManager().isLocal) return;
    final attempt = ++_githubBindAttempt;
    bool current() => mounted && _linkingGitHub &&
        attempt == _githubBindAttempt && DataModeManager().isCloud;
    setState(() {
      _linkingGitHub = true;
      _githubLinkingStatus = "正在等待 GitHub 授权…";
      _githubDeviceCode = null;
      _githubDeviceUri = null;
    });
    try {
      final completed = await GitHubSignIn.signIn(
        linkExisting: true,
        resumePending: resumePending,
        useDeviceCode: useDeviceCode,
        shouldContinue: current,
        onDeviceCode: (code, uri) {
          if (current()) {
            setState(() {
              _githubDeviceCode = code;
              _githubDeviceUri = uri;
            });
          }
        },
        onStatus: (status) {
          if (current()) {
            setState(() => _githubLinkingStatus = status);
          }
        },
      );
      if (current() && completed) {
        // GitHub 绑定改变的是账号详情，不是本设备的登录身份；
        // 不得借刷新侧栏触发 AuthGate 重新判定会话。
        await _loadAccount();
        if (!current()) return;
        if (_githubLinked == true) {
          _message('GitHub 已绑定到当前云端账号');
        } else {
          _message('GitHub 授权已完成，请重新检查账号绑定状态');
        }
      }
    } catch (e) {
      if (current()) {
        FxNotice.errorWithDetails(context, '绑定 GitHub 失败', e.toString());
      }
    } finally {
      if (mounted && attempt == _githubBindAttempt) {
        setState(() => _linkingGitHub = false);
      }
    }
  }

  Future<void> _setDataMode(int index) async {
    final manager = DataModeManager();
    final toLocal = index == 0;
    if (_switchingMode || _confirmingModeSwitch || manager.isLocal == toLocal) return;
    _confirmingModeSwitch = true;
    bool? confirmed;
    try {
      confirmed = await FxDialog.confirm(
        context: context,
        title: toLocal ? '切换为本地数据？' : '切换为云端数据？',
        confirmText: '确认切换',
        mobilePairedActions: true,
        content: toLocal
            ? '切换后将读取此设备的本地记录，云端记录暂时不再显示。'
            : '切换后将读取云端账号中的记录，本地独立保存的记录暂时不再显示。',
        supportingText: toLocal
            ? '仅改变当前数据来源，不自动迁移、合并或删除记录。'
            : '仅改变当前数据来源，不自动迁移、合并或删除记录。实际使用云端数据需要有效登录。',
      );
    } finally {
      _confirmingModeSwitch = false;
    }
    if (confirmed != true || !mounted ||
        _switchingMode || manager.isLocal == toLocal) return;
    setState(() => _switchingMode = true);
    try {
      if (toLocal) {
        await manager.setLocal();
        // AuthGate listens to authStateNotifier; mode changes must also
        // re-evaluate the root, not leave a stale Cloud/Local session.
        authStateNotifier.value = !authStateNotifier.value;
      } else {
        // A non-local token may already be expired. Reuse AuthService's
        // verified JWT check instead of switching the data source blindly.
        final hasValidCloudSession = await AuthService.isLoggedIn();
        if (!mounted) return;
        if (!hasValidCloudSession) {
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const LoginScreen()),
          );
          // LoginScreen changes mode and broadcasts only after valid auth.
          // Cancel leaves local data intact and never reports Cloud success.
          if (!mounted || manager.isLocal) return;
        } else {
          await manager.setCloud();
          authStateNotifier.value = !authStateNotifier.value;
        }
      }
      if (!mounted) return;
      setState(() {});
      await _loadConflictCount();
      await _loadAccount();
      if (mounted) {
        _message(toLocal ? '已切换为本地数据' : '已切换为云端数据');
      }
    } catch (e) {
      if (mounted) {
        FxNotice.errorWithDetails(context, '切换数据模式失败', e.toString());
      }
    } finally {
      if (mounted) setState(() => _switchingMode = false);
    }
  }

  Future<void> _syncNow() async {
    if (_syncing || DataModeManager().isLocal ||
        CloudSyncCoordinator().status == SyncStatusEnum.syncing) return;
    final accountId = _accountUser?.id;
    final generation = DataModeManager().generation;
    final accountVersion = _accountLoadVersion;
    Future<bool> current() async => mounted && accountId != null &&
        DataModeManager().isCloud && DataModeManager().generation == generation &&
        (await AuthService.getUser())?.id == accountId && mounted &&
        DataModeManager().generation == generation &&
        accountVersion == _accountLoadVersion;
    setState(() => _syncing = true);
    try {
      if (!await current()) {
        _message('账号或数据模式待确认，请重新进入同步设置。');
        return;
      }
      final sync = SyncService();
      final coordinator = CloudSyncCoordinator();
      await coordinator.refreshStandalonePendingCount();
      if (!await current()) return;
      final conflicts = await sync.getAllConflicts(
          expectedAccountId: accountId, expectedGeneration: generation);
      final failures = await sync.getPendingFailures(
          expectedAccountId: accountId, expectedGeneration: generation);
      if (!await current()) return;
      // Reuse the same recovery UI; settings must not bypass read-only
      // reconciliation or replay a previously failed write directly.
      if (!syncMayStartUserRetry(
        status: coordinator.status,
        conflictsKnown: true,
        conflictCount: conflicts.length,
        hasRequestError: sync.lastError != null,
        pendingFailureCount: failures.length,
        standalonePendingKnown: !coordinator.standalonePendingUnknown.value,
      )) {
        SyncStatusBadge.showDetails(context, sync);
        return;
      }
      final requested = await coordinator.syncNow(
          expectedAccountId: accountId, expectedGeneration: generation);
      if (!await current()) return;
      await _loadConflictCount();
      if (!await current()) return;
      final settled = cloudSyncFullySettled(
        requestSucceeded: requested,
        status: CloudSyncCoordinator().status,
        conflictCheckFailed: _conflictCheckFailed || _checkingConflicts,
        conflictCount: _conflictCount,
        pendingCount: sync.pendingCount +
            CloudSyncCoordinator().standalonePendingCount.value,
        standalonePendingUnknown:
            CloudSyncCoordinator().standalonePendingUnknown.value,
      );
      _message(settled
          ? '同步已完成'
          : _conflictCheckFailed
              ? '同步结果待确认，请先核对同步冲突和待同步记录'
              : '同步未完成，请检查待同步记录和冲突');
    } catch (e) {
      if (await current()) {
        FxNotice.errorWithDetails(context, '同步失败', e.toString());
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _openConflicts() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const ConflictScreen()),
    );
    if (mounted) await _loadConflictCount();
  }

  void _message(String text) {
    if (!mounted) return;
    FxNotice.showContent(context, Text(text));
  }
}
