package handler

import (
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"

	"slowlight/internal/model"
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
	q.Set("account_id",fmt.Sprint(other.ID))
	if w:=get();w.Code!=403{t.Fatalf("foreign account %d",w.Code)}
	q.Set("account_id",fmt.Sprint(account))
	q.Set("timezone","Asia/Shanghai")
	if w:=get();w.Code!=409{t.Fatalf("wrong calendar %d",w.Code)}
	q.Set("timezone","UTC")
	q.Set("until_utc",end.Add(time.Hour).Format(time.RFC3339))
	if w:=get();w.Code!=400{t.Fatalf("wrong range %d",w.Code)}
}
