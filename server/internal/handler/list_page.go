package handler

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/url"
	"strconv"
	"time"
)

var errListPage = errors.New("分页参数或游标无效")

// listPage is opt-in: old callers still receive their original unpaged response.
// Like recordPage, use an independent total and fetch one extra row for hasMore.
// Unlike records ordered solely by ID, habits/tasks need their full sort tuple.
type listPage struct {
	Limit  int
	Scope  string
	Before *listPageCursor
}

type listPageCursor struct {
	Scope     string    `json:"scope"`
	ID        uint      `json:"id"`
	Date      string    `json:"date,omitempty"`
	CreatedAt time.Time `json:"created_at"`
	SortOrder int       `json:"sort_order"`
}

func parseListPage(values url.Values, identity string, maxLimit int) (listPage, error) {
	if !values.Has("limit") {
		if values.Has("cursor") {
			return listPage{}, errListPage
		}
		return listPage{}, nil
	}
	limit, err := strconv.Atoi(values.Get("limit"))
	if err != nil || limit < 1 || limit > maxLimit || len(values["limit"]) != 1 || len(values["cursor"]) > 1 {
		return listPage{}, errListPage
	}
	filters := make(url.Values, len(values))
	for key, value := range values {
		if key != "limit" && key != "cursor" {
			filters[key] = value
		}
	}
	digest := sha256.Sum256([]byte(identity + "\n" + filters.Encode()))
	page := listPage{Limit: limit, Scope: hex.EncodeToString(digest[:])}
	if raw := values.Get("cursor"); raw != "" {
		if len(raw) > 1024 {
			return listPage{}, errListPage
		}
		decoded, err := base64.RawURLEncoding.DecodeString(raw)
		if err != nil {
			return listPage{}, errListPage
		}
		var cursor listPageCursor
		if json.Unmarshal(decoded, &cursor) != nil || cursor.Scope != page.Scope || cursor.ID == 0 || cursor.CreatedAt.IsZero() {
			return listPage{}, errListPage
		}
		page.Before = &cursor
	} else if values.Has("cursor") {
		return listPage{}, errListPage
	}
	return page, nil
}

func (page listPage) next(cursor listPageCursor) string {
	cursor.Scope = page.Scope
	// Only fixed, JSON-serializable value types are used; DB timestamps are valid.
	value, err := json.Marshal(cursor)
	if err != nil {
		return ""
	}
	return base64.RawURLEncoding.EncodeToString(value)
}

func listPageDay(value string) bool {
	if value == "" {
		return true
	}
	day, err := time.Parse("2006-01-02", value)
	return err == nil && day.Format("2006-01-02") == value
}
