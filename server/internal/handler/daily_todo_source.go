package handler

import (
	"database/sql"
	"fmt"
	"strings"
	"time"

	"gorm.io/gorm"
	"slowlight/internal/model"
)

// dailyTodoHabitSelection is the enabled subset for the selected target.
// An empty title follows the current Habit.Name; a non-empty title is an
// explicitly configured remote title. Neither is used as an occurrence key.
type dailyTodoHabitSelection struct {
	HabitID uint
	Title   string
}

// loadDailyTodoSlots reads owned, live habits and their active logs from one
// database snapshot. No remote call or local mutation occurs here.
// The caller supplies the clock; dates are always interpreted in the account zone.
func loadDailyTodoSlots(db *gorm.DB, userID uint, selected []dailyTodoHabitSelection, fromDate, throughDate string, now time.Time, historical bool) ([]dailyTodoSlot, error) {
	if db == nil || userID == 0 || now.IsZero() || len(selected) == 0 {
		return nil, fmt.Errorf("每日 TODO 账号或启用习惯未确认")
	}
	ids := make([]uint, 0, len(selected))
	titles := make(map[uint]string)
	for _, item := range selected {
		if _, exists := titles[item.HabitID]; item.HabitID == 0 || exists {
			return nil, fmt.Errorf("每日 TODO 启用习惯无效或重复")
		}
		ids = append(ids, item.HabitID)
		titles[item.HabitID] = strings.TrimSpace(item.Title)
	}
	var slots []dailyTodoSlot
	err := db.Transaction(func(tx *gorm.DB) error {
		var user model.User
		if err := tx.Select("timezone").First(&user, userID).Error; err != nil {
			return fmt.Errorf("每日 TODO 无法读取账号时区")
		}
		loc := model.UserLocation(user.Timezone)
		today := habitCivilDay(now.In(loc))
		from, through := today, today.AddDate(0, 0, 13)
		if historical || fromDate != "" || throughDate != "" {
			var err error
			from, err = time.ParseInLocation("2006-01-02", fromDate, loc)
			if err != nil || from.Format("2006-01-02") != fromDate {
				return fmt.Errorf("每日 TODO 开始日期无效")
			}
			through, err = time.ParseInLocation("2006-01-02", throughDate, loc)
			if err != nil || through.Format("2006-01-02") != throughDate {
				return fmt.Errorf("每日 TODO 结束日期无效")
			}
		}
		if through.Before(from) || habitCivilDiff(through, from) >= 366 || (historical && !through.Before(today)) || (!historical && !from.Equal(today)) {
			return fmt.Errorf("每日 TODO 历史补录与未来滚动窗口必须分开")
		}
		var habits []model.Habit
		if err := tx.Where("user_id = ? AND id IN ?", userID, ids).Find(&habits).Error; err != nil {
			return fmt.Errorf("每日 TODO 读取习惯失败")
		}
		if len(habits) != len(ids) {
			return fmt.Errorf("每日 TODO 存在已删除或无权访问的习惯，需要重新确认启用范围")
		}
		lastLogDay := through
		// A late hourly check-in can belong to an earlier canonical slot.
		// The V3 maximum interval is 999 hours (<42 days).
		if historical { lastLogDay = lastLogDay.AddDate(0,0,42) }
		if lastLogDay.After(today) {
			lastLogDay = today
		}
		logs, err := habitUserWindowLogs(tx, userID, from.Format("2006-01-02"), lastLogDay.Format("2006-01-02"))
		if err != nil {
			return fmt.Errorf("每日 TODO 读取打卡失败")
		}
		byHabit := make(map[uint][]dailyTodoLog)
		for _, log := range logs {
			if _, enabled := titles[log.HabitID]; !enabled {
				continue
			}
			key := ""
			if log.OccurrenceKey != nil {
				key = *log.OccurrenceKey
			}
			byHabit[log.HabitID] = append(byHabit[log.HabitID], dailyTodoLog{ID: log.ID, Date: log.Date, Key: key,OccurredAt:log.OccurredAt,DurationMin:log.DurationMin})
		}
		byID := make(map[uint]model.Habit)
		for _, habit := range habits {
			byID[habit.ID] = habit
		}
		for _, id := range ids {
			habit := byID[id]
			title := titles[id]
			if title == "" {
				title = habit.Name
			}
			source := dailyTodoSource{HabitID: id, Rule: habit.ScheduleRule, Frequency: habit.Frequency, Title: title,HabitName:habit.Name,TitleTemplate:titles[id]!="", SpecificTime: habit.SpecificTime, CreatedAt: habit.CreatedAt, DurationMin: habit.DurationMin, Multiple: habit.AllowMultiplePerDay, Logs: byHabit[id]}
			items, err := dailyTodoSlots(source, from, through, today, historical)
			if err != nil {
				return fmt.Errorf("每日 TODO 习惯 %d：%w", id, err)
			}
			if len(slots)+len(items)>5000{return fmt.Errorf("每日 TODO 预览超过5000个实例，请缩短窗口或减少启用习惯")}
			slots = append(slots, items...)
		}
		return nil
	}, &sql.TxOptions{Isolation: sql.LevelRepeatableRead, ReadOnly: true})
	if err != nil {
		return nil, err
	}
	return slots, nil
}
