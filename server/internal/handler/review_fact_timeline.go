package handler

import (
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"slowlight/internal/model"

	"github.com/gin-gonic/gin"
)

const reviewPageMax = 40

// The same immutable rest validity predicate is used for overview counts
// and the timeline. Invalid facts never become a synthetic rest event.
const reviewRestValidSQL = `ended_at>started_at AND duration_seconds>0
	AND duration_seconds<=86400 AND ended_at-started_at<=interval '24 hours'
	AND floor(extract(epoch FROM ended_at-started_at))=duration_seconds`

var reviewFactKinds = map[string]bool{
	"task_completed":true,"habit_checked":true,"session_ended":true,
	"observation":true,"reflection":true,"output":false,"summary":false,"rest":false,
}

type reviewFactRow struct {
	Kind string `json:"kind"`
	FactID uint `json:"fact_id"`
	EntityID uint `json:"entity_id"`
	Day string `json:"day"`
	SourceDay string `json:"source_day"`
	PeriodEnd string `json:"period_end"`
	OccurredAt *time.Time `json:"occurred_at"`
	Title string `json:"title"`
	DurationSeconds int64 `json:"duration_seconds"`
	TypeName string `json:"type_name"`
	SourceName string `json:"source_name"`
	SortAt string `json:"sort_at"`
}

type reviewFactFilter struct {
	kind string
	tagID uint64
	extended bool
	limit int
	cursor []interface{}
}

// Parse filters before constructing SQL. Only hardcoded schema identifiers
// are interpolated; all user values remain bound parameters.
func parseReviewFactFilter(c *gin.Context,fromDay,untilDay string,loc *time.Location) (reviewFactFilter,bool) {
	var f reviewFactFilter
	q:=c.Request.URL.Query()
	f.kind=q.Get("kind")
	switch q.Get("include_extended") {
	case "1": f.extended=true
	case "0":
	default: return f,false
	}
	if f.kind!="" {
		native,ok:=reviewFactKinds[f.kind]
		if !ok||(!native&&!f.extended){return f,false}
	}
	var err error
	f.limit,err=strconv.Atoi(q.Get("limit"))
	if err!=nil||f.limit<1||f.limit>reviewPageMax{return f,false}
	if q.Has("tag_id") {
		f.tagID,err=strconv.ParseUint(q.Get("tag_id"),10,63)
		if err!=nil||f.tagID==0{return f,false}
	}
	if q.Has("before_day")||q.Has("before_time")||q.Has("before_kind")||q.Has("before_id") {
		if !q.Has("before_day")||!q.Has("before_time")||!q.Has("before_kind")||!q.Has("before_id"){return f,false}
		day,at,kind:=q.Get("before_day"),q.Get("before_time"),q.Get("before_kind")
		civil,e:=time.Parse("2006-01-02",day)
		id,e2:=strconv.ParseUint(q.Get("before_id"),10,63)
		native,ok:=reviewFactKinds[kind]
		if e!=nil||civil.Format("2006-01-02")!=day||day<fromDay||day>=untilDay||
			e2!=nil||id==0||!ok||(!native&&!f.extended)||(f.kind!=""&&kind!=f.kind){
			return f,false
		}
		if at!="" {
			const second="2006-01-02T15:04:05Z"
			instant,e:=time.Parse(second,at)
			if e!=nil||instant.Format(second)!=at||instant.In(loc).Format("2006-01-02")!=day||kind=="summary"{
				return f,false
			}
		}
		f.cursor=[]interface{}{day,at,kind,id}
	}
	return f,true
}

func reviewFactDay(instant string) string {
	return "to_char(("+instant+")::timestamptz AT TIME ZONE p.tz,'YYYY-MM-DD')"
}
func reviewFactTag(table,key,id string) string {
	return "(p.tag_id=0 OR EXISTS (SELECT 1 FROM "+table+" lk JOIN tags tg ON tg.id=lk.tag_id "+
		"WHERE lk."+key+"="+id+" AND lk.tag_id=p.tag_id AND tg.user_id=p.account_id AND tg.deleted_at IS NULL))"
}
func reviewFactSelect(kind,id,entity,day,sourceDay,end,instant,title,seconds,typeName,sourceName,from,where string) string {
	return fmt.Sprintf("SELECT '%s' AS kind,%s AS fact_id,%s AS entity_id,%s AS day,%s AS source_day,"+
		"%s AS period_end,(%s)::timestamptz AS occurred_at,%s AS title,%s AS duration_seconds,%s AS type_name,%s AS source_name "+
		"FROM %s CROSS JOIN params p WHERE %s",kind,id,entity,day,sourceDay,end,instant,title,seconds,typeName,sourceName,from,where)
}

func reviewFactTimelineSQL(f reviewFactFilter) string {
	taskDay,focusDay,reflectionDay:=reviewFactDay("r.completed_at"),reviewFactDay("r.ended_at"),reviewFactDay("r.created_at")
	branches:=make([]string,0,8)
	add:=func(kind,entity,day,sourceDay,end,instant,title,seconds,typeName,sourceName,from,where string) {
		if f.kind!=""&&f.kind!=kind{return}
		branches=append(branches,reviewFactSelect(kind,"r.id",entity,day,sourceDay,end,instant,title,seconds,typeName,sourceName,from,where))
	}
	add("task_completed","r.id",taskDay,taskDay,"''","r.completed_at","r.title","0::bigint","''","''","tasks r",
		"r.user_id=p.account_id AND r.deleted_at IS NULL AND r.is_completed=true AND r.completed_at>=p.start_utc AND r.completed_at<p.end_utc AND "+reviewFactTag("task_tags","task_id","r.id"))
	add("habit_checked","r.habit_id","r.date","r.date","''",
		"CASE WHEN "+reviewFactDay("r.occurred_at")+"=r.date THEN r.occurred_at END",
		"h.name","0::bigint","''","''","habit_logs r JOIN habits h ON h.id=r.habit_id",
		"h.user_id=p.account_id AND h.deleted_at IS NULL AND r.deleted_at IS NULL AND r.date>=p.from_day AND r.date<p.until_day AND "+reviewFactTag("habit_tags","habit_id","r.habit_id"))
	add("session_ended","r.id",focusDay,focusDay,"''","r.ended_at","''","r.duration_sec","''","''","work_sessions r",
		"r.user_id=p.account_id AND r.session_type='work' AND r.ended_at IS NOT NULL AND r.ended_at>=r.started_at AND r.duration_sec>0 AND r.ended_at>=p.start_utc AND r.ended_at<p.end_utc AND "+reviewFactTag("work_session_tags","work_session_id","r.id"))
	for _,kind:=range []string{"observation","reflection"} {
		add(kind,"r.id",reflectionDay,reflectionDay,"''","r.created_at","left(r.content,200)","0::bigint","''","''","reflections r",
			"r.user_id=p.account_id AND r.deleted_at IS NULL AND r.entry_type='"+kind+"' AND r.created_at>=p.start_utc AND r.created_at<p.end_utc AND "+reviewFactTag("reflection_tags","reflection_id","r.id"))
	}
	if f.extended {
		const metaJoin=" LEFT JOIN record_types t ON t.id=r.type_id AND t.user_id=r.user_id LEFT JOIN record_sources s ON s.id=r.source_id AND s.user_id=r.user_id"
		const typeName="coalesce(t.name,'类型未确认')"
		const sourceName="CASE WHEN r.source_id IS NULL THEN '手动记录' ELSE coalesce(s.name,'来源未确认') END"
		add("output","r.id","r.occurred_date","r.occurred_date","''",
			"CASE WHEN "+reviewFactDay("r.occurred_at")+"=r.occurred_date THEN r.occurred_at END",
			"r.title","0::bigint",typeName,sourceName,"output_records r"+metaJoin,
			"r.user_id=p.account_id AND r.deleted_at IS NULL AND r.occurred_date>=p.from_day AND r.occurred_date<p.until_day AND "+reviewFactTag("output_record_tags","record_id","r.id"))
		add("summary","r.id","greatest(r.period_start,p.from_day)","r.period_start","r.period_end","NULL::timestamptz",
			"r.title","0::bigint",typeName,sourceName,"summary_records r"+metaJoin,
			"r.user_id=p.account_id AND r.deleted_at IS NULL AND r.period_end>=p.from_day AND r.period_start<p.until_day AND "+reviewFactTag("summary_record_tags","record_id","r.id"))
		restDay:=reviewFactDay("r.started_at")
		add("rest","r.id",restDay,restDay,"''","r.started_at","''","r.duration_seconds","''","''","reminder_rest_facts r",
			"p.tag_id=0 AND r.user_id=p.account_id AND r.started_at>=p.start_utc AND r.started_at<p.end_utc AND ("+reviewRestValidSQL+")")
	}
	sql:="WITH params AS (SELECT ?::bigint AS account_id,?::text AS tz,?::text AS from_day,?::text AS until_day,?::timestamptz AS start_utc,?::timestamptz AS end_utc,?::bigint AS tag_id), facts AS ("+
		strings.Join(branches," UNION ALL ")+`), ordered AS (
		SELECT kind COLLATE "C" AS kind,fact_id,entity_id,day COLLATE "C" AS day,source_day,
		period_end,occurred_at,title,duration_seconds,type_name,source_name,
		coalesce(to_char(occurred_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),'') COLLATE "C" AS sort_at FROM facts)
		SELECT * FROM ordered WHERE 1=1 `
	if f.cursor!=nil {sql+="AND (day,sort_at,kind,fact_id)<(?,?,?,?) "}
	return sql+"ORDER BY day DESC,sort_at DESC,kind DESC,fact_id DESC LIMIT ?"
}

func (h *ReviewHandler) getReviewFactTimeline(c *gin.Context,account uint,timezone,fromDay,untilDay string,start,end time.Time,loc *time.Location) {
	f,ok:=parseReviewFactFilter(c,fromDay,untilDay,loc)
	if !ok {c.JSON(http.StatusBadRequest,gin.H{"code":"review_filter_invalid"});return}
	db:=h.DB.WithContext(c.Request.Context())
	if f.tagID!=0 {
		var n int64
		if err:=db.Model(&model.Tag{}).Where("user_id=? AND id=?",account,f.tagID).Count(&n).Error;err!=nil{
			c.JSON(http.StatusInternalServerError,gin.H{"code":"review_tag_unconfirmed"});return
		}
		if n!=1 {c.JSON(http.StatusBadRequest,gin.H{"code":"review_tag_not_found"});return}
	}
	args:=[]interface{}{account,timezone,fromDay,untilDay,start,end,f.tagID}
	args=append(args,f.cursor...)
	args=append(args,f.limit+1)
	rows:=make([]reviewFactRow,0,f.limit+1)
	if err:=db.Raw(reviewFactTimelineSQL(f),args...).Scan(&rows).Error;err!=nil {
		c.JSON(http.StatusInternalServerError,gin.H{"code":"review_timeline_unconfirmed"});return
	}
	more:=len(rows)>f.limit
	if more {rows=rows[:f.limit]}
	for i:=range rows {
		if rows[i].OccurredAt!=nil {utc:=rows[i].OccurredAt.UTC();rows[i].OccurredAt=&utc}
	}
	c.JSON(http.StatusOK,gin.H{"window_version":1,"projection":"timeline","account_id":account,
		"timezone":timezone,"from_day":fromDay,"until_day":untilDay,"from_utc":start,"until_utc":end,
		"include_extended":f.extended,"kind":f.kind,"tag_id":f.tagID,"rows":rows,"has_more":more})
}
