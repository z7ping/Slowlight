import '../db/local_db.dart';
import '../db/local_product_core_schema.dart';
import '../models/actual_rest.dart';
import '../models/review_timeline.dart';
import '../utils/local_time_boundary.dart';

/// Read only a compact, bounded page from canonical tables. No body blobs,
/// BehaviorEvent duplicates or cache copy; Local rest candidates use exactly
/// the ActualRest validator used by the existing overview/reminder readers.
abstract final class LocalReviewTimeline {
  static Future<ReviewTimelinePage> load(ReviewTimelineSelection selection,{
    int limit=40,ReviewTimelineCursor? before,
  }) async {
    selection.validatePage(limit,before);
    if(selection.window.isCloud)throw StateError('本地事实不能使用云端范围');
    if(before==null)await LocalProductCoreSchema.ensureReady();
    final db=await LocalDb().database;
    final w=selection.window;
    final range=w.utcRange;
    final rows=await db.transaction((txn) async {
      if(selection.tagId!=null&&
          (await txn.query('tags',columns:['id'],where:'id=?',
              whereArgs:[selection.tagId],limit:1)).isEmpty) {
        throw StateError('标签已不存在，请重新选择');
      }
      return txn.rawQuery(_sql(selection,before),[
        w.firstDay,w.lastDay,w.untilDay,
        LocalTimeBoundary.sqliteSecondBoundary(range.localStart),
        LocalTimeBoundary.sqliteSecondBoundary(range.localEnd),selection.tagId??0,
        if(selection.kind!=null)selection.kind,
        if(before!=null)...[before.day,before.sortAt,before.kind,before.id],
        limit+1,
      ]);
    });
    final page=rows.take(limit).map((row) {
      if(row['kind']!='rest')return row;
      final fact=ActualRest.fromLocalRow({
        'id':row['fact_id'],'started_at':row['rest_started_local'],
        'ended_at':row['rest_ended_local'],'rest_started_utc':row['rest_started_utc'],
        'rest_ended_utc':row['rest_ended_utc'],'duration_seconds':row['duration_seconds'],
      });
      // A damaged legacy candidate is skipped, but the raw key still
      // advances. Never turn an invalid candidate into a fabricated event.
      final valid=fact!=null&&range.contains(fact.startedAt)&&
          w.dayOf(fact.startedAt)==row['day'];
      return {...row,'invalid_rest':!valid};
    }).toList(growable:false);
    return ReviewTimelinePage.fromRows(selection,page,limit:limit,
        hasMore:rows.length>limit,before:before,allowInvalidLocalRest:true);
  }

  // SQLite values are persisted UTC ISO8601 strings. Strip fractions only
  // for the sort key and civil-day conversion, not for the actual timestamp.
  static String _day(String instant)=>"date(substr($instant,1,19),'localtime')";
  static String _tag(String table,String key,String id)=>
      '(p.tag_id=0 OR EXISTS (SELECT 1 FROM $table lk JOIN tags tg ON tg.id=lk.tag_id '
      'WHERE lk.$key=$id AND lk.tag_id=p.tag_id))';

  static String _row(String kind,String id,String entity,String day,String sourceDay,
      String instant,String title,String seconds,String from,String where,
      {String end="''",String type="''",String source="''",bool rest=false}) =>
    "SELECT '$kind' AS kind,$id AS fact_id,$entity AS entity_id,"
    "$day AS day,$sourceDay AS source_day,$end AS period_end,"
    "$instant AS occurred_at,$title AS title,$seconds AS duration_seconds,"
    "$type AS type_name,$source AS source_name,"
    "${rest?'r.started_at':'NULL'} AS rest_started_local,"
    "${rest?'r.ended_at':'NULL'} AS rest_ended_local,"
    "${rest?'r.rest_started_utc':'NULL'} AS rest_started_utc,"
    "${rest?'r.rest_ended_utc':'NULL'} AS rest_ended_utc "
    "FROM $from CROSS JOIN params p WHERE $where";

  static String _sql(ReviewTimelineSelection selection,ReviewTimelineCursor? before) {
    final taskDay=_day('r.completed_at'),focusDay=_day('r.ended_at'),
        reflectionDay=_day('r.created_at');
    final restDay="coalesce(${_day('r.rest_started_utc')},substr(r.started_at,1,10))";
    final summaryDay='max(r.period_start,p.from_day)';
    final branches=<String>[
      _row('task_completed','r.id','r.id',taskDay,taskDay,'r.completed_at',
        'r.title','0','tasks r',
        'r.deleted_at IS NULL AND r.is_completed=1 AND r.completed_at>=p.start_utc '
        'AND r.completed_at<p.end_utc AND ${_tag('task_tags','task_id','r.id')}'),
      _row('habit_checked','r.id','r.habit_id','r.date','r.date',
        "CASE WHEN substr(r.occurred_at,-1)='Z' AND ${_day('r.occurred_at')}=r.date THEN r.occurred_at END",
        'h.name','0','habit_logs r JOIN habits h ON h.id=r.habit_id',
        'h.deleted_at IS NULL AND r.date>=p.from_day AND r.date<p.until_day '
        'AND ${_tag('habit_tags','habit_id','r.habit_id')}'),
      _row('session_ended','r.id','r.id',focusDay,focusDay,'r.ended_at',
        "''",'r.duration_sec','work_sessions r',
        "r.session_type='work' AND r.ended_at IS NOT NULL AND r.ended_at>=r.started_at "
        'AND r.duration_sec>0 AND r.ended_at>=p.start_utc AND r.ended_at<p.end_utc '
        'AND ${_tag('work_session_tags','work_session_id','r.id')}'),
      for(final kind in ['observation','reflection'])
        _row(kind,'r.id','r.id',reflectionDay,reflectionDay,'r.created_at',
          'substr(r.content,1,200)','0','reflections r',
          "r.deleted_at IS NULL AND r.entry_type='$kind' AND r.created_at>=p.start_utc "
          'AND r.created_at<p.end_utc AND ${_tag('reflection_tags','reflection_id','r.id')}'),
      _row('output','r.id','r.id','r.occurred_date','r.occurred_date',
        "CASE WHEN substr(r.occurred_at,-1)='Z' AND ${_day('r.occurred_at')}=r.occurred_date THEN r.occurred_at END",
        'r.title','0','output_records r LEFT JOIN record_types t ON t.id=r.type_id '
        'LEFT JOIN record_sources s ON s.id=r.source_id',
        'r.deleted_at IS NULL AND r.occurred_date BETWEEN p.from_day AND p.last_day '
        'AND ${_tag('output_record_tags','record_id','r.id')}',
        type:"coalesce(t.name,'类型未确认')",source:"CASE WHEN r.source_id IS NULL THEN '手动记录' ELSE coalesce(s.name,'来源未确认') END"),
      _row('summary','r.id','r.id',summaryDay,'r.period_start','NULL','r.title','0',
        'summary_records r LEFT JOIN record_types t ON t.id=r.type_id '
        'LEFT JOIN record_sources s ON s.id=r.source_id',
        'r.deleted_at IS NULL AND r.period_end>=p.from_day AND r.period_start<=p.last_day '
        'AND ${_tag('summary_record_tags','record_id','r.id')}',
        end:'r.period_end',type:"coalesce(t.name,'类型未确认')",
        source:"CASE WHEN r.source_id IS NULL THEN '手动记录' ELSE coalesce(s.name,'来源未确认') END"),
      _row('rest','r.id','r.id',restDay,restDay,'r.rest_started_utc',"''",
        'r.duration_seconds','reminder_sessions r',
        "p.tag_id=0 AND r.type='rest' AND r.ended_at IS NOT NULL AND r.skipped=0 "
        'AND r.duration_seconds>0 AND (r.rest_account_id IS NULL OR r.rest_account_id=0) '
        'AND ((r.rest_started_utc IS NOT NULL AND r.rest_started_utc>=p.start_utc '
        'AND r.rest_started_utc<p.end_utc) OR (r.rest_started_utc IS NULL '
        'AND r.started_at>=p.from_day AND r.started_at<p.until_day))',rest:true),
    ];
    final selected=selection.kind==null?branches:
        branches.where((sql)=>sql.startsWith("SELECT '${selection.kind}' AS kind,"));
    return 'WITH params AS (SELECT ? AS from_day,? AS last_day,? AS until_day,'
        '? AS start_utc,? AS end_utc,? AS tag_id), facts AS ('
        '${selected.join(' UNION ALL ')}), ordered AS ('
        "SELECT *, CASE WHEN occurred_at IS NULL THEN '' ELSE substr(occurred_at,1,19)||'Z' END AS sort_at FROM facts) "
        'SELECT * FROM ordered WHERE 1=1 '
        '${selection.kind==null?'':'AND kind=? '}'
        '${before==null?'':'AND (day,sort_at,kind,fact_id)<(?,?,?,?) '}'
        'ORDER BY day DESC,sort_at DESC,kind DESC,fact_id DESC LIMIT ?';
  }
}
