package main

import (
	"testing"

	"waypoints/server/internal/geo"
)

func TestFirstEnv(t *testing.T) {
	t.Setenv("RTDEBUG_A", "")
	t.Setenv("RTDEBUG_B", "b")
	t.Setenv("RTDEBUG_C", "c")
	if got := firstEnv("RTDEBUG_A", "RTDEBUG_B", "RTDEBUG_C"); got != "b" {
		t.Errorf("firstEnv = %q, want b", got)
	}
	if got := firstEnv("RTDEBUG_A", "RTDEBUG_UNSET"); got != "" {
		t.Errorf("firstEnv = %q, want empty", got)
	}
}

// Scenarios must not share a cell or an aggregate cell, or one scenario's
// publishers leak into another's subscribers.
func TestSpotsAreApart(t *testing.T) {
	seen := map[uint64]int{}
	for n := range 12 {
		lat, lng := spot(n)
		if !geo.Valid(lat, lng) {
			t.Fatalf("spot(%d) = %d,%d is off the globe", n, lat, lng)
		}
		for _, res := range []int{geo.ResCell, geo.ResAgg} {
			h := geo.Cell(lat, lng, res)
			if m, dup := seen[h]; dup {
				t.Fatalf("spot(%d) shares a resolution %d cell with spot(%d)", n, res, m)
			}
			seen[h] = n
		}
	}
}
