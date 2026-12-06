package model

import "time"

// HabitOccurrenceCancellation records an explicit exception to one planned occurrence.
// Restored rows retain their identity and revision for conditional updates.
type HabitOccurrenceCancellation struct {
	ID          uint      `json:"id" gorm:"primaryKey"`
	UserID      uint      `json:"-" gorm:"not null;index;uniqueIndex:idx_habit_cancel_origin,priority:1"`
	HabitID     uint      `json:"habit_id" gorm:"not null;uniqueIndex:idx_habit_cancel_slot,priority:1"`
	Key         string    `json:"occurrence_key" gorm:"column:occurrence_key;size:120;not null;uniqueIndex:idx_habit_cancel_slot,priority:2"`
	Date        string    `json:"date" gorm:"size:10;not null"`
	PlannedTime string    `json:"planned_time,omitempty" gorm:"size:5"`
	Cancelled   bool      `json:"cancelled" gorm:"not null"`
	Revision    int       `json:"revision" gorm:"not null"`
	SourceID    *string   `json:"source_id,omitempty" gorm:"size:128;uniqueIndex:idx_habit_cancel_origin,priority:2"`
	UpdatedAt   time.Time `json:"updated_at"`
}
