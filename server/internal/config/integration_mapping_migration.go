package config

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"strings"

	"slowlight/internal/model"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

//go:embed integration_mapping_presets.json
var integrationMappingPresets []byte

// Seed once and migrate existing personal templates without overwriting edits.
// The JSON asset is initialization data only; the database is the runtime source.
func migrateIntegrationMappingTemplates(db *gorm.DB) error {
	return db.Transaction(func(tx *gorm.DB) error {
		insert := func(owner uint, raw []byte) error {
			var entries []json.RawMessage
			if err := json.Unmarshal(raw, &entries); err != nil {
				return fmt.Errorf("invalid mapping template collection")
			}
			for _, entry := range entries {
				var header struct { Name string }
				if err := json.Unmarshal(entry, &header); err != nil || strings.TrimSpace(header.Name) == "" {
					return fmt.Errorf("invalid mapping template name")
				}
				row := model.IntegrationMappingTemplate{
					OwnerID: owner, Provider: "feishu", Entity: "habit_occurrence",
					Name: header.Name, ConfigJSON: string(entry),
				}
				if err := tx.Clauses(clause.OnConflict{
					Columns: []clause.Column{{Name:"owner_id"}, {Name:"provider"}, {Name:"entity"}, {Name:"name"}},
					DoNothing:true,
				}).Create(&row).Error; err != nil { return err }
			}
			return nil
		}
		if err := insert(0, integrationMappingPresets); err != nil { return err }
		var old []model.UserConfig
		if err := tx.Where("key = ?", "daily_todo_templates").Find(&old).Error; err != nil { return err }
		for _, row := range old {
			if row.UserID == 0 { continue }
			if err := insert(row.UserID, []byte(row.Value)); err != nil { return err }
		}
		return nil
	})
}
