package model

import (
	"time"

	"gorm.io/gorm"
)

// SeasonFocus 记录用户每个季度的核心重心（同一季度进行中最多 2 项）。
type SeasonFocus struct {
	ID         uint           `json:"id" gorm:"primaryKey"`
	UserID     uint           `json:"user_id" gorm:"not null;index"`
	SeasonKey  string         `json:"season_key" gorm:"size:16;not null;index"` // 例如 2026-Q4
	Title      string         `json:"title" gorm:"size:120;not null"`
	Why        string         `json:"why" gorm:"type:text;default:''"`
	Status     string         `json:"status" gorm:"size:20;not null;default:'active';index"` // active / completed / dropped
	DropReason string         `json:"drop_reason" gorm:"type:text;default:''"`
	SortOrder  int            `json:"sort_order" gorm:"default:0"`
	CreatedAt  time.Time      `json:"created_at"`
	UpdatedAt  time.Time      `json:"updated_at"`
	DeletedAt  gorm.DeletedAt `json:"-" gorm:"index"`
}

// Trial 记录用户「正在试的事」：对照当初想的（Hypothesis）与真实发生（Reality）。
type Trial struct {
	ID         uint           `json:"id" gorm:"primaryKey"`
	UserID     uint           `json:"user_id" gorm:"not null;index"`
	FocusID    *uint          `json:"focus_id" gorm:"index"`
	Title      string         `json:"title" gorm:"size:140;not null"`
	Hypothesis string         `json:"hypothesis" gorm:"type:text;default:''"`
	Reality    string         `json:"reality" gorm:"type:text;default:''"`
	Status     string         `json:"status" gorm:"size:20;not null;default:'active';index"` // active / completed / dropped
	DropReason string         `json:"drop_reason" gorm:"type:text;default:''"`
	StartedAt  time.Time      `json:"started_at"`
	EndedAt    *time.Time     `json:"ended_at"`
	CreatedAt  time.Time      `json:"created_at"`
	UpdatedAt  time.Time      `json:"updated_at"`
	DeletedAt  gorm.DeletedAt `json:"-" gorm:"index"`
}
