package model

import "time"

// IntegrationToken 是独立于账户会话的最小权限凭据。
type IntegrationToken struct {
	ID        uint       `json:"id" gorm:"primaryKey"`
	UserID    uint       `json:"-" gorm:"not null;index"`
	User      User       `json:"-" gorm:"constraint:OnDelete:CASCADE;"`
	TokenHash string     `json:"-" gorm:"size:64;not null;uniqueIndex"`
	Name      string     `json:"name" gorm:"size:100;not null"`
	Scopes    []string   `json:"scopes" gorm:"serializer:json;not null"`
	RecordSourceID *uint `json:"record_source_id,omitempty" gorm:"index"`
	CreatedAt time.Time  `json:"created_at"`
	ExpiresAt *time.Time `json:"expires_at"` // nil means explicitly issued without expiry
	LastUsedAt *time.Time `json:"last_used_at"`
	RevokedAt *time.Time `json:"revoked_at"`
}

// InboxWriteReceipt 在收集箱操作内按账户及请求 UUID 保存创建结果。
type InboxWriteReceipt struct {
	UserID    uint      `json:"-" gorm:"primaryKey;autoIncrement:false"`
	User      User      `json:"-" gorm:"constraint:OnDelete:CASCADE;"`
	RequestID string    `json:"-" gorm:"type:uuid;primaryKey"`
	TitleHash string    `json:"-" gorm:"size:64;not null"`
	TaskID    uint      `json:"-" gorm:"not null"`
	CreatedAt time.Time `json:"-" gorm:"not null;index"`
}
