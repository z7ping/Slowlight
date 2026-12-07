package handler

import "sync"

// ChangeHub distributes bounded account-scoped invalidations, not data.
type ChangeHub struct {
 mu sync.Mutex
 accounts map[uint]map[chan string]struct{}
 count int
}

const knowledgeChanged = "daily_knowledge.changed"
const workspaceChanged = "workspace.changed"
const sessionChanged = "session.changed"
const recordsChanged = "records.changed"

func NewChangeHub() *ChangeHub {
 return &ChangeHub{accounts: make(map[uint]map[chan string]struct{})}
}

func (h *ChangeHub) subscribe(account uint) (<-chan string, func(), bool) {
 h.mu.Lock()
 defer h.mu.Unlock()
 if account == 0 || h.count >= 1024 || len(h.accounts[account]) >= 8 {
  return nil, nil, false
 }
 ch := make(chan string, 8)
 if h.accounts[account] == nil { h.accounts[account] = make(map[chan string]struct{}) }
 h.accounts[account][ch] = struct{}{}
 h.count++
 return ch, func() {
  h.mu.Lock()
  defer h.mu.Unlock()
  if _, ok := h.accounts[account][ch]; !ok { return }
  delete(h.accounts[account], ch)
  h.count--
  if len(h.accounts[account]) == 0 { delete(h.accounts, account) }
 }, true
}

// NotifyWorkspace is the shared boundary for committed non-HTTP writers.
func (h *ChangeHub) NotifyWorkspace(account uint) { h.publish(account, workspaceChanged) }

func (h *ChangeHub) publish(account uint, topic string) {
 if h == nil { return }
 h.mu.Lock()
 defer h.mu.Unlock()
 for ch := range h.accounts[account] {
  select {
  case ch <- topic:
  default:
   for {
    select { case <-ch: continue; default: }
    break
   }
   ch <- "resync"
  }
 }
}
