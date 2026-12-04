package handler

import (
	"testing"
	"time"

	"gorm.io/gorm"

	"slowlight/internal/model"
)

// A failed PostgreSQL constraint aborts the current transaction until rollback.
func expectRecordConstraint(t *testing.T, tx *gorm.DB, row interface{}) {
	t.Helper()
	if err := tx.SavePoint("record_constraint").Error; err != nil {
		t.Fatal(err)
	}
	err := tx.Create(row).Error
	if rollbackErr := tx.RollbackTo("record_constraint").Error; rollbackErr != nil {
		t.Fatal(rollbackErr)
	}
	if err == nil {
		t.Fatalf("expected constraint violation for %T", row)
	}
}

func TestRecordStorageConstraints(t *testing.T) {
	tx := beginTx(t, setupTestDB(t))
	user := createTestUser(t, tx)
	other := createTestUser(t, tx)
	create := func(row interface{}) {
		t.Helper()
		if err := tx.Create(row).Error; err != nil {
			t.Fatal(err)
		}
	}
	var count int64
	if err := tx.Model(&model.RecordType{}).Where("user_id = ?", user.ID).Count(&count).Error; err != nil || count != 0 {
		t.Fatalf("unexpected seeded record types: count=%d err=%v", count, err)
	}
	output := model.RecordType{UserID: user.ID, Kind: model.RecordKindOutput, Name: "custom"}
	summary := model.RecordType{UserID: user.ID, Kind: model.RecordKindSummary, Name: "custom"}
	create(&output)
	create(&summary)
	create(&model.RecordType{UserID: other.ID, Kind: model.RecordKindOutput, Name: "custom"})
	expectRecordConstraint(t, tx, &model.RecordType{UserID: user.ID, Kind: model.RecordKindOutput, Name: "custom"})
	expectRecordConstraint(t, tx, &model.RecordType{UserID: user.ID, Kind: "unknown", Name: "custom"})
	source := model.RecordSource{UserID: user.ID, Name: "custom source"}
	create(&source)
	expectRecordConstraint(t, tx, &model.RecordSource{UserID: user.ID, Name: source.Name})

	// An unknown instant remains NULL, while the selected day remains intact.
	requestID := "test-record-request"
	record := model.OutputRecord{UserID: user.ID, TypeID: output.ID, Title: "result", OccurredDate: "2026-12-01", ClientRequestID: &requestID}
	create(&record)
	var saved model.OutputRecord
	if err := tx.First(&saved, record.ID).Error; err != nil || saved.OccurredAt != nil || saved.OccurredDate != "2026-12-01" {
		t.Fatalf("date-only record changed: %+v err=%v", saved, err)
	}
	expectRecordConstraint(t, tx, &model.OutputRecord{UserID: user.ID, TypeID: output.ID, Title: "duplicate", OccurredDate: "2026-12-01", ClientRequestID: &requestID})
	expectRecordConstraint(t, tx, &model.OutputRecord{UserID: user.ID, TypeID: output.ID, Title: "unpaired", OccurredDate: "2026-12-01", SourceID: &source.ID})
	expectRecordConstraint(t, tx, &model.SummaryRecord{UserID: user.ID, TypeID: summary.ID, Title: "reversed", ContentMarkdown: "text", PeriodStart: "2026-12-03", PeriodEnd: "2026-12-01", RecordedAt: time.Now()})

	externalID := "stable-id"
	external := model.OutputRecord{UserID: user.ID, TypeID: output.ID, Title: "external", OccurredDate: "2026-12-01", SourceID: &source.ID, ExternalID: &externalID}
	create(&external)
	key := model.RecordExternalKey{UserID: user.ID, SourceID: source.ID, ExternalID: externalID, Kind: model.RecordKindOutput, RecordID: external.ID}
	create(&key)
	if err := tx.Delete(&key).Error; err != nil {
		t.Fatal(err)
	}
	// Tombstones retain the external identity even for another record kind.
	expectRecordConstraint(t, tx, &model.RecordExternalKey{UserID: user.ID, SourceID: source.ID, ExternalID: externalID, Kind: model.RecordKindSummary, RecordID: external.ID})
	var tombstone model.RecordExternalKey
	if err := tx.Unscoped().Where("user_id = ? AND source_id = ? AND external_id = ?", user.ID, source.ID, externalID).First(&tombstone).Error; err != nil || !tombstone.DeletedAt.Valid {
		t.Fatalf("missing tombstone: %+v err=%v", tombstone, err)
	}
}
