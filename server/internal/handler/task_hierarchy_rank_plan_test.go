package handler

import (
	"reflect"
	"testing"
)

func TestPlanSiblingReorder(t *testing.T) {
	current := []siblingRank{{1, 8}, {2, 8}, {3, 9}}
	expected := []siblingRank{{3, 9}, {1, 8}, {2, 8}}
	for _, tc := range []struct {
		name string
		before []siblingRank
		order []uint
		ok bool
	}{
		{"valid historical ties", expected, []uint{3, 2, 1}, true},
		{"stale rank", []siblingRank{{1, 7}, {2, 8}, {3, 9}}, []uint{3, 2, 1}, false},
		{"missing member", expected[:2], []uint{3, 2}, false},
		{"foreign member", expected, []uint{3, 2, 4}, false},
		{"duplicate destination", expected, []uint{3, 2, 2}, false},
		{"duplicate expected", []siblingRank{{1, 8}, {1, 8}, {3, 9}}, []uint{3, 2, 1}, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			result, ok := planSiblingReorder(current, siblingReorder{Expected: tc.before, OrderedIDs: tc.order})
			if ok != tc.ok {
				t.Fatalf("ok=%v want %v", ok, tc.ok)
			}
			if ok && !reflect.DeepEqual(result, []siblingRank{{3, 0}, {2, 1}, {1, 2}}) {
				t.Fatalf("unexpected rank plan: %+v", result)
			}
		})
	}
}
