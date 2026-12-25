import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/actual_rest.dart';
import '../../models/record_draft.dart';
import '../../models/reflection_entry.dart';
import '../../models/review_overview.dart';
import '../../models/review_timeline.dart';
import '../../models/review_trend.dart';
import '../../models/review_window.dart';
import '../../models/tag.dart';
import '../../repositories/record_repository.dart';
import '../../repositories/reflection_repository.dart';
import '../../services/api/review_api.dart';
import '../../services/data_mode_manager.dart';
import '../../ui/fx.dart';
import '../../utils/local_time_boundary.dart';
import '../record_dialogs.dart';
import '../timeline_type_label.dart';
import 'review_timeline_item.dart';
import 'review_letter_panel.dart';
import 'ai_review_card.dart';

/// Six-period fact workspace. A selection never consumes a response from
/// another period/filter/account. Drafts remain scoped to stable civil periods.
class ReviewPeriodWorkspace extends StatefulWidget {
  const ReviewPeriodWorkspace({
    super.key,required this.onOpenRelated, this.onRecordsChanged,
    this.refreshTick=0,this.active=true,
    this.resolveWindow=ReviewApi.resolveWindow,
    this.loadOverview=ReviewApi.getOverview,
    this.openTimeline=ReviewApi.openTimeline,
    this.loadPage=ReviewApi.getTimelinePage,
    this.loadTags=ReviewApi.getWindowTags,
    this.loadResponse,this.saveResponse,
    this.loadTrend=ReviewApi.getTrend,
    this.loadTodayQuestions=ReviewApi.getTodayReview,
    this.loadQuestionResponse,this.saveQuestionResponse,this.updateResponse,
  });

  final ValueChanged<String> onOpenRelated;
  final VoidCallback? onRecordsChanged;
  final int refreshTick;
  final bool active;
  final Future<ReviewWindow> Function(ReviewPeriod,{DateTime? now,String? customStart,String? customEnd}) resolveWindow;
  final Future<ReviewOverview> Function(ReviewWindow) loadOverview;
  final Future<ReviewTimelineSelection> Function(ReviewWindow,{String? kind,int? tagId}) openTimeline;
  final Future<ReviewTimelinePage> Function(ReviewTimelineSelection,{int limit,ReviewTimelineCursor? before}) loadPage;
  final Future<List<Tag>> Function(ReviewWindow) loadTags;
  final Future<ReviewTrend> Function(ReviewWindow) loadTrend;
  final Future<ReflectionEntry?> Function(ReviewWindow)? loadResponse;
  final Future<ReflectionEntry> Function(ReviewWindow,String)? saveResponse;
  final Future<Map<String,dynamic>> Function() loadTodayQuestions;
  final Future<ReflectionEntry?> Function(String,{String? expectedDay})? loadQuestionResponse;
  final Future<ReflectionEntry> Function(String,String,String,String)? saveQuestionResponse;
  final Future<ReflectionEntry> Function(ReviewWindow,ReflectionEntry,String,{String? questionId})? updateResponse;

  @override
  State<ReviewPeriodWorkspace> createState()=>_ReviewPeriodWorkspaceState();
}

class _PeriodResponseState {
  final draft=TextEditingController();
  final focus=FocusNode();
  void dispose(){draft.dispose();focus.dispose();}
  ReflectionEntry? saved,editBase;
  bool loading=false,checked=false,saving=false,unknown=false;
  int revision=0;
}

class _ReviewPeriodWorkspaceState extends State<ReviewPeriodWorkspace> {
  static const _labels=['今天','本周','本月','季度','年度','自定义'];
  static const _metrics=[
    ('task_completed','完成任务'),('habit_checked','习惯记录'),
    ('session_ended','专注时长'),('rest','休息时长'),
    ('output','成果'),('observation','观察记录'),
  ];
  ReviewPeriod _period=ReviewPeriod.today;
  String? _customStart,_customEnd,_draftStart,_draftEnd,_kind;
  int? _tagId;
  ReviewWindow? _window;
  ReviewOverview? _overview;
  Map<String,ReviewMeasure> _staleMeasures=const {};
  ReviewOverview? _comparisonCurrent,_comparisonPrevious;
  bool _comparisonLoading=false,_comparisonFailed=false;
  ReviewTrend? _trend;
  bool _trendLoading=false,_trendFailed=false;
  ReviewTimelineSelection? _selection;
  ReviewTimelineCursor? _next;
  List<ReviewFact> _rows=const [];
  List<Tag> _tags=const [];
  int _epoch=0,_timelineEpoch=0;
  bool _resolving=true,_overviewLoading=true,_timelineLoading=true,_tagLoading=true;
  bool _overviewFailed=false,_timelineFailed=false,_tagsFailed=false,_partial=false;
  bool _pageLoading=false,_pageFailed=false,_dirty=false,_picking=false,_detailBusy=false;
  bool _resolvedPage=false;
  bool _desktopFactsMode=false;
  bool _letterPeriodInitialized=false;

  void _syncLetterPeriod(bool isMonthly) {
    final target = isMonthly ? ReviewPeriod.month : ReviewPeriod.week;
    if (_period == target) return;
    setState(() => _period = target);
    unawaited(_reload(reset: true));
  }
  String? _tagMessage;
  final _scroll=ScrollController();
  final _filtersKey=GlobalKey();
  final _responseRepository=ReflectionRepository();
  final _responses=<(int,int?,String?,String),_PeriodResponseState>{};
  final _questionStates=<(int,int?,String?,String,String),_PeriodResponseState>{};
  List<Map<String,dynamic>> _questions=const [];
  bool _questionsLoading=false,_questionsFailed=false;
  (int,int?,String?,String,String) _questionKey(ReviewWindow w,String id)=>
      (DataModeManager().generation,w.accountId,w.accountTimezone,w.firstDay,id);
  _PeriodResponseState _questionState(ReviewWindow w,String id)=>
      _questionStates.putIfAbsent(_questionKey(w,id),_PeriodResponseState.new);

  (int,int?,String?,String) _responseKey(ReviewWindow w)=>(DataModeManager().generation,w.accountId,w.accountTimezone,w.responseQuestionId);
  _PeriodResponseState _responseFor(ReviewWindow w)=>
      _responses.putIfAbsent(_responseKey(w),_PeriodResponseState.new);

  bool _current(int version)=>mounted&&version==_epoch;
  bool _currentPage(int version,int pageVersion)=>_current(version)&&pageVersion==_timelineEpoch;

  @override
  void initState(){
    super.initState();
    DataModeManager().addListener(_modeChanged);
    if(widget.active)unawaited(_reload(reset:true));
    else _dirty=true;
  }

  @override
  void didUpdateWidget(covariant ReviewPeriodWorkspace oldWidget){
    super.didUpdateWidget(oldWidget);
    if(widget.refreshTick!=oldWidget.refreshTick)_dirty=true;
    if(widget.active&&_dirty)unawaited(_reload());
  }

  void _modeChanged(){
    if(!mounted)return;
    // Clear old data immediately, even while the review destination is hidden.
    _epoch++;
    _timelineEpoch++;
    setState((){
      _window=null;_overview=null;_staleMeasures=const {};_selection=null;_next=null;_rows=const [];
      _comparisonCurrent=null;_comparisonPrevious=null;_comparisonLoading=false;_comparisonFailed=false;
      _trend=null;_trendLoading=false;_trendFailed=false;
      _tags=const [];_kind=null;_tagId=null;_resolvedPage=false;_dirty=true;
      _resolving=true;_overviewLoading=true;_timelineLoading=true;_tagLoading=true;
      _questions=const [];_questionsLoading=false;_questionsFailed=false;
    });
    if(widget.active)unawaited(_reload(reset:true));
  }

  @override
  void dispose(){
    _epoch++;_timelineEpoch++;
    DataModeManager().removeListener(_modeChanged);
    _scroll.dispose();
    for(final response in [..._responses.values,..._questionStates.values]){response.dispose();}
    super.dispose();
  }

  bool _sameWindow(ReviewWindow a,ReviewWindow b)=>
      a.period==b.period&&a.accountId==b.accountId&&a.accountTimezone==b.accountTimezone&&
      a.firstDay==b.firstDay&&a.untilDay==b.untilDay&&
      a.utcRange.startUtc==b.utcRange.startUtc&&a.utcRange.endUtc==b.utcRange.endUtc;

  Future<void> _reload({bool reset=false}) async {
    if(!mounted)return;
    final version=++_epoch;
    _timelineEpoch++;
    _dirty=false;
    setState((){
      _resolving=true;_overviewLoading=true;_timelineLoading=true;_tagLoading=true;
      _overviewFailed=false;_timelineFailed=false;_tagsFailed=false;_pageFailed=false;_tagMessage=null;
      _selection=null;_next=null;_pageLoading=false;
      _questionsLoading=_period==ReviewPeriod.today;_questionsFailed=false;
      if(reset)_questions=const [];
      _comparisonCurrent=null;_comparisonPrevious=null;_comparisonLoading=false;_comparisonFailed=false;
      _trendLoading=false;_trendFailed=false;
      if(reset){
        _trend=null;
        _window=null;_overview=null;_staleMeasures=const {};_rows=const [];_resolvedPage=false;_partial=false;
        _kind=null;_tagId=null;_tags=const [];
      }
    });
    final ReviewWindow window;
    try{
      window=await widget.resolveWindow(_period,customStart:_customStart,customEnd:_customEnd);
    }catch(_){
      if(_current(version))setState((){
        _resolving=false;_overviewLoading=false;_timelineLoading=false;_tagLoading=false;
        _overviewFailed=true;_timelineFailed=true;_tagsFailed=true;
        // Failed identity/window resolution is not permission to show a
        // potentially different account's prior facts.
        _window=null;_overview=null;_staleMeasures=const {};_rows=const [];_tags=const [];_tagId=null;_resolvedPage=false;
        _trend=null;_trendLoading=false;
        _questions=const [];_questionsLoading=false;_questionsFailed=true;
      });
      return;
    }
    if(!_current(version))return;
    setState((){
      if(_window==null||!_sameWindow(_window!,window)||_window!.trendReadWindow?.untilDay!=window.trendReadWindow?.untilDay){
        _trend=null;_questions=const [];
        _overview=null;_staleMeasures=const {};_rows=const [];_partial=false;_resolvedPage=false;_tags=const [];_tagId=null;
      }
      _window=window;_resolving=false;
      _comparisonLoading=window.comparison!=null;
      _trendLoading=window.period!=ReviewPeriod.today;
    });
    // Independent sources: a failed tag read or timeline never blocks the
    // confirmed overview. On refresh the previous same-window data stays.
    await Future.wait<void>([
      _readOverview(version,window),
      _readFirstPage(version,window),
      _readTags(version,window),
      _readResponse(window),
      if(window.period==ReviewPeriod.today)_readQuestions(version,window),
      if(window.period!=ReviewPeriod.today)_readTrend(version,window),
    ]);
  }

  Future<void> _readQuestions(int version,ReviewWindow window) async {
    if(!_current(version)||window.period!=ReviewPeriod.today)return;
    final generation=DataModeManager().generation;
    bool valid()=>_current(version)&&generation==DataModeManager().generation;
    setState((){
      _questionsLoading=true;_questionsFailed=false;
      for(final q in _questions){final state=_questionState(window,q['id'] as String);if(!state.saving)state.checked=false;}
    });
    try{
      final data=await widget.loadTodayQuestions();
      if(!valid())return;
      final raw=data['questions'];
      if(raw is! List||raw.length>2)throw const FormatException('提问列表未确认');
      final ids=<String>{};
      final prompts=<Map<String,dynamic>>[];
      for(final item in raw){
        if(item is! Map||item['id'] is! String||item['content'] is! String||
            (item['id'] as String).isEmpty||(item['content'] as String).trim().isEmpty||
            !ids.add(item['id'] as String)||
            (item['day']!=null&&item['day']!=window.firstDay))throw const FormatException('提问身份未确认');
        prompts.add(Map<String,dynamic>.from(item));
      }
      setState((){
        _questions=prompts;
        for(final q in prompts){final state=_questionState(window,q['id'] as String);if(!state.saving)state.checked=false;}
      });
      for(final q in prompts){
        final id=q['id'] as String,state=_questionState(window,id);
        if(state.saving)continue;
        final revision=++state.revision;
        try{
          final saved=await (widget.loadQuestionResponse??_responseRepository.findTodayQuestionResponse)(id,expectedDay:window.firstDay);
          if(!valid()||state.revision!=revision)return;
          if(saved!=null&&(saved.id==0||saved.questionId!=id||saved.entryType!='reflection')){
            throw const FormatException('回应身份未确认');
          }
          setState(()=>_acceptResponse(state,saved));
        }catch(_){if(valid()&&state.revision==revision)setState(()=>_questionsFailed=true);}
      }
    }catch(_){if(valid())setState(()=>_questionsFailed=true);}
    finally{if(valid())setState(()=>_questionsLoading=false);}
  }

  Future<void> _saveQuestion(ReviewWindow window,Map<String,dynamic> q,_PeriodResponseState state) async {
    final id=q['id'] as String,content=state.draft.text.trim();
    if(!widget.active||_resolving||_questionsLoading||_window==null||!_sameWindow(_window!,window)||
      _questionsFailed||!state.checked||state.saving||state.unknown||state.saved!=null||state.editBase!=null||content.isEmpty)return;
    final generation=DataModeManager().generation,revision=++state.revision;
    bool valid()=>mounted&&generation==DataModeManager().generation&&state.revision==revision;
    setState((){state.saving=true;state.checked=false;});
    try{
      final saved=await (widget.saveQuestionResponse?.call(id,window.firstDay,q['content'] as String,content)??
        _responseRepository.create(content:content,questionId:id,context:{
          'source':'review','question_day':window.firstDay,'question_prompt':q['content'],'question_type':q['type']??'',
        }));
      if(!valid())return;
      if(saved.id==0||saved.questionId!=id||saved.content!=content)throw const FormatException('回应回执未确认');
      setState((){state.saved=saved;state.checked=true;state.unknown=false;state.saving=false;state.draft.clear();});
      widget.onRecordsChanged?.call();
    }catch(_){if(valid())setState(()=>state.unknown=true);}
    finally{if(mounted&&state.revision==revision)setState(()=>state.saving=false);}
  }

  bool _matchesPeriodResponse(ReviewWindow window,ReflectionEntry saved)=>
    saved.id!=0&&saved.entryType=='reflection'&&
    (saved.questionId==window.responseQuestionId||
      (window.period==ReviewPeriod.week&&(saved.questionId??'').isEmpty&&
        saved.context['source']=='weekly_review'&&saved.context['week_start']==window.firstDay&&
        saved.context['week_end']==window.naturalLastDay));

  void _acceptResponse(_PeriodResponseState state,ReflectionEntry? saved){
    state.saved=saved;state.checked=true;state.unknown=false;
    if(saved!=null&&state.draft.text.trim()==saved.content){
      state.draft.clear();state.editBase=null;
    }
  }

  bool _editable(ReflectionEntry? entry)=>entry!=null&&entry.id>0&&
    entry.revision!=null&&DateTime.tryParse(entry.revision!)!=null;

  bool _sameResponseVersion(ReflectionEntry? a,ReflectionEntry? b){
    if(a==null||b==null)return false;
    return _editable(a)&&_editable(b)&&a.id==b.id&&a.revision==b.revision&&a.content==b.content;
  }

  Future<void> _saveEdited(ReviewWindow window,_PeriodResponseState state,{String? questionId}) async {
    final base=state.editBase,content=state.draft.text.trim();
    if(!widget.active||_resolving||_window==null||!_sameWindow(_window!,window)||
        window.includesFuture||base==null||!_sameResponseVersion(base,state.saved)||
        !state.checked||state.loading||state.saving||state.unknown||content.isEmpty||
        (questionId!=null&&(_questionsLoading||_questionsFailed)))return;
    final generation=DataModeManager().generation,revision=++state.revision;
    bool valid()=>mounted&&generation==DataModeManager().generation&&state.revision==revision;
    setState((){state.saving=true;state.checked=false;});
    try{
      final saved=await (widget.updateResponse??_responseRepository.updateReviewResponse)(
        window,base,content,questionId:questionId);
      if(!valid())return;
      if(saved.id!=base.id||saved.questionId!=base.questionId||saved.entryType!='reflection'||
          saved.content!=content||!_editable(saved)||!saved.createdAt.isAtSameMomentAs(base.createdAt)){
        throw const FormatException('更新回执未确认');
      }
      setState((){state.saved=saved;state.checked=true;state.unknown=false;
        state.saving=false;state.editBase=null;state.draft.clear();});
      widget.onRecordsChanged?.call();
    }catch(_){if(valid())setState(()=>state.unknown=true);}
    finally{if(valid())setState(()=>state.saving=false);}
  }

  Future<void> _discardEdit(_PeriodResponseState state) async {
    final base=state.editBase;
    if(base==null||state.saving||state.unknown||!state.checked)return;
    if(state.draft.text.trim()!=base.content){
      final confirmed=await FxDialog.confirm(context:context,title:'放弃未保存的修改？',
        content:'已保存的回应不会改变。',confirmText:'放弃修改',destructive:true,draftDiscard:true);
      if(!mounted||confirmed!=true||!identical(base,state.editBase)||state.saving||
          state.unknown||!state.checked)return;
    }
    setState((){state.editBase=null;state.draft.clear();});
  }

  Widget _savedEditor(ReviewWindow window,_PeriodResponseState state,{
    String? questionId,required bool busy,required Future<void> Function() recheck,
  }){
    final saved=state.saved,base=state.editBase;
    final checked=state.checked&&!state.unknown&&!busy;
    final editing=base!=null;
    final canSave=checked&&editing&&_sameResponseVersion(base,saved);
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      if(saved!=null)...[
        _quiet(checked?(saved.id<0?'已保存到本机 · 待同步':'已保存'):
          '上次确认的回应 · 本次尚未核对'),
        const SizedBox(height:SlowlightSpacing.xs),
        Text(saved.content,style:SlowlightTypography.body(context)),
      ]else _quiet('原回应未找到，修改草稿仍保留。'),
      if(editing)...[
        const SizedBox(height:SlowlightSpacing.md),
        AnimatedBuilder(animation:state.focus,builder:(context,_)=>FxInput(
          key:ValueKey(('review.edit.draft',questionId??window.responseQuestionId)),
          controller:state.draft,focusNode:state.focus,
          label:'修改回应',minLines:state.focus.hasFocus?3:2,maxLines:5,
          readOnly:!canSave)),
        if(state.unknown)_quiet('保存结果未确认，草稿已保留，请先核对。')
        else if(state.saving)_quiet('正在保存修改…')
        else if(checked&&!canSave)_quiet('已保存内容或版本已变化，请核对后明确继续修改。'),
        if(!busy&&(!checked||!_editable(saved)))Align(alignment:Alignment.centerRight,
          child:_action('核对回应',recheck)),
        if(checked)Wrap(alignment:WrapAlignment.end,spacing:SlowlightSpacing.md,
          runSpacing:SlowlightSpacing.xs,children:[
            _action('放弃修改',()=>_discardEdit(state)),
            if(!canSave&&_editable(saved))
              FxButton(label:'基于最新版本继续修改',size:FxButtonSize.sm,
                variant:FxButtonVariant.outline,onPressed:()=>setState(()=>state.editBase=saved))
            else if(canSave)
              ValueListenableBuilder<TextEditingValue>(valueListenable:state.draft,builder:(context,value,_)=>
                FxButton(key:ValueKey(('review.edit.save',questionId??window.responseQuestionId)),
                  label:'保存修改',size:FxButtonSize.sm,
                  onPressed:value.text.trim().isEmpty||value.text.trim()==base!.content?null:
                    ()=>_saveEdited(window,state,questionId:questionId))),
          ]),
      ]else...[
        if(state.draft.text.trim().isNotEmpty)...[
          _quiet('未提交草稿已保留'),
          FxInput(controller:state.draft,readOnly:true,maxLines:4),
        ],
        if(!busy&&(!checked||!_editable(saved)))...[
          if(checked&&saved!=null&&saved.id>0)_quiet('修改版本尚未确认，请核对；旧服务端需升级。'),
          Align(alignment:Alignment.centerRight,child:_action('核对回应',recheck)),
        ]else if(checked&&_editable(saved))Align(alignment:Alignment.centerRight,
          child:_action('修改',(){
            setState((){state.editBase=saved;if(state.draft.text.trim().isEmpty)state.draft.text=saved!.content;});
            WidgetsBinding.instance.addPostFrameCallback((_){if(mounted&&state.editBase!=null&&
              widget.active&&_window!=null&&_sameWindow(_window!,window))state.focus.requestFocus();});
          },key:ValueKey(('review.edit.start',questionId??window.responseQuestionId)))),
      ],
    ]);
  }

  Widget _dailyQuestionsPanel(){
    final window=_window;
    if(window==null||_resolving||window.period!=ReviewPeriod.today)return const SizedBox.shrink();
    if(_questions.isEmpty&&!_questionsLoading&&!_questionsFailed)return const SizedBox.shrink();
    final pending=_questions.any((q)=>_questionState(window,q['id'] as String).saved==null);
    return Padding(
      padding:const EdgeInsets.only(bottom:SlowlightSpacing.xl),
      child:Column(key:const ValueKey('review.daily.questions'),crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        FxSectionHeader(title:pending||_questions.isEmpty?'值得想一想':'我的理解'),
        if(_questionsLoading)_quiet('正在核对已保存的回应…'),
        if(_questionsFailed)...[
          _quiet('回应记录未核对成功，请重试。'),
          _action('重新核对',_questionsLoading?null:()=>_readQuestions(_epoch,window)),
        ],
        for(var i=0;i<_questions.length;i++)...[
          if(i>0)const SizedBox(height:SlowlightSpacing.md),
          _questionCard(window,_questions[i]),
        ],
      ]));
  }

  Widget _questionCard(ReviewWindow window,Map<String,dynamic> q){
    final id=q['id'] as String,state=_questionState(window,id),saved=state.saved;
    return FxCard(expanded:true,padding:const EdgeInsets.all(SlowlightSpacing.md),
      child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        Text(q['content'] as String,style:SlowlightTypography.body(context)),
        const SizedBox(height:SlowlightSpacing.xs),
        if(saved!=null||state.editBase!=null)
          _savedEditor(window,state,questionId:id,
            busy:_questionsLoading||state.saving,
            recheck:()=>_readQuestions(_epoch,window))
        else...[
          AnimatedBuilder(animation:state.focus,builder:(context,_)=>FxInput(
            key:ValueKey(('review.daily.draft',id)),controller:state.draft,focusNode:state.focus,
            placeholder:'写下此刻真实的想法…',minLines:state.focus.hasFocus?3:2,
            maxLines:5,readOnly:state.saving)),
          if(state.unknown)_quiet('保存结果未确认，草稿已保留，请先核对。'),
          if(!state.saving&&!_questionsLoading&&(!state.checked||state.unknown))
            Align(alignment:Alignment.centerRight,child:_action('核对回应',()=>_readQuestions(_epoch,window)))
          else Align(alignment:Alignment.centerRight,child:ValueListenableBuilder<TextEditingValue>(
            valueListenable:state.draft,builder:(context,value,_)=>FxButton(
              key:ValueKey(('review.daily.save',id)),label:state.saving?'保存中…':'保存回应',
              size:FxButtonSize.sm,onPressed:state.saving||_questionsLoading||_questionsFailed||!state.checked||value.text.trim().isEmpty?
                null:()=>_saveQuestion(window,q,state)))),
        ],
      ]));
  }

  // Reads and writes are independent of overview and timeline; a draft never
  // migrates to another account or to a different natural/custom period.
  Future<void> _readResponse(ReviewWindow window) async {
    if(window.includesFuture||!mounted)return;
    final state=_responseFor(window);
    if(state.saving)return;
    final revision=++state.revision,generation=DataModeManager().generation;
    bool valid()=>mounted&&state.revision==revision&&DataModeManager().generation==generation;
    setState((){state.loading=true;state.checked=false;});
    try{
      final saved=await (widget.loadResponse??_responseRepository.findForReview)(window);
      if(!valid())return;
      if(saved!=null&&!_matchesPeriodResponse(window,saved)){
        throw StateError('回应记录身份未确认');
      }
      setState(()=>_acceptResponse(state,saved));
    }catch(_){
      if(valid())setState(()=>state.checked=false);
    }finally{
      if(mounted&&state.revision==revision)setState(()=>state.loading=false);
    }
  }

  Future<void> _saveResponse(ReviewWindow window,_PeriodResponseState state) async {
    final content=state.draft.text.trim();
    if(!widget.active||_resolving||_window==null||
        !_sameWindow(_window!,window)||window.includesFuture||content.isEmpty||
        !state.checked||state.loading||state.saving||state.unknown||state.saved!=null||state.editBase!=null)return;
    final revision=++state.revision,generation=DataModeManager().generation;
    bool valid()=>mounted&&state.revision==revision&&DataModeManager().generation==generation;
    setState((){state.saving=true;state.checked=false;});
    try{
      final saved=await (widget.saveResponse??_responseRepository.createForReview)(window,content);
      if(!valid())return;
      if(saved.id==0||saved.questionId!=window.responseQuestionId||saved.content!=content){
        throw const FormatException('回应回执未确认');
      }
      setState((){
        state.saved=saved;state.checked=true;state.unknown=false;
        state.draft.clear();
      });
    }catch(_){
      if(valid())setState(()=>state.unknown=true);
    }finally{
      if(mounted&&state.revision==revision)setState(()=>state.saving=false);
    }
  }

  Widget _responsePanel(){
    final window=_window;
    if(window==null||_resolving)return const SizedBox.shrink();
    final state=_responseFor(window),saved=state.saved;
    final busy=state.loading||state.saving;
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      FxSectionHeader(title:window.period==ReviewPeriod.today?'留给今天的一句话':'留给本期的思考'),
      FxCard(expanded:true,padding:const EdgeInsets.all(SlowlightSpacing.md),
        child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          if(window.includesFuture)_quiet('包含未来日期，暂不能保存本期回应。')
          else if(saved!=null||state.editBase!=null)
            _savedEditor(window,state,busy:busy,recheck:()=>_readResponse(window))
          else ...[
            AnimatedBuilder(animation:state.focus,builder:(context,_)=>FxInput(
              key:ValueKey(('review.response.draft',_responseKey(window))),
              controller:state.draft,focusNode:state.focus,label:'本期最值得记住的一件事是什么？',
              placeholder:'写下此刻真实的想法…',minLines:state.focus.hasFocus?3:2,
              maxLines:5,readOnly:state.saving)),
            const SizedBox(height:SlowlightSpacing.xs),
            if(state.loading)_quiet('正在核对回应…')
            else if(state.unknown)_quiet('保存结果未确认，草稿已保留，请先核对。')
            else if(!state.checked&&!state.saving)_quiet('回应记录尚未确认，不能安全保存。'),
            if(state.saving)_quiet('正在保存回应…'),
            if(!busy&&(!state.checked||state.unknown))
              Align(alignment:Alignment.centerRight,child:FxButton(
                key:const ValueKey('review.response.check'),label:'核对回应',
                size:FxButtonSize.sm,variant:FxButtonVariant.secondary,
                onPressed:()=>_readResponse(window)))
            else
              Align(alignment:Alignment.centerRight,child:ValueListenableBuilder<TextEditingValue>(
                valueListenable:state.draft,builder:(context,value,child)=>FxButton(
                  key:const ValueKey('review.response.save'),
                  label:state.saving?'保存中…':'保存回应',size:FxButtonSize.sm,
                  onPressed:busy||!state.checked||value.text.trim().isEmpty?
                    null:()=>_saveResponse(window,state)))),
          ],
        ])),
      const SizedBox(height:SlowlightSpacing.xl),
    ]);
  }

  Future<void> _readOverview(int version,ReviewWindow window) async {
    try{
      final value=await widget.loadOverview(window);
      if(!_current(version))return;
      if(!_sameWindow(value.window,window))throw StateError('回顾统计周期未确认');
      final stale=<String,ReviewMeasure>{};
      for(final kind in ReviewTimelineSelection.kinds){
        final next=value.measure(kind),previous=_measure(kind);
        if(next.count==null&&next.coverage==ReviewCoverage.unavailable&&previous.count!=null){
          stale[kind]=previous;
        }
      }
      setState((){
        _overview=value;_staleMeasures=stale;
      });
    }catch(_){
      if(_current(version))setState(()=>_overviewFailed=true);
    }finally{
      if(_current(version))setState(()=>_overviewLoading=false);
    }
    if(_current(version))await _readComparison(version,window,
        _overviewFailed?null:_overview);
  }

  Future<void> _readComparison(int version,ReviewWindow window,ReviewOverview? current) async {
    final pair=window.comparison;
    if(pair==null||!_current(version))return;
    setState((){_comparisonLoading=true;_comparisonFailed=false;});
    try{
      final results=await Future.wait<ReviewOverview>([
        if(current!=null&&_sameWindow(current.window,pair.current))Future.value(current)
        else widget.loadOverview(pair.current),
        widget.loadOverview(pair.previous),
      ]);
      if(!_current(version))return;
      if(!_sameWindow(results[0].window,pair.current)||!_sameWindow(results[1].window,pair.previous)){
        throw StateError('对照周期未确认');
      }
      setState((){_comparisonCurrent=results[0];_comparisonPrevious=results[1];});
    }catch(_){
      if(_current(version))setState(()=>_comparisonFailed=true);
    }finally{
      if(_current(version))setState(()=>_comparisonLoading=false);
    }
  }

  Future<void> _readTags(int version,ReviewWindow window) async {
    try{
      final tags=await widget.loadTags(window);
      if(!_current(version))return;
      final removed=_tagId!=null&&!tags.any((tag)=>tag.id==_tagId);
      setState((){
        _tags=tags;
        if(removed){_tagId=null;_rows=const [];_resolvedPage=false;_partial=false;_tagMessage='原标签已不存在，已清除筛选。';}
      });
      if(removed)await _readFirstPage(version,window);
    }catch(_){
      if(_current(version))setState(()=>_tagsFailed=true);
    }finally{
      if(_current(version))setState(()=>_tagLoading=false);
    }
  }

  Future<void> _readFirstPage(int version,ReviewWindow window) async {
    final pageVersion=++_timelineEpoch;
    setState((){
      _timelineLoading=true;_timelineFailed=false;_pageFailed=false;
      _pageLoading=false;_selection=null;_next=null;
    });
    try{
      final kind=_kind,tag=_tagId;
      final selection=await widget.openTimeline(window,kind:kind,tagId:tag);
      if(!_currentPage(version,pageVersion))return;
      if(!_sameWindow(selection.window,window)||selection.kind!=kind||selection.tagId!=tag){
        throw StateError('回顾筛选身份未确认');
      }
      final page=await widget.loadPage(selection,limit:_period==ReviewPeriod.today?40:8);
      if(!_currentPage(version,pageVersion))return;
      if(!identical(page.selection,selection))throw StateError('回顾分页身份未确认');
      setState((){
        _selection=selection;_rows=page.items;_next=page.next;
        _partial=page.partial;_resolvedPage=true;
      });
    }catch(_){
      if(_currentPage(version,pageVersion))setState(()=>_timelineFailed=true);
    }finally{
      if(_currentPage(version,pageVersion))setState(()=>_timelineLoading=false);
    }
  }

  Future<void> _filter({required String? kind,required int? tag}) async {
    final window=_window;
    if(window==null||_resolving||(_kind==kind&&_tagId==tag))return;
    setState((){
      _kind=kind;_tagId=tag;_rows=const [];_resolvedPage=false;
      _partial=false;_next=null;_selection=null;_pageFailed=false;
    });
    await _readFirstPage(_epoch,window);
  }

  Future<void> _filterAndReveal(String? kind,{int? tag}) async {
    final version=_epoch;
    final pending=_filter(kind:kind,tag:tag);
    final filterVersion=_timelineEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target=_filtersKey.currentContext;
      if(target!=null&&_currentPage(version,filterVersion)&&widget.active){
        unawaited(Scrollable.ensureVisible(target,alignment:0,
          duration:MediaQuery.disableAnimationsOf(target)?Duration.zero:const Duration(milliseconds:180)));
      }
    });
    await pending;
  }

  Future<void> _more() async {
    final selection=_selection,before=_next;
    if(selection==null||before==null||_pageLoading||_timelineLoading)return;
    final version=_epoch,pageVersion=_timelineEpoch;
    setState((){_pageLoading=true;_pageFailed=false;});
    try{
      final page=await widget.loadPage(selection,limit:40,before:before);
      if(!_currentPage(version,pageVersion))return;
      if(!identical(page.selection,selection))throw StateError('回顾分页身份未确认');
      final ids=_rows.map((row)=>row.identity).toSet();
      final appended=page.items.where((row)=>ids.add(row.identity)).toList();
      setState((){
        _rows=[..._rows,...appended];_next=page.next;
        _partial=_partial||page.partial||appended.length!=page.items.length;
      });
    }catch(_){
      if(_currentPage(version,pageVersion))setState(()=>_pageFailed=true);
    }finally{
      if(_currentPage(version,pageVersion))setState(()=>_pageLoading=false);
    }
  }

  Future<void> _choosePeriod(int index) async {
    if(_picking)return;
    final period=ReviewPeriod.values[index];
    if(period==_period)return;
    if(period==ReviewPeriod.custom){
      final day=_window?.lastDay??LocalTimeBoundary.dateKey(DateTime.now());
      _customStart??=_window?.firstDay??day;
      _customEnd??=day;
      _draftStart??=_customStart;_draftEnd??=_customEnd;
    }
    setState(()=>_period=period);
    if(_scroll.hasClients)_scroll.jumpTo(0);
    await _reload(reset:true);
  }

  bool get _rangeValid {
    final start=DateTime.tryParse('${_draftStart}T00:00:00Z');
    final end=DateTime.tryParse('${_draftEnd}T00:00:00Z');
    return start!=null&&end!=null&&!end.isBefore(start)&&
      end.difference(start).inDays<ReviewWindow.maxDays;
  }

  Future<void> _editRange() async {
    if(_picking)return;
    final version=_epoch;
    setState(()=>_picking=true);
    try {
      final currentStart=DateTime.parse(_draftStart!);
      final currentEnd=DateTime.parse(_draftEnd!);
      final selected=await showFxDateRangePicker(context:context,
          initialStart:currentStart,initialEnd:currentEnd,
          firstDate:DateTime(1),lastDate:DateTime(9998,12,31),
          maxDays:ReviewWindow.maxDays);
      if(selected==null||!_current(version)||!widget.active)return;
      final start=LocalTimeBoundary.dateKey(selected.start);
      final end=LocalTimeBoundary.dateKey(selected.end);
      final changed=start!=_customStart||end!=_customEnd;
      setState((){
        _draftStart=start;_draftEnd=end;
        _customStart=start;_customEnd=end;
      });
      if(changed)await _reload(reset:true);
    }finally{
      if(mounted)setState(()=>_picking=false);
    }
  }

  Widget _customRange()=>Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
    const SizedBox(height:SlowlightSpacing.md),
    FxFormField(label:'日期范围',child:FxButton(
      key:const ValueKey('review.custom.range'),
      label:'${_draftStart??'选择日期'} 至 ${_draftEnd??'选择日期'}',
      variant:FxButtonVariant.outline,expanded:true,
      onPressed:_picking?null:_editRange)),
    if(!_rangeValid)_quiet('日期范围须为 1–366 天。'),
  ]);

  Future<void> _openRecord(ReviewFact row) async {
    if(_detailBusy||_timelineLoading||_timelineFailed)return;
    final version=_epoch,pageVersion=_timelineEpoch;
    _detailBusy=true;
    try{
      final kind=row.kind=='output'?RecordKind.output:RecordKind.summary;
      final repo=await RecordRepository.open();
      final id=await repo.resolveReviewRecordId(kind,row.id,
          expectedScope:row.scope,serverIdentity:row.serverIdentity);
      if(!_currentPage(version,pageVersion)||!widget.active)return;
      if(id==null)throw StateError('记录详情尚未同步');
      final changed=await RecordDialogs.detail(context,kind,id,expectedScope:row.scope);
      if(!_current(version))return;
      if(changed){
        if(widget.onRecordsChanged!=null){widget.onRecordsChanged!();}
        else{await _reload();}
      }
    }catch(_){
      if(_currentPage(version,pageVersion)&&widget.active){
        FxNotice.showContent(context,const Text('记录详情未确认，请同步后重试'),variant:FxNoticeVariant.warning);
      }
    }finally{_detailBusy=false;}
  }

  String _coverageLabel(ReviewCoverage c)=>switch(c){
    ReviewCoverage.confirmed=>'',
    ReviewCoverage.partial=>'部分记录',
    ReviewCoverage.unavailable=>'待核对',
    ReviewCoverage.notEnabled=>'未开放',
    ReviewCoverage.protocolOnly=>'部分历史',
  };

  ReviewMeasure _measure(String kind)=>_staleMeasures[kind]??_overview?.measure(kind)??const ReviewMeasure.unavailable();
  String _value(String kind){
    final m=_measure(kind);
    if(m.count==null)return '—';
    if(kind=='rest'||kind=='session_ended')return ActualRest.formatDuration(m.seconds!);
    return '${m.count}';
  }

  Widget _quiet(String value)=>Text(value,style:SlowlightTypography.caption(context).copyWith(
    color:Theme.of(context).colorScheme.onSurfaceVariant));
  Widget _action(String label,FutureOr<void> Function()? onPressed,{Key? key})=>FxButton(
    key:key,label:label,variant:FxButtonVariant.link,size:FxButtonSize.sm,onPressed:onPressed);

  // Feature geometry from the approved review workspace.
  static const double _overviewWideWidth=850;
  static const double _twoColumnWidth=660;
  static const double _workspaceMaxWidth=1320;

  Widget _header(){
    final w=_window;
    final date=Wrap(spacing:SlowlightSpacing.md,runSpacing:SlowlightSpacing.xs,
      crossAxisAlignment:WrapCrossAlignment.center,children:[
        Text(w==null?'读取周期范围':w.firstDay==w.lastDay?w.firstDay:'${w.firstDay} — ${w.lastDay}',
          style:SlowlightTypography.cardTitle(context)),
        _action('刷新',_resolving?null:()=>_reload(),key:const ValueKey('review.period.refresh')),
      ]);
    final periods=FxSegmented(labels:_labels,selectedIndex:_period.index,expanded:false,
      itemKeys:[for(final p in ReviewPeriod.values)ValueKey('review.period.${p.name}')],
      onChanged:(i)=>unawaited(_choosePeriod(i)));
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      if(SlowlightPlatformDensity.usesMobileTouchTargets)...[
        date,const SizedBox(height:SlowlightSpacing.md),periods,
      ]else OverflowBar(alignment:MainAxisAlignment.spaceBetween,
        overflowAlignment:OverflowBarAlignment.start,
        spacing:SlowlightSpacing.md,overflowSpacing:SlowlightSpacing.md,
        children:[date,periods]),
      if(_period==ReviewPeriod.custom)_customRange(),
      if(w?.includesFuture??false)_quiet('包含未来日期'),
    ]);
  }

  bool get _showComparison {
    if(_window?.comparison==null||_comparisonLoading||_comparisonFailed||
        _overviewLoading||_overviewFailed)return false;
    return _metrics.any((m){
      final a=_comparisonValue(_comparisonCurrent,m.$1);
      final b=_comparisonValue(_comparisonPrevious,m.$1);
      return a!=null&&b!=null&&a!=b&&!_staleMeasures.containsKey(m.$1);
    });
  }

  String _comparisonRange(ReviewWindow w)=>
      w.firstDay==w.lastDay?w.firstDay:'${w.firstDay} — ${w.lastDay}';

  Widget? _comparisonStatus(){
    final window=_window,pair=_window?.comparison;
    if(window==null||pair==null)return null;
    if(_comparisonLoading)return _quiet('对照读取中');
    if(_comparisonFailed)return _action('重试对照',()=>_readComparison(_epoch,window,_overviewFailed?null:_overview));
    if(!_showComparison)return null;
    final label=_period==ReviewPeriod.today
      ?'较昨日 · ${_comparisonRange(pair.previous)}'
      :'较 ${_comparisonRange(pair.previous)}';
    final needsHelp=pair.current.days!=window.days||
      _metrics.any((m)=>_comparisonValue(_comparisonCurrent,m.$1)==null||
        _comparisonValue(_comparisonPrevious,m.$1)==null||_staleMeasures.containsKey(m.$1));
    return Wrap(key:const ValueKey('review.period.comparison'),
      alignment:WrapAlignment.end,crossAxisAlignment:WrapCrossAlignment.center,
      spacing:SlowlightSpacing.xs,children:[
        _quiet(label),
        if(needsHelp)FxIconButton(
          key:const ValueKey('review.period.comparison.help'),
          icon:LucideIcons.info,tooltip:'对照说明',
          onPressed:()=>FxDialog.show<void>(
            context:context,title:'对照说明',fixedBody:true,
            child:Text('比较 ${_comparisonRange(pair.current)} 与 ${_comparisonRange(pair.previous)}。'
              '\n\n仅比较已确认且范围完整的指标；— 表示无法比较，不是零。'),
          )),
      ]);
  }

  Widget _overviewPanel(){
    final mobile=SlowlightPlatformDensity.usesMobileTouchTargets;
    return LayoutBuilder(builder:(context,box){
      final scale=MediaQuery.textScalerOf(context).scale(1);
      final columns=scale>=1.6?2:!mobile&&box.maxWidth>_overviewWideWidth?6:3;
      return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        FxSectionHeader(title:_period==ReviewPeriod.today?'今日概况':'本期概况',
          trailingWidget:_comparisonStatus()),
        FxCard(key:const ValueKey('review.period.overview'),expanded:true,
          padding:const EdgeInsets.all(SlowlightSpacing.md),child:Column(
          crossAxisAlignment:CrossAxisAlignment.stretch,children:[
            if(_overview==null&&_overviewLoading)
              FxSkeletonGroup(child:FxResponsiveFormGrid(minColumnWidth:92,maxColumns:columns,
                children:[for(var i=0;i<6;i++)const FxSkeleton(height:42)]))
            else if(_overviewFailed)
              _quiet('概况读取失败')
            else if(_overviewLoading&&_overview!=null)
              _quiet('正在刷新…')
            else
              FxResponsiveFormGrid(minColumnWidth:92,maxColumns:columns,
                horizontalGap:SlowlightSpacing.xs,verticalGap:SlowlightSpacing.xs,
                children:[for(final metric in _metrics)_metric(metric.$1,metric.$2)]),
          ])),
      ]);
    });
  }

  Widget _metric(String kind,String label){
    final selected=_kind==kind;
    final m=_measure(kind);
    final coverage=_coverageLabel(m.coverage);
    final stale=m.count!=null&&(_overviewLoading||_overviewFailed||_staleMeasures.containsKey(kind));
    final displayLabel=[label,if(coverage.isNotEmpty)coverage,if(stale)'上次数据'].join(' · ');
    return Semantics(button:true,selected:selected,label:'$displayLabel ${_value(kind)}',
      child:FxInkWell(
        key:ValueKey('review.period.metric.$kind'),
        onTap:_window==null||_resolving?null:()=>unawaited(_filterAndReveal(selected?null:kind,tag:_tagId)),
        borderRadius:BorderRadius.circular(SlowlightRadius.md),
        child:ConstrainedBox(constraints:BoxConstraints(minHeight:SlowlightPlatformDensity.inputMinHeight),
          child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
            FxStatCell(value:_value(kind),label:displayLabel,
              backgroundColor:selected?Theme.of(context).colorScheme.primary.withValues(alpha:.08):Colors.transparent,
              padding:const EdgeInsets.all(SlowlightSpacing.md)),
            if(_showComparison)Padding(
              padding:const EdgeInsets.symmetric(horizontal:SlowlightSpacing.md),
              child:_comparisonCell(kind)),
          ])),
      ));
  }

  Widget _timelineHeading()=>FxSectionHeader(title:'发生过的事',
    trailing:_timelineLoading?'读取中':_timelineFailed?'读取未确认':'已载入 ${_rows.length} 条',
    trailingWidget:_kind!=null||_tagId!=null?_action('清除筛选',()=>_filter(kind:null,tag:null)):null);

  Widget _filters(){
    final tagIds=_tags.map((t)=>t.id).toSet();
    return Column(key:_filtersKey,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      FxSegmented(labels:['全部',for(final kind in ReviewTimelineSelection.kinds)TimelineTypeLabel.labelFor(kind)],
        itemKeys:[const ValueKey('review.period.filter.all'),for(final kind in ReviewTimelineSelection.kinds)ValueKey('review.period.filter.$kind')],
        selectedIndex:_kind==null?0:ReviewTimelineSelection.kinds.indexOf(_kind!)+1,
        onChanged:(i)=>unawaited(_filter(kind:i==0?null:ReviewTimelineSelection.kinds[i-1],tag:_tagId))),
      const SizedBox(height:SlowlightSpacing.md),
      FxSelect<int>(key:const ValueKey('review.period.tag'),value:_tagId??0,
        options:[const FxSelectOption(value:0,label:'全部标签'),
          for(final tag in _tags)FxSelectOption(value:tag.id,label:tag.name),
          if(_tagId!=null&&!tagIds.contains(_tagId))FxSelectOption(value:_tagId!,label:'标签待核对')],
        enabled:!_tagLoading&&!_tagsFailed&&!_resolving&&_window!=null,
        onChanged:(v)=>unawaited(_filter(kind:_kind,tag:v==0?null:v))),
      if(_tagMessage!=null)_quiet(_tagMessage!),
      if(_tagsFailed)_action('标签读取失败，重试',_window==null?null:()=>_readTags(_epoch,_window!)),
      if(_tagId!=null&&_kind=='rest')_quiet('休息记录不关联标签。'),
      const SizedBox(height:SlowlightSpacing.md),
      FxSeparator.horizontal(color:fxDivider(context)),
    ]);
  }

  Widget _row(int index){
    final fact=_rows[index];
    final startsDay=index==0||_rows[index-1].day!=fact.day;
    final time=fact.calendarTime;
    final clock=time==null?'—':'${time.hour.toString().padLeft(2,'0')}:${time.minute.toString().padLeft(2,'0')}';
    final title=switch(fact.kind){
      'session_ended'=>'专注 ${ActualRest.formatDuration(fact.durationSeconds)}',
      'rest'=>'休息 ${ActualRest.formatDuration(fact.durationSeconds)}',
      _=>fact.title,
    };
    final detail=[
      if(fact.kind=='summary')'${fact.sourceDay} — ${fact.periodEnd}',
      if(fact.typeName.isNotEmpty)fact.typeName,
      if(fact.sourceName.isNotEmpty)fact.sourceName,
    ].join(' · ');
    final record=fact.kind=='output'||fact.kind=='summary';
    return Padding(key:ValueKey(fact.identity),
      padding:const EdgeInsets.symmetric(vertical:SlowlightSpacing.xs),
      child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        if(startsDay)Padding(padding:const EdgeInsets.symmetric(vertical:SlowlightSpacing.xs),
          child:Text(fact.day,style:SlowlightTypography.caption(context).copyWith(
            fontWeight:FontWeight.w600,color:Theme.of(context).colorScheme.onSurfaceVariant))),
        ReviewTimelineItem(color:fact.kind=='rest'?Theme.of(context).colorScheme.onSurfaceVariant:
          TimelineTypeLabel.baseColorFor(fact.kind),
          time:clock,title:title,note:detail.isEmpty?null:detail,
          kind:fact.kind,compact:true),
        if(record)Align(alignment:Alignment.centerRight,child:_action('查看详情',
          _timelineLoading||_timelineFailed?null:()=>_openRecord(fact))),
        if(index<_rows.length-1)FxSeparator.horizontal(color:fxDivider(context)),
      ]));
  }

  bool get _extendedUnknown{
    final selection=_selection;
    if(selection==null)return false;
    if(!selection.requestsExtended)return false;
    if(!selection.includesExtended)return true;
    return (selection.kind==null||selection.kind=='rest')&&
        (selection.window.isCloud||_measure('rest').coverage==ReviewCoverage.partial);
  }

  Widget _timelineFooter(){
    final unknown=_extendedUnknown||_partial||_timelineFailed||_timelineLoading||!_resolvedPage;
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      if(_timelineLoading&&!_resolvedPage)
        const FxSkeletonGroup(child:FxSkeletonList(kind:FxSkeletonRowKind.timeline,count:3)),
      if(_timelineLoading&&_resolvedPage)_quiet('正在刷新，轨迹为上次数据。'),
      if(_timelineFailed)_quiet('轨迹读取未确认，请重试。'),
      if(_partial)_quiet('部分记录未确认'),
      if(_extendedUnknown)_quiet(switch(_selection!.extendedCoverage){
        ReviewCoverage.notEnabled=>'部分记录类型未开放',
        ReviewCoverage.unavailable=>'部分记录读取失败',
        ReviewCoverage.protocolOnly=>'休息历史不完整',
        _=>'部分休息记录未确认。',
      }),
      if(_rows.isEmpty&&!unknown&&_next==null)
        const FxEmptyState(icon:LucideIcons.list,title:'没有符合条件的记录',
          padding:EdgeInsets.symmetric(vertical:SlowlightSpacing.page)),
      if(_timelineFailed)_action('重新加载轨迹',_window==null?()=>_reload(reset:true):()=>_readFirstPage(_epoch,_window!)),
      if(_next!=null)FxButton(key:const ValueKey('review.period.more'),
        label:_pageLoading?'加载中…':_pageFailed?'重试下一页':'加载更多',
        size:FxButtonSize.sm,variant:FxButtonVariant.outline,
        onPressed:_pageLoading?null:_more),
    ]);
  }

  Widget _periodAi(){
    final window=_window,overview=_overview;
    if(window==null||window.includesFuture)return const SizedBox.shrink();
    final confirmed=overview!=null&&overview.core!=null&&!_resolving&&
        !_overviewLoading&&!_overviewFailed&&_sameWindow(overview.window,window);
    final generation=DataModeManager().generation;
    final facts=<String,dynamic>{
      'period_start':window.firstDay,'period_end':window.lastDay,
      'metrics':{
        if(confirmed&&overview!=null)for(final metric in _metrics)
          metric.$1:{
            'label':metric.$2,
            'coverage':_staleMeasures.containsKey(metric.$1)?'stale':overview.measure(metric.$1).coverage.name,
            if(!_staleMeasures.containsKey(metric.$1)&&overview.measure(metric.$1).comparable)
              'count':overview.measure(metric.$1).count,
            if(!_staleMeasures.containsKey(metric.$1)&&overview.measure(metric.$1).comparable&&
                overview.measure(metric.$1).seconds!=null)
              'duration_seconds':overview.measure(metric.$1).seconds,
          },
      },
    };
    return AiReviewCard(
      key:ValueKey(('review.ai',generation,window.accountId,window.accountTimezone,
        window.firstDay,window.lastDay,window.period)),
      review:{'facts':facts,'patterns':<String,dynamic>{}},
      periodMode:true,factsConfirmed:confirmed,
      onSave:RecordRepository.available?(text)=>_saveAiSummary(window,generation,text):null,
    );
  }

  Future<void> _saveAiSummary(ReviewWindow window,int generation,String content) async {
    bool current()=>mounted&&widget.active&&_window!=null&&
      DataModeManager().generation==generation&&_sameWindow(_window!,window);
    if(!current()||_resolving||_overviewLoading||_overviewFailed)return;
    try{
      final repo=await RecordRepository.open();
      final expected=window.isCloud?'cloud:${window.accountId}':'local';
      if(!current()||_resolving||_overviewLoading||_overviewFailed||repo.scope!=expected)return;
      int? savedId;
      final changed=await RecordDialogs.edit(context,RecordKind.summary,repository:repo,
        initialSummary:(title:'本期 AI 辅助复盘',body:content,
          start:window.firstDay,end:window.lastDay),
        onSavedId:(id)=>savedId=id);
      // The same confirmed record detail owns association and version checks.
      if(savedId!=null&&current()){
        await RecordDialogs.detail(context,RecordKind.summary,savedId!,expectedScope:expected);
      }
      if(changed&&current()){
        if(widget.onRecordsChanged!=null){widget.onRecordsChanged!();}
        else{await _reload();}
      }
    }catch(_){
      if(current())FxNotice.showContent(context,const Text('总结编辑器尚未就绪，请重试'),
        variant:FxNoticeVariant.warning);
    }
  }

  Widget _related({bool includeQuestions=true}){
    final responseLabel=_period==ReviewPeriod.week?'每周回顾与回应':'今日详细回顾';
    final responseTool=_period==ReviewPeriod.week?'weekly':'today';
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      if(includeQuestions)_dailyQuestionsPanel(),
      _responsePanel(),
      FxSectionHeader(title:'复盘与改进',
        trailingWidget:FxIconButton(
          key:const ValueKey('review.period.reflection.help'),
          icon:LucideIcons.info,tooltip:'复盘说明',
          onPressed:() async {
            await FxDialog.show<void>(
              context:context,title:'复盘说明',
              child:const Text('总结不计作成果。\n\n发起 AI 辅助复盘时，仅发送本期已确认统计，AI 内容不计作事实。'),
            );
          },
        )),
      FxCard(expanded:true,padding:const EdgeInsets.all(SlowlightSpacing.md),child:Column(
        crossAxisAlignment:CrossAxisAlignment.start,children:[
          _periodAi(),
          _quiet(['本期总结',if(_measure('summary').count!=null)'${_value('summary')} 条',
            if(_coverageLabel(_measure('summary').coverage).isNotEmpty)_coverageLabel(_measure('summary').coverage),
            if(_staleMeasures.containsKey('summary')||(_overviewLoading||_overviewFailed)&&_measure('summary').count!=null)'上次数据'].join(' · ')),
          _action('查看本期总结',_window==null||_resolving?null:()=>_filterAndReveal('summary')),
          const SizedBox(height:SlowlightSpacing.md),
          if(_period==ReviewPeriod.today)_action('今日详细回顾',()=>widget.onOpenRelated(responseTool)),
        ])),
      const SizedBox(height:SlowlightSpacing.xl),
      const FxSectionHeader(title:'回顾相关工具'),
      Wrap(spacing:SlowlightSpacing.md,runSpacing:SlowlightSpacing.xs,children:[
        for(final tool in [('stats','统计'),('weekly',_period==ReviewPeriod.week?responseLabel:'每周回顾'),('rolling','近 30 天任务'),
          ('distribution','时间分配'),('rest','休息回顾')])
          _action(tool.$2,()=>widget.onOpenRelated(tool.$1)),
      ]),
    ]);
  }

  int? _comparisonValue(ReviewOverview? overview,String kind){
    final measure=overview?.measure(kind);
    if(measure==null||!measure.comparable)return null;
    return kind=='rest'||kind=='session_ended'?measure.seconds:measure.count;
  }

  String _comparisonAmount(String kind,int value)=>
      kind=='rest'||kind=='session_ended'?ActualRest.formatDuration(value):'$value';

  Widget _comparisonCell(String kind){
    final current=_comparisonValue(_comparisonCurrent,kind);
    final previous=_comparisonValue(_comparisonPrevious,kind);
    final delta=current==null||previous==null||_staleMeasures.containsKey(kind)?null:current-previous;
    final value=delta==null?'—':delta==0?'持平':
      '${delta>0?'+':'−'}${_comparisonAmount(kind,delta.abs())}';
    return FxTooltip(
      key:ValueKey('review.period.comparison.$kind'),
      message:delta==null?'来源未确认，不参与比较':
        '上期 ${_comparisonAmount(kind,previous!)} · 本期 ${_comparisonAmount(kind,current!)}',
      child:_quiet(value));
  }

  Future<void> _readTrend(int version,ReviewWindow window) async {
    if(!_current(version))return;
    setState((){_trendLoading=true;_trendFailed=false;});
    try{
      final trend=await widget.loadTrend(window);
      if(!_current(version))return;
      if(!_sameWindow(trend.window,window)||trend.window.trendReadWindow?.untilDay!=window.trendReadWindow?.untilDay){
        throw StateError('趋势周期未确认');
      }
      setState(()=>_trend=trend);
    }catch(_){
      if(_current(version))setState(()=>_trendFailed=true);
    }finally{
      if(_current(version))setState(()=>_trendLoading=false);
    }
  }

  Widget _trendPanel(){
    final window=_window;
    if(window==null||_period==ReviewPeriod.today||_resolving)return const SizedBox.shrink();
    final trend=_trend;
    return Padding(
      key:const ValueKey('review.period.trend'),
      padding:const EdgeInsets.only(bottom:SlowlightSpacing.xl),
      child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        const FxSectionHeader(title:'记录节奏'),
        FxCard(expanded:true,padding:const EdgeInsets.all(SlowlightSpacing.md),
          child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
            if(trend==null&&_trendLoading)
              const FxSkeletonGroup(child:FxSkeleton(height:92))
            else if(trend!=null&&trend.buckets.isNotEmpty)_trendBars(trend)
            else if(trend!=null)_quiet('所选范围尚未发生。'),
            if(_trendLoading&&trend!=null)_quiet('正在刷新，趋势为上次数据。'),
            if(_trendFailed)...[
              _quiet(trend==null?'记录趋势未确认。':'趋势未确认，以上为上次数据。'),
              _action('重试趋势',()=>_readTrend(_epoch,window)),
            ],
            if(trend!=null&&trend.buckets.isNotEmpty)
              _quiet('完成任务 · 习惯记录 · 观察（条数，非完成率）'),
            if(window.includesFuture||window.lastDay!=window.naturalLastDay)
              _quiet('尚未发生的日期不计入趋势。'),
          ])),
      ]));
  }

  Widget _trendBars(ReviewTrend trend){
    final buckets=trend.buckets;
    final peak=buckets.fold<int>(1,(a,b)=>b.total>a?b.total:a);
    final scale=MediaQuery.textScalerOf(context).scale(1);
    final theme=Theme.of(context);
    return LayoutBuilder(builder:(context,constraints){
      final minimum=buckets.length*44.0*scale;
      final width=constraints.maxWidth>minimum?constraints.maxWidth:minimum;
      return SingleChildScrollView(scrollDirection:Axis.horizontal,child:SizedBox(
        width:width,
        child:Row(crossAxisAlignment:CrossAxisAlignment.end,children:[
          for(final bucket in buckets)Expanded(child:Padding(
            padding:const EdgeInsets.symmetric(horizontal:SlowlightSpacing.xs),
            child:Semantics(label:'${bucket.window.firstDay} 至 ${bucket.window.lastDay}，${bucket.total} 条，完成任务 ${bucket.taskCount}，习惯记录 ${bucket.habitCount}，观察 ${bucket.observationCount}',
              child:FxTooltip(message:'${bucket.window.firstDay} — ${bucket.window.lastDay}：${bucket.total} 条',
                child:Column(children:[
                  _quiet('${bucket.total}'),
                  SizedBox(height:54,child:Align(alignment:Alignment.bottomCenter,
                    child:Container(width:18,height:bucket.total==0?0:54.0*bucket.total/peak,
                      decoration:BoxDecoration(color:theme.colorScheme.primary.withValues(alpha:.82),
                        borderRadius:const BorderRadius.vertical(top:Radius.circular(SlowlightRadius.sm)))))),
                  const SizedBox(height:SlowlightSpacing.xs),
                  _quiet(bucket.window.firstDay.substring(5)),
                ]))))),
        ])));
    });
  }

  List<Widget> _timelineSlivers()=>[
    SliverToBoxAdapter(child:_trendPanel()),
    SliverToBoxAdapter(child:_timelineHeading()),
    // FxCard is box-based. Compose the shared surface tokens around the
    // slivers so paging never requires an eagerly built list.
    DecoratedSliver(
      decoration:BoxDecoration(color:fxSurface(context),
        border:Border.all(color:fxBorder(context)),
        borderRadius:BorderRadius.circular(SlowlightRadius.lg)),
      sliver:SliverPadding(padding:const EdgeInsets.all(SlowlightSpacing.md),
        sliver:SliverMainAxisGroup(slivers:[
          SliverToBoxAdapter(child:_filters()),
          SliverList(delegate:SliverChildBuilderDelegate((context,index)=>_row(index),
            childCount:_rows.length)),
          SliverToBoxAdapter(child:_timelineFooter()),
        ]))),
  ];

  @override
  Widget build(BuildContext context){
    return Padding(
      padding:EdgeInsets.symmetric(horizontal:SlowlightPageInsets.horizontal(context)),
      child:Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:_workspaceMaxWidth),
        child:LayoutBuilder(builder:(context,box){
          final scale=MediaQuery.textScalerOf(context).scale(1);
          final wide=!SlowlightPlatformDensity.usesMobileTouchTargets&&
            box.maxWidth>_twoColumnWidth+(scale-1).clamp(0.0,1.0)*180&&
            box.maxHeight>=480+scale*100+(_period==ReviewPeriod.custom?112:0);
          if(wide){
            if(!_desktopFactsMode){
              if(!_letterPeriodInitialized&&_period==ReviewPeriod.today){
                _letterPeriodInitialized=true;
                WidgetsBinding.instance.addPostFrameCallback((_){
                  if(mounted&&!_desktopFactsMode&&_period==ReviewPeriod.today){
                    _syncLetterPeriod(false);
                  }
                });
              }
              return FxRefresh(
                onRefresh:()=>_reload(),
                child:SingleChildScrollView(
                  physics:const AlwaysScrollableScrollPhysics(),
                  padding:const EdgeInsets.fromLTRB(24,28,24,56),
                  child:Center(
                    child:ConstrainedBox(
                      constraints:const BoxConstraints(maxWidth:920),
                      child:Column(
                        crossAxisAlignment:CrossAxisAlignment.stretch,
                        children:[
                          ReviewLetterPanel(
                            overview:_overview,
                            onMutated:widget.onRecordsChanged,
                            onModeChanged:_syncLetterPeriod,
                          ),
                          const SizedBox(height:SlowlightSpacing.xl),
                          Align(
                            alignment:Alignment.centerLeft,
                            child:FxButton(
                              key:const ValueKey('review.toggle.facts'),
                              label:'查看六周期事实明细',
                              icon:LucideIcons.calendarRange,
                              size:FxButtonSize.sm,
                              variant:FxButtonVariant.ghost,
                              onPressed:()=>setState(()=>_desktopFactsMode=true),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }
            return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
              const SizedBox(height:SlowlightSpacing.xl),
              Row(children:[
                Expanded(child:_header()),
                const SizedBox(width:SlowlightSpacing.md),
                FxButton(
                  key:const ValueKey('review.toggle.letter'),
                  label:'回到每周的信',
                  icon:LucideIcons.mail,
                  size:FxButtonSize.sm,
                  variant:FxButtonVariant.outline,
                  onPressed:()=>setState(()=>_desktopFactsMode=false),
                ),
              ]),
              const SizedBox(height:SlowlightSpacing.xl),_overviewPanel(),
              const SizedBox(height:SlowlightSpacing.xl),
              Expanded(child:Row(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Expanded(flex:box.maxWidth>_overviewWideWidth?7:6,child:FxRefresh(onRefresh:()=>_reload(),child:CustomScrollView(
                  controller:_scroll,physics:const AlwaysScrollableScrollPhysics(),
                  slivers:_timelineSlivers()))),
                const SizedBox(width:SlowlightSpacing.xxxl),
                Expanded(flex:box.maxWidth>_overviewWideWidth?4:5,child:SingleChildScrollView(child:_related())),
              ])),
            ]);
          }
          return FxRefresh(onRefresh:()=>_reload(),child:CustomScrollView(
            controller:_scroll,physics:const AlwaysScrollableScrollPhysics(),
            slivers:[
              SliverToBoxAdapter(child:Padding(padding:const EdgeInsets.only(
                top:SlowlightSpacing.xl,bottom:SlowlightSpacing.md),child:_header())),
              SliverToBoxAdapter(child:ReviewLetterPanel(
                overview:_overview,
                onMutated:widget.onRecordsChanged,
              )),
              SliverToBoxAdapter(child:_overviewPanel()),
              const SliverToBoxAdapter(child:SizedBox(height:SlowlightSpacing.xl)),
              if(_period==ReviewPeriod.today)SliverToBoxAdapter(child:_dailyQuestionsPanel()),
              ..._timelineSlivers(),
              SliverToBoxAdapter(child:Padding(padding:const EdgeInsets.symmetric(
                vertical:SlowlightSpacing.xl),child:_related(includeQuestions:false))),
            ],
          ));
        }))),
    );
  }
}
