package handler

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

// MigrationHandler 处理 dogfooding 阶段的本地数据合并预览。
// 预览端点只比较数据，绝不写入用户数据；执行端点将在同一契约下实现。
type MigrationHandler struct { DB *gorm.DB; hierarchyEnabled bool }

func NewMigrationHandler(db *gorm.DB, hierarchy ...bool) *MigrationHandler { return &MigrationHandler{DB: db, hierarchyEnabled: len(hierarchy) > 0 && hierarchy[0]} }

type MigrationSnapshot struct {
	SourceID       string             `json:"source_id"`
	ConflictPolicy string             `json:"conflict_policy"`
	ConflictChoices []MigrationConflictChoice `json:"conflict_choices"`
	PreviewVersion string `json:"preview_version"`
	Lists          []MigrationList    `json:"lists"`
	Tags           []MigrationTag     `json:"tags"`
	SystemTags     []MigrationTag     `json:"system_tags"`
	Habits         []MigrationHabit   `json:"habits"`
	Tasks          []MigrationTask    `json:"tasks"`
	Subtasks       []MigrationSubtask `json:"subtasks"`
	HabitLogs      []MigrationLog     `json:"habit_logs"`
	Sessions       []MigrationSession `json:"sessions"`
	RecordDomain *migrationRecordDomain `json:"record_domain,omitempty"`
	ObservationDomain *migrationObservationDomain `json:"observation_domain,omitempty"`
	FactDomain *migrationFactDomain `json:"fact_domain,omitempty"`
	TaskHierarchy *migrationTaskHierarchy `json:"task_hierarchy,omitempty"`
}
// UnmarshalJSON rejects unsupported top-level snapshot fields before preview,
// execution or receipt lookup. Keep legacy nested row decoding: habit goal
// history can contain local SQLite metadata that the existing protocol ignores.
// A distinct alias preserves the original JSON representation and fingerprints.
func (s *MigrationSnapshot) UnmarshalJSON(data []byte) error {
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(data, &fields); err != nil {
		return err
	}
	if fields == nil {
		return errors.New("migration snapshot must be an object")
	}
	for key := range fields {
		switch strings.ToLower(key) {
		case "source_id", "conflict_policy", "conflict_choices", "preview_version",
			"lists", "tags", "system_tags", "habits", "tasks", "subtasks", "habit_logs", "sessions", "record_domain", "task_hierarchy", "observation_domain", "fact_domain":
		default:
			return errors.New("unsupported migration snapshot field")
		}
	}
	type legacySnapshot MigrationSnapshot
	var decoded legacySnapshot
	if err := json.Unmarshal(data, &decoded); err != nil {
		return err
	}
	for _, task := range decoded.Tasks {
		if task.IsCancelled && (task.IsCompleted || task.CompletedAt != "") {
			return errors.New("已取消任务不能携带完成状态或完成时间")
		}
	}
	*s = MigrationSnapshot(decoded)
	for key := range fields {
		if strings.EqualFold(key,"record_domain") && s.RecordDomain == nil { return errRecordInput }
		if strings.EqualFold(key,"observation_domain") && s.ObservationDomain == nil { return errMigrationIncomplete }
		if strings.EqualFold(key,"fact_domain") && s.FactDomain == nil { return errMigrationIncomplete }
	}
	if s.RecordDomain != nil && s.SourceID == "" { return errRecordInput }
	if err := s.TaskHierarchy.validate(*s); err != nil { return err }
	if err := s.RecordDomain.validate(*s); err != nil { return err }
	if err := s.ObservationDomain.validate(*s); err != nil { return err }
	return s.FactDomain.validate(*s)
}

type MigrationSubtask struct {
	CreatedAt string `json:"created_at,omitempty"`
	UpdatedAt string `json:"updated_at,omitempty"`
	LocalID     uint   `json:"id"`
	TaskID      uint   `json:"task_id"`
	Title       string `json:"title"`
	IsCompleted bool   `json:"is_completed"`
	SortOrder   int    `json:"sort_order"`
}

type MigrationList struct {
	LocalID uint   `json:"id"`
	Name    string `json:"name"`
	Icon    string `json:"icon"`
	Color   string `json:"color"`
	IsInbox bool   `json:"is_inbox"`
}
type MigrationTag struct {
	DimensionKey model.DimensionKey `json:"dimension_key,omitempty"`
	SortOrder int `json:"sort_order,omitempty"`
	IsDefault bool `json:"is_default,omitempty"`
	LocalID uint   `json:"id"`
	Name    string `json:"name"`
	Icon    string `json:"icon"`
	Color   string `json:"color"`
}
type MigrationHabit struct {
	CreatedAt *time.Time `json:"created_at,omitempty"`
	UpdatedAt *time.Time `json:"updated_at,omitempty"`
	LocalID           uint   `json:"id"`
	Name              string `json:"name"`
	Icon              string `json:"icon"`
	Color             string `json:"color"`
	Frequency         string `json:"frequency"`
	RecordType string `json:"record_type"`
	RecordUnit string `json:"record_unit"`
	RecordTimeLabel string `json:"record_time_label"`
	ScheduleRule      string `json:"schedule_rule"`
    AllowMultiplePerDay bool `json:"allow_multiple_per_day"`
    GoalPeriod string `json:"goal_period"`
    GoalMetric string `json:"goal_metric"`
    GoalValue int `json:"goal_value"`
    GoalHistory []MigrationGoalRevision `json:"goal_history"`
	TargetDays        int    `json:"target_days"`
	PreferredPeriod   string `json:"preferred_period"`
	DurationMin       int    `json:"duration_min"`
	GenerateTask      bool   `json:"generate_task"`
	ShowCheckinDialog bool   `json:"show_checkin_dialog"`
	SpecificTime      string `json:"specific_time"`
	ReminderAt        string `json:"reminder_at"`
	SystemTagID       *uint  `json:"system_tag_id"`
}
type MigrationGoalRevision struct {
    Revision int `json:"revision"`
    GoalPeriod string `json:"goal_period"`
    GoalMetric string `json:"goal_metric"`
    GoalValue int `json:"goal_value"`
    RecordType string `json:"record_type"`
    RecordUnit string `json:"record_unit"`
    ScheduleRule string `json:"schedule_rule"`
    EffectiveAt string `json:"effective_at"`
}

type MigrationTask struct {
	CreatedAt string `json:"created_at,omitempty"`
	UpdatedAt string `json:"updated_at,omitempty"`
	RelatedQuestID *uint `json:"related_quest_id,omitempty"`
	LocalID         uint   `json:"id"`
	ListID          uint   `json:"list_id"`
	Title           string `json:"title"`
	Description     string `json:"description"`
	Priority        string `json:"priority"`
	IsCompleted     bool   `json:"is_completed"`
	IsCancelled     bool   `json:"is_cancelled,omitempty"`
	SortOrder       int    `json:"sort_order"`
	RepeatType      string `json:"repeat_type"`
	RepeatInterval  int    `json:"repeat_interval"`
	RepeatDays      string `json:"repeat_days"`
	TaskType        string `json:"task_type"`
	MoodBefore      int    `json:"mood_before"`
	MoodAfter       int    `json:"mood_after"`
	IsMilestone     bool   `json:"is_milestone"`
	ObsidianLink    string `json:"obsidian_link"`
	OutputLevel     string `json:"output_level"`
	DueDate         string `json:"due_date"`
	DueTime         string `json:"due_time"`
	CompletedAt     string `json:"completed_at"`
	ReminderAt      string `json:"reminder_at"`
	ReminderAdvance int    `json:"reminder_advance_minutes"`
	SystemTagID     *uint  `json:"system_tag_id"`
	TagIDs          []uint `json:"tag_ids"`
}
type MigrationLog struct {
	CreatedAt *time.Time `json:"created_at,omitempty"`
	ClientKey *string `json:"client_key,omitempty"`
	LocalID     uint   `json:"id"`
	HabitID     uint   `json:"habit_id"`
	TaskID      *uint  `json:"task_id"`
	Date        string `json:"date"`
	OccurrenceKey *string `json:"occurrence_key"`
	OccurredAt *time.Time `json:"occurred_at"`
	CountValue *int `json:"count_value"`
	Period      string `json:"period"`
	DurationMin int    `json:"duration_min"`
	Note        string `json:"note"`
}
type MigrationSession struct {
	CreatedAt *time.Time `json:"created_at,omitempty"`
	TargetMinutes int `json:"target_minutes,omitempty"`
	NaturallyCompleted bool `json:"naturally_completed,omitempty"`
	PausedAt *time.Time `json:"paused_at,omitempty"`
	PausedDurationSec int `json:"paused_duration_sec,omitempty"`
	Revision int `json:"revision,omitempty"`
	LocalID     uint   `json:"id"`
	SessionType string `json:"session_type"`
	TaskID      *uint  `json:"task_id"`
	SystemTagID *uint  `json:"system_tag_id"`
	StartedAt   string `json:"started_at"`
	EndedAt     string `json:"ended_at"`
	DurationSec int    `json:"duration_sec"`
	Device      string `json:"device"`
}

type MigrationConflictChoice struct {
	Entity string `json:"entity"`
	LocalID uint `json:"local_id"`
	Policy string `json:"policy"`
}

type MigrationConflict struct {
	Entity  string `json:"entity"`
	LocalID uint   `json:"local_id"`
	Name    string `json:"name"`
	Reason  string `json:"reason"`
	RemoteID uint `json:"remote_id,omitempty"`
	RemoteVersion string `json:"remote_version,omitempty"`
}

func (s MigrationSnapshot) Summary() map[string]int {
	counts := map[string]int{"lists": len(s.Lists), "tags": len(s.Tags), "system_tags": len(s.SystemTags), "habits": len(s.Habits), "tasks": len(s.Tasks), "subtasks": len(s.Subtasks), "habit_logs": len(s.HabitLogs), "sessions": len(s.Sessions)}
	for key, count := range s.RecordDomain.counts() { counts[key] = count }
	for key, count := range s.ObservationDomain.counts() { counts[key] = count }
	for key, count := range s.FactDomain.counts() { counts[key] = count }
	return counts
}

// validateMigrationCore rejects incomplete source graphs before either preview
// or execute. Receipt recovery continues to use the original snapshot fingerprint.
var errMigrationIncomplete = errors.New("迁移快照包含无效记录或未解析关联，未提交任何数据")

func migrationIdentitySet[T any](rows []T, id func(T) uint) (map[uint]bool, error) {
  result := make(map[uint]bool, len(rows))
  for _, row := range rows {
    key := id(row)
    if key == 0 || result[key] { return nil, errMigrationIncomplete }
    result[key] = true
  }
  return result, nil
}

func (s MigrationSnapshot) validateCore() error {
  lists,err:=migrationIdentitySet(s.Lists,func(r MigrationList)uint{return r.LocalID});if err!=nil{return err}
  tags,err:=migrationIdentitySet(s.Tags,func(r MigrationTag)uint{return r.LocalID});if err!=nil{return err}
  system,err:=migrationIdentitySet(s.SystemTags,func(r MigrationTag)uint{return r.LocalID});if err!=nil{return err}
  habits,err:=migrationIdentitySet(s.Habits,func(r MigrationHabit)uint{return r.LocalID});if err!=nil{return err}
  tasks,err:=migrationIdentitySet(s.Tasks,func(r MigrationTask)uint{return r.LocalID});if err!=nil{return err}
  if _,err:=migrationIdentitySet(s.Subtasks,func(r MigrationSubtask)uint{return r.LocalID});err!=nil{return err}
  if _,err:=migrationIdentitySet(s.HabitLogs,func(r MigrationLog)uint{return r.LocalID});err!=nil{return err}
  if _,err:=migrationIdentitySet(s.Sessions,func(r MigrationSession)uint{return r.LocalID});err!=nil{return err}
  ref:=func(ids map[uint]bool,id *uint)bool{return id==nil||ids[*id]}
  named:=func(name string)bool{return strings.TrimSpace(name)!=""}
  instant:=func(raw string)bool{if raw==""{return true};_,e:=time.Parse(time.RFC3339Nano,raw);return e==nil}
  for _,r:=range s.Lists{if !named(r.Name){return errMigrationIncomplete}}
  for _,r:=range s.Tags{if !named(r.Name){return errMigrationIncomplete}}
  for _,r:=range s.SystemTags{if !named(r.Name){return errMigrationIncomplete}}
  for _,r:=range s.Habits{if !named(r.Name)||!ref(system,r.SystemTagID){return errMigrationIncomplete}}
  for _,r:=range s.Tasks{
    if !named(r.Title)||!lists[r.ListID]||!ref(system,r.SystemTagID)||!instant(r.CompletedAt)||
      (r.DueDate!=""&&migrationFlexibleTime(r.DueDate)==nil)||(r.ReminderAt!=""&&migrationFlexibleTime(r.ReminderAt)==nil)||
      (r.RelatedQuestID!=nil&&(s.TaskHierarchy==nil||!ref(tasks,r.RelatedQuestID))){return errMigrationIncomplete}
    for _,id:=range r.TagIDs{if !tags[id]{return errMigrationIncomplete}}
  }
  for _,r:=range s.Subtasks{if !named(r.Title)||!tasks[r.TaskID]{return errMigrationIncomplete}}
  for _,r:=range s.HabitLogs{
    d,e:=time.Parse("2006-01-02",r.Date)
    if e!=nil||d.Format("2006-01-02")!=r.Date||!habits[r.HabitID]||!ref(tasks,r.TaskID){return errMigrationIncomplete}
  }
  for _,r:=range s.Sessions{
    start,e:=time.Parse(time.RFC3339Nano,r.StartedAt)
    if e!=nil||!named(r.SessionType)||!ref(tasks,r.TaskID)||!ref(system,r.SystemTagID){return errMigrationIncomplete}
    if r.EndedAt!=""{end,e:=time.Parse(time.RFC3339Nano,r.EndedAt);if e!=nil||end.Before(start){return errMigrationIncomplete}}
  }
  return nil
}

// migrationPreviewVersion binds a snapshot and the observed target conflicts.
// Recompute within the execution transaction to reject changes since preview.
func migrationPreviewVersion(snapshot MigrationSnapshot, conflicts []MigrationConflict) string {
	snapshot.ConflictPolicy = ""
	snapshot.ConflictChoices = nil
	snapshot.PreviewVersion = ""
	payload, _ := json.Marshal(struct {
		Snapshot MigrationSnapshot `json:"snapshot"`
		Conflicts []MigrationConflict `json:"conflicts"`
	}{snapshot, conflicts})
	return fmt.Sprintf("%x", sha256.Sum256(payload))
}

func migrationConflictKey(entity string, id uint) string {
	return fmt.Sprintf("%s:%d", entity, id)
}

// The new client requires an explicit choice for every observed conflict.
// Old clients retain their legacy global conflict_policy contract.
func migrationPolicies(snapshot MigrationSnapshot, conflicts []MigrationConflict) (map[string]string, error) {
	allowed := map[string]bool{"cloud": true, "local": true, "both": true}
	choices := make(map[string]string, len(conflicts))
	if snapshot.PreviewVersion != "" {
		for _, choice := range snapshot.ConflictChoices {
			key := migrationConflictKey(choice.Entity, choice.LocalID)
			if !allowed[choice.Policy] {
				return nil, errors.New("不支持的迁移冲突策略")
			}
			if _, exists := choices[key]; exists {
				return nil, errors.New("迁移冲突选择重复")
			}
			choices[key] = choice.Policy
		}
		if len(choices) != len(conflicts) {
			return nil, errors.New("尚有迁移冲突未处理")
		}
		for _, conflict := range conflicts {
			if !allowed[choices[migrationConflictKey(conflict.Entity, conflict.LocalID)]] {
				return nil, errors.New("迁移冲突选择已过期")
			}
		}
		return choices, nil
	}
	if len(conflicts) > 0 && !allowed[snapshot.ConflictPolicy] {
		return nil, errors.New("存在未处理冲突")
	}
	for _, conflict := range conflicts {
		choices[migrationConflictKey(conflict.Entity, conflict.LocalID)] = snapshot.ConflictPolicy
	}
	return choices, nil
}

// PreviewMigration 仅返回同名基础实体冲突，供客户端在执行前要求用户确认。
func (h *MigrationHandler) PreviewMigration(c *gin.Context) {
	userID := c.GetUint("userID")
	var snapshot MigrationSnapshot
	if err := c.ShouldBindJSON(&snapshot); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "迁移数据格式无效"})
		return
	}
	if err := snapshot.validateCore(); err != nil {
		c.JSON(http.StatusConflict, gin.H{"error": errMigrationIncomplete.Error(), "can_execute": false})
		return
	}
	if snapshot.TaskHierarchy != nil && !h.hierarchyEnabled {
		c.JSON(http.StatusConflict, gin.H{"error": "云端父子任务协议尚未启用，已保留本地数据", "can_execute": false})
		return
	}
	conflicts, collectErr := h.collectMigrationConflicts(userID, snapshot)
	if collectErr != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "云端冲突读取失败，请稍后重试"})
		return
	}
    // A new preview must not offer execution if this source has already uploaded
    // a different snapshot. The exact fingerprint is checked during execute.
    payload, _ := json.Marshal(snapshot)
    fingerprint := fmt.Sprintf("%x", sha256.Sum256(payload))
    var existing model.MigrationReport
    if err := h.DB.Where("user_id = ? AND (source_id = ? OR source_id = '') AND fingerprint <> ?",
        userID, snapshot.SourceID, fingerprint).First(&existing).Error; err == nil {
        c.JSON(http.StatusConflict, gin.H{"error": "该本地数据源已有迁移记录，请先核对云端数据再重新迁移", "can_execute": false})
        return
    } else if !errors.Is(err, gorm.ErrRecordNotFound) {
        c.JSON(http.StatusInternalServerError, gin.H{"error": "迁移历史读取失败，请重新检查", "can_execute": false})
        return
    }
	c.JSON(http.StatusOK, gin.H{"summary": snapshot.Summary(), "conflicts": conflicts, "preview_version": migrationPreviewVersion(snapshot, conflicts), "can_execute": true})
}

// ExecuteMigration 在没有未决冲突时把核心实体写入云端。
// 它使用单个数据库事务，确保不会留下半份迁移结果。
func (h *MigrationHandler) ExecuteMigration(c *gin.Context) {
	userID := c.GetUint("userID")
	var snapshot MigrationSnapshot
	if err := c.ShouldBindJSON(&snapshot); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "迁移数据格式无效"})
		return
	}
	if err := snapshot.validateCore(); err != nil {
		c.JSON(http.StatusConflict, gin.H{"error": errMigrationIncomplete.Error(), "can_execute": false})
		return
	}
	if snapshot.TaskHierarchy != nil && !h.hierarchyEnabled {
		c.JSON(http.StatusConflict, gin.H{"error": "云端父子任务协议尚未启用，已保留本地数据", "can_execute": false})
		return
	}
	snapshotJSON, err := json.Marshal(snapshot)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "迁移数据格式无效"})
		return
	}
	fingerprint := fmt.Sprintf("%x", sha256.Sum256(snapshotJSON))
	if len(snapshot.SourceID) > 64 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "迁移来源标识过长"})
		return
	}
	var report model.MigrationReport
	var created map[string]int
	var idMap interface{}
	var replayed bool
	var conflicts []MigrationConflict
	errUnresolvedConflict := errors.New("存在未处理冲突")
	errStalePreview := errors.New("迁移预览已过期，请重新扫描和确认")
	errMissingIDMap := errors.New("历史迁移报告缺少 ID 映射，已阻止重复导入，请先备份并核对云端数据")
	errChangedSnapshot := errors.New("同一本地数据源已有不同快照的迁移报告；请先核对云端差异，避免重复导入")

	listIDs, tagIDs, systemTagIDs, habitIDs, taskIDs, subtaskIDs, logIDs, sessionIDs := map[uint]uint{}, map[uint]uint{}, map[uint]uint{}, map[uint]uint{}, map[uint]uint{}, map[uint]uint{}, map[uint]uint{}, map[uint]uint{}
	hierarchyAliasIDs := map[uint]uint{}
	logCount, sessionCount := 0, 0
	err = h.DB.Transaction(func(tx *gorm.DB) error {
		// Lock the account across the lookup and commit so concurrent retries cannot duplicate data.
		if tx.Dialector.Name() == "postgres" {
			if err := tx.Exec("SELECT pg_advisory_xact_lock(?)", int64(userID)).Error; err != nil {
				return err
			}
		}
		var previous model.MigrationReport
		if err := tx.Where("user_id = ? AND fingerprint = ?", userID, fingerprint).First(&previous).Error; err == nil {
			var priorCreated map[string]int
			var priorIDMap map[string]map[string]uint
			if previous.IDMap == "" || json.Unmarshal([]byte(previous.IDMap), &priorIDMap) != nil ||
				json.Unmarshal([]byte(previous.Created), &priorCreated) != nil || priorIDMap == nil {
				return errMissingIDMap
			}
			report, created, idMap, replayed = previous, priorCreated, priorIDMap, true
			return nil
		} else if !errors.Is(err, gorm.ErrRecordNotFound) {
			return err
		}
        // A changed snapshot from the same local database must not import old rows twice.
        // Legacy reports have no source identifier; block automatic follow-up until reconciled.
        var previousSource model.MigrationReport
        check := tx.Where("user_id = ? AND (source_id = ? OR source_id = '')",
            userID, snapshot.SourceID).First(&previousSource)
        if check.Error == nil {
            return errChangedSnapshot
        }
        if !errors.Is(check.Error, gorm.ErrRecordNotFound) {
            return check.Error
        }
		// Serialize record-domain migration with other record writers as well as
		// existing source receipt locking. Legacy requests keep their old path.
		if snapshot.RecordDomain != nil || snapshot.ObservationDomain != nil || snapshot.FactDomain != nil {
			var account model.User
			if err := tx.Clauses(clause.Locking{Strength:"UPDATE"}).Select("id").Where("id = ?",userID).Take(&account).Error; err != nil { return err }
		}
		locked := MigrationHandler{DB: tx}
		var collectErr error
		conflicts, collectErr = locked.collectMigrationConflicts(userID, snapshot)
		if collectErr != nil { return collectErr }
		if snapshot.PreviewVersion != "" && migrationPreviewVersion(snapshot, conflicts) != snapshot.PreviewVersion {
			return errStalePreview
		}
		policies, policyErr := migrationPolicies(snapshot, conflicts)
		if policyErr != nil {
			return errUnresolvedConflict
		}
		policyFor := func(entity string, id uint) string {
			return policies[migrationConflictKey(entity, id)]
		}
		// The explicit per-item policy is always resolved against current conflicts.
		_ = policyFor
		if len(conflicts) > 0 {
			for _, item := range snapshot.Lists {
				if policyFor("list", item.LocalID) != "local" { continue }
				if err := h.backupMigrationName(tx, userID, "lists", item.Name); err != nil {
					return err
				}
			}
			for _, item := range snapshot.Tags {
				if policyFor("tag", item.LocalID) != "local" { continue }
				if err := h.backupMigrationName(tx, userID, "tags", item.Name); err != nil {
					return err
				}
			}
			for _, item := range snapshot.SystemTags {
				if policyFor("system_tag", item.LocalID) != "local" { continue }
				if err := h.backupMigrationName(tx, userID, "system_tags", item.Name); err != nil {
					return err
				}
			}
			for _, item := range snapshot.Habits {
				if policyFor("habit", item.LocalID) != "local" { continue }
				if err := h.backupMigrationName(tx, userID, "habits", item.Name); err != nil {
					return err
				}
			}
		}
		if len(conflicts) > 0 {
			for _, item := range snapshot.Lists {
				if policyFor("list", item.LocalID) != "cloud" { continue }
				var row model.List
				if strings.TrimSpace(item.Name) != "" && tx.Where("user_id = ? AND name = ?", userID, item.Name).First(&row).Error == nil {
					listIDs[item.LocalID] = row.ID
				}
			}
			for _, item := range snapshot.Tags {
				if policyFor("tag", item.LocalID) != "cloud" { continue }
				var row model.Tag
				if strings.TrimSpace(item.Name) != "" && tx.Where("user_id = ? AND name = ?", userID, item.Name).First(&row).Error == nil {
					tagIDs[item.LocalID] = row.ID
				}
			}
			for _, item := range snapshot.SystemTags {
				if policyFor("system_tag", item.LocalID) != "cloud" { continue }
				var row model.SystemTag
				if strings.TrimSpace(item.Name) != "" && tx.Where("user_id = ? AND name = ?", userID, item.Name).First(&row).Error == nil {
					systemTagIDs[item.LocalID] = row.ID
				}
			}
			for _, item := range snapshot.Habits {
				if policyFor("habit", item.LocalID) != "cloud" { continue }
				var row model.Habit
				if strings.TrimSpace(item.Name) != "" && tx.Where("user_id = ? AND name = ?", userID, item.Name).First(&row).Error == nil {
					habitIDs[item.LocalID] = row.ID
				}
			}
		}
		for _, item := range snapshot.Lists {
			if listIDs[item.LocalID] != 0 {
				continue
			}
			if strings.TrimSpace(item.Name) == "" {
				continue
			}
			name := item.Name
			if policyFor("list", item.LocalID) == "both" {
				var nameErr error
				name, nameErr = h.migrationCopyName(tx, userID, "lists", item.Name)
				if nameErr != nil { return nameErr }
			}
			row := model.List{UserID: userID, Name: name, Icon: item.Icon, Color: item.Color, IsInbox: item.IsInbox}
			if row.Icon == "" {
				row.Icon = "📋"
			}
			if row.Color == "" {
				row.Color = "#1890ff"
			}
			if err := tx.Create(&row).Error; err != nil {
				return err
			}
			listIDs[item.LocalID] = row.ID
		}
		for _, item := range snapshot.Tags {
			if tagIDs[item.LocalID] != 0 {
				continue
			}
			if strings.TrimSpace(item.Name) == "" {
				continue
			}
			name := item.Name
			if policyFor("tag", item.LocalID) == "both" {
				var nameErr error
				name, nameErr = h.migrationCopyName(tx, userID, "tags", item.Name)
				if nameErr != nil { return nameErr }
			}
			row := model.Tag{UserID: userID, Name: name, Color: item.Color}
			if row.Color == "" {
				row.Color = "#0075de"
			}
			if err := tx.Create(&row).Error; err != nil {
				return err
			}
			tagIDs[item.LocalID] = row.ID
		}
		for _, item := range snapshot.SystemTags {
			if systemTagIDs[item.LocalID] != 0 {
				continue
			}
			if strings.TrimSpace(item.Name) == "" {
				continue
			}
			name := item.Name
			if policyFor("system_tag", item.LocalID) == "both" {
				var nameErr error
				name, nameErr = h.migrationCopyName(tx, userID, "system_tags", item.Name)
				if nameErr != nil { return nameErr }
			}
			row := model.SystemTag{UserID: userID, Name: name, Icon: item.Icon, Color: item.Color, DimensionKey:item.DimensionKey, SortOrder:item.SortOrder, IsDefault:item.IsDefault}
			if row.Icon == "" {
				row.Icon = "🏷️"
			}
			if row.Color == "" {
				row.Color = "#1890ff"
			}
			if err := tx.Create(&row).Error; err != nil {
				return err
			}
			systemTagIDs[item.LocalID] = row.ID
		}
		for _, item := range snapshot.Habits {
			if habitIDs[item.LocalID] != 0 {
				continue
			}
			if strings.TrimSpace(item.Name) == "" {
				continue
			}
			name := item.Name
			if policyFor("habit", item.LocalID) == "both" {
				var nameErr error
				name, nameErr = h.migrationCopyName(tx, userID, "habits", item.Name)
				if nameErr != nil { return nameErr }
			}
			row := model.Habit{UserID: userID, Name: name, Icon: item.Icon, Color: item.Color, Frequency: item.Frequency, ScheduleRule: item.ScheduleRule, RecordType: item.RecordType, RecordUnit: item.RecordUnit, RecordTimeLabel: item.RecordTimeLabel, AllowMultiplePerDay:item.AllowMultiplePerDay, GoalPeriod:item.GoalPeriod, GoalMetric:item.GoalMetric, GoalValue:item.GoalValue, TargetDays: item.TargetDays, PreferredPeriod: item.PreferredPeriod, DurationMin: item.DurationMin, GenerateTask: item.GenerateTask, ShowCheckinDialog: item.ShowCheckinDialog, SpecificTime: item.SpecificTime, ReminderAt: item.ReminderAt}
			if item.CreatedAt != nil { row.CreatedAt = *item.CreatedAt }
			if item.UpdatedAt != nil { row.UpdatedAt = *item.UpdatedAt }
			if item.SystemTagID != nil && systemTagIDs[*item.SystemTagID] != 0 {
				mapped := systemTagIDs[*item.SystemTagID]
				row.SystemTagID = &mapped
			}
			if row.Icon == "" {
				row.Icon = "✅"
			}
			if row.Color == "" {
				row.Color = "#52c41a"
			}
			if row.Frequency == "" {
				row.Frequency = "daily"
			}
			if row.ReminderAt == "" {
                row.ReminderAt = "{}"
            }
            schedule, err := validateHabitSchedule(row.ScheduleRule)
            if err != nil { return err }
            row.ScheduleRule = schedule
            if row.GoalPeriod=="" {row.GoalPeriod="none"}
            if row.GoalMetric=="" {row.GoalMetric="events"}
            if err := validateHabitGoal(row.GoalPeriod,row.GoalMetric,row.GoalValue);err!=nil{return err}
            if err := tx.Create(&row).Error; err != nil {
                return err
            }
            // The source revision log is authoritative only for periods
            // actually saved there. Preserve revisions as-is and validate
            // every field; legacy snapshots with no log remain unknown.
            previous := 0
            for _,version := range item.GoalHistory {
                if version.Revision<=previous || version.Revision<1 {
                    return fmt.Errorf("迁移目标版本顺序错误")
                }
                previous=version.Revision
                when,err:=time.Parse(time.RFC3339Nano,version.EffectiveAt)
                if err!=nil {return fmt.Errorf("迁移目标版本时间无效")}
                if err:=validateHabitGoal(version.GoalPeriod,version.GoalMetric,version.GoalValue);err!=nil{return err}
                if !validHabitRecordType(version.RecordType) {
                    return fmt.Errorf("迁移目标版本记录类型无效")
                }
                ruleText,err:=validateHabitSchedule(version.ScheduleRule)
                if err!=nil{return err}
                revision:=model.HabitGoalRevision{
                    UserID:userID,HabitID:row.ID,Revision:version.Revision,
                    GoalPeriod:version.GoalPeriod,GoalMetric:version.GoalMetric,
                    GoalValue:version.GoalValue,RecordType:version.RecordType,
                    RecordUnit:version.RecordUnit,ScheduleRule:ruleText,
                    EffectiveAt:when.UTC(),
                }
                if err:=tx.Create(&revision).Error;err!=nil{return err}
            }
			habitIDs[item.LocalID] = row.ID
		}
		if h.hierarchyEnabled {
			var locked model.User
			if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).Select("id").First(&locked, userID).Error; err != nil { return err }
		}
		for _, item := range snapshot.Tasks {
			listID := listIDs[item.ListID]
			if listID == 0 || strings.TrimSpace(item.Title) == "" {
				continue
			}
			row := model.Task{UserID: userID, ListID: listID, Title: item.Title, Description: item.Description, Priority: item.Priority, IsCompleted: item.IsCompleted, IsCancelled: item.IsCancelled, SortOrder: item.SortOrder, RepeatType: item.RepeatType, RepeatInterval: item.RepeatInterval, RepeatDays: item.RepeatDays, TaskType: item.TaskType, MoodBefore: item.MoodBefore, MoodAfter: item.MoodAfter, IsMilestone: item.IsMilestone, ObsidianLink: item.ObsidianLink, OutputLevel: item.OutputLevel}
			if err := applyMigrationTaskTimes(&row, item.CreatedAt, item.UpdatedAt); err != nil { return err }
			row.DueDate = migrationFlexibleTime(item.DueDate)
			row.ReminderAt = migrationFlexibleTime(item.ReminderAt)
			row.ReminderAdvanceMinutes = item.ReminderAdvance
			if item.DueTime != "" {
				dueTime := item.DueTime
				row.DueTime = &dueTime
			}
			if item.CompletedAt != "" {
				completedAt, parseErr := time.Parse(time.RFC3339Nano, item.CompletedAt)
				if parseErr != nil && snapshot.TaskHierarchy != nil { return errTaskHierarchyConflict }
				if parseErr == nil { row.CompletedAt = &completedAt }
			}
			if item.SystemTagID != nil && systemTagIDs[*item.SystemTagID] != 0 {
				mapped := systemTagIDs[*item.SystemTagID]
				row.SystemTagID = &mapped
			}
			for _, localTagID := range item.TagIDs {
				if mapped := tagIDs[localTagID]; mapped != 0 {
					row.Tags = append(row.Tags, model.Tag{ID: mapped})
				}
			}
			if row.Priority == "" {
				row.Priority = "none"
			}
			if row.RepeatType == "" {
				row.RepeatType = "none"
			}
			if row.RepeatInterval == 0 {
				row.RepeatInterval = 1
			}
			if row.TaskType == "" {
				row.TaskType = "daily"
			}
			if err := tx.Create(&row).Error; err != nil {
				return err
			}
			taskIDs[item.LocalID] = row.ID
		}
		if snapshot.TaskHierarchy != nil {
			if err := importTaskHierarchy(tx, userID, snapshot, taskIDs, hierarchyAliasIDs); err != nil { return err }
		}
		for _, item := range snapshot.Subtasks {
			taskID := taskIDs[item.TaskID]
			if taskID == 0 || strings.TrimSpace(item.Title) == "" {
				continue
			}
			if h.hierarchyEnabled {
				parent, err := loadHierarchyTask(tx, userID, taskID)
				if err != nil { return err }
				row := model.Task{UserID: userID, ListID: parent.ListID, Title: item.Title,
					IsCompleted: item.IsCompleted, SortOrder: item.SortOrder, RepeatType: "none"}
				if err := applyMigrationTaskTimes(&row, item.CreatedAt, item.UpdatedAt); err != nil { return err }
				if err := createHierarchyTask(tx, &row, &parent.ID); err != nil { return err }
				subtaskIDs[item.LocalID] = *row.LegacySubtaskID
			} else {
				row := model.Subtask{TaskID: taskID, Title: item.Title, IsCompleted: item.IsCompleted, SortOrder: item.SortOrder}
				if err := tx.Create(&row).Error; err != nil { return err }
				subtaskIDs[item.LocalID] = row.ID
			}
		}
		for _, item := range snapshot.HabitLogs {
			habitID := habitIDs[item.HabitID]
			if habitID == 0 || item.Date == "" {
				continue
			}
			var taskID *uint
			if item.TaskID != nil {
				if mapped := taskIDs[*item.TaskID]; mapped != 0 {
					taskID = &mapped
				}
			}
			row := model.HabitLog{HabitID: habitID, TaskID: taskID, Date: item.Date, OccurrenceKey: item.OccurrenceKey, OccurredAt: item.OccurredAt, CountValue: item.CountValue, Period: item.Period, DurationMin: item.DurationMin, Note: item.Note}
			if item.CreatedAt != nil { row.CreatedAt = *item.CreatedAt }
			row.ClientKey = item.ClientKey
			if err := tx.Create(&row).Error; err != nil {
				return err
			}
			logIDs[item.LocalID] = row.ID
			logCount++
		}
		for _, item := range snapshot.Sessions {
			startedAt, err := time.Parse(time.RFC3339, item.StartedAt)
			if err != nil || item.SessionType == "" {
				continue
			}
			row := model.WorkSession{UserID: userID, SessionType: item.SessionType, StartedAt: startedAt, DurationSec: item.DurationSec, Device: item.Device, TargetMinutes:item.TargetMinutes, NaturallyCompleted:item.NaturallyCompleted, PausedAt:item.PausedAt, PausedDurationSec:item.PausedDurationSec, Revision:item.Revision}
			if item.CreatedAt != nil { row.CreatedAt = *item.CreatedAt }
			if item.EndedAt != "" {
				if endedAt, parseErr := time.Parse(time.RFC3339, item.EndedAt); parseErr == nil {
					row.EndedAt = &endedAt
				}
			}
			if item.TaskID != nil && taskIDs[*item.TaskID] != 0 {
				mapped := taskIDs[*item.TaskID]
				row.TaskID = &mapped
			}
			if item.SystemTagID != nil && systemTagIDs[*item.SystemTagID] != 0 {
				mapped := systemTagIDs[*item.SystemTagID]
				row.SystemTagID = &mapped
			}
			if err := tx.Create(&row).Error; err != nil {
				return err
			}
			sessionIDs[item.LocalID] = row.ID
			sessionCount++
		}
		created = map[string]int{"lists": len(listIDs), "tags": len(tagIDs), "system_tags": len(systemTagIDs), "habits": len(habitIDs), "tasks": len(taskIDs), "subtasks": len(subtaskIDs), "habit_logs": logCount, "sessions": sessionCount}
        // Never report success for a partially mapped legacy or modern snapshot.
        if len(logIDs) != logCount || len(sessionIDs) != sessionCount { return errMigrationIncomplete }
        for key, count := range snapshot.Summary() {
            if actual, ok := created[key]; ok && actual != count { return errMigrationIncomplete }
        }
		mapped := gin.H{"lists": listIDs, "tags": tagIDs, "system_tags": systemTagIDs, "habits": habitIDs, "tasks": taskIDs, "subtasks": subtaskIDs, "habit_logs": logIDs, "sessions": sessionIDs}
		if snapshot.TaskHierarchy != nil {
			mapped["hierarchy_aliases"] = hierarchyAliasIDs
			for key, count := range snapshot.Summary() {
				if actual, ok := created[key]; ok && actual != count { return errTaskHierarchyConflict }
			}
		}
		if snapshot.RecordDomain != nil {
			// New-domain migration must not commit a partial legacy graph.
			for key, count := range snapshot.Summary() {
				if actual, ok := created[key]; ok && actual != count { return errRecordConflict }
			}
			recordIDs, err := importRecordMigration(tx,userID,snapshot.RecordDomain,policies,map[string]map[uint]uint{
				"tag":tagIDs,"system_tag":systemTagIDs,"task":taskIDs,"habit":habitIDs,"session":sessionIDs,
			})
			if err != nil { return err }
			for key, value := range recordIDs { mapped[key] = value }
			for key, count := range snapshot.RecordDomain.counts() { created[key] = count }
		}
		if snapshot.ObservationDomain != nil {
			obsIDs, err := importObservationMigration(tx,userID,snapshot.ObservationDomain,map[string]map[uint]uint{"habit":habitIDs,"session":sessionIDs,"tag":tagIDs,"system_tag":systemTagIDs})
			if err != nil { return err }
			for key, value := range obsIDs { mapped[key] = value }
			for key, count := range snapshot.ObservationDomain.counts() { created[key] = count }
		}
		if snapshot.FactDomain != nil {
			factIDs, err := importFactMigration(tx,userID,snapshot,map[string]map[uint]uint{"task":taskIDs,"habit":habitIDs,"session":sessionIDs,"system_tag":systemTagIDs,"habit_log":logIDs})
			if err != nil { return err }
			for key, value := range factIDs { mapped[key] = value }
			for key, count := range snapshot.FactDomain.counts() { created[key] = count }
		}
		createdJSON, err := json.Marshal(created)
		if err != nil { return err }
		idMap = mapped
		idMapJSON, err := json.Marshal(idMap)
		if err != nil {
			return err
		}
		// Commit business entities and replay receipt in the same transaction.
		report = model.MigrationReport{UserID: userID, ConflictPolicy: snapshot.ConflictPolicy, Status: "succeeded", Fingerprint: fingerprint, Created: string(createdJSON), IDMap: string(idMapJSON), SourceID: snapshot.SourceID}
		return tx.Create(&report).Error
	})
	if err != nil {
		if errors.Is(err, errMigrationIncomplete) {
			c.JSON(http.StatusConflict, gin.H{"error": errMigrationIncomplete.Error(), "can_execute": false})
			return
		}
		if errors.Is(err, errUnresolvedConflict) || errors.Is(err, errStalePreview) {
			c.JSON(http.StatusConflict, gin.H{"error": err.Error(), "conflicts": conflicts})
			return
		}
		if errors.Is(err, errRecordConflict) || errors.Is(err, errRecordInput) || errors.Is(err, errTaskHierarchyConflict) || errors.Is(err, gorm.ErrDuplicatedKey) {
			c.JSON(http.StatusConflict, gin.H{"error":"成果或总结迁移身份/关联冲突，原数据未覆盖，请重新核对"})
			return
		}
		if errors.Is(err, errMissingIDMap) || errors.Is(err, errChangedSnapshot) {
			c.JSON(http.StatusConflict, gin.H{"error": err.Error()})
			return
		}
		if snapshot.RecordDomain != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "成果与总结迁移执行失败，事务已回滚"})
			return
		}
		c.JSON(http.StatusInternalServerError, gin.H{"error": "迁移执行失败: " + err.Error()})
		return
	}
	message := "数据迁移完成"
	if replayed {
		message = "相同迁移已完成"
	}
	c.JSON(http.StatusOK, gin.H{"message": message, "created": created, "report": report, "id_map": idMap})
}

// RecoverMigration only fetches a committed receipt; it never writes/imports entities.
func (h *MigrationHandler) RecoverMigration(c *gin.Context) {
	var snapshot MigrationSnapshot
	if err := c.ShouldBindJSON(&snapshot); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "迁移恢复快照格式无效"})
		return
	}
	payload, err := json.Marshal(snapshot)
	if err != nil { c.JSON(http.StatusBadRequest, gin.H{"error": "迁移恢复快照格式无效"}); return }
	fingerprint := fmt.Sprintf("%x", sha256.Sum256(payload))
	var report model.MigrationReport
	if err := h.DB.Where("user_id = ? AND fingerprint = ? AND status = ?",
		c.GetUint("userID"), fingerprint, "succeeded").First(&report).Error; err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "未查到这次迁移的已提交回执，当前结果仍未确认；不会自动重新导入"})
		return
	}
	var idMap map[string]map[string]uint
	var created map[string]int
	if report.IDMap == "" || json.Unmarshal([]byte(report.IDMap), &idMap) != nil || idMap == nil ||
		json.Unmarshal([]byte(report.Created), &created) != nil {
		c.JSON(http.StatusConflict, gin.H{"error": "迁移回执缺少完整映射，已停止自动恢复"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"id_map": idMap, "created": created, "report": report})
}

func (h *MigrationHandler) GetLatestReport(c *gin.Context) {
	var report model.MigrationReport
	if err := h.DB.Where("user_id = ?", c.GetUint("userID")).Order("created_at DESC").First(&report).Error; err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "暂无迁移报告"})
		return
	}
	c.JSON(http.StatusOK, report)
}

func (h *MigrationHandler) GetReports(c *gin.Context) {
	var reports []model.MigrationReport
	if err := h.DB.Where("user_id = ?", c.GetUint("userID")).Order("created_at DESC").Limit(20).Find(&reports).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "获取迁移报告失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"reports": reports})
}

func migrationFlexibleTime(value string) *model.FlexibleTime {
	if value == "" {
		return nil
	}
	data, _ := json.Marshal(value)
	var result model.FlexibleTime
	if result.UnmarshalJSON(data) != nil {
		return nil
	}
	return &result
}

// migrationCopyName reserves a non-conflicting name for the extra local copy.
func (h *MigrationHandler) migrationCopyName(tx *gorm.DB, userID uint, table, name string) (string, error) {
	base := name + "（本地副本）"
	for index := 1; index <= 10000; index++ {
		candidate := base
		if index > 1 { candidate = fmt.Sprintf("%s（本地副本 %d）", name, index) }
		var count int64
		if err := tx.Table(table).Where("user_id = ? AND name = ?", userID, candidate).Count(&count).Error; err != nil { return "", err }
		if count == 0 { return candidate, nil }
	}
	return "", errors.New("无法为同名记录生成可用的副本名称")
}

func (h *MigrationHandler) backupMigrationName(tx *gorm.DB, userID uint, table, name string) error {
	if strings.TrimSpace(name) == "" {
		return nil
	}
	var count int64
	if err := tx.Table(table).Where("user_id = ? AND name = ?", userID, name).Count(&count).Error; err != nil || count == 0 {
		return err
	}
	backup := name + "（云端备份）"
	for index := 2; ; index++ {
		var exists int64
		if err := tx.Table(table).Where("user_id = ? AND name = ?", userID, backup).Count(&exists).Error; err != nil {
			return err
		}
		if exists == 0 {
			break
		}
		backup = name + "（云端备份 " + strconv.Itoa(index) + "）"
	}
	return tx.Table(table).Where("user_id = ? AND name = ?", userID, name).Update("name", backup).Error
}

// collectMigrationConflicts reads the real remote row ID and version.
// The preview token changes if a concurrent device edits or replaces a same-name row.
func (h *MigrationHandler) collectMigrationConflicts(userID uint, snapshot MigrationSnapshot) ([]MigrationConflict, error) {
	conflicts := make([]MigrationConflict, 0)
	lookup := func(table, entity string, localID uint, name string) error {
		if strings.TrimSpace(name) == "" { return nil }
		var row struct {
			ID uint
			UpdatedAt time.Time
		}
		err := h.DB.Table(table).Select("id, updated_at").
			Where("user_id = ? AND name = ? AND deleted_at IS NULL", userID, name).
			Order("id ASC").Limit(1).Scan(&row).Error
		if err != nil { return err }
		if row.ID != 0 {
			conflicts = append(conflicts, MigrationConflict{
				Entity: entity, LocalID: localID, Name: name,
				Reason: "云端存在同名记录", RemoteID: row.ID,
				RemoteVersion: row.UpdatedAt.UTC().Format(time.RFC3339Nano),
			})
		}
		return nil
	}
	for _, item := range snapshot.Lists {
		if err := lookup("lists", "list", item.LocalID, item.Name); err != nil { return nil, err }
	}
	for _, item := range snapshot.Tags {
		if err := lookup("tags", "tag", item.LocalID, item.Name); err != nil { return nil, err }
	}
	for _, item := range snapshot.SystemTags {
		if err := lookup("system_tags", "system_tag", item.LocalID, item.Name); err != nil { return nil, err }
	}
	for _, item := range snapshot.Habits {
		if err := lookup("habits", "habit", item.LocalID, item.Name); err != nil { return nil, err }
	}
	recordConflicts, err := collectRecordMigrationConflicts(h.DB,userID,snapshot.RecordDomain)
	if err != nil { return nil, err }
	return append(conflicts, recordConflicts...), nil
}
