import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../controllers/habit_controller.dart';
import '../models/habit.dart';
import '../models/habit_checkin_error.dart';
import '../models/habit_log.dart';
import '../models/habit_schedule_rule.dart';
import '../repositories/habit_repository.dart';
import '../repositories/tag_links_repository.dart';
import '../services/notification_service.dart';
import '../services/data_mode_manager.dart';
import '../services/auth_service.dart';
import '../services/cloud_api_service.dart';
import '../services/local_api_service.dart';
import '../utils/local_time_boundary.dart';
import '../services/api/review_api.dart';
import '../theme/app_theme.dart';
import '../models/read_state.dart';
import '../ui/fx.dart';
import '../widgets/habit_checkin_flow.dart';
import '../widgets/habit_heatmap.dart';
import '../widgets/habit_editor_dialog.dart';

/// Distinguish a habit with a record from the number of log events.
({int total, int recordedToday, int targets, int met}) habitOverviewCounts(
    Iterable<Habit> habits) {
  var total = 0;
  var recordedToday = 0;
  var targets = 0;
  var met = 0;
  for (final habit in habits) {
    total++;
    if (habit.checkedToday) recordedToday++;
    final explicitGoal = habit.goalValue > 0 &&
        const {'day', 'week', 'month'}.contains(habit.goalPeriod);
    final scheduledTarget = !explicitGoal && habit.periodTarget > 0;
    if (!explicitGoal && !scheduledTarget) continue;
    targets++;
    if (explicitGoal
        ? habit.goalMet
        : habit.periodCount >= habit.periodTarget) {
      met++;
    }
  }
  return (total: total, recordedToday: recordedToday,
      targets: targets, met: met);
}

class HabitToolScreen extends StatefulWidget {
  final HabitRepository? repository;
  /// Existing Review API returns a source-backed count of today's log rows.
  final Future<int> Function()? todayLogCountLoader;
  final TagLinksRepository? tagLinksRepository;
  final bool titleProvidedByShell;
  final int initialFilter;
  /// Open the existing editor once when the Today empty state requests create.
  final bool createOnOpen;
  /// A search result may request opening one habit in the existing tool.
  final int? focusHabitId;
  final Future<HabitEditorValue?> Function(BuildContext, {Habit? habit})?
      editor;

  const HabitToolScreen({
    super.key,
    this.repository,
    this.todayLogCountLoader,
    this.tagLinksRepository,
    this.editor,
    this.titleProvidedByShell = false,
    this.initialFilter = 0,
    this.createOnOpen = false,
    this.focusHabitId,
  });

  @override
  State<HabitToolScreen> createState() => HabitToolScreenState();
}

class HabitToolScreenState extends State<HabitToolScreen> with WidgetsBindingObserver {
  late final HabitController _controller;
  late final TagLinksRepository _tagLinks;
  bool _editingHabit = false;
  bool _hasLoadedHabits = false;
  Timer? _nextSlotRefresh;
  int? _expandedHabitId;
  int? _pendingFocusHabitId;
  final GlobalKey _focusedHabitKey = GlobalKey(debugLabel: '搜索习惯定位');
  int _filter = 0; // 全部 / 待记录 / 已记录
  // Keep same-width action slots across recorded and pending habits.
  static const double _todayActionWidth = 104;
  static const double _mobileTodayActionWidth = 120;
  final Set<int> _pendingHabitActions = <int>{};
  final Set<int> _allLogsVisible = <int>{};
  final Map<({int generation, int? account, int? habitId}), HabitEditorValue> _editorDrafts = {};

  // Real cloud editors require an identified account. Injected repositories
  // are isolated by the owning screen and data-mode generation.
  Future<({int generation, int? account})> _captureEditorScope() async {
    final mode = DataModeManager();
    final generation = mode.generation;
    final account = mode.isCloud && widget.repository == null
        ? await AuthService.captureCloudAccountId() : null;
    if (!mounted || generation != mode.generation ||
        (mode.isCloud && widget.repository == null && account == null)) {
      throw StateError('习惯数据来源未确认，请重新打开编辑器');
    }
    return (generation: generation, account: account);
  }

  HabitRepository? _editorWriteRepository(({int generation, int? account}) scope) {
    if (widget.repository != null) return widget.repository;
    return HabitRepository(dataSource: scope.account == null
        ? LocalApiService()
        : CloudApiService(habitEditorScope: scope));
  }

  Future<bool> _editorScopeMatches(({int generation, int? account}) scope) async {
    try {
      return await _captureEditorScope() == scope;
    } catch (_) {
      return false;
    }
  }

  Future<void> _requireEditorScope(({int generation, int? account}) scope) async {
    if (!await _editorScopeMatches(scope)) {
      throw const HabitCheckinRejected('账号或数据模式已变化，请重新打开编辑器');
    }
  }
  int? _todayLogCount;
  int _todayLogRevision = 0;
  int _habitReloadRevision = 0;

  Future<int> _readTodayLogCount() async {
    final int count;
    if (widget.todayLogCountLoader != null) {
      count = await widget.todayLogCountLoader!();
    } else {
      final review = await ReviewApi.getTodayReview();
      final facts = review['facts'];
      final value = facts is Map ? facts['habit_checked'] : null;
      if (value is! int) {
        throw const FormatException('今日习惯日志计数不可用');
      }
      count = value;
    }
    if (count < 0) {
      throw const FormatException('今日习惯日志计数无效');
    }
    return count;
  }

  Future<void> _refreshTodayLogCount() async {
    final revision = ++_todayLogRevision;
    if (!mounted) return;
    setState(() => _todayLogCount = null);
    try {
      final count = await _readTodayLogCount();
      if (mounted && revision == _todayLogRevision) {
        setState(() => _todayLogCount = count);
      }
    } catch (_) {
      // Unknown is not zero; do not reuse an earlier count after a failed read.
      if (mounted && revision == _todayLogRevision) {
        setState(() => _todayLogCount = null);
      }
    }
  }

  bool get canRefreshFromChange => mounted && !_editingHabit &&
      !_controller.loading && _pendingHabitActions.isEmpty;

  Future<void> refreshFromChange() async {
    if (!canRefreshFromChange) return;
    await _reloadHabitsAndSummary();
    if (!mounted) return;
    final id = _expandedHabitId;
    if (id == null) return;
    final matches = _controller.habits.where((h) => h.id == id);
    if (_controller.error != null || matches.isEmpty) return;
    try {
      await Future.wait([_controller.loadLogs(id), _loadOccurrenceHistory(matches.first)]);
    } catch (_) {
      // Expanded history keeps its existing load/error state.
    }
  }

  Future<void> _reloadHabitsAndSummary() async {
    final revision = ++_habitReloadRevision;
    await _controller.load();
    if (!mounted || revision != _habitReloadRevision) return;
    if (_controller.error == null && !_hasLoadedHabits) {
      setState(() => _hasLoadedHabits = true);
    }
    if (_controller.error != null) {
      ++_todayLogRevision;
      setState(() => _todayLogCount = null);
    } else if (_controller.habits.isEmpty) {
      ++_todayLogRevision;
      setState(() => _todayLogCount = 0);
    } else {
      await _refreshTodayLogCount();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _filter = widget.initialFilter;
    _tagLinks = widget.tagLinksRepository ?? TagLinksRepository();
    _controller = HabitController(repository: widget.repository)
      ..addListener(_onChanged);
    _pendingFocusHabitId = widget.focusHabitId;
    unawaited(_reloadHabitsAndSummary());
    if (widget.createOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _createHabit();
      });
    }
  }

  @override
  void dispose() {
    ++_todayLogRevision;
    ++_habitReloadRevision;
    WidgetsBinding.instance.removeObserver(this);
    _nextSlotRefresh?.cancel();
    _controller.removeListener(_onChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant HabitToolScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialFilter != oldWidget.initialFilter) _filter = widget.initialFilter;
    if (widget.focusHabitId != null &&
        widget.focusHabitId != oldWidget.focusHabitId) {
      _pendingFocusHabitId = widget.focusHabitId;
      _focusRequestedHabit();
    }
  }

  void setFilter(int value) {
    if (_filter != value && mounted) setState(() => _filter = value);
  }

  void createHabit() { unawaited(_createHabit()); }

  void _focusRequestedHabit() {
    final id = _pendingFocusHabitId;
    if (id == null || !_controller.habits.any((habit) => habit.id == id)) {
      return;
    }
    _pendingFocusHabitId = null;
    _filter = 0;
    _expandedHabitId = id;
    // Reuse the same logs and details as an ordinary card expansion.
    unawaited(_controller.loadLogs(id).catchError((Object _) {
      _message('近期记录暂时无法获取，可以稍后重试');
    }));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final targetContext = _focusedHabitKey.currentContext;
      if (!mounted || targetContext == null) return;
      Scrollable.ensureVisible(
        targetContext,
        alignment: 0.12,
        duration: MediaQuery.disableAnimationsOf(targetContext)
            ? Duration.zero
            : const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _onChanged() {
    if (!mounted) return;
    _focusRequestedHabit();
    setState(() {});
    _refreshAtNextSlot();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_reloadHabitsAndSummary());
      NotificationService().scheduleHabitReminders().catchError((Object _) {});
    }
  }

  void _refreshAtNextSlot() {
    _nextSlotRefresh?.cancel();
    final now=DateTime.now();
    // checkedToday is civil-day scoped, including legacy schedules.
    DateTime next = DateTime(now.year, now.month, now.day + 1);
    for (final habit in _controller.habits) {
      if (habit.scheduleRule.isEmpty) continue;
      try {
        final rule = HabitScheduleRule.fromJson(habit.scheduleRule,
            legacyFrequency: habit.frequency);
        if (rule.validationError != null) continue;
        final times = rule.nextAfter(now, count: 1);
        if (times.isNotEmpty && times.first.isBefore(next)) next = times.first;
      } on FormatException {
        // Invalid imported plans cannot prevent the day refresh.
      } on TypeError {
        // Do not invent a plan.
      }
    }
    final delay = next.difference(now) + const Duration(seconds: 2);
    _nextSlotRefresh=Timer(delay, () { if(mounted) unawaited(_reloadHabitsAndSummary()); });
  }



  void _message(String text) {
    if (!mounted) return;
    FxNotice.showContent(context, Text(text));
  }

  /// 习惯本体成功后标签关联可能单独失败（尤其云端模式），不能说
  /// “创建失败”再让用户重建，否则已有习惯会被重复创建。
  Future<bool> _saveHabitTags(int habitId, List<int> ids, String action,
      ({int generation, int? account}) scope) async {
    try {
      await _requireEditorScope(scope);
      final repository = widget.tagLinksRepository == null
          ? TagLinksRepository(editorScope: scope) : _tagLinks;
      await repository.replaceFor(TagLinkedEntity.habit, habitId, ids);
      return true;
    } catch (e) {
      FxNotice.recordError('习惯标签保存失败', e);
      if (mounted) {
        FxNotice.showContent(
          context,
          Text('习惯已$action，但标签保存失败。原习惯仍保留。'),
          variant: FxNoticeVariant.warning,
          action: FxNoticeAction(
            label: '重试保存标签',
            onPressed: () async {
              final ok = await _saveHabitTags(habitId, ids, action, scope);
              if (ok) _message('标签已补充保存');
            },
          ),
        );
      }
      return false;
    }
  }

  Future<void> _createHabit() async {
    if (_editingHabit) return;
    _editingHabit = true;
    try {
      final scope = await _captureEditorScope();
      final draftKey = (generation: scope.generation, account: scope.account, habitId: null as int?);
      if (!mounted) return;
      Future<void> save(HabitEditorValue value) async {
        await _requireEditorScope(scope);
        final created = await _controller.create(
          writeRepository: _editorWriteRepository(scope),
          name: value.name,
          icon: value.icon,
          color: value.color,
          frequency: value.frequency,
          scheduleRule: value.scheduleRule,
          recordType: value.recordType,
          recordUnit: value.recordUnit,
          recordTimeLabel: value.recordTimeLabel,
          allowMultiplePerDay: value.allowMultiplePerDay,
          goalPeriod: value.goalPeriod,
          goalMetric: value.goalMetric,
          goalValue: value.goalValue,
          targetDays: value.targetDays,
          systemTagId: value.systemTagId,
          preferredPeriod: value.preferredPeriod,
          durationMin: value.durationMin,
          generateTask: value.generateTask,
          showCheckinDialog: value.showCheckinDialog,
          specificTime: value.specificTime,
          reminderAt: value.reminderAt,
        );
        _editorDrafts.remove(draftKey);
        // The habit write succeeded; an expired scope is not an unknown
        // receipt and must not create a replayable draft.
        if (!await _editorScopeMatches(scope)) return;
        if (value.tagIds != null &&
            value.tagIds!.isNotEmpty &&
            !await _saveHabitTags(
                created.id, List<int>.from(value.tagIds!), '创建', scope)) {
          return;
        }
        _message('习惯已创建');
        try { await NotificationService().scheduleHabitReminders(); }
        catch (_) { _message('习惯已保存，但提醒调度暂时失败'); }
      }

      if (widget.editor == null) {
        await HabitEditorDialog.show(context,
            onSubmit: save,
            initialValue: _editorDrafts[draftKey],
            onUnconfirmed: (value) => _editorDrafts[draftKey] = value,
            onReceiptReviewed: () => _editorDrafts.remove(draftKey));
      } else {
        final value = await widget.editor!(context);
        if (value != null && mounted) await save(value);
      }
    } catch (e) {
      _message('创建结果未确认，请先在习惯列表核对，避免重复创建：$e');
    } finally {
      _editingHabit = false;
    }
  }

  Future<void> _editHabit(Habit habit) async {
    if (_editingHabit) return;
    _editingHabit = true;
    try {
      final scope = await _captureEditorScope();
      if (scope.account != null && scope.account != habit.userId) {
        throw const HabitCheckinRejected('习惯不属于当前账号，请刷新列表');
      }
      final draftKey = (generation: scope.generation, account: scope.account, habitId: habit.id);
      if (!mounted) return;
      Future<String?> loadEarliestLogDate() async {
        await _requireEditorScope(scope);
        final logs = await _occurrenceRepository.logsForVerification(habit.id);
        await _requireEditorScope(scope);
        if (logs.any((log) => log.habitId != habit.id)) {
          throw StateError('历史记录来源未确认');
        }
        String? earliest;
        for (final log in logs) {
          if (earliest == null || log.date.compareTo(earliest) < 0) earliest = log.date;
        }
        return earliest;
      }
      Future<void> save(HabitEditorValue value) async {
        await _requireEditorScope(scope);
        await _controller.update(
          habit,
          writeRepository: _editorWriteRepository(scope),
          name: value.name,
          icon: value.icon,
          color: value.color,
          frequency: value.frequency,
          scheduleRule: value.scheduleRule,
          recordType: value.recordType,
          recordUnit: value.recordUnit,
          recordTimeLabel: value.recordTimeLabel,
          allowMultiplePerDay: value.allowMultiplePerDay,
          goalPeriod: value.goalPeriod,
          goalMetric: value.goalMetric,
          goalValue: value.goalValue,
          targetDays: value.targetDays,
          systemTagId: value.systemTagId,
          updateSystemTag: true,
          preferredPeriod: value.preferredPeriod,
          durationMin: value.durationMin,
          generateTask: value.generateTask,
          showCheckinDialog: value.showCheckinDialog,
          specificTime: value.specificTime,
          reminderAt: value.reminderAt,
        );
        _editorDrafts.remove(draftKey);
        // The habit write succeeded; an expired scope is not an unknown
        // receipt and must not create a replayable draft.
        if (!await _editorScopeMatches(scope)) return;
        if (value.tagIds != null &&
            !await _saveHabitTags(
                habit.id, List<int>.from(value.tagIds!), '更新', scope)) {
          return;
        }
        _message('习惯已更新');
        try { await NotificationService().scheduleHabitReminders(); }
        catch (_) { _message('习惯已更新，但提醒调度暂时失败'); }
      }

      if (widget.editor == null) {
        await HabitEditorDialog.show(context,
            habit: habit,
            onSubmit: save,
            loadEarliestLogDate: habit.scheduleRule.isEmpty ? loadEarliestLogDate : null,
            initialValue: _editorDrafts[draftKey],
            onUnconfirmed: (value) => _editorDrafts[draftKey] = value,
            onReceiptReviewed: () => _editorDrafts.remove(draftKey));
      } else {
        final value = await widget.editor!(context, habit: habit);
        if (value != null && mounted) await save(value);
      }
    } catch (e) {
      _message('更新结果未确认，请先查看习惯详情再重试：$e');
    } finally {
      _editingHabit = false;
    }
  }

  // The same habit may be triggered from the card, week dots and long-press.
  // Guard the whole dialog + write lifecycle, not only the final API request.
  Future<void> _runHabitAction(
    Habit habit,
    Future<void> Function() action,
  ) async {
    if (!_pendingHabitActions.add(habit.id)) return;
    setState(() {});
    try {
      await action();
    } finally {
      _pendingHabitActions.remove(habit.id);
      if (mounted) setState(() {});
    }
  }

  HabitRepository get _occurrenceRepository => widget.repository ?? HabitRepository();
  final Map<int, List<Map<String, dynamic>>> _cancelledHistory = {};
  final Set<int> _occurrenceReadFailed = {};

  bool _hasConcreteSchedule(Habit habit) => habit.supportsOccurrenceCancellation &&
      habit.scheduleRule['kind'] != 'goal' &&
      (habit.scheduleRule.isNotEmpty || habit.frequency == 'daily');

  List<Map<String,dynamic>> _occurrenceRows(Map<String,dynamic> result,String key) =>
      (result[key] as List).map((row) => Map<String,dynamic>.from(row as Map)).toList();

  Future<void> _loadOccurrenceHistory(Habit habit) async {
    if (!habit.supportsOccurrenceCancellation) return;
    final generation = DataModeManager().generation;
    try {
      final result = await _occurrenceRepository.getOccurrences(habit.id);
      if (!mounted || generation != DataModeManager().generation) return;
      final history = _occurrenceRows(result, 'cancellations');
      setState(() {
        _cancelledHistory[habit.id] = history;
        _occurrenceReadFailed.remove(habit.id);
      });
    } catch (_) {
      if (mounted && generation == DataModeManager().generation) {
        setState(() => _occurrenceReadFailed.add(habit.id));
      }
    }
  }

  bool _isOccurrenceCancelled(Map<String,dynamic> row) =>
      row['cancelled'] == true || row['cancelled'] == 1;

  String _occurrenceLabel(Map<String,dynamic> row) {
    final clock = row['planned_time'] as String?;
    return clock == null || clock.isEmpty ? '${row['date']}' : '${row['date']} $clock';
  }

  Future<Map<String,dynamic>?> _chooseOccurrence(String title,
      List<Map<String,dynamic>> rows, String actionLabel) =>
      FxDialog.show<Map<String,dynamic>>(
        context: context, title: title, width: 420,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 330),
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: rows.length,
            itemBuilder: (ctx, index) => FxListTile(
              title: Text(_occurrenceLabel(rows[index])),
              subtitle: Text(rows[index]['source_id'] == null ? actionLabel : '来自飞书 · $actionLabel'),
              onTap: () => Navigator.of(ctx).pop(rows[index]),
            ),
          ),
        ),
      );

  Future<void> _rescheduleHabitReminders() async {
    try {
      await NotificationService().scheduleHabitReminders();
    } catch (_) {
      if (mounted) _message('排期已保存，提醒未更新，请检查通知设置');
    }
  }

  Future<void> _changeOccurrence(Habit habit,Map<String,dynamic> row,
      {required bool cancelled,bool offerUndo=true}) async {
    final generation = DataModeManager().generation;
    try {
      final reply = await _occurrenceRepository.setOccurrenceCancellation(habit.id,
        date: row['date'] as String, key: row['occurrence_key'] as String,
        cancelled: cancelled, revision: row['revision'] as int);
      if (!mounted || generation != DataModeManager().generation) return;
      if (_isOccurrenceCancelled(reply) != cancelled ||
          reply['occurrence_key'] != row['occurrence_key'] ||
          reply['revision'] != (row['revision'] as int) + 1) {
        throw StateError('排期回执未确认');
      }
      await _controller.load();
      if (_expandedHabitId == habit.id) await _loadOccurrenceHistory(habit);
      unawaited(_rescheduleHabitReminders());
      if (!mounted || generation != DataModeManager().generation) return;
      final cloudToday = !DataModeManager().isLocal && row['date'] == LocalTimeBoundary.dateKey(DateTime.now());
      FxNotice.show(context,cancelled ? '本次排期已取消' : '本次排期已恢复',
        description: cloudToday ? '飞书同步结果可在每日 TODO 工作区核对' : null,
        placement: offerUndo ? FxNoticePlacement.undo : FxNoticePlacement.top,
        action: offerUndo ? FxButton(label:'撤销', size:FxButtonSize.sm,
          variant:FxButtonVariant.ghost, onPressed: (){
            if (!mounted || generation != DataModeManager().generation) return;
            unawaited(_runHabitAction(habit,() => _changeOccurrence(
              habit,reply,cancelled:!cancelled,offerUndo:false)));
          }) : null);
    } catch (_) {
      if (!mounted || generation != DataModeManager().generation) return;
      await _controller.load();
      if (_expandedHabitId == habit.id) await _loadOccurrenceHistory(habit);
      _message('排期变更未确认，已请求刷新，请先核对最新状态');
    }
  }

  Future<void> _pickOccurrence(Habit habit,{DateTime? date,bool restore=false}) =>
      _runHabitAction(habit, () async {
        final generation = DataModeManager().generation;
        try {
          final result = await _occurrenceRepository.getOccurrences(habit.id,
              date:date == null ? null : LocalTimeBoundary.dateKey(date));
          if (!mounted || generation != DataModeManager().generation) return;
          final rows = _occurrenceRows(result,'slots').where((row) =>
              row['checked'] != true && _isOccurrenceCancelled(row) == restore).toList();
          if (rows.isEmpty) {
            _message(restore ? '没有可恢复的排期' : '所选日期没有可以取消的排期');
            return;
          }
          final target = rows.length == 1 ? rows.single : await _chooseOccurrence(
            restore ? '选择要恢复的排期' : '选择要取消的排期', rows, restore ? '恢复本次排期' : '取消本次排期');
          if (mounted && generation == DataModeManager().generation && target != null) {
            await _changeOccurrence(habit,target,cancelled:!restore);
          }
        } catch (_) {
          _message('排期读取失败，请刷新后重试');
        }
      });

  Future<void> _choosePastCancellation(Habit habit) async {
    final now = DateTime.now();
    final yesterday = DateTime(now.year,now.month,now.day-1);
    final created = DateTime(habit.createdAt.year,habit.createdAt.month,habit.createdAt.day);
    if (created.isAfter(yesterday)) {
      _message('还没有可取消的历史排期');
      return;
    }
    final date = await showFxDatePicker(context:context,initialDate:yesterday,
      firstDate:created,lastDate:yesterday,title:'选择要取消的排期日期');
    if (mounted && date != null) await _pickOccurrence(habit,date:date);
  }

  Widget _occurrenceMenu(Habit habit) => FxMenu<String>(
    key: ValueKey('habit.schedule.menu.${habit.id}'),
    tooltip:'排期操作',
    enabled: !_pendingHabitActions.contains(habit.id),
    child:const SizedBox(width:SlowlightControlSize.minTouchTarget,
      height:SlowlightControlSize.minTouchTarget,child:Icon(LucideIcons.ellipsis,size:20)),
    itemBuilder: (_) => [
      if (!habit.checkedToday || habit.canCheckIn == true || habit.currentSlotCancelled)
        FxMenuItem<String>(value:'today',child:Text(habit.currentSlotCancelled ? '恢复本次排期' : '取消本次排期')),
      const FxMenuItem<String>(value:'history',child:Text('补记历史取消')),
    ],
    onSelected: (value) {
      if (value == 'today') {
        unawaited(_pickOccurrence(habit,restore:habit.currentSlotCancelled));
      } else {
        unawaited(_choosePastCancellation(habit));
      }
    },
  );

  Widget _occurrenceHistory(Habit habit) {
    final rows = _cancelledHistory[habit.id] ?? const <Map<String,dynamic>>[];
    if (rows.isEmpty && !_occurrenceReadFailed.contains(habit.id)) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start,children:[
      if (rows.isNotEmpty) ...[
        const SizedBox(height:SlowlightSpacing.md),
        for (final row in rows.take(2))
          FxListTile(title:Text(_occurrenceLabel(row)),
            subtitle:Text(row['source_id'] == null ? '已取消' : '已取消 · 来自飞书'),
            trailing:FxButton(label:'恢复',size:FxButtonSize.sm,variant:FxButtonVariant.ghost,
              onPressed:_pendingHabitActions.contains(habit.id) ? null :
                () => unawaited(_runHabitAction(habit,() => _changeOccurrence(habit,row,cancelled:false))))),
        if (rows.length > 2)
          FxButton(label:'查看全部取消记录',variant:FxButtonVariant.link,onPressed:() async {
            final selected = await _chooseOccurrence('已取消的排期', rows, '恢复本次排期');
            if (mounted && selected != null) {
              await _runHabitAction(habit,() => _changeOccurrence(habit,selected,cancelled:false));
            }
          }),
      ],
      if (_occurrenceReadFailed.contains(habit.id))
        FxButton(label:'重新读取排期',variant:FxButtonVariant.link,
          onPressed:() => unawaited(_loadOccurrenceHistory(habit))),
    ]);
  }

  Future<void> _toggleToday(Habit habit) =>
      _runHabitAction(habit, () => _toggleTodayInternal(habit));

  Future<void> _toggleTodayInternal(Habit habit) async {
    if (habit.checkedToday && !habit.allowsMultipleRecordsToday && habit.canCheckIn != true) {
      final confirmed = await FxDialog.confirm(
        context: context,
        title: '取消打卡',
        content: '确定取消今天「${habit.name}」的打卡？连续天数将重新计算。',
        confirmText: '取消打卡',
      );
      if (confirmed != true || !mounted) return;
      try {
        await _controller.uncheckIn(habit);
        unawaited(_refreshTodayLogCount());
        _message('已取消今天的打卡');
      } catch (_) {
        // The write may have committed before the response was lost.
        await _reloadHabitsAndSummary();
        _message('取消打卡结果未确认，请核对最新记录');
      }
      return;
    }
    await _record(habit);
  }

  Future<void> _openDetailedCheckin(Habit habit) =>
      _runHabitAction(habit, () async {
        HapticFeedback.mediumImpact();
        if (habit.checkedToday && !habit.allowsMultipleRecordsToday && habit.canCheckIn != true) {
          _message('今天已记录；请在历史明细中查看');
          return;
        }
        await _record(habit, detailed: true);
      });

  Future<void> _record(Habit habit,
      {bool detailed = false, DateTime? date}) async {
    var attempted = false;
    final saved = await recordHabit(
      context,
      habit: habit,
      detailed: detailed,
      recordDate: date,
      submit: (value) async {
        attempted = true;
        final confirmedDate = value['confirmed_off_schedule_date'] as String?;
        await _controller.checkIn(
          habit,
          date: date == null ? confirmedDate : HabitScheduleRule.dayKey(date),
          confirmedOffScheduleDate: confirmedDate,
          durationMin: value['duration_min'] as int?,
          countValue: value['count_value'] as int?,
          occurredAt: value['occurred_at'] as String?,
          period: value['period'] as String?,
          note: value['note'] as String? ?? '',
          clientKey: value['client_key'] as String?,
        );
      },
    );
    if (attempted) {
      // Even a failed ACK may have committed remotely. Re-read the source
      // instead of retaining an old count as though no write happened.
      if (saved) {
        unawaited(_refreshTodayLogCount());
      } else {
        await _reloadHabitsAndSummary();
      }
    }
    if (saved) {
      _message(date == null ? '已记录「${habit.name}」' : '补卡已记录');
    }
  }

  Future<void> _backfill(Habit habit) =>
      _runHabitAction(habit, () => _backfillInternal(habit));

  Future<void> _backfillInternal(Habit habit) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final created = DateTime(
      habit.createdAt.year,
      habit.createdAt.month,
      habit.createdAt.day,
    );
    final rule = habit.scheduleRule.isEmpty ? null : HabitScheduleRule.fromJson(
      habit.scheduleRule, legacyFrequency: habit.frequency,
    );
    if (rule?.kind == 'interval' && rule?.unit == 'hour') {
      _message('小时计划需要具体发生时点，不能只按日期补记');
      return;
    }
    final anchor = rule?.anchor;
    final earliest = anchor != null && anchor.isAfter(created) ? anchor : created;
    if (earliest.isAfter(today)) {
      _message('尚未到达习惯起算日期');
      return;
    }
    // 今天使用正常打卡；补记只允许已过去、且不早于起算日的日期。
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    if (earliest.isAfter(yesterday)) {
      _message('还没有可补记的历史日期；今天可直接打卡');
      return;
    }
    final date = await showFxDatePicker(
      context: context,
      initialDate: yesterday,
      firstDate: earliest,
      lastDate: yesterday,
      title: '选择补卡日期',
    );
    if (date == null || !mounted) return;
    await _record(habit, detailed: true, date: date);
  }

  Future<void> _delete(Habit habit) =>
      _runHabitAction(habit, () => _deleteInternal(habit));

  Future<void> _deleteInternal(Habit habit) async {
    final confirmed = await FxDialog.confirm(
      context: context,
      title: '删除习惯',
      content: '确定删除「${habit.name}」吗？',
      confirmText: '删除',
      destructive: true,
    );
    if (confirmed != true || !mounted) return;
    try {
      await _controller.delete(habit);
      if (!mounted) return;
      if (_expandedHabitId == habit.id) {
        setState(() => _expandedHabitId = null);
      }
      unawaited(_refreshTodayLogCount());
      _message('习惯已删除');
    } catch (_) {
      await _reloadHabitsAndSummary();
      _message('删除习惯结果未确认，请核对列表');
    }
  }

  Future<void> _toggleExpanded(Habit habit) async {
    if (_expandedHabitId == habit.id) {
      setState(() => _expandedHabitId = null);
      return;
    }
    setState(() => _expandedHabitId = habit.id);
    try {
      await Future.wait([_controller.loadLogs(habit.id),_loadOccurrenceHistory(habit)]);
    } catch (_) {
      _message('近期记录暂时无法获取，可以稍后重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (readPhase(confirmed: _hasLoadedHabits || _controller.habits.isNotEmpty,
        loading: _controller.loading, failed: _controller.error != null)
        == ReadPhase.initialLoading) {
      return const FxSkeletonPage(kind: FxSkeletonPageKind.habits);
    }
    final all = _controller.habits;
    final visible = all
        .where((habit) => switch (_filter) {
              1 => !habit.checkedToday && !habit.currentSlotCancelled,
              2 => habit.checkedToday,
              _ => true,
            })
        .toList(growable: false);
    return FxRefresh(
      onRefresh: _reloadHabitsAndSummary,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: SlowlightPageInsets.scroll(context, bottom: 88),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 980),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!widget.titleProvidedByShell) ...[
                    _header(),
                    const SizedBox(height: SlowlightSpacing.xl),
                  ],
                  if (_controller.error != null) ...[
                    FxCard(
                      padding: const EdgeInsets.all(SlowlightSpacing.xl),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('习惯加载失败，显示的记录可能不是最新的。',
                              style: SlowlightTypography.secondary(context)),
                          const SizedBox(height: SlowlightSpacing.md),
                          FxButton(
                            label: '重新加载',
                            icon: LucideIcons.refreshCw,
                            variant: FxButtonVariant.outline,
                            size: FxButtonSize.sm,
                            onPressed: _reloadHabitsAndSummary,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: SlowlightSpacing.xl),
                  ],
                  _summaryBar(),
                  if (all.isNotEmpty &&
                      (!SlowlightPlatformDensity.usesMobileTouchTargets ||
                          !widget.titleProvidedByShell)) ...[
                    const SizedBox(height: SlowlightSpacing.md),
                    _filters(),
                  ],
                  const SizedBox(height: SlowlightSpacing.xl),
                  if (all.isEmpty && _controller.error == null)
                    FxEmptyState(
                      icon: LucideIcons.repeat,
                      title: '还没有创建习惯',
                      action: FxButton(
                        label: '创建第一个习惯',
                        icon: LucideIcons.plus,
                        variant: FxButtonVariant.link,
                        onPressed: createHabit,
                      ),
                    )
                  else if (all.isNotEmpty && visible.isEmpty)
                    FxEmptyState(
                      icon: LucideIcons.listFilter,
                      title: '当前筛选没有习惯',
                      action: FxButton(
                        label: '查看全部习惯',
                        variant: FxButtonVariant.outline,
                        onPressed: () => setState(() => _filter = 0),
                      ),
                    )
                  else
                    ...visible.map(_habitCard),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _header() {
    return FxActionBar(
      stackBelow: 280,
      leading: Text('习惯', style: SlowlightTypography.pageTitle(context)),
      actions: [
        _addButton(),
      ],
    );
  }

  Widget _summaryBar() {
    final theme = Theme.of(context);
    final caption = SlowlightTypography.caption(context).copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    if (_controller.error != null) {
      return FxActionBar(
        stackBelow: 280,
        leading: Text('习惯概况待核对', style: caption),
        actions: [if (widget.titleProvidedByShell && !SlowlightPlatformDensity.usesMobileTouchTargets) _addButton()],
      );
    }
    final counts = habitOverviewCounts(_controller.habits);
    final records = _todayLogCount == null
        ? '今日日志待核对'
        : '今日日志 ${_todayLogCount} 条';
    final period = counts.targets == 0
        ? '本期达标 —'
        : '本期达标 ${counts.met}/${counts.targets}';
    if (SlowlightPlatformDensity.usesMobileTouchTargets) {
      return FxActionBar(
        stackBelow: 280,
        leading: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${counts.total} 个习惯 · 今日 ${counts.recordedToday} 个有记录',
                style: caption),
            const SizedBox(height: SlowlightSpacing.xs),
            Text('$records · $period', style: caption),
          ],
        ),
        actions: [if (widget.titleProvidedByShell && !SlowlightPlatformDensity.usesMobileTouchTargets) _addButton()],
      );
    }
    return FxActionBar(
      stackBelow: 560,
      leading: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: SlowlightSpacing.xl,
        runSpacing: SlowlightSpacing.md,
        children: [
          FxChip(
            label: '${counts.total} 个习惯',
            variant: FxChipVariant.outline,
            backgroundColor: fxSubtleSurface(context),
            foregroundColor: theme.colorScheme.onSurfaceVariant,
            borderColor: theme.colorScheme.outline,
            borderRadius: SlowlightRadius.pill,
          ),
          Text('今日 ${counts.recordedToday} 个有记录', style: caption),
          Text(records, style: caption),
          Text(period, style: caption),
        ],
      ),
      actions: [if (widget.titleProvidedByShell && !SlowlightPlatformDensity.usesMobileTouchTargets) _addButton()],
    );
  }

  Widget _addButton() => FxButton(
        label: '添加习惯',
        icon: LucideIcons.plus,
        size: FxButtonSize.sm,
        variant: SlowlightPlatformDensity.usesMobileTouchTargets
            ? FxButtonVariant.outline
            : FxButtonVariant.primary,
        onPressed: createHabit,
      );

  Widget _filters() {
    final total = _controller.habits.length;
    final mobile = SlowlightPlatformDensity.usesMobileTouchTargets;
    if (total == 0) return const SizedBox.shrink();
    final segments = FxSegmented(
      labels: mobile
          ? const ['全部', '今日未记录', '今日有记录']
          : const ['全部', '待记录', '已记录'],
      selectedIndex: _filter,
      onChanged: (index) => setState(() => _filter = index),
      itemKeys: const [
        ValueKey('habits.filter_all'),
        ValueKey('habits.filter_pending'),
        ValueKey('habits.filter_done'),
      ],
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: mobile
          ? SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: segments,
            )
          : segments,
    );
  }

  Widget _habitCard(Habit habit) {
    final theme = Theme.of(context);
    final expanded = _expandedHabitId == habit.id;
    final color = _parseColor(habit.color);
    final mobile = SlowlightPlatformDensity.usesMobileTouchTargets;
    final planTime = HabitScheduleRule.planTimeLabel(habit.scheduleRule,
        legacyTime: habit.specificTime);
    final meta = _habitMeta(habit, planTime);
    return Padding(
      key: habit.id == widget.focusHabitId ? _focusedHabitKey : null,
      padding: const EdgeInsets.only(bottom: SlowlightSpacing.md),
      child: FxCard(
        key: ValueKey('habits.card.${habit.id}'),
        padding: EdgeInsets.symmetric(
          horizontal: SlowlightSpacing.xl,
          vertical: mobile ? SlowlightSpacing.md : SlowlightSpacing.xl,
        ),
        color: fxSurface(context),
        borderRadius: SlowlightRadius.lg,
        border: Border.all(color: theme.colorScheme.outlineVariant),
        expanded: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final largeText =
                    MediaQuery.textScalerOf(context).scale(1) >= 1.3;
                final narrow = constraints.maxWidth < 270 || (largeText && MediaQuery.textScalerOf(context).scale(1) >= 1.8);
                final usesCheckbox = _usesTodayCheckbox(habit);
                final actionWidth = (usesCheckbox
                    ? SlowlightControlSize.minTouchTarget
                    : (mobile ? _mobileTodayActionWidth : _todayActionWidth) *
                        MediaQuery.textScalerOf(context).scale(1));
                if (narrow) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _habitHeading(habit, color, planTime),
                      const SizedBox(height: SlowlightSpacing.md),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Wrap(crossAxisAlignment:WrapCrossAlignment.center,children:[
                          _todayButton(habit),
                          if (_hasConcreteSchedule(habit)) _occurrenceMenu(habit),
                        ]),
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: _habitHeading(habit, color, planTime)),
                    const SizedBox(width: SlowlightSpacing.md),
                    SizedBox(
                      width: actionWidth,
                      child: _todayButton(habit, expanded: true),
                    ),
                    if (_hasConcreteSchedule(habit)) _occurrenceMenu(habit),
                  ],
                );
              },
            ),
            const SizedBox(height: SlowlightSpacing.xs),
            LayoutBuilder(builder: (context, constraints) {
              final details = FxButton(
                key: ValueKey('habits.details.${habit.id}'),
                label: mobile
                    ? (expanded ? '收起' : '详情')
                    : (expanded ? '收起详情' : '查看详情'),
                icon:
                    expanded ? LucideIcons.chevronUp : LucideIcons.chevronRight,
                size: FxButtonSize.sm,
                variant: FxButtonVariant.link,
                onPressed: () => _toggleExpanded(habit),
              );
              final label = Text(
                  meta.isEmpty ? '最近 7 天' : meta,
                  key: ValueKey('habits.meta.${habit.id}'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: SlowlightTypography.caption(context).copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ));
              final scale = MediaQuery.textScalerOf(context).scale(1);
              if (mobile) {
                if (scale >= 1.8 || constraints.maxWidth < 270) {
                  return Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: SlowlightSpacing.md,
                    children: [label, SizedBox(width: 110, child: _weekDots(habit)), details],
                  );
                }
                return Row(children: [
                  Expanded(child: label),
                  const SizedBox(width: SlowlightSpacing.md),
                  SizedBox(width: 73, child: _weekDots(habit)),
                  details,
                ]);
              }
              if (constraints.maxWidth >= 460 * scale) {
                return Row(children: [
                  Expanded(child: label),
                  const SizedBox(width: SlowlightSpacing.md),
                  SizedBox(width: 7 * 36.0, child: _weekDots(habit)),
                  details,
                ]);
              }
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FxActionBar(
                        leading: label, actions: [details], stackBelow: 0),
                    _weekDots(habit),
                  ]);
            }),
            _animateDetails(
              context,
              habit.id,
              expanded
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(height: mobile
                            ? SlowlightSpacing.md
                            : SlowlightSpacing.xl),
                        FxSeparator.horizontal(
                            margin: EdgeInsets.zero,
                            color: theme.colorScheme.outlineVariant),
                        const SizedBox(height: SlowlightSpacing.xl),
                        if (mobile) ...[
                          _mobileMonthSummary(habit),
                          if (habit.goalHistory.isNotEmpty) ...[
                            const SizedBox(height: SlowlightSpacing.xs),
                            Text(_goalRevisionSummary(habit),
                                style: SlowlightTypography.caption(context)),
                          ],
                          const SizedBox(height: SlowlightSpacing.xl),
                          FxSeparator.horizontal(
                              margin: EdgeInsets.zero,
                              color: theme.colorScheme.outlineVariant),
                          const SizedBox(height: SlowlightSpacing.md),
                          Row(
                            children: [
                              Text(habit.supportsOccurrenceCancellation ? '排期与打卡' : '最近记录',
                                  style: SlowlightTypography.fieldLabel(context)),
                              const Spacer(),
                              if (_controller.hasLoadedLogs(habit.id))
                                Text(
                                  '${_controller.logsFor(habit.id).length} 条',
                                  style: SlowlightTypography.caption(context)
                                      .copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                          _logs(habit, color),
                          _occurrenceHistory(habit),
                          const SizedBox(height: SlowlightSpacing.xs),
                        ] else ...[
                        _stats(habit),
                        if (habit.goalHistory.isNotEmpty) ...[
                          const SizedBox(height: SlowlightSpacing.xs),
                          Text(_goalRevisionSummary(habit),
                              style: SlowlightTypography.caption(context)),
                        ],
                        const SizedBox(height: SlowlightSpacing.xl),
                        FxResponsiveFormGrid(
                          minColumnWidth: 240,
                          children: [
                            Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('本月记录',
                                      style: SlowlightTypography.fieldLabel(context)),
                                  const SizedBox(height: SlowlightSpacing.md),
                                  _heatmap(habit),
                                ]),
                            Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(habit.supportsOccurrenceCancellation ? '排期与打卡' : '最近记录',
                                      style: SlowlightTypography.fieldLabel(context)),
                                  const SizedBox(height: SlowlightSpacing.md),
                                  _logs(habit, color),
                          _occurrenceHistory(habit),
                                ]),
                          ],
                        ),
                        const SizedBox(height: SlowlightSpacing.xl),
                        ],
                        if (!mobile)
                          FxSeparator.horizontal(
                            margin: EdgeInsets.zero,
                            color: theme.colorScheme.outlineVariant,
                          ),
                        const SizedBox(height: SlowlightSpacing.md),
                        FxActionBar(
                          stackBelow: 280,
                          actions: [
                            FxButton(
                              label: '补卡',
                              icon: LucideIcons.calendarPlus,
                              variant: FxButtonVariant.outline,
                              size: FxButtonSize.sm,
                              onPressed: () => unawaited(_backfill(habit)),
                            ),
                            FxButton(
                              label: '编辑',
                              icon: LucideIcons.pencil,
                              variant: mobile
                                  ? FxButtonVariant.ghost
                                  : FxButtonVariant.outline,
                              size: FxButtonSize.sm,
                              onPressed: () => unawaited(_editHabit(habit)),
                            ),
                            FxMenu<String>(
                              key: ValueKey('habit.more.menu.${habit.id}'),
                              tooltip: '更多操作',
                              onSelected: (value) {
                                if (value == 'delete') _delete(habit);
                              },
                              itemBuilder: (_) => const [
                                FxMenuItem(
                                  value: 'delete',
                                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                                    const Icon(LucideIcons.trash2, size: SlowlightIconSize.sm),
                                    const SizedBox(width: SlowlightSpacing.md),
                                    const Text('删除习惯'),
                                  ]),
                                ),
                              ],
                              child: mobile
                                  ? const SizedBox(
                                      width: SlowlightControlSize.minTouchTarget,
                                      height: SlowlightControlSize.minTouchTarget,
                                      child: Icon(LucideIcons.ellipsis,
                                          size: SlowlightIconSize.md),
                                    )
                                  : const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: SlowlightSpacing.xl,
                                        vertical: SlowlightSpacing.md,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(LucideIcons.ellipsis,
                                              size: SlowlightIconSize.sm),
                                          SizedBox(width: SlowlightSpacing.xs),
                                          Text('更多'),
                                        ],
                                      ),
                                    ),
                            ),
                          ],
                        ),
                      ],
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _animateDetails(BuildContext context, int habitId, Widget child) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return AnimatedSize(
      key: ValueKey('habits.motion.$habitId'),
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: child,
    );
  }

  Widget _habitHeading(Habit habit, Color color, String planTime) {
    final theme = Theme.of(context);
    final mobile = SlowlightPlatformDensity.usesMobileTouchTargets;
    return FxInkWell(
      key: ValueKey('habits.expand.${habit.id}'),
      borderRadius: BorderRadius.circular(SlowlightRadius.md),
      onTap: () => _toggleExpanded(habit),
      onLongPress: () => _openDetailedCheckin(habit),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            Container(
              key: ValueKey('habits.icon.${habit.id}'),
              width: mobile ? 32 : 40,
              height: mobile ? 32 : 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: mobile ? fxSubtleSurface(context) : color.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(SlowlightRadius.md),
              ),
              child: Text(habit.icon,
                  style: SlowlightTypography.cardTitle(context)),
            ),
            const SizedBox(width: SlowlightSpacing.xl),
            Expanded(
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: SlowlightSpacing.xs,
                runSpacing: SlowlightSpacing.xs,
                children: [
                  Text(
                    habit.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: SlowlightTypography.cardTitle(context),
                  ),
                  if (planTime.isNotEmpty)
                    Text(
                      planTime,
                      key: ValueKey('habits.plan_time.${habit.id}'),
                      semanticsLabel: '计划时间 $planTime',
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
    );
  }

  bool _usesTodayCheckbox(Habit habit) =>
      SlowlightPlatformDensity.usesMobileTouchTargets &&
      !habit.currentSlotCancelled &&
      !habit.allowsMultipleRecordsToday &&
      !(habit.checkedToday && habit.canCheckIn == true);

  Widget _todayButton(Habit habit, {bool expanded = false}) {
    if (habit.currentSlotCancelled) {
      return const FxChip(label:'已取消');
    }
    final canAppend = habit.allowsMultipleRecordsToday;
    final pending = _pendingHabitActions.contains(habit.id);
    if (_usesTodayCheckbox(habit)) {
      return Semantics(
        label: '${habit.name} · ${habit.checkedToday ? '已记录，点击可撤销' : '记录今天'}',
        child: SizedBox(
          key: ValueKey('habits.today.${habit.id}'),
          width: SlowlightControlSize.minTouchTarget,
          height: SlowlightControlSize.minTouchTarget,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: pending ? null : () => _toggleToday(habit),
            child: Center(
              child: pending
                  ? const FxSpinner(size: 14, semanticsLabel: '处理中')
                  : FxCheckbox(
                      value: habit.checkedToday,
                      onChanged: (_) => _toggleToday(habit),
                    ),
            ),
          ),
        ),
      );
    }
    final completed = habit.checkedToday &&
        !canAppend &&
        habit.canCheckIn != true;
    final theme = Theme.of(context);
    final mobile = SlowlightPlatformDensity.usesMobileTouchTargets;
    // Keep the action subtle in both themes while using the existing
    // success semantic color instead of a page-specific color constant.
    final actionColor = Color.lerp(
      AppTheme.success,
      theme.colorScheme.onSurface,
      theme.brightness == Brightness.dark ? .08 : .38,
    )!;
    return FxButton(
      key: ValueKey('habits.today.${habit.id}'),
      label: pending
          ? '处理中'
          : canAppend || (habit.checkedToday && habit.canCheckIn == true)
          ? '新增记录'
          : habit.checkedToday
              ? '已记录'
              : '记录今天',
      icon: completed ? LucideIcons.circleCheck : LucideIcons.check,
      size: FxButtonSize.sm,
      expanded: expanded,
      variant: mobile ? FxButtonVariant.outline : FxButtonVariant.secondary,
      foregroundColor: mobile
          ? null
          : completed
              ? theme.colorScheme.onSurfaceVariant
              : actionColor,
      onPressed: pending ? null : () => _toggleToday(habit),
    );
  }

  Widget _stats(Habit habit) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final lastSeven =
        List.generate(7, (index) => DateTime(today.year, today.month, today.day - index));
    final checked = habit.checkedDays.toSet();
    final recentCount = lastSeven
        .where((day) =>
            checked.contains('${day.year}-${_two(day.month)}-${_two(day.day)}'))
        .length;
    // The summary API only supplies seven-day dots. All-time statistics
    // must come from the actual untruncated history after it has loaded.
    final historyKnown = _controller.hasLoadedLogs(habit.id);
    final historyDays = historyKnown
        ? _controller.logsFor(habit.id).map((log) => log.date).toSet().length
        : null;
    // 记录事实，不把不同频率的习惯统一当作“完成率”评判。
    final values = [
      ('${habit.streakCount}', '当前连续'),
      (historyDays?.toString() ?? '待核对', '已记录天数'),
      ('$recentCount / 7', '最近七天'),
    ];
    return FxResponsiveFormGrid(
      minColumnWidth: 140,
      maxColumns: 3,
      horizontalGap: SlowlightSpacing.md,
      verticalGap: SlowlightSpacing.md,
      children: values
          .map((item) => _miniStat(item.$1, item.$2))
          .toList(growable: false),
    );
  }

  Widget _miniStat(String value, String label, {bool mobileMonth = false}) {
    final theme = Theme.of(context);
    return Container(
      key: mobileMonth ? ValueKey('habits.month.stat.$label') : null,
      width: double.infinity,
      constraints: mobileMonth ? const BoxConstraints(minHeight: 48) : null,
      padding: EdgeInsets.symmetric(
        horizontal: mobileMonth ? SlowlightSpacing.xs : SlowlightSpacing.md,
        vertical: mobileMonth ? SlowlightSpacing.xs : SlowlightSpacing.md,
      ),
      decoration: mobileMonth
          ? null
          : BoxDecoration(
              color: fxSurface(context),
              border: Border.all(color: theme.colorScheme.outline),
              borderRadius: BorderRadius.circular(SlowlightRadius.md),
            ),
      child: Column(
        crossAxisAlignment:
            mobileMonth ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            value,
            style: (mobileMonth
                    ? SlowlightTypography.statValue(context)
                    : SlowlightTypography.cardTitle(context))
                .copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: SlowlightTypography.caption(context)
                .copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _mobileMonthSummary(Habit habit) {
    final now = DateTime.now();
    final monthPrefix = '${now.year}-${_two(now.month)}-';
    final loaded = _controller.hasLoadedLogs(habit.id);
    final logs = loaded
        ? _controller.logsFor(habit.id).where((log) => log.date.startsWith(monthPrefix)).toList()
        : <HabitLog>[];
    final days = logs.map((log) => log.date).toSet().length;
    final dayStat = _miniStat(
      loaded ? '$days' : '待核对', '记录天数', mobileMonth: true);
    final logStat = _miniStat(
      loaded ? '${logs.length}' : '待核对', '日志条数', mobileMonth: true);
    // The approved V4 heatmap uses compact 24dp squares, not a stretched
    // full-width calendar. Constrain only the calendar; keep the V4 two-column
    // information hierarchy, with stats on the left.
    final calendar = Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: HabitHeatmap.compactMaxWidth,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (loaded)
              HabitHeatmap(
                checkInDates: logs
                    .map((log) => DateTime.tryParse(log.date))
                    .whereType<DateTime>()
                    .toList(growable: false),
                month: now,
              )
            else ...[
              Text('${now.month} 月 · ${now.year}',
                  style: SlowlightTypography.caption(context)),
              const SizedBox(height: SlowlightSpacing.xs),
              Text('本月记录待读取',
                  style: SlowlightTypography.caption(context)),
            ],
          ],
        ),
      ),
    );
    return LayoutBuilder(builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(1);
      final wide = constraints.maxWidth >= (scale >= 1.3 ? 340 : 270);
      if (wide) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              // Same 0.65 : 1.4 ratio and 88dp minimum as V4 prototype.
              width: ((constraints.maxWidth - SlowlightSpacing.xl) * 65 / 205)
                  .clamp(88.0, constraints.maxWidth - 160)
                  .toDouble(),
              child: Column(children: [
                dayStat,
                const SizedBox(height: SlowlightSpacing.md),
                logStat,
              ]),
            ),
            const SizedBox(width: SlowlightSpacing.xl),
            Expanded(child: calendar),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(child: dayStat),
            const SizedBox(width: SlowlightSpacing.md),
            Expanded(child: logStat),
          ]),
          const SizedBox(height: SlowlightSpacing.md),
          calendar,
        ],
      );
    });
  }

  Widget _heatmap(Habit habit) {
    final scheme = Theme.of(context).colorScheme;
    if (!_controller.hasLoadedLogs(habit.id)) {
      return Text('本月记录待读取',
          style: SlowlightTypography.caption(context));
    }
    const labels = ['一', '二', '三', '四', '五', '六', '日'];
    final checked = _controller.logsFor(habit.id)
        .map((log) => log.date).toSet();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final first = DateTime(now.year, now.month, 1);
    final leadingDays = first.weekday - 1;
    final daysInMonth = DateTime(now.year, now.month + 1, 0).day;
    // Months requiring six calendar rows must not silently lose their
    // final dates (e.g. November 2026 ends on a sixth-row Monday).
    final gridLength = ((leadingDays + daysInMonth + 6) ~/ 7) * 7;
    final start = DateTime(now.year, now.month, 1 - leadingDays);
    final days = List.generate(gridLength,
        (index) => DateTime(start.year, start.month, start.day + index));
    final largeText = MediaQuery.textScalerOf(
          context,
        ).scale(SlowlightTypography.captionSize) >=
        SlowlightTypography.captionSize * 1.3;
    final cell = largeText ? 28.0 : 19.0;
    final dot = largeText ? 22.0 : 16.0;
    final width = cell * 7;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: labels
                  .map(
                    (label) => SizedBox(
                      width: cell,
                      child: Text(
                        label,
                        textAlign: TextAlign.center,
                        style: SlowlightTypography.caption(context),
                      ),
                    ),
                  )
                  .toList(growable: false),
            ),
            const SizedBox(height: 3),
            Wrap(
              spacing: cell - dot,
              runSpacing: 3,
              children: days.map((day) {
                final inMonth = day.month == now.month;
                final key = '${day.year}-${_two(day.month)}-${_two(day.day)}';
                final active = checked.contains(key);
                return Container(
                  width: dot,
                  height: dot,
                  decoration: BoxDecoration(
                    color: active
                        ? scheme.onSurface
                        : scheme.surfaceContainer
                            .withValues(alpha: inMonth ? 1 : .35),
                    borderRadius: BorderRadius.circular(SlowlightRadius.sm),
                    border: _sameDay(day, today)
                        ? Border.all(
                            color: active ? scheme.onSurfaceVariant : scheme.onSurface,
                            width: 2,
                          )
                        : null,
                  ),
                );
              }).toList(growable: false),
            ),
          ],
        ),
      ),
    );
  }

  Widget _weekDots(Habit habit) {
    final checked = habit.checkedDays.toSet();
    if (SlowlightPlatformDensity.usesMobileTouchTargets) {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final scheme = Theme.of(context).colorScheme;
      // The approved Android overview uses 7px read-only dots. Details
      // remains the adjacent full-size action, never these fact markers.
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: List.generate(7, (index) {
          final day = DateTime(today.year, today.month, today.day - (6 - index));
          final key = '${day.year}-${_two(day.month)}-${_two(day.day)}';
          final active = checked.contains(key) ||
              (_sameDay(day, today) && habit.checkedToday);
          return Semantics(
              label: '${day.month}月${day.day}日${active ? '有记录' : habit.cancelledDays.contains(key) ? '已取消' : '无记录'}',
              child: Container(
                key: ValueKey('habits.week.${habit.id}.$index'),
                width: 7,
                height: habit.cancelledDays.contains(key) && !active ? 2 : 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: active ? scheme.onSurface : fxSubtleSurface(context),
                ),
              ),
          );
        }),
      );
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    const weekdayLabels = ['一', '二', '三', '四', '五', '六', '日'];
    final touch = SlowlightPlatformDensity.usesMobileTouchTargets;
    final target = touch ? SlowlightControlSize.minTouchTarget : 36.0;
    // 七日点阵只展示历史事实；补记与撤销由显式入口处理。
    // Android 窄屏允许水平阅读，避免挤压七日信息。
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: List.generate(7, (index) {
          final day = today.subtract(Duration(days: 6 - index));
          final key = '${day.year}-${_two(day.month)}-${_two(day.day)}';
          final active = checked.contains(key);
          return Semantics(
            label: '${day.month}月${day.day}日${active ? '已记录' : habit.cancelledDays.contains(key) ? '已取消' : '未记录'}',
            child: Container(
              key: ValueKey('habits.week.${habit.id}.$index'),
              width: target,
              constraints: BoxConstraints(
                minHeight: touch ? 48 : SlowlightControlSize.minTouchTarget,
              ),
              padding:
                  const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    weekdayLabels[day.weekday - 1],
                    style: SlowlightTypography.caption(context).copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: SlowlightSpacing.xs),
                  Container(
                    width: 13,
                    height: habit.cancelledDays.contains(key) && !active ? 2 : 13,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: active
                          ? Theme.of(context).colorScheme.onSurface
                          : Colors.transparent,
                      border: Border.all(
                        color: active
                            ? Theme.of(context).colorScheme.onSurface
                            : Theme.of(context).colorScheme.outline,
                        width: _sameDay(day, today) ? 2 : 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ),
    );
  }

  Future<void> _removeLog(Habit habit, HabitLog log) =>
      _runHabitAction(habit, () async {
        final confirmed = await FxDialog.confirm(
          context: context,
          title: '撤销这条记录',
          content: '只撤销所选记录，保留当天其他记录。确定吗？',
          confirmText: '撤销记录',
          destructive: true,
        );
        if (confirmed != true || !mounted) return;
        var writeAcknowledged = false;
        try {
          await _controller.deleteLog(habit, log.id);
          writeAcknowledged = true;
        } catch (_) {
          // A lost deletion ACK is not proof that the record still exists.
          // Read history instead of issuing another destructive request.
        }
        final removed = await _controller.verifyLogRemoval(habit.id, log.id);
        if (!mounted) return;
        unawaited(_refreshTodayLogCount());
        if (removed == null) {
          _message('撤销结果未确认，无法核对最新记录，请稍后重试');
        } else if (!removed) {
          _message(writeAcknowledged
              ? '撤销请求已提交，记录仍在列表中，请稍后核对'
              : '撤销未确认，记录仍在列表中');
        } else {
          _message('记录已撤销');
        }
      });

  Widget _logs(Habit habit, Color color) {
    final loading = _controller.isLoadingLogs(habit.id);
    final logs = _controller.logsFor(habit.id);
    final error = _controller.logErrorFor(habit.id);
    // A background refresh does not erase the confirmed history. Mark it
    // as being checked until the coalesced post-write read has settled.
    if (loading && logs.isEmpty) {
      return const FxSkeletonGroup(child: FxSkeletonList(
        kind: FxSkeletonRowKind.timeline, count: 1,
      ));
    }
    if (logs.isEmpty && error == null) {
      return Text(
        '还没有记录。',
        style: SlowlightTypography.caption(
          context,
        ).copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      );
    }
    final showAll = _allLogsVisible.contains(habit.id);
    final visible = (showAll ? logs : logs.take(3)).toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (loading) ...[
          Text('正在核对记录，以下为上次已读取的内容',
              style: SlowlightTypography.caption(context)),
          const SizedBox(height: SlowlightSpacing.xs),
        ],
        if (error != null) ...[
          Text(logs.isEmpty ? '记录暂时无法加载，当前数量未知。' : '记录刷新失败，以下为上次加载的数据。'),
          FxButton(
              label: '重试加载记录',
              variant: FxButtonVariant.outline,
              onPressed: () => _controller.loadLogs(habit.id)),
          const SizedBox(height: SlowlightSpacing.md),
        ],
        ...List.generate(
          visible.length,
          (index) => _logRow(
              habit, visible[index], color, index == visible.length - 1),
        ),
        if (logs.length > 3)
          FxButton(
            key: ValueKey('habits.logs.all.${habit.id}'),
            label: showAll ? '收起记录' : '查看全部 ${logs.length} 条记录',
            variant: FxButtonVariant.link,
            onPressed: () => setState(() {
              if (showAll) {
                _allLogsVisible.remove(habit.id);
              } else {
                _allLogsVisible.add(habit.id);
              }
            }),
          ),
      ],
    );
  }

  Widget _logRow(Habit habit, HabitLog log, Color color, bool last) {
    final theme = Theme.of(context);
    final occurred = log.occurredAt;
    final savedAt = log.createdAt;
    final savedDay = '${savedAt.year}-${_two(savedAt.month)}-${_two(savedAt.day)}';
    // 未填发生时间时，展示真实保存时点，不能把补记时间当成发生时间。
    final time = occurred != null
        ? '发生于 ${_two(occurred.hour)}:${_two(occurred.minute)}'
        : !log.hasCreatedAt
            ? '发生时间未填写'
            : savedDay == log.date
                ? '记录于 ${_two(savedAt.hour)}:${_two(savedAt.minute)}'
                : '补记于 ${_two(savedAt.month)}-${_two(savedAt.day)} ${_two(savedAt.hour)}:${_two(savedAt.minute)}';
    final parts = <String>[
      '${log.date.substring(5)} $time',
      if (log.durationMin > 0) '${log.durationMin} 分钟',
      if (log.countValue != null) '${log.countValue} ${habit.recordUnit}',
      if (log.period.isNotEmpty) _periodText(log.period),
    ];
    if (SlowlightPlatformDensity.usesMobileTouchTargets) {
      final detail = parts.skip(1).join(' · ');
      // One quiet, scannable line: date/time on the left, precise undo on
      // the right. No fixed-height timeline stem or nested card surface.
      return Padding(
        key: ValueKey('habits.logs.row.${log.id}'),
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 3, right: 12),
              child: Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: color,
                ),
              ),
            ),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${log.date.substring(5)} · $time',
                    style: SlowlightTypography.secondary(context).copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (detail.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      detail,
                      style: SlowlightTypography.caption(context).copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: SlowlightSpacing.xs),
            FxButton(
              key: ValueKey('habits.logs.cancel.${log.id}'),
              label: '撤销',
              size: FxButtonSize.sm,
              variant: FxButtonVariant.ghost,
              onPressed: _pendingHabitActions.contains(habit.id)
                  ? null
                  : () => unawaited(_removeLog(habit, log)),
            ),
          ],
            ),
            if (log.note.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 22),
                child: Text(
                  log.note,
                  style: SlowlightTypography.caption(context).copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      );
    }
    return Row(
      key: ValueKey('habits.logs.row.${log.id}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 18,
          child: Column(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(shape: BoxShape.circle, color: color),
              ),
              if (!last)
                Container(
                  width: 1,
                  height: 42,
                  color: color.withValues(alpha: .25),
                ),
            ],
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(bottom: last ? 0 : 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Text(
                        parts.join(' · '),
                        style: SlowlightTypography.caption(
                          context,
                        ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ),
                    const SizedBox(width: SlowlightSpacing.md),
                    // Keep the action at the far right, even at 360dp or
                    // larger text scales. Never let Wrap move it below the log.
                    // Each undo still targets the exact individual log ID.
                    FxButton(
                      key: ValueKey('habits.logs.cancel.${log.id}'),
                      label: '撤销',
                      size: FxButtonSize.sm,
                      variant: FxButtonVariant.ghost,
                      onPressed: _pendingHabitActions.contains(habit.id)
                  ? null
                  : () => unawaited(_removeLog(habit, log)),
                    ),
                  ],
                ),
                if (log.note.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(log.note, style: SlowlightTypography.secondary(context)),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  String _goalRevisionSummary(Habit habit) {
    final versions = habit.goalHistory.reversed.take(3).toList().reversed;
    final summaries = versions.map((row) {
      final value = row['goal_value'] ?? '未知';
      final metric = row['goal_metric'] == 'duration'
          ? '分钟' : row['goal_metric'] == 'count'
              ? (row['record_unit']?.toString() ?? habit.recordUnit) : '次';
      return 'v${row['revision'] ?? '?'} $value$metric';
    }).join(' → ');
    return '保存的目标版本 ${habit.goalHistory.length} 条 · $summaries';
  }

  String _habitMeta(Habit habit, String planTime) {
    // 无规则的旧 custom 不占用频率位置；仍保留有意义的目标和偏好信息。
    var frequency = habit.frequencyText;
    final raw = habit.scheduleRule;
    // The window is already visible beside the name. Keep its cadence here.
    if (planTime.isNotEmpty && raw['kind'] == 'interval' &&
        raw['unit'] == 'hour' && raw['hour_mode'] == 'window') {
      frequency = frequency.replaceFirst(
          '（${raw['window_start']}–${raw['window_end']}）', '');
    }
    final parts = <String>[
      if (frequency.isNotEmpty) frequency,
    ];
    if (habit.goalValue > 0) {
      final unit = habit.goalMetric == 'duration'
          ? '分钟'
          : habit.goalMetric == 'count'
              ? habit.recordUnit
              : '次';
      final period = habit.goalPeriod == 'day'
          ? '今日'
          : habit.goalPeriod == 'week'
              ? '本周'
              : '本月';
      parts.add(
          '$period ${habit.goalProgress} / ${habit.goalValue} $unit${habit.goalMet ? ' · 已达标' : ''}');
    }
    if (habit.preferredPeriod.isNotEmpty) {
      parts.add(_periodText(habit.preferredPeriod));
    }
    if (habit.durationMin > 0) {
      parts.add('${habit.durationMin} 分钟');
    }
    return parts.join(' · ');
  }

  String _periodText(String value) => switch (value) {
        'morning' => '早晨',
        'afternoon' => '下午',
        'evening' => '傍晚',
        'night' => '晚间',
        _ => value,
      };

  bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
  String _two(int value) => value.toString().padLeft(2, '0');

  Color _parseColor(String value) {
    try {
      var hex = value.replaceAll('#', '');
      if (hex.length == 6) hex = 'FF$hex';
      return Color(int.parse(hex, radix: 16));
    } catch (_) {
      return AppTheme.info;
    }
  }
}
