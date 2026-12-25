package handler

import "github.com/gin-gonic/gin"

// Explicit write-route inventory: a successful HTTP mutation is a hint to
// reread, not proof of a changed row. Idempotent successes may also notify.
// Integration-token and JWT requests use the authenticated userID set by
// the existing authorizers; never use a client-supplied account header.
var workspaceWriteRoutes = map[string]struct{}{
 "POST /api/inbox": {},
 "POST /api/lists": {},
 "PUT /api/lists/:id": {},
 "DELETE /api/lists/:id": {},
 "POST /api/lists/undo": {},
 "POST /api/tags": {},
 "PUT /api/tags/:id": {},
 "DELETE /api/tags/:id": {},
 "POST /api/tags/undo": {},
 "PUT /api/tag-links/:entity/:id": {},
 "POST /api/tasks": {},
 "PUT /api/tasks/:id": {},
 "DELETE /api/tasks/:id": {},
 "PATCH /api/tasks/:id/complete": {},
 "PATCH /api/tasks/:id/cancellation": {},
 "PATCH /api/tasks/:id/postpone": {},
 "POST /api/tasks/:id/subtasks": {},
 "PUT /api/tasks/:id/subtasks/:subtaskId": {},
 "PATCH /api/tasks/:id/subtasks/:subtaskId/toggle": {},
 "DELETE /api/tasks/:id/subtasks/:subtaskId": {},
 "POST /api/habits": {},
 "PUT /api/habits/:id": {},
 "DELETE /api/habits/:id": {},
 "POST /api/habits/:id/checkin": {},
 "DELETE /api/habits/:id/checkin": {},
 "PUT /api/habits/:id/occurrences": {},
 "POST /api/habits/:id/occurrences/import": {},
 "PUT /api/habits/:id/logs/:logId": {},
 "DELETE /api/habits/:id/logs/:logId": {},
 "POST /api/system-tags": {},
 "PUT /api/system-tags/:id": {},
 "DELETE /api/system-tags/:id": {},
 "POST /api/system-tags/undo": {},
 "POST /api/inbox/:id/move": {},
 "POST /api/reflections": {},
 "PATCH /api/reflections/:id": {},
 "POST /api/season-focuses": {},
 "PUT /api/season-focuses/:id": {},
 "DELETE /api/season-focuses/:id": {},
 "POST /api/trials": {},
 "PUT /api/trials/:id": {},
 "DELETE /api/trials/:id": {},
 "POST /api/saved-quotes": {},
 "DELETE /api/saved-quotes/:id": {},
 "POST /api/milestones": {},
 "PUT /api/milestones/:id": {},
 "DELETE /api/milestones/:id": {},
 "POST /api/reminder/rest-facts": {},
 "POST /api/reminder/start-work": {},
 "POST /api/reminder/start-rest": {},
 "POST /api/reminder/end-rest": {},
 "POST /api/reminder/skip-rest": {},
 "POST /api/caldav/sync": {},
 "POST /api/migration/execute": {},
 // Source import can contain task and habit actions as well as records.
 "PUT /api/record-sources/:id/records": {},
 "POST /api/record-sources/:id/records/import": {},
}

var sessionWriteRoutes = map[string]struct{}{
 "POST /api/sessions/start": {},
 "POST /api/sessions/end": {},
 "POST /api/sessions/pause": {},
 "POST /api/sessions/resume": {},
 "POST /api/migration/execute": {},
}

var recordWriteRoutes = map[string]struct{}{
 "POST /api/sync/record-intents": {},
 "POST /api/migration/execute": {},
 "POST /api/record-types": {},
 "PUT /api/record-types/:id": {},
 "POST /api/record-sources": {},
 "PUT /api/record-sources/:id": {},
 "POST /api/outputs": {},
 "PUT /api/outputs/:id": {},
 "DELETE /api/outputs/:id": {},
 "POST /api/outputs/:id/restore": {},
 "PUT /api/outputs/:id/links": {},
 "POST /api/summaries": {},
 "PUT /api/summaries/:id": {},
 "DELETE /api/summaries/:id": {},
 "POST /api/summaries/:id/restore": {},
 "PUT /api/summaries/:id/links": {},
 "PUT /api/record-sources/:id/records": {},
 "POST /api/record-sources/:id/records/import": {},
}

func (h *ChangeHub) WorkspaceChanges() gin.HandlerFunc {
 return func(c *gin.Context) {
  route := c.Request.Method+" "+c.FullPath()
  _, workspace := workspaceWriteRoutes[route]
  _, session := sessionWriteRoutes[route]
  _, record := recordWriteRoutes[route]
  c.Next()
  status := c.Writer.Status()
  if !(workspace || session || record) || c.IsAborted() || len(c.Errors) != 0 || (!c.Writer.Written() && status != 204) {
   return
  }
  if status >= 200 && status < 300 && c.GetUint("userID") != 0 {
   account := c.GetUint("userID")
   if workspace { h.publish(account, workspaceTopic(route)) }
   if session { h.publish(account, sessionChanged) }
   if record { h.publish(account, recordsChanged) }
  }
 }
}
