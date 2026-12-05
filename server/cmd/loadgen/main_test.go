package main

import (
	"fmt"
	"maps"
	"net/http"
	"net/http/httptest"
	"slices"
	"sync/atomic"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"google.golang.org/protobuf/proto"

	"waypoints/server/internal/wire"
)

func TestParseClock(t *testing.T) {
	for in, want := range map[string]float64{
		"0:01.50":    1.5,
		"12:34.25":   754.25,
		"1:02:03.00": 3723,
		"7.5":        7.5,
		"":           0,
	} {
		if got := parseClock(in); got != want {
			t.Errorf("parseClock(%q) = %v, want %v", in, got, want)
		}
	}
}

func TestParseFootprint(t *testing.T) {
	for _, tc := range []struct {
		out  string
		want float64
		ok   bool
	}{
		{"gateway [123]: 64-bit\n    phys_footprint: 512 KB\n    phys_footprint_peak: 2 GB\n", 0.5, true},
		{"  phys_footprint: 42 MB", 42, true},
		{"  phys_footprint: 1.5 GB", 1536, true},
		{"  phys_footprint: 1048576 B", 1, true},
		{"  phys_footprint_peak: 9 MB\n  phys_footprint: 3 MB", 3, true}, // the peak line is not the footprint
		{"  phys_footprint: lots MB\n  phys_footprint: 4 MB", 4, true},
		{"  phys_footprint: 7", 0, false},
		{"footprint: no such process", 0, false},
		{"", 0, false},
	} {
		got, ok := parseFootprint(tc.out)
		if got != tc.want || ok != tc.ok {
			t.Errorf("parseFootprint(%q) = %v, %v; want %v, %v", tc.out, got, ok, tc.want, tc.ok)
		}
	}
}

func TestPct(t *testing.T) {
	s := []float32{1, 2, 3, 4, 5, 6, 7, 8, 9, 10}
	for p, want := range map[float64]float64{0: 1, 0.5: 6, 0.95: 10, 0.99: 10, 1: 10} {
		if got := pct(s, p); got != want {
			t.Errorf("pct(%v) = %v, want %v", p, got, want)
		}
	}
	if pct(nil, 0.5) != 0 {
		t.Error("pct of no samples")
	}
	if got := pct([]float32{1.26}, 0.5); got != 1.3 {
		t.Errorf("pct rounds to one decimal: %v", got)
	}
}

func TestRound(t *testing.T) {
	for _, tc := range []struct {
		f    float64
		d    int
		want float64
	}{{1.25, 1, 1.3}, {1.24, 1, 1.2}, {-1.25, 1, -1.3}, {1234.5678, 2, 1234.57}, {2.5, 0, 3}} {
		if got := round(tc.f, tc.d); got != tc.want {
			t.Errorf("round(%v, %d) = %v, want %v", tc.f, tc.d, got, tc.want)
		}
	}
}

func TestSplit(t *testing.T) {
	for in, want := range map[string][]string{
		"":                       nil,
		" , ,":                   nil,
		"http://a:1":             {"http://a:1"},
		" http://a:1 ,http://b ": {"http://a:1", "http://b"},
	} {
		if got := split(in); !slices.Equal(got, want) {
			t.Errorf("split(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestWSURL(t *testing.T) {
	for in, want := range map[string]string{
		"http://127.0.0.1:8080":  "ws://127.0.0.1:8080/v1/rt",
		"https://gw.example.com": "wss://gw.example.com/v1/rt",
	} {
		if got := wsURL(in); got != want {
			t.Errorf("wsURL(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestScrape(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprint(w, "# HELP ws_connections open sockets\nws_connections 3\nhub_deliveries_total{lane=\"live\"} 5\n"+
			"hub_deliveries_total{lane=\"reliable\"} 2\nother_metric 9\nmalformed\nws_bytes_out_total NaNx\n")
	}))
	defer srv.Close()
	got := scrape([]string{srv.URL, srv.URL, "http://127.0.0.1:1"}) // two nodes add; a dead one is skipped
	want := map[string]float64{"ws_connections": 6, "hub_deliveries_total": 14}
	if !maps.Equal(got, want) {
		t.Fatalf("scrape = %v, want %v", got, want)
	}
	if scrape(nil) != nil {
		t.Error("no urls")
	}
}

func TestOnFrame(t *testing.T) {
	from, to := time.Now().Add(-time.Minute), time.Now().Add(time.Minute)
	var pf, pt atomic.Pointer[time.Time]
	pf.Store(&from)
	pt.Store(&to)
	c := &client{stats: &counters{}, from: &pf, to: &pt, nodeOf: map[uint64]int{1: 0, 2: 1}}
	origin := uint64(time.Now().Add(-300 * time.Millisecond).UnixMilli())
	frame := func(us ...*wire.EntityUpdate) []byte {
		b, _ := proto.Marshal(&wire.ServerFrame{Body: &wire.ServerFrame_Batch{Batch: &wire.Batch{Updates: us}}})
		return b
	}
	seen := map[uint64]struct{}{}
	c.onFrame([]byte("junk"), seen)
	c.onFrame(frame(&wire.EntityUpdate{Uid: 1, OriginMs: origin}, &wire.EntityUpdate{Uid: 2, OriginMs: origin}), seen)
	if len(c.firstLat) != 2 || len(c.lat) != 0 {
		t.Fatalf("first sightings: first %v lat %v", c.firstLat, c.lat)
	}
	c.onFrame(frame(&wire.EntityUpdate{Uid: 1, OriginMs: origin, AgeDs: 1, Info: &wire.EntityInfo{}},
		&wire.EntityUpdate{Uid: 2, OriginMs: origin}, &wire.EntityUpdate{Uid: 3}), seen)
	if len(c.lat) != 2 || len(c.latCross) != 1 || c.withInfo != 1 || len(c.tailAt) != 2 || len(c.inbound) != 2 {
		t.Fatalf("lat %v cross %v info %d tail %v", c.lat, c.latCross, c.withInfo, c.tailAt)
	}
	if c.lat[0] < 300 || c.inbound[0] > c.lat[0]-99 {
		t.Fatalf("latency %v inbound %v", c.lat[0], c.inbound[0])
	}
	if c.frames != 2 || c.stats.deliveries.Load() != 5 {
		t.Fatalf("frames %d deliveries %d", c.frames, c.stats.deliveries.Load())
	}
	// Outside the window nothing is counted.
	to = time.Now().Add(-time.Second)
	c.onFrame(frame(&wire.EntityUpdate{Uid: 1, OriginMs: origin}), seen)
	if c.frames != 2 || len(c.lat) != 2 {
		t.Fatal("counted outside the window")
	}
}

func TestToken(t *testing.T) {
	*secret = "s"
	c := &client{id: "driver-1"}
	var claims jwt.RegisteredClaims
	if _, err := jwt.ParseWithClaims(c.token(), &claims, func(*jwt.Token) (any, error) { return []byte("s"), nil }); err != nil ||
		claims.Subject != "driver-1" {
		t.Fatalf("%v %v", claims, err)
	}
}
