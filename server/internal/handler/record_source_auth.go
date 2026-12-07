package handler

import (
	"errors"
	"net/http"
	"slices"
	"strconv"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

const ScopeRecordIngest = "mcp:records:ingest"
const recordIntegrationTokenKey = "recordIntegrationToken"
const recordSourcePath = "/api/record-sources/:id/records"

var errRecordSourceForbidden = errors.New("source permission denied")
var errRecordTokenInactive = errors.New("source token inactive")

func allowedSourceBoundScope(scope string) bool {
	switch scope {
	case ScopeRecordIngest, "mcp:outputs:read", "mcp:summaries:read",
		"mcp:tag-links:write", "mcp:tags:read",
		"mcp:tasks:read", "mcp:habits:read", "mcp:sessions:read":
		return true
	}
	return false
}

// A source token is a capability for this exact endpoint family, not a
// general account token. Supplemental scopes authorize initial links only.
func authorizeBoundRecordSource(c *gin.Context, db *gorm.DB, token model.IntegrationToken, route string) bool {
	switch route {
	case "GET " + recordSourcePath, "PUT " + recordSourcePath, "POST " + recordSourcePath + "/import":
	default:
		c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error":"来源令牌仅允许访问绑定来源的记录接口"})
		return false
	}
	id, err := strconv.ParseUint(c.Param("id"),10,64)
	if err != nil || id == 0 || token.RecordSourceID == nil || uint64(*token.RecordSourceID) != id {
		c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error":"来源权限不足"})
		return false
	}
	if err := checkActiveRecordToken(db,token,uint(id));err != nil {
		status := http.StatusUnauthorized
		if !errors.Is(err,errRecordTokenInactive) { status = http.StatusServiceUnavailable }
		c.AbortWithStatusJSON(status,gin.H{"error":"来源令牌或来源状态不可用"})
		return false
	}
	return true
}

func checkActiveRecordToken(db *gorm.DB, token model.IntegrationToken, sourceID uint) error {
	var source model.RecordSource
	err := db.Where("user_id = ? AND id = ? AND disabled_at IS NULL",token.UserID,sourceID).Take(&source).Error
	if errors.Is(err,gorm.ErrRecordNotFound) { return errRecordTokenInactive }
	return err
}

func sourceTokenFromContext(c *gin.Context) (model.IntegrationToken,bool) {
	raw, ok := c.Get(recordIntegrationTokenKey)
	if !ok { return model.IntegrationToken{},false }
	token, ok := raw.(model.IntegrationToken)
	return token, ok
}

// Recheck the persisted credential in each write/read transaction. A revocation
// waits for an already authorized transaction, but blocks all subsequent ones.
func sourceGuard(c *gin.Context, sourceID uint, extraScopes ...string) recordSourceGuard {
	if !c.GetBool(integrationContextKey) { return nil }
	return func(tx *gorm.DB) error {
		token,ok := sourceTokenFromContext(c)
		if !ok || token.RecordSourceID == nil || *token.RecordSourceID != sourceID || token.UserID != c.GetUint("userID") {
			return errRecordSourceForbidden
		}
		var current model.IntegrationToken
		err := tx.Clauses(clause.Locking{Strength:"UPDATE"}).
			Where("id = ? AND user_id = ? AND record_source_id = ? AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > ?)",
				token.ID, token.UserID, sourceID,time.Now().UTC()).Take(&current).Error
		if errors.Is(err,gorm.ErrRecordNotFound) { return errRecordTokenInactive }
		if err != nil { return err }
		if !slices.Contains(current.Scopes,ScopeRecordIngest) { return errRecordSourceForbidden }
		for _, scope := range extraScopes {
			if !slices.Contains(current.Scopes, scope) { return errRecordSourceForbidden }
		}
		return checkActiveRecordToken(tx,current,sourceID)
	}
}

func authorizeInitialRecordFields(c *gin.Context, input externalRecordDraft) error {
	if !c.GetBool(integrationContextKey) { return nil }
	token, ok := sourceTokenFromContext(c)
	if !ok { return errRecordSourceForbidden }
	has := func(scope string) bool { return slices.Contains(token.Scopes,scope) }
	if input.Draft.LocalNote != "" || len(input.Draft.TagIDs) != 0 || len(input.InitialLinks) != 0 {
		if !has("mcp:tag-links:write") { return errRecordSourceForbidden }
	}
	if len(input.Draft.TagIDs) != 0 && !has("mcp:tags:read") { return errRecordSourceForbidden }
	for _, link := range input.InitialLinks {
		switch link.Kind {
		case "task":
			if !has("mcp:tasks:read") { return errRecordSourceForbidden }
		case "habit":
			if !has("mcp:habits:read") { return errRecordSourceForbidden }
		case "session":
			if !has("mcp:sessions:read") { return errRecordSourceForbidden }
		default:
			return errRecordInput
		}
	}
	return nil
}
