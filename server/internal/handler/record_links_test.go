package handler

import (
	"errors"
	"testing"
	"time"

	"gorm.io/gorm"

	"slowlight/internal/model"
)

func TestRecordLinkLifecycle(t *testing.T) {
	db := beginTx(t, setupTestDB(t))
	user := createTestUser(t, db)
	other := createTestUser(t, db)
	list := createTestList(t, db, user.ID, "link targets")
	task := createTestTask(t, db, user.ID, list.ID, "unchanged task")
	foreignList := createTestList(t, db, other.ID, "foreign list")
	foreign := createTestTask(t, db, other.ID, foreignList.ID, "foreign task")
	typ, err := saveRecordType(db, user.ID, "output", 0, 0, recordTypeDraft{Name: "custom"})
	if err != nil { t.Fatal(err) }
	draft := recordDraft{TypeID: typ.ID, Title: "result", OccurredDate: time.Now().In(model.UserLocation(user.Timezone)).Format("2006-01-02")}
	row, err := createManualRecord(db, user.ID, "output", "link-test", draft)
	if err != nil { t.Fatal(err) }
	if _, err := setRecordLink(db, user.ID, "output", row.ID, 1, "task", foreign.ID, true); !errors.Is(err, gorm.ErrRecordNotFound) { t.Fatalf("foreign link: %v", err) }
	if _, err := setRecordLink(db, user.ID, "output", row.ID, 1, "reflection", task.ID, true); !errors.Is(err, errRecordInput) { t.Fatalf("invalid kind: %v", err) }
	linked, err := setRecordLink(db, user.ID, "output", row.ID, 1, "task", task.ID, true)
	if err != nil || linked.LocalRevision != 2 { t.Fatalf("link: %+v %v", linked, err) }
	again, err := setRecordLink(db, user.ID, "output", row.ID, 2, "task", task.ID, true)
	if err != nil || again.LocalRevision != 2 { t.Fatalf("no-op: %+v %v", again, err) }
	if _, err := setRecordLink(db, user.ID, "output", row.ID, 1, "task", task.ID, false); !errors.Is(err, errRecordConflict) { t.Fatalf("stale unlink: %v", err) }
	if _, err := listRecordLinks(db, other.ID, "output", row.ID); !errors.Is(err, gorm.ErrRecordNotFound) { t.Fatalf("foreign read: %v", err) }
	links, err := listRecordLinks(db, user.ID, "output", row.ID)
	if err != nil || len(links) != 1 || !links[0].Available { t.Fatalf("links: %+v %v", links, err) }
	var current model.Task
	if err := db.First(&current, task.ID).Error; err != nil || current.IsCompleted != task.IsCompleted || current.Title != task.Title { t.Fatalf("target mutated: %+v %v", current, err) }
	if err := db.Delete(&task).Error; err != nil { t.Fatal(err) }
	links, err = listRecordLinks(db, user.ID, "output", row.ID)
	if err != nil || len(links) != 1 || links[0].Available { t.Fatalf("missing target: %+v %v", links, err) }
	unlinked, err := setRecordLink(db, user.ID, "output", row.ID, 2, "task", task.ID, false)
	if err != nil || unlinked.LocalRevision != 3 { t.Fatalf("unlink: %+v %v", unlinked, err) }
}

func TestRecordTagDeletionGuard(t *testing.T) {
	db := beginTx(t, setupTestDB(t))
	user := createTestUser(t, db)
	tag := model.Tag{UserID: user.ID, Name: uniqueName("record_tag")}
	if err := db.Create(&tag).Error; err != nil { t.Fatal(err) }
	if err := guardRecordTagDeletion(db, user.ID, tag.ID); err != nil { t.Fatal(err) }
	typ, err := saveRecordType(db, user.ID, "summary", 0, 0, recordTypeDraft{Name: "custom"})
	if err != nil { t.Fatal(err) }
	row, err := createManualRecord(db, user.ID, "summary", "guard-test", recordDraft{TypeID: typ.ID, Title: "summary", ContentMarkdown: "text", PeriodStart: "2026-01-01", PeriodEnd: "2026-01-01", TagIDs: []uint{tag.ID}})
	if err != nil { t.Fatal(err) }
	if err := guardRecordTagDeletion(db, user.ID, tag.ID); !errors.Is(err, errRecordTagInUse) { t.Fatalf("live reference: %v", err) }
	if _, err := setRecordDeleted(db, user.ID, "summary", row.ID, 1, 0, true); err != nil { t.Fatal(err) }
	if err := guardRecordTagDeletion(db, user.ID, tag.ID); !errors.Is(err, errRecordTagInUse) { t.Fatalf("tombstone reference: %v", err) }
	if _, err := setRecordDeleted(db, user.ID, "summary", row.ID, 2, 0, false); err != nil { t.Fatal(err) }
	if _, err := editRecordSupplement(db, user.ID, "summary", row.ID, 3, "", nil); err != nil { t.Fatal(err) }
	if err := guardRecordTagDeletion(db, user.ID, tag.ID); err != nil { t.Fatal(err) }
}
