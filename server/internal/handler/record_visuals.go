package handler

import "strings"

// Mirror the existing ClassificationVisuals presets from the client.
// TestRecordInputContract checks both sides against the same fixture.
var recordTypeIcons = []string{"🏃", "💪", "🧘", "🧠", "📚", "✍️", "💡", "🎯", "💼", "🏠", "👨‍👩‍👧", "🎨", "🎵", "🌱", "🔧", "📊"}
var recordTypeColors = []string{"#52C41A", "#1890FF", "#FAAD14", "#FF6B6B", "#722ED1", "#13C2C2", "#EB2F96", "#FA8C16"}

func normalizeRecordTypeVisual(icon, color string) (string, bool) {
	if icon != "" {
		found := false
		for _, preset := range recordTypeIcons {
			if icon == preset {
				found = true
				break
			}
		}
		if !found {
			return "", false
		}
	}
	if color == "" {
		return "", true
	}
	for _, preset := range recordTypeColors {
		if strings.EqualFold(color, preset) {
			return preset, true
		}
	}
	return "", false
}
