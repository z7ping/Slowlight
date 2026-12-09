import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/classification_visuals.dart';
import '../models/record_draft.dart';
import '../repositories/record_repository.dart';
import '../services/api/record_config_api.dart';
import '../ui/fx.dart';
import '../utils/color_utils.dart';

String recordConfigurationTitle(RecordKind? kind) => switch(kind) {
  RecordKind.output => '成果类型',
  RecordKind.summary => '总结类型',
  null => '数据来源',
};

/// The existing Data Management section owns the entry; this is a feature
/// dialog, not a new navigation destination or a second visual component set.
class RecordConfigurationDialog extends StatefulWidget {
  const RecordConfigurationDialog({super.key,required this.kind,this.desktopDialog=false});
  final RecordKind? kind;
  final bool desktopDialog;

  static Future<void> show(BuildContext context,RecordKind? kind) async {
    final mobile=Theme.of(context).platform==TargetPlatform.android||
      Theme.of(context).platform==TargetPlatform.iOS;
    if(mobile){
      await FxDialog.show<void>(context:context,title:recordConfigurationTitle(kind),
        showCloseButton:false,barrierDismissible:false,
        child:RecordConfigurationDialog(kind:kind));
    }else{
      await FxDialog.raw<void>(context:context,barrierDismissible:false,
        builder:(_)=>RecordConfigurationDialog(kind:kind,desktopDialog:true));
    }
  }

  @override
  State<RecordConfigurationDialog> createState()=>_RecordConfigurationDialogState();
}

class _RecordConfigurationDialogState extends State<RecordConfigurationDialog>{
  RecordRepository? _repo;
  List<Map<String,Object?>>? _rows;
  bool _loading=true,_editing=false;
  String? _error;
  int _readVersion=0;

  @override
  void initState(){super.initState();_load();}

  Future<void> _load({bool synchronize=false}) async {
    final version=++_readVersion;
    setState((){_loading=true;_error=null;});
    try{
      final repo=_repo??await RecordRepository.open();
      _repo=repo;
      final refreshed=!synchronize||repo.isLocal||await repo.sync();
      if(!await repo.cacheInitialized())throw StateError('记录缓存尚未初始化');
      final kind=widget.kind;
      final rows=kind==null?await repo.listSources():await repo.listTypes(kind);
      if(!mounted||version!=_readVersion)return;
      setState((){_rows=rows;_loading=false;
        if(!refreshed)_error='同步未全部确认，保留上次数据。';});
    }catch(_){
      if(!mounted||version!=_readVersion)return;
      setState((){_loading=false;_error='配置读取未确认，请重试。';});
    }
  }

  Future<void> _edit(Map<String,Object?>? row) async{
    final repo=_repo;
    if(repo==null||_loading||_editing)return;
    setState(()=>_editing=true);
    try{
      final changed=widget.desktopDialog
        ? await FxDialog.raw<bool>(context:context,barrierDismissible:false,
            builder:(_)=>_RecordConfigurationEditor(repo:repo,kind:widget.kind,row:row,desktopDialog:true))
        : await FxDialog.show<bool>(context:context,
            title:(row==null?'新增':'编辑')+recordConfigurationTitle(widget.kind),
            showCloseButton:false,barrierDismissible:false,
            child:_RecordConfigurationEditor(repo:repo,kind:widget.kind,row:row));
      if(!mounted)return;
      if(changed==true)await _load(synchronize:!repo.isLocal);
    }finally{if(mounted)setState(()=>_editing=false);}
  }

  @override
  Widget build(BuildContext context){
    final rows=_rows;
    final body=Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,
      children:[
        if(_loading&&rows==null)
          const Padding(padding:EdgeInsets.all(SlowlightSpacing.xl),
            child:FxSkeletonGroup(child:FxSkeletonList(kind:FxSkeletonRowKind.habit,count:2))),
        if(_error!=null) ...[
          Text(rows==null?_error!:'上次配置 · '+_error!,
            style:SlowlightTypography.caption(context).copyWith(color:Theme.of(context).colorScheme.error)),
          FxButton(label:_repo?.isLocal==false?'同步核对':'重新读取',variant:FxButtonVariant.outline,size:FxButtonSize.sm,
            onPressed:_loading?null:()=>_load(synchronize:true)),
        ],
        if(rows!=null&&rows.isEmpty&&_error==null&&!_loading)
          const FxEmptyState(icon:LucideIcons.layers,title:'暂无配置',
            padding:EdgeInsets.symmetric(vertical:SlowlightSpacing.xl)),
        if(rows!=null&&rows.isNotEmpty)
          ConstrainedBox(constraints:BoxConstraints(maxHeight:MediaQuery.sizeOf(context).height*.46),
            child:ListView.separated(shrinkWrap:true,itemCount:rows.length,
              separatorBuilder:(_,__)=>FxSeparator.horizontal(height:1),
              itemBuilder:(context,index){
                final row=rows[index];
                final disabled=row['disabled_at']!=null;
                final icon=row['icon'] as String? ?? '';
                final color=row['color'] as String? ?? '';
                return FxListTile(
                  density:FxListTileDensity.detailed,
                  title:row['name'] as String,
                  leading:icon.isEmpty?Icon(LucideIcons.layers,
                    color:color.isEmpty?null:ColorUtils.safeParse(color)):Text(icon),
                  subtitle:[if(disabled)'已停用' else '已启用',
                    if(widget.kind!=null)'排序 ${row['sort_order']}'].join(' · '),
                  trailing:const Icon(LucideIcons.chevronRight),
                  onTap:_loading||_editing||_error!=null?null:()=>_edit(row));
              })),
      ]);
    final actions=FxDialogActions(actions:[
      FxButton(label:'关闭',variant:FxButtonVariant.outline,
        onPressed:_editing?null:()=>FxDialog.requestDismiss(context)),
      FxButton(label:'新增',onPressed:_loading||_editing||_error!=null||rows==null?null:()=>_edit(null)),
    ]);
    return PopScope(
      canPop:!widget.desktopDialog&&!_editing,
      onPopInvokedWithResult:(didPop,_){
        if(!didPop&&widget.desktopDialog&&!_editing){
          FxDialog.requestDismiss(context,onDismissRequested:() async {
            if(!_editing)FxDialog.finish<void>(context);
          });
        }
      },
      child:widget.desktopDialog
      ? FxDialog.surface(context,title:recordConfigurationTitle(widget.kind),
          bodyOwnsScroll:true,closeEnabled:!_editing,child:body,footerBuilder:(_)=>actions)
      : Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,
          children:[body,const SizedBox(height:SlowlightSpacing.md),actions]));
  }
}

class _RecordConfigurationEditor extends StatefulWidget{
  const _RecordConfigurationEditor({required this.repo,required this.kind,required this.row,this.desktopDialog=false});
  final bool desktopDialog;
  final RecordRepository repo;
  final RecordKind? kind;
  final Map<String,Object?>? row;

  @override
  State<_RecordConfigurationEditor> createState()=>_RecordConfigurationEditorState();
}

class _RecordConfigurationEditorState extends State<_RecordConfigurationEditor>{
  late final _name=TextEditingController(text:widget.row?['name'] as String? ?? '');
  late final _order=TextEditingController(text:(widget.row?['sort_order']??0).toString());
  late String _icon=widget.row?['icon'] as String? ?? '';
  late String _color=widget.row?['color'] as String? ?? '';
  late bool _disabled=widget.row?['disabled_at']!=null;
  bool _saving=false,_unknown=false,_refreshRequired=false,_allowPop=false,_closing=false;
  String? _error;
  bool get _dirty=>_name.text!=(widget.row?['name']??'')||
    _order.text!=(widget.row?['sort_order']??0).toString()||
    _icon!=(widget.row?['icon']??'')||_color!=(widget.row?['color']??'')||
    _disabled!=(widget.row?['disabled_at']!=null);

  @override
  void dispose(){_name.dispose();_order.dispose();super.dispose();}

  void _finish(bool changed){
    if(!mounted)return;
    setState(()=>_allowPop=true);
    WidgetsBinding.instance.addPostFrameCallback((_){
      if(mounted&&!FxDialog.finish<bool>(context,changed))setState(()=>_allowPop=false);
    });
  }

  Future<void> _close() async{
    if(_saving||_closing)return;
    if(!_dirty&&!_unknown&&!_refreshRequired){_finish(false);return;}
    _closing=true;
    try{
      final confirmed=await FxDialog.confirm(context:context,
        title:_unknown?'配置结果未确认':_refreshRequired?'配置已变化':'放弃未保存的修改？',
        content:_unknown||_refreshRequired?'返回配置列表重新核对；本次未保存的输入将丢失。':'关闭后将丢失尚未保存的配置。',
        confirmText:_unknown||_refreshRequired?'返回核对':'放弃修改',
        destructive:!_unknown&&!_refreshRequired,draftDiscard:!_unknown&&!_refreshRequired);
      if(confirmed==true&&mounted)_finish(_unknown||_refreshRequired);
    }finally{_closing=false;}
  }

  Future<void> _save() async{
    if(_saving||_unknown||_refreshRequired)return;
    final order=int.tryParse(_order.text);
    String name;
    try{
      name=validateRecordName(_name.text);
      if(widget.kind!=null&&(order==null||order<0||order>2147483647))invalidRecord();
    }catch(_){setState(()=>_error='请输入有效名称（最多50字）及非负整数排序。');return;}
    setState((){_saving=true;_error=null;});
    try{
      final id=widget.row?['id'] as int? ?? 0;
      final revision=widget.row?['revision'] as int? ?? 0;
      final kind=widget.kind;
      final result=kind==null
          ?await widget.repo.saveSource(name:name,id:id,expected:revision,disabled:_disabled)
          :await widget.repo.saveType(kind:kind,name:name,id:id,expected:revision,
              icon:_icon,color:_color,sortOrder:order!,disabled:_disabled);
      if(!mounted)return;
      if(!result.cacheReady)FxNotice.warning(context,'云端已确认，缓存待同步');
      else FxNotice.success(context,'配置已保存');
      _finish(true);
    }on RecordConfigUnconfirmed{
      if(mounted)setState((){_unknown=true;_error='写入结果未确认。返回列表同步核对，禁止重复保存。';});
    }on RecordException catch(e){
      if(mounted)setState((){
        _refreshRequired=e.code==RecordFailure.conflict&&widget.row!=null;
        _error=e.code==RecordFailure.conflict
          ?'名称重复或版本已变化，请核对名称或返回列表重新读取。':'配置无效，请检查输入。';
      });
    }catch(_){
      if(mounted)setState(()=>_error='配置保存失败，输入已保留。');
    }finally{if(mounted)setState(()=>_saving=false);}
  }

  Widget _choice(String label,bool selected,VoidCallback action,{Color? color,String? semanticLabel})=>Semantics(
    label:semanticLabel,selected:selected,child:FxChip(
    label:label,onTap:_saving||_unknown||_refreshRequired?null:action,
    backgroundColor:selected?Theme.of(context).colorScheme.primary.withValues(alpha:.12):fxSubtleSurface(context),
    foregroundColor:color??(selected?Theme.of(context).colorScheme.primary:Theme.of(context).colorScheme.onSurfaceVariant),
    borderColor:selected?Theme.of(context).colorScheme.primary:Theme.of(context).colorScheme.outlineVariant,
    borderRadius:SlowlightRadius.pill));

  @override
  Widget build(BuildContext context){
    final enabled=!_saving&&!_unknown&&!_refreshRequired;
    final body=Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
                FxInput(label:'名称',controller:_name,enabled:enabled,autofocus:true),
                if(widget.kind!=null)...[
                  const SizedBox(height:SlowlightSpacing.md),
                  FxFormField(label:'图标',child:Wrap(spacing:SlowlightSpacing.xs,runSpacing:SlowlightSpacing.xs,children:[
                    _choice('默认',_icon.isEmpty,()=>setState(()=>_icon='')),
                    for(final icon in ClassificationVisuals.icons)
                      _choice(icon,_icon==icon,()=>setState(()=>_icon=icon)),
                  ])),
                  const SizedBox(height:SlowlightSpacing.md),
                  FxFormField(label:'颜色',child:Wrap(spacing:SlowlightSpacing.xs,runSpacing:SlowlightSpacing.xs,children:[
                    _choice('默认',_color.isEmpty,()=>setState(()=>_color='')),
                    for(final color in ClassificationVisuals.colors)
                      _choice('●',_color==color,()=>setState(()=>_color=color),color:ColorUtils.safeParse(color),semanticLabel:color),
                  ])),
                  const SizedBox(height:SlowlightSpacing.md),
                  FxInput(label:'排序（数值越小越靠前）',controller:_order,enabled:enabled,keyboardType:TextInputType.number),
                ],
                const SizedBox(height:SlowlightSpacing.md),
                FxFormField(label:'状态',child:FxSelect<bool>(
                  value:_disabled,enabled:enabled,
                  options:const [FxSelectOption(value:false,label:'启用'),FxSelectOption(value:true,label:'停用')],
                  onChanged:(v){if(v!=null)setState(()=>_disabled=v);})),
                Text('停用后保留历史记录，不自动解除关联。',style:SlowlightTypography.caption(context)),
                if(_error!=null)...[
                  const SizedBox(height:SlowlightSpacing.md),
                  Text(_error!,style:SlowlightTypography.caption(context).copyWith(color:Theme.of(context).colorScheme.error)),
                ],
    ]);
    final actions=FxDialogActions(actions:[
            FxButton(label:_unknown||_refreshRequired?'返回核对':'取消',variant:FxButtonVariant.outline,onPressed:_saving?null:_close),
            FxButton(label:_saving?'保存中…':'保存',onPressed:enabled?_save:null),
          ]);
    return PopScope(canPop:_allowPop,onPopInvokedWithResult:(didPop,_){
      if(!didPop)FxDialog.requestDismiss(context,fromBack:true,onDismissRequested:_close);
    },child:widget.desktopDialog
      ? FxDialog.surface(context,title:(widget.row==null?'新增':'编辑')+recordConfigurationTitle(widget.kind),
          closeEnabled:!_saving&&!_allowPop,child:body,footerBuilder:(_)=>actions)
      : Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          ConstrainedBox(constraints:BoxConstraints(maxHeight:MediaQuery.sizeOf(context).height*.48),
            child:SingleChildScrollView(primary:false,child:body)),
          const SizedBox(height:SlowlightSpacing.md),actions,
        ]));
  }
}
