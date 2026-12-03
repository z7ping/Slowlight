package handler

import (
	"errors"
	"sort"
	"io"
	"net/http"
	"time"

	"slowlight/internal/model"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

type ReminderHandler struct {
	DB *gorm.DB
}

func NewReminderHandler(db *gorm.DB) *ReminderHandler {
	// 自动建表
	db.AutoMigrate(&model.ReminderConfig{}, &model.ReminderSession{})
	return &ReminderHandler{DB: db}
}

// defaultReminderConfig 返回默认提醒配置
func defaultReminderConfig(userID uint) model.ReminderConfig {
	return model.ReminderConfig{
		UserID:               userID,
		WorkMinutes:          25,
		MicroRestSeconds:     20,
		LongRestMinutes:      5,
		MicroRestsBeforeLong: 2,
		LockScreenMode:       "fullscreen",
		NotifyBeforeSec:      30,
		AutoLoop:             true,
		AutoStartOnLaunch:    true,
		MicroRestStrict:      false,
		LongRestStrict:       false,
		AllowPostponeMicro:   true,
		AllowPostponeLong:    true,
	}
}

// GetConfig 获取用户提醒配置
func (h *ReminderHandler) GetConfig(c *gin.Context) {
	userID := c.GetUint("userID")

	var config model.ReminderConfig
	result := h.DB.Where("user_id = ?", userID).Limit(1).Find(&config)

	if result.Error != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "查询提醒配置失败"})
		return
	}

	if config.ID == 0 {
		config = defaultReminderConfig(userID)
	}

	c.JSON(http.StatusOK, config)
}

// SaveConfig 保存用户提醒配置
func (h *ReminderHandler) SaveConfig(c *gin.Context) {
	userID := c.GetUint("userID")

	var req struct {
		WorkMinutes          *int   `json:"work_minutes"`
		MicroRestSeconds     *int   `json:"micro_rest_seconds"`
		LongRestMinutes      *int   `json:"long_rest_minutes"`
		MicroRestsBeforeLong *int   `json:"micro_rests_before_long"`
		LockScreenMode       *string `json:"lock_screen_mode"`
		NotifyBeforeSec      *int   `json:"notify_before_seconds"`
		AutoLoop             *bool  `json:"auto_loop"`
		AutoStartOnLaunch    *bool  `json:"auto_start_on_launch"`
		MicroRestStrict      *bool  `json:"micro_rest_strict"`
		LongRestStrict       *bool  `json:"long_rest_strict"`
		AllowPostponeMicro   *bool  `json:"allow_postpone_micro"`
		AllowPostponeLong    *bool  `json:"allow_postpone_long"`
	}

	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "参数错误: " + err.Error()})
		return
	}

	var config model.ReminderConfig
	result := h.DB.Where("user_id = ?", userID).Limit(1).Find(&config)

	if result.Error != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "查询提醒配置失败"})
		return
	}

	if config.ID == 0 {
		config = defaultReminderConfig(userID)
	}

	if req.WorkMinutes != nil {
		config.WorkMinutes = *req.WorkMinutes
	}
	if req.MicroRestSeconds != nil {
		config.MicroRestSeconds = *req.MicroRestSeconds
	}
	if req.LongRestMinutes != nil {
		config.LongRestMinutes = *req.LongRestMinutes
	}
	if req.MicroRestsBeforeLong != nil {
		config.MicroRestsBeforeLong = *req.MicroRestsBeforeLong
	}
	if req.LockScreenMode != nil {
		config.LockScreenMode = *req.LockScreenMode
	}
	if req.NotifyBeforeSec != nil {
		config.NotifyBeforeSec = *req.NotifyBeforeSec
	}
	if req.AutoLoop != nil {
		config.AutoLoop = *req.AutoLoop
	}
	if req.AutoStartOnLaunch != nil {
		config.AutoStartOnLaunch = *req.AutoStartOnLaunch
	}
	if req.MicroRestStrict != nil {
		config.MicroRestStrict = *req.MicroRestStrict
	}
	if req.LongRestStrict != nil {
		config.LongRestStrict = *req.LongRestStrict
	}
	if req.AllowPostponeMicro != nil {
		config.AllowPostponeMicro = *req.AllowPostponeMicro
	}
	if req.AllowPostponeLong != nil {
		config.AllowPostponeLong = *req.AllowPostponeLong
	}

	if err := h.DB.Save(&config).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "保存提醒配置失败"})
		return
	}

	c.JSON(http.StatusOK, gin.H{
		"message": "配置已保存",
		"config":  config,
	})
}

// StartWork 开始一个工作阶段
func (h *ReminderHandler) StartWork(c *gin.Context) {
	userID := c.GetUint("userID")

	var req struct {
		Device string `json:"device"`
	}
	if err := c.ShouldBindJSON(&req); err != nil && !errors.Is(err, io.EOF) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "工作阶段参数无效"})
		return
	}

	session := model.ReminderSession{UserID: userID, StartedAt: time.Now(), Device: req.Device}
	err := h.DB.Transaction(func(tx *gorm.DB) error {
		// Serialize starts for one account; legacy clients retain their existing auto-close behavior.
		var user model.User
		if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).Select("id").First(&user, userID).Error; err != nil {
			return err
		}
		var existing model.ReminderSession
		err := tx.Where("user_id = ? AND rest_ended_at IS NULL", userID).Order("started_at DESC").First(&existing).Error
		if err == nil {
			if c.GetBool(integrationContextKey) {
				return errReminderStateConflict
			}
			now := time.Now()
			existing.RestEndedAt = &now
			existing.SkippedRest = true
			if err := tx.Save(&existing).Error; err != nil {
				return err
			}
		} else if !errors.Is(err, gorm.ErrRecordNotFound) {
			return err
		}
		return tx.Create(&session).Error
	})
	if err != nil {
		if errors.Is(err, errReminderStateConflict) {
			c.JSON(http.StatusConflict, gin.H{"error": "已有进行中的工作或休息，请先核对状态"})
		} else {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "开始工作阶段失败"})
		}
		return
	}

	c.JSON(http.StatusOK, gin.H{
		"message": "工作阶段已开始",
		"session": session,
	})
}

var errReminderStateConflict = errors.New("reminder state conflict")

// Transition the exact selected record and check the state at write time.
func (h *ReminderHandler) transition(c *gin.Context, action string) {
	userID := c.GetUint("userID")
	var session model.ReminderSession
	err := h.DB.Transaction(func(tx *gorm.DB) error {
		var user model.User
		if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).Select("id").First(&user, userID).Error; err != nil {
			return err
		}
		query := tx.Where("user_id = ? AND rest_ended_at IS NULL", userID)
		if action == "start" {
			query = query.Where("work_ended_at IS NULL")
		} else {
			query = query.Where("work_ended_at IS NOT NULL")
		}
		if err := query.Order("started_at DESC").First(&session).Error; err != nil {
			if errors.Is(err, gorm.ErrRecordNotFound) { return errReminderStateConflict }
			return err
		}
		now := time.Now()
		updates := map[string]interface{}{}
		if action == "start" {
			updates["work_ended_at"] = now
			updates["work_seconds"] = int(now.Sub(session.StartedAt).Seconds())
		} else {
			updates["rest_ended_at"] = now
			updates["rest_seconds"] = int(now.Sub(*session.WorkEndedAt).Seconds())
			if action == "skip" {
				updates["skipped_rest"] = true
				updates["rest_seconds"] = 0
			}
		}
		write := tx.Model(&model.ReminderSession{}).Where("id = ? AND user_id = ? AND rest_ended_at IS NULL", session.ID, userID)
		if action == "start" { write = write.Where("work_ended_at IS NULL") } else { write = write.Where("work_ended_at IS NOT NULL") }
		result := write.Updates(updates)
		if result.Error != nil { return result.Error }
		if result.RowsAffected != 1 { return errReminderStateConflict }
		return tx.Where("id = ? AND user_id = ?", session.ID, userID).First(&session).Error
	})
	if err != nil {
		if errors.Is(err, errReminderStateConflict) {
			status := http.StatusBadRequest
			if c.GetBool(integrationContextKey) { status = http.StatusConflict }
			c.JSON(status, gin.H{"error": "当前阶段不存在或已变化，请重新核对"})
		} else {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "更新休息阶段失败"})
		}
		return
	}
	message := map[string]string{"start": "休息阶段已开始", "end": "休息阶段已结束", "skip": "休息已跳过"}[action]
	c.JSON(http.StatusOK, gin.H{"message": message, "session": session})
}

func (h *ReminderHandler) StartRest(c *gin.Context) { h.transition(c, "start") }
func (h *ReminderHandler) EndRest(c *gin.Context) { h.transition(c, "end") }
func (h *ReminderHandler) SkipRest(c *gin.Context) { h.transition(c, "skip") }

// GetStats 获取统计数据
func (h *ReminderHandler) GetStats(c *gin.Context) {
	userID := c.GetUint("userID")
	period := c.DefaultQuery("period", "week") // week, month, all

	var tzUser model.User
	if err := h.DB.Select("timezone").First(&tzUser, userID).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "查询账号时区失败"})
		return
	}
	loc := model.UserLocation(tzUser.Timezone)
	var since time.Time
	now := time.Now().In(loc)
	switch period {
	case "month":
		since = now.AddDate(0, -1, 0)
	case "all":
		since = time.Date(2020, 1, 1, 0, 0, 0, 0, time.UTC)
	default: // week
		since = now.AddDate(0, 0, -7)
	}

	// 查询会话
	var sessions []model.ReminderSession
	if err := h.DB.Where("user_id = ? AND created_at >= ? AND rest_ended_at IS NOT NULL", userID, since).
		Order("created_at ASC").Find(&sessions).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "查询提醒统计失败"})
		return
	}

	stats := model.ReminderStats{}
	dailyMap := make(map[string]*model.DailyReminderStats)

	for _, s := range sessions {
		dateKey := s.CreatedAt.In(loc).Format("2006-01-02")
		if _, ok := dailyMap[dateKey]; !ok {
			dailyMap[dateKey] = &model.DailyReminderStats{Date: dateKey}
		}
		d := dailyMap[dateKey]

		stats.TotalWorkSeconds += s.WorkSeconds
		stats.TotalRestSeconds += s.RestSeconds
		stats.SessionCount++
		if s.SkippedRest {
			stats.SkipCount++
		}

		d.WorkSeconds += s.WorkSeconds
		d.RestSeconds += s.RestSeconds
		d.SessionCount++
		if s.SkippedRest {
			d.SkipCount++
		}
	}

	// 按日期排序
	for _, d := range dailyMap {
		stats.Daily = append(stats.Daily, *d)
	}
	sort.Slice(stats.Daily, func(i, j int) bool { return stats.Daily[i].Date < stats.Daily[j].Date })

	c.JSON(http.StatusOK, stats)
}

// GetTodayStats 获取今日统计
func (h *ReminderHandler) GetTodayStats(c *gin.Context) {
	userID := c.GetUint("userID")

	// 用用户时区算"今日"
	var tzUser model.User
	if err := h.DB.Select("timezone").First(&tzUser, userID).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "查询账号时区失败"})
		return
	}
	loc := model.UserLocation(tzUser.Timezone)
	today := time.Now().In(loc).Format("2006-01-02")
	startOfDay, _ := time.ParseInLocation("2006-01-02", today, loc)
	endOfDay := startOfDay.AddDate(0, 0, 1)

	var sessions []model.ReminderSession
	if err := h.DB.Where("user_id = ? AND created_at >= ? AND created_at < ? AND rest_ended_at IS NOT NULL",
		userID, startOfDay, endOfDay).Find(&sessions).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "查询今日提醒统计失败"})
		return
	}

	stats := model.ReminderStats{}
	for _, s := range sessions {
		stats.TotalWorkSeconds += s.WorkSeconds
		stats.TotalRestSeconds += s.RestSeconds
		stats.SessionCount++
		if s.SkippedRest {
			stats.SkipCount++
		}
	}

	c.JSON(http.StatusOK, stats)
}