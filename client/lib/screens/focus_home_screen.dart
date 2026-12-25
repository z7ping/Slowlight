import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../brand.dart';
import '../main.dart' show authStateNotifier;
import '../models/habit.dart';
import '../models/habit_log.dart';
import '../models/record_draft.dart';
import '../models/reflection_entry.dart';
import '../models/task.dart';
import '../models/todo_list.dart';
import '../models/user.dart';
import '../navigation/home_navigation_state.dart';
import '../repositories/habit_repository.dart';
import '../repositories/record_repository.dart';
import '../services/app_error_logger.dart';
import '../services/auth_service.dart';
import '../services/cloud_api_service.dart';
import '../services/data_change_events.dart';
import '../services/data_mode_manager.dart';
import '../services/data_service.dart';
import '../services/local_api_service.dart';
import '../services/notification_service.dart';
import '../services/reminder_local.dart';
import '../services/reminder_service.dart';
import '../services/rest_fact_sync.dart';
import '../services/theme_settings.dart';
import '../services/tray_service.dart';
import '../theme/app_theme.dart';
import '../ui/fx.dart';
import '../ui/widgets/slowlight_logo.dart';
import '../widgets/command_palette_dialog.dart';
import '../widgets/dashboard/dashboard.dart';
import '../widgets/habit_checkin_flow.dart';
import '../widgets/record_dialogs.dart';
import '../widgets/reflection_composer.dart';
import '../widgets/sync_status_badge.dart';
import '../widgets/task_detail_sheet.dart';
import 'about_screen.dart';
import 'calendar_screen.dart';
import 'habit_tool_screen.dart';
import 'ideas_stream_screen.dart';
import 'list_manage_screen.dart';
import 'milestones_overview_screen.dart';
import 'plan_overview_screen.dart';
import 'pomodoro_screen.dart';
import 'quadrant_screen.dart';
import 'reminder_screen.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'stats_screen.dart';
import 'system_tag_screen.dart';
import 'task_tool_screen.dart';
import 'time_distribution_screen.dart';
import 'today_review_screen.dart';
import 'weekly_review_screen.dart';

/// 侧边栏只展示本机缓存的账号信息，不进行云端会话判定。
/// 读取侧栏、打开抽屉或进入账号页都不能触发 AuthGate 的登录重置。
/// 服务端资料、密码状态和 GitHub 绑定失败由账号页各自显示未知状态。
@visibleForTesting
Future<Map<String, String>> readCachedSidebarAccountSummary() async {
  if (DataModeManager().isLocal) {
    return {'name': '本地使用', 'status': '记录保存在本机'};
  }
  // Only read credentials; isLoggedIn() may refresh the access token and is
  // deliberately reserved for AuthGate / explicit mode switching.
  final token = await AuthService.getToken(source: 'sidebar');
  if (token == null || token.startsWith('local:')) {
    return {'name': '账号状态待确认', 'status': '请进入账号页检查'};
  }
  final User? user = await AuthService.getUser();
  if (user == null) {
    return {'name': '账号信息待确认', 'status': '请进入账号页检查'};
  }
  final method = await AuthService.getLastLoginMethod();
  return {
    'name': user.nickname.trim().isNotEmpty ? user.nickname.trim() : user.username,
    'status': method == 'github'
        ? '最近通过 GitHub 登录 · 云端'
        : '云端账号 · 本机资料',
  };
}

/// 所行映我（SlowLight）主壳层。
/// Windows 左侧 232px 常驻主栏（含 4+1 主线与底部护眼微胶囊、Ctrl+K 命令面板）；
/// Android 一致顶栏 + 底部 5 位底栏（今天 · 计划 · ＋ · 回顾 · 想法）+ 左向右滑出三段抽屉。
class FocusHomeScreen extends StatefulWidget {
  const FocusHomeScreen({super.key});

  @override
  State<FocusHomeScreen> createState() => _FocusHomeScreenState();
}

class _FocusHomeScreenState extends State<FocusHomeScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) &&
        _workspaceTransition.isAnimating) {
      _workspaceTransition.value = 1;
    }
  }

  HomeNavigationState _navigation = const HomeNavigationState.today();
  late final _workspaceTransition = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
    value: 1,
  );
  late final _workspaceOpacity = Tween<double>(begin: .86, end: 1)
      .chain(CurveTween(curve: Curves.easeOutCubic))
      .animate(_workspaceTransition);
  List<TodoList> _lists = const [];
  List<Task> _tasks = const [];
  List<Task> _allTasks = const [];
  List<Habit> _habits = const [];
  final Set<String> _coreLoading = {'清单', '任务', '习惯'};
  final Set<String> _coreErrors = {};
  final Set<String> _coreLoaded = {};
  final Set<int> _pendingHabitActions = {};
  final Set<int> _pendingTaskActions = {};
  int _loadVersion = 0;
  GlobalKey _workspaceKey = GlobalKey(debugLabel: '主工作区');
  GlobalKey<TaskToolScreenState> _taskToolKey = GlobalKey<TaskToolScreenState>();
  final GlobalKey<HabitToolScreenState> _habitToolKey =
      GlobalKey<HabitToolScreenState>();
  int _habitToolFilter = 0;
  int? _selectedTaskListId;
  final ValueNotifier<int> _listCreateRequest = ValueNotifier<int>(0);
  final ValueNotifier<int> _tagCreateRequest = ValueNotifier<int>(0);
  bool _navigating = false;
  bool _reviewOpened = false;
  bool _planOpened = false;
  bool _focusOpened = false;
  bool _ideasOpened = false;
  bool _tasksOpened = false;
  bool _quadrantOpened = false;
  bool _habitsOpened = false;
  bool _calendarOpened = false;
  bool _milestonesOpened = false;
  bool _statsOpened = false;
  int _quadrantActivation = 0;
  int _calendarActivation = 0;
  HomeNavigationState _mobileReturnTab = const HomeNavigationState.today();
  bool _organizeToolsExpanded = false;
  bool _openHabitEditorOnEnter = false;
  int? _searchFocusHabitId;
  ReflectionEntry? _searchFocusObservation;
  int _searchFocusObservationRequest = 0;
  late Future<Map<String, String>> _accountFuture;
  bool _shortcutModifierPressed = false;
  int _dashboardRefreshTick = 0;
  int _dashboardAccountEpoch = 0;
  final FocusNode _shortcutFocusNode = FocusNode(
    debugLabel: 'Slowlight global shortcuts',
  );
  final GlobalKey<ScaffoldState> _mobileScaffoldKey =
      GlobalKey<ScaffoldState>();
  final CalendarHeaderController _calendarHeaderController =
      CalendarHeaderController();
  bool _quickCaptureOpen = false;
  DateTime? _lastAndroidBackAt;
  Object? _exitNoticeId;
  DateTime _knownToday = DateUtils.dateOnly(DateTime.now());
  Timer? _nextDayTimer;
  Timer? _workspaceChangeTimer;
  StreamSubscription<DataChangeDomain>? _workspaceChanges;
  bool _workspaceChangePending = false, _workspaceChangeRunning = false;

  bool get _supportsDesktopEyeCare =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleNextDayRefresh();
    _accountFuture = _loadAccountDisplay();
    authStateNotifier.addListener(_resetWorkspace);
    DataModeManager().addListener(_resetWorkspace);
    ReminderService().addListener(_onReminderChanged);
    _workspaceChanges = DataChangeEvents().changes.listen((domain) {
      if (domain == DataChangeDomain.workspace ||
          domain == DataChangeDomain.sessions ||
          domain == DataChangeDomain.records) {
        _queueWorkspaceChange();
      }
    });
    ReminderLocal().actualRestRevision.addListener(_refreshRestFacts);
    RestFactSync().confirmedRevision.addListener(_refreshCloudRestFacts);
    _reload();
    NotificationService().checkAndScheduleReminders();
    TrayService().loadAfterLogin();
    TrayService().setQuickCaptureHandler(_openQuickCapture);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openPendingTask());
  }

  @override
  void dispose() {
    _nextDayTimer?.cancel();
    _workspaceChangeTimer?.cancel();
    unawaited(_workspaceChanges?.cancel());
    _workspaceTransition.dispose();
    WidgetsBinding.instance.removeObserver(this);
    authStateNotifier.removeListener(_resetWorkspace);
    DataModeManager().removeListener(_resetWorkspace);
    ReminderService().removeListener(_onReminderChanged);
    ReminderLocal().actualRestRevision.removeListener(_refreshRestFacts);
    RestFactSync().confirmedRevision.removeListener(_refreshCloudRestFacts);
    TrayService().setQuickCaptureHandler(null);
    _shortcutFocusNode.dispose();
    _calendarHeaderController.dispose();
    _listCreateRequest.dispose();
    _tagCreateRequest.dispose();
    super.dispose();
  }

  void _onReminderChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _refreshIfNewDay();
    _scheduleNextDayRefresh();
  }

  void _refreshIfNewDay() {
    final today = DateUtils.dateOnly(DateTime.now());
    if (DateUtils.isSameDay(_knownToday, today)) return;
    _knownToday = today;
    _reload();
  }

  void _scheduleNextDayRefresh() {
    _nextDayTimer?.cancel();
    final now = DateTime.now();
    final nextDay = DateTime(now.year, now.month, now.day + 1);
    _nextDayTimer = Timer(
      nextDay.difference(now) + const Duration(milliseconds: 100),
      () {
        if (!mounted) return;
        _refreshIfNewDay();
        _scheduleNextDayRefresh();
      },
    );
  }

  bool _handleKeyboardShortcut(KeyEvent event) {
    final key = event.logicalKey;
    final isModifier = key == LogicalKeyboardKey.controlLeft ||
        key == LogicalKeyboardKey.controlRight ||
        key == LogicalKeyboardKey.metaLeft ||
        key == LogicalKeyboardKey.metaRight;
    if (isModifier) {
      if (event is KeyDownEvent) _shortcutModifierPressed = true;
      if (event is KeyUpEvent) _shortcutModifierPressed = false;
      return false;
    }
    if (event is! KeyDownEvent || key != LogicalKeyboardKey.keyK) return false;
    final pressed = HardwareKeyboard.instance.logicalKeysPressed;
    final modifierPressed = _shortcutModifierPressed ||
        pressed.contains(LogicalKeyboardKey.controlLeft) ||
        pressed.contains(LogicalKeyboardKey.controlRight) ||
        pressed.contains(LogicalKeyboardKey.metaLeft) ||
        pressed.contains(LogicalKeyboardKey.metaRight);
    if (!modifierPressed || !mounted) return false;
    unawaited(_openCommandPalette());
    return true;
  }

  void _queueWorkspaceChange() {
    if (!mounted) return;
    _workspaceChangePending = true;
    _scheduleWorkspaceChange();
  }

  void _scheduleWorkspaceChange() {
    if (!mounted ||
        !_workspaceChangePending ||
        _workspaceChangeRunning ||
        _workspaceChangeTimer?.isActive == true) {
      return;
    }
    _workspaceChangeTimer = Timer(const Duration(milliseconds: 350), () {
      _workspaceChangeTimer = null;
      unawaited(_applyWorkspaceChange());
    });
  }

  Future<void> _applyWorkspaceChange() async {
    if (!mounted || !_workspaceChangePending || _workspaceChangeRunning) return;
    final task = _taskToolKey.currentState;
    final habit = _habitToolKey.currentState;
    if (_pendingTaskActions.isNotEmpty ||
        _pendingHabitActions.isNotEmpty ||
        task?.canRefreshFromChange == false ||
        habit?.canRefreshFromChange == false) {
      _scheduleWorkspaceChange();
      return;
    }
    _workspaceChangePending = false;
    _workspaceChangeRunning = true;
    final epoch = _dashboardAccountEpoch;
    final generation = DataModeManager().generation;
    try {
      await Future.wait([
        _reload(),
        if (task != null) task.refreshFromChange(),
        if (habit != null) habit.refreshFromChange(),
      ]);
      if (!mounted ||
          epoch != _dashboardAccountEpoch ||
          generation != DataModeManager().generation) {
        return;
      }
      setState(() {
        _calendarActivation++;
        _quadrantActivation++;
      });
    } catch (_) {
      // Each existing loader owns its error/confirmed-state UI.
    } finally {
      _workspaceChangeRunning = false;
      _scheduleWorkspaceChange();
    }
  }

  Future<void> _reload() async {
    _knownToday = DateUtils.dateOnly(DateTime.now());
    final version = ++_loadVersion;
    if (mounted) {
      setState(() {
        for (final name in ['清单', '任务', '习惯']) {
          if (_coreLoaded.contains(name)) {
            _coreLoading.remove(name);
          } else {
            _coreLoading.add(name);
          }
        }
        _coreErrors.clear();
      });
    }
    Future<void> load<T>(
      String name,
      Future<T> Function() read,
      void Function(T) apply,
    ) async {
      try {
        final value = await read();
        if (!mounted || version != _loadVersion) return;
        setState(() {
          apply(value);
          _coreLoaded.add(name);
          _coreErrors.remove(name);
        });
      } catch (_) {
        if (!mounted || version != _loadVersion) return;
        setState(() => _coreErrors.add(name));
      } finally {
        if (mounted && version == _loadVersion) {
          setState(() => _coreLoading.remove(name));
        }
      }
    }

    await Future.wait([
      load('清单', DataService().getLists, (value) => _lists = value),
      load('任务', DataService().getTodayTasks, (value) => _tasks = value),
      load('习惯', HabitRepository().getAll, (value) => _habits = value),
      DataService().getAllTasks().then((value) {
        if (mounted && version == _loadVersion) {
          setState(() => _allTasks = value);
        }
      }).catchError((_) {}),
    ]);
    if (mounted && version == _loadVersion) {
      setState(() => _dashboardRefreshTick++);
    }
  }

  Future<void> _openPendingTask() async {
    final taskId = NotificationService.pendingTaskId;
    if (taskId == null) return;
    NotificationService.pendingTaskId = null;
    Task? task;
    for (final item in _tasks) {
      if (item.id == taskId) {
        task = item;
        break;
      }
    }
    if (task == null) {
      await _reload();
      for (final item in _tasks) {
        if (item.id == taskId) {
          task = item;
          break;
        }
      }
    }
    if (task != null && mounted) _openTask(task);
  }

  Future<void> _openPrimary(HomePrimarySection section) async {
    await _navigate(_navigation.openPrimary(section));
    if (!mounted || _navigation.tool != null || _navigation.primary != section) {
      return;
    }
    if (_searchFocusObservation != null) {
      setState(() => _searchFocusObservation = null);
    }
  }

  Future<void> _navigate(HomeNavigationState next) async {
    if (_navigating) return;
    final previous = _navigation;
    if (previous.primary == next.primary && previous.tool == next.tool) {
      _dismissExitPrompt();
      if (next.isToday) _reload();
      return;
    }
    _navigating = true;
    try {
      if (previous.tool == HomeToolSection.tasks &&
          next.tool != HomeToolSection.tasks &&
          !await (_taskToolKey.currentState?.confirmLeaveTool() ??
              Future<bool>.value(true))) {
        return;
      }
      if (!mounted) return;
      _dismissExitPrompt();
      setState(() {
        _navigation = next;
        if (next.showsMobileBottomBar) _mobileReturnTab = next;
        if (next.isReview) _reviewOpened = true;
        if (next.isPlan) _planOpened = true;
        if (next.isFocus) _focusOpened = true;
        if (next.isIdeas) _ideasOpened = true;
        if (next.tool == HomeToolSection.tasks) _tasksOpened = true;
        if (next.tool == HomeToolSection.quadrant) {
          _quadrantOpened = true;
          _quadrantActivation++;
        }
        if (next.tool == HomeToolSection.habits) _habitsOpened = true;
        if (next.tool == HomeToolSection.calendar) {
          _calendarOpened = true;
          _calendarActivation++;
        }
        if (next.tool == HomeToolSection.milestones) _milestonesOpened = true;
        if (next.tool == HomeToolSection.stats) _statsOpened = true;
        _organizeToolsExpanded =
            next.tool != null && _isOrganizeTool(next.tool!);
      });
      if (SlowlightPlatformDensity.usesMobileTouchTargets &&
          !MediaQuery.disableAnimationsOf(context)) {
        _workspaceTransition.forward(from: 0);
      } else {
        _workspaceTransition.value = 1;
      }
      if (next.isToday && !previous.isToday) _reload();
    } finally {
      _navigating = false;
    }
  }

  bool _isOrganizeTool(HomeToolSection tool) => switch (tool) {
        HomeToolSection.lists || HomeToolSection.observationTags => true,
        _ => false,
      };

  Future<void> _openTool(HomeToolSection tool) =>
      _navigate(_navigation.openTool(tool));

  Future<void> _openTasksForList(int? listId) async {
    setState(() => _selectedTaskListId = listId);
    await _openTool(HomeToolSection.tasks);
    if (mounted && _navigation.tool == HomeToolSection.tasks) {
      _taskToolKey.currentState?.selectList(listId);
    }
  }

  void _navigateFromStats(StatsDestination destination) {
    switch (destination) {
      case StatsDestination.tasks:
        unawaited(_openTasksForList(null));
        break;
      case StatsDestination.habits:
        unawaited(_openTool(HomeToolSection.habits));
        break;
      case StatsDestination.focus:
        unawaited(_startFocus());
        break;
      case StatsDestination.review:
        unawaited(_openPrimary(HomePrimarySection.review));
        break;
      case StatsDestination.timeDistribution:
        unawaited(_openTool(HomeToolSection.timeDistribution));
        break;
    }
  }

  Future<void> _navigateFromTimeDistribution(
    TimeDistributionDestination destination,
  ) async {
    switch (destination) {
      case TimeDistributionDestination.focus:
        await _startFocus();
        break;
      case TimeDistributionDestination.tags:
        await _openTool(HomeToolSection.observationTags);
        break;
    }
  }

  Future<void> _createHabitFromToday() async {
    if (_navigating) return;
    final alreadyMounted = _habitToolKey.currentState != null;
    setState(() => _openHabitEditorOnEnter = !alreadyMounted);
    try {
      await _openTool(HomeToolSection.habits);
      if (alreadyMounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _navigation.tool == HomeToolSection.habits) {
            _habitToolKey.currentState?.createHabit();
          }
        });
      }
    } finally {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _openHabitEditorOnEnter = false);
      });
    }
  }

  Future<void> _closeTool() => _navigate(
        !ResponsiveLayout.isDesktopOrWider(context) &&
                !_navigation.showsMobileBottomBar
            ? _mobileReturnTab
            : _navigation.closeTool(),
      );

  void _openMobileDrawer() {
    _mobileScaffoldKey.currentState?.openDrawer();
  }

  void _dismissExitPrompt() {
    _lastAndroidBackAt = null;
    final id = _exitNoticeId;
    _exitNoticeId = null;
    if (mounted && id != null) {
      unawaited(FxNotice.dismiss(context, id));
    }
  }

  void _handleAndroidBack(bool didPop) {
    if (didPop) return;

    final scaffold = _mobileScaffoldKey.currentState;
    if (scaffold?.isDrawerOpen == true) {
      scaffold?.closeDrawer();
      return;
    }
    if (!_navigation.showsMobileBottomBar) {
      _closeTool();
      return;
    }

    final now = DateTime.now();
    final lastBackAt = _lastAndroidBackAt;
    if (lastBackAt == null ||
        now.difference(lastBackAt) > const Duration(seconds: 2)) {
      _dismissExitPrompt();
      _lastAndroidBackAt = now;
      _exitNoticeId = FxNotice.showContent(
        context,
        const Text('再按一次退出 $kBrandEnglishName'),
        duration: const Duration(seconds: 2),
      );
      return;
    }

    _dismissExitPrompt();
    SystemNavigator.pop();
  }

  Widget _androidBackScope(Widget child) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return child;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) => _handleAndroidBack(didPop),
      child: child,
    );
  }

  Future<void> _toggleTask(Task task) async {
    if (!_pendingTaskActions.add(task.id)) return;
    final wasCompleted = task.isCompleted;
    try {
      if (wasCompleted) {
        await DataService().uncompleteTask(task.id, null);
      } else {
        await DataService().completeTask(task.id, null);
      }
      await _reload();
      if (!mounted) return;
      FxNotice.showContent(
        context,
        Text(wasCompleted ? '已恢复待办' : '任务已完成'),
        variant: FxNoticeVariant.success,
        duration: wasCompleted || task.isRepeat
            ? const Duration(milliseconds: 2500)
            : const Duration(seconds: 8),
        placement: wasCompleted || task.isRepeat
            ? FxNoticePlacement.top
            : FxNoticePlacement.undo,
        action: wasCompleted || task.isRepeat
            ? null
            : FxNoticeAction(
                label: '撤销',
                onPressed: () => _undoTaskCompletion(task.id),
              ),
      );
    } catch (_) {
      _message('任务操作结果未确认，请核对任务状态');
    } finally {
      _pendingTaskActions.remove(task.id);
    }
  }

  Future<void> _undoTaskCompletion(int taskId) async {
    if (!_pendingTaskActions.add(taskId)) return;
    try {
      await DataService().uncompleteTask(taskId, null);
      await _reload();
      _message('已恢复待办');
    } catch (_) {
      _message('撤销结果未确认，请查看任务状态');
    } finally {
      _pendingTaskActions.remove(taskId);
    }
  }

  Future<void> _toggleHabit(Habit habit) =>
      _runHabitAction(habit, detailed: false);

  Future<void> _openDetailedHabitCheckin(Habit habit) =>
      _runHabitAction(habit, detailed: true);

  Future<bool> _habitActionScopeMatches({
    required int epoch,
    required int generation,
    required int? account,
  }) async {
    bool current() =>
        mounted &&
        epoch == _dashboardAccountEpoch &&
        generation == DataModeManager().generation &&
        (account == null
            ? DataModeManager().isLocal
            : DataModeManager().isCloud);
    if (!current()) return false;
    return (account == null ||
            await AuthService.captureCloudAccountId() == account) &&
        current();
  }

  Future<void> _runHabitAction(Habit habit, {required bool detailed}) async {
    if (habit.currentSlotCancelled) {
      _message('本次排期已取消，可在习惯详情恢复');
      return;
    }
    if (!_pendingHabitActions.add(habit.id)) return;
    setState(() {});
    final epoch = _dashboardAccountEpoch;
    final generation = DataModeManager().generation;
    final cloud = DataModeManager().isCloud;
    int? account;
    int? undoId;
    HabitRepository? repository;
    String? feedback;
    try {
      account = cloud ? await AuthService.captureCloudAccountId() : null;
      if (cloud && account == null) {
        _message('账号未确认，请重新加载后打卡');
        return;
      }
      Future<bool> scopeMatches() => _habitActionScopeMatches(
          epoch: epoch, generation: generation, account: account);
      if (!await scopeMatches()) return;
      final repo = HabitRepository(
        dataSource: cloud
            ? CloudApiService(
                habitEditorScope: (generation: generation, account: account),
              )
            : LocalApiService(),
      );
      repository = repo;
      if (habit.checkedToday &&
          !habit.allowsMultipleRecordsToday &&
          habit.canCheckIn != true) {
        if (detailed) {
          _message('今天已记录；请在习惯详情中查看');
          return;
        }
        final confirmed = await FxDialog.confirm(
          context: context,
          title: '取消打卡',
          content: '确定取消今天「${habit.name}」的打卡？连续天数将重新计算。',
          confirmText: '取消打卡',
        );
        if (confirmed != true || !await scopeMatches()) return;
        await repo.uncheckIn(habit.id);
        feedback = '已取消「${habit.name}」今天的记录';
      } else {
        var alreadyChecked = false;
        final saved = await recordHabit(
          context,
          habit: habit,
          detailed: detailed,
          submit: (value) async {
            if (!await scopeMatches()) throw StateError('账号或数据模式已变化');
            final clientKey = value['client_key'] as String;
            final confirmedDate = value['confirmed_off_schedule_date'] as String?;
            final receipt = await repo.checkIn(
              habit.id,
              date: confirmedDate,
              confirmedOffScheduleDate: confirmedDate,
              occurrenceKey: habit.scheduleRule.isNotEmpty &&
                      habit.allowsMultipleRecordsToday
                  ? 'event:$clientKey'
                  : null,
              durationMin: value['duration_min'] as int?,
              countValue: value['count_value'] as int?,
              occurredAt: value['occurred_at'] as String?,
              period: value['period'] as String?,
              note: value['note'] as String? ?? '',
              clientKey: clientKey,
            );
            undoId = HabitLog.undoLogId(
              receipt,
              habitId: habit.id,
              clientKey: clientKey,
            );
            alreadyChecked =
                receipt['already_checked'] == true && undoId == null;
          },
        );
        if (!saved) return;
        feedback = alreadyChecked
            ? '已有记录，请在习惯详情查看'
            : undoId == null
                ? '记录已提交，请在习惯详情核对'
                : '已记录「${habit.name}」';
      }
      if (!await scopeMatches()) return;
      await _reload();
      if (!await scopeMatches()) return;
    } catch (_) {
      if (mounted &&
          epoch == _dashboardAccountEpoch &&
          generation == DataModeManager().generation) {
        _message('操作结果未确认，请重新加载核对');
      }
      return;
    } finally {
      _pendingHabitActions.remove(habit.id);
      if (mounted) setState(() {});
    }

    final logId = undoId;
    final repo = repository;
    if (!mounted ||
        feedback == null ||
        repo == null ||
        !await _habitActionScopeMatches(
          epoch: epoch,
          generation: generation,
          account: account,
        )) {
      return;
    }
    if (logId == null) {
      _message(feedback);
      return;
    }
    final notice = FxNotice.capture(context);
    Object? noticeId;
    var consumed = false;
    noticeId = notice.showContent(
      Text(feedback),
      variant: FxNoticeVariant.success,
      placement: FxNoticePlacement.undo,
      action: FxNoticeAction(
        label: '撤销',
        onPressed: () {
          if (consumed || !mounted) return;
          if (_pendingHabitActions.contains(habit.id)) {
            _message('正在处理记录，请稍后重试撤销');
            return;
          }
          consumed = true;
          unawaited(notice.dismiss(noticeId));
          unawaited(
            _undoHabitRecord(
              repo,
              habit.id,
              logId,
              epoch: epoch,
              generation: generation,
              account: account,
            ),
          );
        },
      ),
    );
  }

  Future<void> _undoHabitRecord(
    HabitRepository repository,
    int habitId,
    int logId, {
    required int epoch,
    required int generation,
    required int? account,
  }) async {
    if (!mounted || !_pendingHabitActions.add(habitId)) return;
    setState(() {});
    Future<bool> scopeMatches() => _habitActionScopeMatches(
        epoch: epoch, generation: generation, account: account);
    try {
      if (!await scopeMatches()) {
        _message('账号或数据模式已变化，无法撤销旧记录');
        return;
      }
      await repository.deleteLog(habitId, logId);
      if (!await scopeMatches()) return;
      await _reload();
      if (await scopeMatches()) _message('已撤销本次记录');
    } catch (_) {
      if (await scopeMatches()) {
        await _reload();
        if (await scopeMatches()) _message('撤销结果未确认，请在习惯详情核对');
      }
    } finally {
      _pendingHabitActions.remove(habitId);
      if (mounted) setState(() {});
    }
  }

  void _openTask(Task task) {
    TaskDetailSheet.show(
      context,
      task: task,
      lists: _lists,
      onChanged: _reload,
    );
  }

  Future<void> _quickAdd() async {
    if (_quickCaptureOpen) return;
    _quickCaptureOpen = true;
    try {
      await TaskDetailSheet.showCreate(
        context,
        lists: _lists.isEmpty ? null : _lists,
        onChanged: _reload,
      );
    } finally {
      _quickCaptureOpen = false;
    }
  }

  /// 全局「＋ 记下」入口：轻量快速记下任务或想法，留在原地不打断当前页面。
  Future<void> _openQuickCapture() async {
    if (_quickCaptureOpen) return;
    _quickCaptureOpen = true;
    try {
      final outcome = await QuickCaptureModal.show(context, lists: _lists);
      if (!mounted || outcome == null) return;
      if (outcome == 'task') {
        await _reload();
        if (!mounted) return;
        FxNotice.showContent(
          context,
          const Text('已记入今天待办'),
          variant: FxNoticeVariant.success,
          action: FxNoticeAction(
            label: '去看看',
            onPressed: () => unawaited(_openTasksForList(null)),
          ),
        );
      } else if (outcome == 'idea') {
        await _reload();
        if (!mounted) return;
        FxNotice.showContent(
          context,
          const Text('已存为想法'),
          variant: FxNoticeVariant.success,
          action: FxNoticeAction(
            label: '去看看',
            onPressed: () => unawaited(_openPrimary(HomePrimarySection.ideas)),
          ),
        );
      } else if (outcome == 'detail_task') {
        await TaskDetailSheet.showCreate(
          context,
          lists: _lists.isEmpty ? null : _lists,
          onChanged: _reload,
        );
      } else if (outcome == 'record') {
        await _quickRecord();
      }
    } finally {
      _quickCaptureOpen = false;
    }
  }

  Future<void> _openCommandPalette() async {
    _dismissExitPrompt();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final result = await CommandPaletteDialog.show(
      context,
      isDesktop: _supportsDesktopEyeCare ||
          ResponsiveLayout.isDesktopOrWider(context),
      isDark: isDark,
    );
    if (!mounted || result == null) return;
    switch (result.action) {
      case CommandPaletteAction.openSearch:
        await _openSearch();
        break;
      case CommandPaletteAction.quickCapture:
        await _openQuickCapture();
        break;
      case CommandPaletteAction.openFocus:
        await _startFocus();
        break;
      case CommandPaletteAction.openEyeCare:
        await _showEyeCareDialog();
        break;
      case CommandPaletteAction.toggleTheme:
        await _toggleLightDarkTheme();
        break;
      case CommandPaletteAction.openSettings:
        await _openSettings();
        break;
      case CommandPaletteAction.openToday:
        await _openPrimary(HomePrimarySection.today);
        break;
      case CommandPaletteAction.openPlan:
        await _openPrimary(HomePrimarySection.plan);
        break;
      case CommandPaletteAction.openTasks:
        await _openTasksForList(null);
        break;
      case CommandPaletteAction.openHabits:
        await _openTool(HomeToolSection.habits);
        break;
      case CommandPaletteAction.openCalendar:
        await _openTool(HomeToolSection.calendar);
        break;
      case CommandPaletteAction.openReview:
        await _openPrimary(HomePrimarySection.review);
        break;
      case CommandPaletteAction.openMilestones:
        await _openTool(HomeToolSection.milestones);
        break;
      case CommandPaletteAction.openStats:
        await _openTool(HomeToolSection.stats);
        break;
      case CommandPaletteAction.openIdeas:
        await _openPrimary(HomePrimarySection.ideas);
        break;
    }
  }

  Future<void> _toggleLightDarkTheme() async {
    final currentlyDark = Theme.of(context).brightness == Brightness.dark;
    try {
      await ThemeSettings().setThemeMode(
        currentlyDark ? ThemeMode.light : ThemeMode.dark,
      );
    } catch (_) {
      _message('主题切换保存失败，请重试');
    }
  }

  Future<void> _openSettings({String? initialSection}) async {
    _dismissExitPrompt();
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => SettingsScreen(
          initialSection: initialSection ?? 'appearance',
          onRecordsChanged: _refreshRecordSurfaces,
        ),
      ),
    );
    if (mounted) _refreshAccount();
  }

  Future<void> _openSearchReflection(ReflectionEntry entry) async {
    await _navigate(_navigation.openPrimary(HomePrimarySection.review));
    if (!mounted || !_navigation.isReview) return;
    setState(() {
      _searchFocusObservation =
          entry.entryType == 'observation' ? entry : null;
      _searchFocusObservationRequest++;
    });
  }

  Future<void> _openSearch() {
    _dismissExitPrompt();
    return Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (searchContext) => SearchScreen(
          onRecordsChanged: () => _refreshRecordSurfaces(),
          onOpenHabit: (habit) {
            Navigator.of(searchContext).pop();
            if (!mounted) return;
            setState(() => _searchFocusHabitId = habit.id);
            unawaited(_openTool(HomeToolSection.habits));
          },
          onOpenReflection: (entry) {
            Navigator.of(searchContext).pop();
            unawaited(_openSearchReflection(entry));
          },
        ),
      ),
    );
  }

  Future<void> _quickRecord() async {
    if (!RecordRepository.available) {
      await _writeObservation();
      return;
    }
    final choice = await RecordDialogs.choose(context);
    if (!mounted || choice == null) return;
    if (choice == QuickRecordChoice.observation) {
      await _writeObservation();
      return;
    }
    final changed = await RecordDialogs.edit(
      context,
      choice == QuickRecordChoice.output
          ? RecordKind.output
          : RecordKind.summary,
    );
    if (mounted && changed) await _reload();
  }

  Future<void> _openRecord(RecordKind kind, int id) async {
    final changed = await RecordDialogs.detail(context, kind, id);
    if (mounted && changed) await _reload();
  }

  Future<void> _writeObservation() async {
    final saved = await ReflectionComposer.show(
      context,
      entryType: 'observation',
      prompt: '今天有什么值得留下的观察？',
      contextData: const {'source': 'today'},
    );
    if (saved) {
      _message('观察已保存');
      await _reload();
    }
  }

  Future<void> _startFocus() async {
    if (ResponsiveLayout.isDesktopOrWider(context)) {
      await _openPrimary(HomePrimarySection.focus);
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const PomodoroScreen()),
    );
    if (mounted) await _reload();
  }

  Future<void> _showEyeCareDialog() async {
    final action = await EyeCareStatusDialog.show(context, ReminderService());
    if (!mounted || action == null) return;
    if (action == 'page') {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => const ReminderScreen()),
      );
    } else if (action == 'settings') {
      await _openSettings(initialSection: 'rest');
    }
  }

  void _message(String text) {
    if (!mounted) return;
    FxNotice.showContent(context, Text(text));
  }

  int _pendingCountForList(int listId) {
    final source = _allTasks.isNotEmpty ? _allTasks : _tasks;
    return source
        .where((t) => t.listId == listId && !t.isCompleted && !t.isCancelled)
        .length;
  }

  @override
  Widget build(BuildContext context) {
    final desktop = ResponsiveLayout.isDesktopOrWider(context);
    final content = _buildWorkspace();

    if (desktop) {
      final theme = Theme.of(context);
      final isDark = theme.brightness == Brightness.dark;
      final sidebarBg = Color.lerp(
        theme.scaffoldBackgroundColor,
        theme.colorScheme.surface,
        isDark ? 0.45 : 0.55,
      );
      return _shortcutRegion(
        Scaffold(
          body: Row(
            children: [
              Container(
                width: 196,
                color: sidebarBg,
                child: _desktopSidebar(),
              ),
              FxSeparator.vertical(
                width: 1,
                color: theme.colorScheme.outlineVariant,
              ),
              Expanded(child: content),
            ],
          ),
        ),
      );
    }

    final theme = Theme.of(context);
    return _shortcutRegion(
      _androidBackScope(
        Scaffold(
          key: _mobileScaffoldKey,
          drawerEnableOpenDragGesture: true,
          drawerEdgeDragWidth: 72,
          onDrawerChanged: (isOpened) {
            if (isOpened) {
              _dismissExitPrompt();
              _refreshAccount();
            }
          },
          drawer: Drawer(
            width: MediaQuery.sizeOf(context).width * 0.78,
            shape: const RoundedRectangleBorder(),
            backgroundColor: theme.colorScheme.surface,
            child: SafeArea(child: _mobileDrawer()),
          ),
          appBar: AppBar(
            scrolledUnderElevation: 0,
            toolbarHeight: 48,
            titleSpacing: 8,
            title: _navigation.tool == HomeToolSection.calendar
                ? CalendarMonthTitle(controller: _calendarHeaderController)
                : Text(
                    _navigation.title,
                    style: SlowlightTypography.componentPageTitle(context),
                  ),
            leading: !_navigation.showsMobileBottomBar
                ? FxIconButton(
                    icon: LucideIcons.chevronLeft,
                    iconSize: 20,
                    tooltip: '返回',
                    onPressed: _closeTool,
                  )
                : FxIconButton(
                    icon: LucideIcons.menu,
                    iconSize: 20,
                    tooltip: '菜单',
                    onPressed: _openMobileDrawer,
                  ),
            actions: [
              if (_navigation.tool == HomeToolSection.calendar)
                CalendarHeaderActions(controller: _calendarHeaderController),
              if (_navigation.tool == HomeToolSection.lists ||
                  _navigation.tool == HomeToolSection.observationTags)
                FxButton(
                  label: '新建',
                  icon: LucideIcons.plus,
                  size: FxButtonSize.sm,
                  onPressed: () {
                    if (_navigation.tool == HomeToolSection.lists) {
                      _listCreateRequest.value++;
                    } else {
                      _tagCreateRequest.value++;
                    }
                  },
                ),
              if (_navigation.tool == HomeToolSection.habits)
                FxMenu<int>(
                  key: const ValueKey('habits.filter.menu'),
                  tooltip: '筛选习惯',
                  initialValue: _habitToolFilter,
                  constraints: const BoxConstraints(
                    minWidth: 190,
                    maxWidth: 190,
                  ),
                  onSelected: (value) {
                    setState(() => _habitToolFilter = value);
                    _habitToolKey.currentState?.setFilter(value);
                  },
                  itemBuilder: (_) => [
                    for (final option in const [
                      (0, '全部'),
                      (1, '今日未记录'),
                      (2, '今日有记录'),
                    ])
                      FxMenuItem<int>(
                        value: option.$1,
                        child: Row(
                          children: [
                            Expanded(child: Text(option.$2)),
                            if (_habitToolFilter == option.$1)
                              const Icon(LucideIcons.check, size: 17),
                          ],
                        ),
                      ),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Icon(
                      LucideIcons.listFilter,
                      size: SlowlightIconSize.md,
                      color: _habitToolFilter == 0
                          ? theme.colorScheme.onSurface
                          : theme.colorScheme.primary,
                    ),
                  ),
                ),
              if (_navigation.isToday)
                FxIconButton(
                  icon: LucideIcons.pencil,
                  iconSize: 18,
                  tooltip: '记录观察',
                  onPressed: _writeObservation,
                ),
              if (_navigation.tool != HomeToolSection.calendar) ...[
                FxIconButton(
                  key: const ValueKey('home.mobile.appbar.search'),
                  icon: LucideIcons.search,
                  iconSize: 18,
                  tooltip: '搜索',
                  onPressed: _openCommandPalette,
                ),
                FxIconButton(
                  key: const ValueKey('home.mobile.appbar.settings'),
                  icon: LucideIcons.settings,
                  iconSize: 18,
                  tooltip: '设置',
                  onPressed: _openSettings,
                ),
              ],
              const SizedBox(width: 4),
            ],
          ),
          body: Column(
            children: [
              _mobileSubNavigationBar(),
              Expanded(child: content),
            ],
          ),
          bottomNavigationBar: _navigation.showsMobileBottomBar
              ? _mobileBottomNavigation()
              : null,
        ),
      ),
    );
  }

  Widget _mobileSubNavigationBar() {
    if (_navigation.isPlanFamily &&
        _navigation.tool != HomeToolSection.quadrant) {
      final index = switch (_navigation.tool) {
        HomeToolSection.tasks => 1,
        HomeToolSection.habits => 2,
        HomeToolSection.calendar => 3,
        _ => 0,
      };
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          SlowlightSpacing.xxxl,
          SlowlightSpacing.xs,
          SlowlightSpacing.xxxl,
          SlowlightSpacing.md,
        ),
        child: FxSegmented(
          key: const ValueKey('home.mobile.plan_subnav'),
          labels: const ['重心', '任务', '习惯', '日历'],
          selectedIndex: index,
          backgroundColor: fxSubtleSurface(context),
          selectedColor: fxSurface(context),
          borderRadius: SlowlightRadius.md,
          onChanged: (next) {
            switch (next) {
              case 0:
                unawaited(_openPrimary(HomePrimarySection.plan));
                break;
              case 1:
                unawaited(_openTasksForList(_selectedTaskListId));
                break;
              case 2:
                unawaited(_openTool(HomeToolSection.habits));
                break;
              case 3:
                unawaited(_openTool(HomeToolSection.calendar));
                break;
            }
          },
        ),
      );
    }

    if (_navigation.isReviewFamily &&
        _navigation.tool != HomeToolSection.weeklyReview &&
        _navigation.tool != HomeToolSection.timeDistribution) {
      final index = switch (_navigation.tool) {
        HomeToolSection.milestones => 1,
        HomeToolSection.stats => 2,
        _ => 0,
      };
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          SlowlightSpacing.xxxl,
          SlowlightSpacing.xs,
          SlowlightSpacing.xxxl,
          SlowlightSpacing.md,
        ),
        child: FxSegmented(
          key: const ValueKey('home.mobile.review_subnav'),
          labels: const ['每周的信', '大事记', '数一数'],
          selectedIndex: index,
          backgroundColor: fxSubtleSurface(context),
          selectedColor: fxSurface(context),
          borderRadius: SlowlightRadius.md,
          onChanged: (next) {
            switch (next) {
              case 0:
                unawaited(_openPrimary(HomePrimarySection.review));
                break;
              case 1:
                unawaited(_openTool(HomeToolSection.milestones));
                break;
              case 2:
                unawaited(_openTool(HomeToolSection.stats));
                break;
            }
          },
        ),
      );
    }

    return const SizedBox.shrink();
  }

  Widget _shortcutRegion(Widget child) {
    return Focus(
      key: const ValueKey('global-search-shortcuts'),
      focusNode: _shortcutFocusNode,
      autofocus: true,
      onKeyEvent: (_, event) => _handleKeyboardShortcut(event)
          ? KeyEventResult.handled
          : KeyEventResult.ignored,
      child: child,
    );
  }

  Widget _mobileBottomNavigation() {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: Container(
        key: const ValueKey('home.bottom-nav'),
        height: SlowlightControlSize.mobileBottomNavigation,
        color: theme.colorScheme.surface,
        foregroundDecoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
        ),
        child: Row(
          children: [
            _mobileBottomNavigationItem(
              itemKey: const ValueKey('home.bottom-nav.today'),
              icon: LucideIcons.sun,
              label: '今天',
              selected: _navigation.isToday,
              onTap: () => _openPrimary(HomePrimarySection.today),
            ),
            _mobileBottomNavigationItem(
              itemKey: const ValueKey('home.bottom-nav.plan'),
              icon: LucideIcons.compass,
              label: '计划',
              selected: _navigation.isPlanFamily,
              onTap: () => _openPrimary(HomePrimarySection.plan),
            ),
            _mobileBottomAddSlot(),
            _mobileBottomNavigationItem(
              itemKey: const ValueKey('home.bottom-nav.review'),
              icon: LucideIcons.bookOpen,
              label: '回顾',
              selected: _navigation.isReviewFamily,
              onTap: () => _openPrimary(HomePrimarySection.review),
            ),
            _mobileBottomNavigationItem(
              itemKey: const ValueKey('home.bottom-nav.ideas'),
              icon: LucideIcons.lightbulb,
              label: '想法',
              selected: _navigation.isIdeas,
              onTap: () => _openPrimary(HomePrimarySection.ideas),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mobileBottomAddSlot() {
    final theme = Theme.of(context);
    return Expanded(
      child: Semantics(
        label: '记下',
        button: true,
        child: Center(
          child: FxTooltip(
            message: '记下',
            child: FxInkWell(
              key: const ValueKey('home.bottom-nav.add'),
              borderRadius: BorderRadius.circular(SlowlightRadius.lg),
              onTap: _openQuickCapture,
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary,
                  borderRadius: BorderRadius.circular(SlowlightRadius.lg),
                ),
                alignment: Alignment.center,
                child: Icon(
                  LucideIcons.plus,
                  size: SlowlightIconSize.lg,
                  color: theme.colorScheme.onPrimary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _mobileBottomNavigationItem({
    required Key itemKey,
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final color = selected
        ? AppTheme.amberAccent(theme.brightness)
        : theme.colorScheme.onSurfaceVariant;
    return Expanded(
      child: Semantics(
        label: label,
        button: true,
        selected: selected,
        child: FxInkWell(
          key: itemKey,
          onTap: onTap,
          child: SizedBox(
            height: SlowlightControlSize.mobileBottomNavigation,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: SlowlightIconSize.lg, color: color),
                const SizedBox(height: 2),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: SlowlightTypography.caption(context).copyWith(
                        color: color,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWorkspace() {
    final tool = _navigation.tool;
    final int index;
    if (tool != null) {
      index = switch (tool) {
        HomeToolSection.tasks => 5,
        HomeToolSection.quadrant => 6,
        HomeToolSection.habits => 7,
        HomeToolSection.calendar => 8,
        HomeToolSection.milestones => 9,
        HomeToolSection.stats => 10,
        _ => 11,
      };
    } else {
      index = switch (_navigation.primary) {
        HomePrimarySection.today => 0,
        HomePrimarySection.review => 1,
        HomePrimarySection.plan => 2,
        HomePrimarySection.focus => 3,
        HomePrimarySection.ideas => 4,
      };
    }

    final otherTool = tool != null &&
        tool != HomeToolSection.tasks &&
        tool != HomeToolSection.quadrant &&
        tool != HomeToolSection.habits &&
        tool != HomeToolSection.calendar &&
        tool != HomeToolSection.milestones &&
        tool != HomeToolSection.stats;

    final workspace = IndexedStack(
      key: _workspaceKey,
      index: index,
      children: [
        _buildTodayDashboard(),
        _reviewOpened
            ? TodayReviewScreen(
                periodWorkspace: true,
                active: _navigation.isReview,
                refreshTick: _dashboardRefreshTick,
                onRecordsChanged: _refreshRecordSurfaces,
                focusObservation: _searchFocusObservation,
                focusRequestId: _searchFocusObservationRequest,
                onStatsNavigate: _navigateFromStats,
                onTimeDistributionNavigate: _navigateFromTimeDistribution,
              )
            : const SizedBox.shrink(),
        _planOpened
            ? PlanOverviewScreen(
                tasks: _tasks,
                habits: _habits,
                loading: _coreLoading.contains('任务') ||
                    _coreLoading.contains('习惯'),
                hasError: _coreErrors.contains('任务') ||
                    _coreErrors.contains('习惯'),
                onRetry: _reload,
                onOpenTasks: () => unawaited(_openTasksForList(null)),
                onOpenQuadrant: () => unawaited(_openTool(HomeToolSection.quadrant)),
                onOpenHabits: () => unawaited(_openTool(HomeToolSection.habits)),
                onOpenCalendar: () => unawaited(_openTool(HomeToolSection.calendar)),
                onCreateTask: () => unawaited(_quickAdd()),
                onCreateHabit: () => unawaited(_createHabitFromToday()),
              )
            : const SizedBox.shrink(),
        _focusOpened ? const PomodoroScreen() : const SizedBox.shrink(),
        _ideasOpened
            ? IdeasStreamScreen(
                refreshTick: _dashboardRefreshTick,
                lists: _lists,
                onChanged: _reload,
              )
            : const SizedBox.shrink(),
        _tasksOpened
            ? TaskToolScreen(
                key: _taskToolKey,
                initialListId: _selectedTaskListId,
              )
            : const SizedBox.shrink(),
        _quadrantOpened
            ? QuadrantScreen(refreshTick: _quadrantActivation)
            : const SizedBox.shrink(),
        _habitsOpened
            ? _buildToolContent(HomeToolSection.habits)
            : const SizedBox.shrink(),
        _calendarOpened ? _calendarContent() : const SizedBox.shrink(),
        _milestonesOpened
            ? MilestonesOverviewScreen(
                refreshTick: _dashboardRefreshTick,
                onChanged: _reload,
              )
            : const SizedBox.shrink(),
        _statsOpened
            ? StatsScreen(
                onNavigate: _navigateFromStats,
                refreshTick: _dashboardRefreshTick,
              )
            : const SizedBox.shrink(),
        otherTool ? _buildToolContent(tool) : const SizedBox.shrink(),
      ],
    );
    return FadeTransition(
      key: const ValueKey('home.workspace.transition'),
      opacity: MediaQuery.disableAnimationsOf(context)
          ? const AlwaysStoppedAnimation(1.0)
          : _workspaceOpacity,
      child: workspace,
    );
  }

  Widget _buildTodayDashboard() => DashboardBody(
        key: ValueKey('today.account.$_dashboardAccountEpoch'),
        tasks: _tasks,
        tasksLoading: _coreLoading.contains('任务'),
        habitsLoading: _coreLoading.contains('习惯'),
        tasksError: _coreErrors.contains('任务'),
        habitsError: _coreErrors.contains('习惯'),
        listsError: _coreErrors.contains('清单'),
        habits: _habits,
        refreshTick: _dashboardRefreshTick,
        onTaskTap: _openTask,
        onTaskToggle: _toggleTask,
        onTaskSwipeComplete: _toggleTask,
        pendingHabitIds: _pendingHabitActions,
        onHabitToggle: _toggleHabit,
        onHabitLongPress: _openDetailedHabitCheckin,
        onOpenCloudSync: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => SettingsScreen(
              initialSection: 'data',
              onRecordsChanged: _refreshRecordSurfaces,
            ),
          ),
        ).then((_) => _refreshAccount()),
        onViewAllTasks: () => _openTasksForList(null),
        onViewAllHabits: () => _openTool(HomeToolSection.habits),
        onCreateHabit: _createHabitFromToday,
        onViewReview: () => _openPrimary(HomePrimarySection.review),
        onResponseSaved: _refreshRecordSurfaces,
        onQuickAdd: _quickAdd,
        onWriteObservation: _quickRecord,
        recordsEnabled: RecordRepository.available,
        knowledgeEnabled: true,
        restFactsEnabled: RecordRepository.available,
        onRecordTap: _openRecord,
        onStartFocus: _startFocus,
        onRefresh: _reload,
      );

  void _refreshRestFacts() {
    if (DataModeManager().isLocal) _refreshRecordSurfaces();
  }

  void _refreshCloudRestFacts() {
    if (DataModeManager().isCloud && RecordRepository.available) {
      _refreshRecordSurfaces();
    }
  }

  void _refreshRecordSurfaces({bool calendar = true}) {
    if (mounted) {
      setState(() {
        _dashboardRefreshTick++;
        if (calendar) _calendarActivation++;
      });
    }
  }

  Widget _calendarContent() => CalendarScreen(
        onRecordsChanged: () => _refreshRecordSurfaces(calendar: false),
        headerController: _calendarHeaderController,
        headerInAppBar: !ResponsiveLayout.isDesktopOrWider(context),
        refreshTick: _calendarActivation,
      );

  Widget _buildToolContent(HomeToolSection tool) => switch (tool) {
        HomeToolSection.tasks => TaskToolScreen(
            key: _taskToolKey,
            initialListId: _selectedTaskListId,
          ),
        HomeToolSection.habits => HabitToolScreen(
            key: _habitToolKey,
            initialFilter: _habitToolFilter,
            titleProvidedByShell: true,
            createOnOpen: _openHabitEditorOnEnter,
            focusHabitId: _searchFocusHabitId,
          ),
        HomeToolSection.quadrant => const QuadrantScreen(),
        HomeToolSection.calendar => _calendarContent(),
        HomeToolSection.lists => ListManageScreen(
            refreshTick: _dashboardRefreshTick,
            createRequest: ResponsiveLayout.isDesktopOrWider(context)
                ? null
                : _listCreateRequest,
          ),
        HomeToolSection.observationTags => SystemTagScreen(
            refreshTick: _dashboardRefreshTick,
            createRequest: ResponsiveLayout.isDesktopOrWider(context)
                ? null
                : _tagCreateRequest,
          ),
        HomeToolSection.stats => StatsScreen(
            onNavigate: _navigateFromStats,
            refreshTick: _dashboardRefreshTick,
          ),
        HomeToolSection.weeklyReview =>
          WeeklyReviewScreen(refreshTick: _dashboardRefreshTick),
        HomeToolSection.timeDistribution => TimeDistributionScreen(
            refreshTick: _dashboardRefreshTick,
            titleProvidedByShell: !ResponsiveLayout.isDesktopOrWider(context),
            onNavigate: _navigateFromTimeDistribution,
          ),
        HomeToolSection.milestones => MilestonesOverviewScreen(
            refreshTick: _dashboardRefreshTick,
            onChanged: _reload,
          ),
      };

  Future<Map<String, String>> _loadAccountDisplay() =>
      readCachedSidebarAccountSummary();

  void _refreshAccount() {
    if (mounted) {
      setState(() {
        _accountFuture = _loadAccountDisplay();
      });
    }
  }

  void _resetWorkspace() {
    if (!mounted) return;
    _workspaceChangeTimer?.cancel();
    _workspaceChangeTimer = null;
    _workspaceChangePending = false;
    setState(() {
      _accountFuture = _loadAccountDisplay();
      _dashboardAccountEpoch++;
      _workspaceKey = GlobalKey(debugLabel: '主工作区');
      _taskToolKey = GlobalKey<TaskToolScreenState>();
      _reviewOpened = _navigation.isReview;
      _planOpened = _navigation.isPlan;
      _focusOpened = _navigation.isFocus;
      _ideasOpened = _navigation.isIdeas;
      _tasksOpened = _navigation.tool == HomeToolSection.tasks;
      _quadrantOpened = _navigation.tool == HomeToolSection.quadrant;
      _habitsOpened = _navigation.tool == HomeToolSection.habits;
      _calendarOpened = _navigation.tool == HomeToolSection.calendar;
      _milestonesOpened = _navigation.tool == HomeToolSection.milestones;
      _statsOpened = _navigation.tool == HomeToolSection.stats;
      _selectedTaskListId = null;
      _quadrantActivation = 0;
      _calendarActivation = 0;
      _mobileReturnTab = _navigation.showsMobileBottomBar
          ? _navigation
          : HomeNavigationState(primary: _navigation.primary);
      _searchFocusObservation = null;
      _searchFocusObservationRequest = 0;
      _lists = const [];
      _tasks = const [];
      _allTasks = const [];
      _habits = const [];
      _coreLoaded.clear();
      _coreLoading.addAll(['清单', '任务', '习惯']);
      _coreErrors.clear();
    });
    _reload();
  }

  Widget _accountEntry(void Function(Widget) openPage) {
    final theme = Theme.of(context);
    return FutureBuilder<Map<String, String>>(
      future: _accountFuture,
      builder: (context, snapshot) {
        final data = snapshot.data ??
            (snapshot.hasError
                ? {'name': '账号状态暂不可用', 'status': '点击查看'}
                : null);
        return FxInkWell(
          key: const ValueKey('home.account_entry'),
          onTap: () {
            unawaited(
              AppErrorLogger.instance.write(
                source: 'AuthNavigation',
                error: 'account_entry.opened',
              ),
            );
            openPage(
              SettingsScreen(
                initialSection: 'account',
                onRecordsChanged: _refreshRecordSurfaces,
              ),
            );
          },
          borderRadius: BorderRadius.circular(SlowlightRadius.md),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Row(
                children: [
                  Icon(
                    LucideIcons.userRound,
                    size: 20,
                    color: AppTheme.navigationText(theme.brightness),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          data?['name'] ?? '读取账号中…',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SlowlightTypography.secondary(context).copyWith(
                            fontWeight: FontWeight.w600,
                            color: AppTheme.navigationText(theme.brightness),
                          ),
                        ),
                        Text(
                          data?['status'] ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SlowlightTypography.caption(context).copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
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
        );
      },
    );
  }

  Widget _desktopSidebar() {
    final theme = Theme.of(context);
    void openPage(Widget page) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => page))
          .then((_) => _refreshAccount());
    }

    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 16, 12, 12),
            child: Row(
              children: [
                const SlowlightLogo(size: 28),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        kBrandDisplayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SlowlightTypography.body(context).copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        kBrandEnglishName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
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
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: FxButton(
              key: const ValueKey('home.sidebar.quick_add'),
              label: '记下',
              icon: LucideIcons.plus,
              expanded: true,
              onPressed: _openQuickCapture,
            ),
          ),
          Expanded(
            child: ListView(
              key: const ValueKey('home.sidebar.scroll'),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              children: [
                _navItem(
                  icon: LucideIcons.sun,
                  label: '今天',
                  selected: _navigation.isToday,
                  onTap: () => unawaited(_openPrimary(HomePrimarySection.today)),
                ),
                _navItem(
                  icon: LucideIcons.compass,
                  label: '计划',
                  selected: _navigation.isPlan,
                  onTap: () => unawaited(_openPrimary(HomePrimarySection.plan)),
                ),
                _navItem(
                  icon: LucideIcons.listTodo,
                  label: '任务',
                  indented: true,
                  selected: _navigation.tool == HomeToolSection.tasks,
                  onTap: () => unawaited(_openTasksForList(null)),
                ),
                _navItem(
                  icon: LucideIcons.repeat,
                  label: '习惯',
                  indented: true,
                  selected: _navigation.tool == HomeToolSection.habits,
                  onTap: () => unawaited(_openTool(HomeToolSection.habits)),
                ),
                _navItem(
                  icon: LucideIcons.calendarDays,
                  label: '日历',
                  indented: true,
                  selected: _navigation.tool == HomeToolSection.calendar,
                  onTap: () => unawaited(_openTool(HomeToolSection.calendar)),
                ),
                _navItem(
                  icon: LucideIcons.layoutGrid,
                  label: '四象限',
                  indented: true,
                  selected: _navigation.tool == HomeToolSection.quadrant,
                  onTap: () => unawaited(_openTool(HomeToolSection.quadrant)),
                ),
                _navItem(
                  icon: LucideIcons.timer,
                  label: '专注',
                  selected: _navigation.isFocus,
                  onTap: () => unawaited(_openPrimary(HomePrimarySection.focus)),
                ),
                _navItem(
                  icon: LucideIcons.bookOpen,
                  label: '回顾',
                  selected: _navigation.isReview,
                  onTap: () => unawaited(_openPrimary(HomePrimarySection.review)),
                ),
                _navItem(
                  icon: LucideIcons.flag,
                  label: '大事记',
                  indented: true,
                  selected: _navigation.tool == HomeToolSection.milestones,
                  onTap: () => unawaited(_openTool(HomeToolSection.milestones)),
                ),
                _navItem(
                  icon: LucideIcons.chartColumn,
                  label: '数一数',
                  indented: true,
                  selected: _navigation.tool == HomeToolSection.stats,
                  onTap: () => unawaited(_openTool(HomeToolSection.stats)),
                ),
                _navItem(
                  icon: LucideIcons.lightbulb,
                  label: '想法',
                  selected: _navigation.isIdeas,
                  onTap: () => unawaited(_openPrimary(HomePrimarySection.ideas)),
                ),
                const SizedBox(height: SlowlightSpacing.xs),
                _organizeToolsToggle(),
                if (_organizeToolsExpanded) ...[
                  _navItem(
                    icon: LucideIcons.folder,
                    label: '清单',
                    indented: true,
                    selected: _navigation.tool == HomeToolSection.lists,
                    onTap: () => unawaited(_openTool(HomeToolSection.lists)),
                  ),
                  _navItem(
                    icon: LucideIcons.tag,
                    label: '观察标签',
                    indented: true,
                    selected:
                        _navigation.tool == HomeToolSection.observationTags,
                    onTap: () =>
                        unawaited(_openTool(HomeToolSection.observationTags)),
                  ),
                ],
              ],
            ),
          ),
          FxSeparator.horizontal(
            height: 1,
            color: theme.colorScheme.outlineVariant,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_supportsDesktopEyeCare) ...[
                  _eyeCareCapsule(),
                  const SizedBox(height: SlowlightSpacing.md),
                ],
                _searchEntry(
                  showShortcut: true,
                  onTap: () => unawaited(_openCommandPalette()),
                ),
                const SizedBox(height: SlowlightSpacing.xs),
                Row(
                  children: [
                    Expanded(
                      child: _navItem(
                        icon: LucideIcons.settings,
                        label: '设置',
                        onTap: () => openPage(
                          SettingsScreen(
                            onRecordsChanged: _refreshRecordSurfaces,
                          ),
                        ),
                      ),
                    ),
                    FxIconButton(
                      icon: LucideIcons.circleHelp,
                      iconSize: 18,
                      tooltip: '关于',
                      onPressed: () => openPage(const AboutScreen()),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _eyeCareCapsule() {
    final theme = Theme.of(context);
    final service = ReminderService();
    final active = !(service.paused || service.state == 'idle');
    final amber = SlowlightSemanticColor.amber(theme.brightness);
    return FxInkWell(
      key: const ValueKey('home.sidebar.eye_care'),
      borderRadius: BorderRadius.circular(SlowlightRadius.lg),
      onTap: () => unawaited(_showEyeCareDialog()),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: SlowlightSpacing.xl,
          vertical: SlowlightSpacing.md,
        ),
        decoration: BoxDecoration(
          color: fxSurface(context),
          border: Border.all(color: fxBorder(context)),
          borderRadius: BorderRadius.circular(SlowlightRadius.lg),
        ),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: active ? amber : theme.colorScheme.onSurfaceVariant,
                shape: BoxShape.circle,
                boxShadow: active
                    ? [
                        BoxShadow(
                          color: amber.withValues(alpha: 0.28),
                          spreadRadius: 3,
                        ),
                      ]
                    : null,
              ),
            ),
            const SizedBox(width: SlowlightSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '护眼守护',
                    style: SlowlightTypography.caption(context).copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                  Text(
                    EyeCareStatusDialog.subtitle(service),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SlowlightTypography.tabular(
                      SlowlightTypography.caption(context).copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              LucideIcons.chevronRight,
              size: SlowlightIconSize.xs,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  /// Android 左向右滑出三段实用抽屉：
  /// 1) 品牌 + 账号与同步卡片
  /// 2) 快捷视图（专注与节奏、四象限、日历、大事记与成果、数一数、清单/标签管理）
  /// 3) 我的清单（实时未完成计数，直达对应清单任务）+ 底部搜索/设置/浅暗主题切换
  Widget _mobileDrawer() {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    void selectPrimary(HomePrimarySection section) {
      Navigator.pop(context);
      unawaited(_openPrimary(section));
    }

    void selectTool(HomeToolSection tool) {
      Navigator.pop(context);
      unawaited(_openTool(tool));
    }

    void openPage(Widget page) {
      Navigator.pop(context);
      Navigator.push(context, MaterialPageRoute(builder: (_) => page))
          .then((_) => _refreshAccount());
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 6),
          child: Row(
            children: [
              const SlowlightLogo(size: 28),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  kBrandFullName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              FxIconButton(
                icon: LucideIcons.x,
                iconSize: 20,
                tooltip: '关闭',
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _accountEntry(openPage),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                child: SyncStatusBadge(showHealthy: true, showLocal: true),
              ),
            ],
          ),
        ),
        FxSeparator.horizontal(
          height: 1,
          color: theme.colorScheme.outlineVariant,
        ),
        Expanded(
          child: ListView(
            key: const ValueKey('home.mobile.drawer.scroll'),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            children: [
              _navSectionLabel('快捷视图'),
              _navItem(
                icon: LucideIcons.timer,
                label: '专注与节奏',
                onTap: () => openPage(const PomodoroScreen()),
              ),
              _navItem(
                icon: LucideIcons.layoutGrid,
                label: '四象限',
                selected: _navigation.tool == HomeToolSection.quadrant,
                onTap: () => selectTool(HomeToolSection.quadrant),
              ),
              _navItem(
                icon: LucideIcons.repeat,
                label: '习惯',
                selected: _navigation.tool == HomeToolSection.habits,
                onTap: () => selectTool(HomeToolSection.habits),
              ),
              _navItem(
                icon: LucideIcons.calendarDays,
                label: '日历',
                selected: _navigation.tool == HomeToolSection.calendar,
                onTap: () => selectTool(HomeToolSection.calendar),
              ),
              _navItem(
                icon: LucideIcons.flag,
                label: '大事记与成果',
                selected: _navigation.tool == HomeToolSection.milestones,
                onTap: () => selectTool(HomeToolSection.milestones),
              ),
              _navItem(
                icon: LucideIcons.chartColumn,
                label: '数一数',
                selected: _navigation.tool == HomeToolSection.stats,
                onTap: () => selectTool(HomeToolSection.stats),
              ),
              _navSectionLabel('我的清单'),
              if (_lists.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Text(
                    _coreLoading.contains('清单') ? '读取清单中…' : '暂无自定义清单',
                    style: SlowlightTypography.caption(context).copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                for (final list in _lists)
                  _navItem(
                    key: ValueKey('home.drawer.list.${list.id}'),
                    icon: list.isInbox ? LucideIcons.inbox : LucideIcons.folder,
                    label: list.name,
                    trailingText: '${_pendingCountForList(list.id)}',
                    selected: _navigation.tool == HomeToolSection.tasks &&
                        _selectedTaskListId == list.id,
                    onTap: () {
                      Navigator.pop(context);
                      unawaited(_openTasksForList(list.id));
                    },
                  ),
              _navSectionLabel('整理'),
              _navItem(
                icon: LucideIcons.folder,
                label: '清单管理',
                selected: _navigation.tool == HomeToolSection.lists,
                onTap: () => selectTool(HomeToolSection.lists),
              ),
              _navItem(
                icon: LucideIcons.tag,
                label: '标签管理',
                selected: _navigation.tool == HomeToolSection.observationTags,
                onTap: () => selectTool(HomeToolSection.observationTags),
              ),
              _navItem(
                icon: LucideIcons.sun,
                label: '今天',
                selected: _navigation.isToday,
                onTap: () => selectPrimary(HomePrimarySection.today),
              ),
            ],
          ),
        ),
        FxSeparator.horizontal(
          height: 1,
          color: theme.colorScheme.outlineVariant,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _navItem(
                icon: LucideIcons.search,
                label: '搜索',
                onTap: () {
                  Navigator.pop(context);
                  unawaited(_openSearch());
                },
              ),
              Row(
                children: [
                  Expanded(
                    child: _navItem(
                      icon: LucideIcons.settings,
                      label: '设置',
                      onTap: () => openPage(
                        SettingsScreen(
                          onRecordsChanged: _refreshRecordSurfaces,
                        ),
                      ),
                    ),
                  ),
                  FxIconButton(
                    key: const ValueKey('home.drawer.theme_toggle'),
                    icon: isDark ? LucideIcons.sun : LucideIcons.moon,
                    iconSize: 18,
                    tooltip: isDark ? '切换浅色' : '切换深色',
                    onPressed: _toggleLightDarkTheme,
                  ),
                  FxIconButton(
                    icon: LucideIcons.circleHelp,
                    iconSize: 18,
                    tooltip: '关于',
                    onPressed: () => openPage(const AboutScreen()),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _organizeToolsToggle() {
    final theme = Theme.of(context);
    return FxInkWell(
      borderRadius: BorderRadius.circular(SlowlightRadius.md),
      onTap: () =>
          setState(() => _organizeToolsExpanded = !_organizeToolsExpanded),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '组织工具',
                  style: SlowlightTypography.caption(context).copyWith(
                    color: AppTheme.navigationGroup(theme.brightness),
                  ),
                ),
              ),
              Icon(
                _organizeToolsExpanded
                    ? LucideIcons.chevronUp
                    : LucideIcons.chevronDown,
                size: 18,
                color: AppTheme.navigationGroup(theme.brightness),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _searchEntry({
    required bool showShortcut,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return Material(
      color: Colors.transparent,
      child: FxInkWell(
        key: const ValueKey('home.sidebar.search'),
        borderRadius: BorderRadius.circular(SlowlightRadius.md),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerLowest,
            border: Border.all(color: theme.colorScheme.outlineVariant),
            borderRadius: BorderRadius.circular(SlowlightRadius.md),
          ),
          child: Row(
            children: [
              Icon(
                LucideIcons.search,
                size: 16,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  '搜索',
                  style: SlowlightTypography.secondary(context).copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (showShortcut)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surface,
                    border: Border.all(color: theme.colorScheme.outlineVariant),
                    borderRadius: BorderRadius.circular(SlowlightRadius.sm),
                  ),
                  child: Text(
                    'Ctrl K',
                    style: SlowlightTypography.caption(context).copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _navSectionLabel(String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 14, 10, 5),
      child: Text(
        label,
        style: SlowlightTypography.caption(context).copyWith(
          fontWeight: FontWeight.w600,
          color: AppTheme.navigationGroup(Theme.of(context).brightness),
        ),
      ),
    );
  }

  Widget _navItem({
    Key? key,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool selected = false,
    bool indented = false,
    String? trailingText,
  }) {
    final theme = Theme.of(context);
    final foreground = selected
        ? theme.colorScheme.onSurface
        : AppTheme.navigationText(theme.brightness);
    return FxListTile(
      key: key,
      minTileHeight: 44,
      dense: true,
      contentPadding: EdgeInsets.only(
        left: indented ? 24 : 10,
        right: 10,
      ),
      leading: Icon(icon, size: indented ? 16 : 18),
      title: Text(
        label,
        style: SlowlightTypography.secondary(context).copyWith(
          color: foreground,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
      trailing: trailingText == null
          ? null
          : Text(
              trailingText,
              style: SlowlightTypography.tabular(
                SlowlightTypography.caption(context).copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
      selected: selected,
      selectedColor: theme.colorScheme.onSurface,
      selectedTileColor: AppTheme.navigationSelectedBackground(theme.brightness),
      iconColor: foreground,
      textColor: foreground,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SlowlightRadius.md),
      ),
      onTap: onTap,
    );
  }
}
