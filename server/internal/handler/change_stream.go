package handler

import (
 "net/http"
 "time"
 "github.com/gin-gonic/gin"
)

// Stream is mounted behind session JWT and account assertion middleware.
func (h *ChangeHub) Stream(c *gin.Context) {
 expires, ok := c.Get("authExpiresAt")
 expiry, valid := expires.(time.Time)
 if !ok || !valid || !expiry.After(time.Now()) {
  c.AbortWithStatus(http.StatusUnauthorized); return
 }
 events, cancel, allowed := h.subscribe(c.GetUint("userID"))
 if !allowed { c.AbortWithStatus(http.StatusTooManyRequests); return }
 defer cancel()
 c.Header("Content-Type", "text/event-stream; charset=utf-8")
 c.Header("Cache-Control", "no-store, no-transform")
 c.Header("X-Accel-Buffering", "no")
 c.Status(http.StatusOK)
 scoped := c.Query("scope") == "domain"
 send := func(topic string) bool {
  topic = workspaceTopicForClient(topic, scoped)
  if _, err := c.Writer.WriteString("event: "+topic+"\ndata: {}\n\n"); err != nil { return false }
  c.Writer.Flush()
  return true
 }
 // Subscribe before ready; the subsequent client revalidation closes the gap.
 if !send("ready") { return }
 heartbeat := time.NewTicker(20*time.Second)
 defer heartbeat.Stop()
 lifetime := time.Until(expiry)
 if lifetime > 5*time.Minute { lifetime = 5*time.Minute }
 end := time.NewTimer(lifetime)
 defer end.Stop()
 for {
  select {
  case <-c.Request.Context().Done(): return
  case <-end.C: return
  case <-heartbeat.C:
   if _, err := c.Writer.WriteString(": heartbeat\n\n"); err != nil { return }
   c.Writer.Flush()
  case event := <-events:
   if !time.Now().Before(expiry) || !send(event) { return }
  }
 }
}
