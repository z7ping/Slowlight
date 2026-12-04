package handler

import (
	"errors"
	"strings"
	"testing"
	"time"

	"gorm.io/gorm"

	"slowlight/internal/model"
)

func TestRecordDraftValidation(t *testing.T) {
	now := time.Date(2026,12,4,12,0,0,0,time.UTC)
	loc := time.FixedZone("test",8*3600)
	base := recordDraft{TypeID:1,Title:" Result ",OccurredDate:"2026-12-04",TagIDs:[]uint{2,1,2}}
	got,err := validateRecordDraft("output",base,now,loc)
	if err!=nil || got.Title!="Result" || got.OccurredAt!=nil || len(got.TagIDs)!=2 || got.TagIDs[0]!=1 {
		t.Fatalf("valid date-only draft: %+v %v",got,err)
	}
	for _,bad := range []recordDraft{
		{TypeID:1,Title:" ",OccurredDate:"2026-12-04"},
		{TypeID:1,Title:"result",OccurredDate:"2026-02-30"},
		{TypeID:1,Title:"result",OccurredDate:"2026-12-05"},
		{TypeID:1,Title:"result",OccurredDate:"2026-12-04",SourceURL:"javascript:alert(1)"},
		{TypeID:1,Title:"result",OccurredDate:"2026-12-04",SourceURL:"https://user:secret@example.org"},
		{TypeID:1,Title:"result",OccurredDate:"2026-12-04",Description:strings.Repeat("a",256*1024+1)},
		{TypeID:1,Title:"result",OccurredDate:"2026-12-04",TagIDs:[]uint{0}},
		{TypeID:1,Title:"result",OccurredDate:"2026-12-04",OccurredAt:&now,PeriodStart:"2026-12-04"},
	} {
		if _,err:=validateRecordDraft("output",bad,now,loc); !errors.Is(err,errRecordInput) {
			t.Fatalf("invalid output accepted: %v",err)
		}
	}
	if _,err:=validateRecordDraft("summary",recordDraft{TypeID:1,Title:"summary",ContentMarkdown:"text",PeriodStart:"2026-12-04",PeriodEnd:"2026-12-03"},now,loc); !errors.Is(err,errRecordInput) {
		t.Fatal("reversed summary accepted")
	}
	if name,err:=recordName(" e\u0301 "); err!=nil || name!="é" { t.Fatalf("NFC name: %q %v",name,err) }
}

func TestRecordCoreManualLifecycle(t *testing.T) {
	db:=beginTx(t,setupTestDB(t))
	user:=createTestUser(t,db)
	other:=createTestUser(t,db)
	kind:=model.RecordKindOutput
	typ,err:=saveRecordType(db,user.ID,kind,0,0,recordTypeDraft{Name:"My type"})
	if err!=nil { t.Fatal(err) }
	if _,err:=saveRecordType(db,user.ID,kind,0,0,recordTypeDraft{Name:" My type "}); !errors.Is(err,errRecordConflict) { t.Fatalf("duplicate type: %v",err) }
	otherType,err:=saveRecordType(db,other.ID,kind,0,0,recordTypeDraft{Name:"My type"})
	if err!=nil { t.Fatal(err) }
	tag:=model.Tag{UserID:user.ID,Name:uniqueName("record_tag")}
	foreignTag:=model.Tag{UserID:other.ID,Name:uniqueName("record_tag")}
	for _,v:=range []*model.Tag{&tag,&foreignTag} { if err:=db.Create(v).Error;err!=nil {t.Fatal(err)} }
	at:=time.Now().UTC().Add(-time.Hour).Truncate(time.Microsecond)
	d:=recordDraft{TypeID:typ.ID,Title:"Output",OccurredDate:at.In(model.UserLocation(user.Timezone)).Format("2006-01-02"),OccurredAt:&at,TagIDs:[]uint{tag.ID}}
	bad:=d;bad.TypeID=otherType.ID
	if _,err:=createManualRecord(db,user.ID,kind,"wrong-type",bad);!errors.Is(err,gorm.ErrRecordNotFound){t.Fatalf("foreign type: %v",err)}
	bad=d;bad.TagIDs=[]uint{foreignTag.ID}
	if _,err:=createManualRecord(db,user.ID,kind,"wrong-tag",bad);!errors.Is(err,errRecordInput){t.Fatalf("foreign tag: %v",err)}
	row,err:=createManualRecord(db,user.ID,kind,"create-output",d)
	if err!=nil || row.ID==0 || row.LocalRevision!=1 || len(row.TagIDs)!=1 {t.Fatalf("create: %+v %v",row,err)}
	again,err:=createManualRecord(db,user.ID,kind,"create-output",d)
	if err!=nil || again.ID!=row.ID {t.Fatalf("replay: %+v %v",again,err)}
	bad=d;bad.Title="different"
	if _,err:=createManualRecord(db,user.ID,kind,"create-output",bad);!errors.Is(err,errRecordConflict){t.Fatalf("request collision: %v",err)}
	if _,err:=getRecord(db,other.ID,kind,row.ID);!errors.Is(err,gorm.ErrRecordNotFound){t.Fatalf("foreign read: %v",err)}
	list,err:=listRecords(db,user.ID,kind,0,10)
	if err!=nil || len(list)!=1 || list[0].ID!=row.ID {t.Fatalf("list: %+v %v",list,err)}
	countFacts:=func(want int64){
		t.Helper()
		var count int64
		err:=db.Model(&model.BehaviorEvent{}).Where("user_id = ? AND entity_type = ? AND entity_id = ? AND event_type = ? AND is_deleted = false",user.ID,"output",row.ID,"output_created").Count(&count).Error
		if err!=nil || count!=want {t.Fatalf("fact count %d want %d: %v",count,want,err)}
	}
	countFacts(1)
	original:=d
	d.OccurredAt=nil
	edited,err:=editManualRecord(db,user.ID,kind,row.ID,1,d)
	if err!=nil || edited.LocalRevision!=2 || edited.OccurredAt!=nil {t.Fatalf("edit: %+v %v",edited,err)}
	countFacts(0)
	if _,err:=editManualRecord(db,user.ID,kind,row.ID,1,d);!errors.Is(err,errRecordConflict){t.Fatalf("stale edit: %v",err)}
	if _,err:=createManualRecord(db,user.ID,kind,"create-output",d);!errors.Is(err,errRecordConflict){t.Fatalf("replay after edit: %v",err)}
	replayed,err:=createManualRecord(db,user.ID,kind,"create-output",original)
	if err!=nil || replayed.ID!=row.ID || replayed.LocalRevision!=2 || replayed.OccurredAt!=nil {t.Fatalf("original replay after edit: %+v %v",replayed,err)}
	readback,err:=readRecordByRequest(db,user.ID,kind,"create-output")
	if err!=nil || readback.ID!=row.ID || readback.LocalRevision!=2 {t.Fatalf("readback: %+v %v",readback,err)}
	deleted,err:=setRecordDeleted(db,user.ID,kind,row.ID,2,0,true)
	if err!=nil || deleted.DeletedAt==nil {t.Fatalf("delete: %+v %v",deleted,err)}
	if _,err:=getRecord(db,user.ID,kind,row.ID);!errors.Is(err,gorm.ErrRecordNotFound){t.Fatalf("deleted read: %v",err)}
	if _,err:=createManualRecord(db,user.ID,kind,"create-output",d);!errors.Is(err,errRecordDeleted){t.Fatalf("deleted replay: %v",err)}
	restored,err:=setRecordDeleted(db,user.ID,kind,row.ID,3,0,false)
	if err!=nil || restored.ID!=row.ID || restored.DeletedAt!=nil || restored.LocalRevision!=4 {t.Fatalf("restore: %+v %v",restored,err)}
	_,err=saveRecordType(db,user.ID,kind,typ.ID,typ.Revision,recordTypeDraft{Name:typ.Name,Disabled:true})
	if err!=nil {t.Fatal(err)}
	if _,err:=createManualRecord(db,user.ID,kind,"disabled-type",d);!errors.Is(err,gorm.ErrRecordNotFound){t.Fatalf("disabled type: %v",err)}
	countFacts(0)
}

func TestRecordCoreExternalOwnership(t *testing.T) {
	db:=beginTx(t,setupTestDB(t))
	user:=createTestUser(t,db)
	kind:=model.RecordKindSummary
	typ,err:=saveRecordType(db,user.ID,kind,0,0,recordTypeDraft{Name:"My summary"})
	if err!=nil {t.Fatal(err)}
	source,err:=saveRecordSource(db,user.ID,0,0,"My source",false)
	if err!=nil {t.Fatal(err)}
	ext:="stable-summary"
	s:=model.SummaryRecord{UserID:user.ID,TypeID:typ.ID,Title:"original",ContentMarkdown:"source text",PeriodStart:"2026-12-01",PeriodEnd:"2026-12-01",RecordedAt:time.Now().UTC(),SourceID:&source.ID,ExternalID:&ext,SourceRevision:1}
	if err:=db.Create(&s).Error;err!=nil {t.Fatal(err)}
	key:=model.RecordExternalKey{UserID:user.ID,SourceID:source.ID,ExternalID:ext,Kind:kind,RecordID:s.ID}
	if err:=db.Create(&key).Error;err!=nil {t.Fatal(err)}
	if _,err:=editManualRecord(db,user.ID,kind,s.ID,1,recordDraft{});!errors.Is(err,errRecordOwnership){t.Fatalf("source overwrite: %v",err)}
	row,err:=editRecordSupplement(db,user.ID,kind,s.ID,1,"local note",nil)
	if err!=nil || row.ContentMarkdown!=s.ContentMarkdown || row.Title!=s.Title || row.LocalNote!="local note" || row.LocalRevision!=2 || row.SourceRevision!=1 {t.Fatalf("supplement: %+v %v",row,err)}
	if _,err:=setRecordDeleted(db,user.ID,kind,s.ID,2,0,true);!errors.Is(err,errRecordConflict){t.Fatalf("stale source version: %v",err)}
	if _,err:=setRecordDeleted(db,user.ID,kind,s.ID,2,1,true);err!=nil {t.Fatal(err)}
	var tombstone model.RecordExternalKey
	if err:=db.Unscoped().Where("user_id = ? AND source_id = ? AND external_id = ?",user.ID,source.ID,ext).Take(&tombstone).Error;err!=nil || !tombstone.DeletedAt.Valid {t.Fatalf("missing key tombstone: %+v %v",tombstone,err)}
	restored,err:=setRecordDeleted(db,user.ID,kind,s.ID,3,1,false)
	if err!=nil || restored.ID!=s.ID || restored.SourceRevision!=2 || restored.LocalRevision!=4 || restored.DeletedAt!=nil {t.Fatalf("restore: %+v %v",restored,err)}
	if err:=db.Where("user_id = ? AND source_id = ? AND external_id = ?",user.ID,source.ID,ext).Take(&tombstone).Error;err!=nil {t.Fatal(err)}
}


func TestRecordRequestFingerprintContract(t *testing.T) {
	d:=recordDraft{TypeID:1,Title:"结果",OccurredDate:"2026-12-01",TagIDs:[]uint{1,2}}
	want:="v1:32b0189c583fb8b967c71e13463a2a6b12eb289755568b2963261c09a7a8e65a"
	if got:=recordRequestFingerprint("output",d);got!=want { t.Fatalf("fingerprint %s want %s",got,want) }
}

func TestRecordTypeVisualPresets(t *testing.T) {
	db:=beginTx(t,setupTestDB(t))
	user:=createTestUser(t,db)
	kind:=model.RecordKindOutput
	row,err:=saveRecordType(db,user.ID,kind,0,0,recordTypeDraft{Name:"visual",Icon:"📚",Color:"#1890ff"})
	if err!=nil || row.Color!="#1890FF" || row.Icon!="📚" { t.Fatalf("preset: %+v %v",row,err) }
	same,err:=saveRecordType(db,user.ID,kind,row.ID,row.Revision,recordTypeDraft{Name:row.Name,Icon:row.Icon,Color:"#1890ff"})
	if err!=nil || same.Revision!=row.Revision { t.Fatalf("equivalent visual edit: %+v %v",same,err) }
	for _,d:=range []recordTypeDraft{{Name:"invalid",Icon:"custom"},{Name:"invalid",Color:"#000000"}} {
		if _,err:=saveRecordType(db,user.ID,kind,0,0,d);!errors.Is(err,errRecordInput){t.Fatalf("invalid preset accepted: %v",err)}
	}
}
