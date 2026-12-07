package handler

import (
	"encoding/json"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
)

// These permissions are available only for explicitly bound source tokens
// when the operator enables the isolated action-ingest rollout.
const (
	scopeTaskIngest = "mcp:tasks:ingest"
	scopeHabitIngest = "mcp:habits:ingest"
)

func actionIngestScope(kind string) (string, bool) {
	switch kind {
	case "task":
		return scopeTaskIngest, true
	case "habit":
		return scopeHabitIngest, true
	default:
		return "", false
	}
}

// The staged external adapter requires an explicitly bound integration token.
// The session-based/local import workflow will be authorized separately.
func actionSourceGuard(c *gin.Context, sourceID uint, kind string) recordSourceGuard {
	scope, ok := actionIngestScope(kind)
	if !ok || !c.GetBool(integrationContextKey) {
		return func(*gorm.DB) error { return errRecordSourceForbidden }
	}
	return sourceGuard(c, sourceID, scope)
}

type actionSourceRequest struct {
	Kind string `json:"kind"`
	ExternalID string `json:"external_id"`
	ExpectedSourceRevision *int `json:"expected_source_revision"`
	Body json.RawMessage `json:"body"`
}

func parseActionSourceRequest(raw []byte) (actionCreateDraft, error) {
	var req actionSourceRequest
	if len(raw) > maxRecordWriteBytes || decodeRecordObject(raw, &req) != nil ||
		!validExternalRecordID(req.ExternalID) ||
		(req.ExpectedSourceRevision != nil && *req.ExpectedSourceRevision < 0) {
		return actionCreateDraft{}, errRecordInput
	}
	// Validate the same allowlisted DTO shape before entering the write core.
	// Domain/ownership validation remains inside the existing transaction.
	var target any
	switch req.Kind {
	case "task":
		target = &actionTaskBody{}
	case "habit":
		target = &actionHabitBody{}
	default:
		return actionCreateDraft{}, errRecordInput
	}
	if err := decodeRecordObject(req.Body, target); err != nil {
		return actionCreateDraft{}, err
	}
	return actionCreateDraft{
		Kind: req.Kind, ExternalID: req.ExternalID,
		ExpectedSourceRevision: req.ExpectedSourceRevision, Body: req.Body,
	}, nil
}

func sourceActionReceipt(result actionCreateResult) gin.H {
	key := result.Key
	return gin.H{
		"status": result.Status, "kind": key.Kind, "id": key.TargetID,
		"source_id": key.SourceID, "external_id": key.ExternalID,
		"source_revision": key.SourceRevision,
	}
}

// Shared per-item dispatcher for unified import. Existing output/summary
// DTO and authorization stay intact.
func (h *RecordSourceHandler) stagedSourceImportItem(c *gin.Context, userID, sourceID uint, raw []byte, hierarchyEnabled bool) (gin.H, error) {
	var object map[string]json.RawMessage
	if len(raw) > maxRecordWriteBytes || decodeRecordObject(raw, &object) != nil {
		return nil, errRecordInput
	}
	var kind string
	if err := json.Unmarshal(object["kind"], &kind); err != nil {
		return nil, errRecordInput
	}
	if _, action := actionIngestScope(kind); action {
		input, err := parseActionSourceRequest(raw)
		if err != nil {
			return nil, err
		}
		// JSON struct fields are case-insensitive, unlike the dispatch map.
		// Reject ambiguous envelopes rather than authorizing the wrong kind.
		if input.Kind != kind { return nil, errRecordInput }
		result, err := writeExternalAction(h.DB.WithContext(c.Request.Context()), userID, sourceID, input, hierarchyEnabled, actionSourceGuard(c, sourceID, input.Kind))
		if err != nil {
			return nil, err
		}
		return sourceActionReceipt(result), nil
	}
	input, err := parseRecordSourceRequest(raw)
	if err != nil {
		return nil, err
	}
	result, err := h.upsert(c, userID, sourceID, input)
	if err != nil {
		return nil, err
	}
	receipt := sourceRecordReceipt(result)
	delete(receipt, "description")
	delete(receipt, "content_markdown")
	return receipt, nil
}

// Reconcile a lost receipt by exact source, key and authorized kind. The
// response does not expose task/habit content, local edits or associations.
func (h *RecordSourceHandler) stagedSourceActionLookup(c *gin.Context, userID, sourceID uint, kind, externalID string) (gin.H, error) {
	if _, ok := actionIngestScope(kind); !ok {
		return nil, errRecordInput
	}
	result, err := readExternalActionKindGuarded(h.DB.WithContext(c.Request.Context()), userID, sourceID, kind, externalID, actionSourceGuard(c, sourceID, kind))
	if err != nil {
		return nil, err
	}
	return sourceActionReceipt(result), nil
}
