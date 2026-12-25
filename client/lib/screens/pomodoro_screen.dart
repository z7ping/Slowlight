import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/task.dart';
import '../models/pomodoro_cycle_progress.dart';
import '../repositories/reflection_repository.dart';
import '../repositories/session_repository.dart';
import '../repositories/tag_links_repository.dart';
import '../services/data_service.dart';
import '../services/auth_service.dart';
import '../services/data_mode_manager.dart';
import '../services/data_change_events.dart';
import '../theme/app_theme.dart';
import '../ui/fx.dart';
import '../widgets/system_tag_picker.dart';

class PomodoroScreen extends StatefulWidget {
  const PomodoroScreen({super.key, this.sessionRepository,
    this.initialTask, this.initialTaskGeneration, this.settingsWriter});

  /// Test seam for the existing preference persistence boundary.
  final Future<bool> Function(String encoded)? settingsWriter;

  /// A detail-page request selects a verified task, never starts a second
  /// session or changes the association of an existing active session.
  final Task? initialTask;
  final int? initialTaskGeneration;

  /// Allows exercising restore/start logic without opening a real database.
  final SessionRepository? sessionRepository;

  @override
  State<PomodoroScreen> createState() => _PomodoroScreenState();
}

class _PomodoroScreenState extends State<PomodoroScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _settingsPrefsKey = 'slowlight_pomodoro_settings_v1';
  late final SessionRepository _sessions =
      widget.sessionRepository ?? SessionRepository();
  static const _cyclePrefix = 'slowlight_pomodoro_cycle_v1_';

  int _workMinutes = 25;
  int _breakMinutes = 5;
  int _longBreakMinutes = 15;
  int _sessionsBeforeLong = 4;
  bool _autoStartNext = true;
  bool _soundEnabled = true;
  int? _linkedTaskId;
  List<Task> _todayTasks = const [];
  Task? _detailTask;
  bool _detailSelectionApplied = false;

  Timer? _timer;
  Timer? _sessionChangeTimer;
  StreamSubscription<DataChangeDomain>? _sessionChanges;
  bool _sessionChangeRunning = false, _sessionChangePending = false;
  int _remainingSeconds = 25 * 60;
  // Immutable goal for the active session; restored from Local/Cloud storage.
  int _sessionTargetMinutes = 25;
  String _sessionType = 'work';
  bool _running = false;
  bool _activeSession = false;
  bool _finalizingSession = false;
  bool _sessionTransitioning = false;
  bool _endConfirmationOpen = false;
  int? _sessionId;
  int _sessionRevision = 0;
  DateTime? _sessionStartedAt;
  DateTime? _sessionPausedAt;
  int _pausedDurationSeconds = 0;
  String? _finishError;
  PomodoroCycleProgress _cycle = const PomodoroCycleProgress();
  String? _cyclePrefsKey;
  int? _sessionScopeGeneration;
  int _statsRevision = 0;
  int _taskRevision = 0;
  bool _restoringSession = true;
  bool _sessionStatusUnknown = false;
  int? _confirmedNaturalWorkRounds;
  int _todayWorkSeconds = 0;
  int _todayWorkCount = 0;
  bool _todayStatsKnown = false;
  String? _completionMessage;
  bool _immersionMode = false;
  final TextEditingController _distractionController = TextEditingController();
  bool _savingDistraction = false;
  String? _distractionFeedback;
  late final AnimationController _ripple;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    DataModeManager().addListener(_onModeChanged);
    _sessionChanges = DataChangeEvents().changes.listen((domain) {
      if (domain == DataChangeDomain.sessions) {
        _sessionChangePending = true;
        _scheduleSessionChange();
      }
    });
    _ripple = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );
    _loadTodayStats();
    _loadTodayTasks();
    unawaited(_restorePreferencesThenSession());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    DataModeManager().removeListener(_onModeChanged);
    _sessionChangeTimer?.cancel();
    unawaited(_sessionChanges?.cancel());
    _timer?.cancel();
    _distractionController.dispose();
    _ripple.dispose();
    super.dispose();
  }

  void _onModeChanged() {
    if (!mounted) return;
    _timer?.cancel();
    _sessionChangeTimer?.cancel();
    _sessionChangeTimer = null;
    _sessionChangePending = false;
    ++_statsRevision;
    ++_taskRevision;
    setState(() {
      _sessionStatusUnknown = true;
      _running = false;
      _activeSession = false;
      _sessionId = null;
      _sessionStartedAt = null;
      _sessionPausedAt = null;
      _sessionType = 'work';
      _sessionTargetMinutes = _workMinutes;
      _remainingSeconds = _workMinutes * 60;
      _todayStatsKnown = false;
      _confirmedNaturalWorkRounds = null;
      _todayTasks = const [];
      _linkedTaskId = null;
      _detailTask = null;
      _detailSelectionApplied = true;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        !_restoringSession && !_finalizingSession && !_sessionTransitioning) {
      // A second device may have changed or ended this session. Reconcile
      // before allowing any additional write after the app was backgrounded.
      unawaited(_retrySessionRestore());
    }
  }

  void _scheduleSessionChange() {
    if (!mounted || !_sessionChangePending || _sessionChangeRunning ||
        _sessionChangeTimer?.isActive == true) return;
    _sessionChangeTimer = Timer(const Duration(milliseconds: 350), () {
      _sessionChangeTimer = null;
      unawaited(_refreshSessionChange());
    });
  }

  Future<void> _refreshSessionChange() async {
    if (!mounted || !_sessionChangePending || _sessionChangeRunning) return;
    if (_restoringSession || _finalizingSession || _sessionTransitioning ||
        _endConfirmationOpen) {
      _scheduleSessionChange();
      return;
    }
    _sessionChangePending = false;
    _sessionChangeRunning = true;
    try {
      await _retrySessionRestore();
    } finally {
      _sessionChangeRunning = false;
      _scheduleSessionChange();
    }
  }

  Future<void> _loadTodayStats() async {
    final revision = ++_statsRevision;
    final generation = DataModeManager().generation;
    final day = DateUtils.dateOnly(DateTime.now());
    try {
      final scope = await _cycleStorageKey();
      final stats = await _sessions.getTodaySessionStats();
      final currentScope = await _cycleStorageKey();
      if (!mounted || revision != _statsRevision) return;
      if (generation != DataModeManager().generation || scope != currentScope ||
          day != DateUtils.dateOnly(DateTime.now())) {
        setState(() => _todayStatsKnown = false);
        return;
      }
      final seconds = stats['total_work_seconds'];
      final count = stats['work_count'];
      if (seconds is! int || seconds < 0 || count is! int || count < 0) {
        throw const FormatException('今日专注统计未确认');
      }
      setState(() {
        _todayWorkSeconds = seconds;
        _todayWorkCount = count;
        _todayStatsKnown = true;
      });
    } catch (_) {
      if (mounted && revision == _statsRevision) {
        setState(() => _todayStatsKnown = false);
      }
    }
  }

  Future<void> _loadTodayTasks() async {
    final revision = ++_taskRevision;
    final generation = DataModeManager().generation;
    try {
      final requestedScope = await _cycleStorageKey();
      final tasks = await DataService().getTodayTasks();
      final extra = _detailTask;
      final currentScope = await _cycleStorageKey();
      if (!mounted || revision != _taskRevision ||
          generation != DataModeManager().generation || requestedScope != currentScope) return;
      setState(() {
        _todayTasks = tasks.where((task) => task.isPending).toList();
        if (extra != null && !_todayTasks.any((task) => task.id == extra.id)) {
          _todayTasks.add(extra);
        }
        // An active session may be linked to a task no longer in today's
        // open list. Its persisted task ID must survive this async refresh.
        if (!_activeSession && _linkedTaskId != null &&
            !_todayTasks.any((task) => task.id == _linkedTaskId)) {
          _linkedTaskId = null;
        }
      });
    } catch (_) {}
  }

  Future<void> _restoreActiveSession() async {
    final generation = DataModeManager().generation;
    try {
      // Discard a delayed response from a different data mode or Cloud
      // account; it must never rehydrate a previous account's session.
      final requestedScope = await _cycleStorageKey();
      final data = await _sessions.getActiveSession();
      if (!mounted) return;
      final currentScope = await _cycleStorageKey();
      if (!mounted || generation != DataModeManager().generation || requestedScope != currentScope) {
        if (mounted) _onModeChanged();
        throw StateError('账号或数据模式已切换');
      }
      if (requestedScope != _cyclePrefsKey) {
        // An in-place account switch must not reuse the previous account's
        // local cycle, task choice, or verified remote round count.
        final prefs = await SharedPreferences.getInstance();
        final cycle = PomodoroCycleProgress.decode(
          requestedScope == null ? null : prefs.getString(requestedScope),
          cycleSize: _sessionsBeforeLong,
        );
        final latestScope = await _cycleStorageKey();
        if (!mounted || generation != DataModeManager().generation || requestedScope != latestScope) {
          throw StateError('账号或数据模式已切换');
        }
        setState(() {
          _cyclePrefsKey = requestedScope;
          _cycle = cycle;
          _linkedTaskId = null;
          _todayTasks = const [];
          _confirmedNaturalWorkRounds = null;
          _todayStatsKnown = false;
          ++_statsRevision;
        });
        unawaited(_loadTodayTasks());
      }
      _sessionScopeGeneration = generation;
      final active = data['active'];
      if (active == true) {
        _applySession(Map<String, dynamic>.from(data['session'] as Map));
      } else if (active == false) {
        // Another device can end an earlier session while this view sleeps.
        if (_activeSession) {
          _timer?.cancel();
          setState(() {
            _activeSession = false;
            _running = false;
            _sessionId = null;
            _sessionRevision = 0;
            _sessionStartedAt = null;
            _sessionPausedAt = null;
            _pausedDurationSeconds = 0;
            _linkedTaskId = null;
            _sessionType = 'work';
            _sessionTargetMinutes = _workMinutes;
            _remainingSeconds = _workMinutes * 60;
          });
        }
      } else {
        throw const FormatException('活跃会话查询没有可靠状态');
      }
      final count = data['completed_work_rounds'];
      _confirmedNaturalWorkRounds =
          count is num && count.toInt() >= 0 ? count.toInt() : null;
      if (mounted) setState(() => _finishError = null);
      if (mounted) setState(() => _sessionStatusUnknown = false);
    } catch (_) {
      if (!mounted) return;
      _timer?.cancel();
      setState(() {
        _sessionStatusUnknown = true;
        _running = false;
        _todayStatsKnown = false;
        _confirmedNaturalWorkRounds = null;
        ++_statsRevision;
      });
      _message('专注状态未核对，先重新查询再开始新的一轮');
    }
  }

  Future<void> _retrySessionRestore() async {
    if (_restoringSession) return;
    setState(() => _restoringSession = true);
    try {
      await _restoreActiveSession();
      if (mounted && !_sessionStatusUnknown) {
        await _selectInitialTask();
        await Future.wait([_loadTodayStats(), _loadTodayTasks()]);
      }
    } finally {
      if (mounted) {
        setState(() => _restoringSession = false);
        _completeExpiredRoundOnReturn();
      }
    }
  }

  // A completed-work cycle is local continuity, not server work_count (which
  // also counts early/manual endings). Separate Local and each Cloud account.
  Future<String?> _cycleStorageKey() async {
    if (DataModeManager().isLocal) return '${_cyclePrefix}local';
    final user = await AuthService.getUser();
    if (user == null || user.id <= 0) return null;
    return '${_cyclePrefix}cloud_${user.id}';
  }

  Future<void> _requireSessionScope() async {
    final scope = await _cycleStorageKey();
    if (!mounted || _sessionScopeGeneration != DataModeManager().generation ||
        scope != _cyclePrefsKey) {
      if (mounted) _onModeChanged();
      throw StateError('专注账号或数据模式已变化');
    }
  }

  Future<bool> _rememberNaturalWork(int sessionId) async {
    // A changed account/data mode must never inherit another scope's cycle.
    try {
      await _requireSessionScope();
    } catch (_) {
      return false;
    }
    final advanced = _cycle.advance(
      sessionId,
      cycleSize: _sessionsBeforeLong,
    );
    if (identical(advanced, _cycle)) return false;
    _cycle = advanced;
    final key = _cyclePrefsKey;
    if (key != null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (!await prefs.setString(key, advanced.encode()) && mounted) {
          _message('本机专注轮次未能保存，重新进入后可能需要重新累计');
        }
      } catch (_) {
        if (mounted) _message('本机专注轮次未能保存，重新进入后可能需要重新累计');
      }
    }
    return advanced.roundsSinceLongBreak == 0;
  }

  /// Restore preferences before the legacy session fallback reads a target
  /// duration. Active rounds with persisted target_minutes remain authoritative.
  Future<void> _restorePreferencesThenSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _cyclePrefsKey = await _cycleStorageKey();
      if (_cyclePrefsKey case final key?) {
        _cycle = PomodoroCycleProgress.decode(
          prefs.getString(key),
          cycleSize: _sessionsBeforeLong,
        );
      }
      final raw = prefs.getString(_settingsPrefsKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final work = decoded['workMinutes'];
          if (work is int && const [15, 25, 45, 60].contains(work)) {
            _workMinutes = work;
          }
          final auto = decoded['autoStartNext'];
          if (auto is bool) _autoStartNext = auto;
          final sound = decoded['soundEnabled'];
          if (sound is bool) _soundEnabled = sound;
          if (mounted && !_activeSession && !_sessionTransitioning) {
            setState(() {
              _sessionTargetMinutes = _durationFor(_sessionType);
              _remainingSeconds = _sessionTargetMinutes * 60;
            });
          }
        }
      }
    } catch (_) {
      // Invalid old preferences must not stop active-session recovery.
      if (mounted) _message('专注偏好读取失败，已使用默认设置');
    } finally {
      if (mounted) await _restoreActiveSession();
      if (mounted && !_sessionStatusUnknown) {
        await _selectInitialTask();
        if (!_todayStatsKnown) await _loadTodayStats();
      }
      if (mounted) {
        setState(() => _restoringSession = false);
        _completeExpiredRoundOnReturn();
      }
    }
  }

  Future<void> _selectInitialTask() async {
    final requested = widget.initialTask;
    if (requested == null || _detailSelectionApplied || _activeSession ||
        widget.initialTaskGeneration != DataModeManager().generation) return;
    _detailSelectionApplied = true;
    final generation = DataModeManager().generation;
    try {
      await _requireSessionScope();
      final tasks = await DataService().getTasksByListId(requested.listId);
      await _requireSessionScope();
      if (!mounted || generation != DataModeManager().generation || _activeSession) return;
      final matches = tasks.where((task) =>
          task.id == requested.id && task.isPending && task.id > 0).toList();
      if (matches.length != 1) {
        _message('任务已完成或不可用，请重新选择关联任务');
        return;
      }
      // Invalidate a previously launched Today read before adding a future
      // scheduled child to the same existing picker.
      ++_taskRevision;
      setState(() {
        _detailTask = matches.single;
        _todayTasks = [
          ..._todayTasks.where((task) => task.id != requested.id),
          matches.single,
        ];
        _linkedTaskId = matches.single.id;
      });
      await _loadTodayTasks();
    } catch (_) {
      if (mounted && generation == DataModeManager().generation) {
        _message('关联任务未确认，请重新选择');
      }
    }
  }

  void _completeExpiredRoundOnReturn() {
    // If the app was suspended when the round expired, settle its persisted
    // session first. Automatic mode never waits for the optional tag picker.
    if (!_autoStartNext || !_activeSession || _sessionStatusUnknown ||
        _restoringSession || _finalizingSession || _remainingSeconds > 0) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _autoStartNext && _activeSession &&
          !_sessionStatusUnknown && !_restoringSession &&
          !_finalizingSession && _remainingSeconds <= 0) {
        unawaited(_finishNaturally());
      }
    });
  }

  int _remainingFromSession() {
    final startedAt = _sessionStartedAt;
    if (startedAt == null) return _remainingSeconds;
    final now = DateTime.now();
    final until = _sessionPausedAt != null && _sessionPausedAt!.isBefore(now)
        ? _sessionPausedAt!
        : now;
    final activeSeconds =
        (until.difference(startedAt).inSeconds - _pausedDurationSeconds)
            .clamp(0, 1 << 31);
    final totalSeconds = _sessionTargetMinutes * 60;
    return (totalSeconds - activeSeconds).clamp(0, totalSeconds).toInt();
  }

  void _applySession(Map<String, dynamic> session) {
    if (!mounted) return;
    final id = session['id'];
    if (id is! num || id.toInt() <= 0) throw StateError('会话 ID 无效');
    final startedAt = DateTime.parse(session['started_at'] as String).toLocal();
    final rawPausedAt = session['paused_at'];
    final pausedAt = rawPausedAt is String
        ? DateTime.parse(rawPausedAt).toLocal()
        : null;
    _timer?.cancel();
    setState(() {
      _sessionId = id.toInt();
      _sessionRevision = (session['revision'] as num?)?.toInt() ?? 0;
      _sessionStartedAt = startedAt;
      _sessionPausedAt = pausedAt;
      _pausedDurationSeconds =
          (session['paused_duration_seconds'] as num?)?.toInt() ?? 0;
      _sessionType = session['session_type']?.toString() ?? 'work';
      final storedTarget = (session['target_minutes'] as num?)?.toInt() ?? 0;
      // Old sessions have no per-round snapshot; retain legacy defaults.
      _sessionTargetMinutes = storedTarget > 0 && storedTarget <= 180
          ? storedTarget
          : _durationFor(_sessionType);
      _activeSession = true;
      _remainingSeconds = _remainingFromSession();
      _running = pausedAt == null && _remainingSeconds > 0;
      final taskId = session['task_id'];
      _linkedTaskId = taskId is num && taskId.toInt() > 0
          ? taskId.toInt()
          : null;
    });
    if (_running) _startTicker();
  }

  int _durationFor(String type) => switch (type) {
    'long_break' => _longBreakMinutes,
    'break' => _breakMinutes,
    _ => _workMinutes,
  };

  void _startTicker() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        _timer?.cancel();
        return;
      }
      if (_restoringSession || _sessionStatusUnknown) return;
      // 不以 Timer.periodic 调用次数为事实来源：系统挂起、后台恢复后按
      // 已持久化开始时间与暂停累计重新计算，避免跨端倒计时漂移。
      final remaining = _remainingFromSession();
      if (remaining <= 0) {
        setState(() => _remainingSeconds = 0);
        // 正在等待暂停/恢复确认时不能并发结束同一会话。
        if (!_sessionTransitioning) {
          _timer?.cancel();
          unawaited(_finishNaturally());
        }
        return;
      }
      setState(() => _remainingSeconds = remaining);
    });
  }

  Future<void> _start() async {
    if (_restoringSession || _sessionStatusUnknown ||
        _finalizingSession || _sessionTransitioning) return;
    if (_activeSession && _remainingSeconds <= 0) {
      await _finishNaturally();
      return;
    }
    setState(() => _sessionTransitioning = true);
    try {
      await _requireSessionScope();
      final expectedId = _activeSession ? _sessionId : null;
      final response = !_activeSession
          ? await _sessions.startSession(
              _sessionType,
              taskId: _sessionType == 'work' ? _linkedTaskId : null,
              targetMinutes: _durationFor(_sessionType),
              requireInactive: true,
            )
          : await _sessions.resumeSession(_sessionId!, _sessionRevision);
      await _requireSessionScope();
      final session = Map<String, dynamic>.from(response['session'] as Map);
      if (expectedId != null && session['id'] != expectedId) {
        throw StateError('继续会话回执身份不符');
      }
      _applySession(session);
    } catch (_) {
      if (mounted) {
        _timer?.cancel();
        setState(() => _sessionStatusUnknown = true);
        _message('开始或继续的结果未确认，请先核对当前会话');
      }
    } finally {
      if (mounted) setState(() => _sessionTransitioning = false);
    }
  }

  Future<void> _pause() async {
    if (_restoringSession || _sessionStatusUnknown ||
        _finalizingSession || _sessionTransitioning || _sessionId == null) return;
    setState(() => _sessionTransitioning = true);
    try {
      await _requireSessionScope();
      final response = await _sessions.pauseSession(_sessionId!, _sessionRevision);
      await _requireSessionScope();
      final session = Map<String, dynamic>.from(response['session'] as Map);
      if (session['id'] != _sessionId) throw StateError('暂停回执身份不符');
      _applySession(session);
    } catch (_) {
      if (mounted) {
        _timer?.cancel();
        setState(() => _sessionStatusUnknown = true);
        _message('无法确认暂停状态，请先重新核对');
      }
    } finally {
      if (mounted) setState(() => _sessionTransitioning = false);
    }
  }

  Future<bool> _freezeBeforeEnding() async {
    if (!_activeSession || _sessionId == null) return true;
    try {
      await _requireSessionScope();
      final response = await _sessions.pauseSession(_sessionId!, _sessionRevision);
      await _requireSessionScope();
      final session = Map<String, dynamic>.from(response['session'] as Map);
      if (session['id'] != _sessionId || session['paused_at'] == null) {
        throw StateError('结束前暂停回执未确认');
      }
      _applySession(session);
      return true;
    } catch (_) {
      if (mounted) {
        setState(() {
          _finalizingSession = false;
          _sessionStatusUnknown = true;
          _finishError = '停止状态未确认，请核对会话后重试。';
        });
      }
      return false;
    }
  }

  /// Ending the persisted session and attaching tags are separate writes.
  /// The verified natural-round count comes from the same Local/Cloud source
  /// as the session, rather than summing manual endings from today's stats.
  Future<({bool tagsSaved, int? naturalRounds})> _endSessionWithTags(
    List<int>? tagIds, {
    required bool naturallyCompleted,
  }) async {
    await _requireSessionScope();
    final expectedId = _sessionId;
    final result = await _sessions.endSession(
      sessionId: expectedId,
      expectedRevision: _sessionRevision,
      naturallyCompleted: naturallyCompleted,
    );
    await _requireSessionScope();
    final ended = result['session'];
    if (expectedId == null || ended is! Map || ended['id'] != expectedId) {
      throw StateError('结束回执身份不符');
    }
    final rawRounds = result['completed_work_rounds'];
    final naturalRounds = rawRounds is num && rawRounds.toInt() >= 0
        ? rawRounds.toInt()
        : null;
    if (naturalRounds != null) _confirmedNaturalWorkRounds = naturalRounds;
    if (tagIds == null || tagIds.isEmpty) {
      return (tagsSaved: true, naturalRounds: naturalRounds);
    }
    try {
      final session = result['session'];
      final rawId = session is Map ? session['id'] : null;
      if (rawId is! num || rawId.toInt() <= 0) {
        throw StateError('缺少结束记录的有效 ID');
      }
      await _requireSessionScope();
      await TagLinksRepository().replaceFor(
        TagLinkedEntity.session,
        rawId.toInt(),
        tagIds,
      );
      await _requireSessionScope();
      return (tagsSaved: true, naturalRounds: naturalRounds);
    } catch (_) {
      return (tagsSaved: false, naturalRounds: naturalRounds);
    }
  }

  Future<void> _finishNaturally() async {
    if (_finalizingSession) return;
    setState(() {
      _finalizingSession = true;
      _running = false;
      _finishError = null;
    });
    _timer?.cancel();
    if (!await _freezeBeforeEnding()) return;

    List<int>? tagIds;
    // Automatic mode cannot wait for an interactive tag modal. The related
    // task's system tag is still inherited by SessionHandler/LocalRepository.
    // Manual mode keeps the optional tag selection at completion.
    if (_sessionType == 'work' && !_autoStartNext && mounted) {
      tagIds = await SystemTagPicker.showMultiple(context);
    }
    if (!mounted) return;

    var tagsSaved = true;
    int? naturalRounds;
    try {
      await _requireSessionScope();
      if (!_activeSession || _sessionId == null) throw StateError('原会话已变化');
      {
        final result = await _endSessionWithTags(
          tagIds,
          naturallyCompleted: true,
        );
        await _requireSessionScope();
        tagsSaved = result.tagsSaved;
        naturalRounds = result.naturalRounds;
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _finalizingSession = false;
        _sessionStatusUnknown = true;
        _finishError = '本轮保存结果未确认，请先核对当前会话。';
      });
      return;
    }
    if (!mounted) return;
    final finishedSessionId = _sessionId;
    _activeSession = false;
    _sessionId = null;
    _sessionStartedAt = null;
    _sessionPausedAt = null;
    if (_soundEnabled) {
      try {
        await SystemSound.play(SystemSoundType.alert);
      } catch (_) {}
    }
    if (!mounted) return;
    if (_sessionType == 'work') {
      // Older servers may omit the new count; preserve the previous
      // device-scoped fallback without claiming cross-device consistency.
      final longBreak = naturalRounds != null
          ? naturalRounds > 0 && naturalRounds % _sessionsBeforeLong == 0
          : finishedSessionId != null &&
              (await _rememberNaturalWork(finishedSessionId));
      if (!mounted) return;
      _showCompletion(tagsSaved ? '专注了 $_sessionTargetMinutes 分钟' : '专注已结束，但标签未保存');
      setState(() {
        _sessionType = longBreak ? 'long_break' : 'break';
        _sessionTargetMinutes = _durationFor(_sessionType);
        _remainingSeconds = _sessionTargetMinutes * 60;
        _running = false;
        _finalizingSession = false;
      });
    } else {
      _showCompletion('休息结束');
      setState(() {
        _sessionType = 'work';
        _sessionTargetMinutes = _workMinutes;
        _remainingSeconds = _sessionTargetMinutes * 60;
        _running = false;
        _finalizingSession = false;
      });
    }
    await _loadTodayStats();
    if (_autoStartNext && mounted) await _start();
  }

  Future<void> _stop() async {
    if (_restoringSession || _sessionStatusUnknown ||
        _finalizingSession || _sessionTransitioning ||
        _endConfirmationOpen || !_activeSession) return;
    // Do not stop the persisted timer before the user confirms. The timer
    // may also finish naturally while the confirmation is on screen.
    final sessionId = _sessionId;
    final sessionType = _sessionType;
    _endConfirmationOpen = true;
    bool? confirmed;
    try {
      confirmed = await FxDialog.confirm(
        context: context,
        title: sessionType == 'work' ? '结束本轮专注？' : '结束本轮休息？',
        content: '结束后将按实际计时尝试保存本轮记录。',
        cancelText: '继续计时',
        confirmText: '确认结束',
        destructive: true,
        barrierDismissible: false,
      );
    } finally {
      _endConfirmationOpen = false;
    }
    if (!mounted || confirmed != true || !_activeSession ||
        _sessionId != sessionId || _sessionType != sessionType ||
        _sessionStatusUnknown || _restoringSession ||
        _finalizingSession || _sessionTransitioning) return;
    _timer?.cancel();
    setState(() {
      _finalizingSession = true;
      _running = false;
      _finishError = null;
    });
    if (!await _freezeBeforeEnding()) return;
    List<int>? tagIds;
    if (_activeSession && _sessionType == 'work') {
      final elapsed = _sessionTargetMinutes * 60 - _remainingSeconds;
      if (elapsed >= _sessionTargetMinutes * 30 && mounted) {
        tagIds = await SystemTagPicker.showMultiple(context);
      }
    }
    if (!mounted) return;
    var tagsSaved = true;
    try {
      await _requireSessionScope();
      if (!_activeSession || _sessionId == null) throw StateError('原会话已变化');
      {
        final result = await _endSessionWithTags(
          tagIds,
          naturallyCompleted: false,
        );
        await _requireSessionScope();
        tagsSaved = result.tagsSaved;
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _finalizingSession = false;
        _sessionStatusUnknown = true;
        _finishError = '结束结果未确认，请先重新核对当前会话。';
      });
      return;
    }
    if (!mounted) return;
    if (!tagsSaved) _message('专注已结束，但关联标签保存失败');
    setState(() {
      _activeSession = false;
      _sessionId = null;
      _sessionStartedAt = null;
      _sessionPausedAt = null;
      _finalizingSession = false;
      _sessionType = 'work';
      _sessionTargetMinutes = _workMinutes;
      _remainingSeconds = _sessionTargetMinutes * 60;
      _running = false;
    });
    await _loadTodayStats();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && _ripple.isAnimating) {
      _ripple.value = 1;
    }
  }

  void _showCompletion(String message) {
    setState(() => _completionMessage = message);
    if (MediaQuery.disableAnimationsOf(context)) {
      _ripple.value = 1;
    } else {
      _ripple.forward(from: 0);
    }
    Future<void>.delayed(const Duration(milliseconds: 1500), () {
      if (mounted && _completionMessage == message) {
        setState(() => _completionMessage = null);
      }
    });
  }

  Future<void> _openSettings() async {
    // Timer duration must not change while a persisted session is in progress.
    if (_restoringSession || _sessionStatusUnknown || _activeSession ||
        _sessionTransitioning || _finalizingSession) return;
    var work = _workMinutes;
    var autoStart = _autoStartNext;
    var soundEnabled = _soundEnabled;
    var linkedTaskId = _linkedTaskId;

    final platform = Theme.of(context).platform;
    final mobileSheet =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    BuildContext? editorContext;
    StateSetter? editorSetState;
    var allowSheetPop = false;
    var closePending = false;
    var savingSettings = false;
    String? settingsError;

    void finishSettings(bool save) {
      final active = editorContext;
      if (active == null || !active.mounted) return;
      editorSetState?.call(() => allowSheetPop = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (active.mounted && !FxDialog.finish<bool>(active, save)) {
          editorSetState?.call(() {
            allowSheetPop = false;
            savingSettings = false;
          });
        }
      });
    }

    Future<void> saveSettings() async {
      final active = editorContext;
      if (savingSettings || closePending || allowSheetPop ||
          active == null || !active.mounted || !mounted) return;
      editorSetState?.call(() {
        savingSettings = true;
        settingsError = null;
      });
      final encoded = jsonEncode({
        'workMinutes': work,
        'autoStartNext': autoStart,
        'soundEnabled': soundEnabled,
      });
      try {
        final writer = widget.settingsWriter;
        if (writer != null) {
          if (!await writer(encoded)) throw StateError('写入设置失败');
        } else {
          final prefs = await SharedPreferences.getInstance();
          try {
            if (!await prefs.setString(_settingsPrefsKey, encoded)) {
              throw StateError('写入设置失败');
            }
          } catch (_) {
            // SharedPreferences updates its in-memory cache before the
            // platform write completes. Refresh it after an unconfirmed write.
            try { await prefs.reload(); } catch (_) {}
            rethrow;
          }
        }
      } catch (_) {
        if (active.mounted) editorSetState?.call(() {
          savingSettings = false;
          settingsError = '专注设置未确认保存，请重试';
        });
        return;
      }
      if (active.mounted) finishSettings(true);
    }

    Future<void> requestSettingsClose() async {
      final active = editorContext;
      if (savingSettings || allowSheetPop || closePending ||
          active == null || !active.mounted) return;
      closePending = true;
      try {
        final dirty = work != _workMinutes ||
            autoStart != _autoStartNext ||
            soundEnabled != _soundEnabled ||
            linkedTaskId != _linkedTaskId;
        if (dirty) {
          final discard = await FxDialog.confirm(
            context: active,
            title: '放弃未保存的专注设置？',
            content: '本次调整尚未保存，离开后会丢失这些修改。',
            confirmText: '放弃修改',
            cancelText: '继续编辑',
            draftDiscard: true,
            barrierDismissible: false,
          );
          if (discard != true || !active.mounted) return;
        }
        finishSettings(false);
      } finally {
        closePending = false;
      }
    }

    // Both platforms share the same settings fields and temporary draft.
    // Android uses the approved FxSheet surface; Windows keeps FxDialog.
    final editor = StatefulBuilder(
      builder: (dialogContext, setDialogState) {
        editorContext = dialogContext;
        editorSetState = setDialogState;
        final theme = Theme.of(dialogContext);
        final fields = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _settingsLine(
              dialogContext,
              title: '专注时长（分钟）',
              trailing: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [25, 45, 60]
                    .map((minutes) {
                      final selected = work == minutes;
                      return FxChip(
                        label: '$minutes',
                        onTap: () => setDialogState(() => work = minutes),
                        backgroundColor:
                            selected
                                ? activePalette.accent.withValues(
                                  alpha: .12,
                                )
                                : fxSubtleSurface(dialogContext),
                        foregroundColor:
                            selected
                                ? activePalette.accent
                                : theme.colorScheme.onSurface,
                        borderColor:
                            selected
                                ? activePalette.accent.withValues(
                                  alpha: .35,
                                )
                                : theme.colorScheme.outlineVariant,
                        borderRadius: 999,
                      );
                    })
                    .toList(growable: false),
              ),
            ),
            _settingsLine(
              dialogContext,
              title: '自动开始下一轮',
              subtitle: '完成后直接切换，不等待标签弹窗',
              trailing: FxSwitch(
                value: autoStart,
                onChanged:
                    (value) => setDialogState(() => autoStart = value),
              ),
            ),
            _settingsLine(
              dialogContext,
              title: '结束音效',
              trailing: FxSwitch(
                value: soundEnabled,
                onChanged:
                    (value) => setDialogState(() => soundEnabled = value),
              ),
            ),
            _settingsLine(
              dialogContext,
              title: '关联任务',
              subtitle: '产出计入该任务',
              trailing: SizedBox(
                width: 150,
                child: FxSelect<int>(
                  value: linkedTaskId ?? 0,
                  options: [
                    const FxSelectOption(value: 0, label: '不关联'),
                    if (linkedTaskId != null &&
                        !_todayTasks.any((task) => task.id == linkedTaskId))
                      FxSelectOption(value: linkedTaskId!, label: '原关联任务'),
                    ..._todayTasks.map(
                      (task) =>
                          FxSelectOption(value: task.id, label: task.title),
                    ),
                  ],
                  onChanged:
                      (value) => setDialogState(
                        () =>
                            linkedTaskId =
                                value == null || value == 0 ? null : value,
                      ),
                ),
              ),
            ),
          ],
        );
        final controls = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExcludeFocus(
              excluding: savingSettings,
              child: AbsorbPointer(absorbing: savingSettings, child: fields),
            ),
            if (settingsError != null) ...[
              const SizedBox(height: SlowlightSpacing.md),
              Text(settingsError!, style: SlowlightTypography.secondary(dialogContext)
                  .copyWith(color: theme.colorScheme.error)),
            ],
          ],
        );
        final cancel = FxButton(
          label: '取消',
          variant: FxButtonVariant.outline,
          size: mobileSheet ? FxButtonSize.md : FxButtonSize.sm,
          expanded: mobileSheet,
          onPressed: savingSettings ? null : requestSettingsClose,
        );
        final save = FxButton(
          label: savingSettings ? '保存中…' : '保存设置',
          size: mobileSheet ? FxButtonSize.md : FxButtonSize.sm,
          expanded: mobileSheet,
          onPressed: savingSettings ? null : saveSettings,
        );

        if (!mobileSheet) {
          return PopScope<bool>(
            canPop: allowSheetPop,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) unawaited(FxDialog.requestDismiss(dialogContext,
                fromBack: true, onDismissRequested: requestSettingsClose));
            },
            child: FxDialog.surface(
              dialogContext,
              title: '专注设置',
              closeEnabled: !savingSettings,
              child: controls,
              footerBuilder: (_) => FxDialogActions(actions: [cancel, save]),
            ),
          );
        }

        return PopScope(
          canPop: allowSheetPop,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(FxDialog.requestDismiss(dialogContext,
              fromBack: true, onDismissRequested: requestSettingsClose));
          },
          child: SafeArea(
            top: false,
            child: ConstrainedBox(
              key: const ValueKey('pomodoro.settings.mobile'),
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(dialogContext).height * .84,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                    child: Text(
                      '专注设置',
                      style: SlowlightTypography.componentDialogTitle(
                        dialogContext,
                      ),
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: controls,
                    ),
                  ),
                  FxSeparator.horizontal(
                    height: 1,
                    color: theme.colorScheme.outlineVariant,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: Row(
                      children: [
                        Expanded(flex: 10, child: cancel),
                        const SizedBox(width: SlowlightSpacing.md),
                        Expanded(flex: 18, child: save),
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

    final saved = mobileSheet
        ? await FxSheet.show<bool>(
            context: context,
            isDismissible: false,
            draggable: false,
            showDragHandle: true,
            onDismissRequested: requestSettingsClose,
            showCloseButton: false,
            padding: EdgeInsets.zero,
            backgroundColor: fxSurface(context),
            builder: (_) => editor,
          )
        : await FxDialog.raw<bool>(
            context: context,
            barrierDismissible: false,
            builder: (_) => editor,
          );

    if (saved != true || !mounted) return;
    final oldTotal = _durationFor(_sessionType) * 60;
    final atStart = !_activeSession && _remainingSeconds == oldTotal;
    setState(() {
      _workMinutes = work;
      _autoStartNext = autoStart;
      _soundEnabled = soundEnabled;
      _linkedTaskId = linkedTaskId;
      if (atStart) {
        _sessionTargetMinutes = _durationFor(_sessionType);
        _remainingSeconds = _sessionTargetMinutes * 60;
      }
    });
    _message('专注设置已更新');
  }

  Widget _settingsLine(
    BuildContext dialogContext, {
    required String title,
    String subtitle = '',
    required Widget trailing,
  }) {
    final theme = Theme.of(dialogContext);
    return LayoutBuilder(
      builder: (context, _) {
        final copy = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: SlowlightTypography.secondary(dialogContext).copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: SlowlightTypography.caption(dialogContext).copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        );
        return Container(
          constraints: const BoxConstraints(minHeight: 58),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: theme.colorScheme.outlineVariant),
            ),
          ),
          // Keep short switches and selections alongside their descriptions.
          // Long option groups wrap inside their own flexible action area.
          child: Row(
            children: [
              Expanded(child: copy),
              const SizedBox(width: 12),
              if (trailing is FxSwitch)
                trailing
              else
                Flexible(
                  flex: trailing is Wrap ? 2 : 1,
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

  Future<void> _selectQuickDuration(int minutes) async {
    if (_activeSession ||
        _restoringSession ||
        _sessionStatusUnknown ||
        _sessionTransitioning ||
        _finalizingSession ||
        _workMinutes == minutes) {
      return;
    }
    final previous = _workMinutes;
    setState(() {
      _workMinutes = minutes;
      if (_sessionType == 'work') {
        _sessionTargetMinutes = minutes;
        _remainingSeconds = minutes * 60;
      }
    });
    final encoded = jsonEncode({
      'workMinutes': minutes,
      'autoStartNext': _autoStartNext,
      'soundEnabled': _soundEnabled,
    });
    try {
      final writer = widget.settingsWriter;
      if (writer != null) {
        if (!await writer(encoded)) throw StateError('写入设置失败');
      } else {
        final prefs = await SharedPreferences.getInstance();
        if (!await prefs.setString(_settingsPrefsKey, encoded)) {
          throw StateError('写入设置失败');
        }
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _workMinutes = previous;
        if (_sessionType == 'work') {
          _sessionTargetMinutes = previous;
          _remainingSeconds = previous * 60;
        }
      });
      _message('专注时长未确认保存，请重试');
    }
  }

  Future<void> _saveDistraction() async {
    final text = _distractionController.text.trim();
    if (text.isEmpty || _savingDistraction) return;
    setState(() {
      _savingDistraction = true;
      _distractionFeedback = null;
    });
    try {
      await ReflectionRepository().create(
        content: text,
        entryType: 'observation',
        context: const {'source': 'focus_distraction'},
      );
      if (!mounted) return;
      _distractionController.clear();
      setState(() {
        _savingDistraction = false;
        _distractionFeedback = '已暂存到想法流，继续当前专注';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _savingDistraction = false;
        _distractionFeedback = '暂存失败，已保留你的文字';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final desktop = ResponsiveLayout.isDesktopOrWider(context);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            if (!desktop)
              FxPageHeader(
                title: '专注',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FxIconButton(
                      key: const ValueKey('pomodoro.immersion.toggle'),
                      icon: _immersionMode
                          ? LucideIcons.minimize2
                          : LucideIcons.maximize2,
                      tooltip: _immersionMode ? '退出沉浸' : '专注沉浸',
                      onPressed: () =>
                          setState(() => _immersionMode = !_immersionMode),
                    ),
                    FxIconButton(
                      icon: LucideIcons.settings,
                      tooltip: _restoringSession
                          ? '正在核对本轮专注'
                          : _sessionStatusUnknown
                              ? '请先核对当前专注会话'
                              : _activeSession
                              ? '本轮结束后可修改设置'
                              : '专注设置',
                      onPressed: _restoringSession ||
                              _sessionStatusUnknown ||
                              _activeSession ||
                              _sessionTransitioning ||
                              _finalizingSession
                          ? null
                          : _openSettings,
                    ),
                  ],
                ),
              ),
            Expanded(
              child: Stack(
                children: [
                  _timerBody(),
                  if (_completionMessage != null) _completionOverlay(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _timerBody() {
    final theme = Theme.of(context);
    final totalSeconds = (_activeSession
            ? _sessionTargetMinutes
            : _durationFor(_sessionType)) * 60;
    final progress =
        totalSeconds == 0
            ? 0.0
            : (1 - _remainingSeconds / totalSeconds).clamp(0.0, 1.0);
    final isWork = _sessionType == 'work';
    final color = isWork
        ? AppTheme.amberAccent(theme.brightness)
        : AppTheme.success;
    final stateLabel = _restoringSession
        ? '正在核对专注状态'
        : _sessionStatusUnknown
            ? '当前会话状态待核对'
            : _activeSession && _remainingSeconds <= 0
                ? '本轮到时 · 待保存'
                : isWork
            ? (_running
                ? '专注中'
                : _activeSession
                ? '已暂停'
                : '准备专注')
            : (_sessionType == 'long_break' ? '长休息' : '休息中');
    final quietOpacity = 1.0;
    final isMobile = !ResponsiveLayout.isDesktopOrWider(context);
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final availableWidth = MediaQuery.sizeOf(context).width - 48;
    final desired = (isMobile ? 252.0 : 232.0) +
        (scale - 1).clamp(0.0, 1.0).toDouble() * 32.0;
    final dialSize = desired > availableWidth ? availableWidth : desired;

    return Align(
      alignment: isMobile ? Alignment.topCenter : Alignment.center,
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    () {
                      final now = DateTime.now();
                      const wds = ['一', '二', '三', '四', '五', '六', '日'];
                      return '${now.day} 日 · 星期${wds[now.weekday - 1]}';
                    }(),
                    style: SlowlightTypography.caption(context).copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    stateLabel == '准备专注'
                        ? '第 ${_cycle.roundsSinceLongBreak + 1} / $_sessionsBeforeLong 轮'
                        : stateLabel,
                    style: SlowlightTypography.caption(context).copyWith(
                      color: _running ? color : theme.colorScheme.onSurfaceVariant,
                      fontWeight: _running ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                  if (!isMobile) ...[
                    const SizedBox(width: SlowlightSpacing.md),
                    FxIconButton(
                      key: const ValueKey('pomodoro.immersion.toggle'),
                      icon: _immersionMode
                          ? LucideIcons.minimize2
                          : LucideIcons.maximize2,
                      iconSize: SlowlightIconSize.sm,
                      tooltip: _immersionMode ? '退出沉浸' : '专注沉浸',
                      onPressed: () =>
                          setState(() => _immersionMode = !_immersionMode),
                    ),
                    FxIconButton(
                      icon: LucideIcons.settings,
                      iconSize: SlowlightIconSize.sm,
                      tooltip: _activeSession ? '本轮结束后可修改设置' : '节奏设置',
                      onPressed: _restoringSession ||
                              _sessionStatusUnknown ||
                              _activeSession ||
                              _sessionTransitioning ||
                              _finalizingSession
                          ? null
                          : _openSettings,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: SlowlightSpacing.page),
              SizedBox(
                key: const ValueKey('pomodoro-dial'),
                width: dialSize,
                height: dialSize,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox.expand(
                      child: FxCircularProgress(
                        value: progress,
                        strokeWidth: 3.0,
                        backgroundColor: theme.colorScheme.outlineVariant,
                        color: color,
                        strokeCap: StrokeCap.round,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            isWork ? '倒计时' : '休息',
                            style: SlowlightTypography.caption(context).copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: SlowlightSpacing.xs),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _format(_remainingSeconds),
                              maxLines: 1,
                              style: SlowlightTypography.tabular(
                                (theme.textTheme.displaySmall ??
                                        const TextStyle())
                                    .copyWith(
                                  fontSize: SlowlightTypography.timerDisplaySize,
                                  fontWeight: FontWeight.w300,
                                  letterSpacing: -1,
                                  height: 1.05,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: SlowlightSpacing.xs),
                          Text(
                            isWork
                                ? '专注 · $_sessionTargetMinutes 分钟'
                                : '休息 · ${_durationFor(_sessionType)} 分钟',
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
              if (!_activeSession && isWork && !_immersionMode) ...[
                const SizedBox(height: SlowlightSpacing.xl),
                Wrap(
                  key: const ValueKey('pomodoro.quick_durations'),
                  spacing: SlowlightSpacing.md,
                  runSpacing: SlowlightSpacing.md,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final mins in const [15, 25, 45, 60])
                      FxChoiceChip(
                        key: ValueKey('pomodoro.quick_duration.$mins'),
                        label: '$mins 分',
                        selected: _workMinutes == mins,
                        onTap: _restoringSession ||
                                _sessionStatusUnknown ||
                                _sessionTransitioning ||
                                _finalizingSession
                            ? null
                            : () => unawaited(_selectQuickDuration(mins)),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: SlowlightSpacing.page),
              AnimatedOpacity(
                opacity: quietOpacity,
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 180),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    if (_sessionStatusUnknown)
                      FxButton(
                        label: '重新核对当前会话',
                        onPressed:
                            _restoringSession ? null : _retrySessionRestore,
                      )
                    else if (!_running)
                      FxButton(
                        label: _remainingSeconds == 0 && _activeSession
                            ? '完成并保存本轮'
                            : _activeSession
                                ? '继续'
                                : isWork
                                    ? '开始专注'
                                    : '开始休息',
                        icon: LucideIcons.play,
                        onPressed: _restoringSession ||
                                _finalizingSession ||
                                _sessionTransitioning
                            ? null
                            : _start,
                      )
                    else
                      FxButton(
                        label: '暂停',
                        icon: LucideIcons.pause,
                        onPressed: _finalizingSession || _sessionTransitioning
                            ? null
                            : _pause,
                      ),
                    if (_activeSession &&
                        _remainingSeconds > 0 &&
                        !_sessionStatusUnknown)
                      FxButton(
                        label: _finalizingSession ? '保存中…' : '结束',
                        variant: FxButtonVariant.outline,
                        onPressed: _restoringSession ||
                                _finalizingSession ||
                                _sessionTransitioning
                            ? null
                            : _stop,
                      ),
                  ],
                ),
              ),
              if (_finishError != null) ...[
                const SizedBox(height: SlowlightSpacing.xl),
                Text(
                  _finishError!,
                  key: const ValueKey('pomodoro-finish-error'),
                  textAlign: TextAlign.center,
                  style: SlowlightTypography.secondary(context).copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
              if (_activeSession && isWork && !_sessionStatusUnknown) ...[
                const SizedBox(height: SlowlightSpacing.page),
                FxCard(
                  key: const ValueKey('pomodoro.distraction.card'),
                  padding: const EdgeInsets.all(SlowlightSpacing.xl),
                  color: fxSubtleSurface(context),
                  border: Border.all(color: fxBorder(context)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: FxInput(
                              key: const ValueKey('pomodoro.distraction.input'),
                              controller: _distractionController,
                              placeholder: '闪过一个念头？先记下，不打断当前专注…',
                              onSubmitted: (_) => unawaited(_saveDistraction()),
                            ),
                          ),
                          const SizedBox(width: SlowlightSpacing.md),
                          FxButton(
                            key: const ValueKey('pomodoro.distraction.save'),
                            label: _savingDistraction ? '保存中…' : '暂存',
                            size: FxButtonSize.sm,
                            variant: FxButtonVariant.outline,
                            onPressed: _savingDistraction
                                ? null
                                : () => unawaited(_saveDistraction()),
                          ),
                        ],
                      ),
                      if (_distractionFeedback != null) ...[
                        const SizedBox(height: SlowlightSpacing.xs),
                        Text(
                          _distractionFeedback!,
                          style: SlowlightTypography.caption(context).copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              if (!_immersionMode) ...[
                const SizedBox(height: SlowlightSpacing.page),
                DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(
                      top: BorderSide(color: theme.colorScheme.outlineVariant),
                      bottom:
                          BorderSide(color: theme.colorScheme.outlineVariant),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Row(
                      children: [
                        _focusStat(
                          _todayStatsKnown ? '$_todayWorkCount' : '—',
                          '今日记录轮次',
                        ),
                        _focusStat(
                          _todayStatsKnown ? '${_todayWorkSeconds ~/ 60}' : '—',
                          '今日专注分钟',
                        ),
                        _focusStat(
                          _confirmedNaturalWorkRounds == null
                              ? '—'
                              : '${_confirmedNaturalWorkRounds! % _sessionsBeforeLong}/$_sessionsBeforeLong',
                          '本周期完成',
                          last: true,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: SlowlightSpacing.xxxl),
                Row(
                  children: [
                    Text('关联任务', style: SlowlightTypography.secondary(context)),
                    const SizedBox(width: SlowlightSpacing.xl),
                    Expanded(
                      child: FxSelect<int>(
                        value: _linkedTaskId ?? 0,
                        enabled: !_activeSession &&
                            !_restoringSession &&
                            !_sessionStatusUnknown &&
                            !_sessionTransitioning &&
                            !_finalizingSession,
                        options: [
                          const FxSelectOption(value: 0, label: '不关联任务'),
                          if (_linkedTaskId != null &&
                              !_todayTasks
                                  .any((task) => task.id == _linkedTaskId))
                            FxSelectOption(
                              value: _linkedTaskId!,
                              label: '原关联任务（未在今日列表）',
                            ),
                          ..._todayTasks.map(
                            (task) => FxSelectOption(
                              value: task.id,
                              label: task.title,
                            ),
                          ),
                        ],
                        onChanged: (value) => setState(() {
                          _linkedTaskId =
                              value == null || value == 0 ? null : value;
                        }),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _focusStat(String value, String label, {bool last = false}) {
    final theme = Theme.of(context);
    return Expanded(child: Container(
      decoration: BoxDecoration(
        border: last ? null : Border(
          right: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(value, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: SlowlightTypography.sectionTitle(context).copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        Text(label, textAlign: TextAlign.center,
          style: SlowlightTypography.caption(context).copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ]),
    ));
  }


  Widget _completionOverlay() {
    final color = activePalette.accent;
    return IgnorePointer(
      child: Center(
        child: AnimatedBuilder(
          animation: _ripple,
          builder: (context, child) {
            final value = MediaQuery.disableAnimationsOf(context)
                ? 1.0 : Curves.easeOut.transform(_ripple.value);
            return Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: 120 + value * 120,
                  height: 120 + value * 120,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: color.withValues(alpha: .28 * (1 - value)),
                      width: 2,
                    ),
                  ),
                ),
                child!,
              ],
            );
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(SlowlightRadius.lg),
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
              boxShadow: AppTheme.cardShadow,
            ),
            child: Text(
              _completionMessage!,
              style: SlowlightTypography.body(context).copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _format(int seconds) =>
      '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';

  void _message(String text) {
    if (!mounted) return;
    FxNotice.showContent(context, Text(text));
  }
}
