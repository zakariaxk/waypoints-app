package help

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/golang-jwt/jwt/v5"
	"google.golang.org/protobuf/proto"

	"waypoints/server/internal/app"
	"waypoints/server/internal/auth"
	"waypoints/server/internal/bus"
	"waypoints/server/internal/hub"
	"waypoints/server/internal/privacy"
	"waypoints/server/internal/push"
	"waypoints/server/internal/store"
	"waypoints/server/internal/wire"
	"waypoints/server/internal/ws"
)

// These tests run the gateway on its in-memory store. Every query against
// public.help_requests needs Postgres with PostGIS, so the handlers are covered
// here up to the database (validation, limits, the 503 without a pool) and the
// delivery path is covered end to end; the SQL is exercised by make check-db.

const testSecret = "help-test-secret"

type node struct {
	s     *Service
	ws    *ws.Server
	bus   bus.Bus
	store *store.Store
	url   string
}

func newNode(t *testing.T) *node { return startNode(t, "") }

// startNode runs a gateway with the help endpoints, on Postgres when dbURL is set.
func startNode(t *testing.T, dbURL string) *node {
	t.Helper()
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", testSecret)
	a := app.New(app.Config{Env: "dev", Node: "a", Addr: "127.0.0.1:0", MetricsAddr: "127.0.0.1:0",
		ShutdownTimeout: 2 * time.Second, LogLevel: slog.LevelError + 4, DatabaseURL: dbURL})
	store.Register(a)
	bus.Register(a)
	auth.Register(a)
	privacy.Register(a)
	hub.Register(a)
	push.Register(a)
	ws.Register(a)
	Register(a)
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- a.Run(ctx) }()
	srv := httptest.NewServer(a.Mux)
	t.Cleanup(func() {
		srv.Close()
		cancel()
		<-done
	})
	return &node{s: app.MustLookup[*Service](a), ws: app.MustLookup[*ws.Server](a), bus: bus.From(a),
		store: app.MustLookup[*store.Store](a), url: srv.URL}
}

var userSeq atomic.Int64

func newUser() string { return fmt.Sprintf("user-%d-%d", time.Now().UnixNano(), userSeq.Add(1)) }

func token(user string) string {
	s, _ := jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.RegisteredClaims{Subject: user,
		ExpiresAt: jwt.NewNumericDate(time.Now().Add(time.Hour))}).SignedString([]byte(testSecret))
	return s
}

func (n *node) do(t *testing.T, method, path, user string, body any) (int, string) {
	t.Helper()
	var rd io.Reader
	switch b := body.(type) {
	case nil:
	case string:
		rd = strings.NewReader(b)
	default:
		raw, _ := json.Marshal(b)
		rd = bytes.NewReader(raw)
	}
	req, _ := http.NewRequest(method, n.url+path, rd)
	if user != "" {
		req.Header.Set("Authorization", "Bearer "+token(user))
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	out, _ := io.ReadAll(res.Body)
	return res.StatusCode, string(out)
}

func (n *node) uid(t *testing.T, user string) uint64 {
	p, err := n.store.Profile(context.Background(), user)
	if err != nil {
		t.Fatal(err)
	}
	return p.UID
}

func (n *node) seed(t *testing.T, path string, body any) {
	t.Helper()
	if code, raw := n.do(t, http.MethodPost, path, "", body); code/100 != 2 {
		t.Fatalf("%s: %d %s", path, code, raw)
	}
}

func TestParseBBox(t *testing.T) {
	q := func(minLat, minLng, maxLat, maxLng string) url.Values {
		return url.Values{"min_lat": {minLat}, "min_lng": {minLng}, "max_lat": {maxLat}, "max_lng": {maxLng}}
	}
	for _, tc := range []struct {
		name string
		q    url.Values
		want bool
	}{
		{"ok", q("40", "-75", "41", "-74"), true},
		{"20 degrees a side", q("-10", "-10", "10", "10"), true},
		{"a point", q("40", "-74", "40", "-74"), true},
		{"globe corners", q("70", "160", "90", "180"), true},
		{"missing", url.Values{"min_lat": {"1"}}, false},
		{"not a number", q("x", "0", "1", "1"), false},
		{"NaN", q("NaN", "0", "1", "1"), false},
		{"infinities", q("-Inf", "-Inf", "-Inf", "-Inf"), false},
		{"latitude off the globe", q("89", "0", "91", "1"), false},
		{"longitude off the globe", q("0", "179", "1", "181"), false},
		{"lat reversed", q("41", "-75", "40", "-74"), false},
		{"lng reversed", q("40", "-74", "41", "-75"), false},
		{"too tall", q("0", "0", "20.1", "1"), false},
		{"too wide", q("0", "0", "1", "20.1"), false},
	} {
		minLat, minLng, maxLat, maxLng, ok := parseBBox(tc.q)
		if ok != tc.want {
			t.Errorf("%s: ok=%v, want %v", tc.name, ok, tc.want)
		}
		if ok && (minLat != mustF(tc.q, "min_lat") || minLng != mustF(tc.q, "min_lng") ||
			maxLat != mustF(tc.q, "max_lat") || maxLng != mustF(tc.q, "max_lng")) {
			t.Errorf("%s: got %v,%v,%v,%v", tc.name, minLat, minLng, maxLat, maxLng)
		}
	}
}

func mustF(q url.Values, k string) float64 {
	var f float64
	fmt.Sscan(q.Get(k), &f)
	return f
}

func TestHandlersWithoutDatabase(t *testing.T) {
	n := newNode(t)
	u := newUser()
	good := map[string]any{"kind": "flat_tire", "lat": 40.5, "lng": -74.25}
	bbox := "?min_lat=40&min_lng=-75&max_lat=41&max_lng=-74"
	for _, tc := range []struct {
		name, method, path, user string
		body                     any
		want                     int
		wantBody                 string
	}{
		{"no token", http.MethodGet, "/v1/help" + bbox, "", nil, http.StatusUnauthorized, "unauthorized"},
		{"list bad bbox", http.MethodGet, "/v1/help?min_lat=1", u, nil, http.StatusBadRequest, "bbox"},
		{"list", http.MethodGet, "/v1/help" + bbox, u, nil, http.StatusServiceUnavailable, "database"},
		{"get", http.MethodGet, "/v1/help/x", u, nil, http.StatusServiceUnavailable, "database"},
		{"respond", http.MethodPost, "/v1/help/x/respond", u, nil, http.StatusServiceUnavailable, "database"},
		{"end", http.MethodDelete, "/v1/help/x", u, nil, http.StatusServiceUnavailable, "database"},
		{"extend", http.MethodPut, "/v1/help/x/extend", u, nil, http.StatusServiceUnavailable, "database"},
		{"create bad json", http.MethodPost, "/v1/help", u, "{", http.StatusBadRequest, "bad body"},
		{"create unknown field", http.MethodPost, "/v1/help", u, map[string]any{"kind": "stuck", "lat": 1, "lng": 1, "requester_id": "x"}, http.StatusBadRequest, "bad body"},
		{"create unknown kind", http.MethodPost, "/v1/help", u, map[string]any{"kind": "tow", "lat": 1, "lng": 1}, http.StatusBadRequest, "kind"},
		{"create no kind", http.MethodPost, "/v1/help", u, map[string]any{"lat": 1, "lng": 1}, http.StatusBadRequest, "kind"},
		{"create bad lat", http.MethodPost, "/v1/help", u, map[string]any{"kind": "stuck", "lat": 91, "lng": 1}, http.StatusBadRequest, "location"},
		{"create bad lng", http.MethodPost, "/v1/help", u, map[string]any{"kind": "stuck", "lat": 1, "lng": -181}, http.StatusBadRequest, "location"},
		{"create note 121 runes", http.MethodPost, "/v1/help", u, map[string]any{"kind": "stuck", "lat": 1, "lng": 1, "note": strings.Repeat("é", 121)}, http.StatusBadRequest, "note"},
		// A note of 120 runes once trimmed, and a blank note, pass validation.
		{"create note 120 runes", http.MethodPost, "/v1/help", u, map[string]any{"kind": "stuck", "lat": 1, "lng": 1, "note": "  " + strings.Repeat("é", 120) + "  "}, http.StatusServiceUnavailable, "database"},
		{"create blank note", http.MethodPost, "/v1/help", u, map[string]any{"kind": "other", "lat": 1, "lng": 1, "note": "   "}, http.StatusServiceUnavailable, "database"},
		{"create", http.MethodPost, "/v1/help", u, good, http.StatusServiceUnavailable, "database"},
	} {
		code, body := n.do(t, tc.method, tc.path, tc.user, tc.body)
		if code != tc.want || !strings.Contains(body, tc.wantBody) {
			t.Errorf("%s: %d %s, want %d %q", tc.name, code, body, tc.want, tc.wantBody)
		}
	}
}

func TestCreateRateLimit(t *testing.T) {
	n := newNode(t)
	u := newUser()
	body := map[string]any{"kind": "jump_start", "lat": 1, "lng": 1}
	for i := range 6 {
		if code, _ := n.do(t, http.MethodPost, "/v1/help", u, body); code != http.StatusServiceUnavailable {
			t.Fatalf("create %d: %d", i, code)
		}
	}
	if code, _ := n.do(t, http.MethodPost, "/v1/help", u, body); code != http.StatusTooManyRequests {
		t.Fatalf("7th create: %d, want 429", code)
	}
	// Invalid bodies are rejected before the limiter and do not spend it.
	if code, _ := n.do(t, http.MethodPost, "/v1/help", newUser(), map[string]any{"kind": "x", "lat": 1, "lng": 1}); code != http.StatusBadRequest {
		t.Fatalf("invalid body: %d", code)
	}
}

func TestKindsMatchSchema(t *testing.T) {
	// public.help_kind in supabase/migrations; a kind missing here is refused with 400.
	want := []string{"flat_tire", "jump_start", "other", "out_of_fuel", "stuck"}
	var got []string
	for k, label := range kinds {
		if label == "" {
			t.Errorf("kind %s has no label", k)
		}
		got = append(got, k)
	}
	slices.Sort(got)
	if !slices.Equal(got, want) {
		t.Fatalf("kinds %v, want %v", got, want)
	}
}

// capture records the bus messages publish sends.
type capture struct {
	mu       sync.Mutex
	delivers []envelope
	nearby   []*wire.MapEvent
}

func (n *node) capture(t *testing.T) *capture {
	c := &capture{}
	un1, _ := n.bus.Subscribe(deliverSubject, func(m bus.Msg) {
		var e envelope
		if json.Unmarshal(m.Data, &e) == nil {
			c.mu.Lock()
			c.delivers = append(c.delivers, e)
			c.mu.Unlock()
		}
	})
	un2, _ := n.bus.Subscribe(ws.MapEventSubject, func(m bus.Msg) {
		var f wire.ServerFrame
		if proto.Unmarshal(m.Data, &f) == nil {
			c.mu.Lock()
			c.nearby = append(c.nearby, f.GetMapEvent())
			c.mu.Unlock()
		}
	})
	t.Cleanup(func() { un1(); un2() })
	return c
}

func TestPublish(t *testing.T) {
	n := newNode(t)
	me, friend, mate, both, stranger, blocked := newUser(), newUser(), newUser(), newUser(), newUser(), newUser()
	n.seed(t, "/dev/profile", map[string]any{"user_id": me, "display_name": "Priya", "car_label": "2004 Subaru Impreza WRX STI"})
	n.seed(t, "/dev/friends", map[string]any{"a": me, "b": friend})
	n.seed(t, "/dev/friends", map[string]any{"a": me, "b": both})
	n.seed(t, "/dev/friends", map[string]any{"a": me, "b": blocked})
	n.seed(t, "/dev/team", map[string]any{"members": []string{me, mate, both}})
	n.seed(t, "/dev/block", map[string]any{"blocker": blocked, "blocked": me})
	n.uid(t, stranger)
	c := n.capture(t)

	r := requestJSON{ID: "req-1", Kind: "flat_tire", Lat: 40.5, Lng: -74.25, requester: me}
	n.s.publish(context.Background(), r, wire.MapEvent_UPSERT)

	c.mu.Lock()
	defer c.mu.Unlock()
	if len(c.delivers) != 1 {
		t.Fatalf("%d deliveries", len(c.delivers))
	}
	e := c.delivers[0]
	got := slices.Clone(e.UIDs)
	slices.Sort(got)
	want := []uint64{n.uid(t, me), n.uid(t, friend), n.uid(t, mate), n.uid(t, both)}
	slices.Sort(want)
	if !slices.Equal(got, want) { // requester, friends, teammates; once each; no stranger, no block
		t.Fatalf("delivered to %v, want %v", got, want)
	}
	var f wire.ServerFrame
	if err := proto.Unmarshal(e.Frame, &f); err != nil {
		t.Fatal(err)
	}
	ev := f.GetMapEvent()
	if ev.Kind != wire.MapEvent_HELP || ev.Id != "req-1" || ev.Op != wire.MapEvent_UPSERT || ev.Subtype != "flat_tire" ||
		ev.Title != "Priya · 2004 Subaru Impreza WRX STI" || ev.LatE7 != 405_000_000 || ev.LngE7 != -742_500_000 {
		t.Fatalf("event %v", ev)
	}
	if len(c.nearby) != 0 {
		t.Fatalf("published to nearby viewers without show_nearby: %v", c.nearby)
	}
	c.mu.Unlock()

	// The nearby form carries no name.
	r.ShowNearby = true
	n.s.publish(context.Background(), r, wire.MapEvent_REMOVE)
	c.mu.Lock()
	if len(c.nearby) != 1 || c.nearby[0].Title != "" || c.nearby[0].Op != wire.MapEvent_REMOVE || c.nearby[0].Id != "req-1" {
		t.Fatalf("nearby %v", c.nearby)
	}
	if len(c.delivers) != 2 {
		t.Fatalf("%d deliveries", len(c.delivers))
	}
}

func TestPublishTitleWithoutCar(t *testing.T) {
	n := newNode(t)
	me := newUser()
	n.seed(t, "/dev/profile", map[string]any{"user_id": me, "display_name": "Kenji"})
	c := n.capture(t)
	n.s.publish(context.Background(), requestJSON{ID: "r", Kind: "stuck", requester: me}, wire.MapEvent_UPSERT)
	c.mu.Lock()
	defer c.mu.Unlock()
	var f wire.ServerFrame
	if len(c.delivers) != 1 || proto.Unmarshal(c.delivers[0].Frame, &f) != nil || f.GetMapEvent().Title != "Kenji" {
		t.Fatalf("delivers %v", c.delivers)
	}
}

// TestOnDeliver: the help.deliver envelope reaches every socket of each listed uid
// and nobody else; malformed envelopes are dropped.
func TestOnDeliver(t *testing.T) {
	n := newNode(t)
	to, other := newUser(), newUser()
	a1, a2, b := connect(t, n, to), connect(t, n, to), connect(t, n, other)

	for _, bad := range []string{"{", `{"uids":[1]}`, `{"uids":[1],"frame":"AAAA"}`} {
		n.s.onDeliver([]byte(bad))
	}
	frame, _ := proto.Marshal(&wire.ServerFrame{Body: &wire.ServerFrame_MapEvent{MapEvent: &wire.MapEvent{Kind: wire.MapEvent_HELP, Id: "h1"}}})
	raw, _ := json.Marshal(envelope{UIDs: []uint64{n.uid(t, to)}, Frame: frame})
	if err := n.bus.Publish(deliverSubject, raw); err != nil {
		t.Fatal(err)
	}
	for _, cl := range []*client{a1, a2} {
		cl.wait(t, func(f *wire.ServerFrame) bool { return f.GetMapEvent().GetId() == "h1" })
	}
	time.Sleep(300 * time.Millisecond) // several writer ticks
	if b.count(func(f *wire.ServerFrame) bool { return f.GetMapEvent() != nil }) != 0 {
		t.Error("a user not in the envelope got the event")
	}
}

type client struct {
	mu     sync.Mutex
	frames []*wire.ServerFrame
}

func connect(t *testing.T, n *node, user string) *client {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	c, _, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(n.url, "http")+"/v1/rt", nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.CloseNow() })
	hello, _ := proto.Marshal(&wire.ClientFrame{Body: &wire.ClientFrame_Hello{Hello: &wire.Hello{AccessToken: token(user), Protocol: ws.Protocol}}})
	if err := c.Write(ctx, websocket.MessageBinary, hello); err != nil {
		t.Fatal(err)
	}
	for {
		_, data, err := c.Read(ctx)
		if err != nil {
			t.Fatalf("welcome: %v", err)
		}
		var f wire.ServerFrame
		if proto.Unmarshal(data, &f) == nil && f.GetWelcome() != nil {
			break
		}
	}
	cl := &client{}
	go func() {
		for {
			_, data, err := c.Read(context.Background())
			if err != nil {
				return
			}
			var f wire.ServerFrame
			if proto.Unmarshal(data, &f) == nil {
				cl.mu.Lock()
				cl.frames = append(cl.frames, &f)
				cl.mu.Unlock()
			}
		}
	}()
	return cl
}

func (c *client) count(pred func(*wire.ServerFrame) bool) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	k := 0
	for _, f := range c.frames {
		if pred(f) {
			k++
		}
	}
	return k
}

func (c *client) wait(t *testing.T, pred func(*wire.ServerFrame) bool) {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for c.count(pred) == 0 {
		if time.Now().After(deadline) {
			t.Fatal("frame not received")
		}
		time.Sleep(10 * time.Millisecond)
	}
}
