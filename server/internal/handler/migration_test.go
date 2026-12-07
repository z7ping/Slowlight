package handler

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"strings"
	"strconv"
	"time"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"slowlight/internal/model"
)

func migrationRouter(h *MigrationHandler, userID uint) *gin.Engine {
	r := newTestGin()
	r.Use(func(c *gin.Context) { withUser(c, userID); c.Next() })
	r.POST("/migration/preview", h.PreviewMigration)
	r.POST("/migration/execute", h.ExecuteMigration)
	r.POST("/migration/recover", h.RecoverMigration)
	return r
}


func TestP05MigrationPreservesRealGoalVersions(t *testing.T) {
    db:=setupTestDB(t)
    tx:=beginTx(t,db)
    user:=createTestUser(t,tx)
    router:=migrationRouter(NewMigrationHandler(tx),user.ID)
    title:=uniqueName("迁移带历史版本的习惯")
    body,_:=json.Marshal(map[string]interface{}{
        "habits":[]map[string]interface{}{{
            "id":47,"name":title,"frequency":"daily",
            "schedule_rule":"{}","record_type":"count","record_unit":"杯",
            "goal_period":"week","goal_metric":"count","goal_value":5,
            "goal_history":[]map[string]interface{}{
                {"revision":1,"goal_period":"week","goal_metric":"count",
                 "goal_value":3,"record_type":"count","record_unit":"杯",
                 "schedule_rule":"{}","effective_at":"2026-09-01T09:00:00Z"},
                {"revision":2,"goal_period":"week","goal_metric":"count",
                 "goal_value":5,"record_type":"count","record_unit":"杯",
                 "schedule_rule":"{}","effective_at":"2026-10-01T09:00:00Z"},
            },
        }},
    })
    req:=httptest.NewRequest(http.MethodPost,"/migration/execute",bytes.NewReader(body))
    req.Header.Set("Content-Type","application/json")
    rec:=httptest.NewRecorder()
    router.ServeHTTP(rec,req)
    if rec.Code!=http.StatusOK {t.Fatalf("migration=%d %s",rec.Code,rec.Body.String())}
    var habit model.Habit
    if err:=tx.Where("user_id = ? AND name = ?",user.ID,title).First(&habit).Error;err!=nil{t.Fatal(err)}
    if habit.GoalValue!=5 || habit.GoalMetric!="count" || habit.RecordUnit!="杯" {
        t.Fatalf("migration lost the current goal: %+v",habit)
    }
    var versions []model.HabitGoalRevision
    if err:=tx.Where("habit_id = ? AND user_id = ?",habit.ID,user.ID).
        Order("revision ASC").Find(&versions).Error;err!=nil{t.Fatal(err)}
    if len(versions)!=2 || versions[0].GoalValue!=3 ||
        versions[1].GoalValue!=5 || versions[0].HabitID!=habit.ID {
        t.Fatalf("migration lost or rewrote original versions: %+v",versions)
    }
}

func TestExecuteMigrationCloudPolicyReusesSameNameEntities(t *testing.T) {
	db := setupTestDB(t)
	tx := beginTx(t, db)
	user := createTestUser(t, tx)
	list := model.List{UserID: user.ID, Name: uniqueName("云端清单")}
	if err := tx.Create(&list).Error; err != nil {
		t.Fatal(err)
	}
	r := migrationRouter(NewMigrationHandler(tx), user.ID)
	body, _ := json.Marshal(map[string]interface{}{
		"conflict_policy": "cloud",
		"lists":           []map[string]interface{}{{"id": 1, "name": list.Name}},
		"tasks":           []map[string]interface{}{{"id": 2, "list_id": 1, "title": "复用云端清单"}},
	})
	w := httptest.NewRecorder()
	req, _ := http.NewRequest(http.MethodPost, "/migration/execute", bytes.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("返回 %d: %s", w.Code, w.Body.String())
	}
	var task model.Task
	if err := tx.Where("user_id = ? AND title = ?", user.ID, "复用云端清单").First(&task).Error; err != nil || task.ListID != list.ID {
		t.Fatalf("未复用云端清单: task=%#v err=%v", task, err)
	}
}

func TestExecuteMigrationCreatesCoreEntities(t *testing.T) {
	db := setupTestDB(t)
	tx := beginTx(t, db)
	user := createTestUser(t, tx)
	r := migrationRouter(NewMigrationHandler(tx), user.ID)
	payload := map[string]interface{}{
		"lists":       []map[string]interface{}{{"id": 11, "name": uniqueName("迁移清单"), "icon": "📋", "color": "#1890ff"}},
		"tags":        []map[string]interface{}{{"id": 12, "name": uniqueName("迁移标签"), "color": "#0075de"}},
		"system_tags": []map[string]interface{}{{"id": 16, "name": uniqueName("迁移系统标签"), "icon": "🏷️", "color": "#1890ff"}},
		"habits":      []map[string]interface{}{{"id": 13, "name": uniqueName("迁移习惯"), "icon": "✅", "color": "#52c41a", "frequency": "daily", "system_tag_id": 16}},
		"tasks":       []map[string]interface{}{{"id": 14, "list_id": 11, "title": "迁移任务", "priority": "high", "tag_ids": []int{12}, "system_tag_id": 16}},
		"subtasks":    []map[string]interface{}{{"id": 18, "task_id": 14, "title": "迁移子任务", "is_completed": true, "sort_order": 1}},
		"habit_logs":  []map[string]interface{}{{"id": 15, "habit_id": 13, "task_id": 14, "date": "2026-08-27", "note": "迁移日志"}},
		"sessions":    []map[string]interface{}{{"id": 17, "session_type": "work", "task_id": 14, "system_tag_id": 16, "started_at": "2026-08-27T10:00:00Z", "ended_at": "2026-08-27T10:25:00Z", "duration_sec": 1500, "device": "windows"}},
	}
	body, _ := json.Marshal(payload)
	w := httptest.NewRecorder()
	req, _ := http.NewRequest(http.MethodPost, "/migration/execute", bytes.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("返回 %d: %s", w.Code, w.Body.String())
	}
	var response map[string]interface{}
	json.Unmarshal(w.Body.Bytes(), &response)
	created := response["created"].(map[string]interface{})
	if created["tasks"].(float64) != 1 || created["subtasks"].(float64) != 1 || created["habits"].(float64) != 1 || created["habit_logs"].(float64) != 1 || created["sessions"].(float64) != 1 || created["system_tags"].(float64) != 1 {
		t.Fatalf("创建数量错误: %#v", created)
	}
	var report model.MigrationReport
	if err := tx.Where("user_id = ?", user.ID).First(&report).Error; err != nil || report.Status != "succeeded" || report.Created == "" {
		t.Fatalf("迁移审计报告不完整: report=%#v err=%v", report, err)
	}
	var task model.Task
	if err := tx.Preload("Tags").Where("user_id = ? AND title = ?", user.ID, "迁移任务").First(&task).Error; err != nil || len(task.Tags) != 1 || task.SystemTagID == nil {
		t.Fatalf("任务关联未迁移: task=%#v err=%v", task, err)
	}
	var subtask model.Subtask
	if err := tx.Where("task_id = ? AND title = ?", task.ID, "迁移子任务").First(&subtask).Error; err != nil || !subtask.IsCompleted || subtask.SortOrder != 1 {
		t.Fatalf("子任务未迁移: subtask=%#v err=%v", subtask, err)
	}
	var session model.WorkSession
	if err := tx.Where("user_id = ?", user.ID).First(&session).Error; err != nil || session.TaskID == nil || session.SystemTagID == nil || session.DurationSec != 1500 || session.StartedAt.IsZero() || session.EndedAt == nil || !session.EndedAt.Equal(time.Date(2026, 8, 27, 10, 25, 0, 0, time.UTC)) {
		t.Fatalf("专注记录关联未迁移: session=%#v err=%v", session, err)
	}
}

func TestMigrationReportStoresReplayMap(t *testing.T) {
	db := setupTestDB(t)
	if !db.Migrator().HasColumn(&model.MigrationReport{}, "id_map") {
		t.Fatal("missing migration id_map column")
	}
}

func TestMigrationRetryReusesIDMap(t *testing.T) {
	db := setupTestDB(t)
	tx := beginTx(t, db)
	user := createTestUser(t, tx)
	router := migrationRouter(NewMigrationHandler(tx), user.ID)
	name := uniqueName("迁移重试")
	body, _ := json.Marshal(map[string]interface{}{
		"lists": []map[string]interface{}{{"id": 91, "name": name}},
	})
	execute := func() (int, map[string]interface{}) {
		w := httptest.NewRecorder()
		req, _ := http.NewRequest(http.MethodPost, "/migration/execute", bytes.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		router.ServeHTTP(w, req)
		var response map[string]interface{}
		if err := json.Unmarshal(w.Body.Bytes(), &response); err != nil { t.Fatal(err) }
		return w.Code, response
	}
	code1, first := execute()
	code2, second := execute()
	if code1 != http.StatusOK || code2 != http.StatusOK {
		t.Fatalf("migration status %d / %d: %v", code1, code2, second)
	}
	ids1 := first["id_map"].(map[string]interface{})["lists"].(map[string]interface{})
	ids2 := second["id_map"].(map[string]interface{})["lists"].(map[string]interface{})
	if ids1["91"] != ids2["91"] || ids1["91"] == nil {
		t.Fatalf("id map lost on retry: %v / %v", ids1, ids2)
	}
	var count int64
	tx.Model(&model.List{}).Where("user_id = ? AND name = ?", user.ID, name).Count(&count)
	if count != 1 { t.Fatalf("repeated insert: %d", count) }
	// Reports created before ID mapping was persisted must not pretend to replay.
	if err := tx.Model(&model.MigrationReport{}).Where("user_id = ?", user.ID).
		Update("id_map", "").Error; err != nil { t.Fatal(err) }
	code3, _ := execute()
	if code3 != http.StatusConflict { t.Fatalf("legacy report should return 409, got %d", code3) }
}

func TestMigrationRejectsModifiedSnapshotForSameSource(t *testing.T) {
    db := setupTestDB(t)
    tx := beginTx(t, db)
    user := createTestUser(t, tx)
    router := migrationRouter(NewMigrationHandler(tx), user.ID)
    source := uniqueName("source")
    send := func(name string) int {
        data, _ := json.Marshal(map[string]interface{}{
            "source_id": source,
            "lists": []map[string]interface{}{{"id": 97, "name": name}},
        })
        w := httptest.NewRecorder()
        req, _ := http.NewRequest(http.MethodPost, "/migration/execute", bytes.NewReader(data))
        req.Header.Set("Content-Type", "application/json")
        router.ServeHTTP(w, req)
        return w.Code
    }
    if got := send(uniqueName("原始记录")); got != http.StatusOK {
        t.Fatalf("initial migration failed: %d", got)
    }
    if got := send(uniqueName("修改后记录")); got != http.StatusConflict {
        t.Fatalf("changed source snapshot should be blocked, got %d", got)
    }
}

func TestMigrationWizardPerItemPolicyAndReadOnlyRecovery(t *testing.T) {
 db := setupTestDB(t)
 tx := beginTx(t, db)
 user := createTestUser(t, tx)
 existingA := model.List{UserID: user.ID, Name: uniqueName("本地优先")}
 existingB := model.List{UserID: user.ID, Name: uniqueName("云端优先")}
 existingC := model.List{UserID: user.ID, Name: uniqueName("保留两份")}
 for _, row := range []*model.List{&existingA, &existingB, &existingC} {
   if err := tx.Create(row).Error; err != nil { t.Fatal(err) }
 }
 router := migrationRouter(NewMigrationHandler(tx), user.ID)
 snapshot := map[string]interface{}{
   "source_id": uniqueName("wizard-source"),
   "lists": []map[string]interface{}{
     {"id": 1, "name": existingA.Name},
     {"id": 2, "name": existingB.Name},
     {"id": 3, "name": existingC.Name},
   },
 }
 call := func(path string, body map[string]interface{}) (int, map[string]interface{}) {
   data, err := json.Marshal(body)
   if err != nil { t.Fatal(err) }
   w := httptest.NewRecorder()
   req, _ := http.NewRequest(http.MethodPost, path, bytes.NewReader(data))
   req.Header.Set("Content-Type", "application/json")
   router.ServeHTTP(w, req)
   out := map[string]interface{}{}
   if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil { t.Fatal(err) }
   return w.Code, out
 }
 code, preview := call("/migration/preview", snapshot)
 if code != 200 { t.Fatalf("preview: %d %v", code, preview) }
 version, ok := preview["preview_version"].(string)
 if !ok || version == "" { t.Fatalf("missing preview version: %v", preview) }
 choices := []map[string]interface{}{
   {"entity": "list", "local_id": 1, "policy": "local"},
   {"entity": "list", "local_id": 2, "policy": "cloud"},
   {"entity": "list", "local_id": 3, "policy": "both"},
 }
 execute := map[string]interface{}{
   "source_id": snapshot["source_id"],
   "lists": snapshot["lists"],
   "preview_version": version,
   "conflict_policy": "reject",
   "conflict_choices": choices,
 }
 code, result := call("/migration/execute", execute)
 if code != 200 { t.Fatalf("execute: %d %v", code, result) }
 idmap := result["id_map"].(map[string]interface{})["lists"].(map[string]interface{})
 if idmap["2"] != float64(existingB.ID) { t.Fatalf("cloud record not reused: %v", idmap) }
 var orig, renamed, duplicate model.List
 if err := tx.Where("id = ?", existingA.ID).First(&orig).Error; err != nil { t.Fatal(err) }
 if orig.Name == existingA.Name { t.Fatalf("local conflict did not back up cloud: %v", orig) }
 if err := tx.Where("user_id = ? AND name = ?", user.ID, existingA.Name).First(&renamed).Error; err != nil { t.Fatal(err) }
 if renamed.ID == existingA.ID { t.Fatalf("local record was not imported") }
 if err := tx.Where("user_id = ? AND name = ?", user.ID, existingC.Name+"（本地副本）").First(&duplicate).Error; err != nil { t.Fatalf("both copy missing: %v", err) }
 code, recovered := call("/migration/recover", execute)
 if code != 200 { t.Fatalf("recover: %d %v", code, recovered) }
 idmapRecovery := recovered["id_map"].(map[string]interface{})["lists"].(map[string]interface{})
 if idmapRecovery["3"] != idmap["3"] { t.Fatalf("recovery ID mapping mismatch: %v", idmapRecovery) }
 var count int64
 tx.Model(&model.List{}).Where("user_id = ?", user.ID).Count(&count)
 if count != 5 { t.Fatalf("unexpected list count (possible repeat import): %d", count) }
 code, replay := call("/migration/execute", execute)
 if code != 200 { t.Fatalf("same snapshot replay: %d %v", code, replay) }
 tx.Model(&model.List{}).Where("user_id = ?", user.ID).Count(&count)
 if count != 5 { t.Fatalf("replay duplicated data: %d", count) }
}

func TestMigrationWizardStalePreviewIsRejected(t *testing.T) {
 db := setupTestDB(t)
 tx := beginTx(t, db)
 user := createTestUser(t, tx)
 router := migrationRouter(NewMigrationHandler(tx), user.ID)
 snapshot := map[string]interface{}{
   "source_id": uniqueName("stale-source"),
   "lists": []map[string]interface{}{{"id": 1, "name": uniqueName("新增清单")}},
 }
 call := func(path string, value map[string]interface{}) (int, map[string]interface{}) {
   data, _ := json.Marshal(value)
   w := httptest.NewRecorder()
   req, _ := http.NewRequest(http.MethodPost, path, bytes.NewReader(data))
   req.Header.Set("Content-Type", "application/json")
   router.ServeHTTP(w, req)
   result := map[string]interface{}{}
   json.Unmarshal(w.Body.Bytes(), &result)
   return w.Code, result
 }
 code, preview := call("/migration/preview", snapshot)
 if code != 200 { t.Fatalf("preview: %d %v", code, preview) }
 name := snapshot["lists"].([]map[string]interface{})[0]["name"].(string)
 row := model.List{UserID: user.ID, Name: name}
 if err := tx.Create(&row).Error; err != nil { t.Fatal(err) }
 snapshot["preview_version"] = preview["preview_version"]
 snapshot["conflict_policy"] = "reject"
 code, result := call("/migration/execute", snapshot)
 if code != http.StatusConflict { t.Fatalf("stale preview should 409, got %d: %v", code, result) }
 var count int64
 tx.Model(&model.List{}).Where("user_id = ? AND name = ?", user.ID, name).Count(&count)
 if count != 1 { t.Fatalf("stale preview unexpectedly inserted: %d", count) }
}

func TestMigrationSnapshotRejectsUnknownTopLevel(t *testing.T) {
	// The legacy client includes extra local fields inside goal_history rows.
	body := []byte(`{"source_id":"old","habits":[{"id":1,"goal_history":[{"id":4,"habit_id":1,"revision":1,"goal_value":3}]}]}`)
	var snapshot MigrationSnapshot
	if err := json.Unmarshal(body, &snapshot); err != nil {
		t.Fatal(err)
	}
	if snapshot.SourceID != "old" || len(snapshot.Habits) != 1 ||
		len(snapshot.Habits[0].GoalHistory) != 1 || snapshot.Habits[0].GoalHistory[0].GoalValue != 3 {
		t.Fatalf("legacy payload lost data: %+v", snapshot)
	}
	encoded, err := json.Marshal(snapshot)
	if err != nil {
		t.Fatal(err)
	}
	type legacySnapshot MigrationSnapshot
	previous, err := json.Marshal(legacySnapshot(snapshot))
	if err != nil || !bytes.Equal(encoded, previous) {
		t.Fatal("legacy fingerprint serialization changed")
	}
	for _, raw := range []string{
		`null`, `[]`, `{"record_types":[]}`, `{"record_sources":[]}`,
		`{"output_records":[{"id":1}]}`, `{"summary_records":[]}`,
		`{"record_links":[]}`, `{"record_external_keys":[]}`,
		`{"output_record_tags":[]}`, `{"summary_record_tags":[]}`,
		`{"schema_version":2}`, `{"review_reports":[]}`,
	} {
		if err := json.Unmarshal([]byte(raw), &snapshot); err == nil {
			t.Errorf("unsupported snapshot accepted: %s", raw)
		}
	}
}

func TestMigrationRoutesRejectUnsupportedSnapshotBeforeDatabase(t *testing.T) {
	router := migrationRouter(NewMigrationHandler(nil), 1)
	for _, path := range []string{"/migration/preview", "/migration/execute", "/migration/recover"} {
		req := httptest.NewRequest(http.MethodPost, path,
			bytes.NewBufferString(`{"source_id":"test","output_records":[{"id":1}]}`))
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		router.ServeHTTP(rec, req)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("%s returned %d, want 400", path, rec.Code)
		}
	}
}

func TestRecordDomainMigrationPreviewExecuteRecover(t *testing.T) {
	db:=beginTx(t,setupTestDB(t))
	user:=createTestUser(t,db)
	now:=time.Now().UTC().Truncate(time.Microsecond)
	requestID:="local-request"
	fingerprint:="v1:"+strings.Repeat("a",64)
	sourceID:=uint(90)
	externalID:="daily-1"
	snapshot:=MigrationSnapshot{SourceID:"record-domain-test",ConflictPolicy:"reject",
		Tags:[]MigrationTag{{LocalID:70,Name:"迁移标签"}},
		SystemTags:[]MigrationTag{{LocalID:71,Name:"迁移观察标签"}},
		RecordDomain:&migrationRecordDomain{
			Version:1,
			Types:[]model.RecordType{
				{ID:10,Kind:model.RecordKindOutput,Name:"成果",Revision:1,CreatedAt:now,UpdatedAt:now},
				{ID:11,Kind:model.RecordKindSummary,Name:"总结",Revision:2,CreatedAt:now,UpdatedAt:now,DisabledAt:&now},
			},
			Sources:[]model.RecordSource{{ID:sourceID,Name:"来源",Revision:1,CreatedAt:now,UpdatedAt:now}},
			Outputs:[]migrationOutput{{OutputRecord:model.OutputRecord{ID:20,TypeID:10,Title:"文章",OccurredDate:"2026-01-01",LocalRevision:2,CreatedAt:now,UpdatedAt:now},RequestID:&requestID,Fingerprint:&fingerprint}},
			Summaries:[]migrationSummary{{SummaryRecord:model.SummaryRecord{ID:21,TypeID:11,Title:"总结",ContentMarkdown:"text",PeriodStart:"2026-01-01",PeriodEnd:"2026-01-02",RecordedAt:now,SourceID:&sourceID,ExternalID:&externalID,SourceRevision:3,LocalRevision:4,CreatedAt:now,UpdatedAt:now,DeletedAt:gorm.DeletedAt{Time:now,Valid:true}}}},
			Keys:[]model.RecordExternalKey{{SourceID:sourceID,ExternalID:externalID,Kind:model.RecordKindSummary,RecordID:21,CreatedAt:now,UpdatedAt:now,DeletedAt:gorm.DeletedAt{Time:now,Valid:true}}},
			OutputTags:[]model.OutputRecordTag{{RecordID:20,TagID:70}},
			SummaryTags:[]model.SummaryRecordTag{{RecordID:21,TagID:70}},
			Links:[]migrationRecordLink{{RecordLink:model.RecordLink{RecordKind:model.RecordKindOutput,RecordID:20,TargetKind:"task",TargetID:12345,CreatedAt:now},Unavailable:true}},
			TagAliases:[]migrationTagAlias{{SystemTagID:71,TagID:70}},
		},
	}
	// Real same-name configuration requires explicit policy; no silent merge.
	cloud,err:=saveRecordType(db,user.ID,model.RecordKindOutput,0,0,recordTypeDraft{Name:"成果"})
	if err!=nil{t.Fatal(err)}
	r:=migrationRouter(NewMigrationHandler(db),user.ID)
	send:=func(path string)*httptest.ResponseRecorder{
		raw,err:=json.Marshal(snapshot);if err!=nil{t.Fatal(err)}
		w:=httptest.NewRecorder()
		req:=httptest.NewRequest("POST",path,bytes.NewReader(raw));req.Header.Set("Content-Type","application/json")
		r.ServeHTTP(w,req);return w
	}
	preview:=send("/migration/preview")
	var result struct{
		Summary map[string]int `json:"summary"`
		Conflicts []MigrationConflict `json:"conflicts"`
		PreviewVersion string `json:"preview_version"`
	}
	if preview.Code!=200||json.Unmarshal(preview.Body.Bytes(),&result)!=nil||result.Summary["record_external_keys"]!=1||len(result.Conflicts)!=1||result.Conflicts[0].Entity!="record_type"||result.Conflicts[0].RemoteID!=cloud.ID{
		t.Fatalf("preview %d %s",preview.Code,preview.Body.String())
	}
	snapshot.PreviewVersion=result.PreviewVersion
	snapshot.ConflictChoices=[]MigrationConflictChoice{{Entity:"record_type",LocalID:10,Policy:"cloud"}}
	executed:=send("/migration/execute")
	var receipt struct{
		Created map[string]int `json:"created"`
		IDMap map[string]map[string]uint `json:"id_map"`
	}
	if executed.Code!=200||json.Unmarshal(executed.Body.Bytes(),&receipt)!=nil||receipt.Created["record_links"]!=1||receipt.IDMap["record_types"]["10"]!=cloud.ID{
		t.Fatalf("execute %d %s",executed.Code,executed.Body.String())
	}
	var alias model.LegacySystemTagAlias
	if err:=db.Where("user_id = ? AND system_tag_id = ?",user.ID,receipt.IDMap["system_tags"]["71"]).Take(&alias).Error;err!=nil||alias.TagID!=receipt.IDMap["tags"]["70"]{t.Fatalf("alias %+v %v",alias,err)}
	outID,sumID:=receipt.IDMap["output_records"]["20"],receipt.IDMap["summary_records"]["21"]
	if outID==0||sumID==0||receipt.IDMap["unavailable_targets"]["task:12345"]==0{t.Fatal("missing mapping")}
	var out model.OutputRecord
	if err:=db.Where("id = ? AND user_id = ?",outID,user.ID).Take(&out).Error;err!=nil||out.TypeID!=cloud.ID||out.LocalRevision!=2||out.OccurredAt!=nil||out.RequestFingerprint==nil||*out.RequestFingerprint!="m1:"+strings.Repeat("a",64){t.Fatalf("output %+v %v",out,err)}
	var summary model.SummaryRecord
	if err:=db.Unscoped().Where("id = ? AND user_id = ?",sumID,user.ID).Take(&summary).Error;err!=nil||!summary.DeletedAt.Valid||summary.SourceRevision!=3||summary.LocalRevision!=4{t.Fatalf("summary %+v %v",summary,err)}
	var key model.RecordExternalKey
	if err:=db.Unscoped().Where("user_id = ? AND source_id = ? AND external_id = ?",user.ID,summary.SourceID,externalID).Take(&key).Error;err!=nil||key.RecordID!=sumID||!key.DeletedAt.Valid{t.Fatalf("external key %+v %v",key,err)}
	links,err:=listRecordLinks(db,user.ID,model.RecordKindOutput,outID)
	if err!=nil||len(links)!=1||links[0].Available{t.Fatalf("unavailable link %+v %v",links,err)}
	for _,path:=range []string{"/migration/execute","/migration/recover"}{
		w:=send(path)
		var replay struct{IDMap map[string]map[string]uint `json:"id_map"`}
		if w.Code!=200||json.Unmarshal(w.Body.Bytes(),&replay)!=nil||replay.IDMap["output_records"]["20"]!=outID||replay.IDMap["unavailable_targets"]["task:12345"]!=receipt.IDMap["unavailable_targets"]["task:12345"]{t.Fatalf("replay %d %s",w.Code,w.Body.String())}
	}
}

func TestRecordMigrationRejectsMissingTablesAndUnknownVersion(t *testing.T) {
	for _,raw:=range []string{
		`{"source_id":"test","record_domain":null}`,
		`{"source_id":"test","record_domain":{"version":1}}`,
		`{"source_id":"test","record_domain":{"version":2,"record_types":[],"record_sources":[],"output_records":[],"summary_records":[],"record_external_keys":[],"output_record_tags":[],"summary_record_tags":[],"record_links":[]}}`,
		`{"source_id":"test","record_domain":{"version":1,"record_types":[],"record_sources":[],"output_records":[],"summary_records":[],"record_external_keys":[],"output_record_tags":[],"summary_record_tags":[],"record_links":[],"unknown":[]}}`,
	}{
		var snapshot MigrationSnapshot
		if err:=json.Unmarshal([]byte(raw),&snapshot);err==nil{t.Fatalf("accepted %s",raw)}
	}
}

func TestCancelledTaskMigration(t *testing.T) {
	db := setupTestDB(t)
	tx := beginTx(t, db)
	user := createTestUser(t, tx)
	r := migrationRouter(NewMigrationHandler(tx), user.ID)
	body := []byte(`{"source_id":"cancelled-task-test","lists":[{"id":1,"name":"历史归档"}],"tasks":[{"id":2,"list_id":1,"title":"已取消原始任务","is_cancelled":true}]}`)
	w := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/migration/execute", bytes.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	r.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("迁移失败: %d %s", w.Code, w.Body.String())
	}
	var task model.Task
	if err := tx.Where("user_id = ? AND title = ?", user.ID, "已取消原始任务").First(&task).Error; err != nil {
		t.Fatal(err)
	}
	if !task.IsCancelled || task.IsCompleted || task.CompletedAt != nil {
		t.Fatalf("迁移后的任务状态错误: %+v", task)
	}
}

func TestMigrationCoreRejectsIncompleteGraphBeforeDB(t *testing.T) {
  cases := []string{
    `{"lists":[{"id":1,"name":"ok"}],"tasks":[{"id":2,"list_id":99,"title":"orphan"}]}`,
    `{"lists":[{"id":1,"name":"a"},{"id":1,"name":"b"}]}`,
    `{"habits":[{"id":1,"name":"habit"}],"habit_logs":[{"id":2,"habit_id":1,"date":"2026-02-30"}]}`,
    `{"lists":[{"id":1,"name":"ok"}],"tasks":[{"id":2,"list_id":1,"title":"task","tag_ids":[99]}]}`,
    `{"sessions":[{"id":1,"session_type":"work","started_at":"2026-01-01T09:00:00Z","ended_at":"bad"}]}`,
  }
  router := migrationRouter(NewMigrationHandler(nil), 1)
  for _, body := range cases {
    for _, route := range []string{"/migration/preview","/migration/execute"} {
      req:=httptest.NewRequest(http.MethodPost,route,strings.NewReader(body))
      req.Header.Set("Content-Type","application/json")
      rec:=httptest.NewRecorder()
      router.ServeHTTP(rec,req)
      if rec.Code!=http.StatusConflict{t.Fatalf("%s got %d: %s",route,rec.Code,rec.Body.String())}
    }
  }
}

func TestObservationMigrationPreservesReflectionAndCanonicalLinks(t *testing.T){
 db:=beginTx(t,setupTestDB(t))
 user:=createTestUser(t,db)
 router:=migrationRouter(NewMigrationHandler(db),user.ID)
 snapshot:=map[string]interface{}{
  "source_id":uniqueName("observation-domain"),
  "tags":[]map[string]interface{}{{"id":7,"name":uniqueName("label")}},
  "system_tags":[]map[string]interface{}{{"id":8,"name":uniqueName("legacy")}},
  "habits":[]map[string]interface{}{{"id":9,"name":uniqueName("habit"),"frequency":"daily"}},
  "observation_domain":map[string]interface{}{
    "version":1,"reflections":[]map[string]interface{}{
      {"id":10,"entry_type":"reflection","question_id":"habit_streak_9","content":"原始回应","context_json":"{\"observation_tag_id\":8}","created_at":"2026-11-04T08:00:00Z","updated_at":"2026-11-05T08:00:00Z"},
    },
    "habit_tags":[]map[string]interface{}{{"entity_id":9,"tag_id":7}},
    "work_session_tags":[]interface{}{},
    "reflection_tags":[]map[string]interface{}{{"entity_id":10,"tag_id":7}},
  },
 }
 body,_:=json.Marshal(snapshot)
 call:=func(route string)map[string]interface{}{
  req:=httptest.NewRequest(http.MethodPost,route,bytes.NewReader(body));req.Header.Set("Content-Type","application/json")
  w:=httptest.NewRecorder();router.ServeHTTP(w,req)
  if w.Code!=http.StatusOK{t.Fatalf("%s: %d %s",route,w.Code,w.Body.String())}
  var data map[string]interface{};if err:=json.Unmarshal(w.Body.Bytes(),&data);err!=nil{t.Fatal(err)};return data
 }
 preview:=call("/migration/preview")
 if preview["summary"].(map[string]interface{})["reflections"]!=float64(1){t.Fatal("missing preview coverage")}
 result:=call("/migration/execute");replay:=call("/migration/recover")
 if result["created"].(map[string]interface{})["reflection_tags"]!=float64(1){t.Fatal("missing relation count")}
 idMap:=result["id_map"].(map[string]interface{})
 id:=func(table,key string)uint{return uint(idMap[table].(map[string]interface{})[key].(float64))}
 var reflection model.Reflection
 if err:=db.Where("user_id = ? AND id = ?",user.ID,id("reflections","10")).First(&reflection).Error;err!=nil{t.Fatal(err)}
 if reflection.Content!="原始回应"||reflection.QuestionID!="habit_streak_"+strconv.FormatUint(uint64(id("habits","9")),10)||!reflection.CreatedAt.Equal(time.Date(2026,11,4,8,0,0,0,time.UTC)){t.Fatalf("reflection not preserved: %+v",reflection)}
 var context map[string]uint
 if err:=json.Unmarshal([]byte(reflection.Context),&context);err!=nil||context["observation_tag_id"]!=id("system_tags","8"){t.Fatal("context identity not remapped")}
 var links int64
 if err:=db.Model(&model.ReflectionTag{}).Where("reflection_id = ? AND tag_id = ?",reflection.ID,id("tags","7")).Count(&links).Error;err!=nil||links!=1{t.Fatal("reflection tag not migrated")}
 if replay["id_map"].(map[string]interface{})["reflections"].(map[string]interface{})["10"]!=float64(reflection.ID){t.Fatal("recovery mapping mismatch")}
}

func TestMigrationBehaviorEventMatchesExactLogAndRejectsAmbiguity(t *testing.T) {
 stamp:=time.Date(2026,11,4,8,0,0,0,time.UTC)
 later:=stamp.Add(time.Minute)
 event:=migrationBehaviorEvent{ID:1,EntityID:4,EntityType:"habit",EventType:"habit_checked",CreatedAt:stamp,OccurredAt:stamp,Metadata:`{"date":"2026-11-04"}`}
 logs:=[]MigrationLog{{LocalID:10,HabitID:4,Date:"2026-11-04",CreatedAt:&stamp},{LocalID:11,HabitID:4,Date:"2026-11-04",CreatedAt:&later}}
 id,meta,err:=migrationEventLog(event,logs)
 if err!=nil||id!=10||string(meta["habit_date"])!="\"2026-11-04\""{t.Fatalf("wrong log %d %v %v",id,meta,err)}
 logs[1].CreatedAt=&stamp
 if _,_,err:=migrationEventLog(event,logs);err==nil{t.Fatal("ambiguous same-day log accepted")}
 event.Metadata=`{"habit_date":"2026-11-04","habit_log_id":11}`
 if id,_,err:=migrationEventLog(event,logs);err!=nil||id!=11{t.Fatalf("explicit log identity lost %d %v",id,err)}
}
func TestFactMigrationPreservesHistoryAndException(t *testing.T) {
 db:=beginTx(t,setupTestDB(t));user:=createTestUser(t,db)
 stamp:=time.Date(2026,11,4,8,0,0,0,time.UTC)
 s:=MigrationSnapshot{SourceID:uniqueName("fact-domain"),
  Habits:[]MigrationHabit{{LocalID:3,Name:uniqueName("habit"),Frequency:"daily",CreatedAt:&stamp,UpdatedAt:&stamp}},
  HabitLogs:[]MigrationLog{{LocalID:10,HabitID:3,Date:"2026-11-04",CreatedAt:&stamp}},
  FactDomain:&migrationFactDomain{Version:1,Events:[]migrationBehaviorEvent{{ID:11,EventType:"habit_checked",EntityType:"habit",EntityID:3,OccurredAt:stamp,CreatedAt:stamp,Metadata:`{"date":"2026-11-04"}`}},
   Exceptions:[]migrationOccurrenceException{{HabitID:3,Key:"day:2026-11-05",Date:"2026-11-05",Cancelled:true,Revision:3}}},
 }
 body,err:=json.Marshal(s);if err!=nil{t.Fatal(err)}
 router:=migrationRouter(NewMigrationHandler(db),user.ID)
 call:=func(path string)map[string]interface{}{
  w:=httptest.NewRecorder();req:=httptest.NewRequest(http.MethodPost,path,bytes.NewReader(body));req.Header.Set("Content-Type","application/json");router.ServeHTTP(w,req)
  if w.Code!=http.StatusOK{t.Fatalf("%s %d %s",path,w.Code,w.Body.String())}
  var result map[string]interface{};if err:=json.Unmarshal(w.Body.Bytes(),&result);err!=nil{t.Fatal(err)};return result
 }
 call("/migration/preview");result:=call("/migration/execute");call("/migration/recover")
 ids:=result["id_map"].(map[string]interface{})
 mapped:=func(table,key string)uint{return uint(ids[table].(map[string]interface{})[key].(float64))}
 var e model.BehaviorEvent
 if err:=db.Where("user_id = ? AND id = ?",user.ID,mapped("behavior_events","11")).First(&e).Error;err!=nil{t.Fatal(err)}
 var meta struct{Log uint `json:"habit_log_id"`};if err:=json.Unmarshal([]byte(e.Metadata),&meta);err!=nil||meta.Log!=mapped("habit_logs","10")||!e.CreatedAt.Equal(stamp)||e.EntityID!=mapped("habits","3"){t.Fatal("event evidence lost")}
 var exception model.HabitOccurrenceCancellation
 if err:=db.First(&exception,mapped("habit_occurrence_cancellations","3:day:2026-11-05")).Error;err!=nil||!exception.Cancelled||exception.Revision!=3{t.Fatalf("exception: %+v %v",exception,err)}
}
