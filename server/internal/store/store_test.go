package store

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"waypoints/server/internal/app"
)

func memStore() *Store {
	s := &Store{pres: &presence{}}
	s.useMem("test")
	return s
}

func TestLevel(t *testing.T) {
	for l, want := range map[Level]int{Precise: 2, Approx: 1, Hidden: 0, "bogus": 0} {
		if l.Rank() != want {
			t.Errorf("%q.Rank() = %d", l, l.Rank())
		}
		if l.Valid() != (l != "bogus") {
			t.Errorf("%q.Valid()", l)
		}
	}
}

func TestSettingsValidate(t *testing.T) {
	ok := DefaultSettings()
	if err := ok.Validate(); err != nil {
		t.Fatal(err)
	}
	if ok.Friends != Precise || ok.Team != Approx || ok.Nearby != Hidden || ok.NotifyRadiusKm != 15 {
		t.Fatalf("defaults changed: %+v", ok)
	}
	bad := map[string]func(*Settings){
		"friends level":  func(s *Settings) { s.Friends = "x" },
		"team level":     func(s *Settings) { s.Team = "" },
		"nearby level":   func(s *Settings) { s.Nearby = "x" },
		"nearby precise": func(s *Settings) { s.Nearby = Precise },
		"radius 0":       func(s *Settings) { s.NotifyRadiusKm = 0 },
		"radius 101":     func(s *Settings) { s.NotifyRadiusKm = 101 },
	}
	for name, mut := range bad {
		s := DefaultSettings()
		mut(&s)
		if s.Validate() == nil {
			t.Errorf("%s: accepted", name)
		}
	}
	for _, km := range []int{1, 100} {
		s := DefaultSettings()
		s.NotifyRadiusKm = km
		if s.Validate() != nil {
			t.Errorf("radius %d rejected", km)
		}
	}
}

func TestMemProfileAndSettings(t *testing.T) {
	s := memStore()
	ctx := context.Background()
	if s.Pool() != nil {
		t.Fatal("memory store has no pool")
	}
	a, _ := s.Profile(ctx, "aaaaaaaa-1111")
	b, _ := s.Profile(ctx, "bb")
	a2, _ := s.Profile(ctx, "aaaaaaaa-1111")
	if a.UID != 1 || b.UID != 2 || a2.UID != 1 {
		t.Fatalf("uids %d %d %d", a.UID, b.UID, a2.UID)
	}
	if a.DisplayName != "dev_aaaaaaaa" || b.DisplayName != "dev_bb" || a.MarkerIcon != "coupe" {
		t.Fatalf("profile %+v %+v", a, b)
	}

	got, err := s.Settings(ctx, "u")
	if err != nil || got != DefaultSettings() {
		t.Fatalf("default settings %+v %v", got, err)
	}
	want := Settings{Friends: Approx, Team: Hidden, Nearby: Approx, GhostUntil: time.Unix(100, 0), NotifyMeetsNearby: true, NotifyRadiusKm: 50}
	if err := s.PutSettings(ctx, "u", want); err != nil {
		t.Fatal(err)
	}
	if got, _ := s.Settings(ctx, "u"); got != want {
		t.Fatalf("got %+v", got)
	}
	invalid := want
	invalid.Nearby = Precise
	if s.PutSettings(ctx, "u", invalid) == nil {
		t.Fatal("PutSettings must validate")
	}
	if got, _ := s.Settings(ctx, "u"); got != want {
		t.Fatal("invalid settings were written")
	}
}

func uid(t *testing.T, s *Store, id string) uint64 {
	p, err := s.Profile(context.Background(), id)
	if err != nil {
		t.Fatal(err)
	}
	return p.UID
}

func sorted(v []uint64) []uint64 { slices.Sort(v); return v }

func TestMemRelations(t *testing.T) {
	s := memStore()
	m := s.mem
	m.addFriends("a", "b")
	m.addFriends("a", "c")
	m.addTeam([]string{"a", "d", "e"})
	m.addTeam([]string{"a", "d"}) // a second team with the same teammate does not duplicate
	m.addBlock("c", "a")          // c blocked a: c drops out of a's friends
	m.addBlock("a", "e")          // a blocked e: e drops out of a's team
	m.addBlock("a", "c")          // both directions: c is listed once

	r, err := s.Relations(context.Background(), "a")
	if err != nil {
		t.Fatal(err)
	}
	if got, want := sorted(r.Friends), []uint64{uid(t, s, "b")}; !slices.Equal(got, want) {
		t.Errorf("friends %v want %v", got, want)
	}
	if got, want := sorted(r.Teammates), []uint64{uid(t, s, "d")}; !slices.Equal(got, want) {
		t.Errorf("teammates %v want %v", got, want)
	}
	if got, want := sorted(r.Blocked), sorted([]uint64{uid(t, s, "c"), uid(t, s, "e")}); !slices.Equal(got, want) {
		t.Errorf("blocked %v want %v", got, want)
	}
	rc, _ := s.Relations(context.Background(), "c")
	if len(rc.Friends) != 0 || !slices.Equal(rc.Blocked, []uint64{uid(t, s, "a")}) {
		t.Errorf("c: %+v", rc)
	}
}

func TestMemRelationsCap(t *testing.T) {
	s := memStore()
	members := []string{"me"}
	for i := range MaxRelations + 5 {
		other := "f" + strings.Repeat("x", i%3) + string(rune('A'+i%26)) + time.Duration(i).String()
		s.mem.addFriends("me", other)
		members = append(members, other)
	}
	s.mem.addTeam(members)
	r, _ := s.Relations(context.Background(), "me")
	if len(r.Friends) != MaxRelations || len(r.Teammates) != MaxRelations {
		t.Fatalf("friends %d teammates %d, want %d", len(r.Friends), len(r.Teammates), MaxRelations)
	}
}

func TestSetProfile(t *testing.T) {
	m := newMem()
	p := m.setProfile(Profile{UserID: "u", DisplayName: "Zak", MarkerTrail: "neon", PaintRGB: 0xff0000, CarLabel: "1999 Mazda MX-5"})
	if p.UID != 1 || p.DisplayName != "Zak" || p.MarkerIcon != "coupe" || p.MarkerTrail != "neon" || p.PaintRGB != 0xff0000 {
		t.Fatalf("%+v", p)
	}
	p = m.setProfile(Profile{UserID: "u", MarkerIcon: "truck"})
	if p.DisplayName != "Zak" || p.MarkerIcon != "truck" || p.MarkerTrail != "" || p.CarLabel != "" {
		t.Fatalf("empty name must keep the old one; trail and car are replaced: %+v", p)
	}
}

func TestPresence(t *testing.T) {
	s := memStore()
	s.RecordPresence("", 5)
	s.RecordPresence("u", 0)
	if s.pres.take() != nil {
		t.Fatal("empty id or cell must be ignored")
	}
	s.RecordPresence("u", 1)
	s.RecordPresence("u", 2)
	s.RecordPresence("v", 3)
	got := s.pres.take()
	if len(got) != 2 || got["u"] != 2 || got["v"] != 3 {
		t.Fatalf("take = %v", got)
	}
	if s.pres.take() != nil {
		t.Fatal("take must drain")
	}

	// runPresence flushes on shutdown.
	s.RecordPresence("w", 9)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	s.runPresence(ctx, slog.New(slog.NewTextHandler(io.Discard, nil)))
	if s.mem.presence["w"] != 9 {
		t.Fatalf("final flush missing: %v", s.mem.presence)
	}
}

type failingBackend struct{ *memBackend }

func (*failingBackend) WritePresence(context.Context, map[string]uint64) error {
	return errors.New("db down")
}

func TestPresenceTickAndFailure(t *testing.T) {
	s := &Store{pres: &presence{}, b: &failingBackend{newMem()}}
	s.RecordPresence("u", 1)
	ctx, cancel := context.WithTimeout(context.Background(), 1200*time.Millisecond)
	defer cancel()
	var logs strings.Builder
	s.runPresence(ctx, slog.New(slog.NewTextHandler(&logs, nil)))
	if !strings.Contains(logs.String(), "presence write failed") || !strings.Contains(logs.String(), "db down") {
		t.Fatalf("logs: %s", logs.String())
	}
}

func TestParseHex(t *testing.T) {
	cases := map[string]uint32{"#FF8800": 0xff8800, "00ff00": 0x00ff00, "": 0, "#fff": 0, "#GGGGGG": 0, "#1234567": 0}
	for in, want := range cases {
		if got := parseHex(in); got != want {
			t.Errorf("parseHex(%q) = %#x, want %#x", in, got, want)
		}
	}
}

func TestWrap(t *testing.T) {
	if wrap("x", nil) != nil {
		t.Error("nil")
	}
	if wrap("x", ErrNotFound) != ErrNotFound {
		t.Error("ErrNotFound must pass through unwrapped")
	}
	base := errors.New("boom")
	if err := wrap("profile", base); err.Error() != "store profile: boom" || !errors.Is(err, base) {
		t.Errorf("wrap = %v", err)
	}
}

func TestPoolWithPostgresBackend(t *testing.T) {
	pg, err := newPG("postgres://u:p@127.0.0.1:1/db?connect_timeout=1")
	if err != nil {
		t.Fatal(err)
	}
	defer pg.Close()
	s := &Store{b: pg, pres: &presence{}}
	if s.Pool() != pg.pool {
		t.Fatal("Pool must return the pgx pool")
	}
	if _, err := newPG("postgres://u@[bad"); err == nil {
		t.Fatal("bad url accepted")
	}
}

func post(h http.Handler, path, body string) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	h.ServeHTTP(w, httptest.NewRequest("POST", path, strings.NewReader(body)))
	return w
}

func TestDevEndpoints(t *testing.T) {
	s := memStore()
	mux := http.NewServeMux()
	s.mountDev(mux, true)

	cases := []struct {
		path, body string
		code       int
	}{
		{"/dev/profile", `{"user_id":"u1","display_name":"One","paint_rgb":255}`, 200},
		{"/dev/profile", `{"display_name":"no id"}`, 400},
		{"/dev/profile", `{"user_id":"u1","extra":1}`, 400},
		{"/dev/profile", `not json`, 400},
		{"/dev/friends", `{"a":"u1","b":"u2"}`, 204},
		{"/dev/friends", `{"a":"u1","b":"u1"}`, 400},
		{"/dev/friends", `{"a":"u1"}`, 400},
		{"/dev/team", `{"members":["u1","u3"]}`, 204},
		{"/dev/team", `{"members":["u1"]}`, 400},
		{"/dev/team", `{"members":["u1",""]}`, 400},
		{"/dev/block", `{"blocker":"u1","blocked":"u4"}`, 204},
		{"/dev/block", `{"blocker":"u1","blocked":"u1"}`, 400},
		{"/dev/block", `{"blocker":"u1"}`, 400},
	}
	for _, tc := range cases {
		if w := post(mux, tc.path, tc.body); w.Code != tc.code {
			t.Errorf("%s %s = %d %s, want %d", tc.path, tc.body, w.Code, w.Body, tc.code)
		}
	}
	if w := post(mux, "/dev/profile", `{"user_id":"u1"}`); w.Body.String() != "{\"uid\":1}\n" {
		t.Errorf("profile body %q", w.Body)
	}
	r, _ := s.Relations(context.Background(), "u1")
	if len(r.Friends) != 1 || len(r.Teammates) != 1 || len(r.Blocked) != 1 {
		t.Errorf("seeded relations %+v", r)
	}
	if w := post(mux, "/dev/profile", `{"user_id":"`+strings.Repeat("x", 70<<10)+`"}`); w.Code != 400 {
		t.Errorf("oversized body = %d", w.Code)
	}

	// Outside dev, or against a database, the endpoints do not exist.
	for _, mk := range []func() (*Store, bool){
		func() (*Store, bool) { return memStore(), false },
		func() (*Store, bool) { return &Store{pres: &presence{}}, true },
	} {
		s, dev := mk()
		mux := http.NewServeMux()
		s.mountDev(mux, dev)
		if w := post(mux, "/dev/friends", `{"a":"x","b":"y"}`); w.Code != 404 {
			t.Errorf("guarded endpoint = %d", w.Code)
		}
	}
}

func newApp(env, dbURL string) *app.App {
	return app.New(app.Config{Env: env, DatabaseURL: dbURL, Addr: "127.0.0.1:0", MetricsAddr: "127.0.0.1:0",
		LogLevel: 12, ShutdownTimeout: time.Second})
}

func TestRegisterMemory(t *testing.T) {
	a := newApp("dev", "")
	Register(a)
	s := app.MustLookup[*Store](a)
	if s.mem == nil || s.reason != "DATABASE_URL is not set" {
		t.Fatalf("mem=%v reason=%q", s.mem != nil, s.reason)
	}
	w := httptest.NewRecorder()
	a.Mux.ServeHTTP(w, httptest.NewRequest("GET", "/readyz", nil))
	if w.Code != 200 {
		t.Fatalf("readyz = %d", w.Code)
	}
	if w := post(a.Mux, "/dev/friends", `{"a":"x","b":"y"}`); w.Code != 204 {
		t.Fatalf("dev seeding in dev = %d", w.Code)
	}
}

func TestRegisterDevUnreachableFallsBackToMemory(t *testing.T) {
	a := newApp("dev", "postgres://u:p@127.0.0.1:1/db?connect_timeout=1")
	Register(a)
	s := app.MustLookup[*Store](a)
	if s.Pool() == nil {
		t.Fatal("before start the pg backend is in place")
	}
	w := httptest.NewRecorder()
	a.Mux.ServeHTTP(w, httptest.NewRequest("GET", "/readyz", nil))
	if w.Code != 503 {
		t.Fatalf("readyz with dead db = %d", w.Code)
	}
	started := make(chan struct{})
	a.OnStart("after-store", func(context.Context) error { close(started); return nil })
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- a.Run(ctx) }()
	<-started
	w = httptest.NewRecorder()
	a.Mux.ServeHTTP(w, httptest.NewRequest("GET", "/readyz", nil))
	if w.Code != 200 {
		t.Fatalf("readyz after fallback = %d", w.Code)
	}
	cancel()
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if s.Pool() != nil || !strings.HasPrefix(s.reason, "postgres unreachable") {
		t.Fatalf("reason %q", s.reason)
	}
	w = httptest.NewRecorder()
	a.Mux.ServeHTTP(w, httptest.NewRequest("GET", "/readyz", nil))
	if w.Code != 503 {
		t.Fatalf("readyz while draining = %d", w.Code)
	}
}

func TestRegisterProdFailsOnBadDatabase(t *testing.T) {
	for name, url := range map[string]string{
		"unreachable": "postgres://u:p@127.0.0.1:1/db?connect_timeout=1",
		"invalid":     "postgres://u@[bad",
	} {
		t.Run(name, func(t *testing.T) {
			a := newApp("prod", url)
			Register(a)
			err := a.Run(context.Background())
			if err == nil || !strings.HasPrefix(err.Error(), "start store:") {
				t.Fatalf("Run = %v", err)
			}
		})
	}
}
