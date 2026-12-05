package handler

import (
	"encoding/json"
	"errors"
	"fmt"
	"testing"

	"github.com/stretchr/testify/require"
	"gorm.io/gorm"

	"slowlight/internal/model"
)

func TestRecordIntentReceipts(t *testing.T){
	db:=beginTx(t,setupTestDB(t))
	t.Setenv("JWT_SECRET","record-intent-test")
	owner,other:=createTestUser(t,db),createTestUser(t,db)
	session,err:=generateToken(owner.ID);require.NoError(t,err)
	foreign,err:=generateToken(other.ID);require.NoError(t,err)
	typ,err:=saveRecordType(db,owner.ID,"summary",0,0,recordTypeDraft{Name:"summary"});require.NoError(t,err)
	r:=newTestGin()
	RegisterRecordIntentRoutes(r,NewRecordSourceHandler(db))
	path:="/api/sync/record-intents"
	body:=func(id,op string,recordID uint,payload string)string{
		return fmt.Sprintf(`{"account_id":%d,"request_id":%q,"kind":"summary","operation":%q,"record_id":%d,"body":%s}`,owner.ID,id,op,recordID,payload)
	}
	read:=func(id,raw string)string{
		return fmt.Sprintf("%s?account_id=%d&request_id=%s&request_hash=%s",path,owner.ID,id,recordIntentDigest([]byte(raw)))
	}
	create:=body("create-1","create",0,fmt.Sprintf(`{"type_id":%d,"title":"first","content_markdown":"text","period_start":"2026-01-01","period_end":"2026-01-02"}`,typ.ID))
	integrationRequest(t,r,"POST",path,foreign,create,403)
	integrationRequest(t,r,"GET",read("create-1",create),session,"",404)
	w:=integrationRequest(t,r,"POST",path,session,create,200)
	var first model.RecordIntentReceipt
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&first))
	require.NotZero(t,first.RecordID)
	require.Equal(t,1,first.LocalRevision)
	require.NotContains(t,w.Body.String(),"content_markdown")
	id:=first.RecordID
	patch:=body("patch-1","patch",id,`{"expected_revision":1,"title":"edited"}`)
	w=integrationRequest(t,r,"POST",path,session,patch,200)
	var changed model.RecordIntentReceipt
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&changed))
	require.Equal(t,2,changed.LocalRevision)
	// Late ACKs and replays return the original version, not the current row.
	w=integrationRequest(t,r,"GET",read("create-1",create),session,"",200)
	var replay model.RecordIntentReceipt
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&replay));require.Equal(t,1,replay.LocalRevision)
	w=integrationRequest(t,r,"POST",path,session,create,200)
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&replay));require.Equal(t,1,replay.LocalRevision)
	integrationRequest(t,r,"POST",path,session,patch+" ",409)
	integrationRequest(t,r,"GET",read("patch-1",patch+" "),session,"",409)
	integrationRequest(t,r,"GET",read("patch-1",patch),foreign,"",403)
	bad:=body("stale","patch",id,`{"expected_revision":1,"title":"stale"}`)
	integrationRequest(t,r,"POST",path,session,bad,409)
	_,err=lookupRecordIntent(db,owner.ID,"stale",recordIntentDigest([]byte(bad)))
	require.True(t,errors.Is(err,gorm.ErrRecordNotFound))
	remove:=body("delete-1","delete",id,`{"expected_revision":2,"expected_source_revision":0}`)
	w=integrationRequest(t,r,"POST",path,session,remove,200)
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&changed));require.True(t,changed.Deleted)
	restore:=body("restore-1","restore",id,`{"expected_revision":3,"expected_source_revision":0}`)
	integrationRequest(t,r,"POST",path,session,restore,200)
	w=integrationRequest(t,r,"POST",path,session,remove,200)
	require.NoError(t,json.Unmarshal(w.Body.Bytes(),&changed));require.True(t,changed.Deleted)
	current,err:=getRecord(db,owner.ID,"summary",id)
	require.NoError(t,err);require.Nil(t,current.DeletedAt);require.Equal(t,4,current.LocalRevision)
	require.Equal(t,"edited",current.Title)
	var count int64
	require.NoError(t,db.Model(&model.RecordIntentReceipt{}).Where("user_id = ?",owner.ID).Count(&count).Error)
	require.EqualValues(t,4,count)
}
