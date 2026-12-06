package handler

import (
	"database/sql"
	"fmt"
	"sort"
	"strings"
	"time"

	"gorm.io/gorm"

	"slowlight/internal/integration"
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
		cancellations := make(map[uint]map[string]model.HabitOccurrenceCancellation)
		{
			var rows []model.HabitOccurrenceCancellation
			if err := tx.Where("user_id = ? AND habit_id IN ? AND date >= ? AND date <= ? AND (source_id IS NULL OR revision > 1)",userID,ids,from.Format("2006-01-02"),through.Format("2006-01-02")).Find(&rows).Error; err != nil { return err }
			for _, row := range rows {
				if cancellations[row.HabitID]==nil { cancellations[row.HabitID]=make(map[string]model.HabitOccurrenceCancellation) }
				cancellations[row.HabitID][row.Key]=row
			}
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
			for i := range items {
				if row, ok := cancellations[id][items[i].Key.Occurrence]; ok {
					items[i].Cancelled = row.Cancelled && !items[i].Completed
					items[i].RestoreConfirmed = !row.Cancelled
					delete(cancellations[id], row.Key)
				}
			}
			if historical {
				for _, row := range cancellations[id] {
					item := dailyTodoSlot{Key: integration.DailyTodoKey{HabitID: id, Occurrence: row.Key},
						Date: row.Date, Title: title, Historical: true, PlannedTime: row.PlannedTime,
						Cancelled: row.Cancelled, RestoreConfirmed: !row.Cancelled}
					item.Title, err = dailyTodoTitle(source, item)
					if err != nil {
						return err
					}
					items = append(items, item)
				}
				sort.Slice(items, func(i, j int) bool {
					if items[i].Date != items[j].Date { return items[i].Date < items[j].Date }
					return items[i].Key.Occurrence < items[j].Key.Occurrence
				})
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
