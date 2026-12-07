package handler

import (
	"encoding/json"
	"fmt"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	"slowlight/internal/model"
)

func TestExplicitAdditionalReadCapabilities(t *testing.T) {
	db := beginTx(t, setupTestDB(t))
	t.Setenv("JWT_SECRET", "additional-read-capabilities-test")
	owner, other := createTestUser(t, db), createTestUser(t, db)
	session, err := generateToken(owner.ID)
	require.NoError(t, err)
	otherSession, err := generateToken(other.ID)
	require.NoError(t, err)
	tokens := NewIntegrationTokenHandler(db)
	r := newTestGin()
	r.POST("/tokens", AuthMiddleware(), tokens.Create)
	r.GET("/api/tags/:id/usage", tokens.Authorize("mcp:tag-impact:read"), (&TagHandler{DB:db}).GetDeletionImpact)
	r.GET("/api/undo-receipt", tokens.Authorize("mcp:undo-receipts:read"), GetDeletionUndoReceipt(db))
	r.GET("/api/reminder/rest-facts", tokens.Authorize("mcp:rest-facts:read"), (&ReminderHandler{DB:db}).ListRestFacts)

	issue := func(session, body string) string {
		var result struct { Token string `json:"token"` }
		require.NoError(t, json.Unmarshal(integrationRequest(t,r,"POST","/tokens",session,body,201).Body.Bytes(),&result))
		return result.Token
	}
	old := issue(session,`{"name":"old","scopes":["mcp:tags:read","mcp:reminder:read"]}`)
	grant := issue(session,`{"name":"new","include_default_reads":false,"scopes":["mcp:tag-impact:read","mcp:undo-receipts:read","mcp:rest-facts:read"]}`)
	foreign := issue(otherSession,`{"name":"other","include_default_reads":false,"scopes":["mcp:tag-impact:read","mcp:undo-receipts:read","mcp:rest-facts:read"]}`)
	tag := model.Tag{UserID:owner.ID, Name:uniqueName("impact")}
	require.NoError(t,db.Create(&tag).Error)
	path := fmt.Sprintf("/api/tags/%d/usage", tag.ID)
	integrationRequest(t,r,"GET",path,old,"",403)
	integrationRequest(t,r,"GET",path,grant,"",200)
	integrationRequest(t,r,"GET",path,foreign,"",404)
	receipt, err := saveDeletionUndo(db,owner.ID,"list",map[string]int{"id":1})
	require.NoError(t,err)
	path = "/api/undo-receipt?kind=list&token="+receipt
	integrationRequest(t,r,"GET",path,old,"",403)
	integrationRequest(t,r,"GET",path,grant,"",200)
	integrationRequest(t,r,"GET",path,foreign,"",404)
	integrationRequest(t,r,"GET",path,grant,"",200)
	now := time.Now().UTC().Truncate(time.Second)
	fact := model.ReminderRestFact{UserID:owner.ID,ClientKey:"rest-00000000000000000000000000000001",DeviceID:fmt.Sprintf("%064x",1),StartedAt:now.Add(-time.Minute),EndedAt:now,DurationSeconds:60}
	require.NoError(t,db.Create(&fact).Error)
	path = "/api/reminder/rest-facts?client_key="+fact.ClientKey
	integrationRequest(t,r,"GET",path,old,"",403)
	integrationRequest(t,r,"GET",path,grant,"",200)
	integrationRequest(t,r,"GET",path,foreign,"",404)
	integrationRequest(t,r,"GET",path+fmt.Sprintf("&account_id=%d",other.ID),grant,"",403)
	integrationRequest(t,r,"GET",path,session,"",400)
	integrationRequest(t,r,"GET",path+fmt.Sprintf("&account_id=%d",owner.ID),session,"",200)
}
