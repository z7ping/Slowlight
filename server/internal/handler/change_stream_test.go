package handler

import (
 "bufio"
 "context"
 "net/http"
 "net/http/httptest"
 "testing"
 "time"

 "github.com/gin-gonic/gin"
)

func TestChangeStreamDeliveryAndExpiredIdentity(t *testing.T) {
 hub := NewChangeHub()
 router := gin.New()
 // Exercise real Gin streaming and flushing; JWT middleware has separate tests.
 router.GET("/events", func(c *gin.Context) {
  c.Set("userID", uint(1))
  expiry:=time.Now().Add(time.Minute)
  if c.Query("expired")=="1" { expiry=time.Now().Add(-time.Minute) }
  c.Set("authExpiresAt", expiry)
  hub.Stream(c)
 })
 server:=httptest.NewServer(router)
 defer server.Close()
 ctx,cancel:=context.WithTimeout(context.Background(),5*time.Second)
 defer cancel()
 req,err:=http.NewRequestWithContext(ctx,http.MethodGet,server.URL+"/events",nil)
 if err!=nil { t.Fatal(err) }
 res,err:=server.Client().Do(req)
 if err!=nil { t.Fatal(err) }
 defer res.Body.Close()
 if res.StatusCode!=200 || res.Header.Get("X-Accel-Buffering")!="no" { t.Fatal(res.StatusCode,res.Header) }
 scanner:=bufio.NewScanner(res.Body)
 next:=func(want string){
  t.Helper()
  if !scanner.Scan() || scanner.Text()!=want { t.Fatalf("want %q; got %q: %v",want,scanner.Text(),scanner.Err()) }
 }
 next("event: ready");next("data: {}");next("")
 hub.NotifyWorkspace(2)
 hub.publish(1,tasksChanged)
 next("event: workspace.changed");next("data: {}");next("")
 cancel()
 scopedCtx,scopedCancel:=context.WithTimeout(context.Background(),5*time.Second)
 defer scopedCancel()
 scopedReq,err:=http.NewRequestWithContext(scopedCtx,http.MethodGet,server.URL+"/events?scope=domain",nil)
 if err!=nil { t.Fatal(err) }
 scopedRes,err:=server.Client().Do(scopedReq)
 if err!=nil { t.Fatal(err) }
 defer scopedRes.Body.Close()
 scanner=bufio.NewScanner(scopedRes.Body)
 next("event: ready");next("data: {}");next("")
 hub.publish(1,tasksChanged)
 next("event: tasks.changed");next("data: {}");next("")
 hub.publish(1,habitsChanged)
 next("event: habits.changed");next("data: {}");next("")
 hub.NotifyWorkspace(1)
 next("event: workspace.changed");next("data: {}");next("")
 scopedCancel()
 expired,err:=server.Client().Get(server.URL+"/events?expired=1")
 if err!=nil { t.Fatal(err) }
 defer expired.Body.Close()
 if expired.StatusCode!=http.StatusUnauthorized { t.Fatal(expired.StatusCode) }
}
