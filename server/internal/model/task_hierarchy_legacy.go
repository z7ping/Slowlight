package model

// LegacySubtaskView projects an already-mapped, live child into the original
// wire shape. Its ID is the legacy namespace, NOT the Task primary key.
// Unmapped new tasks need a stable legacy alias at cutover, not an ID cast.
// Authorization and parent membership are checked before projection.
func (task Task) LegacySubtaskView(userID, parentID uint) (Subtask, bool) {
	if userID == 0 || parentID == 0 || task.UserID != userID ||
		task.DeletedAt.Valid || task.ParentTaskID == nil ||
		*task.ParentTaskID != parentID || task.LegacySubtaskID == nil ||
		*task.LegacySubtaskID == 0 {
		return Subtask{}, false
	}
	return Subtask{
		ID: *task.LegacySubtaskID, TaskID: parentID, Title: task.Title,
		IsCompleted: task.IsCompleted, SortOrder: task.SortOrder,
		CreatedAt: task.CreatedAt, UpdatedAt: task.UpdatedAt,
	}, true
}
