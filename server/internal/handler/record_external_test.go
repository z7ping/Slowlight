package handler

import (
	"errors"
	"testing"
	"time"

	"gorm.io/gorm"
	"slowlight/internal/model"
)

func TestExternalRecordUpsertLifecycle(t *testing.T) {
	db := beginTx(t, setupTestDB(t))
	user, other := createTestUser(t, db), createTestUser(t, db)
	typ, err := saveRecordType(db, user.ID, model.RecordKindOutput, 0, 0, recordTypeDraft{Name:"output"})
	if err != nil { t.Fatal(err) }
	sum, err := saveRecordType(db, user.ID, model.RecordKindSummary, 0, 0, recordTypeDraft{Name:"summary"})
	if err != nil { t.Fatal(err) }
	source, err := saveRecordSource(db, user.ID, 0, 0, "source", false)
	if err != nil { t.Fatal(err) }
	otherSource, err := saveRecordSource(db, other.ID, 0, 0, "source", false)
	if err != nil { t.Fatal(err) }
	tag := model.Tag{UserID:user.ID, Name:uniqueName("external")}
	if err := db.Create(&tag).Error; err != nil { t.Fatal(err) }
	at := time.Now().UTC().Add(-time.Hour).Truncate(time.Microsecond)
	input := externalRecordDraft{Kind:model.RecordKindOutput, ExternalID:"Case/1", Draft:recordDraft{
		TypeID:typ.ID, Title:" Result ", OccurredAt:&at,
		OccurredDate:at.In(model.UserLocation(user.Timezone)).Format("2006-01-02"),
		LocalNote:"initial note", TagIDs:[]uint{tag.ID},
	}}
	upsert := func(v externalRecordDraft) (externalRecordResult,error) {
		return upsertExternalRecord(db,user.ID,source.ID,v)
	}
	for _, id := range []uint{otherSource.ID, 0} {
		if _,err:=upsertExternalRecord(db,user.ID,id,input);err==nil { t.Fatal("foreign or absent source accepted") }
	}
	bad := input
	bad.InitialLinks = []externalRecordLink{{Kind:"task",ID:999999999}}
	if _,err:=upsert(bad);!errors.Is(err,gorm.ErrRecordNotFound){t.Fatalf("missing target: %v",err)}
	if _,err:=readExternalRecord(db,user.ID,source.ID,input.ExternalID);!errors.Is(err,gorm.ErrRecordNotFound){t.Fatalf("failed import left a key: %v",err)}
	created,err:=upsert(input)
	if err!=nil||created.Status!="created"||created.Record.ID==0||created.Record.SourceRevision!=1||created.Record.LocalRevision!=1 {t.Fatalf("create: %+v %v",created,err)}
	id:=created.Record.ID
	replay,err:=upsert(input)
	if err!=nil||replay.Status!="unchanged"||replay.Record.ID!=id||!replay.Record.UpdatedAt.Equal(created.Record.UpdatedAt){t.Fatalf("replay: %+v %v",replay,err)}
	local,err:=editRecordSupplement(db,user.ID,input.Kind,id,1,"my supplement",nil)
	if err!=nil||local.LocalRevision!=2{t.Fatalf("supplement: %+v %v",local,err)}
	replay,err=upsert(input)
	if err!=nil||replay.Status!="unchanged"||replay.Record.LocalNote!="my supplement"||len(replay.Record.TagIDs)!=0||replay.Record.LocalRevision!=2{t.Fatalf("replay overwrote local fields: %+v %v",replay,err)}
	changed:=input
	changed.Draft.Title="changed"
	changed.Draft.OccurredAt=nil
	if _,err:=upsert(changed);!errors.Is(err,errRecordConflict){t.Fatalf("missing version: %v",err)}
	one:=1
	changed.ExpectedSourceRevision=&one
	updated,err:=upsert(changed)
	if err!=nil||updated.Status!="updated"||updated.Record.SourceRevision!=2||updated.Record.LocalRevision!=2||
		updated.Record.LocalNote!="my supplement"||len(updated.Record.TagIDs)!=0||updated.Record.OccurredAt!=nil{t.Fatalf("update: %+v %v",updated,err)}
	var facts int64
	if err:=db.Model(&model.BehaviorEvent{}).Where("user_id = ? AND entity_type = ? AND entity_id = ? AND event_type = ? AND is_deleted = false",user.ID,"output",id,"output_created").Count(&facts).Error;err!=nil||facts!=0{t.Fatalf("fact: %d %v",facts,err)}
	changed.Draft.Title="stale"
	if _,err:=upsert(changed);!errors.Is(err,errRecordConflict){t.Fatalf("stale: %v",err)}
	cross:=externalRecordDraft{Kind:model.RecordKindSummary,ExternalID:input.ExternalID,Draft:recordDraft{
		TypeID:sum.ID,Title:"summary",ContentMarkdown:"text",PeriodStart:"2026-01-01",PeriodEnd:"2026-01-01",
	}}
	if _,err:=upsert(cross);!errors.Is(err,errRecordConflict){t.Fatalf("cross-kind identity: %v",err)}
	if _,err:=setRecordDeleted(db,user.ID,input.Kind,id,2,2,true);err!=nil{t.Fatal(err)}
	if _,err:=upsert(input);!errors.Is(err,errRecordDeleted){t.Fatalf("resurrection: %v",err)}
	tomb,err:=readExternalRecord(db,user.ID,source.ID,input.ExternalID)
	if err!=nil||tomb.Status!="deleted"||tomb.Record.ID!=id{t.Fatalf("receipt: %+v %v",tomb,err)}
	if _,err:=readExternalRecord(db,other.ID,source.ID,input.ExternalID);!errors.Is(err,gorm.ErrRecordNotFound){t.Fatalf("foreign receipt: %v",err)}
	restored,err:=setRecordDeleted(db,user.ID,input.Kind,id,3,2,false)
	if err!=nil||restored.SourceRevision!=3||restored.LocalRevision!=4{t.Fatalf("restore: %+v %v",restored,err)}
	two:=2
	changed.ExpectedSourceRevision=&two
	if _,err:=upsert(changed);!errors.Is(err,errRecordConflict){t.Fatalf("pre-delete write: %v",err)}
	if _,err:=saveRecordSource(db,user.ID,source.ID,source.Revision,source.Name,true);err!=nil{t.Fatal(err)}
	changed.ExternalID="new"
	changed.ExpectedSourceRevision=nil
	if _,err:=upsert(changed);!errors.Is(err,errRecordSourceDisabled){t.Fatalf("disabled source: %v",err)}
	cross.ExternalID="case/1"
	if _,err:=upsert(cross);!errors.Is(err,errRecordSourceDisabled){t.Fatalf("disabled source create: %v",err)}
	var keys int64
	if err:=db.Unscoped().Model(&model.RecordExternalKey{}).Where("user_id = ? AND source_id = ?",user.ID,source.ID).Count(&keys).Error;err!=nil||keys!=1{t.Fatalf("key count: %d %v",keys,err)}
}

func TestExternalSummaryIdentityScopeAndOrphanProtection(t *testing.T) {
	db:=beginTx(t,setupTestDB(t))
	user:=createTestUser(t,db)
	typ,err:=saveRecordType(db,user.ID,model.RecordKindSummary,0,0,recordTypeDraft{Name:"summary"})
	if err!=nil{t.Fatal(err)}
	a,err:=saveRecordSource(db,user.ID,0,0,"source A",false)
	if err!=nil{t.Fatal(err)}
	b,err:=saveRecordSource(db,user.ID,0,0,"source B",false)
	if err!=nil{t.Fatal(err)}
	input:=externalRecordDraft{Kind:model.RecordKindSummary,ExternalID:"same",Draft:recordDraft{
		TypeID:typ.ID,Title:"summary",ContentMarkdown:"text",PeriodStart:"2026-01-01",PeriodEnd:"2026-01-02",
	}}
	first,err:=upsertExternalRecord(db,user.ID,a.ID,input)
	if err!=nil||first.Status!="created"||first.Record.RecordedAt==nil{t.Fatalf("summary: %+v %v",first,err)}
	second,err:=upsertExternalRecord(db,user.ID,b.ID,input)
	if err!=nil||second.Status!="created"||second.Record.ID==first.Record.ID{t.Fatalf("source identity: %+v %v",second,err)}
	if err:=db.Unscoped().Where("user_id = ? AND source_id = ? AND external_id = ?",user.ID,a.ID,input.ExternalID).Delete(&model.RecordExternalKey{}).Error;err!=nil{t.Fatal(err)}
	if _,err:=upsertExternalRecord(db,user.ID,a.ID,input);!errors.Is(err,errRecordConflict){t.Fatalf("orphan duplicate: %v",err)}
	var count int64
	if err:=db.Unscoped().Model(&model.SummaryRecord{}).Where("user_id = ? AND source_id = ?",user.ID,a.ID).Count(&count).Error;err!=nil||count!=1{t.Fatalf("orphan count: %d %v",count,err)}
}
