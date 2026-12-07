package model

import "time"

// ActionExternalKey is staged storage for long-lived task/habit import identity.
// It is NOT registered in production AutoMigrate until migration, account
// deletion, backup and the unified authorization/lookup contract are ready.
// Never expire or delete a key merely because the target is soft-deleted.
type ActionExternalKey struct {
	UserID uint `json:"-" gorm:"primaryKey;autoIncrement:false;uniqueIndex:idx_action_external_target,priority:1"`
	SourceID uint `json:"source_id" gorm:"primaryKey;autoIncrement:false"`
	ExternalID string `json:"external_id" gorm:"primaryKey;size:200;check:chk_action_external_id,length(external_id) > 0"`
	Kind string `json:"kind" gorm:"size:12;not null;uniqueIndex:idx_action_external_target,priority:2;check:chk_action_external_kind,kind IN ('task','habit')"`
	TargetID uint `json:"target_id" gorm:"not null;uniqueIndex:idx_action_external_target,priority:3;check:chk_action_external_target,target_id > 0"`
	RequestHash string `json:"-" gorm:"size:64;not null"`
	SourceRevision int `json:"source_revision" gorm:"not null;check:chk_action_external_revision,source_revision > 0"`
	// Exact last confirmed target row version, never a caller-provided timestamp.
	TargetUpdatedAt *time.Time `json:"target_updated_at,omitempty"`
	CreatedAt time.Time `json:"created_at" gorm:"not null"`
	UpdatedAt time.Time `json:"updated_at" gorm:"not null"`
}
