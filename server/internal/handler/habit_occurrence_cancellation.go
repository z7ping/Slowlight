package handler

import (
	"errors"
	"net/http"
	"regexp"
	"strconv"
	"time"

	"slowlight/internal/integration"
	"slowlight/internal/model"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

var errHabitOccurrenceConflict = errors.New("习惯排期状态已变化")
var habitCancellationSourceID = regexp.MustCompile(`^feishu:[A-Za-z0-9_-]{6,120}$`)

func ownedHabitForOccurrence(db *gorm.DB, userID, habitID uint, lock bool) (model.Habit, error) {
	var habit model.Habit
	query := db.Where("id = ? AND user_id = ?", habitID, userID)
	if lock && db.Dialector.Name() != "sqlite" {
		query = query.Clauses(clause.Locking{Strength: "UPDATE"})
	}
	err := query.First(&habit).Error
	return habit, err
}

func checkOccurrenceNotCancelled(db *gorm.DB, habitID uint, date, key string, byDay bool) error {
	if byDay {
		key = "day:" + date
	}
	var count int64
	err := db.Model(&model.HabitOccurrenceCancellation{}).
		Where("habit_id = ? AND occurrence_key = ? AND cancelled = ?", habitID, key, true).Count(&count).Error
	if err != nil {
		return err
	}
	if count > 0 {
		return errHabitOccurrenceConflict
	}
	return nil
}

func readOccurrenceDate(raw string, loc *time.Location) (time.Time, bool) {
	day, err := time.ParseInLocation("2006-01-02", raw, loc)
	return day, err == nil && day.Format("2006-01-02") == raw
}

func plannedHabitOccurrences(db *gorm.DB, habit model.Habit, day time.Time) ([]dailyTodoSlot, error) {
	source := dailyTodoSource{HabitID: habit.ID, Rule: habit.ScheduleRule, Frequency: habit.Frequency, Title: habit.Name, SpecificTime: habit.SpecificTime, CreatedAt: habit.CreatedAt, DurationMin: habit.DurationMin, Multiple: habit.AllowMultiplePerDay}
	// Planning should identify the occurrence even if an existing off-plan log
	// is present. Match live logs only after resolving the schedule.
	slots, err := dailyTodoSlots(source, day, day, day, false)
	if err != nil {
		return nil, err
	}
	if len(slots) == 0 {
		return slots, nil
	}
	keys := make([]string, 0, len(slots))
	for _, slot := range slots {
		keys = append(keys, slot.Key.Occurrence)
	}
	var logs []model.HabitLog
	if err := db.Where("habit_id = ? AND (date = ? OR occurrence_key IN ?)", habit.ID, day.Format("2006-01-02"), keys).Find(&logs).Error; err != nil {
		return nil, err
	}
	for i := range slots {
		for _, log := range logs {
			if matchesOccurrence(log, slots[i].Date, slots[i].Key.Occurrence) {
				slots[i].Completed = true
				break
			}
		}
	}
	return slots, nil
}

func matchesOccurrence(log model.HabitLog, date, key string) bool {
	if key == "day:"+date {
		return log.Date == date
	}
	return log.OccurrenceKey != nil && *log.OccurrenceKey == key
}

func habitHasOccurrenceLog(db *gorm.DB, habitID uint, day, key string) (bool, error) {
	query := db.Model(&model.HabitLog{}).Where("habit_id = ?", habitID)
	if key == "day:"+day {
		query = query.Where("date = ?", day)
	} else {
		query = query.Where("occurrence_key = ?", key)
	}
	var count int64
	err := query.Count(&count).Error
	return count > 0, err
}

func (h *HabitHandler) occurrenceRequest(c *gin.Context) (uint, uint, time.Time, bool) {
	userID := c.GetUint("userID")
	parsed, err := strconv.ParseUint(c.Param("id"), 10, strconv.IntSize)
	if err != nil || parsed == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "习惯 ID 无效"})
		return 0, 0, time.Time{}, false
	}
	var user model.User
	if err := h.DB.WithContext(c.Request.Context()).Select("timezone").First(&user, userID).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "无法确认账号时区"})
		return 0, 0, time.Time{}, false
	}
	return userID, uint(parsed), habitCivilDay(time.Now().In(model.UserLocation(user.Timezone))), true
}

func occurrenceError(c *gin.Context, err error) {
	switch {
	case errors.Is(err, gorm.ErrRecordNotFound):
		c.JSON(http.StatusNotFound, gin.H{"error": "习惯不存在"})
	case errors.Is(err, errHabitOccurrenceConflict):
		c.JSON(http.StatusConflict, gin.H{"error": "排期已打卡、已变化或不再有效，请刷新后核对"})
	default:
		c.JSON(http.StatusInternalServerError, gin.H{"error": "习惯排期处理失败，请稍后核对"})
	}
}

func (h *HabitHandler) GetHabitOccurrences(c *gin.Context) {
	userID, habitID, today, ok := h.occurrenceRequest(c)
	if !ok {
		return
	}
	db := h.DB.WithContext(c.Request.Context())
	habit, err := ownedHabitForOccurrence(db, userID, habitID, false)
	if err != nil {
		occurrenceError(c, err)
		return
	}
	day := today
	if supplied := c.Query("date"); supplied != "" {
		day, ok = readOccurrenceDate(supplied, today.Location())
		if !ok {
			c.JSON(http.StatusBadRequest, gin.H{"error": "排期日期无效"})
			return
		}
	}
	var rows []model.HabitOccurrenceCancellation
	if err := db.Where("user_id = ? AND habit_id = ?", userID, habitID).
		Order("date DESC, occurrence_key ASC").Find(&rows).Error; err != nil {
		occurrenceError(c, err)
		return
	}
	slots, err := plannedHabitOccurrences(db, habit, day)
	if err == nil && c.Query("date") == "" {
		if rule, ruleErr := habitRuleFromJSON(habit.ScheduleRule); ruleErr == nil && rule != nil && rule.Unit == "hour" {
			now := time.Now().In(today.Location())
			if current, currentErr := habitRuleOccurrence(rule, now, today.Format("2006-01-02"), "", ""); currentErr == nil &&
				habitCivilDay(current.At.In(today.Location())).Before(today) {
				var checked bool
				date := current.At.In(today.Location()).Format("2006-01-02")
				checked, err = habitHasOccurrenceLog(db, habit.ID, date, current.Key)
				slots = append(slots, dailyTodoSlot{Key: integration.DailyTodoKey{HabitID: habit.ID, Occurrence: current.Key},
					Date: date, PlannedTime: current.At.In(today.Location()).Format("15:04"), Completed: checked})
			}
		}
	}
	if err != nil {
		c.JSON(http.StatusConflict, gin.H{"error": "现有频率或排期无法确认"})
		return
	}
	byKey := make(map[string]model.HabitOccurrenceCancellation)
	history := make([]model.HabitOccurrenceCancellation, 0)
	for _, row := range rows {
		byKey[row.Key] = row
		if row.Cancelled {
			history = append(history, row)
		}
	}
	choices := make([]gin.H, 0, len(slots))
	for _, slot := range slots {
		row := byKey[slot.Key.Occurrence]
		choices = append(choices, gin.H{"occurrence_key": slot.Key.Occurrence, "date": slot.Date, "planned_time": slot.PlannedTime,
			"checked": slot.Completed, "cancelled": row.Cancelled, "revision": row.Revision})
	}
	c.JSON(http.StatusOK, gin.H{"slots": choices, "cancellations": history})
}

func (h *HabitHandler) SetHabitOccurrenceCancellation(c *gin.Context) {
	userID, habitID, today, ok := h.occurrenceRequest(c)
	if !ok {
		return
	}
	var req struct {
		Date      string `json:"date"`
		Key       string `json:"occurrence_key"`
		Cancelled *bool  `json:"cancelled"`
		Expected  *int   `json:"expected_revision"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Cancelled == nil || req.Expected == nil ||
		*req.Expected < 0 || req.Key == "" || len(req.Key) > 120 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "缺少排期标识或版本"})
		return
	}
	day, valid := readOccurrenceDate(req.Date, today.Location())
	if !valid || habitCivilDiff(day, today) > 366 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "排期日期超出可操作范围"})
		return
	}
	var row model.HabitOccurrenceCancellation
	err := h.DB.WithContext(c.Request.Context()).Transaction(func(tx *gorm.DB) error {
		habit, err := ownedHabitForOccurrence(tx, userID, habitID, true)
		if err != nil {
			return err
		}
		err = tx.Where("habit_id = ? AND occurrence_key = ?", habitID, req.Key).First(&row).Error
		missing := errors.Is(err, gorm.ErrRecordNotFound)
		if err != nil && !missing {
			return err
		}
		if *req.Expected != row.Revision || (!missing && (row.Date != req.Date || row.Cancelled == *req.Cancelled)) || (missing && !*req.Cancelled) {
			return errHabitOccurrenceConflict
		}
		if *req.Cancelled {
			slots, err := plannedHabitOccurrences(tx, habit, day)
			if err != nil {
				return err
			}
			found := false
			for _, slot := range slots {
				if slot.Key.Occurrence == req.Key && !slot.Completed {
					if missing {
						row = model.HabitOccurrenceCancellation{UserID: userID, HabitID: habitID, Key: req.Key, Date: req.Date, PlannedTime: slot.PlannedTime}
					}
					found = true
					break
				}
			}
			if !found {
				return errHabitOccurrenceConflict
			}
		}
		row.Cancelled = *req.Cancelled
		row.Revision++
		if err := tx.Save(&row).Error; err != nil {
			return err
		}
		streak := habitStreak(tx, habit, today.Location())
		return tx.Model(&habit).Update("streak_count", streak).Error
	})
	if err != nil {
		occurrenceError(c, err)
		return
	}
	c.JSON(http.StatusOK, row)
}

// Import records dated Feishu evidence without rebuilding old rules from the current habit.
func (h *HabitHandler) ImportHabitOccurrenceCancellations(c *gin.Context) {
	userID, habitID, today, ok := h.occurrenceRequest(c)
	if !ok {
		return
	}
	var req struct {
		DryRun *bool `json:"dry_run"`
		Items  []struct {
			Date     string `json:"date"`
			SourceID string `json:"source_id"`
		} `json:"items"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.DryRun == nil || len(req.Items) == 0 || len(req.Items) > 200 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "导入必须明确预览或执行，并提供 1–200 条记录"})
		return
	}
	dryRun := *req.DryRun
	keys := map[string]bool{}
	sources := map[string]bool{}
	for _, item := range req.Items {
		day, valid := readOccurrenceDate(item.Date, today.Location())
		if !valid || day.After(today) || !habitCancellationSourceID.MatchString(item.SourceID) || keys[item.Date] || sources[item.SourceID] {
			c.JSON(http.StatusBadRequest, gin.H{"error": "历史日期或飞书来源标识无效或重复"})
			return
		}
		keys[item.Date] = true
		sources[item.SourceID] = true
	}
	created, unchanged := 0, 0
	err := h.DB.WithContext(c.Request.Context()).Transaction(func(tx *gorm.DB) error {
		habit, err := ownedHabitForOccurrence(tx, userID, habitID, true)
		if err != nil {
			return err
		}
		rule, err := habitRuleFromJSON(habit.ScheduleRule)
		if err != nil {
			return err
		}
		if habit.AllowMultiplePerDay || (rule != nil && (rule.Kind == "goal" || rule.Unit == "hour")) {
			return errHabitOccurrenceConflict
		}
		for _, item := range req.Items {
			key := "day:" + item.Date
			var existing model.HabitOccurrenceCancellation
			err := tx.Where("user_id = ? AND (source_id = ? OR (habit_id = ? AND occurrence_key = ?))",
				userID, item.SourceID, habitID, key).First(&existing).Error
			if err == nil {
				if existing.HabitID != habitID || existing.Key != key || existing.SourceID == nil || *existing.SourceID != item.SourceID || !existing.Cancelled {
					return errHabitOccurrenceConflict
				}
				unchanged++
				continue
			}
			if !errors.Is(err, gorm.ErrRecordNotFound) {
				return err
			}
			checked, err := habitHasOccurrenceLog(tx, habitID, item.Date, key)
			if err != nil {
				return err
			}
			if checked {
				return errHabitOccurrenceConflict
			}
			if !dryRun {
				source := item.SourceID
				row := model.HabitOccurrenceCancellation{UserID: userID, HabitID: habitID, Key: key, Date: item.Date, Cancelled: true, Revision: 1, SourceID: &source}
				if err := tx.Create(&row).Error; err != nil {
					return err
				}
			}
			created++
		}
		if !dryRun && created > 0 {
			return tx.Model(&habit).Update("streak_count", habitStreak(tx, habit, today.Location())).Error
		}
		return nil
	})
	if err != nil {
		occurrenceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"dry_run": dryRun, "new_count": created, "unchanged_count": unchanged})
}
