package model

import (
	"time"

	"gorm.io/gorm"
)

const (
	RecordKindOutput  = "output"
	RecordKindSummary = "summary"
)

// RecordType holds user-defined labels for one record kind; no business types are seeded.
type RecordType struct {
	ID         uint       `json:"id" gorm:"primaryKey"`
	UserID     uint       `json:"-" gorm:"not null;uniqueIndex:idx_record_type_name,priority:1;index:idx_record_type_updated,priority:1"`
	Kind       string     `json:"kind" gorm:"size:12;not null;uniqueIndex:idx_record_type_name,priority:2;check:chk_record_type_kind,kind IN ('output','summary')"`
	Name       string     `json:"name" gorm:"size:50;not null;uniqueIndex:idx_record_type_name,priority:3"`
	Icon       string     `json:"icon" gorm:"size:50;not null;default:''"`
	Color      string     `json:"color" gorm:"size:20;not null;default:''"`
	SortOrder  int        `json:"sort_order" gorm:"not null;default:0"`
	DisabledAt *time.Time `json:"disabled_at" gorm:""`
	Revision   int        `json:"revision" gorm:"not null;default:1"`
	CreatedAt  time.Time  `json:"created_at" gorm:"not null"`
	UpdatedAt  time.Time  `json:"updated_at" gorm:"not null;index:idx_record_type_updated,priority:2"`
}

// RecordSource is a user-owned source identity, not a credential.
type RecordSource struct {
	ID         uint       `json:"id" gorm:"primaryKey"`
	UserID     uint       `json:"-" gorm:"not null;uniqueIndex:idx_record_source_name,priority:1;index:idx_record_source_updated,priority:1"`
	Name       string     `json:"name" gorm:"size:50;not null;uniqueIndex:idx_record_source_name,priority:2"`
	DisabledAt *time.Time `json:"disabled_at" gorm:""`
	Revision   int        `json:"revision" gorm:"not null;default:1"`
	CreatedAt  time.Time  `json:"created_at" gorm:"not null"`
	UpdatedAt  time.Time  `json:"updated_at" gorm:"not null;index:idx_record_source_updated,priority:2"`
}

// OutputRecord is the authoritative actual output, independent of tasks.
type OutputRecord struct {
	ID              uint           `json:"id" gorm:"primaryKey"`
	UserID          uint           `json:"-" gorm:"not null;index:idx_output_record_date,priority:1;index:idx_output_record_instant,priority:1;index:idx_output_record_updated,priority:1;uniqueIndex:idx_output_record_request,priority:1;index:idx_output_record_type,priority:1;index:idx_output_record_source,priority:1"`
	TypeID          uint           `json:"type_id" gorm:"not null;index:idx_output_record_type,priority:2"`
	Title           string         `json:"title" gorm:"size:200;not null"`
	Description     string         `json:"description" gorm:"type:text;not null;default:''"`
	OccurredAt      *time.Time     `json:"occurred_at" gorm:"index:idx_output_record_instant,priority:2"`
	OccurredDate    string         `json:"occurred_date" gorm:"size:10;not null;index:idx_output_record_date,priority:2"`
	SourceID        *uint          `json:"source_id" gorm:"index:idx_output_record_source,priority:2;check:chk_output_record_identity,(source_id IS NULL AND external_id IS NULL) OR (source_id IS NOT NULL AND external_id IS NOT NULL AND length(external_id) > 0)"`
	ExternalID      *string        `json:"external_id" gorm:"size:200"`
	SourceURL       string         `json:"source_url" gorm:"size:2048;not null;default:''"`
	LocalNote       string         `json:"local_note" gorm:"type:text;not null;default:''"`
	ClientRequestID *string        `json:"-" gorm:"size:100;uniqueIndex:idx_output_record_request,priority:2"`
	RequestFingerprint *string `json:"-" gorm:"size:67"`
	SourceRevision  int            `json:"source_revision" gorm:"not null;default:0"`
	LocalRevision   int            `json:"local_revision" gorm:"not null;default:1"`
	CreatedAt       time.Time      `json:"created_at" gorm:"not null"`
	UpdatedAt       time.Time      `json:"updated_at" gorm:"not null;index:idx_output_record_updated,priority:2"`
	DeletedAt       gorm.DeletedAt `json:"deleted_at,omitempty" gorm:"index"`
}

// SummaryRecord contains input material for review, not a user's Reflection.
type SummaryRecord struct {
	ID              uint           `json:"id" gorm:"primaryKey"`
	UserID          uint           `json:"-" gorm:"not null;index:idx_summary_record_date,priority:1;index:idx_summary_record_updated,priority:1;uniqueIndex:idx_summary_record_request,priority:1;index:idx_summary_record_type,priority:1;index:idx_summary_record_source,priority:1"`
	TypeID          uint           `json:"type_id" gorm:"not null;index:idx_summary_record_type,priority:2"`
	Title           string         `json:"title" gorm:"size:200;not null"`
	ContentMarkdown string         `json:"content_markdown" gorm:"type:text;not null"`
	PeriodStart     string         `json:"period_start" gorm:"size:10;not null;index:idx_summary_record_date,priority:2"`
	PeriodEnd       string         `json:"period_end" gorm:"size:10;not null;index:idx_summary_record_date,priority:3;check:chk_summary_period,period_end >= period_start"`
	RecordedAt      time.Time      `json:"recorded_at" gorm:"not null"`
	SourceID        *uint          `json:"source_id" gorm:"index:idx_summary_record_source,priority:2;check:chk_summary_record_identity,(source_id IS NULL AND external_id IS NULL) OR (source_id IS NOT NULL AND external_id IS NOT NULL AND length(external_id) > 0)"`
	ExternalID      *string        `json:"external_id" gorm:"size:200"`
	SourceURL       string         `json:"source_url" gorm:"size:2048;not null;default:''"`
	LocalNote       string         `json:"local_note" gorm:"type:text;not null;default:''"`
	ClientRequestID *string        `json:"-" gorm:"size:100;uniqueIndex:idx_summary_record_request,priority:2"`
	RequestFingerprint *string `json:"-" gorm:"size:67"`
	SourceRevision  int            `json:"source_revision" gorm:"not null;default:0"`
	LocalRevision   int            `json:"local_revision" gorm:"not null;default:1"`
	CreatedAt       time.Time      `json:"created_at" gorm:"not null"`
	UpdatedAt       time.Time      `json:"updated_at" gorm:"not null;index:idx_summary_record_updated,priority:2"`
	DeletedAt       gorm.DeletedAt `json:"deleted_at,omitempty" gorm:"index"`
}

// RecordExternalKey preserves external identity across record kinds and deletion. The writer must maintain it in the same transaction as the record.
type RecordExternalKey struct {
	UserID     uint           `json:"-" gorm:"primaryKey;autoIncrement:false"`
	SourceID   uint           `json:"source_id" gorm:"primaryKey;autoIncrement:false"`
	ExternalID string         `json:"external_id" gorm:"primaryKey;size:200;check:chk_external_key_nonempty,length(external_id) > 0"`
	Kind       string         `json:"kind" gorm:"size:12;not null;check:chk_external_key_kind,kind IN ('output','summary')"`
	RecordID   uint           `json:"record_id" gorm:"not null;index"`
	CreatedAt  time.Time      `json:"created_at" gorm:"not null"`
	UpdatedAt  time.Time      `json:"updated_at" gorm:"not null"`
	DeletedAt  gorm.DeletedAt `json:"deleted_at,omitempty" gorm:"index"`
}

// OutputRecordTag reuses canonical Tag IDs.
type OutputRecordTag struct {
	RecordID uint `json:"record_id" gorm:"primaryKey;autoIncrement:false"`
	TagID    uint `json:"tag_id" gorm:"primaryKey;autoIncrement:false;index"`
}

// SummaryRecordTag reuses canonical Tag IDs.
type SummaryRecordTag struct {
	RecordID uint `json:"record_id" gorm:"primaryKey;autoIncrement:false"`
	TagID    uint `json:"tag_id" gorm:"primaryKey;autoIncrement:false;index"`
}

// RecordLink is an explicit association only. Writers must validate both ends within the same user scope.
type RecordLink struct {
	UserID     uint      `json:"-" gorm:"primaryKey;autoIncrement:false"`
	RecordKind string    `json:"record_kind" gorm:"primaryKey;size:12;check:chk_record_link_kind,record_kind IN ('output','summary')"`
	RecordID   uint      `json:"record_id" gorm:"primaryKey;autoIncrement:false"`
	TargetKind string    `json:"target_kind" gorm:"primaryKey;size:12;check:chk_record_link_target,target_kind IN ('task','habit','session')"`
	TargetID   uint      `json:"target_id" gorm:"primaryKey;autoIncrement:false"`
	CreatedAt  time.Time `json:"created_at" gorm:"not null"`
}

// RecordIntentReceipt is durable evidence of one account-session mutation.
// Unlike transient inbox receipts, offline record operations may reconnect
// after weeks. Never expire this identity automatically or store user content.
type RecordIntentReceipt struct {
	UserID uint `json:"-" gorm:"primaryKey;autoIncrement:false"`
	RequestID string `json:"request_id" gorm:"primaryKey;size:100"`
	RequestHash string `json:"request_hash" gorm:"size:64;not null"`
	Kind string `json:"kind" gorm:"size:12;not null"`
	Operation string `json:"operation" gorm:"size:12;not null"`
	RecordID uint `json:"record_id" gorm:"not null"`
	LocalRevision int `json:"local_revision" gorm:"not null"`
	SourceRevision int `json:"source_revision" gorm:"not null"`
	Deleted bool `json:"deleted" gorm:"not null"`
	CreatedAt time.Time `json:"created_at" gorm:"not null"`
}
