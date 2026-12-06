package handler

import (
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"

	"slowlight/internal/integration"
)

// dailyTodoSource is projected from an owned Habit and its active HabitLogs.
// Historical mode uses facts only, never today's rule to invent past plans.
type dailyTodoSource struct {
	HabitID                              uint
	Rule, Frequency, Title, SpecificTime string
	CreatedAt                            time.Time
	DurationMin                          int
	HabitName string
	TitleTemplate bool
	Multiple                             bool
	Logs                                 []dailyTodoLog
}
type dailyTodoLog struct {
	ID        uint
	Date, Key string
	OccurredAt *time.Time
	DurationMin int
}
type dailyTodoSlot struct {
	Key                      integration.DailyTodoKey
	Date, Title, PlannedTime string
	DurationMin              int
	Completed                bool
	Cancelled                bool
	RestoreConfirmed         bool
	Historical               bool
	HasPlan                  bool
	ActualTime string
	ActualDuration int
}

func dailyTodoSlots(src dailyTodoSource, from, through, today time.Time, historical bool) ([]dailyTodoSlot, error) {
	if src.HabitID == 0 || strings.TrimSpace(src.Title) == "" || from.Location() != today.Location() || through.Location() != today.Location() {
		return nil, fmt.Errorf("每日 TODO 习惯或时区无效")
	}
	from, through, today = habitCivilDay(from), habitCivilDay(through), habitCivilDay(today)
	if through.Before(from) || habitCivilDiff(through, from) >= 366 || (historical && !through.Before(today)) || (!historical && !from.Equal(today)) {
		return nil, fmt.Errorf("每日 TODO 历史补录与未来滚动窗口必须分开")
	}
	var rule *habitRuleExecution
	if !historical {
		raw := strings.TrimSpace(src.Rule)
		if raw != "" && raw != "{}" {
			var err error
			if _, err = validateHabitSchedule(raw); err != nil {
				return nil, err
			}
			rule, err = habitRuleFromJSON(raw)
			if err != nil {
				return nil, err
			}
		}
		if rule == nil && (src.Frequency != "daily" || src.Multiple || src.CreatedAt.IsZero()) {
			return nil, fmt.Errorf("旧习惯排期不明确，请先确认周期规则")
		}
		
		if src.DurationMin < 0 {
			return nil, fmt.Errorf("每日 TODO 计划时长无效")
		}
	}
	byKey := make(map[string]dailyTodoSlot)
	byDate := make(map[string]string)
	for _, log := range src.Logs {
		date, err := time.ParseInLocation("2006-01-02", log.Date, today.Location())
		if err != nil || date.Format("2006-01-02") != log.Date || date.After(today) {
			return nil, fmt.Errorf("每日 TODO 打卡日期无效")
		}
		key := log.Key
		if !strings.HasPrefix(key,"slot:") && (date.Before(from)||date.After(through)){continue}
		if key == "" {
			if src.Multiple || (rule != nil && rule.SameDayMultiple) {
				return nil, fmt.Errorf("每日 TODO 旧多次打卡缺少明确实例标识")
			}
			key = "day:" + log.Date
		}
		// Hourly identity uses the canonical scheduled slot, even if a
		// late check-in was recorded on the following civil day.
		slotClock := ""
		if strings.HasPrefix(key, "slot:") {
			slot, e := time.Parse("20060102T150405Z", strings.TrimPrefix(key, "slot:"))
			if e != nil || slot.After(today.AddDate(0,0,1)) {return nil,fmt.Errorf("每日 TODO 小时实例标识无效")}
			local := slot.In(today.Location())
			date = habitCivilDay(local)
			slotClock = local.Format("15:04")
		}
		if date.Before(from) || date.After(through) {continue}
		if strings.HasPrefix(key, "day:") || strings.HasPrefix(key, habitOffScheduleKeyPrefix) {
			if key != "day:"+log.Date && key != habitOffScheduleKeyPrefix+log.Date {
				return nil, fmt.Errorf("每日 TODO 打卡日期与实例标识冲突")
			}
			if byDate[log.Date] != "" {
				return nil, fmt.Errorf("每日 TODO 同日单次打卡存在冲突")
			}
			byDate[log.Date] = key
		}
		if _, exists := byKey[key]; exists {
			return nil, fmt.Errorf("每日 TODO 打卡实例重复")
		}
		if !historical && (rule==nil || (rule.Kind!="goal" && rule.Unit!="hour")) && key != "day:"+log.Date && key != habitOffScheduleKeyPrefix+log.Date {
			return nil, fmt.Errorf("每日 TODO 打卡与确定日期排期不兼容")
		}
		actualClock := slotClock
		if actualClock=="" && log.OccurredAt!=nil {actualClock=log.OccurredAt.In(today.Location()).Format("15:04")}
		byKey[key] = dailyTodoSlot{Key: integration.DailyTodoKey{HabitID: src.HabitID, Occurrence: key}, Date: date.Format("2006-01-02"), Title: src.Title, Completed: true, Historical: historical,ActualTime:actualClock,ActualDuration:log.DurationMin}
	}
	if !historical && rule!=nil && rule.Kind!="goal" && rule.Unit=="hour" {
		planned,err:=dailyTodoHourSlots(rule,from,through)
		if err!=nil{return nil,err}
		for _,at:=range planned{
			date:=at.Format("2006-01-02")
			key:="slot:"+at.UTC().Format("20060102T150405Z")
			actual,completed:=byKey[key]
			byKey[key]=dailyTodoSlot{Key:integration.DailyTodoKey{HabitID:src.HabitID,Occurrence:key},Date:date,Title:src.Title,PlannedTime:at.Format("15:04"),DurationMin:src.DurationMin,Completed:completed,HasPlan:true,ActualTime:actual.ActualTime,ActualDuration:actual.ActualDuration}
		}
	}
	// A period goal has no scheduled day: project actual check-ins only.
	if !historical && (rule==nil || rule.Kind!="goal"&&rule.Unit!="hour") {
		anchor := habitCivilDay(src.CreatedAt.In(today.Location()))
		if rule != nil {
			anchor, _ = time.ParseInLocation("2006-01-02", rule.AnchorDate, today.Location())
		}
		for d := from; !d.After(through); d = d.AddDate(0, 0, 1) {
			if d.Before(anchor) {
				continue
			}
			date := d.Format("2006-01-02")
			key, clock := "day:"+date, src.SpecificTime
			if rule != nil {
				occurrence, err := habitRuleOccurrence(rule, d, date, "", "")
				if _, off := err.(habitOffScheduleError); off {
					continue
				}
				if err != nil {
					return nil, err
				}
				key, clock = occurrence.Key, rule.AnchorTime
			}
			if clock != "" {
				if _, err := time.Parse("15:04", clock); err != nil || len(clock) != 5 {
					return nil, fmt.Errorf("每日 TODO 计划时间无效")
				}
			}
			if actual := byDate[date]; actual != "" && actual != key {
				return nil, fmt.Errorf("每日 TODO 已有打卡实例与当前排期冲突，需要确认")
			}
			actual, completed := byKey[key]
			byKey[key] = dailyTodoSlot{Key: integration.DailyTodoKey{HabitID: src.HabitID, Occurrence: key}, Date: date, Title: src.Title, PlannedTime: clock, DurationMin: src.DurationMin, Completed: completed, HasPlan: true, ActualTime:actual.ActualTime, ActualDuration:actual.ActualDuration}
		}
	}
	out := make([]dailyTodoSlot, 0, len(byKey))
	for _, slot := range byKey {
		title,err:=dailyTodoTitle(src,slot)
		if err!=nil{return nil,err}
		slot.Title=title
		out = append(out, slot)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Date != out[j].Date {
			return out[i].Date < out[j].Date
		}
		return out[i].Key.Occurrence < out[j].Key.Occurrence
	})
	return out, nil
}

// Enumerate the same elapsed-time slots used by the existing V3 execution
// policy. Every candidate is verified against habitRuleOccurrence; DST and
// overlapping overnight windows therefore use the existing canonical key.
func dailyTodoHourSlots(rule *habitRuleExecution,from,through time.Time)([]time.Time,error){
	if rule==nil||rule.Unit!="hour"||rule.Kind!="interval"||rule.Every<1||rule.Every>999{return nil,fmt.Errorf("每日 TODO 小时规则无效")}
	loc:=from.Location()
	anchor,err:=time.ParseInLocation("2006-01-02",rule.AnchorDate,loc);if err!=nil{return nil,err}
	limit:=through.AddDate(0,0,1)
	step:=time.Duration(rule.Every)*time.Hour
	seen:=map[string]bool{}
	var out []time.Time
	add:=func(at time.Time)error{
		if at.Before(from)||!at.Before(limit){return nil}
		date:=at.Format("2006-01-02")
		o,e:=habitRuleOccurrence(rule,at,date,"","")
		if e!=nil{return e}
		key:="slot:"+at.UTC().Format("20060102T150405Z")
		if o.Key==key&&!seen[key]{seen[key]=true;out=append(out,at)}
		return nil
	}
	if rule.HourMode=="rolling"{
		first:=habitClockDay(anchor,rule.AnchorTime)
		start:=first
		if start.Before(from){
			elapsed:=from.Sub(first)
			start=first.Add(elapsed/step*step)
			if start.Before(from){start=start.Add(step)}
			if start.Before(from){return nil,fmt.Errorf("每日 TODO 小时起算日超出可计算范围")}
		}
		for at:=start;at.Before(limit);at=at.Add(step){if e:=add(at);e!=nil{return nil,e}}
	}else if rule.HourMode=="window"{
		for day:=from.AddDate(0,0,-1);!day.After(through);day=day.AddDate(0,0,1){
			if day.Before(anchor){continue}
			begin,end:=habitClockDay(day,rule.WindowStart),habitClockDay(day,rule.WindowEnd)
			if !end.After(begin){end=end.AddDate(0,0,1)}
			for at:=begin;!at.After(end)&&at.Before(limit);at=at.Add(step){if e:=add(at);e!=nil{return nil,e}}
		}
	}else{return nil,fmt.Errorf("每日 TODO 小时循环方式无效")}
	sort.Slice(out,func(i,j int)bool{return out[i].Before(out[j])})
	return out,nil
}

// Empty mapping follows the habit name. Literal titles remain compatible;
// supported tokens refer to scheduled values or actual historical facts.
func dailyTodoTitle(src dailyTodoSource,slot dailyTodoSlot)(string,error){
	name:=src.HabitName
	if name==""{name=src.Title}
	title:=src.Title
	if strings.TrimSpace(title)==""{title=name}
	if src.HabitName!="" && !src.TitleTemplate{return name,nil}
	clock,duration:=slot.ActualTime,slot.ActualDuration
	if slot.HasPlan{clock,duration=slot.PlannedTime,slot.DurationMin}
	if strings.Contains(title,"{time}")&&clock==""{return "",fmt.Errorf("每日 TODO 标题规则需要明确的时间，当前实例没有时间")}
	title=strings.NewReplacer("{name}",name,"{time}",clock,"{duration}",strconv.Itoa(duration)).Replace(title)
	if strings.TrimSpace(title)==""||len([]rune(title))>500{return "",fmt.Errorf("每日 TODO 标题规则结果无效")}
	return title,nil
}
