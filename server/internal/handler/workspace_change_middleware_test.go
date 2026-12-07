package handler

import (
 "net/http/httptest"
 "testing"
 "github.com/gin-gonic/gin"
)

func TestWorkspaceChangesSuccessAndScope(t *testing.T) {
 hub := NewChangeHub()
 owner, closeOwner, _ := hub.subscribe(1)
 defer closeOwner()
 foreign, closeForeign, _ := hub.subscribe(2)
 defer closeForeign()
 r := gin.New()
 r.Use(hub.WorkspaceChanges())
 r.POST("/api/tasks", func(c *gin.Context) {
  if c.GetHeader("X-Test-Auth") != "yes" { c.AbortWithStatus(401); return }
  c.Set("userID", uint(1))
  if c.GetHeader("X-Test-Fail") == "yes" { c.JSON(409, gin.H{}); return }
  c.JSON(201, gin.H{})
 })
 r.DELETE("/api/tasks/:id", func(c *gin.Context) { c.Set("userID", uint(1)); c.Status(204) })
 r.POST("/api/sessions/end", func(c *gin.Context) { c.Set("userID", uint(1)); c.JSON(200, gin.H{}) })
 r.POST("/api/outputs", func(c *gin.Context) { c.Set("userID", uint(1)); c.JSON(201, gin.H{}) })
 r.GET("/api/tasks", func(c *gin.Context) { c.Set("userID", uint(1)); c.JSON(200, gin.H{}) })
 r.POST("/api/untracked", func(c *gin.Context) { c.Set("userID", uint(1)); c.JSON(200, gin.H{}) })
 call := func(method, path, auth, fail string) {
  req := httptest.NewRequest(method, path, nil)
  req.Header.Set("X-Test-Auth", auth)
  req.Header.Set("X-Test-Fail", fail)
  req.Header.Set("X-Slowlight-Account-ID", "2")
  r.ServeHTTP(httptest.NewRecorder(), req)
 }
 quiet := func() {
  t.Helper()
  select { case <-owner: t.Fatal("unexpected event"); default: }
  select { case <-foreign: t.Fatal("foreign event"); default: }
 }
 call("POST", "/api/tasks", "", ""); quiet()
 call("POST", "/api/tasks", "yes", "yes"); quiet()
 call("GET", "/api/tasks", "", ""); quiet()
 call("POST", "/api/untracked", "", ""); quiet()
 call("POST", "/api/tasks", "yes", "")
 select { case event := <-owner: if event != workspaceChanged { t.Fatal(event) }; default: t.Fatal("missing event") }
 quiet()
 call("POST", "/api/sessions/end", "yes", "")
 select { case event := <-owner: if event != sessionChanged { t.Fatal(event) }; default: t.Fatal("missing session event") }
 quiet()
 call("POST", "/api/outputs", "yes", "")
 select { case event := <-owner: if event != recordsChanged { t.Fatal(event) }; default: t.Fatal("missing record event") }
 quiet()
 call("DELETE", "/api/tasks/123", "yes", "")
 select { case event := <-owner: if event != workspaceChanged { t.Fatal(event) }; default: t.Fatal("missing 204 event") }
 quiet()
}
