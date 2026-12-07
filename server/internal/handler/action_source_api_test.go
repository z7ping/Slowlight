package handler

import (
	"encoding/json"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"
	"gorm.io/gorm"

	"slowlight/internal/model"
)

func TestStagedActionSourceRequest(t *testing.T) {
	input, err := parseActionSourceRequest([]byte(`{"kind":"task","external_id":"task-1","body":{"title":"x","list_id":1}}`))
	require.NoError(t, err)
	require.Equal(t, "task-1", input.ExternalID)
	require.Equal(t, "task", input.Kind)
	for _, raw := range []string{
		`{"kind":"task","external_id":"x","source_id":1,"body":{"title":"x","list_id":1}}`,
		`{"kind":"task","external_id":"x","body":{"title":"x","list_id":1,"is_completed":true}}`,
		`{"kind":"habit","external_id":"x","body":{"name":"x","logs":[]}}`,
		`{"kind":"task","external_id":"x","expected_source_revision":-1,"body":{}}`,
		`{"kind":"task","external_id":"x","body":null}`,
		`{"kind":"summary","external_id":"x","body":{}}`,
	} {
		_, err := parseActionSourceRequest([]byte(raw))
		require.ErrorIs(t, err, errRecordInput, raw)
	}
}

func TestStagedActionSourcePermissionAndReconciliation(t *testing.T) {
	db := beginTx(t, setupTestDB(t))
	owner := createTestUser(t, db)
	list := createTestList(t, db, owner.ID, "scoped action")
	source, err := saveRecordSource(db, owner.ID, 0, 0, "scoped source", false)
	require.NoError(t, err)
	token := model.IntegrationToken{
		UserID: owner.ID, TokenHash: refreshHash("staged-action-source-test"), Name: "test",
		Scopes: []string{ScopeRecordIngest}, RecordSourceID: &source.ID,
	}
	require.NoError(t, db.Create(&token).Error)
	c, _ := gin.CreateTestContext(httptest.NewRecorder())
	c.Request = httptest.NewRequest("POST", "/", nil)
	c.Set("userID", owner.ID)
	c.Set(integrationContextKey, true)
	c.Set(recordIntegrationTokenKey, token)
	h := NewRecordSourceHandler(db)
	body, err := json.Marshal(actionSourceRequest{
		Kind: "task", ExternalID: "task-1",
		Body: mustMarshalActionTestBody(t, actionTaskBody{Title:"private task title", ListID:list.ID}),
	})
	require.NoError(t, err)
	check := func(kind string) error {
		return recordTransaction(db, owner.ID, func(tx *gorm.DB, _ *time.Location) error {
			return actionSourceGuard(c, source.ID, kind)(tx)
		})
	}
	require.ErrorIs(t, check("task"), errRecordSourceForbidden)
	_, err = h.stagedSourceImportItem(c, owner.ID, source.ID, body, false)
	require.ErrorIs(t, err, errRecordSourceForbidden)
	// Simulate future explicit issuance. The production allowlist is unchanged.
	token.Scopes = []string{ScopeRecordIngest, scopeTaskIngest}
	require.NoError(t, db.Save(&token).Error)
	require.NoError(t, check("task"))
	require.ErrorIs(t, check("habit"), errRecordSourceForbidden)
	// Use the existing core in the surrounding test transaction; the actual
	// staged adapter is required to receive a root DB for post-commit effects.
	input, err := parseActionSourceRequest(body)
	require.NoError(t, err)
	result, err := createExternalAction(db, owner.ID, source.ID, input, false, actionSourceGuard(c, source.ID, "task"))
	require.NoError(t, err)
	require.Equal(t, "created", result.Status)
	receipt, err := h.stagedSourceActionLookup(c, owner.ID, source.ID, "task", input.ExternalID)
	require.NoError(t, err)
	require.Equal(t, result.Key.TargetID, receipt["id"])
	require.NotContains(t, receipt, "title")
	require.NotContains(t, receipt, "request_hash")
	_, err = h.stagedSourceActionLookup(c, owner.ID, source.ID, "habit", input.ExternalID)
	require.ErrorIs(t, err, errRecordSourceForbidden)
	token.Scopes = []string{ScopeRecordIngest, scopeTaskIngest, scopeHabitIngest}
	require.NoError(t, db.Save(&token).Error)
	_, err = h.stagedSourceActionLookup(c, owner.ID, source.ID, "habit", input.ExternalID)
	require.ErrorIs(t, err, gorm.ErrRecordNotFound)
	require.NoError(t, db.Model(&token).Update("revoked_at", time.Now()).Error)
	_, err = h.stagedSourceActionLookup(c, owner.ID, source.ID, "task", input.ExternalID)
	require.ErrorIs(t, err, errRecordTokenInactive)
	c.Set(integrationContextKey, false)
	require.ErrorIs(t, check("task"), errRecordSourceForbidden)
}

func mustMarshalActionTestBody(t *testing.T, value any) json.RawMessage {
	t.Helper()
	raw, err := json.Marshal(value)
	require.NoError(t, err)
	return raw
}
