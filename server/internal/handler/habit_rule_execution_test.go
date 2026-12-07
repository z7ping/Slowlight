package handler

import (
 "testing"
 "time"
)

func TestV3DailyGoalPeriod(t *testing.T) {
 loc:=time.FixedZone("CST",8*3600)
 rule:=&habitRuleExecution{Kind:"goal",Unit:"day",Every:1,TargetCount:1,
  AnchorDate:"2026-10-23",AnchorTime:"08:00",SameDayMultiple:true}
 for _,d:=range []int{23,24} {
  now:=time.Date(2026,10,d,9,0,0,0,loc)
  got,err:=habitRuleOccurrence(rule,now,now.Format("2006-01-02"),"event:daily-record-id","")
  if err!=nil||got.PeriodStart!=now.Format("2006-01-02")||
     got.PeriodEnd!=now.AddDate(0,0,1).Format("2006-01-02")||!got.SameDayMultiple {
   t.Fatalf("daily goal: %+v %v",got,err)
  }
 }
 rule.Every=2
 if _,err:=habitRuleOccurrence(rule,time.Date(2026,10,24,9,0,0,0,loc),"2026-10-24","event:daily-record-id","");err==nil{
  t.Fatal("daily goal must use one civil day")
 }
}

func TestV3OccurrenceAndGoalPeriods(t *testing.T) {
 loc := time.FixedZone("CST",8*3600)
 day := func(y int,m time.Month,d,h,min int)time.Time{return time.Date(y,m,d,h,min,0,0,loc)}
 rolling:=&habitRuleExecution{Kind:"interval",Unit:"hour",Every:2,
  AnchorDate:"2026-10-23",AnchorTime:"08:00",HourMode:"rolling"}
 a,err:=habitRuleOccurrence(rolling,day(2026,10,23,23,30),"2026-10-23","","")
 if err!=nil{t.Fatal(err)}
 b,err:=habitRuleOccurrence(rolling,day(2026,10,24,0,30),"2026-10-24","","")
 if err!=nil{t.Fatal(err)}
 if a.Key==b.Key{t.Fatal("hour key must change across midnight")}
 window:=&habitRuleExecution{Kind:"interval",Unit:"hour",Every:2,
  AnchorDate:"2026-10-23",AnchorTime:"08:00",HourMode:"window",
  WindowStart:"22:00",WindowEnd:"06:00"}
 first,err:=habitRuleOccurrence(window,day(2026,10,24,1,30),"2026-10-24","","")
 if err!=nil||first.Key==""{t.Fatalf("overnight slot %v %v",first,err)}
 if _,err:=habitRuleOccurrence(window,day(2026,10,24,12,0),"2026-10-24","","");err==nil{
  t.Fatal("must reject out-of-window check-in")
 }
 month:=&habitRuleExecution{Kind:"interval",Unit:"month",Every:1,
   AnchorDate:"2026-01-31",AnchorTime:"08:00"}
 if _,err:=habitRuleOccurrence(month,day(2026,3,28,12,0),"2026-03-28","","");err==nil{
  t.Fatal("monthly 31 must not drift to 28")
 }
 if _,err:=habitRuleOccurrence(month,day(2026,3,31,12,0),"2026-03-31","","");err!=nil{
  t.Fatal(err)
 }
 goal:=&habitRuleExecution{Kind:"goal",Unit:"week",Every:2,TargetCount:5,
   AnchorDate:"2026-10-23",AnchorTime:"08:00",SameDayMultiple:true}
 period,err:=habitRuleOccurrence(goal,day(2026,10,24,12,0),"2026-10-24","event:stable-test-id","")
 if err!=nil{t.Fatal(err)}
 if period.PeriodStart!="2026-10-19"||period.PeriodEnd!="2026-11-02"||period.Target!=5{
   t.Fatalf("wrong period %+v",period)
 }
 if _,err:=habitRuleOccurrence(goal,day(2026,10,24,12,0),"2026-10-24","","");err==nil{
  t.Fatal("same-day multi requires replay-stable key")
 }
}

func TestV3HourWindowDSTUsesElapsedSlotsWithinCivilEnd(t *testing.T) {
 loc, err := time.LoadLocation("America/Los_Angeles")
 if err != nil { t.Fatal(err) }
 window := &habitRuleExecution{
  Kind: "interval", Unit: "hour", Every: 2, AnchorDate: "2026-03-07",
  AnchorTime: "22:00", HourMode: "window",
  WindowStart: "22:00", WindowEnd: "06:00",
 }
 springDay := time.Date(2026,3,8,5,30,0,0,loc)
 got, err := habitRuleOccurrence(window,springDay,"2026-03-08","","")
 if err != nil { t.Fatal(err) }
 // 22:00 PST, 00:00 PST, 03:00 PDT, 05:00 PDT.
 expectedSlot := time.Date(2026,3,8,5,0,0,0,loc)
 expectedKey := "slot:"+expectedSlot.UTC().Format("20060102T150405Z")
 if got.Key != expectedKey {
  t.Fatalf("DST spring slot mismatch: got %s, want %s",got.Key,expectedKey)
 }
 afterWindow := time.Date(2026,3,8,7,0,0,0,loc)
 if _,err := habitRuleOccurrence(window,afterWindow,"2026-03-08","","");err==nil {
  t.Fatal("DST spring window must not accept time after civil end")
 }
 // Fall-back repeated 01:30 is two different real instants. They must
 // not collapse to one occurrence key.
 fall := &habitRuleExecution{
  Kind: "interval", Unit: "hour", Every: 1, AnchorDate: "2026-10-31",
  AnchorTime: "00:00", HourMode: "window",
  WindowStart: "00:00", WindowEnd: "04:00",
 }
 first := time.Date(2026,11,1,8,30,0,0,time.UTC).In(loc)
 second := time.Date(2026,11,1,9,30,0,0,time.UTC).In(loc)
 a, err := habitRuleOccurrence(fall,first,"2026-11-01","","")
 if err != nil { t.Fatal(err) }
 b, err := habitRuleOccurrence(fall,second,"2026-11-01","","")
 if err != nil { t.Fatal(err) }
 if a.Key == b.Key { t.Fatalf("repeated wall clock hour lost unique instant: %s",a.Key) }
}

func TestV3OffScheduleDateIsExplicit(t *testing.T) {
	now := time.Date(2026, 11, 14, 9, 0, 0, 0, time.UTC)
	for _, rule := range []*habitRuleExecution{
		{Kind: "interval", Unit: "day", Every: 3, AnchorDate: "2026-11-10"},
		{Kind: "specific", Unit: "week", Every: 1, AnchorDate: "2026-11-10", Weekdays: []int{1, 3, 5}},
	} {
		_, err := habitRuleOccurrence(rule, now, "2026-11-14", "", "2026-11-13")
		offSchedule, ok := err.(habitOffScheduleError)
		if !ok || offSchedule.date != "2026-11-14" {
			t.Fatalf("expected date-bound confirmation, got %v", err)
		}
		occurrence, err := habitRuleOccurrence(rule, now, "2026-11-14", "", "2026-11-14")
		if err != nil || occurrence.Key != "off-schedule:2026-11-14" || !occurrence.singleRecordDay() {
			t.Fatalf("confirmed off-schedule date: %+v (%v)", occurrence, err)
		}
	}
	hour := &habitRuleExecution{Kind: "interval", Unit: "hour", Every: 2,
		AnchorDate: "2026-11-10", HourMode: "window", WindowStart: "10:00", WindowEnd: "12:00"}
	if _, err := habitRuleOccurrence(hour, now, "2026-11-14", "", "2026-11-14"); err == nil {
		t.Fatal("date confirmation must preserve hourly window validation")
	}
}
