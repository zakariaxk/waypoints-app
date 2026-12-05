// Package geo holds the H3 helpers the gateway needs: the publisher's cell,
// the approximate (fuzzed) position, viewport covers, and home-zone tests.
//
// Coordinates are int32 in units of 1e-7 degrees, as on the wire.
package geo

import (
	"math"

	"github.com/uber/h3-go/v4"
)

// Resolutions used by the gateway (sections 2.5 and 7.3).
const (
	ResCell   = 7 // interest cells
	ResApprox = 8 // approximate positions snap to this cell's centre
	ResAgg    = 5 // aggregate counts for large viewports
)

// MaxCover is the most cells a viewport subscribes to at one resolution.
const MaxCover = 64

// E7 converts degrees to wire units.
func E7(deg float64) int32 { return int32(math.Round(deg * 1e7)) }

// Deg converts wire units to degrees.
func Deg(e7 int32) float64 { return float64(e7) / 1e7 }

// Valid reports whether a wire coordinate is on the globe.
func Valid(latE7, lngE7 int32) bool {
	return latE7 >= -900_000_000 && latE7 <= 900_000_000 && lngE7 >= -1_800_000_000 && lngE7 <= 1_800_000_000
}

// Cell returns the H3 cell containing the point at res, or 0.
func Cell(latE7, lngE7 int32, res int) uint64 {
	c, err := h3.LatLngToCell(h3.NewLatLng(Deg(latE7), Deg(lngE7)), res)
	if err != nil {
		return 0
	}
	return uint64(c)
}

// Parent returns the ancestor of cell at res, or 0.
func Parent(cell uint64, res int) uint64 {
	p, err := h3.Cell(cell).Parent(res)
	if err != nil {
		return 0
	}
	return uint64(p)
}

// Centre returns the centre of a cell in wire units, or 0, 0 for an invalid
// cell (h3 itself returns a point in Central Asia for cell 0).
func Centre(cell uint64) (latE7, lngE7 int32) {
	c := h3.Cell(cell)
	if !c.IsValid() {
		return 0, 0
	}
	ll, _ := c.LatLng() // errors only for an invalid cell
	return E7(ll.Lat), E7(ll.Lng)
}

// Approximate snaps a point to the centre of its resolution 8 cell.
func Approximate(latE7, lngE7 int32) (int32, int32) {
	return Centre(Cell(latE7, lngE7, ResApprox))
}

// Mean cell areas in km² (H3 published averages), used to reject huge
// viewports before asking H3 to enumerate them.
var meanAreaKm2 = map[int]float64{ResAgg: 252.9, ResCell: 5.16}

// Rect is a viewport in wire units.
type Rect struct{ MinLat, MinLng, MaxLat, MaxLng int32 }

func (r Rect) areaKm2() float64 {
	const kmPerDeg = 111.32
	lat0, lat1 := Deg(r.MinLat), Deg(r.MaxLat)
	midLat := (lat0 + lat1) / 2 * math.Pi / 180
	width := Deg(r.MaxLng) - Deg(r.MinLng)
	if width < 0 {
		width += 360 // antimeridian crossing
	}
	return (lat1 - lat0) * kmPerDeg * width * kmPerDeg * math.Cos(midLat)
}

// parts returns r as one or two non-wrapping rects: a viewport whose max
// longitude is less than its min crosses the antimeridian.
func (r Rect) parts() []Rect {
	if r.MinLng < r.MaxLng {
		return []Rect{r}
	}
	return []Rect{
		{MinLat: r.MinLat, MinLng: r.MinLng, MaxLat: r.MaxLat, MaxLng: 1_800_000_000},
		{MinLat: r.MinLat, MinLng: -1_800_000_000, MaxLat: r.MaxLat, MaxLng: r.MaxLng},
	}
}

// Holds reports whether the point lies inside r, honouring antimeridian wrap.
func (r Rect) Holds(lat, lng int32) bool {
	if lat < r.MinLat || lat > r.MaxLat {
		return false
	}
	if r.MinLng <= r.MaxLng {
		return lng >= r.MinLng && lng <= r.MaxLng
	}
	return lng >= r.MinLng || lng <= r.MaxLng
}

// Cover returns the cells at res covering r plus one ring, or nil and false if
// that would exceed MaxCover cells.
func Cover(r Rect, res int) ([]uint64, bool) {
	if r.MaxLat <= r.MinLat || r.MaxLng == r.MinLng || !Valid(r.MinLat, r.MinLng) || !Valid(r.MaxLat, r.MaxLng) {
		return nil, false
	}
	if area, ok := meanAreaKm2[res]; ok && r.areaKm2()/area > 4*MaxCover {
		return nil, false
	}
	set := map[uint64]struct{}{}
	add := func(c h3.Cell) bool {
		ring, err := c.GridDisk(1)
		if err != nil {
			return true
		}
		for _, n := range ring {
			set[uint64(n)] = struct{}{}
		}
		return len(set) <= MaxCover
	}
	for _, p := range r.parts() {
		poly := h3.GeoPolygon{GeoLoop: h3.GeoLoop{
			h3.NewLatLng(Deg(p.MinLat), Deg(p.MinLng)),
			h3.NewLatLng(Deg(p.MinLat), Deg(p.MaxLng)),
			h3.NewLatLng(Deg(p.MaxLat), Deg(p.MaxLng)),
			h3.NewLatLng(Deg(p.MaxLat), Deg(p.MinLng)),
		}}
		inner, err := h3.PolygonToCells(poly, res)
		if err != nil {
			return nil, false
		}
		// A viewport smaller than one cell has no cell centre inside it; seed it
		// with the cells under its corners and centre.
		seed := []uint64{
			Cell(p.MinLat, p.MinLng, res), Cell(p.MaxLat, p.MaxLng, res),
			Cell(p.MinLat, p.MaxLng, res), Cell(p.MaxLat, p.MinLng, res),
			Cell(p.MinLat/2+p.MaxLat/2, p.MinLng/2+p.MaxLng/2, res),
		}
		for _, c := range inner {
			if !add(c) {
				return nil, false
			}
		}
		for _, c := range seed {
			if c != 0 && !add(h3.Cell(c)) {
				return nil, false
			}
		}
	}
	out := make([]uint64, 0, len(set))
	for c := range set {
		out = append(out, c)
	}
	return out, true
}

// Zone is a home zone: a circle in wire units and metres.
type Zone struct {
	LatE7, LngE7 int32
	RadiusM      uint32
}

// InAnyZone reports whether the point lies inside any zone.
func InAnyZone(zones []Zone, latE7, lngE7 int32) bool {
	for _, z := range zones {
		if DistanceM(z.LatE7, z.LngE7, latE7, lngE7) <= float64(z.RadiusM) {
			return true
		}
	}
	return false
}

// DistanceM is the haversine distance in metres.
func DistanceM(lat1, lng1, lat2, lng2 int32) float64 {
	const r = 6_371_000.0
	φ1, φ2 := Deg(lat1)*math.Pi/180, Deg(lat2)*math.Pi/180
	dφ := φ2 - φ1
	dλ := (Deg(lng2) - Deg(lng1)) * math.Pi / 180
	h := math.Sin(dφ/2)*math.Sin(dφ/2) + math.Cos(φ1)*math.Cos(φ2)*math.Sin(dλ/2)*math.Sin(dλ/2)
	return 2 * r * math.Asin(math.Min(1, math.Sqrt(h)))
}
