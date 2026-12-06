package handler

type siblingRank struct {
	ID        uint `json:"id"`
	SortOrder int  `json:"sort_order"`
}

type siblingReorder struct {
	Expected   []siblingRank `json:"expected"`
	OrderedIDs []uint        `json:"ordered_ids"`
}

// Compare complete membership and rank, including duplicate historical ranks.
func planSiblingReorder(current []siblingRank, request siblingReorder) ([]siblingRank, bool) {
	if len(current) < 2 || len(current) != len(request.Expected) || len(current) != len(request.OrderedIDs) {
		return nil, false
	}
	actual := make(map[uint]int, len(current))
	for _, row := range current {
		if _, exists := actual[row.ID]; exists || row.ID == 0 {
			return nil, false
		}
		actual[row.ID] = row.SortOrder
	}
	seen := make(map[uint]bool, len(current))
	for _, row := range request.Expected {
		rank, exists := actual[row.ID]
		if !exists || seen[row.ID] || rank != row.SortOrder {
			return nil, false
		}
		seen[row.ID] = true
	}
	result := make([]siblingRank, 0, len(current))
	seen = make(map[uint]bool, len(current))
	for rank, id := range request.OrderedIDs {
		if _, exists := actual[id]; !exists || seen[id] {
			return nil, false
		}
		seen[id] = true
		result = append(result, siblingRank{ID: id, SortOrder: rank})
	}
	return result, true
}
