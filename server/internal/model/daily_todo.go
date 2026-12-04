package model

import "time"

// DailyTodoTarget owns an explicitly selected remote table. Unique target
// identity prevents two cloud accounts from independently writing the same table.
// Credentials remain in the existing encrypted Feishu configuration.
type DailyTodoTarget struct {
	ID             uint      `gorm:"primaryKey"`
	UserID         uint      `gorm:"not null;index"`
	AppToken       string    `gorm:"size:128;not null;uniqueIndex:idx_daily_todo_target,priority:1"`
	TableID        string    `gorm:"size:128;not null;uniqueIndex:idx_daily_todo_target,priority:2"`
	ConfigJSON     string    `gorm:"type:text;not null"`
	DisplayJSON    string    `gorm:"type:text"`
	PreviewJSON    string    `gorm:"type:text"`
	Revision       uint64    `gorm:"not null;default:1"`
	ManualVerified bool      `gorm:"not null;default:false"`
	AutoEnabled    bool      `gorm:"not null;default:false;index:idx_daily_todo_due,priority:1"`
	NextRunAt      time.Time `gorm:"index:idx_daily_todo_due,priority:2"`
	RunToken       string    `gorm:"size:36;not null;default:''"`
	RunStartedAt   *time.Time
	LastResult     string    `gorm:"size:32"`
	CreatedAt      time.Time
	UpdatedAt      time.Time
}

type DailyTodoBinding struct {
	ID            uint   `gorm:"primaryKey"`
	TargetID      uint   `gorm:"not null;uniqueIndex:idx_daily_todo_occurrence,priority:1;uniqueIndex:idx_daily_todo_record,priority:1"`
	HabitID       uint   `gorm:"not null;uniqueIndex:idx_daily_todo_occurrence,priority:2"`
	OccurrenceKey string `gorm:"size:120;not null;uniqueIndex:idx_daily_todo_occurrence,priority:3"`
	RecordID      string `gorm:"size:128;not null;uniqueIndex:idx_daily_todo_record,priority:2"`
	Date          string `gorm:"size:10;not null"`
	CreatedAt     time.Time
	UpdatedAt     time.Time
}

// A pending attempt is committed before the remote request. If the process
// dies, it is deliberately not interpreted as a failure or retried blindly.
type DailyTodoAttempt struct {
	ID            uint   `gorm:"primaryKey"`
	TargetID      uint   `gorm:"not null;index:idx_daily_todo_attempt_state,priority:1"`
	HabitID       uint   `gorm:"not null"`
	OccurrenceKey string `gorm:"size:120;not null"`
	Date          string `gorm:"size:10;not null"`
	RunToken      string `gorm:"size:36;not null"`
	ClientToken   string `gorm:"size:36;not null;uniqueIndex"`
	Action        string `gorm:"size:16;not null"`
	OperationJSON string `gorm:"type:text;not null"`
	RecordID      string `gorm:"size:128"`
	State         string `gorm:"size:16;not null;index:idx_daily_todo_attempt_state,priority:2"`
	CreatedAt     time.Time
	UpdatedAt     time.Time
}

// IntegrationMappingTemplate stores reusable mapping data, not target credentials.
// OwnerID zero denotes a shared preset; user templates are scoped to their owner.
type IntegrationMappingTemplate struct {
	ID uint `gorm:"primaryKey"`
	OwnerID uint `gorm:"not null;uniqueIndex:idx_integration_mapping_template,priority:1"`
	Provider string `gorm:"size:32;not null;uniqueIndex:idx_integration_mapping_template,priority:2"`
	Entity string `gorm:"size:48;not null;uniqueIndex:idx_integration_mapping_template,priority:3"`
	Name string `gorm:"size:120;not null;uniqueIndex:idx_integration_mapping_template,priority:4"`
	ConfigJSON string `gorm:"type:text;not null"`
	CreatedAt time.Time
	UpdatedAt time.Time
}
