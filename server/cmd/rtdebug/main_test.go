package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"waypoints/server/internal/geo"
	"waypoints/server/internal/wire"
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

func TestClientRecord(t *testing.T) {
	c := &client{u: &user{name: "a"}, gone: map[uint64][]time.Time{}, info: map[uint64]*wire.EntityInfo{}}
	before := time.Now()
	c.record(&wire.ServerFrame{Body: &wire.ServerFrame_Batch{Batch: &wire.Batch{
		Updates: []*wire.EntityUpdate{{Uid: 1, HeadingDeg: 10}, {Uid: 2, Info: &wire.EntityInfo{DisplayName: "B"}}, {Uid: 1, HeadingDeg: 20}},
		Gone:    []uint64{3},
	}}})
	c.record(&wire.ServerFrame{Body: &wire.ServerFrame_Convoy{Convoy: &wire.ConvoyState{}}})
	if n := len(c.updatesFor(1)); n != 2 {
		t.Fatalf("%d updates for 1", n)
	}
	if c.infoFor(2).GetDisplayName() != "B" || c.infoFor(1) != nil {
		t.Fatal("info")
	}
	if u, err := c.waitUpdate(1, time.Second, nil); err != nil || u.HeadingDeg != 20 {
		t.Fatalf("newest update: %v %v", u, err)
	}
	if u, err := c.waitUpdate(1, time.Second, func(u *wire.EntityUpdate) bool { return u.HeadingDeg == 10 }); err != nil || u.HeadingDeg != 10 {
		t.Fatalf("matching update: %v %v", u, err)
	}
	if _, err := c.waitUpdate(9, 20*time.Millisecond, nil); err == nil {
		t.Fatal("no update for 9")
	}
	if at, err := c.waitGone(3, before, time.Second); err != nil || at.Before(before) {
		t.Fatalf("gone: %v %v", at, err)
	}
	if _, err := c.waitGone(3, time.Now().Add(time.Second), 20*time.Millisecond); err == nil {
		t.Fatal("a gone before since counts")
	}
	if err := c.waitConvoy(time.Second); err != nil {
		t.Fatal(err)
	}
	if err := (&client{}).waitConvoy(20 * time.Millisecond); err == nil {
		t.Fatal("no convoy state")
	}
}

func TestSlowClosedCount(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprint(w, "# TYPE ws_slow_consumer_closed_total counter\nws_slow_consumer_closed_total 7\n")
	}))
	defer srv.Close()
	old := *metricsURL
	defer func() { *metricsURL = old }()
	for url, want := range map[string]float64{"": -1, srv.URL: 7, "http://127.0.0.1:1": -1} {
		*metricsURL = url
		if got := slowClosedCount(); got != want {
			t.Errorf("%q: %v, want %v", url, got, want)
		}
	}
}

func TestUserToken(t *testing.T) {
	*secret = "s"
	var claims jwt.RegisteredClaims
	if _, err := jwt.ParseWithClaims((&user{id: "u1"}).token(), &claims, func(*jwt.Token) (any, error) { return []byte("s"), nil }); err != nil ||
		claims.Subject != "u1" {
		t.Fatalf("%v %v", claims, err)
	}
}
