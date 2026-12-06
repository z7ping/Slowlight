package handler

import (
	"encoding/json"
	"net/http"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"

	"slowlight/internal/model"
)

func (h *TaskHandler) reorderChildren(c *gin.Context, userID, parentID uint, raw json.RawMessage) {
	var request siblingReorder
	if err := json.Unmarshal(raw, &request); err != nil || len(request.Expected) < 2 ||
		len(request.Expected) > 10000 || len(request.Expected) != len(request.OrderedIDs) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "整组排序参数无效"})
		return
	}
	var result []siblingRank
	err := withTaskHierarchyTx(h.DB, userID, func(tx *gorm.DB) error {
		parent, err := loadHierarchyTask(tx, userID, parentID)
		if err != nil {
			return err
		}
		if parent.ParentTaskID != nil || hierarchyRepeatEnabled(parent.RepeatType) {
			return errTaskHierarchyConflict
		}
		var children []model.Task
		if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).
			Where("user_id = ? AND parent_task_id = ?", userID, parentID).
			Order("id ASC").Find(&children).Error; err != nil {
			return err
		}
		current := make([]siblingRank, 0, len(children))
		for _, child := range children {
			if child.ListID != parent.ListID || hierarchyRepeatEnabled(child.RepeatType) {
				return errTaskHierarchyConflict
			}
			current = append(current, siblingRank{ID: child.ID, SortOrder: child.SortOrder})
		}
		var ok bool
		result, ok = planSiblingReorder(current, request)
		if !ok {
			return errTaskHierarchyConflict
		}
		for _, rank := range result {
			res := tx.Model(&model.Task{}).Where("user_id = ? AND parent_task_id = ? AND id = ?", userID, parentID, rank.ID).
				Update("sort_order", rank.SortOrder)
			if res.Error != nil {
				return res.Error
			}
			if res.RowsAffected != 1 {
				return errTaskHierarchyConflict
			}
		}
		return nil
	})
	if err != nil {
		writeHierarchyError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"parent_task_id": parentID, "children_order": result})
}
