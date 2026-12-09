import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/observation_tag.dart';
import '../models/record_draft.dart';
import '../repositories/cloud_record_intent_store.dart';
import '../repositories/record_repository.dart';
import '../repositories/task_repository.dart';
import '../repositories/habit_repository.dart';
import '../services/data_mode_manager.dart';
import '../ui/fx.dart';
import 'record_configuration_dialog.dart';
import 'record_markdown_body.dart';
import 'tag_choice_field.dart';

enum QuickRecordChoice { observation, output, summary }

String recordKindLabel(RecordKind kind) => kind==RecordKind.output?'成果':'总结';

bool _mobile(BuildContext context) =>
    Theme.of(context).platform==TargetPlatform.android ||
    Theme.of(context).platform==TargetPlatform.iOS;

/// Feature-level entry points share the existing platform dialog/sheet,
/// not a new visual primitive or persistent navigation destination.
abstract final class RecordDialogs {
  static Future<QuickRecordChoice?> choose(BuildContext context) {
    Widget content(BuildContext ctx)=>Column(mainAxisSize:MainAxisSize.min,
      crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        for(final choice in QuickRecordChoice.values)
          FxListTile(
            density:FxListTileDensity.standard,
            title:switch(choice){
              QuickRecordChoice.observation=>'记录观察',
              QuickRecordChoice.output=>'记录成果',
              QuickRecordChoice.summary=>'记录总结',
            },
            leading:Icon(switch(choice){
              QuickRecordChoice.observation=>LucideIcons.penLine,
              QuickRecordChoice.output=>LucideIcons.bookOpen,
              QuickRecordChoice.summary=>LucideIcons.fileText,
            }),
            trailing:const Icon(LucideIcons.chevronRight),
            onTap:()=>Navigator.of(ctx).pop(choice)),
      ]);
    if(_mobile(context))return FxSheet.show<QuickRecordChoice>(
      context:context,showDragHandle:true,showCloseButton:false,
      fixedBody:true,builder:content,useSafeArea:true);
    return FxDialog.show<QuickRecordChoice>(context:context,title:'快速记录',
      fixedBody:true,child:Builder(builder:content));
  }

  static Future<bool> detail(BuildContext context,RecordKind kind,int id,
      {String? expectedScope}) async {
    final key=GlobalKey<_RecordDetailState>();
    Widget content()=>_RecordDetail(key:key,kind:kind,id:id,expectedScope:expectedScope);
    if(_mobile(context)){
      return await FxSheet.show<bool>(context:context,showDragHandle:true,
        showCloseButton:false,draggable:false,isDismissible:false,
        onDismissRequested:() async {key.currentState?._finish();},
        padding:EdgeInsets.zero,backgroundColor:fxSurface(context),
        shape:const RoundedRectangleBorder(borderRadius:BorderRadius.vertical(
          top:Radius.circular(SlowlightRadius.xl))),
        builder:(ctx)=>SafeArea(top:false,child:Padding(
          padding:const EdgeInsets.fromLTRB(SlowlightSpacing.xxxl,0,
            SlowlightSpacing.xxxl,SlowlightSpacing.xxxl),
          child:content())))==true;
    }
    return await FxDialog.raw<bool>(context:context,barrierDismissible:false,
      builder:(_)=>content())==true;
  }

  static Future<bool> edit(BuildContext context,RecordKind kind,
      {RecordRepository? repository,Map<String,Object?>? existing,String? day,
        ({String title,String body,String start,String end})? initialSummary,
        ValueChanged<int>? onSavedId}) async {
    assert(initialSummary==null||(kind==RecordKind.summary&&existing==null));
    final key=GlobalKey<_RecordEditorState>();
    final title=(existing==null?'记录':'编辑')+recordKindLabel(kind);
    Widget content()=>_RecordEditor(key:key,kind:kind,repository:repository,
      existing:existing,day:day,initialSummary:initialSummary,onSavedId:onSavedId);
    if(_mobile(context)){
      return await FxSheet.show<bool>(context:context,showDragHandle:true,
        showCloseButton:false,draggable:false,isDismissible:false,
        onDismissRequested:() async {await key.currentState?.requestClose();},
        padding:EdgeInsets.zero,backgroundColor:fxSurface(context),
        shape:const RoundedRectangleBorder(borderRadius:BorderRadius.vertical(
          top:Radius.circular(SlowlightRadius.xl))),
        builder:(ctx)=>SafeArea(top:false,child:Padding(
          padding:const EdgeInsets.fromLTRB(SlowlightSpacing.xxxl,0,
            SlowlightSpacing.xxxl,SlowlightSpacing.xxxl),
          child:ConstrainedBox(constraints:BoxConstraints(
            maxHeight:MediaQuery.sizeOf(ctx).height*.76),
            child:Column(mainAxisSize:MainAxisSize.min,
              crossAxisAlignment:CrossAxisAlignment.stretch,children:[
                Text(title,style:SlowlightTypography.cardTitle(ctx)),
                const SizedBox(height:SlowlightSpacing.md),
                Flexible(child:content()),
              ])))))==true;
    }
    return await FxDialog.raw<bool>(context:context,barrierDismissible:false,
      builder:(_)=>content())==true;
  }
}

class _RecordEditor extends StatefulWidget {
  const _RecordEditor({super.key,required this.kind,this.repository,this.existing,this.day,this.initialSummary,this.onSavedId});
  final RecordKind kind;
  final RecordRepository? repository;
  final Map<String,Object?>? existing;
  final String? day;
  final ({String title,String body,String start,String end})? initialSummary;
  final ValueChanged<int>? onSavedId;
  @override
  State<_RecordEditor> createState()=>_RecordEditorState();
}

class _RecordEditorState extends State<_RecordEditor>{
  late final _requestId=CloudRecordIntentStore.newRequestId();
  late final _title=TextEditingController(text:widget.initialSummary?.title??_old('title'));
  late final _body=TextEditingController(text:widget.initialSummary?.body??_old(_summary?'content_markdown':'description'));
  late final _url=TextEditingController(text:_old('source_url'));
  late final _note=TextEditingController(text:_old('local_note'));
  late final _defaultDay=widget.initialSummary?.start??widget.day??recordDay(DateTime.now());
  late String _start=widget.existing==null?_defaultDay:
      _old(_summary?'period_start':'occurred_date');
  late String _end=_summary?(widget.existing==null?(widget.initialSummary?.end??_start):_old('period_end')):'';
  late DateTime? _instant=DateTime.tryParse(_old('occurred_at'));
  late int? _type=widget.existing?['type_id'] as int?;
  late Set<int> _selected={..._originalTags};
  Set<int> get _originalTags=>
      ((widget.existing?['tag_ids'] as List?)??const []).cast<int>().toSet();
  RecordRepository? _repo;
  List<Map<String,Object?>> _types=[];
  List<ObservationTag> _tags=[];
  bool _loading=true,_loaded=false,_saving=false,_closing=false,_allowPop=false,_unknown=false,_changed=false,_conflict=false;
  String? _error;
  bool get _summary=>widget.kind==RecordKind.summary;
  bool get _external=>widget.existing?['source_id']!=null;
  String _old(String field)=>widget.existing?[field] as String? ?? '';
  bool get _enabled=>_loaded&&!_loading&&!_saving&&!_unknown&&!_conflict&&_repo!=null;
  bool get _dirty=>_title.text!=_old('title')||
    _body.text!=_old(_summary?'content_markdown':'description')||
    _url.text!=_old('source_url')||_note.text!=_old('local_note')||
    _type!=widget.existing?['type_id']||
    _start!=(widget.existing==null?_defaultDay:
      _old(_summary?'period_start':'occurred_date'))||
    (_summary&&_end!=(widget.existing==null?_defaultDay:_old('period_end')))||
    _instant!=DateTime.tryParse(_old('occurred_at'))||!setEquals(_selected,_originalTags);

  @override
  void initState(){super.initState();_load();}
  @override
  void dispose(){_title.dispose();_body.dispose();_url.dispose();_note.dispose();super.dispose();}

  Future<void> _load() async{
    setState((){_loading=true;_loaded=false;_error=null;});
    try{
      final repo=_repo??widget.repository??await RecordRepository.open();
      _repo=repo;
      if(!await repo.cacheInitialized())throw StateError('记录缓存尚未初始化');
      final types=await repo.listTypes(widget.kind);
      final tags=await repo.tagChoices();
      if(!mounted)return;
      setState((){_repo=repo;_types=types;_tags=tags;_loading=false;_loaded=true;});
    }catch(_){if(mounted)setState((){_loading=false;_error='类型或标签读取未确认，请重试。';});}
  }

  void _finish(bool changed){
    if(!mounted)return;
    setState(()=>_allowPop=true);
    WidgetsBinding.instance.addPostFrameCallback((_){
      if(mounted&&!FxDialog.finish<bool>(context,changed))setState(()=>_allowPop=false);
    });
  }

  Future<void> requestClose() async{
    if(_saving||_closing||_allowPop)return;
    if(!_dirty&&!_unknown){_finish(_changed);return;}
    _closing=true;
    try{
      final confirmed=await FxDialog.confirm(context:context,
        title:_unknown?'记录结果未确认':'放弃未保存的修改？',
        content:_unknown?'本次操作可能已保存在本机，请返回轨迹核对，不要重复创建。':'关闭后将丢失尚未保存的内容。',
        confirmText:_unknown?'返回核对':'放弃修改',
        destructive:!_unknown,draftDiscard:!_unknown);
      if(mounted&&confirmed==true)_finish(_unknown||_changed);
    }finally{_closing=false;}
  }

  Future<void> _pickDay() async{
    final current=DateTime.parse(_start);
    final now=DateTime.now();
    final chosen=await showFxDatePicker(context:context,initialDate:current,
      firstDate:current.year<2020?DateTime(current.year):DateTime(2020),
      lastDate:now);
    if(chosen==null||!mounted)return;
    setState((){
      _start=recordDay(chosen);
      if(_instant!=null){
        final old=_instant!.toLocal();
        _instant=DateTime(chosen.year,chosen.month,chosen.day,old.hour,old.minute,old.second,old.millisecond,old.microsecond);
      }
    });
  }

  Future<void> _pickRange() async{
    final start=DateTime.parse(_start);
    final end=DateTime.parse(_end);
    final earliest=start.isBefore(end)?start:end;
    final now=DateTime.now();
    final chosen=await showFxDateRangePicker(context:context,
      initialStart:start,initialEnd:end,
      firstDate:earliest.year<2020?DateTime(earliest.year):DateTime(2020),
      lastDate:DateTime(now.year+10,12,31));
    if(chosen==null||!mounted)return;
    setState((){
      _start=recordDay(chosen.start);
      _end=recordDay(chosen.end);
    });
  }

  Future<void> _pickTime() async{
    final time=await showFxTimePicker(context:context,
      initialTime:_instant==null?TimeOfDay.now():TimeOfDay.fromDateTime(_instant!.toLocal()));
    if(time==null||!mounted)return;
    final day=DateTime.parse(_start);
    setState(()=>_instant=DateTime(day.year,day.month,day.day,time.hour,time.minute));
  }

  Future<void> _save() async{
    if(!_enabled)return;
    final repo=_repo!;
    final draft=RecordDraft(typeId:_type??0,title:_title.text,
      description:_summary?'':_body.text,contentMarkdown:_summary?_body.text:'',
      occurredDate:_summary?'':_start,occurredAt:_summary?null:_instant,
      periodStart:_summary?_start:'',periodEnd:_summary?_end:'',
      sourceUrl:_url.text,localNote:_note.text,tagIds:_selected.toList());
    try{
      if(!_external)draft.validatedValues(widget.kind,DateTime.now());
      else{normalizeRecordTags(draft.tagIds);if(!validRecordText(draft.localNote,256*1024))invalidRecord();}
    }catch(_){setState(()=>_error='请检查标题、类型、日期、正文及链接格式。');return;}
    setState((){_saving=true;_error=null;});
    try{
      final old=widget.existing;
      final result=old==null
        ?await repo.createManual(widget.kind,_requestId,draft)
        :_external
          ?await repo.editSupplement(widget.kind,old['id'] as int,old['local_revision'] as int,
              note:draft.localNote,tagIds:draft.tagIds)
          :await repo.editManual(widget.kind,old['id'] as int,old['local_revision'] as int,draft);
      if(!mounted)return;
      FxNotice.success(context,result.queued?'已保存在本机，待同步':'记录已保存');
      widget.onSavedId?.call(result.localId);
      _finish(true);
    }on RecordException catch(e){
      if(mounted)setState((){
        _conflict=e.code==RecordFailure.conflict&&widget.existing!=null;
        _changed=_conflict;
        _error=_conflict?'记录版本已变化，请返回详情重新读取。':'记录未保存，请检查输入及类型、标签状态。';
      });
    }catch(_){
      if(mounted)setState((){_unknown=true;_error='保存结果未确认，输入已保留，请返回核对。';});
    }finally{if(mounted)setState(()=>_saving=false);}
  }

  @override
  Widget build(BuildContext context){
    final readOnly=_external||!_enabled;
    final options=_types.where((t)=>t['disabled_at']==null||t['id']==_type).toList();
    final hasType=options.any((t)=>t['id']==_type);
    final fields=Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      if(_loading)
        const Padding(padding:EdgeInsets.all(SlowlightSpacing.xl),child:Center(child:FxSpinner()))
      else if(!_loaded)
        FxButton(label:'重新读取',variant:FxButtonVariant.outline,onPressed:_load)
      else ...[
              if(_external)Text('来源字段只读；本地可补充标签、备注。',style:SlowlightTypography.caption(context)),
              FxInput(label:'标题',controller:_title,readOnly:readOnly,enabled:!_saving,autofocus:widget.existing==null),
              const SizedBox(height:SlowlightSpacing.md),
              FxFormField(label:'类型',child:FxSelect<int>(
                value:hasType?_type:null,enabled:!readOnly,
                placeholder:'选择类型',
                options:options.map((t)=>FxSelectOption(value:t['id'] as int,
                  label:(t['name'] as String)+(t['disabled_at']!=null?'（已停用）':''))).toList(),
                onChanged:(v)=>setState(()=>_type=v))),
              if(!_external&&options.isEmpty)
                FxButton(label:'配置'+recordKindLabel(widget.kind)+'类型',variant:FxButtonVariant.outline,
                  onPressed:_enabled?() async {
                    await RecordConfigurationDialog.show(context,widget.kind);
                    if(mounted)await _load();
                  }:null),
              const SizedBox(height:SlowlightSpacing.md),
              if(_summary)
                FxFormField(label:'所属日期范围',child:FxButton(
                  label:'$_start 至 $_end',expanded:true,
                  variant:FxButtonVariant.outline,icon:LucideIcons.calendarDays,
                  onPressed:readOnly?null:_pickRange))
              else ...[
                FxFormField(label:'发生日期',
                  child:FxButton(label:_start,variant:FxButtonVariant.outline,
                    icon:LucideIcons.calendarDays,onPressed:readOnly?null:_pickDay)),
                const SizedBox(height:SlowlightSpacing.md),
                FxFormField(label:'发生时间（选填）',child:Wrap(spacing:SlowlightSpacing.md,children:[
                  FxButton(label:_instant==null?'未指定':TimeOfDay.fromDateTime(_instant!.toLocal()).format(context),
                    variant:FxButtonVariant.outline,onPressed:readOnly?null:_pickTime),
                  if(_instant!=null)FxButton(label:'清除',variant:FxButtonVariant.ghost,
                    onPressed:readOnly?null:()=>setState(()=>_instant=null)),
                ])),
              ],
              const SizedBox(height:SlowlightSpacing.md),
              FxInput(label:_summary?'Markdown 正文':'描述',controller:_body,minLines:4,maxLines:10,
                readOnly:readOnly,enabled:!_saving),
              const SizedBox(height:SlowlightSpacing.md),
              FxInput(label:'原始链接（选填）',controller:_url,readOnly:readOnly,
                enabled:!_saving,keyboardType:TextInputType.url),
              const SizedBox(height:SlowlightSpacing.md),
              TagChoiceField(tags:_tags,selectedTagIds:_selected,enabled:_enabled,
                onMultipleChanged:(v)=>setState(()=>_selected=v)),
              const SizedBox(height:SlowlightSpacing.md),
              FxInput(label:'本地备注（选填）',controller:_note,minLines:2,maxLines:5,enabled:_enabled),
      ],
          if(_error!=null)Padding(padding:const EdgeInsets.symmetric(vertical:SlowlightSpacing.xs),
            child:Text(_error!,style:SlowlightTypography.caption(context).copyWith(color:Theme.of(context).colorScheme.error))),
    ]);
    final actions=FxDialogActions(actions:[
            FxButton(label:_unknown?'返回核对':'取消',variant:FxButtonVariant.outline,onPressed:_saving?null:requestClose),
            FxButton(label:_saving?'保存中…':'保存',onPressed:_enabled&&(_external||hasType)?_save:null),
          ]);
    return PopScope(canPop:_allowPop,onPopInvokedWithResult:(didPop,_){
      if(!didPop)FxDialog.requestDismiss(context,fromBack:true,onDismissRequested:requestClose);
    },child:_mobile(context)
      ? Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          Flexible(child:SingleChildScrollView(primary:false,child:fields)),
          const SizedBox(height:SlowlightSpacing.md),actions,
        ])
      : FxDialog.surface(context,
          title:(widget.existing==null?'记录':'编辑')+recordKindLabel(widget.kind),
          closeEnabled:!_saving&&!_allowPop,child:fields,footerBuilder:(_)=>actions));
  }
}

class _RecordDetail extends StatefulWidget {
  const _RecordDetail({super.key,required this.kind,required this.id,this.expectedScope});
  final RecordKind kind;
  final int id;
  final String? expectedScope;
  @override
  State<_RecordDetail> createState()=>_RecordDetailState();
}

class _RecordDetailState extends State<_RecordDetail>{
  RecordRepository? _repo;
  Map<String,Object?>? _row;
  List<Map<String,Object?>> _types=[],_sources=[];
  List<ObservationTag> _tags=[];
  Map<String,dynamic>? _pending;
  bool _loading=true,_busy=false,_changed=false,_allowPop=false,_unknown=false;
  String? _error;
  List<Map<String,Object?>> _links=const [];
  Map<(String,int),String> _linkNames=const {};
  bool _linksLoading=false;
  String? _linksError;
  late final int _generation;

  bool get _scopeCurrent=>mounted&&DataModeManager().generation==_generation;

  @override
  void initState(){super.initState();_generation=DataModeManager().generation;_load();}

  Future<void> _load() async{
    setState((){_loading=true;_error=null;});
    try{
      final repo=_repo??await RecordRepository.open();
      if(!_scopeCurrent||(widget.expectedScope!=null&&repo.scope!=widget.expectedScope)){
        throw StateError('记录所属账号已变化');
      }
      _repo=repo;
      final row=await repo.get(widget.kind,widget.id);
      final types=await repo.listTypes(widget.kind);
      final sources=await repo.listSources();
      final tags=await repo.tagChoices();
      final pending=await repo.pendingFor(widget.kind,widget.id);
      if(!mounted)return;
      if(!_scopeCurrent)throw StateError('记录所属账号已变化');
      setState((){_repo=repo;_row=row;_types=types;_sources=sources;
        _tags=tags;_pending=pending;_loading=false;});
      if(widget.kind==RecordKind.summary)await _loadLinks(repo);
    }on RecordException catch(e){
      if(!mounted)return;
      if(_changed&&e.code==RecordFailure.notFound){setState(()=>_busy=false);_finish();return;}
      setState((){_loading=false;_error='记录已不可用，请返回轨迹重新读取。';});
    }catch(_){if(mounted)setState((){_loading=false;_error='记录读取未确认，请重试。';});}
  }

  void _finish(){
    if(_busy||_allowPop)return;
    setState(()=>_allowPop=true);
    WidgetsBinding.instance.addPostFrameCallback((_){
      if(mounted&&!FxDialog.finish<bool>(context,_changed||_unknown))setState(()=>_allowPop=false);
    });
  }

  Future<void> _edit() async {
    if(!_writable)return;
    setState(()=>_busy=true);
    try{
      final changed=await RecordDialogs.edit(context,widget.kind,repository:_repo,existing:_row);
      if(!mounted)return;
      if(changed){_changed=true;await _load();}
    }finally{if(mounted)setState(()=>_busy=false);}
  }

  Future<void> _delete() async{
    if(!_writable)return;
    setState(()=>_busy=true);
    try{
      final confirmed=await FxDialog.confirm(context:context,title:'删除此记录？',
        content:'只删除 Slowlight 中的「${_row!['title']}」，不删除来源系统的数据。',
        confirmText:'确认删除',destructive:true);
      if(!mounted||confirmed!=true)return;
      final result=await _repo!.setDeleted(widget.kind,widget.id,
        localRevision:_row!['local_revision'] as int,
        sourceRevision:_row!['source_revision'] as int,deleted:true);
      if(!mounted)return;
      _changed=true;
      FxNotice.success(context,result.queued?'删除已保存在本机，待同步':'记录已删除');
      if(result.queued)await _load();
      else {setState(()=>_busy=false);_finish();}
    }on RecordException{
      if(mounted)setState(()=>_error='删除未完成，请重新读取记录版本。');
    }catch(_){
      if(mounted)setState((){_unknown=true;_error='删除结果未确认，请返回核对。';});
    }finally{if(mounted)setState(()=>_busy=false);}
  }

  bool get _writable=>_scopeCurrent&&!_loading&&!_busy&&!_unknown&&_error==null&&
      _row!=null&&_row!['sync_status']=='synced'&&_pending==null;
  Future<void> _loadLinks(RecordRepository repo) async {
    if(!_scopeCurrent)return;
    setState((){_linksLoading=true;_linksError=null;});
    try{
      final links=await repo.listLinks(widget.kind,widget.id);
      if(!_scopeCurrent)return;
      setState(()=>_links=links);
      final names=<(String,int),String>{};
      // Existing public IDs are server IDs in Cloud, SQLite IDs in Local.
      // Resolve labels in at most two existing repository reads.
      if(links.any((l)=>l['kind']=='task')){
        try{
          final tasks=await TaskRepository().getAll();
          for(final task in tasks){names[('task',task.id)]=task.title;}
        }catch(_){/* the relation is still known, only its display name is not */}
      }
      if(!_scopeCurrent)return;
      if(links.any((l)=>l['kind']=='habit')){
        try{
          final habits=await HabitRepository().getAll();
          for(final habit in habits){names[('habit',habit.id)]=habit.name;}
        }catch(_){}
      }
      if(_scopeCurrent)setState(()=>_linkNames=names);
    }catch(_){
      if(_scopeCurrent)setState(()=>_linksError='关联读取未确认，请重新核对。');
    }finally{
      if(mounted)setState(()=>_linksLoading=false);
    }
  }

  bool get _linksWritable=>_writable&&!_linksLoading&&_linksError==null;

  Future<void> _chooseLink(String kind) async {
    if(!_linksWritable)return;
    final row=_row!,repo=_repo!;
    final revision=row['local_revision'] as int;
    setState(()=>_busy=true);
    try{
      final excluded=_links.where((l)=>l['kind']==kind).map((l)=>l['id'] as int).toSet();
      final label=kind=='task'?'关联任务':'关联习惯';
      final picker=_RecordLinkPicker(kind:kind,generation:_generation,excluded:excluded);
      final selected=_mobile(context)
        ?await FxSheet.show<({int id,String name})>(context:context,
          title:Text(label),showDragHandle:true,fixedBody:true,builder:(_)=>picker)
        :await FxDialog.show<({int id,String name})>(context:context,
          title:label,width:SlowlightDialogWidth.quick,fixedBody:true,child:picker);
      if(selected==null||!_scopeCurrent)return;
      final result=await repo.setLink(widget.kind,widget.id,revision,kind,selected.id,
        attached:true,targetIsServer:!repo.isLocal);
      if(!_scopeCurrent)return;
      _changed=true;
      FxNotice.success(context,result.queued?'关联已提交，待同步核对':'关联已保存');
      await _load();
    }on RecordException {
      if(_scopeCurrent)setState(()=>_linksError='记录或关联目标已变化，请重新核对。');
    }catch(_){
      if(_scopeCurrent)setState(()=>_linksError='关联结果未确认，请先重新核对。');
    }finally{if(mounted)setState(()=>_busy=false);}
  }

  Future<void> _detachLink(Map<String,Object?> link) async {
    if(!_linksWritable)return;
    final repo=_repo!,revision=_row!['local_revision'] as int;
    setState(()=>_busy=true);
    try{
      final result=await repo.setLink(widget.kind,widget.id,revision,link['kind'] as String,
        link['id'] as int,attached:false,targetIsServer:!repo.isLocal);
      if(!_scopeCurrent)return;
      _changed=true;
      FxNotice.success(context,result.queued?'解除关联已提交，待同步核对':'已解除关联');
      await _load();
    }on RecordException {
      if(_scopeCurrent)setState(()=>_linksError='关联版本已变化，请重新核对。');
    }catch(_){
      if(_scopeCurrent)setState(()=>_linksError='解除结果未确认，请先重新核对。');
    }finally{if(mounted)setState(()=>_busy=false);}
  }

  Widget _summaryLinks(){
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      const FxSectionHeader(title:'关联任务与习惯'),
      if(_linksLoading)const FxSkeletonGroup(child:FxSkeleton(height:32))
      else if(_linksError!=null)...[
        Text(_linksError!,style:SlowlightTypography.caption(context)),
        Align(alignment:Alignment.centerLeft,child:FxButton(label:'重新核对关联',
          variant:FxButtonVariant.link,size:FxButtonSize.sm,onPressed:_busy||_loading?null:_load)),
      ]else if(_links.isEmpty)Text('尚未关联',style:SlowlightTypography.caption(context))
      else for(final link in _links)
        FxListTile(density:FxListTileDensity.compact,showDivider:true,
          title:_linkNames[(link['kind'] as String,link['id'] as int)]??
            '${switch(link['kind']){'task'=>'任务','habit'=>'习惯',_=>'专注'}} #${link['id']}',
          subtitle:link['available']==true
            ?(_linkNames.containsKey((link['kind'],link['id']))?'已关联':'名称待核对')
            :'目标已不可用',
          trailing:FxButton(label:'解除',size:FxButtonSize.sm,variant:FxButtonVariant.ghost,
            onPressed:_linksWritable?()=>_detachLink(link):null)),
      Wrap(spacing:SlowlightSpacing.md,runSpacing:SlowlightSpacing.xs,children:[
        FxButton(label:'关联任务',size:FxButtonSize.sm,variant:FxButtonVariant.outline,
          onPressed:_linksWritable?()=>_chooseLink('task'):null),
        FxButton(label:'关联习惯',size:FxButtonSize.sm,variant:FxButtonVariant.outline,
          onPressed:_linksWritable?()=>_chooseLink('habit'):null),
      ]),
      if(!_linksWritable&&_pending!=null)Text('当前记录有待核对的同步操作，确认后可继续关联。',
        style:SlowlightTypography.caption(context)),
    ]);
  }

  String _name(List<Map<String,Object?>> rows,Object? id,String fallback){
    for(final row in rows){if(row['id']==id)return row['name'] as String;}
    return fallback;
  }

  @override
  Widget build(BuildContext context){
    final row=_row;
    final summary=widget.kind==RecordKind.summary;
    final selected=((row?['tag_ids'] as List?)??const []).cast<int>().toSet();
    final source=row?['source_id'];
    final date=summary
      ?'${row?['period_start']??''} 至 ${row?['period_end']??''}'
      :'${row?['occurred_date']??''}';
    final url=row?['source_url'] as String? ?? '';
    final externalId=row?['external_id'] as String? ?? '';
    final body=row?[summary?'content_markdown':'description'] as String? ?? '';
    final note=row?['local_note'] as String? ?? '';
    final stamp=DateTime.tryParse(row?[summary?'recorded_at':'occurred_at'] as String? ?? '')?.toLocal();
    final fields=Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          if(_loading&&row==null)
            const Padding(padding:EdgeInsets.all(SlowlightSpacing.xl),child:Center(child:FxSpinner())),
          if(_error!=null)...[
            Text(_error!,style:SlowlightTypography.caption(context).copyWith(color:Theme.of(context).colorScheme.error)),
            if(!_unknown)FxButton(label:'重新读取',variant:FxButtonVariant.outline,onPressed:_busy||_loading?null:_load),
          ],
          if(row!=null&&_error==null)
            ...[
                Text(row['title'] as String,style:SlowlightTypography.cardTitle(context)),
                const SizedBox(height:SlowlightSpacing.xs),
                Text('${_name(_types,row['type_id'],'类型未确认')} · ${source==null?'手动记录':_name(_sources,source,'来源未确认')} · $date',
                  style:SlowlightTypography.caption(context)),
                if(stamp!=null)Text((summary?'记录于 ':'发生于 ')+recordDay(stamp)+' '+TimeOfDay.fromDateTime(stamp).format(context),
                  style:SlowlightTypography.caption(context)),
                if(row['sync_status']!='synced'||_pending!=null)...[
                  const SizedBox(height:SlowlightSpacing.md),
                  Text(switch(_pending?['state']){
                    'sent'=>'写入结果待核对',
                    'conflict'||'rejected'=>'存在待处理冲突，显示最后确认内容',
                    'acknowledged'=>'云端已确认，等待缓存核对',
                    _=>'已保存在本机，待同步',
                  },style:SlowlightTypography.secondary(context)),
                ],
                const SizedBox(height:SlowlightSpacing.xl),
                if(body.isNotEmpty)
                  if(summary) RecordMarkdownBody(data:body)
                  else SelectableText(body,style:SlowlightTypography.body(context))
                else Text('无描述',style:SlowlightTypography.caption(context)),
                if(summary)...[
                  const SizedBox(height:SlowlightSpacing.xl),
                  _summaryLinks(),
                ],
                if(selected.isNotEmpty)...[
                  const SizedBox(height:SlowlightSpacing.xl),
                  Text('标签',style:SlowlightTypography.componentFieldLabel(context)),
                  Wrap(spacing:SlowlightSpacing.xs,runSpacing:SlowlightSpacing.xs,
                    children:[for(final tag in _tags.where((t)=>selected.contains(t.id)))FxChip(label:tag.name)]),
                ],
                if(note.isNotEmpty)...[
                  const SizedBox(height:SlowlightSpacing.xl),
                  Text('本地备注',style:SlowlightTypography.componentFieldLabel(context)),
                  SelectableText(note,style:SlowlightTypography.body(context)),
                ],
                if(externalId.isNotEmpty||url.isNotEmpty)...[
                  const SizedBox(height:SlowlightSpacing.xl),
                  FxExpansionTile(title:const Text('来源信息'),children:[
                    if(externalId.isNotEmpty)SelectableText('外部 ID：$externalId'),
                    if(url.isNotEmpty)SelectableText(url),
                    if(url.isNotEmpty&&validRecordUrl(url))FxButton(label:'打开原始链接',
                      variant:FxButtonVariant.outline,onPressed:() async {
                        try{
                          if(!await launchUrl(Uri.parse(url),mode:LaunchMode.externalApplication)&&mounted){
                            FxNotice.warning(context,'无法打开原始链接');
                          }
                        }catch(_){if(mounted)FxNotice.warning(context,'无法打开原始链接');}
                      }),
                  ]),
                ],
            ],
    ]);
    final actions=FxDialogActions(
            leading:row==null?null:FxButton(label:'删除',icon:LucideIcons.trash2,variant:FxButtonVariant.ghost,onPressed:_writable?_delete:null),
            actions:[
              FxButton(label:'关闭',variant:FxButtonVariant.outline,onPressed:_busy?null:_finish),
              if(row!=null)FxButton(label:'编辑',icon:LucideIcons.pencil,onPressed:_writable?_edit:null),
            ]);
    return PopScope(canPop:_allowPop,onPopInvokedWithResult:(didPop,_){
      if(!didPop)FxDialog.requestDismiss(context,fromBack:true,onDismissRequested:() async{_finish();});
    },child:_mobile(context)
      ? ConstrainedBox(constraints:BoxConstraints(maxHeight:MediaQuery.sizeOf(context).height*.72),
          child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
            Text(recordKindLabel(widget.kind)+'详情',style:SlowlightTypography.cardTitle(context)),
            const SizedBox(height:SlowlightSpacing.md),
            Flexible(child:SingleChildScrollView(primary:false,child:fields)),
            const SizedBox(height:SlowlightSpacing.md),actions,
          ]))
      : FxDialog.surface(context,title:recordKindLabel(widget.kind)+'详情',
          closeEnabled:!_busy&&!_allowPop,child:fields,footerBuilder:(_)=>actions));
  }
}


/// Feature picker composed from existing Fx controls, not a second dialog system.
class _RecordLinkPicker extends StatefulWidget {
  const _RecordLinkPicker({required this.kind,required this.generation,required this.excluded});
  final String kind;
  final int generation;
  final Set<int> excluded;
  @override
  State<_RecordLinkPicker> createState()=>_RecordLinkPickerState();
}

class _RecordLinkPickerState extends State<_RecordLinkPicker>{
  final _query=TextEditingController();
  List<({int id,String name})> _matches=const [];
  bool _loading=false,_searched=false,_incomplete=false;
  String? _error;
  bool get _current=>mounted&&DataModeManager().generation==widget.generation;
  @override
  void dispose(){_query.dispose();super.dispose();}

  Future<void> _search() async {
    final term=_query.text.trim();
    if(!_current||term.isEmpty||_loading)return;
    setState((){_loading=true;_error=null;_matches=const [];_incomplete=false;_searched=true;});
    try{
      final List<({int id,String name})> values;
      var incomplete=false;
      if(widget.kind=='task'){
        final tasks=await TaskRepository().search(term);
        values=[for(final task in tasks)if(task.id>0)(id:task.id,name:task.title)];
      }else{
        final result=await HabitRepository().searchContent(term);
        values=[for(final habit in result.habits)if(habit.id>0)(id:habit.id,name:habit.name)];
        incomplete=!result.complete;
      }
      if(!_current)return;
      final ids=<int>{};
      final filtered=values.where((e)=>ids.add(e.id)).toList();
      setState((){_matches=filtered.take(20).toList();_incomplete=incomplete||filtered.length>20;});
    }catch(_){
      if(_current)setState(()=>_error='搜索未确认，请重试。');
    }finally{if(mounted)setState(()=>_loading=false);}
  }

  @override
  Widget build(BuildContext context){
    return Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      FxInput(controller:_query,placeholder:widget.kind=='task'?'搜索任务名称':'搜索习惯名称',
        maxLength:200,enabled:!_loading,onSubmitted:(_)=>_search()),
      const SizedBox(height:SlowlightSpacing.md),
      Align(alignment:Alignment.centerRight,child:ValueListenableBuilder<TextEditingValue>(
        valueListenable:_query,builder:(context,value,_)=>FxButton(label:_loading?'搜索中…':'搜索',
          size:FxButtonSize.sm,onPressed:!_current||_loading||value.text.trim().isEmpty?null:_search))),
      if(_loading)const FxSkeletonGroup(child:FxSkeleton(height:48))
      else if(_error!=null)Text(_error!,style:SlowlightTypography.caption(context))
      else if(_searched&&_matches.isEmpty)
        Text('没有可选的匹配项',style:SlowlightTypography.caption(context)),
      if(_incomplete)Text('仅展示部分匹配项，请缩小关键词范围。',style:SlowlightTypography.caption(context)),
      for(final item in _matches)FxListTile(title:item.name,density:FxListTileDensity.compact,
        subtitle:widget.excluded.contains(item.id)?'已关联':'#${item.id}',showDivider:true,
        enabled:_current&&!widget.excluded.contains(item.id),
        onTap:!_current||widget.excluded.contains(item.id)?null:()=>Navigator.of(context).pop(item)),
    ]);
  }
}
