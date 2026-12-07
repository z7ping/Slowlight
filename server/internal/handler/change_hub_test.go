package handler
import "testing"
func TestChangeHubAccountIsolationAndOverflow(t *testing.T) {
 hub := NewChangeHub()
 one, cancelOne, ok := hub.subscribe(1)
 if !ok { t.Fatal("subscribe one") }
 defer cancelOne()
 two, cancelTwo, ok := hub.subscribe(2)
 if !ok { t.Fatal("subscribe two") }
 defer cancelTwo()
 hub.publish(1, knowledgeChanged)
 select {
 case event := <-one:
  if event != knowledgeChanged { t.Fatal(event) }
 default: t.Fatal("missing event")
 }
 select { case <-two: t.Fatal("foreign event"); default: }
 for i:=0;i<9;i++ { hub.publish(1, knowledgeChanged) }
 select {
 case event := <-one:
  if event != "resync" { t.Fatal(event) }
 default: t.Fatal("missing resync")
 }
 cancelOne()
 cancelOne()
 hub.publish(1, knowledgeChanged)
 select { case <-one: t.Fatal("removed subscription received event"); default: }
}

func TestBackgroundWorkspaceNotification(t *testing.T) {
 hub := NewChangeHub()
 one, stop, ok := hub.subscribe(1)
 if !ok { t.Fatal("subscribe") }
 defer stop()
 other, cancel, ok := hub.subscribe(2)
 if !ok { t.Fatal("subscribe other") }
 defer cancel()
 hub.NotifyWorkspace(1)
 select { case got:=<-one: if got!=workspaceChanged { t.Fatal(got) }; default: t.Fatal("missing background notification") }
 select { case <-other: t.Fatal("foreign notification"); default: }
}
