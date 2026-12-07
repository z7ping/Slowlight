package handler
import ("testing"; "sync")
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

func TestChangeHubBoundedConcurrentPublishAndDisconnect(t *testing.T) {
 hub := NewChangeHub()
 var cancels []func()
 for i:=0;i<8;i++ {
  _, cancel, ok := hub.subscribe(1)
  if !ok { t.Fatal("early limit") }
  cancels=append(cancels,cancel)
 }
 if _,_,ok:=hub.subscribe(1);ok { t.Fatal("account limit exceeded") }
 var wg sync.WaitGroup
 for i:=0;i<8;i++ {
  wg.Add(1)
  go func(){defer wg.Done();for j:=0;j<100;j++{hub.NotifyWorkspace(1)}}()
 }
 for _, cancel:=range cancels { cancel();cancel() }
 wg.Wait()
 if hub.count!=0 || len(hub.accounts)!=0 { t.Fatal("subscription leak") }
 _, cancel, ok := hub.subscribe(1)
 if !ok { t.Fatal("capacity not returned") }
 cancel()
}
