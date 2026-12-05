package handler

import (
	"net/http"
	"strconv"
	"time"

	"slowlight/internal/model"

	"github.com/gin-gonic/gin"
)

const reviewMaxDays = 366

type reviewCoreCount struct {
	Kind string `json:"kind"`
	Count int64 `json:"count"`
	DurationSeconds int64 `json:"duration_seconds"`
}

// validateReviewWindow interprets date labels in the account calendar,
// checking both transmitted UTC instants rather than trusting device offsets.
func validateReviewWindow(fromDay, untilDay, fromUTC, untilUTC string, loc *time.Location) (time.Time, time.Time, bool) {
	const layout = "2006-01-02"
	civilStart, e1 := time.Parse(layout, fromDay)
	civilEnd, e2 := time.Parse(layout, untilDay)
	if e1 != nil || e2 != nil || civilStart.Year() < 1 || civilStart.Year() > 9998 ||
		civilEnd.Year() < 1 || civilEnd.Year() > 9999 ||
		!civilEnd.After(civilStart) || civilEnd.Sub(civilStart) > reviewMaxDays*24*time.Hour {
		return time.Time{}, time.Time{}, false
	}
	start := time.Date(civilStart.Year(),civilStart.Month(),civilStart.Day(),0,0,0,0,loc)
	end := time.Date(civilEnd.Year(),civilEnd.Month(),civilEnd.Day(),0,0,0,0,loc)
	a, e3 := time.Parse(time.RFC3339Nano,fromUTC)
	b, e4 := time.Parse(time.RFC3339Nano,untilUTC)
	if e3 != nil || e4 != nil || start.Format(layout)!=fromDay || end.Format(layout)!=untilDay ||
		!end.After(start) || !start.Equal(a) || !end.Equal(b) {
		return time.Time{}, time.Time{}, false
	}
	return start.UTC(),end.UTC(),true
}

// Explicit versioned branch on the existing review timeline read endpoint.
// Legacy period=month retains its rolling-30-day meaning.
func (h *ReviewHandler) getReviewCoreWindow(c *gin.Context) {
	c.Header("Cache-Control","no-store")
	projection:=c.Query("projection")
	if c.Query("window_version")!="1" || (projection!="core_counts" && projection!="extended_counts") {
		c.JSON(http.StatusBadRequest,gin.H{"code":"review_window_unsupported"})
		return
	}
	account:=c.GetUint("userID")
	requested,err:=strconv.ParseUint(c.Query("account_id"),10,64)
	if err!=nil || account==0 || uint64(account)!=requested {
		c.JSON(http.StatusForbidden,gin.H{"code":"review_account_mismatch"})
		return
	}
	var user model.User
	if err:=h.DB.WithContext(c.Request.Context()).Select("timezone").First(&user,account).Error;err!=nil {
		c.JSON(http.StatusInternalServerError,gin.H{"code":"review_timezone_unconfirmed"})
		return
	}
	// No silent fallback for a versioned window. Older clients keep their
	// existing UserLocation compatibility behavior on the old branch.
	if user.Timezone=="" || user.Timezone!=c.Query("timezone") {
		c.JSON(http.StatusConflict,gin.H{"code":"review_timezone_changed"})
		return
	}
	loc,err:=time.LoadLocation(user.Timezone)
	if err!=nil || user.Timezone=="Local" {
		c.JSON(http.StatusConflict,gin.H{"code":"review_timezone_unconfirmed"})
		return
	}
	fromDay,untilDay:=c.Query("from_day"),c.Query("until_day")
	start,end,ok:=validateReviewWindow(fromDay,untilDay,c.Query("from_utc"),c.Query("until_utc"),loc)
	if !ok {
		c.JSON(http.StatusBadRequest,gin.H{"code":"review_window_invalid"})
		return
	}
	if projection=="extended_counts" {
		h.getReviewExtendedCounts(c,account,user.Timezone,fromDay,untilDay,start,end)
		return
	}
	// A single statement snapshot over canonical business rows. No page
	// limit, no duplicated BehaviorEvent or Task.OutputLevel as outputs.
	var counts []reviewCoreCount
	err=h.DB.WithContext(c.Request.Context()).Raw(`
		SELECT 'task_completed' AS kind, COUNT(*) AS count, 0::bigint AS duration_seconds
		FROM tasks
		WHERE user_id=? AND deleted_at IS NULL AND is_completed=true
			AND completed_at>=? AND completed_at<?
		UNION ALL
		SELECT 'habit_checked', COUNT(*), 0::bigint
		FROM habit_logs hl JOIN habits h ON h.id=hl.habit_id
		WHERE h.user_id=? AND h.deleted_at IS NULL AND hl.deleted_at IS NULL
			AND hl.date>=? AND hl.date<?
		UNION ALL
		SELECT 'session_ended', COUNT(*), COALESCE(SUM(duration_sec),0)::bigint
		FROM work_sessions
		WHERE user_id=? AND session_type='work' AND ended_at IS NOT NULL
			AND ended_at>=started_at AND duration_sec>0 AND ended_at>=? AND ended_at<?
		UNION ALL
		SELECT 'observation', COUNT(*), 0::bigint
		FROM reflections
		WHERE user_id=? AND deleted_at IS NULL AND entry_type='observation'
			AND created_at>=? AND created_at<?
		UNION ALL
		SELECT 'reflection', COUNT(*), 0::bigint
		FROM reflections
		WHERE user_id=? AND deleted_at IS NULL AND entry_type='reflection'
			AND created_at>=? AND created_at<?
	`,account,start,end,account,fromDay,untilDay,account,start,end,
		account,start,end,account,start,end).Scan(&counts).Error
	if err!=nil || len(counts)!=5 {
		c.JSON(http.StatusInternalServerError,gin.H{"code":"review_core_unconfirmed"})
		return
	}
	c.JSON(http.StatusOK,gin.H{"window_version":1,"projection":"core_counts",
		"account_id":account,"timezone":user.Timezone,
		"from_day":fromDay,"until_day":untilDay,
		"from_utc":start,"until_utc":end,"core_counts":counts})
}


// Extended facts are read directly from account-owned domain tables, not a
// possibly stale client projection or the legacy paired reminder sessions.
// One statement gives a consistent snapshot; no per-month fetch or page limit.
func (h *ReviewHandler) getReviewExtendedCounts(c *gin.Context, account uint, timezone, fromDay, untilDay string, start,end time.Time) {
	var counts []reviewCoreCount
	err:=h.DB.WithContext(c.Request.Context()).Raw(`
		WITH rest_candidates AS (
			SELECT duration_seconds,
				(ended_at>started_at AND duration_seconds>0
				 AND duration_seconds<=86400
				 AND ended_at-started_at<=interval '24 hours'
				 AND floor(extract(epoch FROM ended_at-started_at))=duration_seconds) AS valid
			FROM reminder_rest_facts
			WHERE user_id=? AND started_at>=? AND started_at<?
		)
		SELECT 'output' AS kind, COUNT(*) AS count, 0::bigint AS duration_seconds
		FROM output_records
		WHERE user_id=? AND deleted_at IS NULL
			AND occurred_date>=? AND occurred_date<?
		UNION ALL
		SELECT 'summary', COUNT(*), 0::bigint
		FROM summary_records
		WHERE user_id=? AND deleted_at IS NULL
			AND period_end>=? AND period_start<?
		UNION ALL
		SELECT 'rest', COUNT(*), COALESCE(SUM(duration_seconds),0)::bigint
		FROM rest_candidates WHERE valid IS TRUE
		UNION ALL
		SELECT 'rest_invalid', COUNT(*), 0::bigint
		FROM rest_candidates WHERE valid IS NOT TRUE
	`,account,start,end,account,fromDay,untilDay,account,fromDay,untilDay).Scan(&counts).Error
	if err!=nil || len(counts)!=4 {
		c.JSON(http.StatusInternalServerError,gin.H{"code":"review_extended_unconfirmed"})
		return
	}
	// Do not silently omit damaged rows and call the remaining set complete.
	var invalidRestCount int64
	values:=make([]reviewCoreCount,0,3)
	for _,row:=range counts {
		if row.Kind=="rest_invalid" { invalidRestCount=row.Count } else { values=append(values,row) }
	}
	c.JSON(http.StatusOK,gin.H{"window_version":1,"projection":"extended_counts",
		"account_id":account,"timezone":timezone,"from_day":fromDay,"until_day":untilDay,
		"from_utc":start,"until_utc":end,"extended_counts":values,
		"rest_coverage":"verified_protocol_only","rest_invalid_count":invalidRestCount})
}
