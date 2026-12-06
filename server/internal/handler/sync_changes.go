package handler

import (
	"net/http"
	"errors"
	"strconv"
	"time"

	"slowlight/internal/model"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
)

// SyncChangesHandler 为 Cloud Data 离线缓存提供安全的增量变更与删除 tombstone。
type SyncChangesHandler struct {
	DB *gorm.DB
	hierarchyEnabled bool
}

func NewSyncChangesHandler(db *gorm.DB, hierarchy ...bool) *SyncChangesHandler {
	return &SyncChangesHandler{DB: db, hierarchyEnabled: len(hierarchy) > 0 && hierarchy[0]}
}

type SyncChangesResponse struct {
	ServerTime time.Time          `json:"server_time"`
	RecordDomain *recordSyncDomain `json:"record_domain,omitempty"`
	Lists      []model.List       `json:"lists"`
	Tags       []model.Tag        `json:"tags"`
	SystemTags []model.SystemTag  `json:"system_tags"`
	Habits     []model.Habit      `json:"habits"`
	Tasks      []model.Task       `json:"tasks"`
	HabitLogs  []model.HabitLog   `json:"habit_logs"`
	Deleted    map[string][]uint  `json:"deleted"`
}

// GetChanges 返回 (since, server_time] 时间窗中的变化。
//
// 删除必须通过 tombstone 显式返回，客户端不得用“本次列表中缺失”推断删除。
func (h *SyncChangesHandler) GetChanges(c *gin.Context) {
	userID := c.GetUint("userID")
	// Explicit metadata-only handshake. Older clients never request it;
	// capability flags describe implemented contracts, not rollout approval.
	if c.Query("record_capabilities") != "" {
		account, err := strconv.ParseUint(c.Query("record_account_id"), 10, 64)
		if c.Query("record_capabilities") != "1" || err != nil || account == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "invalid record capability request"})
			return
		}
		if account != uint64(userID) {
			c.JSON(http.StatusForbidden, gin.H{"error": "record account mismatch"})
			return
		}
		c.Header("Cache-Control", "no-store")
		c.JSON(http.StatusOK, gin.H{"record_capabilities": gin.H{
			"version": 1, "account_id": userID,
			"record_domain_version": 1, "record_intents_version": 1,
			"rest_facts_version": 1, "rest_history_version": 1, "release_ready": false,
		}})
		return
	}
	serverTime := time.Now().UTC()
	since := time.Time{}
	if raw := c.Query("since"); raw != "" {
		parsed, err := time.Parse(time.RFC3339Nano, raw)
		if err != nil {
			c.JSON(http.StatusBadRequest, gin.H{"error": "invalid since, expected RFC3339"})
			return
		}
		since = parsed.UTC()
	}

	response := SyncChangesResponse{
		Lists:      []model.List{},
		Tags:       []model.Tag{},
		SystemTags: []model.SystemTag{},
		Habits:     []model.Habit{},
		Tasks:      []model.Task{},
		HabitLogs:  []model.HabitLog{},
		Deleted: map[string][]uint{
			"lists":       {},
			"tags":        {},
			"system_tags": {},
			"habits":      {},
			"tasks":       {},
			"habit_logs":  {},
		},
		ServerTime: serverTime,
	}

	if c.Query("record_domain") == "1" {
		var recordSince *time.Time
		if raw:=c.Query("record_since");raw!=""{
			parsed,err:=time.Parse(time.RFC3339Nano,raw)
			if err!=nil||parsed.After(time.Now().UTC()){
				c.JSON(http.StatusBadRequest,gin.H{"error":"invalid record_since, expected RFC3339"})
				return
			}
			recordSince=&parsed
		}
		var page *recordSyncPageRequest
		if table:=c.Query("record_page");table!=""{
			if c.Query("record_only")!="1" { c.JSON(400,gin.H{"error":"record pages require record_only=1"});return }
			switch table{case "record_types","record_sources","output_records","summary_records":default:c.JSON(400,gin.H{"error":"invalid record_page"});return}
			after,err:=strconv.ParseUint(c.DefaultQuery("record_after","0"),10,64)
			if err!=nil||uint64(uint(after))!=after {c.JSON(400,gin.H{"error":"invalid record_after"});return}
			page=&recordSyncPageRequest{Table:table,AfterID:uint(after)}
			if raw:=c.Query("record_until");raw!=""{
				until,err:=time.Parse(time.RFC3339Nano,raw)
				if err!=nil||until.After(time.Now().UTC()){c.JSON(400,gin.H{"error":"invalid record_until"});return}
				page.Until=&until
			}else if after!=0||table!="record_types"{c.JSON(400,gin.H{"error":"record_until required after first page"});return}
		}else if c.Query("record_after")!=""||c.Query("record_until")!="" {
			c.JSON(400,gin.H{"error":"record_page required"});return
		}
		domain,err:=loadRecordSyncPage(h.DB.WithContext(c.Request.Context()),userID,recordSince,page)
		if errors.Is(err,errRecordSyncCapacity){c.JSON(413,gin.H{"code":"record_sync_capacity","error":"记录同步容量超限"});return}
		if errors.Is(err,errRecordInput){c.JSON(400,gin.H{"error":"invalid record sync window"});return}
		if err!=nil{h.fail(c,err);return}
		response.RecordDomain=&domain
		if c.Query("record_only") == "1" {
			c.Header("Cache-Control","no-store")
			c.JSON(http.StatusOK,gin.H{"record_domain":domain})
			return
		}
	}

	window := func(db *gorm.DB) *gorm.DB {
		return db.Where("updated_at > ? AND updated_at <= ?", since, serverTime)
	}

	if err := window(h.DB.Where("user_id = ?", userID)).Find(&response.Lists).Error; err != nil {
		h.fail(c, err)
		return
	}
	if err := window(h.DB.Where("user_id = ?", userID)).Find(&response.Tags).Error; err != nil {
		h.fail(c, err)
		return
	}
	if err := window(h.DB.Where("user_id = ?", userID)).Find(&response.SystemTags).Error; err != nil {
		h.fail(c, err)
		return
	}
	if err := window(h.DB.Where("user_id = ?", userID)).Find(&response.Habits).Error; err != nil {
		h.fail(c, err)
		return
	}
	if err := window(h.DB.Where("user_id = ?", userID)).
		Preload("Tags").Preload("List").Find(&response.Tasks).Error; err != nil {
		h.fail(c, err)
		return
	}

	// HabitLog 没有 UpdatedAt，新增变化以 CreatedAt 为游标；删除走 DeletedAt tombstone。
	if err := h.DB.Where(
		"habit_id IN (SELECT id FROM habits WHERE user_id = ?) AND created_at > ? AND created_at <= ?",
		userID, since, serverTime,
	).Find(&response.HabitLogs).Error; err != nil {
		h.fail(c, err)
		return
	}

	if err := h.deletedIDs(&model.List{}, userID, since, serverTime, &response.Deleted, "lists"); err != nil {
		h.fail(c, err)
		return
	}
	if err := h.deletedIDs(&model.Tag{}, userID, since, serverTime, &response.Deleted, "tags"); err != nil {
		h.fail(c, err)
		return
	}
	if err := h.deletedIDs(&model.SystemTag{}, userID, since, serverTime, &response.Deleted, "system_tags"); err != nil {
		h.fail(c, err)
		return
	}
	if err := h.deletedIDs(&model.Habit{}, userID, since, serverTime, &response.Deleted, "habits"); err != nil {
		h.fail(c, err)
		return
	}
	if err := h.deletedIDs(&model.Task{}, userID, since, serverTime, &response.Deleted, "tasks"); err != nil {
		h.fail(c, err)
		return
	}

	var deletedHabitLogs []uint
	if err := h.DB.Unscoped().Model(&model.HabitLog{}).
		Where("habit_id IN (SELECT id FROM habits WHERE user_id = ?) AND deleted_at > ? AND deleted_at <= ?", userID, since, serverTime).
		Pluck("id", &deletedHabitLogs).Error; err != nil {
		h.fail(c, err)
		return
	}
	response.Deleted["habit_logs"] = deletedHabitLogs


	if h.hierarchyEnabled {
		taskHandler := NewTaskHandler(h.DB, true)
		if err := taskHandler.fillSubtaskProgress(response.Tasks); err != nil {
			h.fail(c, err)
			return
		}
		payload := gin.H{
			"server_time": response.ServerTime, "lists": response.Lists,
			"tags": response.Tags, "system_tags": response.SystemTags,
			"habits": response.Habits, "tasks": taskHandler.taskListResponse(response.Tasks),
			"habit_logs": response.HabitLogs, "deleted": response.Deleted,
		}
		if response.RecordDomain != nil { payload["record_domain"] = response.RecordDomain }
		c.JSON(http.StatusOK, payload)
		return
	}
	c.JSON(http.StatusOK, response)
}

func (h *SyncChangesHandler) deletedIDs(
	modelValue interface{},
	userID uint,
	since time.Time,
	serverTime time.Time,
	deleted *map[string][]uint,
	key string,
) error {
	var ids []uint
	if err := h.DB.Unscoped().Model(modelValue).
		Where("user_id = ? AND deleted_at > ? AND deleted_at <= ?", userID, since, serverTime).
		Pluck("id", &ids).Error; err != nil {
		return err
	}
	(*deleted)[key] = ids
	return nil
}

func (h *SyncChangesHandler) fail(c *gin.Context, err error) {
	c.JSON(http.StatusInternalServerError, gin.H{"error": "读取同步变更失败"})
}
