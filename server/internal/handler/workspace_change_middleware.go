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
}

func (h *ChangeHub) WorkspaceChanges() gin.HandlerFunc {
 return func(c *gin.Context) {
  _, tracked := workspaceWriteRoutes[c.Request.Method+" "+c.FullPath()]
  c.Next()
  status := c.Writer.Status()
  if !tracked || c.IsAborted() || len(c.Errors) != 0 || (!c.Writer.Written() && status != 204) {
   return
  }
  if status >= 200 && status < 300 && c.GetUint("userID") != 0 {
   h.publish(c.GetUint("userID"), workspaceChanged)
  }
 }
}
