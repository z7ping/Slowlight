package handler

import (
	"testing"
	"time"

	"slowlight/internal/model"
)

func TestDailyTodoSourceReadsOnlyOwnedActiveFacts(t *testing.T) {
	db, _, userID := setupHabitTest(t)
	other := createTestUser(t, db)
	if err := db.Model(&model.User{}).Where("id = ?", userID).Update("timezone", "Asia/Shanghai").Error; err != nil {
		t.Fatal(err)
	}
	now := time.Date(2026, 12, 3, 17, 0, 0, 0, time.UTC)
	habit := model.Habit{UserID: userID, Name: "播客", ScheduleRule: todoRule("interval", "day", "2026-12-01", ""), DurationMin: 30}
	foreign := model.Habit{UserID: other.ID, Name: "其他账号", ScheduleRule: habit.ScheduleRule}
	for _, item := range []*model.Habit{&habit, &foreign} {
		if err := db.Create(item).Error; err != nil {
			t.Fatal(err)
		}
	}
	key := "day:2026-12-04"
	log := model.HabitLog{HabitID: habit.ID, Date: "2026-12-04", OccurrenceKey: &key}
	if err := db.Create(&log).Error; err != nil {
		t.Fatal(err)
	}
	selection := []dailyTodoHabitSelection{{HabitID: habit.ID}}
	slots, err := loadDailyTodoSlots(db, userID, selection, "", "", now, false)
	if err != nil || len(slots) != 14 || slots[0].Date != "2026-12-04" || !slots[0].Completed || slots[0].Title != "播客" {
		t.Fatal(slots, err)
	}
	if _, err := loadDailyTodoSlots(db, userID, []dailyTodoHabitSelection{{HabitID: foreign.ID}}, "", "", now, false); err == nil {
		t.Fatal("foreign habit accepted")
	}
	if err := db.Delete(&log).Error; err != nil {
		t.Fatal(err)
	}
	slots, err = loadDailyTodoSlots(db, userID, selection, "", "", now, false)
	if err != nil || len(slots) != 14 || slots[0].Completed {
		t.Fatal(slots, err)
	}
	if err := db.Delete(&habit).Error; err != nil {
		t.Fatal(err)
	}
	if _, err := loadDailyTodoSlots(db, userID, selection, "", "", now, false); err == nil {
		t.Fatal("deleted habit accepted")
	}
}
