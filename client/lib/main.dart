import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:window_manager/window_manager.dart';
import 'brand.dart';
import 'db/database_path.dart';
import 'screens/home_screen.dart';
import 'screens/login_screen.dart';
import 'services/auth_service.dart';
import 'services/api_service.dart';
import 'services/github_sign_in.dart';
import 'services/notification_service.dart';
import 'services/auto_start_service.dart';
import 'services/tray_service.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'theme/app_theme.dart';
import 'ui/app_theme.dart' as fx_theme;
import 'services/theme_settings.dart';
import 'services/lock_screen.dart';
import 'services/data_mode_manager.dart';
import 'services/reminder_service.dart';
import 'services/app_error_logger.dart';
import 'services/cloud_sync_coordinator.dart';
import 'services/cloud_change_stream.dart';
import 'widgets/app_error_view.dart';
import 'widgets/rest_overlay.dart';
import 'ui/widgets/slowlight_logo.dart';
import 'package:slowlight/ui/fx.dart';

/// 全局 NavigatorKey — 用于通知点击等外部事件驱动导航
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['Inter'],
        await rootBundle.loadString('assets/fonts/Inter-OFL.txt'));
    yield LicenseEntryWithLineBreaks(['Noto Sans SC'],
        await rootBundle.loadString('assets/fonts/NotoSansSC-OFL.txt'));
  });
  _registerGlobalErrorHandlers();

  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    // 固定数据库目录为 exe 所在目录：explorer.exe 等启动方式会把 cwd 带偏，
    // 默认相对路径会指向无权限的系统目录，导致本地库打不开。
    await configureDesktopDatabasePath();
  }

  await initializeDateFormatting('zh_CN');
  await initializeDateFormatting('en_US');

  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    await windowManager.ensureInitialized();
    await windowManager.setMinimumSize(const Size(1024, 700));
    await windowManager.setSize(const Size(1200, 800));
    await windowManager.center();
    await windowManager.setTitle(kBrandFullName);
    if (Platform.isWindows) {
      await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
    }
    await windowManager.setPreventClose(true);
  }

  try {
    await NotificationService().init();
  } catch (_) {}

  // Data Mode 只决定数据来源，不决定 AI 能力。
  // Startup failure must not prevent Flutter from showing its first frame.
  // AuthGate rechecks initialization and provides an explicit retry UI.
  try {
    await DataModeManager().load();
    if (DataModeManager().isLocal) {
      await AuthService.initLocalUser();
    }
  } catch (error, stackTrace) {
    unawaited(AppErrorLogger.instance.write(
      source: 'startup_data_mode',
      error: error,
      stackTrace: stackTrace,
    ));
  }

  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    try {
      await ReminderService().loadAll();
    } catch (_) {}
  }

  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    _registerRestOverlay();
  }

  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    try {
      await AutoStartService().init();
    } catch (_) {}
  }

  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    await TrayService().init();
    // Windows Runner 不默认展示首帧，由这里统一弹出主窗口；
    // 托盘图标仅作为运行期间的常驻快捷入口，不再承担首次可见性。
    await windowManager.show();
    await windowManager.focus();
  }

  LockScreenManager().setNavigatorKey(navigatorKey);
  runApp(const MyApp());
}

void _registerGlobalErrorHandlers() {
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    AppErrorLogger.instance.write(
      source: 'FlutterError',
      error: details.exception,
      stackTrace: details.stack,
    );
  };
  PlatformDispatcher.instance.onError = (error, stackTrace) {
    AppErrorLogger.instance.write(
      source: 'PlatformDispatcher',
      error: error,
      stackTrace: stackTrace,
    );
    return true;
  };
  ErrorWidget.builder =
      (_) =>
          AppErrorView(logPath: kIsWeb ? null : AppErrorLogger.defaultLogPath);
}

bool _restOverlayShown = false;

void _registerRestOverlay() {
  ReminderService().addListener(() {
    final service = ReminderService();
    final state = service.state;

    if ((state == 'micro_rest' || state == 'long_rest') &&
        !_restOverlayShown &&
        !service.shouldUseNativeFullscreen) {
      final ctx = navigatorKey.currentContext;
      if (ctx != null && ctx.mounted) {
        _restOverlayShown = true;
        showRestOverlay(ctx);
      }
    }
    if (state == 'idle' || state == 'working') {
      _restOverlayShown = false;
    }
  });
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WindowListener {
  final _themeSettings = ThemeSettings();
  bool _themeListenerAdded = false;

  @override
  void initState() {
    super.initState();
    if (!kIsWeb &&
        (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      windowManager.addListener(this);
    }
    _themeSettings.load().then((_) {
      fx_theme.setActivePalette(_themeSettings.palette);
      if (!mounted) return;
      _themeSettings.addListener(_onThemeChanged);
      _themeListenerAdded = true;
    });
  }

  void _onThemeChanged() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    if (_themeListenerAdded) {
      _themeSettings.removeListener(_onThemeChanged);
    }
    if (!kIsWeb &&
        (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      windowManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  void onWindowClose() async {
    if (!kIsWeb &&
        (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      final isPrevented = await windowManager.isPreventClose();
      if (isPrevented) {
        await windowManager.hide();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final fontFamily =
        _themeSettings.resolvedFontFamily.isEmpty
            ? null
            : _themeSettings.resolvedFontFamily;
    final isDark =
        _themeSettings.themeMode == ThemeMode.dark ||
        (_themeSettings.themeMode == ThemeMode.system &&
            MediaQuery.platformBrightnessOf(context) == Brightness.dark);

    return ShadTheme(
      data:
          isDark
              ? fx_theme.shadDarkTheme(fontFamily)
              : fx_theme.shadLightTheme(fontFamily),
      child: MaterialApp(
        title: kBrandDisplayName,
        navigatorKey: navigatorKey,
        debugShowCheckedModeBanner: false,
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: AppTheme.lightTheme(fontFamily: fontFamily),
        darkTheme: AppTheme.darkTheme(fontFamily: fontFamily),
        themeMode: _themeSettings.themeMode,
        builder: (context, child) {
          final appScale = _themeSettings.fontScale;
          final systemScale = MediaQuery.textScalerOf(context).scale(1);
          final effectiveScale =
              (systemScale * appScale).clamp(0.85, 2.0).toDouble();
          Widget content = child!;
          if (effectiveScale != systemScale) {
            content = MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(effectiveScale)),
              child: content,
            );
          }
          if (!kIsWeb && Platform.isWindows) {
            content = Column(
              children: [
                SizedBox(
                  height: kWindowCaptionHeight,
                  child: WindowCaption(
                    brightness: Theme.of(context).brightness,
                    backgroundColor: Theme.of(context).colorScheme.surface,
                    title: SizedBox(
                      width: 216,
                      child: Row(
                        children: [
                          const SlowlightLogo(size: 20),
                          const SizedBox(width: 8),
                          Text(
                            '所行映我 · Slowlight',
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Expanded(child: content),
              ],
            );
          }
          return FxNoticeHost(child: content);
        },
        home: const AuthGate(),
      ),
    );
  }
}

/// 全局认证状态广播 — login/logout 后触发 AuthGate 重新检查。
/// Data Mode 决定 Local 是否需要服务端认证；这个 notifier 只负责触发刷新。
final ValueNotifier<bool> authStateNotifier = ValueNotifier<bool>(false);

/// 认证网关：Local Mode 直接进入本地产品；Cloud Mode 才要求服务端登录。
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  bool _isLoading = true;
  bool _hasAccess = false;
  bool _pendingGitHubLogin = false;
  bool _authCheckFailed = false;
  int _authCheckGeneration = 0;

  @override
  void initState() {
    super.initState();
    authStateNotifier.addListener(_onAuthChanged);
    _checkAuth();
  }

  @override
  void dispose() {
    authStateNotifier.removeListener(_onAuthChanged);
    CloudChangeStream().stop();
    _authCheckGeneration++;
    super.dispose();
  }

  void _onAuthChanged() {
    unawaited(AppErrorLogger.instance.write(
      source: 'AuthGate',
      error: 'check.trigger reason=auth_notifier',
    ));
    _checkAuth();
  }

  Future<void> _checkAuth() async {
    final generation = ++_authCheckGeneration;
    CloudChangeStream().stop();
    // On explicit retry or auth-state changes, do not keep showing a stale
    // error/login/home screen while the identity result is still unknown.
    if (mounted && !_isLoading) {
      setState(() {
        _isLoading = true;
        _authCheckFailed = false;
      });
    }
    var hasAccess = false;
    var pendingGitHubLogin = false;
    var checkFailed = false;
    try {
      // Even if initialization failed before runApp(), the existing gate can
      // recover. Never assume DataModeManager's default mode is the real one.
      await DataModeManager().load();
      if (DataModeManager().isLocal) {
        CloudSyncCoordinator().stop();
        await AuthService.initLocalUser();
        hasAccess = true;
      } else {
        hasAccess = await AuthService.isLoggedIn();
        if (hasAccess) {
          try {
            ApiService.validateCloudEndpoint();
          } catch (_) {
            hasAccess = false;
          }
        }
        if (hasAccess) {
          try {
            await CloudSyncCoordinator().start();
            // 首次进入 Cloud 不阻塞页面；先处理离线意图，再 push/pull。
            unawaited(CloudSyncCoordinator().syncNow());
          } catch (_) {
            // Cloud Cache 初始化失败不应让一个有效的在线登录失效。
          }
        } else {
          CloudSyncCoordinator().stop();
        }
      }
      // Android 启动时先判断有没有未结束的 GitHub 授权。
      // Local Mode 不丢弃现有本地数据，只暂时展示可取消的登录恢复页。
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android &&
          (DataModeManager().isLocal || !hasAccess)) {
        try {
          pendingGitHubLogin = await GitHubSignIn.hasPendingAuthorization();
        } catch (_) {
          // 系统安全存储异常不应让本地数据或有效账号不可访问。
          pendingGitHubLogin = false;
        }
      }
    } catch (error) {
      checkFailed = true;
      unawaited(AppErrorLogger.instance.write(
        source: 'AuthGate',
        error: 'check.failed kind=${error.runtimeType}',
      ));
    }
    if (!mounted || generation != _authCheckGeneration) return;
    if (hasAccess && !checkFailed && !pendingGitHubLogin && DataModeManager().isCloud) {
      CloudChangeStream().start();
    }
    final mode = DataModeManager().isLocal ? 'local' : 'cloud';
    final outcome = checkFailed
        ? 'unknown'
        : hasAccess
            ? 'accepted'
            : 'login_required';
    unawaited(AppErrorLogger.instance.write(
      source: 'AuthGate',
      error: 'check.result mode=$mode outcome=$outcome',
    ));
    setState(() {
      _hasAccess = hasAccess;
      _pendingGitHubLogin = pendingGitHubLogin;
      _authCheckFailed = checkFailed;
      _isLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: FxCircularProgress()));
    }
    if (_authCheckFailed) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: FxEmptyState(
              icon: LucideIcons.triangleAlert,
              title: '身份状态检查失败',
              subtitle: '暂时无法读取登录状态，请重新尝试。',
              action: FxButton(
                label: '重试',
                variant: FxButtonVariant.secondary,
                onPressed: _checkAuth,
              ),
            ),
          ),
        ),
      );
    }
    return _pendingGitHubLogin || !_hasAccess
        ? LoginScreen(
            returnToLocalOnCancel: _pendingGitHubLogin &&
                _hasAccess &&
                DataModeManager().isLocal,
          )
        : const HomeScreen();
  }
}
