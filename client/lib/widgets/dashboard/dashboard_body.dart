import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/habit.dart';
import '../../models/habit_schedule_rule.dart';
import '../../utils/habit_plan_order.dart';
import '../../models/actual_rest.dart';
import '../../services/reminder_local.dart';
import '../../services/cloud_rest_history.dart';
import '../../services/data_mode_manager.dart';
import '../../utils/local_time_boundary.dart';
import '../../models/task.dart';
import '../../models/today_timeline_item.dart';
import '../../models/record_draft.dart';
import '../../repositories/record_repository.dart';
import '../../repositories/reflection_repository.dart';
import '../../services/api/analytics_api.dart';
import '../../services/api/review_api.dart';
import '../../services/data_service.dart';
import '../../theme/app_theme.dart';
import '../../ui/fx.dart';
import '../reflection_composer.dart';
import '../task_swipe_row.dart';
import '../timeline_type_label.dart';
import 'insight_card.dart';
import 'daily_knowledge_section.dart';

class DashboardBody extends StatefulWidget {
  final List<Task> tasks;
  final List<Habit> habits;
  final ValueChanged<Task>? onTaskTap;
  final ValueChanged<Task>? onTaskToggle;
  final Future<void> Function(Task)? onTaskSwipeComplete;
  final Set<int> pendingHabitIds;
  final ValueChanged<Habit>? onHabitToggle;
  final ValueChanged<Habit>? onHabitLongPress;
  final VoidCallback? onViewAllTasks;
  final VoidCallback? onViewAllHabits;
  final VoidCallback? onCreateHabit;
  final VoidCallback? onViewReview;
  final Future<List<TodayTimelineItem>> Function()? timelineLoader;
  final VoidCallback? onQuickAdd;
  final VoidCallback? onWriteObservation;
  final bool recordsEnabled;
  final bool knowledgeEnabled;
  final bool restFactsEnabled;
  final Future<ActualRestResult> Function(DateTime start, DateTime end)? restLoader;
  final void Function(RecordKind,int)? onRecordTap;
  final VoidCallback? onStartFocus;
  final FutureOr<void> Function()? onRefresh;
  final bool tasksLoading;
  final bool habitsLoading;
  final bool tasksError;
  final bool habitsError;
  final bool listsError;
  final ValueChanged<Insight>? onInsightAction;
  final VoidCallback? onResponseSaved;
  final ReflectionRepository? reflectionRepository;
  final int refreshTick;
  final Future<Map<String, dynamic>> Function()? dimensionLoader;
  final Future<Map<String, dynamic>> Function()? reviewLoader;
  final VoidCallback? onOpenCloudSync;

  const DashboardBody({
    super.key,
    required this.tasks,
    required this.habits,
    this.onTaskTap,
    this.onTaskToggle,
    this.onTaskSwipeComplete,
    this.pendingHabitIds = const {},
    this.onHabitToggle,
    this.onHabitLongPress,
    this.onViewAllTasks,
    this.onViewAllHabits,
    this.onCreateHabit,
    this.onViewReview,
    this.timelineLoader,
    this.onQuickAdd,
    this.onWriteObservation,
    this.recordsEnabled=false,
    this.knowledgeEnabled = false,
    this.restFactsEnabled=false,
    this.restLoader,
    this.onRecordTap,
    this.onStartFocus,
    this.onRefresh,
    this.tasksLoading = false,
    this.habitsLoading = false,
    this.tasksError = false,
    this.habitsError = false,
    this.listsError = false,
    this.onInsightAction,
    this.onResponseSaved,
    this.reflectionRepository,
    this.refreshTick = 0,
    this.dimensionLoader,
    this.reviewLoader,
    this.onOpenCloudSync,
  });

  @override
  State<DashboardBody> createState() => _DashboardBodyState();
}

class _DashboardBodyState extends State<DashboardBody> {
  bool _dimensionLoading = true;
  bool _reviewLoading = true;
  bool _dimensionLoadFailed = false;
  bool _reviewLoadFailed = false;
  bool _timelineLoading = true;
  bool _timelineLoadFailed = false;
  bool _timelineExpanded = false;
  bool _tasksExpanded = false;
  bool _completedTasksExpanded = false;
  bool _habitsExpanded = false;
  bool _recordedHabitsExpanded = false;
  bool _desktopAsideCollapsed = false;
  bool _dayWrappedUp = false;
  bool _pastEventsFolded = false;
  bool _desktopKnowledgeExpanded = false;
  bool _asideHabitsOpen = true;
  bool _asideStatsOpen = true;
  bool _asideFocusOpen = false;
  bool _asideDimOpen = false;
  bool _syncGuideDismissed = true;

  static const _syncGuidePrefsKey = 'slowlight_local_sync_prompt_dismissed_v1';
  DateTime _expansionDay = DateUtils.dateOnly(DateTime.now());
  List<TodayTimelineItem> _timeline = const [];
  List<TodayTimelineItem> _recordTimeline=const [];
  int? _outputCount,_recordTotal;
  bool _recordLoading=false,_recordFailed=false;
  String? _recordDay;
  List<TodayTimelineItem> _restTimeline = const [];
  bool _restLoading = false, _restFailed = false;
  String? _restDay;
  List<TodayTimelineItem> get _combinedTimeline=>TodayTimelineItem.sorted([..._timeline,..._recordTimeline,..._restTimeline]);
  List<Map<String, dynamic>> _dimensions = const [];
  List<Insight> _insights = const [];
  Map<String, dynamic> _facts = const {};
  final Set<String> _ignored = {};
  bool _questionChecked=false,_questionCheckFailed=false,_responding=false;
  ReflectionRepository get _responses => widget.reflectionRepository??ReflectionRepository();
  int? _revealedTaskId;
  // Reparent the same deck state on resize; never reread or reset the queue.
  final _knowledgeKey = GlobalKey<DailyKnowledgeSectionState>();

  @override
  void initState() {
    super.initState();
    _load();
    unawaited(_loadSyncGuidePref());
  }

  Future<void> _loadSyncGuidePref() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final dismissed = prefs.getBool(_syncGuidePrefsKey) ?? false;
      if (mounted) setState(() => _syncGuideDismissed = dismissed);
    } catch (_) {}
  }

  Future<void> _dismissSyncGuide() async {
    setState(() => _syncGuideDismissed = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_syncGuidePrefsKey, true);
    } catch (_) {}
  }

  bool get _isFirstUseZeroData =>
      !widget.tasksLoading &&
      !widget.habitsLoading &&
      !widget.tasksError &&
      !widget.habitsError &&
      widget.tasks.isEmpty &&
      widget.habits.isEmpty &&
      _timeline.isEmpty;

  Widget _firstUseWelcomeCard() {
    final theme = Theme.of(context);
    final amber = SlowlightSemanticColor.amber(theme.brightness);
    return FxCard(
      key: const ValueKey('today.first_use.welcome'),
      expanded: true,
      color: fxSurface(context),
      border: Border.all(color: amber.withValues(alpha: 0.35)),
      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.sparkles, size: 15, color: amber),
              const SizedBox(width: SlowlightSpacing.xs),
              Expanded(
                child: Text(
                  '从第一件真实发生的事开始',
                  style: SlowlightTypography.cardTitle(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: SlowlightSpacing.md),
          Text(
            '先不用列一长串计划。记下今天已经发生的一件小事，或者打算做的一件事；留下七天，第一封信就会自动显影。',
            style: SlowlightTypography.secondary(context).copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: SlowlightSpacing.xl),
          Wrap(
            spacing: SlowlightSpacing.md,
            runSpacing: SlowlightSpacing.md,
            children: [
              if (widget.onQuickAdd != null)
                FxButton(
                  key: const ValueKey('today.first_use.quick_add'),
                  label: '记下第一件事',
                  icon: LucideIcons.plus,
                  size: FxButtonSize.sm,
                  onPressed: widget.onQuickAdd,
                ),
              if (widget.onWriteObservation != null)
                FxButton(
                  label: '随手写一句',
                  size: FxButtonSize.sm,
                  variant: FxButtonVariant.outline,
                  onPressed: widget.onWriteObservation,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget? _gentleCloudSyncCard() {
    if (!DataModeManager().isLocal || _syncGuideDismissed) return null;
    final theme = Theme.of(context);
    return FxCard(
      key: const ValueKey('today.first_use.sync_card'),
      expanded: true,
      color: fxSubtleSurface(context),
      border: Border.all(color: fxBorder(context)),
      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                LucideIcons.cloud,
                size: 16,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: SlowlightSpacing.md),
              Expanded(
                child: Text(
                  '当前数据仅保存在本机',
                  style: SlowlightTypography.secondary(context).copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: SlowlightSpacing.xs),
          Text(
            '需要跨设备同步或备份时，随时可以开启云同步。',
            style: SlowlightTypography.caption(context).copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: SlowlightSpacing.md),
          Wrap(
            spacing: SlowlightSpacing.md,
            runSpacing: SlowlightSpacing.xs,
            children: [
              if (widget.onOpenCloudSync != null)
                FxButton(
                  key: const ValueKey('today.first_use.sync_enable'),
                  label: '开启云同步',
                  size: FxButtonSize.sm,
                  variant: FxButtonVariant.outline,
                  onPressed: widget.onOpenCloudSync,
                ),
              FxButton(
                key: const ValueKey('today.first_use.sync_dismiss'),
                label: '仅本机用',
                size: FxButtonSize.sm,
                variant: FxButtonVariant.ghost,
                onPressed: () => unawaited(_dismissSyncGuide()),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  void didUpdateWidget(covariant DashboardBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    final day = DateUtils.dateOnly(DateTime.now());
    if (day != _expansionDay) {
      _expansionDay = day;
      _tasksExpanded = _completedTasksExpanded = false;
      _habitsExpanded = _recordedHabitsExpanded = _timelineExpanded = false;
    }
    if (oldWidget.refreshTick != widget.refreshTick) _load();
  }

  int _loadVersion = 0;
  bool _hasStartedInitialLoad = false;

  Future<void> _load() async {
    final version = ++_loadVersion;
    if(mounted)setState(()=>_questionChecked=false);
    // Keep previously confirmed facts visible on refresh. Sources whose
    // last attempt failed still need a visible loading state on retry.
    final initial = !_hasStartedInitialLoad;
    _hasStartedInitialLoad = true;
    if (initial || _dimensionLoadFailed || _reviewLoadFailed ||
        _timelineLoadFailed) {
      if (mounted) {
        setState(() {
          if (initial || _dimensionLoadFailed) {
            _dimensionLoading = true;
            _dimensionLoadFailed = false;
          }
          if (initial || _reviewLoadFailed) {
            _reviewLoading = true;
            _reviewLoadFailed = false;
          }
          if (initial || _timelineLoadFailed) {
            _timelineLoading = true;
            _timelineLoadFailed = false;
          }
        });
      }
    }

    // 独立完成/报错：任意一个辅助接口迟迟未返回，也不能阻塞另一个区域。
    Future<void> loadDimensions() async {
      List<Map<String, dynamic>>? parsed;
      try {
        final data = await (widget.dimensionLoader ??
            AnalyticsApi.getDimensionSummary)();
        parsed = (data['dimensions'] as List? ?? const [])
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .take(4)
            .toList(growable: false);
      } catch (_) {
        // 失败不是空数据，不覆盖上次成功读取的结果。
      }
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _dimensionLoading = false;
        _dimensionLoadFailed = parsed == null;
        if (parsed != null) _dimensions = parsed;
      });
    }

    Future<void> loadReview() async {
      List<Insight>? insights;
      Map<String, dynamic>? facts;
      try {
        final data = await (widget.reviewLoader ?? ReviewApi.getTodayReview)();
        insights = (data['questions'] as List? ?? const [])
            .whereType<Map>()
            .map((item) => Insight.fromJson(Map<String, dynamic>.from(item)))
            .toList(growable: false);
        facts = data['facts'] is Map
            ? Map<String, dynamic>.from(data['facts'] as Map)
            : <String, dynamic>{};
      } catch (_) {
        // 今日提问与四维统计各自退化，不遮挡任务/习惯。
      }
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _reviewLoading = false;
        _reviewLoadFailed = insights == null;
        if (insights != null) {
          _insights = insights;
          _facts = facts ?? <String, dynamic>{};
          _questionChecked=insights.isEmpty;
          if(insights.isEmpty)_ignored.clear();
          _questionCheckFailed=false;
        }
      });
      if(insights!=null&&insights.isNotEmpty){
        try{
          final answered=<String>{};
          for(final item in insights){
            if(item.id.isEmpty)throw StateError('问题身份未确认');
            if(await _responses.findTodayQuestionResponse(item.id,expectedDay:item.day)!=null)answered.add(item.id);
          }
          if(!mounted||version!=_loadVersion)return;
          setState((){_ignored..clear()..addAll(answered);_questionChecked=true;});
        }catch(_){
          if(!mounted||version!=_loadVersion)return;
          setState((){_questionChecked=false;_questionCheckFailed=true;});
        }
      }
    }

    Future<void> loadTimeline() async {
      List<TodayTimelineItem>? items;
      try {
        items = await (widget.timelineLoader ?? ReviewApi.getTodayTimeline)();
      } catch (_) {
        // Timeline is independent: the main Today workspace must remain usable.
      }
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _timelineLoading = false;
        _timelineLoadFailed = items == null;
        if (items != null) _timeline = items;
      });
    }

    Future<void> loadRecords() async {
      if(!widget.recordsEnabled)return;
      final day=recordDay(DateTime.now());
      if(mounted)setState((){
        if(_recordDay!=day){
          _recordTimeline=const [];_outputCount=null;_recordTotal=null;_recordDay=day;
        }
        _recordLoading=true;_recordFailed=false;
      });
      try{
        final repo=await RecordRepository.open();
        final facts=await repo.dayFacts(day);
        final items=facts.rows.map((r){
          final instant=DateTime.tryParse(r['instant'] as String? ?? '')?.toLocal();
          final known=instant!=null&&recordDay(instant)==day;
          final meta=[r['type_name'] as String,
            r['source_name'] as String? ?? '手动记录',
            if(r['sync_status']=='pending')'待同步',
            if(r['sync_status']=='conflict')'待核对'].join(' · ');
          return TodayTimelineItem(id:'${r['kind']}:${r['id']}',
            kind:r['kind'] as String,title:r['title'] as String,durationMinutes:0,
            occurredAt:known?instant!:DateTime.parse(day),
            timeKnown:known,recordMeta:meta);
        }).toList();
        if(!mounted||version!=_loadVersion)return;
        setState((){_recordTimeline=items;_outputCount=facts.outputCount;
          _recordTotal=facts.total;_recordLoading=false;});
      }catch(_){
        if(!mounted||version!=_loadVersion)return;
        setState((){_recordLoading=false;_recordFailed=true;});
      }
    }

    Future<void> loadRests() async {
      if (!widget.restFactsEnabled && widget.restLoader == null) return;
      final start = LocalTimeBoundary.dayStart(DateTime.now());
      final end = LocalTimeBoundary.dayEnd(start);
      final day = LocalTimeBoundary.dateKey(start);
      if (mounted) setState(() {
        if (_restDay != day) { _restTimeline = const []; _restDay = day; }
        _restLoading = true;
        _restFailed = false;
      });
      try {
        final result = await (widget.restLoader?.call(start, end) ??
            (DataModeManager().isLocal ? ReminderLocal().actualRests(start, end) :
              CloudRestHistory.load(start, end)));
        if (!mounted || version != _loadVersion) return;
        setState(() {
          _restTimeline = result.rows.map((row) => TodayTimelineItem(
            id: 'rest:${row.id}', kind: 'rest', title: '休息 ${row.durationLabel}',
            durationMinutes: row.seconds ~/ 60, occurredAt: row.startedAt,
          )).toList(growable: false);
          _restFailed = !result.complete;
          _restLoading = false;
        });
      } catch (_) {
        if (!mounted || version != _loadVersion) return;
        setState(() { _restFailed = true; _restLoading = false; });
      }
    }

    await Future.wait([loadDimensions(), loadReview(), loadTimeline(),loadRecords(),loadRests()]);
  }

  Widget _card(Widget child, {EdgeInsetsGeometry? padding}) {
    return FxCard(
      padding: padding ?? const EdgeInsets.all(SlowlightSpacing.xl),
      color: fxSurface(context),
      borderRadius: SlowlightRadius.lg,
      border: Border.all(color: fxBorder(context)),
      expanded: true,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 首次进入时核心任务与习惯立即可用，辅助数据缓慢/失败不挡主页面。
    final desktop = ResponsiveLayout.isDesktopOrWider(context) ||
        (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows);
    final refresh = () async {
      if (widget.onRefresh != null) {
        await widget.onRefresh!();
      } else {
        await _load();
      }
    };
    if (desktop) {
      return _desktopWorkspace(refresh);
    }
    return FxRefresh(
      onRefresh: refresh,
      child: SingleChildScrollView(
        key: const PageStorageKey('today.workspace.scroll'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: SlowlightPageInsets.scroll(context, bottom: 112),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _mobileHeader(),
            if (widget.listsError) ...[
              const SizedBox(height: SlowlightSpacing.md),
              const Text('清单读取失败；已加载的任务、习惯和工具仍可使用。'),
              FxButton(
                label: '重试加载',
                variant: FxButtonVariant.outline,
                onPressed: widget.onRefresh,
              ),
            ],
            const SizedBox(height: SlowlightSpacing.xl),
            _mobile(),
          ],
        ),
      ),
    );
  }

  Widget _desktopWorkspace(Future<void> Function() onRefresh) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final showAside = !_desktopAsideCollapsed && constraints.maxWidth >= 820;
        final mainAxis = FxRefresh(
          onRefresh: onRefresh,
          child: SingleChildScrollView(
            key: const PageStorageKey('today.workspace.scroll'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(36, 28, 36, 56),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.listsError) ...[
                      FxCard(
                        expanded: true,
                        padding: const EdgeInsets.all(SlowlightSpacing.xl),
                        child: Row(
                          children: [
                            const Expanded(
                              child: Text('清单读取失败；已加载的任务、习惯和工具仍可使用。'),
                            ),
                            FxButton(
                              label: '重试加载',
                              size: FxButtonSize.sm,
                              variant: FxButtonVariant.outline,
                              onPressed: widget.onRefresh,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: SlowlightSpacing.xl),
                    ],
                    _desktopEditorialMain(),
                  ],
                ),
              ),
            ),
          ),
        );
        if (!showAside) return mainAxis;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: mainAxis),
            Container(
              width: 268,
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: fxBorder(context))),
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 22, 18, 40),
                child: _desktopAsideNotes(),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _desktopEditorialMain() {
    final theme = Theme.of(context);
    final amber = SlowlightSemanticColor.amber(theme.brightness);
    final now = DateTime.now();
    const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
    final dateText = '${now.day} 日 · 星期${weekdays[now.weekday - 1]}';

    final pendingTasks = widget.tasks
        .where((t) => !t.isCompleted && !t.isCancelled)
        .toList(growable: false);
    final completedTasks = widget.tasks
        .where((t) => t.isCompleted)
        .toList(growable: false);
    final mainline = _mainlineTasks;
    final mainlineIds = mainline.map((t) => t.id).toSet();

    // 主标题（1:1 对齐原型大衬线事实句）
    final headline = _editorialFactSentence() ??
        (completedTasks.isEmpty && pendingTasks.isEmpty
            ? '今天从第一件小事开始。'
            : completedTasks.isEmpty
                ? '今天想做 ${pendingTasks.length} 件事。'
                : pendingTasks.isEmpty
                    ? '今天想做的 ${completedTasks.length} 件事，都发生了。'
                    : '已完成 ${completedTasks.length} 件，还有 ${pendingTasks.length} 件在后面。');

    // 区分有定点的打算 vs 没定时间的打算（自动与今日主线去重）
    final scheduledPending = pendingTasks
        .where((t) => t.dueTime != null && t.dueTime!.trim().isNotEmpty)
        .toList(growable: false)
      ..sort((a, b) => (a.dueTime ?? '').compareTo(b.dueTime ?? ''));
    final loosePending = pendingTasks
        .where(
          (t) =>
              (t.dueTime == null || t.dueTime!.trim().isEmpty) &&
              !mainlineIds.contains(t.id),
        )
        .toList(growable: false);

    // 已发生时间线（优先真实 _timeline，再补齐已完成任务）
    final happened = <({String time, String title, String meta, VoidCallback? onTap})>[];
    for (final item in _timeline) {
      final dt = item.occurredAt.toLocal();
      happened.add((
        time: '${_two(dt.hour)}:${_two(dt.minute)}',
        title: item.title,
        meta: TimelineTypeLabel.labelFor(item.kind),
        onTap: null,
      ));
    }
    if (happened.isEmpty) {
      for (final task in completedTasks) {
        final dt = (task.completedAt ?? task.createdAt).toLocal();
        happened.add((
          time: '${_two(dt.hour)}:${_two(dt.minute)}',
          title: task.title,
          meta: '任务 · 已完成',
          onTap: widget.onTaskTap == null ? null : () => widget.onTaskTap!(task),
        ));
      }
      for (final habit in widget.habits.where((h) => h.checkedToday)) {
        happened.add((
          time: '${_two(now.hour)}:${_two(now.minute)}',
          title: habit.name,
          meta: '习惯 · 已记下',
          onTap: widget.onHabitToggle == null ? null : () => widget.onHabitToggle!(habit),
        ));
      }
    }
    happened.sort((a, b) => a.time.compareTo(b.time));
    final canFoldPast = happened.length >= 3;

    final capacity = _capacityBanner();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. 顶部日期行 + 旁注折叠按钮
        Row(
          children: [
            Text(
              dateText,
              style: SlowlightTypography.caption(context).copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const Spacer(),
            FxButton(
              key: const ValueKey('today.desktop.aside_toggle'),
              label: _desktopAsideCollapsed ? '展开旁注' : '收起旁注',
              size: FxButtonSize.sm,
              variant: FxButtonVariant.ghost,
              onPressed: () => setState(
                () => _desktopAsideCollapsed = !_desktopAsideCollapsed,
              ),
            ),
          ],
        ),
        const SizedBox(height: SlowlightSpacing.xs),
        // 2. 22px 衬线主陈述标题
        Text(
          headline,
          key: const ValueKey('today.editorial.headline'),
          style: SlowlightTypography.editorial(context),
        ),
        const SizedBox(height: SlowlightSpacing.xl),
        // 3. 折叠单行每日一知（默认折叠，不抢占今天主时间线首屏）
        if (widget.knowledgeEnabled) ...[
          if (_desktopKnowledgeExpanded) ...[
            _knowledge(mobile: false),
            Align(
              alignment: Alignment.centerRight,
              child: FxButton(
                label: '收起每日一知',
                size: FxButtonSize.sm,
                variant: FxButtonVariant.ghost,
                onPressed: () =>
                    setState(() => _desktopKnowledgeExpanded = false),
              ),
            ),
          ] else
            FxInkWell(
              key: const ValueKey('today.knowledge.collapsed'),
              borderRadius: BorderRadius.circular(SlowlightRadius.md),
              onTap: () => setState(() => _desktopKnowledgeExpanded = true),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: SlowlightSpacing.xl,
                  vertical: SlowlightSpacing.md,
                ),
                decoration: BoxDecoration(
                  color: fxSubtleSurface(context),
                  borderRadius: BorderRadius.circular(SlowlightRadius.md),
                  border: Border.all(color: fxBorder(context)),
                ),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.bookOpen,
                      size: 14,
                      color: amber,
                    ),
                    const SizedBox(width: SlowlightSpacing.md),
                    Expanded(
                      child: Text(
                        '每日一知 · 点击展开今日短读',
                        style: SlowlightTypography.caption(context).copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Icon(
                      LucideIcons.chevronDown,
                      size: 14,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: SlowlightSpacing.xl),
        ],
        // 4. 今日主线（暖琥珀渐变轻卡）
        if (mainline.isNotEmpty) ...[
          _editorialMainlineCard(mainline),
          const SizedBox(height: SlowlightSpacing.xl),
        ],
        // 5. 今日余量轻条
        if (capacity != null) ...[
          capacity,
          const SizedBox(height: SlowlightSpacing.xl),
        ],
        // 首次打开零数据零门槛引导
        if (_isFirstUseZeroData) ...[
          _firstUseWelcomeCard(),
          const SizedBox(height: SlowlightSpacing.xl),
        ],
        // 6. 核心暖纸无框时间线
        if (canFoldPast)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 42, bottom: SlowlightSpacing.md),
              child: FxChoiceChip(
                key: const ValueKey('today.timeline.fold_past'),
                label: _pastEventsFolded
                    ? '已显影 ${happened.length} 件事 · 展开'
                    : '收起已显影的 ${happened.length} 件事',
                selected: false,
                onTap: () => setState(() => _pastEventsFolded = !_pastEventsFolded),
              ),
            ),
          ),
        if (!_pastEventsFolded)
          for (final item in happened)
            _editorialTimelineRow(
              time: item.time,
              title: item.title,
              meta: item.meta,
              isReal: true,
              onTap: item.onTap,
            ),
        // 现在线（显影琥珀 + 右侧渐隐线）
        Padding(
          padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
          child: Row(
            children: [
              Text(
                '现在 ${_two(now.hour)}:${_two(now.minute)}',
                style: SlowlightTypography.tabular(
                  SlowlightTypography.caption(context).copyWith(
                    color: amber,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: SlowlightSpacing.xl),
              Expanded(
                child: Container(
                  height: 2,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(2),
                    gradient: LinearGradient(
                      colors: [amber, amber.withValues(alpha: 0)],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        // 现在线下方：定时打算
        for (final task in scheduledPending)
          _editorialTimelineRow(
            time: task.dueTime!.trim(),
            title: task.title,
            meta: '任务 · 打算',
            isReal: false,
            onToggle: widget.onTaskToggle == null
                ? null
                : () => widget.onTaskToggle!(task),
            onTap: widget.onTaskTap == null
                ? null
                : () => widget.onTaskTap!(task),
          ),
        if (widget.tasksLoading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xl),
            child: Text(
              '正在读取今日事项…',
              style: SlowlightTypography.secondary(context).copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else if (widget.tasksError)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xl),
            child: Row(
              children: [
                Text(
                  '任务读取失败',
                  style: SlowlightTypography.secondary(context).copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: SlowlightSpacing.md),
                FxButton(
                  label: '重试',
                  size: FxButtonSize.sm,
                  variant: FxButtonVariant.outline,
                  onPressed: widget.onRefresh,
                ),
              ],
            ),
          ),
        // 7. 没定时间区（无外框白卡，直接印在暖纸上）
        if (loosePending.isNotEmpty) ...[
          const SizedBox(height: SlowlightSpacing.page),
          Text(
            '没定时间',
            style: SlowlightTypography.caption(context).copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: SlowlightSpacing.md),
          for (final task in loosePending) _editorialLooseTaskRow(task),
        ],
        // 8. 底部提前收尾入口 + 温和云同步引导卡
        if (_gentleCloudSyncCard() case final syncCard?) ...[
          const SizedBox(height: SlowlightSpacing.xl),
          syncCard,
        ],
        const SizedBox(height: SlowlightSpacing.page),
        Row(
          children: [
            FxButton(
              key: const ValueKey('today.wrapup.button'),
              label: _dayWrappedUp ? '已收尾今天' : '提前收尾今天',
              size: FxButtonSize.sm,
              variant: FxButtonVariant.ghost,
              onPressed: _openDayWrapUp,
            ),
            if (widget.onViewAllTasks != null) ...[
              const SizedBox(width: SlowlightSpacing.md),
              FxButton(
                label: '全部任务',
                size: FxButtonSize.sm,
                variant: FxButtonVariant.ghost,
                onPressed: widget.onViewAllTasks,
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _editorialMainlineCard(List<Task> mainline) {
    final theme = Theme.of(context);
    final amber = SlowlightSemanticColor.amber(theme.brightness);
    return Container(
      key: const ValueKey('today.mainline.card'),
      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(SlowlightRadius.lg),
        border: Border.all(color: amber.withValues(alpha: 0.28)),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            amber.withValues(alpha: 0.08),
            fxSurface(context),
          ],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.sparkles, size: 14, color: amber),
              const SizedBox(width: SlowlightSpacing.xs),
              Text(
                '今日主线',
                style: SlowlightTypography.caption(context).copyWith(
                  color: amber,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: SlowlightSpacing.md),
          for (var i = 0; i < mainline.length; i++) ...[
            if (i > 0) const FxSeparator.horizontal(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
              child: Row(
                children: [
                  FxInkWell(
                    borderRadius: BorderRadius.circular(SlowlightRadius.pill),
                    onTap: widget.onTaskToggle == null
                        ? null
                        : () => widget.onTaskToggle!(mainline[i]),
                    child: Padding(
                      padding: const EdgeInsets.all(SlowlightSpacing.xs),
                      child: Container(
                        width: 13,
                        height: 13,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: mainline[i].isCompleted
                              ? theme.colorScheme.onSurface
                              : Colors.transparent,
                          border: mainline[i].isCompleted
                              ? null
                              : Border.all(color: amber, width: 1.5),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: SlowlightSpacing.md),
                  Expanded(
                    child: FxInkWell(
                      borderRadius: BorderRadius.circular(SlowlightRadius.sm),
                      onTap: widget.onTaskTap == null
                          ? null
                          : () => widget.onTaskTap!(mainline[i]),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: SlowlightSpacing.xs,
                        ),
                        child: Text(
                          mainline[i].title,
                          style: SlowlightTypography.body(context).copyWith(
                            fontWeight: FontWeight.w500,
                            decoration: mainline[i].isCompleted
                                ? TextDecoration.lineThrough
                                : null,
                            color: mainline[i].isCompleted
                                ? theme.colorScheme.onSurfaceVariant
                                : theme.colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (!mainline[i].isCompleted && widget.onStartFocus != null)
                    FxButton(
                      label: '专注',
                      icon: LucideIcons.play,
                      size: FxButtonSize.sm,
                      variant: FxButtonVariant.ghost,
                      onPressed: widget.onStartFocus,
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _editorialTimelineRow({
    required String time,
    required String title,
    required String meta,
    required bool isReal,
    VoidCallback? onToggle,
    VoidCallback? onTap,
  }) {
    final theme = Theme.of(context);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 44,
            child: Padding(
              padding: const EdgeInsets.only(top: SlowlightSpacing.xl),
              child: Text(
                time,
                style: SlowlightTypography.tabular(
                  SlowlightTypography.caption(context).copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
          SizedBox(
            width: 28,
            child: Stack(
              alignment: Alignment.topCenter,
              children: [
                Positioned.fill(
                  child: Center(
                    child: Container(
                      width: 1,
                      color: fxBorder(context),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: FxInkWell(
                    borderRadius: BorderRadius.circular(SlowlightRadius.pill),
                    onTap: onToggle ?? onTap,
                    child: Container(
                      width: 11,
                      height: 11,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isReal
                            ? theme.colorScheme.onSurface
                            : theme.scaffoldBackgroundColor,
                        border: isReal
                            ? null
                            : Border.all(
                                color: theme.colorScheme.onSurfaceVariant,
                                width: 1.5,
                              ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: FxInkWell(
              borderRadius: BorderRadius.circular(SlowlightRadius.md),
              onTap: onTap ?? onToggle,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SlowlightSpacing.md,
                  vertical: SlowlightSpacing.md,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: SlowlightTypography.body(context).copyWith(
                        fontWeight: isReal ? FontWeight.w600 : FontWeight.w400,
                        color: isReal
                            ? theme.colorScheme.onSurface
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      meta,
                      style: SlowlightTypography.caption(context).copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _editorialLooseTaskRow(Task task) {
    final theme = Theme.of(context);
    final meta = _taskMeta(task);
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: fxBorder(context).withValues(alpha: 0.65))),
      ),
      child: Row(
        children: [
          FxInkWell(
            borderRadius: BorderRadius.circular(SlowlightRadius.pill),
            onTap: widget.onTaskToggle == null
                ? null
                : () => widget.onTaskToggle!(task),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SlowlightSpacing.xs,
                vertical: SlowlightSpacing.xl,
              ),
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: theme.colorScheme.onSurfaceVariant,
                    width: 1.5,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: SlowlightSpacing.md),
          Expanded(
            child: FxInkWell(
              borderRadius: BorderRadius.circular(SlowlightRadius.sm),
              onTap: widget.onTaskTap == null
                  ? null
                  : () => widget.onTaskTap!(task),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xl),
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        task.title,
                        style: SlowlightTypography.body(context).copyWith(
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(width: SlowlightSpacing.md),
                      Text(
                        '· $meta',
                        style: SlowlightTypography.caption(context).copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _desktopAsideNotes() {
    final theme = Theme.of(context);
    final habits = widget.habits;
    final checkedCount = habits.where((h) => h.checkedToday).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _asideSection(
          title: '习惯',
          summary: '今天 $checkedCount / ${habits.length}',
          open: _asideHabitsOpen,
          onToggle: () => setState(() => _asideHabitsOpen = !_asideHabitsOpen),
          child: habits.isEmpty
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '还没有习惯。',
                      style: SlowlightTypography.caption(context).copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (widget.onCreateHabit != null) ...[
                      const SizedBox(height: SlowlightSpacing.xs),
                      FxButton(
                        label: '添加一个',
                        size: FxButtonSize.sm,
                        variant: FxButtonVariant.link,
                        onPressed: widget.onCreateHabit,
                      ),
                    ],
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final habit in habits.take(6))
                      FxInkWell(
                        borderRadius: BorderRadius.circular(SlowlightRadius.md),
                        onTap: widget.onHabitToggle == null
                            ? null
                            : () => widget.onHabitToggle!(habit),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: SlowlightSpacing.md,
                            horizontal: SlowlightSpacing.xs,
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 11,
                                height: 11,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: habit.checkedToday
                                      ? theme.colorScheme.onSurface
                                      : Colors.transparent,
                                  border: habit.checkedToday
                                      ? null
                                      : Border.all(
                                          color: theme.colorScheme.onSurfaceVariant,
                                          width: 1.4,
                                        ),
                                ),
                              ),
                              const SizedBox(width: SlowlightSpacing.md),
                              Expanded(
                                child: Text(
                                  habit.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SlowlightTypography.secondary(context)
                                      .copyWith(
                                    color: habit.checkedToday
                                        ? theme.colorScheme.onSurface
                                        : theme.colorScheme.onSurfaceVariant,
                                    fontWeight: habit.checkedToday
                                        ? FontWeight.w500
                                        : FontWeight.w400,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (widget.onViewAllHabits != null)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FxButton(
                          label: '查看全部习惯',
                          size: FxButtonSize.sm,
                          variant: FxButtonVariant.ghost,
                          onPressed: widget.onViewAllHabits,
                        ),
                      ),
                  ],
                ),
        ),
        _asideSection(
          title: '今天数一数',
          summary: '${_factNumber('task_completed')} 件',
          open: _asideStatsOpen,
          onToggle: () => setState(() => _asideStatsOpen = !_asideStatsOpen),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _asideKv('做完任务', '${_factNumber('task_completed')} 件'),
              _asideKv('记下习惯', '$checkedCount 个'),
              _asideKv('专注时长', '${_factNumber('focus_minutes')} 分'),
              if (widget.recordsEnabled)
                _asideKv(
                  '成果',
                  _recordFailed ? '—' : '${_outputCount ?? 0} 个',
                ),
              if (widget.onViewReview != null) ...[
                const SizedBox(height: SlowlightSpacing.xs),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FxButton(
                    label: '到回顾里看看',
                    size: FxButtonSize.sm,
                    variant: FxButtonVariant.ghost,
                    onPressed: widget.onViewReview,
                  ),
                ),
              ],
            ],
          ),
        ),
        _asideSection(
          title: '专注节奏',
          summary: '${_factNumber('focus_minutes')} 分',
          open: _asideFocusOpen,
          onToggle: () => setState(() => _asideFocusOpen = !_asideFocusOpen),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '准备好了就进入静心舞台。',
                style: SlowlightTypography.caption(context).copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (widget.onStartFocus != null) ...[
                const SizedBox(height: SlowlightSpacing.md),
                FxButton(
                  label: '开始专注',
                  icon: LucideIcons.play,
                  size: FxButtonSize.sm,
                  variant: FxButtonVariant.outline,
                  onPressed: widget.onStartFocus,
                ),
              ],
            ],
          ),
        ),
        _asideSection(
          title: '四个维度',
          summary: _dimensions.isEmpty ? '暂无' : '${_dimensions.length} 项',
          open: _asideDimOpen,
          onToggle: () => setState(() => _asideDimOpen = !_asideDimOpen),
          child: _dimensionCard(mobile: false),
        ),
      ],
    );
  }

  Widget _asideSection({
    required String title,
    required String summary,
    required bool open,
    required VoidCallback onToggle,
    required Widget child,
  }) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: fxBorder(context).withValues(alpha: 0.7)),
        ),
      ),
      padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FxInkWell(
            borderRadius: BorderRadius.circular(SlowlightRadius.sm),
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: SlowlightTypography.secondary(context).copyWith(
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                  Text(
                    '$summary  ${open ? '−' : '＋'}',
                    style: SlowlightTypography.caption(context).copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (open) ...[
            const SizedBox(height: SlowlightSpacing.md),
            child,
          ],
        ],
      ),
    );
  }

  Widget _asideKv(String label, String value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: SlowlightTypography.caption(context).copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Text(
            value,
            style: SlowlightTypography.tabular(
              SlowlightTypography.secondary(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _mobileHeader() {
    final now = DateTime.now();
    const weekdays = ['星期一', '星期二', '星期三', '星期四', '星期五', '星期六', '星期日'];
    // The Android prototype has one compact date/focus line. The shell owns
    // the page title; do not insert a second descriptive heading here.
    final date = Text(
      '${now.month}月${now.day}日 · ${weekdays[now.weekday - 1]}',
      key: const ValueKey('today.mobile.date'),
      style: SlowlightTypography.sectionTitle(context)
          .copyWith(fontWeight: FontWeight.w700),
    );
    final focus = widget.onStartFocus == null
        ? null
        : FxButton(
            label: '开始专注',
            icon: LucideIcons.timer,
            variant: FxButtonVariant.outline,
            size: FxButtonSize.sm,
            onPressed: widget.onStartFocus,
          );
    final wrapUp = FxButton(
      key: const ValueKey('today.wrapup.button'),
      label: _dayWrappedUp ? '已收尾' : '收尾今天',
      variant: FxButtonVariant.ghost,
      size: FxButtonSize.sm,
      onPressed: _openDayWrapUp,
    );
    return OverflowBar(
      alignment: MainAxisAlignment.spaceBetween,
      overflowAlignment: OverflowBarAlignment.end,
      spacing: SlowlightSpacing.md,
      overflowSpacing: SlowlightSpacing.xs,
      children: [
        date,
        Wrap(
          spacing: SlowlightSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            wrapUp,
            if (focus != null) focus,
          ],
        ),
      ],
    );
  }

  // 主工作台：事实优先、行动就近，所有数据使用现有 Review/Analytics 边界。

  Widget _knowledge({required bool mobile}) => DailyKnowledgeSection(
    key: _knowledgeKey, mobile: mobile, refreshTick: widget.refreshTick,
  );

  Widget _todayColumn(String key, List<Widget> children) => Column(
    key: ValueKey(key),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < children.length; i++) ...[
        if (i > 0) const SizedBox(height: SlowlightSpacing.xxxl),
        children[i],
      ],
    ],
  );

  List<Task> get _mainlineTasks {
    final pending = widget.tasks.where((t) => !t.isCompleted && !t.isCancelled);
    final prioritized = pending.where(
      (t) =>
          t.priority == 'urgent_important' ||
          t.priority == 'important' ||
          (t.dueTime != null && t.dueTime!.trim().isNotEmpty),
    );
    return prioritized.take(2).toList(growable: false);
  }

  Widget? _mainlineCard({required bool mobile}) {
    final mainline = _mainlineTasks;
    if (mainline.isEmpty || widget.tasksLoading || widget.tasksError) {
      return null;
    }
    final theme = Theme.of(context);
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: AppTheme.amberAccent(theme.brightness),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: SlowlightSpacing.md),
            Text(
              '今日主线',
              style: SlowlightTypography.cardTitle(context),
            ),
            const SizedBox(width: SlowlightSpacing.md),
            Text(
              '${mainline.length} 项重点',
              style: SlowlightTypography.caption(context).copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: SlowlightSpacing.md),
        for (var i = 0; i < mainline.length; i++)
          _taskRow(mainline[i], mobile, last: i == mainline.length - 1),
      ],
    );
    return KeyedSubtree(
      key: const ValueKey('today.mainline.card'),
      child: _card(
        body,
        padding: EdgeInsets.all(mobile ? SlowlightSpacing.xl : SlowlightSpacing.xxxl),
      ),
    );
  }

  Widget? _capacityBanner() {
    if (widget.tasksLoading || widget.tasksError) return null;
    final pending = widget.tasks
        .where((t) => !t.isCompleted && !t.isCancelled)
        .toList(growable: false);
    if (pending.length < 6) return null;
    final theme = Theme.of(context);
    final candidate = pending.lastWhere(
      (t) => t.priority != 'urgent_important',
      orElse: () => pending.last,
    );
    return FxCard(
      key: const ValueKey('today.capacity.banner'),
      padding: const EdgeInsets.symmetric(
        horizontal: SlowlightSpacing.xxxl,
        vertical: SlowlightSpacing.md,
      ),
      color: SlowlightSemanticColor.amberSoft(theme.brightness),
      border: Border.all(
        color: AppTheme.amberAccent(theme.brightness).withValues(alpha: 0.28),
      ),
      expanded: true,
      child: Row(
        children: [
          Icon(
            LucideIcons.feather,
            size: SlowlightIconSize.md,
            color: AppTheme.amberAccent(theme.brightness),
          ),
          const SizedBox(width: SlowlightSpacing.xl),
          Expanded(
            child: Text(
              '今天安排了 ${pending.length} 项待办，如果觉得偏满，可以先把「${candidate.title}」挪到明天。',
              style: SlowlightTypography.secondary(context),
            ),
          ),
          const SizedBox(width: SlowlightSpacing.md),
          FxButton(
            key: const ValueKey('today.capacity.postpone'),
            label: '挪到明天',
            size: FxButtonSize.sm,
            variant: FxButtonVariant.outline,
            onPressed: () => unawaited(_postponeTask(candidate)),
          ),
        ],
      ),
    );
  }

  String? _editorialFactSentence() {
    if (_reviewLoading || _reviewLoadFailed || _facts.isEmpty) return null;
    final doneTasks = (_facts['task_completed'] as num?)?.toInt() ?? 0;
    final doneHabits = (_facts['habit_checked'] as num?)?.toInt() ?? 0;
    final focusMin = (_facts['focus_minutes'] as num?)?.toInt() ?? 0;
    if (doneTasks == 0 && doneHabits == 0 && focusMin == 0) {
      return '今天从第一件小事开始';
    }
    final parts = <String>[
      if (doneTasks > 0) '完成了 $doneTasks 项任务',
      if (doneHabits > 0) '记下了 $doneHabits 次习惯',
      if (focusMin > 0) '专注了 $focusMin 分钟',
    ];
    return '今天已经${parts.join('，')}。';
  }

  Future<void> _openDayWrapUp() async {
    final controller = TextEditingController();
    final doneCount = widget.tasks.where((t) => t.isCompleted).length;
    final pendingCount =
        widget.tasks.where((t) => !t.isCompleted && !t.isCancelled).length;
    var saving = false;
    String? errorText;

    final saved = await FxDialog.show<bool>(
      context: context,
      title: '收尾今天',
      variant: FxDialogVariant.quick,
      child: StatefulBuilder(
        builder: (ctx, setModalState) {
          final theme = Theme.of(ctx);
          Future<void> submit() async {
            if (saving) return;
            final note = controller.text.trim();
            if (note.isEmpty) {
              FxDialog.finish(ctx, true);
              return;
            }
            setModalState(() {
              saving = true;
              errorText = null;
            });
            try {
              await _responses.create(
                content: note,
                entryType: 'observation',
                context: const {'source': 'day_wrapup'},
              );
              if (ctx.mounted) FxDialog.finish(ctx, true);
            } catch (_) {
              if (ctx.mounted) {
                setModalState(() {
                  saving = false;
                  errorText = '保存未确认，请稍后重试';
                });
              }
            }
          }

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '今天已完成 $doneCount 项任务，其余 $pendingCount 项未完待办可以留到明天再看。',
                style: SlowlightTypography.secondary(ctx).copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: SlowlightSpacing.xl),
              FxInput(
                key: const ValueKey('today.wrapup.input'),
                controller: controller,
                minLines: 2,
                maxLines: 4,
                placeholder: '留下一句今天的小结（可选）…',
              ),
              if (errorText != null) ...[
                const SizedBox(height: SlowlightSpacing.md),
                Text(
                  errorText!,
                  style: SlowlightTypography.caption(ctx).copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
              const SizedBox(height: SlowlightSpacing.xl),
              FxActionBar(
                actions: [
                  FxButton(
                    key: const ValueKey('today.wrapup.confirm'),
                    label: saving ? '保存中…' : '完成收尾',
                    onPressed: saving ? null : () => unawaited(submit()),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
    controller.dispose();
    if (!mounted || saved != true) return;
    setState(() {
      _dayWrappedUp = true;
      _tasksExpanded = false;
    });
    widget.onResponseSaved?.call();
    await _load();
  }

  Widget _desktop() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _overviewCard(),
      if (_capacityBanner() case final banner?) ...[
        const SizedBox(height: SlowlightSpacing.xl),
        banner,
      ],
      const SizedBox(height: SlowlightSpacing.xxxl),
      LayoutBuilder(builder: (context, constraints) {
        final columns = TodayWorkspaceLayout.columns(constraints.maxWidth);
        final mainline = _mainlineCard(mobile: false);
        final tasks = _taskCard(maxItems: 4, mobile: false);
        final habits = _habitCard(maxItems: 5, mobile: false);
        final timeline = _timelineCard();
        final knowledge = widget.knowledgeEnabled ? _knowledge(mobile: false) : null;
        final question = _shouldShowQuestion ? _questionCard() : null;
        final footprint = _dimensionCard(mobile: false);
        final action = _todayColumn('today.desktop.action', [
          if (mainline != null) mainline,
          tasks,
          habits,
          if (columns == 2 && question != null) question,
        ]);
        final review = _todayColumn('today.desktop.review', [
          if (knowledge != null) knowledge,
          if (columns != 3) timeline,
          if (columns != 2 && question != null) question,
          footprint,
        ]);
        if (_desktopAsideCollapsed && columns > 1) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              action,
              const SizedBox(height: SlowlightSpacing.xxxl),
              timeline,
            ],
          );
        }
        if (columns == 1) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            action, const SizedBox(height: SlowlightSpacing.xxxl), review,
          ]);
        }
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: columns == 3 ? 4 : 6, child: action),
          const SizedBox(width: SlowlightSpacing.xxxl),
          if (columns == 3) ...[
            Expanded(flex: 3, child: _todayColumn('today.desktop.timeline', [timeline])),
            const SizedBox(width: SlowlightSpacing.xxxl),
          ],
          Expanded(flex: columns == 3 ? 3 : 5, child: review),
        ]);
      }),
    ],
  );

  Widget _mobile() {
    final mainline = _mainlineCard(mobile: true);
    final capacity = _capacityBanner();
    final syncCard = _gentleCloudSyncCard();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_isFirstUseZeroData) ...[
          _firstUseWelcomeCard(),
          const SizedBox(height: SlowlightSpacing.xl),
        ],
        if (capacity != null) ...[
          capacity,
          const SizedBox(height: SlowlightSpacing.xl),
        ],
        if (mainline != null) ...[
          mainline,
          const SizedBox(height: SlowlightSpacing.xl),
        ],
        _taskCard(maxItems: 4, mobile: true),
        const SizedBox(height: SlowlightSpacing.xl),
        _habitCard(maxItems: 5, mobile: true),
        if (widget.knowledgeEnabled) ...[
          const SizedBox(height: SlowlightSpacing.xl),
          _knowledge(mobile: true),
        ],
        const SizedBox(height: SlowlightSpacing.xl),
        _timelineCard(mobile: true),
        if (_shouldShowQuestion) ...[
          const SizedBox(height: SlowlightSpacing.xl),
          _questionCard(mobile: true),
        ],
        const SizedBox(height: SlowlightSpacing.xl),
        _dimensionCard(mobile: true),
        if (syncCard != null) ...[
          const SizedBox(height: SlowlightSpacing.xl),
          syncCard,
        ],
      ],
    );
  }

  Widget _overviewCard() {
    final now = DateTime.now();
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final counts = <(String, String)>[
      ('任务完成', _factNumber('task_completed')),
      ('专注分钟', _factNumber('focus_minutes')),
      ('习惯记录', _factNumber('habit_checked')),
      if(widget.recordsEnabled)('成果',_recordFailed?'—':_outputCount?.toString()??'—'),
    ];
    final sentence = _editorialFactSentence();
    return _card(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FxSectionHeader(
            title: '今日事实',
            trailing: '${now.month}月${now.day}日 · ${weekdays[now.weekday - 1]}',
            trailingWidget: Wrap(
              spacing: SlowlightSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FxButton(
                  key: const ValueKey('today.wrapup.button'),
                  label: _dayWrappedUp ? '已收尾' : '收尾今天',
                  variant: FxButtonVariant.ghost,
                  size: FxButtonSize.sm,
                  onPressed: _openDayWrapUp,
                ),
                if (widget.onStartFocus != null)
                  FxButton(
                    label: '开始专注',
                    icon: LucideIcons.timer,
                    variant: FxButtonVariant.ghost,
                    size: FxButtonSize.sm,
                    onPressed: widget.onStartFocus,
                  ),
                FxIconButton(
                  key: const ValueKey('today.desktop.aside_toggle'),
                  icon: _desktopAsideCollapsed
                      ? LucideIcons.panelRightOpen
                      : LucideIcons.panelRightClose,
                  iconSize: SlowlightIconSize.sm,
                  tooltip: _desktopAsideCollapsed ? '展开旁注' : '收起旁注',
                  onPressed: () => setState(
                    () => _desktopAsideCollapsed = !_desktopAsideCollapsed,
                  ),
                ),
              ],
            ),
          ),
          if (sentence != null) ...[
            const SizedBox(height: SlowlightSpacing.xs),
            Text(
              sentence,
              key: const ValueKey('today.editorial.sentence'),
              style: SlowlightTypography.editorial(context),
            ),
          ],
          const SizedBox(height: SlowlightSpacing.xs),
          FxResponsiveFormGrid(
            minColumnWidth: 92,
            maxColumns: counts.length,
            horizontalGap: SlowlightSpacing.md,
            verticalGap: SlowlightSpacing.xs,
            children: [
              for (var i = 0; i < counts.length; i++)
                FxStatCell(
                  value: counts[i].$2,
                  label: counts[i].$1,
                  padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
                  backgroundColor: Colors.transparent,
                ),
            ],
          ),
          if (_reviewLoadFailed) ...[
            const SizedBox(height: 8),
            _partialUnavailable(_facts.isEmpty
                ? '今日事实暂时无法读取'
                : '今日事实刷新未确认，显示上次数据'),
          ],
        ],
      ),
      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
    );
  }

  String _factNumber(String key) {
    if ((_reviewLoadFailed || _reviewLoading) && _facts.isEmpty) return '—';
    return ((_facts[key] as num?)?.toInt() ?? 0).toString();
  }

  Widget _timelineCard({bool mobile = false}) {
    final combined=_combinedTimeline;
    final failed=_timelineLoadFailed||_recordFailed||_restFailed;
    final loading=_timelineLoading||_recordLoading||_restLoading;
    const previewLimit = 4;
    final items = _timelineExpanded
        ? combined
        : combined.take(previewLimit).toList(growable: false);
    final total = _timeline.length + (_recordTotal ?? 0) + _restTimeline.length;
    final truncated = (_recordTotal ?? 0) > _recordTimeline.length;
    final status = failed
        ? (combined.isEmpty ? '读取失败' : '上次数据')
        : loading
            ? '读取中'
            : truncated
                ? '已载入 ${combined.length}/$total 条'
                : '$total 条记录';
    final showScopeHelp = widget.recordsEnabled &&
        DataModeManager().isCloud && widget.restLoader == null;
    final scopeHelp = showScopeHelp
        ? FxIconButton(
            key: const ValueKey('today.timeline.help'),
            icon: LucideIcons.info,
            tooltip: '轨迹说明',
            onPressed: () async {
              await FxDialog.show<void>(
                context: context,
                title: '轨迹说明',
                child: const Text('云端休息记录仅包含新协议确认的数据，旧历史不自动补齐。'),
              );
            },
          )
        : null;
    final header = FxSectionHeader(
      title: '今天的轨迹',
      titleStyle: mobile
          ? SlowlightTypography.body(context).copyWith(
              fontWeight: FontWeight.w600,
            )
          : null,
      trailing: mobile && widget.onViewReview != null ? null : status,
      trailingWidget: mobile
          ? (widget.onViewReview == null && scopeHelp == null
              ? null
              : Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: SlowlightSpacing.xs,
                  children: [
                    if (widget.onViewReview != null)
                      _mobileSectionActions(status, '进入回顾 →', widget.onViewReview!),
                    if (scopeHelp != null) scopeHelp,
                  ],
                ))
          : Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: SlowlightSpacing.md,
              runSpacing: SlowlightSpacing.xs,
              children: [
                if (widget.onViewReview != null)
                  FxButton(
                    label: '进入回顾',
                    variant: FxButtonVariant.ghost,
                    size: FxButtonSize.sm,
                    onPressed: widget.onViewReview,
                  ),
                if (widget.onWriteObservation != null &&
                    (widget.recordsEnabled || combined.isNotEmpty || loading || failed))
                  FxIconButton(
                    icon: LucideIcons.penLine,
                    tooltip: widget.recordsEnabled?'快速记录':'记录观察',
                    onPressed: widget.onWriteObservation,
                  ),
                if (scopeHelp != null) scopeHelp,
              ],
            ),
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (failed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(combined.isEmpty ? '轨迹暂时没有读到' : '轨迹刷新未确认',
                    style: SlowlightTypography.secondary(context)
                        .copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: SlowlightSpacing.xs),
                Text(
                    combined.isEmpty
                        ? '已有任务和习惯仍可使用，记录没有被清空。'
                        : '以下包含已读取记录；部分来源未确认，请重新加载核对。',
                    style: SlowlightTypography.caption(context)),
                FxButton(
                  label: '重新加载',
                  variant: FxButtonVariant.outline,
                  size: FxButtonSize.sm,
                  onPressed: widget.onRefresh == null
                      ? _load
                      : () { widget.onRefresh!.call(); },
                ),
              ],
            ),
          ),
        if (loading && combined.isEmpty)
          mobile
              ? const FxSkeletonGroup(
                  child: FxSkeletonList(kind: FxSkeletonRowKind.timeline),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _empty('正在读取今天的轨迹…'),
                    const FxSkeletonGroup(
                      child: FxSkeletonList(kind: FxSkeletonRowKind.timeline),
                    ),
                  ],
                )
        else if (combined.isEmpty && !failed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('今天还没有留下记录',
                    style: SlowlightTypography.secondary(context)
                        .copyWith(fontWeight: FontWeight.w600)),
                if (widget.onWriteObservation != null && !widget.recordsEnabled)
                  FxButton(
                    label: '记录观察',
                    variant: FxButtonVariant.outline,
                    size: FxButtonSize.sm,
                    onPressed: widget.onWriteObservation,
                  ),
              ],
            ),
          ),
        if (combined.isNotEmpty) ...[
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0 && !mobile)
              FxSeparator.horizontal(color: fxDivider(context)),
            _timelineRow(items[i], mobile: mobile),
          ],
          if (combined.length > previewLimit)
            Align(
              alignment: Alignment.centerLeft,
              child: FxButton(
                label: _timelineExpanded ? '收起记录' : '展开更多记录',
                variant: FxButtonVariant.ghost,
                size: FxButtonSize.sm,
                onPressed: () =>
                    setState(() => _timelineExpanded = !_timelineExpanded),
              ),
            ),
        ],
      ],
    );
    if (mobile) {
      return Column(
        key: const ValueKey('today.section.timeline'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          const SizedBox(height: SlowlightSpacing.md),
          _card(
            content,
            padding: const EdgeInsets.symmetric(
              horizontal: SlowlightSpacing.xl,
              vertical: SlowlightSpacing.xs,
            ),
          ),
        ],
      );
    }
    return _card(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          const SizedBox(height: SlowlightSpacing.xs),
          content,
        ],
      ),
      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
    );
  }

  Widget _timelineRow(TodayTimelineItem item, {bool mobile = false}) {
    final theme = Theme.of(context);
    if(item.kind=='output'||item.kind=='summary'){
      final id=int.tryParse(item.id.split(':').last);
      return Row(crossAxisAlignment:CrossAxisAlignment.center,children:[
        if(mobile)SizedBox(width:42,child:Text(item.timeLabel,style:SlowlightTypography.caption(context)))
        else Icon(LucideIcons.bookOpen,size:16,color:theme.colorScheme.onSurfaceVariant),
        Expanded(child:FxListTile(
          key:ValueKey('today.timeline.row.${item.id}'),
          density:FxListTileDensity.detailed,
          title:item.title,
          subtitle:'${item.category} · ${item.recordMeta??''}${mobile?'':' · '+item.timeLabel}',
          trailing:const Icon(LucideIcons.chevronRight,size:16),
          onTap:id==null||widget.onRecordTap==null?null:()=>widget.onRecordTap!(
            item.kind=='output'?RecordKind.output:RecordKind.summary,id))),
      ]);
    }
    if (mobile) {
      // The Android prototype uses a time column, then title and type.
      // Desktop intentionally keeps the existing icon-led timeline.
      return Padding(
        key: ValueKey('today.timeline.row.${item.id}'),
        padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 42,
              child: Text(
                item.timeLabel,
                style: SlowlightTypography.tabular(
                  SlowlightTypography.caption(context).copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: AppTheme.amberAccent(theme.brightness),
                  shape: BoxShape.circle,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.description,
                      style: SlowlightTypography.body(context)),
                  const SizedBox(height: 3),
                  TimelineTypeLabel(kind: item.kind),
                ],
              ),
            ),
          ],
        ),
      );
    }
    final icon = switch (item.kind) {
      'task_completed' => LucideIcons.checkCheck,
      'habit_checked' => LucideIcons.repeat,
      'session_ended' => LucideIcons.timer,
      'rest' => LucideIcons.coffee,
      'observation' => LucideIcons.penLine,
      _ => LucideIcons.bookOpen,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: AppTheme.amberAccent(theme.brightness)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${item.category} · ${item.timeLabel}',
                    style: SlowlightTypography.tabular(
                      SlowlightTypography.caption(context)
                          .copyWith(color: theme.colorScheme.onSurfaceVariant),
                    )),
                const SizedBox(height: 3),
                Text(item.description,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: SlowlightTypography.body(context)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _dimensionCard({required bool mobile}) {
    return _card(
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FxSectionHeader(
            title: '最近 7 天 · 四维足迹',
            trailingWidget: widget.onViewReview == null
                ? null
                : FxButton(
                    label: '进入回顾',
                    variant: FxButtonVariant.ghost,
                    size: FxButtonSize.sm,
                    onPressed: widget.onViewReview,
                  ),
          ),
          const SizedBox(height: SlowlightSpacing.md),
          if (_dimensionLoadFailed)
            _partialUnavailable(_dimensions.isEmpty
                ? '四维统计暂时不可用'
                : '四维统计刷新未确认，以下为上次数据'),
          if (_dimensionLoadFailed && _dimensions.isNotEmpty)
            const SizedBox(height: SlowlightSpacing.md),
          if (_dimensionLoading && _dimensions.isEmpty && !_dimensionLoadFailed)
            _empty('正在读取四维统计…')
          else if (_dimensions.isEmpty && !_dimensionLoadFailed)
            _empty('还没有四维行为记录')
          else if (_dimensions.isNotEmpty &&
              _dimensions.every(
                (item) => (item['active_days'] as List? ?? const []).isEmpty,
              ))
            _empty('最近 7 天还没有归属四维的行为足迹')
          else if (_dimensions.isNotEmpty)
            LayoutBuilder(
              builder: (context, constraints) {
                // 四维卡片只根据当前组件真实宽度决定列数；
                // 字体放大通过内容自然增高处理，不在 130% 强制单列。
                final textScale = MediaQuery.textScalerOf(context).scale(12) / 12;
                final columns = constraints.maxWidth >= 320 * textScale ? 2 : 1;
                final gap = 8.0;
                final width =
                    (constraints.maxWidth - gap * (columns - 1)) / columns;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: _dimensions
                      .map(
                        (item) => SizedBox(
                          width: width,
                          child: _dimensionItem(item, compact: mobile),
                        ),
                      )
                      .toList(growable: false),
                );
              },
            ),
        ],
      ),
      padding: EdgeInsets.all(mobile ? SlowlightSpacing.xl : SlowlightSpacing.xxxl),
    );
  }

  Widget _dimensionItem(Map<String, dynamic> item, {required bool compact}) {
    final theme = Theme.of(context);
    final color = _parseColor(item['color']?.toString());
    final active = _activeDays(item);
    final activeCount =
        _lastSevenDays().where((day) => active.contains(_dateKey(day))).length;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SlowlightSpacing.md,
        vertical: SlowlightSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .06),
        border: Border.all(color: color.withValues(alpha: .18)),
        borderRadius: BorderRadius.circular(SlowlightRadius.md),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              item['name']?.toString() ?? '',
              style: SlowlightTypography.caption(
                context,
              ).copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          if (compact) ...[
            const SizedBox(width: 8),
            Expanded(
              child: FxProgress(
                value: activeCount / 7,
                height: 6,
                color: color,
                backgroundColor: color.withValues(alpha: .12),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$activeCount/7 天',
              style: SlowlightTypography.caption(
                context,
              ).copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ] else
            ..._lastSevenDays().map(
              (day) => Container(
                width: 7,
                height: 7,
                margin: const EdgeInsets.only(left: 3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: active.contains(_dateKey(day))
                      ? color
                      : fxSubtleSurface(context),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _mobileSectionActions(
    String status,
    String label,
    VoidCallback onPressed,
  ) {
    final theme = Theme.of(context);
    return Wrap(
      spacing: SlowlightSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          status,
          style: SlowlightTypography.caption(context)
              .copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        FxButton(
          label: label,
          variant: FxButtonVariant.ghost,
          size: FxButtonSize.sm,
          onPressed: onPressed,
        ),
      ],
    );
  }

  Widget _todayFoldAction({
    required String keyName,
    required String label,
    required VoidCallback onPressed,
  }) => FxButton(
    key: ValueKey(keyName),
    label: label,
    variant: FxButtonVariant.ghost,
    size: FxButtonSize.sm,
    onPressed: onPressed,
  );

  Widget _todayFoldActions(List<Widget> actions) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      FxSeparator.horizontal(color: fxDivider(context)),
      if (actions.length == 2)
        FxActionBar(
          leading: actions.first,
          actions: [actions.last],
        )
      else
        Wrap(
          spacing: SlowlightSpacing.md,
          runSpacing: SlowlightSpacing.xs,
          children: actions,
        ),
    ],
  );

  Widget _taskCard({required int maxItems, required bool mobile}) {
    final completed = widget.tasks.where((task) => task.isCompleted).length;
    final mainlineIds = _mainlineTasks.map((task) => task.id).toSet();
    // Fold only the presentation; deduplicate tasks already highlighted in 「今日主线」.
    final pending = widget.tasks
        .where((task) => !task.isCompleted && !mainlineIds.contains(task.id))
        .toList(growable: false);
    final completedTasks = widget.tasks.where((task) => task.isCompleted).toList(growable: false);
    final visible = (_tasksExpanded ? pending : pending.take(maxItems)).toList(growable: false);
    final more = pending.length > maxItems;
    final showCompleted = _completedTasksExpanded && completedTasks.isNotEmpty;
    final status = widget.tasksLoading
        ? '读取中'
        : widget.tasksError
            ? (widget.tasks.isEmpty ? '数量未知' : '上次数据')
            : '${completed}/${widget.tasks.length} 完成';
    final header = FxSectionHeader(
      title: '今日任务',
      titleStyle: mobile
          ? SlowlightTypography.body(context).copyWith(
              fontWeight: FontWeight.w600,
            )
          : null,
      trailing: mobile && widget.onViewAllTasks != null ? null : status,
      trailingWidget: mobile
          ? (widget.onViewAllTasks == null
              ? null
              : _mobileSectionActions(status, '查看全部 →', widget.onViewAllTasks!))
          : Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: SlowlightSpacing.md,
              runSpacing: SlowlightSpacing.xs,
              children: [
                if (widget.onViewAllTasks != null)
                  FxButton(
                    label: '查看全部',
                    variant: FxButtonVariant.ghost,
                    size: FxButtonSize.sm,
                    onPressed: widget.onViewAllTasks,
                  ),
                if (widget.onQuickAdd != null)
                  FxButton(
                    label: '添加任务',
                    icon: LucideIcons.plus,
                    variant: FxButtonVariant.outline,
                    size: FxButtonSize.sm,
                    onPressed: widget.onQuickAdd,
                  ),
              ],
            ),
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.tasksLoading || widget.tasksError)
          _coreStatus('任务', widget.tasksLoading, widget.tasksError,
              widget.tasks.isNotEmpty),
        if (widget.tasks.isEmpty && !widget.tasksLoading && !widget.tasksError)
          mobile
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('今天暂时没有任务',
                          style: SlowlightTypography.secondary(context)
                              .copyWith(fontWeight: FontWeight.w600)),
                      if (widget.onQuickAdd != null)
                        Text('可使用底部 ＋ 记下任务。',
                          style: SlowlightTypography.caption(context)),
                    ],
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: SlowlightSpacing.md,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('今天暂时没有任务',
                          style: SlowlightTypography.secondary(context)
                              .copyWith(fontWeight: FontWeight.w600)),
                      if (widget.onQuickAdd != null)
                        Text('可从上方添加任务。',
                          style: SlowlightTypography.caption(context)),
                    ],
                  ),
                )
        else ...[
          if (visible.isEmpty && completedTasks.isNotEmpty && mainlineIds.isEmpty &&
              !widget.tasksLoading && !widget.tasksError)
            _empty('今日任务已全部完成', compact: true),
          if (visible.isEmpty && mainlineIds.isNotEmpty &&
              !widget.tasksLoading && !widget.tasksError)
            _empty('其余待办已置顶在「今日主线」中', compact: true),
          for (var i = 0; i < visible.length; i++)
            _taskRow(visible[i], mobile, last: mobile && i == visible.length - 1),
          if (more || completedTasks.isNotEmpty)
            _todayFoldActions([
              if (more)
                _todayFoldAction(
                  keyName: 'today.tasks.pending',
                  label: _tasksExpanded ? '收起待办' : '展开剩余 ${pending.length - maxItems} 项',
                  onPressed: () => setState(() => _tasksExpanded = !_tasksExpanded),
                ),
              if (completedTasks.isNotEmpty)
                _todayFoldAction(
                  keyName: 'today.tasks.completed',
                  label: '${_completedTasksExpanded ? '收起' : '查看'}已完成 $completed 项',
                  onPressed: () => setState(() => _completedTasksExpanded = !_completedTasksExpanded),
                ),
            ]),
          if (showCompleted)
            for (var i = 0; i < completedTasks.length; i++)
              _taskRow(completedTasks[i], mobile,
                last: mobile && i == completedTasks.length - 1),
        ],
      ],
    );
    if (mobile) {
      return Column(
        key: const ValueKey('today.section.tasks'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          const SizedBox(height: SlowlightSpacing.md),
          _card(
            content,
            padding: const EdgeInsets.symmetric(
              horizontal: SlowlightSpacing.xl,
              vertical: SlowlightSpacing.xs,
            ),
          ),
        ],
      );
    }
    return _card(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [header, content],
      ),
      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
    );
  }

  Widget _taskRow(Task task, bool mobile, {bool last = false}) {
    final theme = Theme.of(context);
    final meta = _taskMeta(task);
    final largeText =
        MediaQuery.textScalerOf(context).scale(SlowlightTypography.bodySize) >=
            SlowlightTypography.bodySize * 1.3;
    final row = FxInkWell(
      borderRadius: BorderRadius.circular(SlowlightRadius.md),
      onTap: () => widget.onTaskTap?.call(task),
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        decoration: BoxDecoration(
          color: fxSurface(context),
          border: Border(
            bottom: last
                ? BorderSide.none
                : BorderSide(color: fxDivider(context)),
          ),
        ),
        child: Row(
          children: [
            if (!mobile) ...[
              Container(
                width: 3,
                height: 38,
                decoration: BoxDecoration(
                  color: AppTheme.priorityColor(task.priority),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 7),
            ],
            FxInkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: widget.onTaskToggle == null
                  ? null
                  : () {
                      if (mobile) HapticFeedback.lightImpact();
                      widget.onTaskToggle?.call(task);
                    },
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: task.isCompleted
                          ? theme.colorScheme.primary
                          : Colors.transparent,
                      border: Border.all(
                        color: task.isCompleted
                            ? theme.colorScheme.primary
                            : theme.colorScheme.outline,
                        width: 1.5,
                      ),
                    ),
                    child: task.isCompleted
                        ? const Icon(
                            LucideIcons.check,
                            size: 11,
                            color: Colors.white,
                          )
                        : null,
                  ),
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    task.title,
                    maxLines: largeText ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: SlowlightTypography.body(context).copyWith(
                      fontWeight: FontWeight.w500,
                      decoration:
                          task.isCompleted ? TextDecoration.lineThrough : null,
                      color: task.isCompleted
                          ? theme.colorScheme.onSurfaceVariant
                          : theme.colorScheme.onSurface,
                    ),
                  ),
                  if (meta.isNotEmpty)
                    Text(
                      meta,
                      maxLines: largeText ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: SlowlightTypography.caption(
                        context,
                      ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (!mobile ||
        !SlowlightPlatformDensity.usesMobileTouchTargets ||
        task.isCompleted ||
        widget.onTaskToggle == null) {
      return KeyedSubtree(
        key: ValueKey('today-task-${task.id}'),
        child: row,
      );
    }
    return TaskSwipeRow(
      key: ValueKey('today-task-${task.id}'),
      open: _revealedTaskId == task.id,
      onOpenChanged: (open) {
        final next = open ? task.id : null;
        if (_revealedTaskId != next) {
          setState(() => _revealedTaskId = next);
        }
      },
      onPostpone: () => _postponeTask(task),
      onComplete: () async {
        HapticFeedback.lightImpact();
        if (widget.onTaskSwipeComplete != null) {
          await widget.onTaskSwipeComplete!(task);
        } else {
          widget.onTaskToggle?.call(task);
        }
      },
      onMore: () => widget.onTaskTap?.call(task),
      child: row,
    );
  }

  Future<void> _postponeTask(Task task) async {
    try {
      HapticFeedback.lightImpact();
      await DataService().postponeTask(task.id, null);
      if (!mounted) return;
      // The swipe row is already busy until this Future resolves. Wait for
      // the owning workspace to refresh before reporting the new state.
      await widget.onRefresh?.call();
      if (!mounted) return;
      FxNotice.showContent(context, Text('已顺延到明天'));
    } catch (_) {
      if (!mounted) return;
      // The server may have persisted the action before a timeout. Do not
      // claim it failed and invite a second postpone of the same task.
      FxNotice.showContent(context, Text('顺延结果未确认，请刷新任务核对'));
    }
  }

  Widget _habitCard({required int maxItems, required bool mobile}) {
    final now = DateTime.now();
    final todayHabits = habitsForToday(widget.habits, now);
    final checked = todayHabits.where((habit) => habit.checkedToday).length;
    // Scope first, then retain existing availability groups and plan ordering.
    final ordered = sortHabitsByPlanTime(todayHabits, now);
    final unrecorded = ordered.where((habit) => !habit.checkedToday);
    final pending = [
      ...unrecorded.where((h) => !h.currentSlotCancelled && h.canCheckIn == true),
      ...unrecorded.where((h) => !h.currentSlotCancelled && h.canCheckIn == null),
      ...unrecorded.where((h) => h.currentSlotCancelled || h.canCheckIn == false),
    ];
    final recorded = ordered.where((habit) => habit.checkedToday).toList(growable: false);
    final visible = (_habitsExpanded ? pending : pending.take(maxItems)).toList(growable: false);
    final more = pending.length > maxItems;
    final status = widget.habitsLoading
        ? '读取中'
        : widget.habitsError
            ? (widget.habits.isEmpty ? '数量未知' : '上次数据')
            : '${checked}/${todayHabits.length} 已打卡';
    final header = FxSectionHeader(
      title: '习惯',
      titleStyle: mobile
          ? SlowlightTypography.body(context).copyWith(
              fontWeight: FontWeight.w600,
            )
          : null,
      trailing: mobile && widget.onViewAllHabits != null ? null : status,
      trailingWidget: widget.onViewAllHabits == null
          ? null
          : mobile
              ? _mobileSectionActions(
                  status,
                  '查看全部 →',
                  widget.onViewAllHabits!,
                )
              : FxButton(
                  label: '查看全部',
                  variant: FxButtonVariant.ghost,
                  size: FxButtonSize.sm,
                  onPressed: widget.onViewAllHabits,
                ),
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.habitsLoading || widget.habitsError)
          _coreStatus('习惯', widget.habitsLoading, widget.habitsError,
              widget.habits.isNotEmpty),
        if (!widget.habitsLoading && !widget.habitsError &&
            todayHabits.isNotEmpty) ...[
          const SizedBox(height: SlowlightSpacing.xs),
          FxProgress(
            key: const ValueKey('today.habit.progress'),
            value: checked / todayHabits.length,
            height: 4,
            color: Theme.of(context).colorScheme.onSurface,
            semanticsLabel: '今日有记录的习惯',
            semanticsValue: status,
          ),
          const SizedBox(height: SlowlightSpacing.md),
        ],
        if (widget.habits.isEmpty && !widget.habitsLoading && !widget.habitsError)
          mobile
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: SlowlightSpacing.xs,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('还没有创建习惯',
                          style: SlowlightTypography.secondary(context)
                              .copyWith(fontWeight: FontWeight.w600)),
                      if (widget.onCreateHabit != null ||
                          widget.onViewAllHabits != null)
                        FxButton(
                          label: '添加习惯',
                          icon: LucideIcons.plus,
                          variant: FxButtonVariant.ghost,
                          size: FxButtonSize.sm,
                          onPressed:
                              widget.onCreateHabit ?? widget.onViewAllHabits,
                        ),
                    ],
                  ),
                )
              : _emptyWithNext(
                  '还没有创建习惯',
                  '添加习惯',
                  widget.onCreateHabit ?? widget.onViewAllHabits,
                )
        else if (todayHabits.isEmpty &&
            !widget.habitsLoading && !widget.habitsError)
          _empty('今天没有习惯排期', compact: true)
        else ...[
          if (visible.isEmpty && recorded.isNotEmpty &&
              !widget.habitsLoading && !widget.habitsError)
            _empty('今天的习惯都留下记录了', compact: true),
          for (final habit in visible)
            _habitRow(habit, mobile),
          if (more || recorded.isNotEmpty)
            _todayFoldActions([
              if (more)
                _todayFoldAction(
                  keyName: 'today.habits.pending',
                  label: _habitsExpanded ? '收起待记录' : '展开剩余 ${pending.length - maxItems} 项',
                  onPressed: () => setState(() => _habitsExpanded = !_habitsExpanded),
                ),
              if (recorded.isNotEmpty)
                _todayFoldAction(
                  keyName: 'today.habits.recorded',
                  label: '${_recordedHabitsExpanded ? '收起' : '查看'}已打卡 $checked 项',
                  onPressed: () => setState(() => _recordedHabitsExpanded = !_recordedHabitsExpanded),
                ),
            ]),
          if (_recordedHabitsExpanded)
            for (final habit in recorded)
              _habitRow(habit, mobile),
        ],
      ],
    );
    if (mobile) {
      return Column(
        key: const ValueKey('today.section.habits'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          const SizedBox(height: SlowlightSpacing.md),
          _card(
            content,
            padding: const EdgeInsets.symmetric(
              horizontal: SlowlightSpacing.xl,
              vertical: SlowlightSpacing.xs,
            ),
          ),
        ],
      );
    }
    return _card(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [header, content],
      ),
      padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
    );
  }

  Widget _coreStatus(String name, bool loading, bool error, bool hasData) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (loading && !hasData)
          FxSkeletonGroup(
            child: FxSkeletonList(
              kind: name == '任务'
                  ? FxSkeletonRowKind.task
                  : FxSkeletonRowKind.habit,
            ),
          )
        else if (!loading) ...[
          Text(hasData ? '${name}刷新失败，以下为上次数据。' : '${name}暂时无法加载，当前数量未知。'),
          FxButton(
              label: '重新加载$name',
              variant: FxButtonVariant.outline,
              onPressed: widget.onRefresh),
        ],
      ]),
    );
  }

  Widget _habitRow(Habit habit, bool mobile) {
    final theme = Theme.of(context);
    final planTime = HabitScheduleRule.planTimeLabel(habit.scheduleRule,
        legacyTime: habit.specificTime);
    var frequency = habit.frequencyText;
    final raw = habit.scheduleRule;
    if (planTime.isNotEmpty && raw['kind'] == 'interval' &&
        raw['unit'] == 'hour' && raw['hour_mode'] == 'window') {
      frequency = frequency.replaceFirst(
          '（${raw['window_start']}–${raw['window_end']}）', '');
    }
    final pending = widget.pendingHabitIds.contains(habit.id);
    final cancelled = habit.currentSlotCancelled;
    final canAppend = !cancelled && (habit.allowsMultipleRecordsToday ||
        (habit.checkedToday && habit.canCheckIn == true));
    if (mobile) {
      return Container(
        key: ValueKey('today.habit.${habit.id}'),
        constraints: const BoxConstraints(minHeight: 52),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: fxSubtleSurface(context),
                borderRadius: BorderRadius.circular(SlowlightRadius.md),
              ),
              child: Text(
                habit.icon,
                style: const TextStyle(fontSize: SlowlightTypography.bodySize),
              ),
            ),
            const SizedBox(width: SlowlightSpacing.md),
            Expanded(
              child: FxInkWell(
                onTap: widget.onViewAllHabits,
                onLongPress: pending || cancelled || widget.onHabitLongPress == null
                    ? null
                    : () => widget.onHabitLongPress?.call(habit),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: SlowlightControlSize.minTouchTarget,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _habitTitle(habit, planTime, mobile: true,
                          showPlanTime: planTime.isNotEmpty, canAppend: canAppend),
                      Wrap(
                        spacing: SlowlightSpacing.xs,
                        runSpacing: SlowlightSpacing.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (cancelled || frequency.isNotEmpty)
                            Text(cancelled ? '本次排期已取消' : frequency,
                            style: SlowlightTypography.caption(context).copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            )),
                          _habitRecentDays(habit),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: SlowlightSpacing.md),
            // The visible mark stays small; the existing FxIconButton
            // retains the platform 44dp hit area and focus behavior.
            Stack(
              alignment: Alignment.center,
              children: [
                if (habit.checkedToday && !canAppend && !pending)
                  IgnorePointer(
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.colorScheme.onSurface.withValues(alpha: .10),
                      ),
                    ),
                  ),
                FxIconButton(
                  key: ValueKey('today.habit.record.${habit.id}'),
                  icon: canAppend
                      ? LucideIcons.circlePlus
                      : habit.checkedToday
                          ? LucideIcons.circleCheck
                          : LucideIcons.circle,
                  iconSize: SlowlightIconSize.xl,
                  foregroundColor: pending
                      ? Colors.transparent
                      : habit.checkedToday && !canAppend
                          ? theme.colorScheme.onSurface
                          : theme.colorScheme.onSurfaceVariant,
                  tooltip: cancelled
                      ? '本次排期已取消'
                      : pending
                      ? '处理中'
                      : canAppend
                      ? '为「${habit.name}」新增一次记录'
                      : habit.checkedToday
                          ? '已记录「${habit.name}」，点击可取消今天的打卡'
                          : '记录「${habit.name}」今天的打卡',
                  onPressed: pending || cancelled || widget.onHabitToggle == null
                      ? null
                      : () {
                          HapticFeedback.lightImpact();
                          widget.onHabitToggle?.call(habit);
                        },
                ),
                if (pending)
                  const IgnorePointer(child: FxSpinner(size: 14, semanticsLabel: '处理中')),
              ],
            ),
          ],
        ),
      );
    }
    // The circular action uses the existing V3 callback, not a separate
    // completion toggle. Multi-record habits retain their append behavior.
    final recordAction = pending || cancelled || widget.onHabitToggle == null
        ? null
        : () => widget.onHabitToggle!.call(habit);
    return Container(
      key: ValueKey('today.desktop.habit.${habit.id}'),
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
      child: LayoutBuilder(builder: (context, constraints) {
        final showTimeColumn = constraints.maxWidth >= 300 &&
            MediaQuery.textScalerOf(context).scale(1) < 1.3;
        return Row(
        children: [
          if (showTimeColumn) ...[
            SizedBox(width: 56, child: _habitPlanTime(habit, planTime)),
            const SizedBox(width: SlowlightSpacing.md),
          ],
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: fxSubtleSurface(context),
              borderRadius: BorderRadius.circular(SlowlightRadius.md),
            ),
            child: Text(habit.icon,
                style: const TextStyle(fontSize: SlowlightTypography.bodySize)),
          ),
          const SizedBox(width: SlowlightSpacing.md),
          Expanded(
            child: FxInkWell(
              onTap: recordAction,
              canRequestFocus: false,
              excludeFromSemantics: true,
              borderRadius: BorderRadius.circular(SlowlightRadius.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _habitTitle(habit, planTime, mobile: false,
                      showPlanTime: !showTimeColumn, canAppend: canAppend),
                  const SizedBox(height: SlowlightSpacing.xs),
                  Wrap(
                    spacing: SlowlightSpacing.md,
                    runSpacing: SlowlightSpacing.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (cancelled || frequency.isNotEmpty)
                        Text(cancelled ? '本次排期已取消' : frequency,
                            style: SlowlightTypography.caption(context).copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            )),
                      _habitRecentDays(habit),
                      if (habit.streakCount > 0)
                        Text('连续 ${habit.streakCount}',
                            style: SlowlightTypography.caption(context).copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            )),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: SlowlightSpacing.md),
          FxIconButton(
            key: ValueKey('today.desktop.habit.record.${habit.id}'),
            icon: canAppend
                ? LucideIcons.circlePlus
                : habit.checkedToday
                    ? LucideIcons.circleCheck
                    : LucideIcons.circle,
            iconSize: SlowlightIconSize.lg,
            foregroundColor: habit.checkedToday && !canAppend
                ? theme.colorScheme.onSurface
                : theme.colorScheme.onSurfaceVariant,
            tooltip: cancelled
                ? '本次排期已取消'
                : pending
                ? '处理中'
                : canAppend
                    ? '为「${habit.name}」新增一次记录'
                    : habit.checkedToday
                        ? '已记录「${habit.name}」，点击可取消今天的打卡'
                        : '记录「${habit.name}」今天的打卡',
            busy: pending,
            onPressed: recordAction,
          ),
        ],
        );
      }),
    );
  }

  Widget _habitPlanTime(Habit habit, String planTime) => Text(
    planTime.isEmpty ? '—' : planTime,
    key: ValueKey('today.habit.plan_time.${habit.id}'),
    semanticsLabel: planTime.isEmpty ? '无明确计划时间' : '计划时间 $planTime',
    style: SlowlightTypography.caption(context).copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  );

  Widget _habitTitle(Habit habit, String planTime, {
    required bool mobile, required bool showPlanTime, required bool canAppend,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final name = Text(
      habit.name,
      maxLines: mobile ? 1 : null,
      overflow: mobile ? TextOverflow.ellipsis : null,
      style: mobile
          ? SlowlightTypography.secondary(context).copyWith(fontWeight: FontWeight.w600)
          : SlowlightTypography.body(context).copyWith(
              fontWeight: FontWeight.w500,
              color: habit.checkedToday && !canAppend ? scheme.onSurfaceVariant : scheme.onSurface,
            ),
    );
    if (!showPlanTime) return name;
    return Wrap(
      spacing: SlowlightSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [name, _habitPlanTime(habit, planTime)],
    );
  }

  Widget _habitRecentDays(Habit habit) {
    final days = _lastSevenDays();
    final checked = habit.checkedDays.toSet();
    return Wrap(
      key: ValueKey('today.desktop.habit.days.${habit.id}'),
      spacing: SlowlightSpacing.xs,
      runSpacing: SlowlightSpacing.xs,
      children: [
        for (var i = 0; i < days.length; i++)
          Semantics(
            label: '${days[i].month}月${days[i].day}日${checked.contains(_dateKey(days[i])) || (i == days.length - 1 && habit.checkedToday) ? '有记录' : '无记录'}',
            child: Container(
              key: ValueKey('today.desktop.habit.day.${habit.id}.$i'),
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: checked.contains(_dateKey(days[i])) ||
                        (i == days.length - 1 && habit.checkedToday)
                    ? Theme.of(context).colorScheme.onSurface
                    : fxSubtleSurface(context),
              ),
            ),
          ),
      ],
    );
  }

  Widget _partialUnavailable(String message) => Row(
        children: [
          Expanded(
            child: Text(message, style: SlowlightTypography.secondary(context)),
          ),
          FxButton(
            label: '重试',
            size: FxButtonSize.sm,
            variant: FxButtonVariant.ghost,
            onPressed: _load,
          ),
        ],
      );

  bool get _shouldShowQuestion =>
      _reviewLoading ||
      _reviewLoadFailed || _questionCheckFailed ||
      _insights.any((item) => !_ignored.contains(item.id));

  Widget _questionCard({bool mobile = false}) {
    final theme = Theme.of(context);
    final visible = _insights
        .where((item) => !_ignored.contains(item.id))
        .take(1)
        .toList(growable: false);
    final insight = visible.isEmpty ? null : visible.first;
    return _card(
      FxInkWell(
        borderRadius: BorderRadius.circular(SlowlightRadius.lg),
        onTap: _reviewLoadFailed || !_questionChecked || _responding || insight == null
            ? null
            : () => _respond(insight),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FxChip(
              label: '今日提问',
              backgroundColor: activePalette.accent.withValues(alpha: .12),
              foregroundColor: activePalette.accent,
              borderRadius: SlowlightRadius.pill,
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            ),
            const SizedBox(height: 8),
            if (_reviewLoadFailed) ...[
              _partialUnavailable(insight == null
                  ? '今日提问暂时无法读取'
                  : '今日提问刷新未确认，以下为上次提问'),
              if (insight != null) const SizedBox(height: SlowlightSpacing.xs),
            ],
            if (!_reviewLoadFailed || insight != null)
              Text(
                insight?.content ??
                    (_reviewLoading ? '正在读取今日提问…' : '今天暂时没有特别需要关注的变化。'),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: SlowlightTypography.secondary(context).copyWith(
                  fontWeight:
                      insight == null ? FontWeight.w400 : FontWeight.w600,
                ),
              ),
            if (!_reviewLoadFailed && !_questionChecked && insight != null) ...[
              const SizedBox(height: SlowlightSpacing.xs),
              if(_questionCheckFailed)
                _partialUnavailable('回应记录未核对成功，请重试')
              else Text('正在核对已保存的回应…',style:SlowlightTypography.caption(context)),
            ],
            if (insight != null && !_reviewLoadFailed && _questionChecked) ...[
              const SizedBox(height: 8),
              Text(
                '点击去回应 →',
                style: SlowlightTypography.caption(
                  context,
                ).copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
      padding: EdgeInsets.all(mobile ? SlowlightSpacing.xl : SlowlightSpacing.xxxl),
    );
  }

  Future<void> _respond(Insight insight) async {
    if(_responding||!_questionChecked||_ignored.contains(insight.id))return;
    if (widget.onInsightAction != null) {
      widget.onInsightAction?.call(insight);
      return;
    }
    setState(()=>_responding=true);
    try{
      final saved = await ReflectionComposer.show(context,questionId:insight.id,prompt:insight.content,
        contextData:{'question_type':insight.type,'question_prompt':insight.content,'source':'today',if(insight.day!=null)'question_day':insight.day});
      if(!mounted)return;
      if(saved){setState(()=>_ignored.add(insight.id));widget.onResponseSaved?.call();}
      // A closed dialog may have had an uncertain write outcome.
      await _load();
    }finally{if(mounted)setState(()=>_responding=false);}
  }

  // 空状态保留单一全局主入口；这里仅提供就近的轻量下一步链接。
  Widget _emptyWithNext(
    String title,
    String action,
    VoidCallback? onNext, {
    bool compact = false,
  }) =>
      Padding(
        padding: EdgeInsets.symmetric(
          vertical: compact ? SlowlightSpacing.xs : SlowlightSpacing.md,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: SlowlightTypography.secondary(context).copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                )),
            if (onNext != null)
              FxButton(
                label: action,
                icon: LucideIcons.plus,
                variant: FxButtonVariant.link,
                size: FxButtonSize.sm,
                onPressed: onNext,
              ),
          ],
        ),
      );

  Widget _empty(String text, {bool compact = false}) => Padding(
        padding: EdgeInsets.symmetric(
          vertical: compact ? SlowlightSpacing.xs : SlowlightSpacing.md,
        ),
        child: Text(
          text,
          style: SlowlightTypography.secondary(
            context,
          ).copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      );

  Set<String> _activeDays(Map<String, dynamic> item) =>
      (item['active_days'] as List?)
          ?.map((value) => value.toString())
          .toSet() ??
      <String>{};

  List<DateTime> _lastSevenDays() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return List.generate(
      7,
      (index) => today.subtract(Duration(days: 6 - index)),
    );
  }

  String _taskMeta(Task task) {
    final parts = <String>[];
    final listName = task.list?.name.trim() ?? '';
    if (listName.isNotEmpty) parts.add(listName);
    if (task.isCompleted && task.completedAt != null) {
      parts.add(
        '${_two(task.completedAt!.hour)}:${_two(task.completedAt!.minute)} 完成',
      );
    } else if (task.dueTime != null && task.dueTime!.trim().isNotEmpty) {
      parts.add('${task.dueTime!.trim()} 前');
    } else if (task.dueDate != null) {
      parts.add('${task.dueDate!.month}/${task.dueDate!.day}');
    } else if (!task.isCompleted) {
      parts.add('随时');
    }
    return parts.join(' · ');
  }

  String _dateKey(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${_two(value.month)}-${_two(value.day)}';
  String _two(int value) => value.toString().padLeft(2, '0');
  Color _parseColor(String? value) {
    try {
      var hex = (value ?? '').replaceAll('#', '');
      if (hex.length == 6) hex = 'FF$hex';
      return Color(int.parse(hex, radix: 16));
    } catch (_) {
      return AppTheme.info;
    }
  }
}

