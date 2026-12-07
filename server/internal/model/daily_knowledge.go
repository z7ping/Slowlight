package model

import "time"

// DailyKnowledgeItem is editorial input, not a BehaviorEvent or output.
type DailyKnowledgeItem struct {
 ID uint `json:"id" gorm:"primaryKey"`
 UserID uint `json:"-" gorm:"not null;uniqueIndex:idx_knowledge_identity,priority:1;index:idx_knowledge_day,priority:1"`
 Source string `json:"source" gorm:"size:100;not null;uniqueIndex:idx_knowledge_identity,priority:2"`
 ExternalID string `json:"external_id" gorm:"size:200;not null;uniqueIndex:idx_knowledge_identity,priority:3"`
 PublishDay string `json:"publish_day" gorm:"size:10;not null;index:idx_knowledge_day,priority:2"`
 Title string `json:"title" gorm:"size:200;not null"`
 Category string `json:"category" gorm:"size:80;not null"`
 Summary string `json:"summary" gorm:"type:text;not null"`
 Body string `json:"body" gorm:"type:text;not null"`
 SourceURL string `json:"source_url" gorm:"type:text;not null;default:''"`
 Minutes int `json:"minutes" gorm:"not null"`
 Saved bool `json:"saved" gorm:"not null;default:false"`
 Read bool `json:"read" gorm:"not null;default:false"`
 Revision int `json:"revision" gorm:"not null;default:1"`
 CreatedAt time.Time `json:"-" gorm:"not null"`
 UpdatedAt time.Time `json:"-" gorm:"not null"`
}

// A decision affects this calendar day only. Favorites and read status
// are independent, persistent properties of the item.
type DailyKnowledgeDecision struct {
 UserID uint `json:"-" gorm:"primaryKey;autoIncrement:false"`
 ItemID uint `json:"-" gorm:"primaryKey;autoIncrement:false"`
 Day string `json:"day" gorm:"size:10;primaryKey"`
 Decision string `json:"decision" gorm:"size:4;not null"`
}
