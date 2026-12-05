package geo

import (
	"math"
	"slices"
	"testing"

	"github.com/uber/h3-go/v4"
)

func TestE7Deg(t *testing.T) {
	for _, tc := range []struct {
		deg float64
		e7  int32
	}{
		{0, 0}, {1, 10_000_000}, {-1, -10_000_000}, {90, 900_000_000}, {-180, -1_800_000_000},
		{180, 1_800_000_000}, {37.3615593, 373_615_593}, {0.00000005, 1}, {-0.00000005, -1},
	} {
		if got := E7(tc.deg); got != tc.e7 {
			t.Errorf("E7(%v) = %d, want %d", tc.deg, got, tc.e7)
		}
		if got := Deg(tc.e7); math.Abs(got-tc.deg) > 1e-7 {
			t.Errorf("Deg(%d) = %v, want %v", tc.e7, got, tc.deg)
		}
	}
}

func TestValid(t *testing.T) {
	for _, tc := range []struct {
		lat, lng int32
		ok       bool
	}{
		{0, 0, true},
		{900_000_000, 1_800_000_000, true},
		{-900_000_000, -1_800_000_000, true},
		{900_000_001, 0, false},
		{-900_000_001, 0, false},
		{0, 1_800_000_001, false},
		{0, -1_800_000_001, false},
		{math.MaxInt32, math.MinInt32, false},
	} {
		if got := Valid(tc.lat, tc.lng); got != tc.ok {
			t.Errorf("Valid(%d, %d) = %v", tc.lat, tc.lng, got)
		}
	}
}

func TestCellKnownValues(t *testing.T) {
	// The example from the H3 documentation: latLngToCell(37.3615593, -122.0553238, 7).
	lat, lng := E7(37.3615593), E7(-122.0553238)
	if got := Cell(lat, lng, ResCell); got != 0x87283472bffffff {
		t.Fatalf("Cell res 7 = %x, want 87283472bffffff", got)
	}
	for _, res := range []int{ResAgg, ResCell, ResApprox} {
		c := Cell(lat, lng, res)
		if !h3.Cell(c).IsValid() || h3.Cell(c).Resolution() != res {
			t.Errorf("res %d: cell %x invalid or wrong resolution", res, c)
		}
	}
	if Parent(Cell(lat, lng, ResApprox), ResCell) != Cell(lat, lng, ResCell) {
		t.Error("res 8 cell's res 7 parent is not the res 7 cell")
	}
	if Parent(Cell(lat, lng, ResCell), ResAgg) != Cell(lat, lng, ResAgg) {
		t.Error("res 7 cell's res 5 parent is not the res 5 cell")
	}
}

func TestErrorsReturnZero(t *testing.T) {
	if c := Cell(0, 0, 16); c != 0 {
		t.Errorf("Cell at res 16 = %x, want 0", c)
	}
	if c := Cell(0, 0, -1); c != 0 {
		t.Errorf("Cell at res -1 = %x, want 0", c)
	}
	if p := Parent(0, ResCell); p != 0 {
		t.Errorf("Parent(0) = %x, want 0", p)
	}
	c := Cell(0, 0, ResCell)
	if p := Parent(c, ResApprox); p != 0 { // a finer "parent" is an error
		t.Errorf("Parent to finer res = %x, want 0", p)
	}
	if lat, lng := Centre(0); lat != 0 || lng != 0 {
		t.Errorf("Centre(0) = %d,%d, want 0,0", lat, lng)
	}
}

func TestCentreIsInsideCell(t *testing.T) {
	c := Cell(E7(51.5074), E7(-0.1278), ResApprox)
	lat, lng := Centre(c)
	if Cell(lat, lng, ResApprox) != c {
		t.Fatal("centre of a cell does not map back to the cell")
	}
}

// Approximate (PRD 2.1 rule 1, PLAN 2.5): the res 8 centre, never the input.
func TestApproximate(t *testing.T) {
	pts := [][2]float64{
		{51.5074, -0.1278}, {37.3615593, -122.0553238}, {-33.8688, 151.2093},
		{0, 0}, {64.1466, -21.9426}, {-54.8019, -68.3030}, {35.6762, 139.6503},
	}
	for _, p := range pts {
		lat, lng := E7(p[0]), E7(p[1])
		alat, alng := Approximate(lat, lng)
		c := Cell(lat, lng, ResApprox)
		clat, clng := Centre(c)
		if alat != clat || alng != clng {
			t.Errorf("%v: Approximate = %d,%d, want cell centre %d,%d", p, alat, alng, clat, clng)
		}
		// Res 8 cells are about 0.74 km² (edge ~0.53 km): the snapped point is
		// within one edge length of the truth, and is a fixed point.
		if d := DistanceM(lat, lng, alat, alng); d > 600 {
			t.Errorf("%v: approximate point %0.f m away", p, d)
		}
		if blat, blng := Approximate(alat, alng); blat != alat || blng != alng {
			t.Errorf("%v: Approximate is not idempotent", p)
		}
		// Every point in the cell yields the same answer, so motion inside the
		// cell leaks nothing.
		boundary, err := h3.Cell(c).Boundary()
		if err != nil {
			t.Fatal(err)
		}
		for _, v := range boundary {
			// step 10% of the way from the boundary vertex toward the centre
			vlat := E7(v.Lat + (Deg(clat)-v.Lat)*0.1)
			vlng := E7(v.Lng + (Deg(clng)-v.Lng)*0.1)
			if Cell(vlat, vlng, ResApprox) != c {
				continue
			}
			if xlat, xlng := Approximate(vlat, vlng); xlat != alat || xlng != alng {
				t.Errorf("%v: point near the cell edge snaps elsewhere", p)
			}
		}
	}
	if lat, lng := Approximate(E7(51.5), E7(-0.12)); lat == E7(51.5) && lng == E7(-0.12) {
		t.Error("Approximate returned the precise point")
	}
}

func TestDistanceM(t *testing.T) {
	for _, tc := range []struct {
		name                   string
		lat1, lng1, lat2, lng2 float64
		want, tol              float64
	}{
		{"same point", 51.5, -0.12, 51.5, -0.12, 0, 0},
		{"one degree of latitude", 0, 0, 1, 0, 111_195, 1},
		{"one degree of longitude at equator", 0, 10, 0, 11, 111_195, 1},
		{"one degree of longitude at 60N", 60, 0, 60, 1, 55_597, 2},
		{"London to Paris", 51.5074, -0.1278, 48.8566, 2.3522, 343_556, 500},
		{"across the antimeridian", 0, 179.5, 0, -179.5, 111_195, 1},
		{"antipodes", 0, 0, 0, 180, math.Pi * 6_371_000, 1},
		{"pole to pole", 90, 0, -90, 0, math.Pi * 6_371_000, 1},
	} {
		got := DistanceM(E7(tc.lat1), E7(tc.lng1), E7(tc.lat2), E7(tc.lng2))
		if math.Abs(got-tc.want) > tc.tol {
			t.Errorf("%s: %0.f m, want %0.f ± %0.f", tc.name, got, tc.want, tc.tol)
		}
		if back := DistanceM(E7(tc.lat2), E7(tc.lng2), E7(tc.lat1), E7(tc.lng1)); math.Abs(back-got) > 1e-6 {
			t.Errorf("%s: not symmetric", tc.name)
		}
	}
}

func TestInAnyZone(t *testing.T) {
	home := Zone{LatE7: E7(51.5), LngE7: E7(-0.12), RadiusM: 300}
	// 0.0027° of latitude is about 300.2 m; 0.0026° is about 289 m.
	in := [2]int32{E7(51.5026), E7(-0.12)}
	out := [2]int32{E7(51.5028), E7(-0.12)}
	for _, tc := range []struct {
		name  string
		zones []Zone
		pt    [2]int32
		want  bool
	}{
		{"no zones", nil, in, false},
		{"centre", []Zone{home}, [2]int32{home.LatE7, home.LngE7}, true},
		{"inside radius", []Zone{home}, in, true},
		{"just outside radius", []Zone{home}, out, false},
		{"second zone matches", []Zone{{LatE7: 0, LngE7: 0, RadiusM: 300}, home}, in, true},
		{"zero radius holds only the centre", []Zone{{LatE7: home.LatE7, LngE7: home.LngE7}}, in, false},
	} {
		if got := InAnyZone(tc.zones, tc.pt[0], tc.pt[1]); got != tc.want {
			t.Errorf("%s: %v, want %v", tc.name, got, tc.want)
		}
	}
}

func TestRectHolds(t *testing.T) {
	r := Rect{MinLat: E7(51), MinLng: E7(-1), MaxLat: E7(52), MaxLng: E7(1)}
	wrap := Rect{MinLat: E7(-10), MinLng: E7(170), MaxLat: E7(10), MaxLng: E7(-170)}
	for _, tc := range []struct {
		name     string
		r        Rect
		lat, lng float64
		want     bool
	}{
		{"inside", r, 51.5, 0, true},
		{"on min corner", r, 51, -1, true},
		{"on max corner", r, 52, 1, true},
		{"north", r, 52.0001, 0, false},
		{"south", r, 50.9999, 0, false},
		{"east", r, 51.5, 1.0001, false},
		{"west", r, 51.5, -1.0001, false},
		{"wrap east side", wrap, 0, 175, true},
		{"wrap west side", wrap, 0, -175, true},
		{"wrap on 180", wrap, 0, 180, true},
		{"wrap gap", wrap, 0, 0, false},
		{"wrap north", wrap, 11, 175, false},
	} {
		if got := tc.r.Holds(E7(tc.lat), E7(tc.lng)); got != tc.want {
			t.Errorf("%s: %v, want %v", tc.name, got, tc.want)
		}
	}
}

func TestRectArea(t *testing.T) {
	// 1° × 1° at the equator is about 111.32² km².
	r := Rect{MinLat: 0, MinLng: 0, MaxLat: E7(1), MaxLng: E7(1)}
	if a := r.areaKm2(); math.Abs(a-111.32*111.32*math.Cos(0.5*math.Pi/180)) > 1 {
		t.Errorf("area = %f", a)
	}
	wrap := Rect{MinLat: 0, MinLng: E7(179.5), MaxLat: E7(1), MaxLng: E7(-179.5)}
	if a := wrap.areaKm2(); math.Abs(a-r.areaKm2()) > 1 {
		t.Errorf("antimeridian rect area = %f, want %f", a, r.areaKm2())
	}
}

func TestCoverSmallViewport(t *testing.T) {
	lat, lng := E7(51.5074), E7(-0.1278)
	// A viewport far smaller than one res 7 cell still covers its cell plus a ring.
	r := Rect{MinLat: lat - 100, MinLng: lng - 100, MaxLat: lat + 100, MaxLng: lng + 100}
	cells, ok := Cover(r, ResCell)
	if !ok {
		t.Fatal("tiny viewport not covered")
	}
	if len(cells) < 7 || len(cells) > MaxCover {
		t.Fatalf("len = %d, want 7..%d", len(cells), MaxCover)
	}
	home := Cell(lat, lng, ResCell)
	if !slices.Contains(cells, home) {
		t.Fatal("cover misses the cell under the viewport")
	}
	ring, _ := h3.Cell(home).GridDisk(1)
	for _, c := range ring {
		if !slices.Contains(cells, uint64(c)) {
			t.Errorf("cover misses ring neighbour %x", uint64(c))
		}
	}
	seen := map[uint64]bool{}
	for _, c := range cells {
		if seen[c] {
			t.Errorf("duplicate %x", c)
		}
		seen[c] = true
		if h3.Cell(c).Resolution() != ResCell {
			t.Errorf("cell %x at res %d", c, h3.Cell(c).Resolution())
		}
	}
}

func TestCoverCityViewport(t *testing.T) {
	// A ~5 km city view: every point inside lies in a covered cell.
	r := Rect{MinLat: E7(51.49), MinLng: E7(-0.16), MaxLat: E7(51.53), MaxLng: E7(-0.10)}
	cells, ok := Cover(r, ResCell)
	if !ok {
		t.Fatal("city viewport not covered at res 7")
	}
	for lat := r.MinLat; lat <= r.MaxLat; lat += (r.MaxLat - r.MinLat) / 8 {
		for lng := r.MinLng; lng <= r.MaxLng; lng += (r.MaxLng - r.MinLng) / 8 {
			if !slices.Contains(cells, Cell(lat, lng, ResCell)) {
				t.Errorf("point %d,%d not covered", lat, lng)
			}
		}
	}
}

func TestCoverAntimeridian(t *testing.T) {
	r := Rect{MinLat: E7(-0.02), MinLng: E7(179.98), MaxLat: E7(0.02), MaxLng: E7(-179.98)}
	cells, ok := Cover(r, ResCell)
	if !ok {
		t.Fatal("antimeridian viewport not covered")
	}
	for _, lng := range []float64{179.99, -179.99} {
		if !slices.Contains(cells, Cell(0, E7(lng), ResCell)) {
			t.Errorf("lng %v not covered", lng)
		}
	}
}

func TestCoverRejects(t *testing.T) {
	for _, tc := range []struct {
		name string
		r    Rect
		res  int
	}{
		{"inverted latitude", Rect{MinLat: E7(52), MinLng: 0, MaxLat: E7(51), MaxLng: E7(1)}, ResCell},
		{"zero height", Rect{MinLat: E7(51), MinLng: 0, MaxLat: E7(51), MaxLng: E7(1)}, ResCell},
		{"zero width", Rect{MinLat: E7(51), MinLng: E7(1), MaxLat: E7(52), MaxLng: E7(1)}, ResCell},
		{"min off globe", Rect{MinLat: -900_000_001, MinLng: 0, MaxLat: E7(1), MaxLng: E7(1)}, ResCell},
		{"max off globe", Rect{MinLat: 0, MinLng: 0, MaxLat: E7(1), MaxLng: 1_800_000_001}, ResCell},
		{"country at res 7", Rect{MinLat: E7(50), MinLng: E7(-5), MaxLat: E7(55), MaxLng: E7(2)}, ResCell},
		{"continent at res 5", Rect{MinLat: E7(35), MinLng: E7(-10), MaxLat: E7(60), MaxLng: E7(30)}, ResAgg},
		// Under the area pre-check (4 × MaxCover mean cells) but over MaxCover.
		{"over MaxCover after enumeration", Rect{MinLat: E7(51.4), MinLng: E7(-0.3), MaxLat: E7(51.6), MaxLng: E7(0.05)}, ResCell},
		{"invalid resolution", Rect{MinLat: E7(51.4), MinLng: E7(-0.3), MaxLat: E7(51.6), MaxLng: E7(0.05)}, 16},
	} {
		if cells, ok := Cover(tc.r, tc.res); ok || cells != nil {
			t.Errorf("%s: got %d cells, ok=%v; want rejection", tc.name, len(cells), ok)
		}
	}
}

func TestCoverAggregate(t *testing.T) {
	// A regional view too large for res 7 is served at res 5.
	r := Rect{MinLat: E7(51.25), MinLng: E7(-0.5), MaxLat: E7(51.75), MaxLng: E7(0.5)}
	if _, ok := Cover(r, ResCell); ok {
		t.Fatal("regional view should exceed MaxCover at res 7")
	}
	cells, ok := Cover(r, ResAgg)
	if !ok || len(cells) == 0 || len(cells) > MaxCover {
		t.Fatalf("regional view at res 5: %d cells, ok=%v", len(cells), ok)
	}
	for _, c := range cells {
		if h3.Cell(c).Resolution() != ResAgg {
			t.Fatalf("cell %x at res %d", c, h3.Cell(c).Resolution())
		}
	}
}
