package handler

import (
	"fmt"
	"testing"
	"time"
)

func todoDate(t *testing.T, s string, loc *time.Location) time.Time {
	t.Helper()
	d, err := time.ParseInLocation("2006-01-02", s, loc)
	if err != nil {
		t.Fatal(err)
	}
	return d
}
func todoRule(kind, unit, anchor, extra string) string {
	return fmt.Sprintf(`{"version":1,"kind":%q,"unit":%q,"every":1,"anchor_date":%q,"anchor_time":"08:00","reminder_mode":"off","reminder_time":"08:00"%s}`, kind, unit, anchor, extra)
}
func TestDailyTodoFixedDateSlots(t *testing.T) {
	loc := time.FixedZone("CST", 8*3600)
	for _, tc := range []struct {
		rule, from, end string
		want            []string
	}{
		{todoRule("interval", "day", "2026-12-04", ""), "2026-12-03", "2026-12-06", []string{"2026-12-04", "2026-12-05", "2026-12-06"}},
		{todoRule("specific", "week", "2026-12-01", `,"weekdays":[1,5]`), "2026-12-03", "2026-12-09", []string{"2026-12-04", "2026-12-07"}},
		{todoRule("interval", "month", "2026-01-31", ""), "2026-02-27", "2026-03-31", []string{"2026-02-28", "2026-03-31"}},
		{todoRule("specific", "month", "2026-01-01", `,"last_day":true,"month_days":[15]`), "2026-02-14", "2026-03-01", []string{"2026-02-15", "2026-02-28"}},
		{todoRule("interval", "year", "2024-02-29", ""), "2026-02-27", "2026-03-01", []string{"2026-02-28"}},
	} {
		from, end := todoDate(t, tc.from, loc), todoDate(t, tc.end, loc)
		src := dailyTodoSource{HabitID: 1, Rule: tc.rule, Title: "播客", DurationMin: 30}
		slots, err := dailyTodoSlots(src, from, end, from, false)
		if err != nil || len(slots) != len(tc.want) {
			t.Fatalf("%s: %+v %v", tc.rule, slots, err)
		}
		for i, s := range slots {
			if s.Date != tc.want[i] || s.Key.Occurrence != "day:"+tc.want[i] || s.PlannedTime != "08:00" || s.DurationMin != 30 || s.Completed || !s.HasPlan {
				t.Fatal(s)
			}
		}
	}
}
func TestDailyTodoCheckinAndUndo(t *testing.T) {
	d := todoDate(t, "2026-12-03", time.UTC)
	src := dailyTodoSource{HabitID: 7, Rule: todoRule("interval", "day", "2026-12-01", ""), Title: "旧名称", Logs: []dailyTodoLog{{ID: 9, Date: "2026-12-03", Key: "day:2026-12-03"}}}
	slots, err := dailyTodoSlots(src, d, d.AddDate(0, 0, 13), d, false)
	if err != nil || len(slots) != 14 || !slots[0].Completed || slots[1].Completed {
		t.Fatal(slots, err)
	}
	key := slots[0].Key
	src.Logs = nil
	src.Title = "新名称"
	slots, err = dailyTodoSlots(src, d, d, d, false)
	if err != nil || len(slots) != 1 || slots[0].Completed || slots[0].Key != key || slots[0].Title != "新名称" {
		t.Fatal(slots, err)
	}
}
func TestDailyTodoHistoricalFactsOnly(t *testing.T) {
	d := todoDate(t, "2026-12-03", time.UTC)
	src := dailyTodoSource{HabitID: 1, Title: "历史", Rule: "malformed", Multiple: true, DurationMin: 30, Logs: []dailyTodoLog{{ID: 3, Date: "2026-12-01", Key: "event:stable-one"}, {ID: 4, Date: "2026-12-01", Key: "event:stable-two"}, {ID: 5, Date: "2026-12-02", Key: "slot:20261202T080000Z"}}}
	slots, err := dailyTodoSlots(src, d.AddDate(0, 0, -7), d.AddDate(0, 0, -1), d, true)
	if err != nil || len(slots) != 3 || slots[2].Key.Occurrence != "slot:20261202T080000Z" {
		t.Fatal(slots, err)
	}
	for _, s := range slots {
		if !s.Completed || !s.Historical || s.PlannedTime != "" || s.DurationMin != 0 || s.HasPlan {
			t.Fatal(s)
		}
	}
	src.Logs = append(src.Logs, dailyTodoLog{ID: 6, Date: "2026-12-02"})
	if _, err := dailyTodoSlots(src, d.AddDate(0, 0, -7), d.AddDate(0, 0, -1), d, true); err == nil {
		t.Fatal("ambiguous legacy multi accepted")
	}
	if _, err := dailyTodoSlots(src, d.AddDate(0, 0, -1), d, d, true); err == nil {
		t.Fatal("history includes today")
	}
}
func TestDailyTodoRefusesAmbiguousSchedule(t *testing.T) {
	d := todoDate(t, "2026-12-03", time.UTC)
	for _, src := range []dailyTodoSource{
		{HabitID: 1, Title: "旧周", Frequency: "weekly", CreatedAt: d},
		{HabitID: 1, Title: "旧多次", Frequency: "daily", CreatedAt: d, Multiple: true},
		{HabitID: 1, Title: "无效", Rule: "null"},
		{HabitID: 1, Title: "冲突", Rule: todoRule("interval", "day", "2026-12-01", ""), Logs: []dailyTodoLog{{ID: 1, Date: "2026-12-03", Key: "off-schedule:2026-12-03"}}},
	} {
		if _, err := dailyTodoSlots(src, d, d, d, false); err == nil {
			t.Fatal("accepted", src)
		}
	}
}
func TestDailyTodoLegacyDaily(t *testing.T) {
	d := todoDate(t, "2026-12-03", time.UTC)
	src := dailyTodoSource{HabitID: 1, Title: "旧每日", Frequency: "daily", CreatedAt: d.AddDate(0, 0, -1), SpecificTime: "06:30", Logs: []dailyTodoLog{{ID: 3, Date: "2026-12-03"}}}
	slots, err := dailyTodoSlots(src, d, d.AddDate(0, 0, 1), d, false)
	if err != nil || len(slots) != 2 || !slots[0].Completed || slots[0].PlannedTime != "06:30" || slots[1].Completed {
		t.Fatal(slots, err)
	}
}

func TestDailyTodoHourSlotsAndPeriodFacts(t *testing.T){
	loc:=time.FixedZone("CST",8*3600)
	day:=todoDate(t,"2026-12-03",loc)
	rule:=todoRule("interval","hour","2026-12-02",`,"hour_mode":"window","window_start":"22:00","window_end":"02:00"`)
	src:=dailyTodoSource{HabitID:1,Title:"{name} {time}",HabitName:"复盘",TitleTemplate:true,Rule:rule,Logs:[]dailyTodoLog{{ID:1,Date:"2026-12-03",Key:"slot:20261202T160000Z"}}}
	slots,err:=dailyTodoSlots(src,day,day,day,false)
	if err!=nil||len(slots)!=5{t.Fatal(slots,err)}
	if slots[0].PlannedTime!="00:00"||!slots[0].Completed||slots[0].Title!="复盘 00:00"||slots[4].PlannedTime!="23:00"{t.Fatal(slots)}
	src=dailyTodoSource{HabitID:2,Title:"目标",Rule:todoRule("goal","week","2026-12-01",`,"target_count":3`),Logs:[]dailyTodoLog{{ID:2,Date:"2026-12-03",Key:"day:2026-12-03"}}}
	slots,err=dailyTodoSlots(src,day,day.AddDate(0,0,13),day,false)
	if err!=nil||len(slots)!=1||slots[0].HasPlan||!slots[0].Completed{t.Fatal(slots,err)}
}
