package config

import (
	"fmt"
	"os"
	"testing"
	"time"

	"gorm.io/driver/postgres"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

// Run the actual GORM model upgrade in a disposable schema, never on user tables.
func TestIntegrationTokenUpgradePreservesLegacyExpiry(t *testing.T) {
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" { t.Skip("requires TEST_DATABASE_URL") }
	db, err := gorm.Open(postgres.Open(dsn), &gorm.Config{})
	if err != nil { t.Fatal(err) }
	sqlDB, err := db.DB()
	if err != nil { t.Fatal(err) }
	defer sqlDB.Close()
	tx := db.Begin()
	if tx.Error != nil { t.Fatal(tx.Error) }
	defer tx.Rollback()
	schema := fmt.Sprintf("token_migration_%d", time.Now().UnixNano())
	must := func(err error) { t.Helper(); if err != nil { t.Fatal(err) } }
	must(tx.Exec("CREATE SCHEMA " + schema).Error)
	must(tx.Exec("SET LOCAL search_path TO " + schema).Error)
	must(tx.AutoMigrate(&model.User{}))
	must(tx.Exec(`CREATE TABLE integration_tokens (
		id BIGSERIAL PRIMARY KEY, user_id BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
		token_hash VARCHAR(64) NOT NULL UNIQUE, name VARCHAR(100) NOT NULL,
		scopes TEXT NOT NULL, record_source_id BIGINT, created_at TIMESTAMPTZ,
		expires_at TIMESTAMPTZ NOT NULL, revoked_at TIMESTAMPTZ
	)`).Error)
	user := model.User{Username:"migration", Email:"migration@test.invalid", Password:"test"}
	must(tx.Create(&user).Error)
	expiry := time.Date(2030,1,1,0,0,0,0,time.UTC)
	must(tx.Exec("INSERT INTO integration_tokens (user_id,token_hash,name,scopes,created_at,expires_at) VALUES (?,?,?,?,?,?)",
		user.ID,"legacy","legacy",`["tasks:read","review:read"]`,expiry.Add(-30*24*time.Hour),expiry).Error)
	must(tx.AutoMigrate(&model.IntegrationToken{}))
	var legacy model.IntegrationToken
	must(tx.Where("token_hash = ?", "legacy").First(&legacy).Error)
	if legacy.ExpiresAt == nil || !legacy.ExpiresAt.Equal(expiry) || legacy.IssueRequestID != nil || len(legacy.Scopes) != 2 {
		t.Fatal("legacy token metadata changed")
	}
	id := "12345678-1234-4234-8234-123456789abc"
	first := model.IntegrationToken{UserID:user.ID, TokenHash:"new", Name:"permanent", Scopes:[]string{"tasks:read"}, IssueRequestID:&id}
	must(tx.Create(&first).Error)
	duplicate := model.IntegrationToken{UserID:user.ID, TokenHash:"other", Name:"duplicate", Scopes:[]string{"tasks:read"}, IssueRequestID:&id}
	result := tx.Clauses(clause.OnConflict{Columns:[]clause.Column{{Name:"user_id"},{Name:"issue_request_id"}},DoNothing:true}).Create(&duplicate)
	must(result.Error)
	if result.RowsAffected != 0 { t.Fatal("duplicate issuance") }
	must(tx.AutoMigrate(&model.IntegrationToken{}))
	var saved model.IntegrationToken
	must(tx.First(&saved,first.ID).Error)
	if saved.ExpiresAt != nil { t.Fatal("permanent expiry was rewritten") }
}
