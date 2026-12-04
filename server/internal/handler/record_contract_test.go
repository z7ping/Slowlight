package handler

import (
	"encoding/json"
	"os"
	"reflect"
	"strings"
	"testing"
)

func TestRecordInputContract(t *testing.T) {
	raw, err := os.ReadFile("../../../client/test/fixtures/record_contract.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixture struct {
		Icons []string
		Colors []string
		TrimCases []struct{ Raw, Want string } `json:"trim_cases"`
		URLCases []struct{ Raw string; Valid bool } `json:"url_cases"`
		DateCases []struct{ Raw string; Valid bool } `json:"date_cases"`
		VisualCases []struct{ Icon, Color, Want string; Valid bool } `json:"visual_cases"`
	}
	if err := json.Unmarshal(raw,&fixture); err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(fixture.Icons,recordTypeIcons) || !reflect.DeepEqual(fixture.Colors,recordTypeColors) {
		t.Fatal("record visual presets diverged")
	}
	for _, c := range fixture.TrimCases {
		if got:=strings.TrimSpace(c.Raw);got!=c.Want { t.Errorf("trim %q = %q, want %q",c.Raw,got,c.Want) }
	}
	for _, c := range fixture.URLCases {
		if got:=recordURL(c.Raw);got!=c.Valid { t.Errorf("URL %q = %v, want %v",c.Raw,got,c.Valid) }
	}
	for _, c := range fixture.DateCases {
		if got:=recordDate(c.Raw);got!=c.Valid { t.Errorf("date %q = %v, want %v",c.Raw,got,c.Valid) }
	}
	for _, c := range fixture.VisualCases {
		if got,ok:=normalizeRecordTypeVisual(c.Icon,c.Color);ok!=c.Valid || got!=c.Want { t.Errorf("visual %q %q = %q %v",c.Icon,c.Color,got,ok) }
	}
	for _, icon := range fixture.Icons {
		if _,ok:=normalizeRecordTypeVisual(icon,"");!ok { t.Fatalf("preset rejected: %q",icon) }
	}
	for _, color := range fixture.Colors {
		if got,ok:=normalizeRecordTypeVisual("",strings.ToLower(color));!ok || got!=color { t.Fatalf("preset rejected: %q",color) }
	}
}
