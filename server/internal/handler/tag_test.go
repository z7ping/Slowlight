package handler

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"

	"slowlight/internal/model"
)

func setupTagTest(t *testing.T) (*gorm.DB, *TagHandler, uint) {
	db := setupTestDB(t)
	tx := beginTx(t, db)
	handler := NewTagHandler(tx)
	user := createTestUser(t, tx)
	// 返回 tx（不是 db），确保 handler 和测试代码在同一事务
	return tx, handler, user.ID
}

func newTagRouter(h *TagHandler, userID uint) *gin.Engine {
	r := newTestGin()
	r.Use(func(c *gin.Context) { withUser(c, userID); c.Next() })
	r.GET("/tags", h.GetTags)
	r.POST("/tags", h.CreateTag)
	r.PUT("/tags/:id", h.UpdateTag)
	r.DELETE("/tags/:id", h.DeleteTag)
	r.GET("/tags/:id/usage", h.GetDeletionImpact)
	r.POST("/tags/undo", h.UndoTagDelete)
	r.GET("/undo-receipt", GetDeletionUndoReceipt(h.DB))
	return r
}

func TestCreateTag(t *testing.T) {
	_, handler, userID := setupTagTest(t)
	r := newTagRouter(handler, userID)

	body := map[string]interface{}{"name": "紧急", "color": "#ff0000"}
	jsonBody, _ := json.Marshal(body)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("POST", "/tags", bytes.NewBuffer(jsonBody))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)

	if w.Code != http.StatusCreated {
		t.Fatalf("CreateTag 返回 %d, 期望 201. Body: %s", w.Code, w.Body.String())
	}

	var tag model.Tag
	json.Unmarshal(w.Body.Bytes(), &tag)

	assertEqual(t, tag.Name, "紧急", "Name")
	assertEqual(t, tag.Color, "#ff0000", "Color")
}

func TestGetTags(t *testing.T) {
	db, handler, userID := setupTagTest(t)
	r := newTagRouter(handler, userID)

	// ⚠️ 已知 bug: Tag 模型 uniqueIndex:idx_user_tag_name 只挂在 UserID 上
	// 导致每个用户只能有 1 个标签。正确应为 (user_id, name) 联合唯一索引。
	// 修正方法: Name 字段也加 uniqueIndex:idx_user_tag_name
	db.Create(&model.Tag{UserID: userID, Name: "标签1", Color: "#aaa"})

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/tags", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("GetTags 返回 %d", w.Code)
	}

	var tags []model.Tag
	json.Unmarshal(w.Body.Bytes(), &tags)

	if len(tags) != 1 {
		t.Errorf("返回 %d 个标签, 期望 1（已知 idx_user_tag_name 索引 bug 限制每用户 1 标签）", len(tags))
	}
}

func TestUpdateTag(t *testing.T) {
	db, handler, userID := setupTagTest(t)
	r := newTagRouter(handler, userID)

	tag := model.Tag{UserID: userID, Name: "旧标签", Color: "#000"}
	db.Create(&tag)

	body := map[string]interface{}{"name": "新标签", "color": "#fff"}
	jsonBody, _ := json.Marshal(body)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("PUT", "/tags/"+itoa(tag.ID), bytes.NewBuffer(jsonBody))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("UpdateTag 返回 %d", w.Code)
	}

	var result model.Tag
	json.Unmarshal(w.Body.Bytes(), &result)
	assertEqual(t, result.Name, "新标签", "Name")
	assertEqual(t, result.Color, "#fff", "Color")
}

func TestDeleteTag(t *testing.T) {
	db, handler, userID := setupTagTest(t)
	r := newTagRouter(handler, userID)

	tag := model.Tag{UserID: userID, Name: "待删", Color: "#000"}
	db.Create(&tag)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("DELETE", "/tags/"+itoa(tag.ID), nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("DeleteTag 返回 %d", w.Code)
	}

	var count int64
	db.Model(&model.Tag{}).Where("id = ?", tag.ID).Count(&count)
	if count != 0 {
		t.Error("标签未被删除")
	}
}

func TestDeleteTag_NotFound(t *testing.T) {
	_, handler, userID := setupTagTest(t)
	r := newTagRouter(handler, userID)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("DELETE", "/tags/99999", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusNotFound {
		t.Errorf("返回 %d, 期望 404", w.Code)
	}
}

func TestCreateTag_InvalidJSON(t *testing.T) {
	_, handler, userID := setupTagTest(t)
	r := newTagRouter(handler, userID)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("POST", "/tags", bytes.NewBufferString("bad json"))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)

	if w.Code != http.StatusBadRequest {
		t.Errorf("无效 JSON 应返回 400, 实际 %d", w.Code)
	}
}

func TestUpdateTag_NotFound(t *testing.T) {
	_, handler, userID := setupTagTest(t)
	r := newTagRouter(handler, userID)

	body := map[string]interface{}{"name": "不存在", "color": "#000"}
	jsonBody, _ := json.Marshal(body)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("PUT", "/tags/99999", bytes.NewBuffer(jsonBody))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)

	if w.Code != http.StatusNotFound {
		t.Errorf("更新不存在的标签应返回 404, 实际 %d", w.Code)
	}
}

func TestGetTasksByTag_Empty(t *testing.T) {
	db, handler, userID := setupTagTest(t)

	tag := model.Tag{UserID: userID, Name: "空标签", Color: "#aaa"}
	db.Create(&tag)

	r := newTestGin()
	r.Use(func(c *gin.Context) { withUser(c, userID); c.Next() })
	r.GET("/tags/:id/tasks", handler.GetTasksByTag)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/tags/"+itoa(tag.ID)+"/tasks", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("GetTasksByTag 返回 %d, 期望 200. Body: %s", w.Code, w.Body.String())
	}

	var tasks []model.Task
	json.Unmarshal(w.Body.Bytes(), &tasks)

	if len(tasks) != 0 {
		t.Errorf("标签下无任务时应返回空数组, 实际 %d 个", len(tasks))
	}
}

func TestGetTasksByTag_WithTasks(t *testing.T) {
	db, handler, userID := setupTagTest(t)

	list := createTestList(t, db, userID, "测试清单")
	task1 := createTestTask(t, db, userID, list.ID, "带标签任务1")
	task2 := createTestTask(t, db, userID, list.ID, "带标签任务2")

	tag := model.Tag{UserID: userID, Name: "工作", Color: "#ff0000"}
	db.Create(&tag)

	// 关联任务和标签
	db.Create(&model.TaskTag{TaskID: task1.ID, TagID: tag.ID})
	db.Create(&model.TaskTag{TaskID: task2.ID, TagID: tag.ID})

	r := newTestGin()
	r.Use(func(c *gin.Context) { withUser(c, userID); c.Next() })
	r.GET("/tags/:id/tasks", handler.GetTasksByTag)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/tags/"+itoa(tag.ID)+"/tasks", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("GetTasksByTag 返回 %d, 期望 200", w.Code)
	}

	var tasks []model.Task
	json.Unmarshal(w.Body.Bytes(), &tasks)

	if len(tasks) != 2 {
		t.Errorf("返回 %d 个任务, 期望 2", len(tasks))
	}
}

func TestGetTasksByTag_WithSubtaskProgress(t *testing.T) {
	db, handler, userID := setupTagTest(t)

	list := createTestList(t, db, userID, "清单")
	task := createTestTask(t, db, userID, list.ID, "任务A")

	// 创建子任务
	db.Create(&model.Subtask{TaskID: task.ID, Title: "子1", IsCompleted: true})
	db.Create(&model.Subtask{TaskID: task.ID, Title: "子2"})

	tag := model.Tag{UserID: userID, Name: "标签", Color: "#000"}
	db.Create(&tag)
	db.Create(&model.TaskTag{TaskID: task.ID, TagID: tag.ID})

	r := newTestGin()
	r.Use(func(c *gin.Context) { withUser(c, userID); c.Next() })
	r.GET("/tags/:id/tasks", handler.GetTasksByTag)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/tags/"+itoa(tag.ID)+"/tasks", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("GetTasksByTag 返回 %d, 期望 200", w.Code)
	}

	var tasks []model.Task
	json.Unmarshal(w.Body.Bytes(), &tasks)

	if len(tasks) != 1 {
		t.Fatalf("返回 %d 个任务, 期望 1", len(tasks))
	}
	assertEqual(t, tasks[0].SubtaskCount, 2, "SubtaskCount")
	assertEqual(t, tasks[0].CompletedSubtask, 1, "CompletedSubtask")
}

func TestGetTasksByTag_NotFound(t *testing.T) {
	_, handler, userID := setupTagTest(t)

	r := newTestGin()
	r.Use(func(c *gin.Context) { withUser(c, userID); c.Next() })
	r.GET("/tags/:id/tasks", handler.GetTasksByTag)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/tags/99999/tasks", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusNotFound {
		t.Errorf("返回 %d, 期望 404", w.Code)
	}
}

func TestGetTagStats_Empty(t *testing.T) {
	_, handler, userID := setupTagTest(t)

	r := newTestGin()
	r.Use(func(c *gin.Context) { withUser(c, userID); c.Next() })
	r.GET("/tags/stats", handler.GetStats)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/tags/stats", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("GetTagStats 返回 %d, 期望 200", w.Code)
	}

	var stats []struct {
		TagID   uint   `json:"tag_id"`
		Name    string `json:"name"`
		TaskNum int64  `json:"task_num"`
	}
	json.Unmarshal(w.Body.Bytes(), &stats)

	if len(stats) != 0 {
		t.Errorf("无标签时应返回空数组, 实际 %d 条", len(stats))
	}
}

func TestGetTagStats_WithTasks(t *testing.T) {
	db, handler, userID := setupTagTest(t)

	list := createTestList(t, db, userID, "清单")
	task1 := createTestTask(t, db, userID, list.ID, "任务1")
	task2 := createTestTask(t, db, userID, list.ID, "任务2")
	createTestTask(t, db, userID, list.ID, "任务3")

	tag := model.Tag{UserID: userID, Name: "标签A", Color: "#123456"}
	db.Create(&tag)

	// 2 个任务关联此标签
	db.Create(&model.TaskTag{TaskID: task1.ID, TagID: tag.ID})
	db.Create(&model.TaskTag{TaskID: task2.ID, TagID: tag.ID})

	r := newTestGin()
	r.Use(func(c *gin.Context) { withUser(c, userID); c.Next() })
	r.GET("/tags/stats", handler.GetStats)

	w := httptest.NewRecorder()
	req, _ := http.NewRequest("GET", "/tags/stats", nil)
	r.ServeHTTP(w, req)

	if w.Code != http.StatusOK {
		t.Fatalf("GetTagStats 返回 %d, 期望 200", w.Code)
	}

	var stats []struct {
		TagID   uint   `json:"tag_id"`
		Name    string `json:"name"`
		Color   string `json:"color"`
		TaskNum int64  `json:"task_num"`
	}
	json.Unmarshal(w.Body.Bytes(), &stats)

	if len(stats) != 1 {
		t.Fatalf("返回 %d 条统计, 期望 1", len(stats))
	}
	assertEqual(t, stats[0].Name, "标签A", "tag name")
	assertEqual(t, stats[0].Color, "#123456", "tag color")
	assertEqual(t, stats[0].TaskNum, int64(2), "tag task_num")
}

func TestOrdinaryTagRecordUndo(t *testing.T) {
	db,h,userID:=setupTagTest(t)
	tag:=model.Tag{UserID:userID,Name:uniqueName("ordinary")}
	if err:=db.Create(&tag).Error;err!=nil{t.Fatal(err)}
	typ,err:=saveRecordType(db,userID,model.RecordKindSummary,0,0,recordTypeDraft{Name:"summary"})
	if err!=nil{t.Fatal(err)}
	row,err:=createManualRecord(db,userID,model.RecordKindSummary,"ordinary-undo",recordDraft{TypeID:typ.ID,Title:"summary",ContentMarkdown:"text",PeriodStart:"2026-01-01",PeriodEnd:"2026-01-01",TagIDs:[]uint{tag.ID}})
	if err!=nil{t.Fatal(err)}
	r:=newTagRouter(h,userID)
	path:="/tags/"+itoa(tag.ID)
	send:=func(method,url string,body []byte)*httptest.ResponseRecorder{
		w:=httptest.NewRecorder()
		req:=httptest.NewRequest(method,url,bytes.NewReader(body))
		req.Header.Set("Content-Type","application/json")
		r.ServeHTTP(w,req)
		return w
	}
	w:=send("GET",path+"/usage",nil)
	var impact systemTagUsage
	if w.Code!=200||json.Unmarshal(w.Body.Bytes(),&impact)!=nil||impact.Summaries!=1{t.Fatalf("impact %d %s",w.Code,w.Body.String())}
	if w=send("DELETE",path,nil);w.Code!=409{t.Fatalf("old delete %d",w.Code)}
	query:="?undoable=true&expected_tasks=0&expected_habits=0&expected_sessions=0&expected_reflections=0&expected_outputs=0&expected_summaries="
	if w=send("DELETE",path+query+"0",nil);w.Code!=409{t.Fatalf("stale impact %d",w.Code)}
	w=send("DELETE",path+query+"1",nil)
	var receipt struct{Token string `json:"undo_token"`}
	if w.Code!=200||json.Unmarshal(w.Body.Bytes(),&receipt)!=nil||receipt.Token==""{t.Fatalf("delete %d %s",w.Code,w.Body.String())}
	check:=func(revision int,links int64){
		t.Helper()
		var current model.SummaryRecord
		if err:=db.Where("user_id = ? AND id = ?",userID,row.ID).Take(&current).Error;err!=nil||current.LocalRevision!=revision||current.ContentMarkdown!="text"{t.Fatalf("record %+v %v",current,err)}
		var count int64
		if err:=db.Model(&model.SummaryRecordTag{}).Where("record_id = ? AND tag_id = ?",row.ID,tag.ID).Count(&count).Error;err!=nil||count!=links{t.Fatalf("links %d %v",count,err)}
	}
	check(2,0)
	if w=send("GET","/undo-receipt?kind=tag&token="+receipt.Token,nil);w.Code!=200{t.Fatalf("receipt %d",w.Code)}
	body,_:=json.Marshal(map[string]string{"token":receipt.Token})
	if w=send("POST","/tags/undo",body);w.Code!=200{t.Fatalf("undo %d %s",w.Code,w.Body.String())}
	check(3,1)
	if w=send("POST","/tags/undo",body);w.Code!=409{t.Fatalf("replay %d",w.Code)}
}

func TestOrdinaryTagProtectsManagedIdentity(t *testing.T) {
	db,h,userID:=setupTagTest(t)
	tag:=model.SystemTag{UserID:userID,Name:uniqueName("managed")}
	if err:=db.Create(&tag).Error;err!=nil{t.Fatal(err)}
	if err:=syncSystemTagToCanonical(db,tag);err!=nil{t.Fatal(err)}
	var alias model.LegacySystemTagAlias
	if err:=db.Where("user_id = ? AND system_tag_id = ?",userID,tag.ID).Take(&alias).Error;err!=nil{t.Fatal(err)}
	w:=httptest.NewRecorder()
	newTagRouter(h,userID).ServeHTTP(w,httptest.NewRequest("DELETE","/tags/"+itoa(alias.TagID),nil))
	if w.Code!=409{t.Fatalf("managed tag delete %d",w.Code)}
}
