import 'review_core_facts.dart';
import 'review_overview.dart';
import 'review_window.dart';
import 'record_draft.dart';

/// A selection binds every page to exactly one period, filter and source
/// scope. Cloud IDs are server IDs, Local IDs are SQLite IDs.
class ReviewTimelineSelection {
  static const kinds = [...ReviewCoreFacts.kinds,'output','summary','rest'];
  static const maxPageSize=40;
  final ReviewWindow window;
  final String? kind;
  final int? tagId;
  final ReviewCoverage extendedCoverage;
  final int modeGeneration;

  ReviewTimelineSelection(this.window,{this.kind,this.tagId,
    required this.extendedCoverage,required this.modeGeneration}) {
    if((kind!=null&&!kinds.contains(kind))||(tagId!=null&&tagId!<=0)) {
      throw ArgumentError('Invalid review filter');
    }
    if(!window.isCloud&&extendedCoverage!=ReviewCoverage.confirmed) {
      throw ArgumentError('Local timeline must include local records');
    }
  }

  bool get includesExtended=>extendedCoverage==ReviewCoverage.confirmed||
      extendedCoverage==ReviewCoverage.protocolOnly;
  bool get includesNative=>kind==null||ReviewCoreFacts.kinds.contains(kind);
  bool get requestsExtended=>kind==null||!ReviewCoreFacts.kinds.contains(kind);
  ReviewCoverage coverageFor(String kind) {
    if(!kinds.contains(kind))throw ArgumentError.value(kind,'kind');
    if(ReviewCoreFacts.kinds.contains(kind))return ReviewCoverage.confirmed;
    if(!includesExtended)return extendedCoverage;
    return kind=='rest'&&window.isCloud?ReviewCoverage.protocolOnly:ReviewCoverage.confirmed;
  }
  String get scope=>window.isCloud?'cloud:${window.accountId}':'local';

  void validatePage(int limit,ReviewTimelineCursor? cursor) {
    if(limit<1||limit>maxPageSize||
        (cursor!=null&&!identical(cursor.selection,this))) {
      throw ArgumentError('Invalid review page or cursor scope');
    }
  }

  Map<String,String> query(int limit,ReviewTimelineCursor? cursor) {
    validatePage(limit,cursor);
    return {...window.queryFor('timeline'),
      'include_extended':includesExtended?'1':'0',
      'limit':limit.toString(),
      if(kind!=null)'kind':kind!,
      if(tagId!=null)'tag_id':tagId.toString(),
      if(cursor!=null)...{
        'before_day':cursor.day,'before_time':cursor.sortAt,
        'before_kind':cursor.kind,'before_id':cursor.id.toString(),
      },
    };
  }
}

/// The cursor is a raw scanned row, not a fabricated time. The second-level
/// UTC sort key is only for pagination; occurredAt retains actual precision.
class ReviewTimelineCursor {
  final ReviewTimelineSelection selection;
  final String day,sortAt,kind;
  final int id;

  ReviewTimelineCursor._(this.selection,this.day,this.sortAt,this.kind,this.id);

  static String secondKey(DateTime instant)=>
      '${instant.toUtc().toIso8601String().substring(0,19)}Z';

  factory ReviewTimelineCursor.fromRow(ReviewTimelineSelection selection,Map row) {
    final day=row['day'],time=row['sort_at'],kind=row['kind'],id=row['fact_id'];
    if(day is! String||!validRecordDay(day)||
        day.compareTo(selection.window.firstDay)<0||
        day.compareTo(selection.window.untilDay)>=0||
        time is! String||
        (time.isNotEmpty&&(!_validSecond(time)))||
        kind is! String||!ReviewTimelineSelection.kinds.contains(kind)||
        (selection.kind!=null&&kind!=selection.kind)||
        (!selection.includesExtended&&!ReviewCoreFacts.kinds.contains(kind))||
        id is! int||id<=0) {
      throw const FormatException('事实分页身份无效');
    }
    return ReviewTimelineCursor._(selection,day,time,kind,id);
  }

  static bool _validSecond(String value) {
    final date=DateTime.tryParse(value);
    return date!=null&&date.isUtc&&date.year>=1&&date.year<=9999&&
        secondKey(date)==value;
  }

  /// Negative means a comes before b in descending timeline order.
  static int compare(ReviewTimelineCursor a,ReviewTimelineCursor b) {
    final day=b.day.compareTo(a.day);
    if(day!=0)return day;
    final time=b.sortAt.compareTo(a.sortAt);
    if(time!=0)return time;
    final kind=b.kind.compareTo(a.kind);
    return kind!=0?kind:b.id.compareTo(a.id);
  }
}

class ReviewFact {
  final ReviewTimelineCursor key;
  final int entityId;
  final String title,sourceDay,periodEnd,typeName,sourceName;
  final DateTime? occurredAt;
  final int durationSeconds;

  ReviewFact._(this.key,this.entityId,this.title,this.sourceDay,
      this.periodEnd,this.typeName,this.sourceName,this.occurredAt,this.durationSeconds);

  String get kind=>key.kind;
  int get id=>key.id;
  String get day=>key.day;
  String get scope=>key.selection.scope;
  bool get serverIdentity=>key.selection.window.isCloud;
  String get identity=>'$scope:$kind:$id';
  DateTime? get calendarTime=>occurredAt==null?null:key.selection.window.calendarInstant(occurredAt!);

  factory ReviewFact.fromRow(ReviewTimelineSelection selection,Map row) {
    final key=ReviewTimelineCursor.fromRow(selection,row);
    final entity=row['entity_id'],title=row['title'],sourceDay=row['source_day'],
        end=row['period_end'],type=row['type_name'],source=row['source_name'],
        seconds=row['duration_seconds'],raw=row['occurred_at'];
    final instant=raw is String?DateTime.tryParse(raw):null;
    final w=selection.window;
    if(entity is! int||entity<=0||title is! String||
        sourceDay is! String||!validRecordDay(sourceDay)||
        end is! String||type is! String||source is! String||
        seconds is! int||seconds<0||
        ((key.kind=='session_ended'||key.kind=='rest')?seconds<=0:seconds!=0)||
        (key.kind!='habit_checked'&&entity!=key.id)||
        (raw!=null&&(instant==null||!instant.isUtc||
          w.dayOf(instant)!=key.day||ReviewTimelineCursor.secondKey(instant)!=key.sortAt))||
        (raw==null&&(key.sortAt.isNotEmpty||
          const ['task_completed','session_ended','observation','reflection'].contains(key.kind)||
          (w.isCloud&&key.kind=='rest')))||
        (key.kind=='summary'?
          (!validRecordDay(end)||end.compareTo(sourceDay)<0||
            end.compareTo(w.firstDay)<0||sourceDay.compareTo(w.untilDay)>=0||
            key.day!=(sourceDay.compareTo(w.firstDay)<0?w.firstDay:sourceDay)||raw!=null):
          (end.isNotEmpty||sourceDay!=key.day))) {
      throw const FormatException('事实记录身份、日期或时间无效');
    }
    return ReviewFact._(key,entity,title,sourceDay,end,type,source,instant,seconds);
  }
}

class ReviewTimelinePage {
  final ReviewTimelineSelection selection;
  final List<ReviewFact> items;
  final ReviewTimelineCursor? next;
  /// True if a raw local candidate was invalid and therefore excluded.
  /// Rest protocol-only coverage is still separately visible in the selection.
  final bool partial;
  ReviewTimelinePage._(this.selection,List<ReviewFact> items,this.next,this.partial)
      :items=List.unmodifiable(items);
  bool get hasMore=>next!=null;

  /// Local may skip a corrupt rest candidate while advancing the raw cursor.
  /// A page can be empty yet haveMore; consumers must not treat it as a
  /// confirmed empty result. Cloud must reject any invalid returned row.
  factory ReviewTimelinePage.fromRows(ReviewTimelineSelection selection,List raw,
      {required int limit,required bool hasMore,ReviewTimelineCursor? before,
      bool allowInvalidLocalRest=false}) {
    selection.validatePage(limit,before);
    if(raw.length>limit||(hasMore&&raw.length!=limit)) {
      throw const FormatException('事实分页长度无效');
    }
    final items=<ReviewFact>[];
    ReviewTimelineCursor? previous=before,last;
    var partial=false;
    final ids=<String>{};
    for(final value in raw) {
      if(value is! Map)throw const FormatException('事实分页条目无效');
      final key=ReviewTimelineCursor.fromRow(selection,value);
      if(previous!=null&&ReviewTimelineCursor.compare(previous,key)>=0) {
        throw const FormatException('事实分页顺序无效');
      }
      if(!ids.add('${key.kind}:${key.id}')) {
        throw const FormatException('事实分页身份重复');
      }
      previous=last=key;
      if(allowInvalidLocalRest&&key.kind=='rest'&&value['invalid_rest']==true) {
        partial=true;
        continue;
      }
      items.add(ReviewFact.fromRow(selection,value));
    }
    return ReviewTimelinePage._(selection,items,hasMore?last:null,partial);
  }

  factory ReviewTimelinePage.fromJson(ReviewTimelineSelection selection,
      Map<String,dynamic> json,{required int limit,ReviewTimelineCursor? before}) {
    ReviewCoreFacts.requireCloudEnvelope(selection.window,json,'timeline');
    final raw=json['rows'],hasMore=json['has_more'];
    if(raw is! List||hasMore is! bool||
        json['include_extended']!=selection.includesExtended||
        json['kind']!=(selection.kind??'')||
        json['tag_id']!=(selection.tagId??0)) {
      throw const FormatException('事实分页范围或筛选未确认');
    }
    return ReviewTimelinePage.fromRows(selection,raw,limit:limit,
        hasMore:hasMore,before:before);
  }
}
