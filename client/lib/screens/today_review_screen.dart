import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/habit.dart';
import '../models/habit_log.dart';
import '../models/reflection_entry.dart';
import '../models/today_timeline_item.dart';
import '../repositories/habit_repository.dart';
import '../repositories/reflection_repository.dart';
import '../services/api/review_api.dart';
import '../theme/app_theme.dart';
import '../models/read_state.dart';
import '../ui/fx.dart';
import '../utils/color_utils.dart';
import '../utils/local_time_boundary.dart';
import '../widgets/reminder_review_body.dart';
import '../widgets/review/review_timeline_item.dart';
import '../widgets/review/review_period_workspace.dart';
import '../widgets/timeline_type_label.dart';
import '../widgets/review/task_30day_tab.dart';
import 'stats_screen.dart';
import 'time_distribution_screen.dart';
import 'weekly_review_screen.dart';

/// 回顾：看事实 → 回应问题 → 留下解释。
/// 回顾页采用已确认的 Android / Windows 响应式信息结构；组件复用 Fx。
class TodayReviewScreen extends StatefulWidget {
  final String initialReviewMode;
  final bool periodWorkspace;
  final bool active;
  final int refreshTick;
  final VoidCallback? onRecordsChanged;
  final ValueChanged<StatsDestination>? onStatsNavigate;
  final Future<void> Function(TimeDistributionDestination)?
      onTimeDistributionNavigate;
  /// A verified search result to pin without changing today's statistics.
  final ReflectionEntry? focusObservation;
  final int focusRequestId;
  final ReflectionRepository? reflectionRepository;
  final HabitRepository? habitRepository;
  final Future<Map<String, dynamic>> Function()? reviewLoader;
  /// Optional test seam; production reuses the existing Local/Cloud ReviewApi.
  final Future<ReviewPeriodTimeline> Function(int offset)? todayTimelineLoader;

  const TodayReviewScreen({
    super.key,
    this.initialReviewMode = 'tasks',
    this.periodWorkspace = false,
    this.active = true,
    this.refreshTick = 0,
    this.onRecordsChanged,
    this.onStatsNavigate,
    this.onTimeDistributionNavigate,
    this.focusObservation,
    this.focusRequestId = 0,
    this.reflectionRepository,
    this.habitRepository,
    this.reviewLoader,
    this.todayTimelineLoader,
  });

  @override
  State<TodayReviewScreen> createState() => _TodayReviewScreenState();
}

class _TodayReviewScreenState extends State<TodayReviewScreen> {
  bool _loading = true;
  bool _hasConfirmedReview = false;
  String? _error;
  String? _refreshError;
  List<String> _reflectionUnavailable = const [];
  List<String> _habitUnavailable = const [];
  List<String> get _partialUnavailable =>
      [..._reflectionUnavailable, ..._habitUnavailable];
  Map<String, dynamic> _review = {};
  List<ReflectionEntry> _reflections = const [];
  // A question is not safe to submit until saved responses were checked.
  bool _reflectionsChecked = false;
  final Map<String,ReflectionEntry> _questionResponses={};
  List<_TodayHabitFact> _todayHabitFacts = const [];
  int _viewIndex = 0;
  bool _legacyOpen = false;
  bool _legacyLoaded = false;
  bool _legacyVisited = false;
  int _legacyRefreshTick = 0;
  int _periodIndex = 0;
  String _reviewFilter = 'all';
  List<TodayTimelineItem>? _nativeToday;
  bool _nativeHasMore = false;
  int _nativeNextOffset = 0;
  bool _nativeLoadingMore = false;
  bool _nativePageFailed = false;
  final Set<String> _answered = {};
  final Set<String> _expanded = {};
  final Map<String, TextEditingController> _answerControllers = {};
  final TextEditingController _noteController = TextEditingController();
  // Parent-owned drafts survive the child period pages being unmounted.
  final TextEditingController _weekResponseDraft = TextEditingController();
  final TextEditingController _monthResponseDraft = TextEditingController();
  bool _savingNote = false;
  bool _noteResultUnknown = false;
  final Set<String> _savingAnswers = <String>{};
  final Set<String> _unknownAnswers = <String>{};
  ReflectionRepository get _reflectionRepository =>
      widget.reflectionRepository ?? ReflectionRepository();
  int _loadVersion = 0;
  final GlobalKey _focusedObservationKey = GlobalKey();
  int? _lastQueuedFocusRequest;

  @override
  void initState() {
    super.initState();
    _legacyOpen = !widget.periodWorkspace || widget.focusObservation != null;
    _legacyVisited = _legacyOpen;
    if (_legacyOpen) { _legacyLoaded = true; _load(); }
    if (widget.initialReviewMode == 'rest') {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openRestReview());
    }
  }

  @override
  void didUpdateWidget(covariant TodayReviewScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if(_legacyLoaded&&widget.active&&(!oldWidget.active||widget.refreshTick!=oldWidget.refreshTick))unawaited(_load());
    if (widget.focusRequestId != oldWidget.focusRequestId) {
      _lastQueuedFocusRequest = null;
      if (widget.focusObservation != null) {
        _legacyOpen = true;
        _legacyVisited = true;
        if (!_legacyLoaded) { _legacyLoaded = true; unawaited(_load()); }
        _viewIndex = 0;
        _periodIndex = 0;
        _reviewFilter = 'all';
      }
    }
  }

  @override
  void dispose() {
    _noteController.dispose();
    _weekResponseDraft.dispose();
    _monthResponseDraft.dispose();
    for (final controller in _answerControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  TextEditingController _controllerFor(Map<String, dynamic> question) {
    final id = question['id']?.toString() ?? '';
    final key = id.isEmpty ? question['content']?.toString() ?? '' : id;
    return _answerControllers.putIfAbsent(key, TextEditingController.new);
  }

  String _questionKey(Map<String, dynamic> question) {
    final id = question['id']?.toString() ?? '';
    return id.isEmpty ? question['content']?.toString() ?? '' : id;
  }

  Future<void> _load() async {
    final version = ++_loadVersion;
    if (mounted) {
      setState(() {
        // Main review facts are independent of recent responses and per-habit
        // log queries. Keep confirmed facts and draft visible while refreshing.
        _loading = !_hasConfirmedReview;
        if (SlowlightPlatformDensity.usesMobileTouchTargets) {
          _nativeToday = null;
          _nativeNextOffset = 0;
          _nativeHasMore = false;
          _nativeLoadingMore = false;
          _nativePageFailed = false;
        }
        _error = null;
        _refreshError = null;
        _reflectionsChecked = false;
        if (!_hasConfirmedReview) {
          _reflectionUnavailable = const [];
          _habitUnavailable = const [];
        }
      });
    }

    // Do not wait for auxiliary repositories before rendering Today facts.
    // Each task updates only its own state, and older results cannot win.
    unawaited(_loadReflections(version));
    unawaited(_loadHabitDetails(version));
    // Native Local/Cloud events are the single source for the full Android day.
    // Test loaders without a native seam keep their existing isolated fixtures.
    if (SlowlightPlatformDensity.usesMobileTouchTargets &&
        widget.focusObservation == null &&
        (widget.reviewLoader == null || widget.todayTimelineLoader != null)) {
      unawaited(_loadNativeToday(version));
    }

    try {
      final review = await (widget.reviewLoader ?? ReviewApi.getTodayReview)();
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _review = review;
        _hasConfirmedReview = true;
        _refreshError = null;
        _loading = false;
      });
      unawaited(_loadQuestionResponses(version,review));
    } catch (error) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        if (_hasConfirmedReview) {
          _refreshError = error.toString();
        } else {
          _error = error.toString();
        }
        _loading = false;
      });
    }
  }


  Future<ReviewPeriodTimeline> _readNativeToday(int offset) =>
      widget.todayTimelineLoader?.call(offset) ??
      ReviewApi.getPeriodTimeline(period: 'today', offset: offset);

  Future<void> _loadNativeToday(int version) async {
    try {
      final result = await _readNativeToday(0);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _nativeToday = result.items;
        _nativeHasMore = result.hasMore;
        _nativeNextOffset = result.items.length;
        _nativeLoadingMore = false;
        _nativePageFailed = false;
      });
    } catch (_) {
      if (!mounted || version != _loadVersion) return;
      // Keep last confirmed rows; the existing Review facts remain a fallback.
      setState(() => _nativePageFailed = true);
    }
  }

  Future<void> _loadMoreNativeToday() async {
    final old = _nativeToday;
    if (old == null || !_nativeHasMore || _nativeLoadingMore) return;
    final version = _loadVersion;
    setState(() {
      _nativeLoadingMore = true;
      _nativePageFailed = false;
    });
    try {
      final next = await _readNativeToday(_nativeNextOffset);
      if (!mounted || version != _loadVersion) return;
      final ids = old.map((event) => event.id).toSet();
      final newItems = next.items.where((event) => ids.add(event.id));
      setState(() {
        _nativeToday = TodayTimelineItem.sorted([...old, ...newItems]);
        _nativeHasMore = next.hasMore && next.items.isNotEmpty;
        _nativeNextOffset += next.items.length;
        _nativeLoadingMore = false;
      });
    } catch (_) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _nativePageFailed = true;
        _nativeLoadingMore = false;
      });
    }
  }

  Future<void> _loadReflections(int version) async {
    try {
      final entries = await _reflectionRepository.recent(limit: 30);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _reflections = entries;
        // Recent history is only for display, never proof of an absent reply.
        _reflectionUnavailable = _reflectionUnavailable.where((s)=>s!='历史记录').toList();
      });
    } catch (_) {
      if (!mounted || version != _loadVersion) return;
      // Keep already confirmed saved responses; failure is not empty.
      setState(() {
        _reflectionUnavailable = {..._reflectionUnavailable,'历史记录'}.toList();
      });
    }
  }

  Future<void> _loadQuestionResponses(int version,Map<String,dynamic> review) async {
    try{
      final confirmed=<String,ReflectionEntry>{};
      for(final question in (review['questions'] as List? ?? const []).whereType<Map>()){
        final id=question['id']?.toString()??'';
        if(id.isEmpty)throw StateError('问题身份未确认');
        final entry=await _reflectionRepository.findTodayQuestionResponse(id,expectedDay:question['day']?.toString());
        if(entry!=null)confirmed[id]=entry;
      }
      if(!mounted||version!=_loadVersion)return;
      setState((){
        _questionResponses..clear()..addAll(confirmed);
        _answered..clear()..addAll(confirmed.keys);
        _reflectionsChecked=true;
        _reflectionUnavailable=_reflectionUnavailable.where((s)=>s!='回应记录').toList();
      });
    }catch(_){
      if(!mounted||version!=_loadVersion)return;
      setState((){_reflectionsChecked=false;_reflectionUnavailable={..._reflectionUnavailable,'回应记录'}.toList();});
    }
  }

  List<ReflectionEntry> get _visibleReflections => {
    for(final entry in _questionResponses.values)entry.id:entry,
    for(final entry in _reflections) if(!_questionResponses.values.any((q)=>q.questionId!=null&&q.questionId==entry.questionId&&entry.id<0&&q.id>0))entry.id:entry,
  }.values.toList();

  Future<void> _loadHabitDetails(int version) async {
    final unavailable = <String>[];
    final failedHabitIds = <int>{};
    try {
      final facts = await _loadTodayHabitFacts(unavailable, failedHabitIds);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        // Partial per-habit failures must not wipe confirmed fact rows.
        // Keep old entries only for habits whose logs were unavailable.
        if (failedHabitIds.isEmpty) {
          _todayHabitFacts = facts;
        } else {
          // Names are not identifiers: two habits may share the same title.
          // Only preserve rows belonging to the exact failed habit ID.
          _todayHabitFacts = [
            ...facts,
            ..._todayHabitFacts.where(
              (row) => failedHabitIds.contains(row.habit.id),
            ),
          ]..sort(_compareHabitFactsByOccurredAt);
        }
        _habitUnavailable = List<String>.unmodifiable(unavailable);
      });
    } catch (_) {
      if (!mounted || version != _loadVersion) return;
      setState(() => _habitUnavailable = const ['习惯明细']);
    }
  }

  DateTime _habitFactOccurredAt(HabitLog log) =>
      log.occurredAt ?? log.createdAt;

  int _compareHabitFactsByOccurredAt(
      _TodayHabitFact first, _TodayHabitFact second) =>
      _habitFactOccurredAt(first.log).compareTo(
        _habitFactOccurredAt(second.log),
      );

  Future<List<_TodayHabitFact>> _loadTodayHabitFacts(
      List<String> unavailable, Set<int> failedHabitIds) async {
    final repository = widget.habitRepository ?? HabitRepository();
    final habits = await repository.getAll();
    final now = DateTime.now();
    final dateKey = '${now.year}-${_two(now.month)}-${_two(now.day)}';
    final monthKey = '${now.year}-${_two(now.month)}';
    final facts = <_TodayHabitFact>[];

    // Independent habit queries should not block one another.
    await Future.wait<void>(habits.map((habit) async {
      try {
        final logs = await repository.logs(habit.id, month: monthKey);
        for (final log in logs) {
          if (log.date == dateKey) {
            facts.add(_TodayHabitFact(habit: habit, log: log));
          }
        }
      } catch (_) {
        failedHabitIds.add(habit.id);
        unavailable.add('习惯「${habit.name}」明细');
      }
    }));
    facts.sort(_compareHabitFactsByOccurredAt);
    return facts;
  }

  Future<void> _openRestReview() async {
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const ReminderReviewScreen()),
    );
  }

  void _openRelated(String tool) {
    if (tool == 'rest') { unawaited(_openRestReview()); return; }
    setState(() {
      _legacyOpen = true;
      _legacyVisited = true;
      _reviewFilter = 'all';
      _viewIndex = tool == 'stats' ? 1 : tool == 'distribution' ? 2 : 0;
      _periodIndex = tool == 'weekly' ? 1 : tool == 'rolling' ? 2 : 0;
    });
    if (tool == 'today') {
      _legacyLoaded = true;
      unawaited(_load());
    }
  }

  void _returnToPeriod() {
    setState(() { _legacyOpen=false; _legacyRefreshTick++; });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.periodWorkspace) return _legacyView();
    return IndexedStack(index: _legacyOpen ? 1 : 0,children:[
      TickerMode(enabled:widget.active&&!_legacyOpen,
        child:ReviewPeriodWorkspace(
          active:widget.active&&!_legacyOpen,refreshTick:widget.refreshTick+_legacyRefreshTick,
          onRecordsChanged:widget.onRecordsChanged,onOpenRelated:_openRelated)),
      if(_legacyVisited)TickerMode(enabled:widget.active&&_legacyOpen,
        child:Column(children:[
          if(_viewIndex==0)Padding(padding:EdgeInsets.symmetric(horizontal:SlowlightPageInsets.horizontal(context)),
            child:Align(alignment:Alignment.centerLeft,child:FxButton(
              label:'返回周期回顾',icon:LucideIcons.chevronLeft,variant:FxButtonVariant.ghost,size:FxButtonSize.sm,
              onPressed:_returnToPeriod))),
          Expanded(child:_legacyView()),
        ]))
      else const SizedBox.shrink(),
    ]);
  }

  Widget _legacyView() {
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            SlowlightPageInsets.horizontal(context),
            SlowlightSpacing.xxxl,
            SlowlightPageInsets.horizontal(context),
            SlowlightSpacing.xl,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 980),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (_viewIndex != 0) {
                    return Row(
                      children: [
                        FxButton(
                          label: widget.periodWorkspace?'返回周期回顾':'返回回顾',
                          icon: LucideIcons.chevronLeft,
                          variant: FxButtonVariant.ghost,
                          size: FxButtonSize.sm,
                          onPressed: widget.periodWorkspace?_returnToPeriod:() {setState(() => _viewIndex = 0);
                            if(_periodIndex==0&&!_legacyLoaded){_legacyLoaded=true;unawaited(_load());}
                          },
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            _viewIndex == 1 ? '完整统计' : '时间分配',
                            style: SlowlightTypography.cardTitle(context),
                          ),
                        ),
                      ],
                    );
                  }
                  final description = _periodDescription();
                  final title = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _periodTitle(),
                        style: SlowlightTypography.pageTitle(context),
                      ),
                      if (description.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          description,
                          style: SlowlightTypography.secondary(context).copyWith(
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  );
                  final compact = constraints.maxWidth < 700;
                  final periods = FxSegmented(
                    labels: const ['今天', '本周', '近 30 天任务'],
                    selectedIndex: _periodIndex,
                    onChanged: (index) => setState(() {
                      _periodIndex = index;
                      _reviewFilter = 'all';
                      if(index==0&&!_legacyLoaded){_legacyLoaded=true;unawaited(_load());}
                    }),
                    expanded: compact,
                  );
                  if (compact) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [title, const SizedBox(height: 12), periods],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: title),
                      const SizedBox(width: 16),
                      periods,
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        Expanded(
          child: switch (_viewIndex) {
            1 => StatsScreen(
              embedded: true,
              onNavigate: widget.onStatsNavigate,
            ),
            2 => TimeDistributionScreen(
              titleProvidedByShell: !ResponsiveLayout.isDesktopOrWider(context),
              onNavigate: widget.onTimeDistributionNavigate,
            ),
            _ => _overviewBody(),
          },
        ),
      ],
    );
  }

  Widget _mobileRelatedTools() => Wrap(
        key: const ValueKey('review.mobile.related'),
        spacing: SlowlightSpacing.md,
        runSpacing: SlowlightSpacing.xs,
        children: [
          FxButton(
            label: '统计',
            variant: FxButtonVariant.link,
            size: FxButtonSize.sm,
            onPressed: () => setState(() => _viewIndex = 1),
          ),
          FxButton(
            label: '每周回顾',
            variant: FxButtonVariant.link,
            size: FxButtonSize.sm,
            onPressed: () => setState(() {
              _viewIndex = 0;
              _periodIndex = 1;
              _reviewFilter = 'all';
            }),
          ),
          FxButton(
            label: '近 30 天任务',
            variant: FxButtonVariant.link,
            size: FxButtonSize.sm,
            onPressed: () => setState(() {
              _viewIndex = 0;
              _periodIndex = 2;
              _reviewFilter = 'all';
            }),
          ),
          FxButton(
            label: '时间分配',
            variant: FxButtonVariant.link,
            size: FxButtonSize.sm,
            onPressed: () => setState(() => _viewIndex = 2),
          ),
          // Keep the existing formal rest-review route reachable.
          FxButton(
            label: '休息回顾',
            variant: FxButtonVariant.link,
            size: FxButtonSize.sm,
            onPressed: _openRestReview,
          ),
        ],
      );

  String _periodDateRange(DateTime now, int periodIndex) {
    final start = periodIndex == 1
        ? LocalTimeBoundary.weekStart(now)
        : DateTime(now.year, now.month, now.day - 29);
    final end = periodIndex == 1
        ? DateTime(start.year, start.month, start.day + 6)
        : now;
    return '${start.month}月${start.day}日—${end.month}月${end.day}日';
  }

  String _periodTitle() {
    final now = DateTime.now();
    final mobile = SlowlightPlatformDensity.usesMobileTouchTargets;
    return switch (_periodIndex) {
      1 => mobile ? _periodDateRange(now, 1) : '本周回顾',
      2 => mobile
          ? '近 30 天任务 · ${_periodDateRange(now, 2)}'
          : '近 30 天任务专题',
      _ => mobile
          ? '${now.month} 月 ${now.day} 日'
          : '${now.month} 月 ${now.day} 日 · 今天',
    };
  }

  String _periodDescription() {
    if (SlowlightPlatformDensity.usesMobileTouchTargets) {
      if (_periodIndex == 0) {
        final day = DateTime.now().weekday;
        const names = ['一', '二', '三', '四', '五', '六', '日'];
        return '星期${names[day - 1]}';
      }
      return '';
    }
    final now = DateTime.now();
    return switch (_periodIndex) {
      1 => _periodDateRange(now, 1),
      2 => _periodDateRange(now, 2),
      _ => '',
    };
  }

  Widget _overviewBody() {
    // WeeklyReviewScreen and TaskMonthTab load their own period data.
    // A slow/failed Today request must not block these independent periods.
    if (_periodIndex == 1) {
      return WeeklyReviewScreen(
        embedded: true,
        reflectionRepository: _reflectionRepository,
        responseDraftController: _weekResponseDraft,
        onOpenStats: () => setState(() => _viewIndex = 1),
        onOpenTimeDistribution: () => setState(() => _viewIndex = 2),
        onOpenThirtyDays: () => setState(() => _periodIndex = 2),
      );
    }
    if (_periodIndex == 2) {
      return TaskMonthTab(
        reflectionRepository: _reflectionRepository,
        responseDraftController: _monthResponseDraft,
        onOpenWeekly: () => setState(() => _periodIndex = 1),
      );
    }
    if (readPhase(confirmed: _hasConfirmedReview, loading: _loading,
        failed: _error != null || _refreshError != null) == ReadPhase.initialLoading) {
      return const FxSkeletonPage(kind: FxSkeletonPageKind.review);
    }
    if (_error != null) return _errorView();
    return _todayBody();
  }

  Widget _todayBody() {
    final facts = Map<String, dynamic>.from(
      _review['facts'] as Map? ?? const {},
    );
    final patterns = Map<String, dynamic>.from(
      _review['patterns'] as Map? ?? const {},
    );
    final today = DateTime.now();
    final hasReflections = _visibleReflections.any(
      (entry) =>
          entry.entryType == 'reflection' && (_sameDay(entry.createdAt, today)||_questionResponses.values.any((r)=>r.id==entry.id)),
    );
    final questions = (_review['questions'] as List? ?? const [])
        .whereType<Map>()
        .map((q) => Map<String, dynamic>.from(q))
        .where((q) {
          final id = q['id']?.toString() ?? '';
          return !_answered.contains(_questionKey(q)) && !_questionResponses.containsKey(id);
        })
        .take(1)
        .toList(growable: false);

    return FxRefresh(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: SlowlightPageInsets.scroll(
          context,
          top: SlowlightSpacing.xs,
          bottom: 32,
        ),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 980),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_refreshError != null) ...[
                    FxCard(
                      expanded: true,
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '今日数据刷新未确认，以下仍为上次成功读取的记录。',
                              style: SlowlightTypography.caption(context),
                            ),
                          ),
                          FxButton(
                            label: '重新加载',
                            variant: FxButtonVariant.outline,
                            size: FxButtonSize.sm,
                            onPressed: _load,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: SlowlightSpacing.md),
                  ],
                  if (_partialUnavailable.isNotEmpty) ...[
                    FxCard(
                      expanded: true,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '部分记录暂时无法加载：${_partialUnavailable.join('、')}',
                            style: SlowlightTypography.secondary(context),
                          ),
                          const SizedBox(height: 8),
                          FxButton(
                            label: '重新加载',
                            variant: FxButtonVariant.outline,
                            size: FxButtonSize.sm,
                            onPressed: _load,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  _snapshotCard(facts),
                  SizedBox(height: SlowlightPlatformDensity.usesMobileTouchTargets
                      ? SlowlightSpacing.xl : 16),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final timeline = _factsCard(facts);
                      final reflection = Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_hasChanges(patterns)) ...[
                            _patternsCard(patterns),
                            const SizedBox(height: 16),
                          ],
                          if (questions.isNotEmpty ||
                              SlowlightPlatformDensity.usesMobileTouchTargets) ...[
                            _questionsCard(questions),
                            const SizedBox(height: SlowlightSpacing.xxxl),
                          ],
                          if (hasReflections) ...[
                            _reflectionsCard(),
                            const SizedBox(height: SlowlightSpacing.xxxl),
                          ],
                          // Free notes are independent of suggested questions.
                          _freeNoteCard(),
                          const SizedBox(height: SlowlightSpacing.md),
                          if (SlowlightPlatformDensity.usesMobileTouchTargets)
                            _mobileRelatedTools()
                          else
                            Align(
                              alignment: Alignment.centerLeft,
                              child: FxButton(
                                label: '查看休息回顾 →',
                                variant: FxButtonVariant.link,
                                size: FxButtonSize.sm,
                                onPressed: _openRestReview,
                              ),
                            ),
                        ],
                      );
                      if (constraints.maxWidth < 760) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            timeline,
                            SizedBox(height: SlowlightPlatformDensity.usesMobileTouchTargets
                                ? SlowlightSpacing.xl : 16),
                            reflection,
                          ],
                        );
                      }
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 12, child: timeline),
                          const SizedBox(width: 16),
                          Expanded(flex: 10, child: reflection),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _snapshotCard(Map<String, dynamic> facts) {
    final tasks = (facts['task_completed'] as num?)?.toInt() ?? 0;
    final habits = (facts['habit_checked'] as num?)?.toInt() ?? 0;
    final focus = (facts['focus_minutes'] as num?)?.toInt() ?? 0;
    final mobile = SlowlightPlatformDensity.usesMobileTouchTargets;
    final card = FxCard(
      padding: EdgeInsets.all(mobile ? SlowlightSpacing.md : 16),
      expanded: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!mobile) ...[
            const FxSectionHeader(title: '今日概况'),
            const SizedBox(height: SlowlightSpacing.md),
          ],
          FxResponsiveFormGrid(
            minColumnWidth: 96,
            maxColumns: 3,
            horizontalGap: mobile ? 0 : SlowlightSpacing.md,
            verticalGap: mobile ? 0 : SlowlightSpacing.md,
            children: [
              _reviewMetric('$tasks', '完成任务', 'task_completed', mobile),
              _reviewMetric('$habits',
                  mobile ? '习惯记录' : '习惯打卡', 'habit_checked', mobile),
              _reviewMetric('$focus', '专注分钟', 'session_ended', mobile),
            ],
          ),
          if (!mobile) ...[
            const SizedBox(height: SlowlightSpacing.md),
            Wrap(
              spacing: SlowlightSpacing.md,
              runSpacing: SlowlightSpacing.xs,
              children: [
                FxButton(
                  label: '查看完整统计 →',
                  variant: FxButtonVariant.link,
                  size: FxButtonSize.sm,
                  onPressed: () => setState(() => _viewIndex = 1),
                ),
                FxButton(
                  label: '查看时间分配 →',
                  variant: FxButtonVariant.link,
                  size: FxButtonSize.sm,
                  onPressed: () => setState(() => _viewIndex = 2),
                ),
              ],
            ),
          ],
        ],
      ),
    );
    if (!mobile) return card;
    // Section title lives outside the single facts panel in the master prototype.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const FxSectionHeader(title: '今日概况'),
        const SizedBox(height: SlowlightSpacing.md),
        card,
      ],
    );
  }


  Widget _reviewMetric(String value, String label, String kind, bool mobile) {
    final cell = FxStatCell(
      value: value,
      label: label,
      backgroundColor: mobile ? Colors.transparent : null,
      padding: mobile
          ? const EdgeInsets.symmetric(
              horizontal: SlowlightSpacing.md,
              vertical: SlowlightSpacing.xs,
            )
          : null,
    );
    if (!mobile) return cell;
    final selected = _reviewFilter == kind;
    return Semantics(
      button: true,
      selected: selected,
      label: '$label $value，${selected ? '清除筛选' : '筛选对应轨迹'}',
      child: FxInkWell(
        key: ValueKey('review.metric.$kind'),
        borderRadius: BorderRadius.circular(SlowlightRadius.md),
        onTap: () => setState(() {
          _reviewFilter = selected ? 'all' : kind;
        }),
        child: Container(
          decoration: BoxDecoration(
            color: selected
                ? Theme.of(context).colorScheme.primary.withValues(alpha: .08)
                : null,
            borderRadius: BorderRadius.circular(SlowlightRadius.md),
          ),
          child: cell,
        ),
      ),
    );
  }

  bool _hasChanges(Map<String, dynamic> patterns) =>
      ((patterns['focus_delta'] as num?)?.toInt() ?? 0) != 0 ||
      ((patterns['habit_delta'] as num?)?.toInt() ?? 0) != 0 ||
      ((patterns['task_delta'] as num?)?.toInt() ?? 0) != 0;

  Widget _freeNoteCard() {
    final mobile = SlowlightPlatformDensity.usesMobileTouchTargets;
    final card = FxCard(
      padding: EdgeInsets.all(mobile ? SlowlightSpacing.xl : 16),
      expanded: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!mobile) ...[
            const FxSectionHeader(title: '留给今天的一句话'),
            const SizedBox(height: SlowlightSpacing.md),
          ],
          Text(
            '今天最值得记住的一件事是什么？',
            style: SlowlightTypography.secondary(context).copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: SlowlightSpacing.xl),
          FxInput(
            controller: _noteController,
            placeholder: '写下一点想法…',
            maxLines: 3,
            style: SlowlightTypography.body(context),
          ),
          const SizedBox(height: SlowlightSpacing.md),
          Align(
            alignment: Alignment.centerRight,
            child: FxButton(
              label: _savingNote ? '保存中…' : '保存记录',
              size: FxButtonSize.sm,
              onPressed: _savingNote || _noteResultUnknown ? null : _saveNote,
            ),
          ),
          if (_noteResultUnknown)
            _uncertainSaveNotice(
              '记录的保存结果尚未确认，请先在「我的理解」中核对。',
              () => setState(() => _noteResultUnknown = false),
            ),
        ],
      ),
    );
    if (!mobile) return card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const FxSectionHeader(title: '留给今天的一句话'),
        const SizedBox(height: SlowlightSpacing.md),
        card,
      ],
    );
  }

  Widget _uncertainSaveNotice(String message, VoidCallback onChecked) =>
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              message,
              style: SlowlightTypography.caption(context).copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
            const SizedBox(height: 6),
            FxButton(
              label: '已核对，允许重新保存',
              size: FxButtonSize.sm,
              variant: FxButtonVariant.outline,
              onPressed: onChecked,
            ),
          ],
        ),
      );

  Future<void> _saveNote() async {
    if (_savingNote || _noteResultUnknown) return;
    final content = _noteController.text.trim();
    if (content.isEmpty) return;
    setState(() => _savingNote = true);
    try {
      final saved = await _reflectionRepository.create(
        content: content,
        context: const {'source': 'review', 'question_type': 'free_note'},
      );
      if (!mounted) return;
      setState(() {
        _reflections = [saved, ..._reflections].take(30).toList();
        _noteController.clear();
        _noteResultUnknown = false;
      });
      FxNotice.showContent(
          context, Text(saved.id < 0 ? '记录已保存在本机，等待云端同步' : '记录已保存'));
    } catch (_) {
      if (!mounted) return;
      setState(() => _noteResultUnknown = true);
      FxNotice.showContent(
        context,
        const Text('保存结果未确认，草稿已保留，请核对后再重试'),
        variant: FxNoticeVariant.warning,
      );
    } finally {
      if (mounted) setState(() => _savingNote = false);
    }
  }


  Widget _nativeFactsCard() {
    final source = _nativeToday ?? const <TodayTimelineItem>[];
    final visible = _reviewFilter == 'all'
        ? source
        : source.where((event) => event.kind == _reviewFilter).toList();
    final card = FxCard(
      padding: const EdgeInsets.all(SlowlightSpacing.xl),
      expanded: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (visible.isEmpty)
            Text(
              _reviewFilter != 'all'
                  ? '当前类型暂无已载入记录'
                  : '今天尚未载入可追溯的明细',
              style: SlowlightTypography.secondary(context),
            )
          else
            ...List.generate(visible.length, (index) {
              final event = visible[index];
              return ReviewTimelineItem(
                key: ValueKey('review.native.${event.kind}:${event.id}:${event.occurredAt.microsecondsSinceEpoch}'),
                kind: event.kind,
                compact: true,
                color: TimelineTypeLabel.baseColorFor(event.kind),
                time: event.timeLabel,
                title: event.kind == 'observation'
                    ? '记录观察' : event.description,
                note: event.kind == 'observation' ? event.title : null,
                last: index == visible.length - 1 && !_nativeHasMore,
              );
            }),
          if (_nativeHasMore) ...[
            const SizedBox(height: SlowlightSpacing.md),
            FxButton(
              label: _nativeLoadingMore ? '正在读取更多记录…' : '加载更多记录',
              variant: FxButtonVariant.link,
              size: FxButtonSize.sm,
              onPressed: _nativeLoadingMore ? null : _loadMoreNativeToday,
            ),
          ],
          if (_nativePageFailed) ...[
            const SizedBox(height: SlowlightSpacing.md),
            Text('后续轨迹尚未读取成功，已载入记录仍可查看。',
                style: SlowlightTypography.caption(context)),
            FxButton(
              label: '重试读取',
              variant: FxButtonVariant.outline,
              size: FxButtonSize.sm,
              onPressed: _nativeHasMore ? _loadMoreNativeToday : _load,
            ),
          ],
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: FxSectionHeader(
                title: '发生过的事',
                trailing: '${visible.length} 条已载入',
              ),
            ),
            if (_reviewFilter != 'all')
              FxButton(
                label: '清除筛选',
                variant: FxButtonVariant.ghost,
                size: FxButtonSize.sm,
                onPressed: () => setState(() => _reviewFilter = 'all'),
              ),
          ],
        ),
        const SizedBox(height: SlowlightSpacing.md),
        card,
      ],
    );
  }

  Widget _factsCard(Map<String, dynamic> facts) {
    if (SlowlightPlatformDensity.usesMobileTouchTargets &&
        widget.focusObservation == null && _nativeToday != null) {
      return _nativeFactsCard();
    }
    final items = <ReviewTimelineItem>[];
    final tasks = (facts['today_completed_tasks'] as List? ?? const [])
        .whereType<Map>()
        .toList(growable: false);

    for (final raw in tasks) {
      final task = Map<String, dynamic>.from(raw);
      final completedAt = DateTime.tryParse(
        task['completed_at']?.toString() ?? '',
      )?.toLocal();
      items.add(
        ReviewTimelineItem(
          key: ValueKey('review.task.${task['id'] ?? task['title'] ?? ''}'),
          kind: 'task_completed',
          color: AppTheme.chartGreen,
          time: completedAt == null ? '今天' : _clockTime(completedAt),
          title: '完成「${task['title'] ?? ''}」',
          note: (task['list_name']?.toString() ?? '').isEmpty
              ? null
              : task['list_name'].toString(),
        ),
      );
    }

    if (_todayHabitFacts.isNotEmpty) {
      for (final fact in _todayHabitFacts) {
        final log = fact.log;
        items.add(
          ReviewTimelineItem(
            key: ValueKey('review.habit.${fact.habit.id}.${log.id}'),
            kind: 'habit_checked',
            color: SlowlightPlatformDensity.usesMobileTouchTargets
                ? AppTheme.chartYellow
                : ColorUtils.safeParse(fact.habit.color),
            // Backfilled habits have an occurrence instant distinct from
            // their record creation time. Do not invent a logging timestamp.
            time: _clockTime(_habitFactOccurredAt(log)),
            title: '${fact.habit.icon} 打卡「${fact.habit.name}」',
            note: _habitFactNote(log),
          ),
        );
      }
    } else {
      final habitChecked = (facts['habit_checked'] as num?)?.toInt() ?? 0;
      if (habitChecked > 0) {
        items.add(
          ReviewTimelineItem(
            kind: 'habit_checked',
            color: AppTheme.chartYellow,
            time: '今天',
            title: '习惯打卡 $habitChecked 次',
          ),
        );
      }
    }

    final focusMinutes = (facts['focus_minutes'] as num?)?.toInt() ?? 0;
    final focusCount = (facts['focus_count'] as num?)?.toInt() ?? 0;
    if (focusMinutes > 0 || focusCount > 0) {
      final distribution = (facts['tag_distribution'] as List? ?? const [])
          .whereType<Map>()
          .toList(growable: false);
      final note = distribution.isEmpty
          ? '当前数据源只提供今日专注汇总'
          : '主要投入：${distribution.first['name'] ?? ''}';
      items.add(
        ReviewTimelineItem(
          kind: 'session_ended',
          color: AppTheme.info,
          time: '今天',
          title: '专注 $focusMinutes 分钟 · $focusCount 次',
          note: note,
        ),
      );
    }

    final today = DateTime.now();
    for (final entry in _reflections
        .where((entry) =>
            entry.entryType == 'observation' &&
            _sameDay(entry.createdAt, today) &&
            entry.id != widget.focusObservation?.id)
        .take(5)) {
      items.add(
        ReviewTimelineItem(
          key: ValueKey('review.observation.${entry.id}'),
          kind: 'observation',
          color: AppTheme.chartPurple,
          time: _clockTime(entry.createdAt),
          title: '记录观察',
          note: entry.content,
        ),
      );
    }

    // 仅已知精确时间的记录参与时间排序；无时间的汇总置于末尾。
    // A search result is independently verified. Do not count an older
    // observation as today's fact or erase its original date.
    final focused = widget.focusObservation;
    final todayItemCount = items.length +
        (focused != null && _sameDay(focused.createdAt, today) ? 1 : 0);
    items.sort(compareReviewTimelineItems);
    if (focused != null) {
      items.insert(
        0,
        ReviewTimelineItem(
          key: _focusedObservationKey,
          kind: 'observation',
          color: AppTheme.chartPurple,
          time: '${focused.createdAt.year}-${_two(focused.createdAt.month)}-${_two(focused.createdAt.day)} ${_clockTime(focused.createdAt)}',
          title: '定位观察 · 原始记录',
          note: focused.content,
        ),
      );
      if (_lastQueuedFocusRequest != widget.focusRequestId) {
        _lastQueuedFocusRequest = widget.focusRequestId;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final targetContext = _focusedObservationKey.currentContext;
          if (targetContext == null) return;
          final reducedMotion =
              MediaQuery.maybeOf(context)?.disableAnimations ?? false;
          Scrollable.ensureVisible(
            targetContext,
            alignment: 0.2,
            duration: reducedMotion
                ? Duration.zero
                : const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          );
        });
      }
    }
    final mobile = SlowlightPlatformDensity.usesMobileTouchTargets;
    final visibleItems = mobile && _reviewFilter != 'all'
        ? items.where((item) => item.kind == _reviewFilter).toList()
        : items;
    final card = FxCard(
      padding: EdgeInsets.all(mobile ? SlowlightSpacing.xl : 16),
      expanded: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!mobile) ...[
            const FxSectionHeader(title: '行为轨迹'),
            const SizedBox(height: SlowlightSpacing.xl),
          ],
          if (visibleItems.isEmpty)
            mobile
                ? Text(
                    _reviewFilter != 'all'
                        ? '当前类型暂无已载入记录'
                        : _partialUnavailable.isEmpty
                            ? '今天还没有留下记录'
                            : '部分记录尚未读取成功，请稍后核对。',
                    style: SlowlightTypography.secondary(context),
                  )
                : FxEmptyState(
                    icon: LucideIcons.footprints,
                    title: _partialUnavailable.isEmpty
                        ? '今天还没有留下行为记录'
                        : '行为轨迹暂不完整',
                    subtitle: _partialUnavailable.isEmpty
                        ? ''
                        : '部分记录读取失败，请重新加载后核对。',
                    padding: const EdgeInsets.symmetric(vertical: 24),
                  )
          else
            ...List.generate(
              visibleItems.length,
              (index) => ReviewTimelineItem(
                key: visibleItems[index].key,
                kind: visibleItems[index].kind,
                compact: mobile,
                color: visibleItems[index].color,
                time: visibleItems[index].time,
                title: visibleItems[index].title,
                note: visibleItems[index].note,
                last: index == visibleItems.length - 1,
              ),
            ),
        ],
      ),
    );
    if (!mobile) return card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: FxSectionHeader(
                title: '发生过的事',
                trailing: _partialUnavailable.isNotEmpty
                    ? '待核对'
                    : _reviewFilter == 'all'
                        ? '$todayItemCount 项'
                        : '${visibleItems.length} 条已载入',
              ),
            ),
            if (_reviewFilter != 'all')
              FxButton(
                label: '清除筛选',
                variant: FxButtonVariant.ghost,
                size: FxButtonSize.sm,
                onPressed: () => setState(() => _reviewFilter = 'all'),
              ),
          ],
        ),
        const SizedBox(height: SlowlightSpacing.md),
        if (_nativePageFailed) ...[
          Text(
            '完整轨迹暂不可用，以下仅为已载入记录。',
            style: SlowlightTypography.caption(context),
          ),
          const SizedBox(height: SlowlightSpacing.xs),
        ],
        card,
      ],
    );
  }

  String? _habitFactNote(HabitLog log) {
    final parts = <String>[];
    if (log.durationMin > 0) parts.add('${log.durationMin} 分钟');
    final period = _periodLabel(log.period);
    if (period.isNotEmpty) parts.add(period);
    if (log.note.trim().isNotEmpty) parts.add('“${log.note.trim()}”');
    return parts.isEmpty ? null : parts.join(' · ');
  }

  String _periodLabel(String value) => switch (value) {
        'morning' => '早晨',
        'afternoon' => '下午',
        'evening' => '傍晚',
        'night' => '晚间',
        _ => '',
      };

  Widget _questionsCard(List<Map<String, dynamic>> questions) {
    final theme = Theme.of(context);
    if (SlowlightPlatformDensity.usesMobileTouchTargets && questions.isEmpty) {
      // An empty prompt list is a real quiet state, not a reason to remove
      // the whole section or invent a suggested question.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const FxSectionHeader(title: '值得想一想'),
          const SizedBox(height: SlowlightSpacing.md),
          Text(
            '当前没有待回应的问题。',
            key: const ValueKey('review.mobile.questions.quiet'),
            style: SlowlightTypography.secondary(context).copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }
    return FxCard(
      padding: const EdgeInsets.all(16),
      expanded: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const FxSectionHeader(title: '值得想一想'),
          const SizedBox(height: 10),
          if (questions.isEmpty)
            Text(
              '今天暂时没有需要回应的问题。',
              style: SlowlightTypography.secondary(
                context,
              ).copyWith(color: theme.colorScheme.onSurfaceVariant),
            )
          else
            ...List.generate(questions.length, (index) {
              final question = questions[index];
              final key = _questionKey(question);
              final expanded = index == 0 || _expanded.contains(key);
              return Padding(
                padding: EdgeInsets.only(
                  bottom: index == questions.length - 1 ? 0 : 10,
                ),
                child: FxInkWell(
                  borderRadius: BorderRadius.circular(SlowlightRadius.md),
                  onTap: index == 0
                      ? null
                      : () => setState(() {
                            if (expanded) {
                              _expanded.remove(key);
                            } else {
                              _expanded.add(key);
                            }
                          }),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surface,
                      border: Border.all(
                        color: theme.colorScheme.outlineVariant,
                      ),
                      borderRadius: BorderRadius.circular(SlowlightRadius.md),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                question['content']?.toString() ?? '',
                                style: SlowlightTypography.body(context)
                                    .copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                            if (index != 0)
                              RotatedBox(
                                quarterTurns: expanded ? 2 : 0,
                                child: Icon(
                                  LucideIcons.chevronDown,
                                  size: SlowlightIconSize.md,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                        if (!_reflectionsChecked) ...[
                          const SizedBox(height: SlowlightSpacing.xs),
                          Text(
                            _reflectionUnavailable.isEmpty
                                ? '正在核对已保存的回应…'
                                : '回应记录未核对成功，请重新加载后提交。',
                            style: SlowlightTypography.caption(context).copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        if (!expanded) ...[
                          const SizedBox(height: 6),
                          Text(
                            '尚未回应',
                            style: SlowlightTypography.caption(
                              context,
                            ).copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ] else ...[
                          const SizedBox(height: 8),
                          // FxInput 自带表面、焦点边框，不叠加第二层容器边框。
                          FxInput(
                            controller: _controllerFor(question),
                            placeholder: '直接在这里写下你的回应…',
                            maxLines: 4,
                            style: SlowlightTypography.body(context),
                          ),
                          const SizedBox(height: 6),
                          Align(
                            alignment: Alignment.centerRight,
                            child: FxButton(
                              label: _savingAnswers.contains(key)
                                  ? '保存中…'
                                  : '保存回应',
                              size: FxButtonSize.sm,
                              onPressed: !_reflectionsChecked ||
                                      _refreshError != null ||
                                      _savingAnswers.contains(key) ||
                                      _unknownAnswers.contains(key)
                                  ? null
                                  : () => _saveAnswer(question),
                            ),
                          ),
                          if (_unknownAnswers.contains(key))
                            _uncertainSaveNotice(
                              '回应保存结果未确认，输入内容仍保留。请先在「我的理解」中核对。',
                              () async {
                                await _loadQuestionResponses(_loadVersion,_review);
                                if(mounted&&_reflectionsChecked)setState(()=>_unknownAnswers.remove(key));
                              },
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _patternsCard(Map<String, dynamic> patterns) {
    final facts = <String>[];
    final focusDelta = (patterns['focus_delta'] as num?)?.toInt() ?? 0;
    final habitDelta = (patterns['habit_delta'] as num?)?.toInt() ?? 0;
    final taskDelta = (patterns['task_delta'] as num?)?.toInt() ?? 0;

    if (focusDelta != 0) {
      facts.add('· 专注时长较昨天 ${_signed(focusDelta)} 分钟');
    }
    if (habitDelta != 0) {
      facts.add('· 习惯打卡较昨天 ${_signed(habitDelta)} 次');
    }
    if (taskDelta != 0) {
      facts.add('· 完成任务较昨天 ${_signed(taskDelta)} 个');
    }
    if (facts.isEmpty) {
      facts.add('· 今天与昨天的主要行为数量暂时没有明显变化');
    }

    return FxCard(
      padding: const EdgeInsets.all(16),
      expanded: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const FxSectionHeader(title: '变化', trailing: '与昨天相比'),
          const SizedBox(height: 8),
          ...facts.map(
            (text) => Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Text(
                text,
                style: SlowlightTypography.secondary(context).copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _reflectionsCard() {
    final today = DateTime.now();
    final entries = _visibleReflections
        .where((entry) =>
            entry.entryType == 'reflection' && (_sameDay(entry.createdAt, today)||_questionResponses.values.any((r)=>r.id==entry.id)))
        .take(5)
        .toList(growable: false);
    return FxCard(
      padding: const EdgeInsets.all(16),
      expanded: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const FxSectionHeader(title: '我的理解'),
          const SizedBox(height: 10),
          if (entries.isEmpty)
            Text(
              '今天还没有留下回应。',
              style: SlowlightTypography.secondary(context).copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            )
          else
            ...entries.map((entry) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (entry.context['question_prompt']
                              ?.toString()
                              .trim()
                              .isNotEmpty ==
                          true) ...[
                        Text(
                          '回应：${entry.context['question_prompt']}',
                          style: SlowlightTypography.caption(context).copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 4),
                      ],
                      Text(
                        entry.content,
                        style: SlowlightTypography.body(context),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${_clockTime(entry.createdAt)}${entry.id < 0 ? ' · 待同步' : ''}',
                        style: SlowlightTypography.caption(context).copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                )),
        ],
      ),
    );
  }

  Future<void> _saveAnswer(Map<String, dynamic> question) async {
    final key = _questionKey(question);
    if (!_reflectionsChecked ||
        _refreshError != null ||
        _savingAnswers.contains(key) ||
        _unknownAnswers.contains(key) ||
        _answered.contains(key)) return;
    final controller = _controllerFor(question);
    final content = controller.text.trim();
    if (content.isEmpty) return;
    final id = question['id']?.toString() ?? '';
    setState(() => _savingAnswers.add(key));
    try {
      final saved = await _reflectionRepository.create(
        content: content,
        questionId: id.isEmpty ? null : id,
        context: {
          'source': 'review',
          'question_type': question['type'] ?? '',
          'question_prompt': question['content']?.toString() ?? '',
          if(question['day']!=null)'question_day':question['day'],
        },
      );
      if (!mounted) return;
      setState(() {
        _reflections = [saved, ..._reflections].take(30).toList();
        _answered.add(key);
        _questionResponses[key]=saved;
        _expanded.remove(key);
        _unknownAnswers.remove(key);
        controller.clear();
      });
      widget.onRecordsChanged?.call();
      FxNotice.showContent(
          context, Text(saved.id < 0 ? '回应已保存在本机，等待云端同步' : '回应已保存'));
    } catch (_) {
      if (!mounted) return;
      setState(() => _unknownAnswers.add(key));
      FxNotice.showContent(
        context,
        const Text('回应保存结果未确认，草稿已保留，核对后可重试'),
        variant: FxNoticeVariant.warning,
      );
    } finally {
      if (mounted) setState(() => _savingAnswers.remove(key));
    }
  }

  String _signed(int value) => value > 0 ? '+$value' : '$value';
  String _two(int value) => value.toString().padLeft(2, '0');
  String _clockTime(DateTime value) =>
      '${_two(value.hour)}:${_two(value.minute)}';

  bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  Widget _errorView() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('回顾数据加载失败', style: SlowlightTypography.cardTitle(context)),
          const SizedBox(height: 12),
          FxButton(
            label: '重试',
            variant: FxButtonVariant.secondary,
            onPressed: _load,
          ),
        ],
      ),
    );
  }
}

class _TodayHabitFact {
  final Habit habit;
  final HabitLog log;

  const _TodayHabitFact({required this.habit, required this.log});
}
