package model

import (
	"time"

	"gorm.io/gorm"
)

// SavedQuote 记录用户从每周的信 / 月末长信中摘录并收藏的金句。
type SavedQuote struct {
	ID          uint           `json:"id" gorm:"primaryKey"`
	UserID      uint           `json:"user_id" gorm:"not null;index"`
	QuoteText   string         `json:"quote_text" gorm:"type:text;not null"`
	SourceLabel string         `json:"source_label" gorm:"size:120;default:''"`
	PeriodKey   string         `json:"period_key" gorm:"size:32;default:'';index"`
	CreatedAt   time.Time      `json:"created_at"`
	DeletedAt   gorm.DeletedAt `json:"-" gorm:"index"`
}

// MilestoneRecord 记录用户手动留存或经由正向提议记入的大事记节点（高光/转折/低谷/放下）。
type MilestoneRecord struct {
	ID         uint           `json:"id" gorm:"primaryKey"`
	UserID     uint           `json:"user_id" gorm:"not null;index"`
	Kind       string         `json:"kind" gorm:"size:20;not null;default:'highlight';index"` // highlight / turning / low / dropped
	Title      string         `json:"title" gorm:"size:160;not null"`
	Note       string         `json:"note" gorm:"type:text;default:''"`
	OccurredOn string         `json:"occurred_on" gorm:"size:16;not null;index"` // YYYY-MM-DD
	CreatedAt  time.Time      `json:"created_at"`
	UpdatedAt  time.Time      `json:"updated_at"`
	DeletedAt  gorm.DeletedAt `json:"-" gorm:"index"`
}
