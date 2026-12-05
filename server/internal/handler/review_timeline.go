package handler

import (
    "net/http"
    "strconv"
    "sort"
    "strings"
    "time"

    "slowlight/internal/model"

    "github.com/gin-gonic/gin"
)

// todayTimelineItem 只投影已有事实和用户自己记录的观察/反思。
type todayTimelineItem struct {
    ID          string    `json:"id"`
    Kind        string    `json:"kind"`
    Title       string    `json:"title"`
    DurationMin int       `json:"duration_min"`
    OccurredAt  time.Time `json:"occurred_at"`
}

// GetTodayTimeline 保留既有路由，同时按账号时区支持 today/week/rolling month。
// 软删除、取消打卡/完成的旧事件不能回到时间轨迹。
func (h *ReviewHandler) GetTodayTimeline(c *gin.Context) {
    if c.Query("window_version") != "" || c.Query("projection") != "" {
        h.getReviewCoreWindow(c)
        return
    }
    offset, offsetErr := strconv.Atoi(c.DefaultQuery("offset", "0"))
    limit, limitErr := strconv.Atoi(c.DefaultQuery("limit", "40"))
    if offsetErr != nil || limitErr != nil || offset < 0 || offset > 1000000 || limit < 1 || limit > 40 {
        c.JSON(http.StatusBadRequest, gin.H{"error": "无效的轨迹分页参数"})
        return
    }
    sourceLimit := offset + limit + 1
    userID := c.GetUint("userID")
    var user model.User
    if err := h.DB.Select("timezone").First(&user, userID).Error; err != nil {
        c.JSON(http.StatusInternalServerError, gin.H{"error": "无法读取用户时区"})
        return
    }
    loc := model.UserLocation(user.Timezone)
    now := time.Now().In(loc)
    start := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, loc)
    end := start.AddDate(0, 0, 1)
    period := c.DefaultQuery("period", "today")
    switch period {
    case "today":
    case "week":
        start = start.AddDate(0, 0, -((int(now.Weekday()) + 6) % 7))
    case "month":
        start = start.AddDate(0, 0, -29)
    default:
        c.JSON(http.StatusBadRequest, gin.H{"error": "无效的回顾周期"})
        return
    }

    var events []struct {
        ID          uint
        EventType   string
        Title       string
        DurationMin int
        OccurredAt  time.Time
    }
    err := h.DB.Table("behavior_events AS be").
        Select("be.id, be.event_type, be.occurred_at, be.duration_min, COALESCE(t.title, h.name, '') AS title").
        Joins("LEFT JOIN tasks AS t ON be.entity_type = 'task' AND be.entity_id = t.id AND t.user_id = ? AND t.deleted_at IS NULL AND t.is_completed = true", userID).
        Joins("LEFT JOIN habits AS h ON be.entity_type = 'habit' AND be.entity_id = h.id AND h.user_id = ? AND h.deleted_at IS NULL", userID).
        Where("be.user_id = ? AND be.is_deleted = false AND be.occurred_at >= ? AND be.occurred_at < ?", userID, start, end).
        Where("(be.event_type = 'task_completed' AND t.id IS NOT NULL) OR (be.event_type = 'habit_checked' AND h.id IS NOT NULL) OR be.event_type = 'session_ended'").
        Order("be.occurred_at DESC, be.id DESC").Limit(sourceLimit).Scan(&events).Error
    if err != nil {
        c.JSON(http.StatusInternalServerError, gin.H{"error": "无法读取周期行为记录"})
        return
    }

    var reflections []model.Reflection
    err = h.DB.Where("user_id = ? AND created_at >= ? AND created_at < ? AND entry_type IN ?", userID, start, end, []string{"observation", "reflection"}).
        Order("created_at DESC, id DESC").Limit(sourceLimit).Find(&reflections).Error
    if err != nil {
        c.JSON(http.StatusInternalServerError, gin.H{"error": "无法读取周期观察记录"})
        return
    }
    // The visible timeline is bounded, but the observation total is exact.
    // Counting its 40 visible rows would misrepresent a busy 30-day period.
    var observationCount int64
    if err := h.DB.Model(&model.Reflection{}).
        Where("user_id = ? AND entry_type = 'observation' AND created_at >= ? AND created_at < ?", userID, start, end).
        Count(&observationCount).Error; err != nil {
        c.JSON(http.StatusInternalServerError, gin.H{"error": "无法读取观察数量"})
        return
    }
    items := make([]todayTimelineItem, 0, len(events)+len(reflections))
    for _, e := range events {
        items = append(items, todayTimelineItem{
            ID: "event:" + strconv.FormatUint(uint64(e.ID), 10), Kind: e.EventType,
            Title: e.Title, DurationMin: e.DurationMin, OccurredAt: e.OccurredAt,
        })
    }
    for _, r := range reflections {
        items = append(items, todayTimelineItem{
            ID: "reflection:" + strconv.FormatUint(uint64(r.ID), 10), Kind: r.EntryType,
            Title: r.Content, OccurredAt: r.CreatedAt,
        })
    }
    sort.Slice(items, func(i, j int) bool {
        if items[i].OccurredAt.Equal(items[j].OccurredAt) {
            aSource, aID, _ := strings.Cut(items[i].ID, ":")
            bSource, bID, _ := strings.Cut(items[j].ID, ":")
            if aSource != bSource { return aSource < bSource }
            aNumber, _ := strconv.ParseUint(aID, 10, 64)
            bNumber, _ := strconv.ParseUint(bID, 10, 64)
            return aNumber > bNumber
        }
        return items[i].OccurredAt.After(items[j].OccurredAt)
    })
    hasMore := len(items) > offset + limit
    if offset >= len(items) {
        items = items[:0]
    } else {
        endIndex := offset + limit
        if endIndex > len(items) { endIndex = len(items) }
        items = items[offset:endIndex]
    }
    c.JSON(http.StatusOK, gin.H{
        "items": items, "observation_count": observationCount, "has_more": hasMore,
    })
}
