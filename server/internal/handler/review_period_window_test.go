package handler

import (
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"

	"slowlight/internal/model"
	"github.com/gin-gonic/gin"
)

func TestReviewWindowCivilDST(t *testing.T) {
	loc,err:=time.LoadLocation("America/Los_Angeles")
	if err!=nil{t.Fatal(err)}
	for _,tc:=range []struct{from,until,start,end string; hours time.Duration}{
		{"2026-03-08","2026-03-09","2026-03-08T08:00:00Z","2026-03-09T07:00:00Z",23},
		{"2026-11-01","2026-11-02","2026-11-01T07:00:00Z","2026-11-02T08:00:00Z",25},
	}{
		a,b,ok:=validateReviewWindow(tc.from,tc.until,tc.start,tc.end,loc)
		if !ok||b.Sub(a)!=tc.hours*time.Hour{t.Fatalf("wrong civil range %+v %v %v",tc,a,b)}
		if _,_,ok:=validateReviewWindow(tc.from,tc.until,tc.start,a.Add(24*time.Hour).Format(time.RFC3339),loc);ok{
			t.Fatalf("accepted fixed elapsed-day boundary %+v",tc)
		}
	}
	for _,tc:=range [][2]string{{"2026-02-30","2026-03-01"},{"2026-03-02","2026-03-01"},{"2024-01-01","2025-01-02"},{"2026-03-01","2026-03-01"}}{
		if _,_,ok:=validateReviewWindow(tc[0],tc[1],tc[0]+"T00:00:00Z",tc[1]+"T00:00:00Z",time.UTC);ok{
			t.Fatalf("accepted invalid civil range %v",tc)
		}
	}
}

func TestReviewCoreCountsCanonicalAccountWindow(t *testing.T){
	db,h,account:=setupReviewTest(t)
	if err:=db.Model(&model.User{}).Where("id = ?",account).Update("timezone","UTC").Error;err!=nil{t.Fatal(err)}
	other:=createTestUser(t,db)
	start:=time.Date(2026,8,21,0,0,0,0,time.UTC)
	end:=start.AddDate(0,0,1)
	list:=createTestList(t,db,account,"review")
	task:=createTestTask(t,db,account,list.ID,"complete")
	if err:=db.Model(&task).Updates(map[string]interface{}{"is_completed":true,"completed_at":start,"output_level":"S"}).Error;err!=nil{t.Fatal(err)}
	outside:=createTestTask(t,db,account,list.ID,"outside")
	if err:=db.Model(&outside).Updates(map[string]interface{}{"is_completed":true,"completed_at":end}).Error;err!=nil{t.Fatal(err)}
	habit:=model.Habit{UserID:account,Name:"read",Frequency:"daily"}
	if err:=db.Create(&habit).Error;err!=nil{t.Fatal(err)}
	for _,key:=range []string{"a","b"}{
		row:=model.HabitLog{HabitID:habit.ID,Date:"2026-08-21",OccurrenceKey:&key,CreatedAt:end.AddDate(0,0,2)}
		if err:=db.Create(&row).Error;err!=nil{t.Fatal(err)}
	}
	boundary:=model.HabitLog{HabitID:habit.ID,Date:"2026-08-22",CreatedAt:start}
	if err:=db.Create(&boundary).Error;err!=nil{t.Fatal(err)}
	finish:=start.Add(2*time.Minute)
	for _,row:=range []model.WorkSession{
		{UserID:account,SessionType:"work",StartedAt:start,EndedAt:&finish,DurationSec:81},
		{UserID:account,SessionType:"work",StartedAt:start,EndedAt:&finish,DurationSec:0},
		{UserID:account,SessionType:"work",StartedAt:start,DurationSec:30},
		{UserID:account,SessionType:"work",StartedAt:start,EndedAt:&end,DurationSec:30},
		{UserID:account,SessionType:"break",StartedAt:start,EndedAt:&finish,DurationSec:60},
		{UserID:other.ID,SessionType:"work",StartedAt:start,EndedAt:&finish,DurationSec:80},
	}{
		if err:=db.Create(&row).Error;err!=nil{t.Fatal(err)}
	}
	for i:=0;i<45;i++{
		row:=model.Reflection{UserID:account,EntryType:"observation",Content:"o",CreatedAt:start}
		if err:=db.Create(&row).Error;err!=nil{t.Fatal(err)}
	}
	for _,row:=range []model.Reflection{
		{UserID:account,EntryType:"reflection",Content:"r",CreatedAt:start},
		{UserID:other.ID,EntryType:"observation",Content:"foreign",CreatedAt:start},
		{UserID:account,EntryType:"observation",Content:"outside",CreatedAt:end},
	}{
		if err:=db.Create(&row).Error;err!=nil{t.Fatal(err)}
	}
	deleted:=model.Reflection{UserID:account,EntryType:"observation",Content:"deleted",CreatedAt:start}
	if err:=db.Create(&deleted).Error;err!=nil{t.Fatal(err)}
	if err:=db.Delete(&deleted).Error;err!=nil{t.Fatal(err)}
	r:=newReviewRouter(h,account)
	q:=url.Values{"window_version":{"1"},"projection":{"core_counts"},"account_id":{fmt.Sprint(account)},
		"timezone":{"UTC"},"from_day":{"2026-08-21"},"until_day":{"2026-08-22"},
		"from_utc":{start.Format(time.RFC3339)},"until_utc":{end.Format(time.RFC3339)}}
	get:=func()*httptest.ResponseRecorder{
		w:=httptest.NewRecorder()
		r.ServeHTTP(w,httptest.NewRequest("GET","/review/today/timeline?"+q.Encode(),nil))
		return w
	}
	w:=get()
	var result struct{
		Version int `json:"window_version"`
		Account uint `json:"account_id"`
		Counts []reviewCoreCount `json:"core_counts"`
	}
	if w.Code!=200||json.Unmarshal(w.Body.Bytes(),&result)!=nil||result.Version!=1||result.Account!=account||len(result.Counts)!=5{
		t.Fatalf("core window %d %s",w.Code,w.Body.String())
	}
	want:=map[string]reviewCoreCount{
		"task_completed":{Kind:"task_completed",Count:1},
		"habit_checked":{Kind:"habit_checked",Count:2},
		"session_ended":{Kind:"session_ended",Count:1,DurationSeconds:81},
		"observation":{Kind:"observation",Count:45},
		"reflection":{Kind:"reflection",Count:1},
	}
	for _,row:=range result.Counts{
		if row!=want[row.Kind]{t.Fatalf("unexpected count %+v",row)}
		delete(want,row.Kind)
	}
	if len(want)!=0{t.Fatalf("missing kinds %+v",want)}
	trendQ:=cloneReviewQuery(q)
	trendQ.Set("projection","core_trend")
	trendQ.Set("bucket_days","1")
	trendQ.Set("from_day","2026-08-20")
	trendQ.Set("from_utc",start.AddDate(0,0,-1).Format(time.RFC3339))
	tw:=reviewTestRequest(r,trendQ)
	var trend struct{
		BucketDays int `json:"bucket_days"`
		Buckets []reviewTrendBucket `json:"buckets"`
	}
	if tw.Code!=200||json.Unmarshal(tw.Body.Bytes(),&trend)!=nil||trend.BucketDays!=1||len(trend.Buckets)!=2{
		t.Fatalf("trend %d %s",tw.Code,tw.Body.String())
	}
	if trend.Buckets[0]!=(reviewTrendBucket{FromDay:"2026-08-20",UntilDay:"2026-08-21"})||
		trend.Buckets[1]!=(reviewTrendBucket{FromDay:"2026-08-21",UntilDay:"2026-08-22",TaskCount:1,HabitCount:2,ObservationCount:45}){
		t.Fatalf("unexpected trend %+v",trend.Buckets)
	}
	trendQ.Set("bucket_days","0")
	if tw:=reviewTestRequest(r,trendQ);tw.Code!=400{t.Fatalf("invalid bucket %d",tw.Code)}
	trendQ.Set("bucket_days","1")
	trendQ.Set("account_id",fmt.Sprint(other.ID))
	if tw:=reviewTestRequest(r,trendQ);tw.Code!=403{t.Fatalf("foreign trend %d",tw.Code)}
	timeline:=reviewTestAllFacts(t,r,q,false,7)
	assertReviewFactCounts(t,timeline,result.Counts)
	for _,row:=range timeline {
		if row.Kind=="habit_checked"&&(row.EntityID!=habit.ID||row.OccurredAt!=nil){
			t.Fatalf("backfilled habit identity/time %+v",row)
		}
	}
	tag:=model.Tag{UserID:account,Name:"review tag"}
	foreignTag:=model.Tag{UserID:other.ID,Name:"review tag"}
	for _,row:=range []*model.Tag{&tag,&foreignTag}{if err:=db.Create(row).Error;err!=nil{t.Fatal(err)}}
	if err:=db.Create(&model.HabitTag{HabitID:habit.ID,TagID:tag.ID}).Error;err!=nil{t.Fatal(err)}
	filter:=cloneReviewQuery(q)
	filter.Set("kind","habit_checked")
	filter.Set("tag_id",fmt.Sprint(tag.ID))
	filtered:=reviewTestAllFacts(t,r,filter,false,1)
	if len(filtered)!=2{t.Fatalf("filtered habits %+v",filtered)}
	filter.Set("tag_id",fmt.Sprint(foreignTag.ID))
	filter.Set("projection","timeline");filter.Set("include_extended","0");filter.Set("limit","1")
	if w:=reviewTestRequest(r,filter);w.Code!=400{t.Fatalf("foreign tag %d",w.Code)}
	q.Set("account_id",fmt.Sprint(other.ID))
	if w:=get();w.Code!=403{t.Fatalf("foreign account %d",w.Code)}
	q.Set("account_id",fmt.Sprint(account))
	q.Set("timezone","Asia/Shanghai")
	if w:=get();w.Code!=409{t.Fatalf("wrong calendar %d",w.Code)}
	q.Set("timezone","UTC")
	q.Set("until_utc",end.Add(time.Hour).Format(time.RFC3339))
	if w:=get();w.Code!=400{t.Fatalf("wrong range %d",w.Code)}
}

func TestReviewExtendedCountsOverlapAndRestCoverage(t *testing.T) {
	db,h,account:=setupReviewTest(t)
	other:=createTestUser(t,db)
	if err:=db.Model(&model.User{}).Where("id = ?",account).Update("timezone","Asia/Shanghai").Error;err!=nil{t.Fatal(err)}
	start:=time.Date(2026,1,31,16,0,0,0,time.UTC)
	end:=time.Date(2026,2,28,16,0,0,0,time.UTC)
	for _,owner:=range []uint{account,other.ID}{
		ot:=model.RecordType{UserID:owner,Kind:"output",Name:"article"}
		st:=model.RecordType{UserID:owner,Kind:"summary",Name:"weekly"}
		if err:=db.Create(&ot).Error;err!=nil{t.Fatal(err)}
		if err:=db.Create(&st).Error;err!=nil{t.Fatal(err)}
		for _,day:=range []string{"2026-01-31","2026-02-01","2026-02-28","2026-03-01"}{
			row:=model.OutputRecord{UserID:owner,TypeID:ot.ID,Title:"output",OccurredDate:day}
			if err:=db.Create(&row).Error;err!=nil{t.Fatal(err)}
		}
		for _,span:=range [][2]string{
			{"2026-01-01","2026-01-31"},{"2026-01-31","2026-02-01"},
			{"2026-02-28","2026-03-01"},{"2026-03-01","2026-03-02"},
			{"2025-12-01","2026-03-31"},
		}{
			row:=model.SummaryRecord{UserID:owner,TypeID:st.ID,Title:"summary",
				ContentMarkdown:"body",PeriodStart:span[0],PeriodEnd:span[1],RecordedAt:end.Add(time.Hour)}
			if err:=db.Create(&row).Error;err!=nil{t.Fatal(err)}
		}
		deleted:=model.SummaryRecord{UserID:owner,TypeID:st.ID,Title:"deleted",ContentMarkdown:"body",
			PeriodStart:"2026-02-01",PeriodEnd:"2026-02-01",RecordedAt:end}
		if err:=db.Create(&deleted).Error;err!=nil{t.Fatal(err)}
		if err:=db.Delete(&deleted).Error;err!=nil{t.Fatal(err)}
		for i,rest:=range []struct{at time.Time; seconds,actual int}{
			{start,20,20},{end.Add(-time.Second),65,65},{end,30,30},
			{start.Add(-time.Second),40,40},{start.Add(time.Hour),10,15},
		}{
			row:=model.ReminderRestFact{UserID:owner,ClientKey:fmt.Sprintf("rest-%032x",i+1),
				DeviceID:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
				StartedAt:rest.at,EndedAt:rest.at.Add(time.Duration(rest.actual)*time.Second),DurationSeconds:rest.seconds}
			if err:=db.Create(&row).Error;err!=nil{t.Fatal(err)}
		}
	}
	if err:=db.Create(&model.ReminderSession{UserID:account,StartedAt:start,RestSeconds:999}).Error;err!=nil{t.Fatal(err)}
	r:=newReviewRouter(h,account)
	q:=url.Values{"window_version":{"1"},"projection":{"extended_counts"},"account_id":{fmt.Sprint(account)},
		"timezone":{"Asia/Shanghai"},"from_day":{"2026-02-01"},"until_day":{"2026-03-01"},
		"from_utc":{start.Format(time.RFC3339)},"until_utc":{end.Format(time.RFC3339)}}
	get:=func()*httptest.ResponseRecorder{
		w:=httptest.NewRecorder()
		r.ServeHTTP(w,httptest.NewRequest("GET","/review/today/timeline?"+q.Encode(),nil))
		return w
	}
	w:=get()
	var result struct {
		Counts []reviewCoreCount `json:"extended_counts"`
		RestCoverage string `json:"rest_coverage"`
		RestInvalidCount int `json:"rest_invalid_count"`
	}
	if w.Code!=200||json.Unmarshal(w.Body.Bytes(),&result)!=nil||len(result.Counts)!=3||
		result.RestCoverage!="verified_protocol_only"||result.RestInvalidCount!=1{
		t.Fatalf("extended window %d %s",w.Code,w.Body.String())
	}
	want:=map[string]reviewCoreCount{
		"output":{Kind:"output",Count:2},
		"summary":{Kind:"summary",Count:3},
		"rest":{Kind:"rest",Count:2,DurationSeconds:85},
	}
	for _,row:=range result.Counts{
		if row!=want[row.Kind]{t.Fatalf("unexpected extended count %+v",row)}
		delete(want,row.Kind)
	}
	if len(want)!=0{t.Fatalf("missing kinds %+v",want)}
	timeline:=reviewTestAllFacts(t,r,q,true,2)
	assertReviewFactCounts(t,timeline,result.Counts)
	for _,row:=range timeline {
		if row.Kind=="summary"&&(row.Day<"2026-02-01"||row.OccurredAt!=nil){t.Fatalf("summary anchor %+v",row)}
	}
	q.Set("account_id",fmt.Sprint(other.ID))
	if w:=get();w.Code!=403{t.Fatalf("foreign account %d",w.Code)}
}


func cloneReviewQuery(source url.Values) url.Values {
	result:=make(url.Values,len(source))
	for k,v:=range source {result[k]=append([]string(nil),v...)}
	return result
}

func reviewTestRequest(r *gin.Engine,q url.Values)*httptest.ResponseRecorder {
	w:=httptest.NewRecorder()
	r.ServeHTTP(w,httptest.NewRequest("GET","/review/today/timeline?"+q.Encode(),nil))
	return w
}

func reviewTestAllFacts(t *testing.T,r *gin.Engine,source url.Values,extended bool,limit int) []reviewFactRow {
	t.Helper()
	q:=cloneReviewQuery(source)
	q.Set("projection","timeline")
	q.Set("include_extended","0")
	if extended{q.Set("include_extended","1")}
	q.Set("limit",fmt.Sprint(limit))
	rows:=make([]reviewFactRow,0)
	seen:=make(map[string]bool)
	for page:=0;page<100;page++ {
		w:=reviewTestRequest(r,q)
		var response struct{
			Rows []reviewFactRow `json:"rows"`
			HasMore bool `json:"has_more"`
		}
		if w.Code!=200||json.Unmarshal(w.Body.Bytes(),&response)!=nil||len(response.Rows)>limit{
			t.Fatalf("timeline page %d %s",w.Code,w.Body.String())
		}
		for _,row:=range response.Rows {
			key:=fmt.Sprintf("%s:%d",row.Kind,row.FactID)
			if seen[key]{t.Fatalf("duplicate fact %s",key)}
			seen[key]=true
			if len(rows)>0 {
				last:=rows[len(rows)-1]
				if row.Day>last.Day||(row.Day==last.Day&&(row.SortAt>last.SortAt||
					(row.SortAt==last.SortAt&&(row.Kind>last.Kind||(row.Kind==last.Kind&&row.FactID>=last.FactID))))){
					t.Fatalf("wrong page order %+v %+v",last,row)
				}
			}
			rows=append(rows,row)
		}
		if !response.HasMore{return rows}
		if len(response.Rows)!=limit{t.Fatal("missing page cursor")}
		last:=response.Rows[len(response.Rows)-1]
		q.Set("before_day",last.Day);q.Set("before_time",last.SortAt)
		q.Set("before_kind",last.Kind);q.Set("before_id",fmt.Sprint(last.FactID))
	}
	t.Fatal("pagination did not terminate")
	return nil
}

func assertReviewFactCounts(t *testing.T,rows []reviewFactRow,counts []reviewCoreCount) {
	t.Helper()
	actual:=make(map[string]reviewCoreCount)
	for _,row:=range rows{
		count:=actual[row.Kind];count.Kind=row.Kind;count.Count++;count.DurationSeconds+=row.DurationSeconds
		actual[row.Kind]=count
	}
	for _,want:=range counts{
		got:=actual[want.Kind]
		if got.Count!=want.Count||got.DurationSeconds!=want.DurationSeconds{t.Fatalf("timeline/overview mismatch %+v %+v",want,got)}
		delete(actual,want.Kind)
	}
	if len(actual)!=0{t.Fatalf("unexpected timeline sources %+v",actual)}
}
