package handler

import (
	"fmt"
	"sort"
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
	Multiple                             bool
	Logs                                 []dailyTodoLog
}
type dailyTodoLog struct {
	ID        uint
	Date, Key string
}
type dailyTodoSlot struct {
	Key                      integration.DailyTodoKey
	Date, Title, PlannedTime string
	DurationMin              int
	Completed                bool
	Historical               bool
	HasPlan                  bool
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
		if rule != nil && (rule.Kind == "goal" || rule.Unit == "hour") {
			return nil, fmt.Errorf("周期目标或小时习惯暂不能生成确定日期的待办")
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
		if date.Before(from) || date.After(through) {
			continue
		}
		key := log.Key
		if key == "" {
			if src.Multiple {
				return nil, fmt.Errorf("每日 TODO 旧多次打卡缺少明确实例标识")
			}
			key = "day:" + log.Date
		}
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
		if !historical && key != "day:"+log.Date && key != habitOffScheduleKeyPrefix+log.Date {
			return nil, fmt.Errorf("每日 TODO 打卡与确定日期排期不兼容")
		}
		byKey[key] = dailyTodoSlot{Key: integration.DailyTodoKey{HabitID: src.HabitID, Occurrence: key}, Date: log.Date, Title: src.Title, Completed: true, Historical: historical}
	}
	if !historical {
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
			_, completed := byKey[key]
			byKey[key] = dailyTodoSlot{Key: integration.DailyTodoKey{HabitID: src.HabitID, Occurrence: key}, Date: date, Title: src.Title, PlannedTime: clock, DurationMin: src.DurationMin, Completed: completed, HasPlan: true}
		}
	}
	out := make([]dailyTodoSlot, 0, len(byKey))
	for _, slot := range byKey {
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
