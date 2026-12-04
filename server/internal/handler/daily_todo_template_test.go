package handler

import (
	"encoding/json"
	"testing"

	"slowlight/internal/model"
)

func TestDailyTodoTemplatesReadSharedAndOwnOnly(t *testing.T) {
	db := beginTx(t, setupTestDB(t))
	user := createTestUser(t, db)
	other := createTestUser(t, db)
	name := uniqueName("mapping")
	for _, owner := range []uint{0,user.ID,other.ID} {
		raw, err := json.Marshal(dailyTodoTemplate{Name:name,Fields:map[string]string{"title":"事项"}})
		if err != nil { t.Fatal(err) }
		row := model.IntegrationMappingTemplate{OwnerID:owner,Provider:dailyTodoTemplateProvider,Entity:dailyTodoTemplateEntity,Name:name,ConfigJSON:string(raw)}
		if err := db.Create(&row).Error; err != nil { t.Fatal(err) }
	}
	h := NewDailyTodoHandler(db)
	items, err := h.templates(db,user.ID)
	if err != nil { t.Fatal(err) }
	shared,personal := 0,0
	for _, item := range items {
		if item.Name != name { continue }
		if item.Fields["title"] != "事项" { t.Fatal("database payload not used") }
		if item.Builtin { shared++ } else { personal++ }
	}
	if shared != 1 || personal != 1 { t.Fatalf("shared=%d personal=%d",shared,personal) }
}
