package privacy

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"waypoints/server/internal/app"
	"waypoints/server/internal/auth"
	"waypoints/server/internal/bus"
	"waypoints/server/internal/store"
	"waypoints/server/internal/wire"
)

const (
	P = store.Precise
	A = store.Approx
	H = store.Hidden
)

func TestPolicyFor(t *testing.T) {
	p := Policy{Friends: P, Team: A, Nearby: H}
	for rel, want := range map[wire.Relation]store.Level{
		wire.Relation_FRIEND:               P,
		wire.Relation_TEAMMATE:             A,
		wire.Relation_NEARBY:               H,
		wire.Relation_CONVOY:               H, // convoy is delivered directly, never through a policy
		wire.Relation_RELATION_UNSPECIFIED: H,
		wire.Relation(99):                  H,
	} {
		if got := p.For(rel); got != want {
			t.Errorf("For(%v) = %v, want %v", rel, got, want)
		}
	}
	for _, rel := range []wire.Relation{wire.Relation_FRIEND, wire.Relation_TEAMMATE, wire.Relation_NEARBY, wire.Relation_CONVOY} {
		if HiddenPolicy.For(rel) != H {
			t.Errorf("HiddenPolicy shows %v", rel)
		}
	}
}

func TestAnyApprox(t *testing.T) {
	for _, tc := range []struct {
		p    Policy
		want bool
	}{
		{Policy{P, P, H}, false},
		{HiddenPolicy, false},
		{Policy{A, H, H}, true},
		{Policy{P, A, H}, true},
		{Policy{P, P, A}, true},
	} {
		if got := tc.p.AnyApprox(); got != tc.want {
			t.Errorf("%+v.AnyApprox() = %v", tc.p, got)
		}
	}
}

// PLAN 2.5 and PRD 2.1 rule 1: ghost hides everything; a home zone caps every
// audience at Approximate and hides Nearby; Nearby is never Precise.
func TestEffective(t *testing.T) {
	now := time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC)
	s := func(f, tm, n store.Level, ghost time.Time) store.Settings {
		return store.Settings{Friends: f, Team: tm, Nearby: n, GhostUntil: ghost, NotifyRadiusKm: 15}
	}
	for _, tc := range []struct {
		name   string
		s      store.Settings
		inZone bool
		want   Policy
	}{
		{"defaults", store.DefaultSettings(), false, Policy{P, A, H}},
		{"pass through", s(A, P, A, time.Time{}), false, Policy{A, P, A}},
		{"all hidden", s(H, H, H, time.Time{}), false, HiddenPolicy},
		{"nearby precise is capped", s(P, P, P, time.Time{}), false, Policy{P, P, A}},
		{"ghost active", s(P, P, A, now.Add(time.Second)), false, HiddenPolicy},
		{"ghost active in zone", s(P, P, A, now.Add(time.Hour)), true, HiddenPolicy},
		{"ghost ends exactly now", s(P, A, A, now), false, Policy{P, A, A}},
		{"ghost expired", s(P, A, A, now.Add(-time.Second)), false, Policy{P, A, A}},
		{"home zone caps precise", s(P, P, A, time.Time{}), true, Policy{A, A, H}},
		{"home zone keeps approx", s(A, A, A, time.Time{}), true, Policy{A, A, H}},
		{"home zone keeps hidden", s(H, H, H, time.Time{}), true, HiddenPolicy},
		{"home zone nearby precise", s(P, H, P, time.Time{}), true, Policy{A, H, H}},
	} {
		got := Effective(tc.s, tc.inZone, now)
		if got != tc.want {
			t.Errorf("%s: %+v, want %+v", tc.name, got, tc.want)
		}
		if got.Nearby == P {
			t.Errorf("%s: nearby precise", tc.name)
		}
		if tc.inZone && (got.Friends == P || got.Team == P || got.Nearby != H) {
			t.Errorf("%s: home zone not enforced: %+v", tc.name, got)
		}
	}
}

func TestACLSubject(t *testing.T) {
	for uid, want := range map[uint64]string{0: "acl.0", 42: "acl.42", 18446744073709551615: "acl.18446744073709551615"} {
		if got := ACLSubject(uid); got != want {
			t.Errorf("ACLSubject(%d) = %q", uid, got)
		}
	}
}

const secret = "privacy-test-secret"

type fixture struct {
	s   *Service
	st  *store.Store
	bus bus.Bus
}

func newFixture(t *testing.T, deadDB bool) fixture {
	t.Helper()
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", secret)
	cfg := app.Config{Env: "dev"}
	if deadDB {
		cfg.DatabaseURL = "postgres://u:p@127.0.0.1:1/db?connect_timeout=1"
	}
	a := app.New(cfg)
	store.Register(a)
	bus.Register(a)
	auth.Register(a)
	Register(a)
	return fixture{s: app.MustLookup[*Service](a), st: app.MustLookup[*store.Store](a), bus: bus.From(a)}
}

func token(t *testing.T, sub string) string {
	t.Helper()
	s, err := jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.MapClaims{
		"sub": sub, "exp": time.Now().Add(time.Hour).Unix()}).SignedString([]byte(secret))
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func (f fixture) put(t *testing.T, user, body string) *httptest.ResponseRecorder {
	t.Helper()
	r := httptest.NewRequest(http.MethodPut, "/v1/privacy", strings.NewReader(body))
	if user != "" {
		r.Header.Set("Authorization", "Bearer "+token(t, user))
	}
	w := httptest.NewRecorder()
	f.s.handlePut(w, r)
	return w
}

func TestPutValidation(t *testing.T) {
	f := newFixture(t, false)
	for _, tc := range []struct {
		name string
		body string
		code int
	}{
		{"empty object keeps everything", `{}`, 200},
		{"one field", `{"team_level":"hidden"}`, 200},
		{"all fields", `{"friends_level":"approx","team_level":"approx","nearby_level":"approx","ghost_until":null,"notify_meets_nearby":true,"notify_radius_km":100}`, 200},
		{"radius lower bound", `{"notify_radius_km":1}`, 200},
		{"nearby precise", `{"nearby_level":"precise"}`, 400},
		{"unknown level", `{"friends_level":"exact"}`, 400},
		{"empty level", `{"team_level":""}`, 400},
		{"radius zero", `{"notify_radius_km":0}`, 400},
		{"radius over", `{"notify_radius_km":101}`, 400},
		{"unknown field", `{"speed":1}`, 400},
		{"trailing object", `{}{}`, 400},
		{"not json", `nope`, 400},
		{"empty body", ``, 400},
		{"wrong type", `{"notify_radius_km":"5"}`, 400},
		{"ghost not a time", `{"ghost_until":"tomorrow"}`, 400},
		{"ghost number", `{"ghost_until":5}`, 400},
		{"too large", `{"friends_level":"` + strings.Repeat("a", 5000) + `"}`, 400},
	} {
		w := f.put(t, "user-validation", tc.body)
		if w.Code != tc.code {
			t.Errorf("%s: %d %s, want %d", tc.name, w.Code, w.Body, tc.code)
		}
		if ct := w.Header().Get("Content-Type"); ct != "application/json" {
			t.Errorf("%s: content type %q", tc.name, ct)
		}
	}
	if w := f.put(t, "", `{}`); w.Code != http.StatusUnauthorized {
		t.Errorf("no token: %d", w.Code)
	}
}

func TestPutMergesPersistsAndPublishes(t *testing.T) {
	f := newFixture(t, false)
	ctx := context.Background()
	const user = "user-merge"
	prof, _ := f.st.Profile(ctx, user)

	var mu sync.Mutex
	var got [][]byte
	unsub, err := f.bus.Subscribe(ACLSubject(prof.UID), func(m bus.Msg) {
		mu.Lock()
		got = append(got, m.Data)
		mu.Unlock()
	})
	if err != nil {
		t.Fatal(err)
	}
	defer unsub()

	// A live connection pins the cache; the PUT must update it in place.
	if _, err := f.s.Acquire(ctx, user); err != nil {
		t.Fatal(err)
	}
	ghost := time.Date(2030, 1, 2, 3, 4, 5, 0, time.FixedZone("x", 3600))
	w := f.put(t, user, `{"friends_level":"approx","ghost_until":"`+ghost.Format(time.RFC3339)+`"}`)
	if w.Code != 200 {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
	var resp settingsJSON
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	if resp.FriendsLevel != A || resp.TeamLevel != A || resp.NearbyLevel != H || resp.NotifyRadiusKm != 15 ||
		resp.GhostUntil == nil || !resp.GhostUntil.Equal(ghost) || resp.GhostUntil.Location() != time.UTC {
		t.Fatalf("response %+v", resp)
	}
	stored, _ := f.st.Settings(ctx, user)
	if stored.Friends != A || !stored.GhostUntil.Equal(ghost) || stored.Team != A {
		t.Fatalf("stored %+v", stored)
	}
	if c, ok := f.s.Get(user); !ok || c != stored {
		t.Fatalf("cache %+v ok=%v, want %+v", c, ok, stored)
	}
	mu.Lock()
	if len(got) != 1 || string(got[0]) != w.Body.String() {
		t.Fatalf("acl messages %q, want the response body", got)
	}
	mu.Unlock()

	// Second PUT merges with the first: omitted fields keep their value; null clears ghost.
	w = f.put(t, user, `{"ghost_until":null,"notify_meets_nearby":true}`)
	if w.Code != 200 {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
	c, _ := f.s.Get(user)
	if c.Friends != A || !c.GhostUntil.IsZero() || !c.NotifyMeetsNearby {
		t.Fatalf("after merge %+v", c)
	}
	if !strings.Contains(w.Body.String(), `"ghost_until":null`) {
		t.Errorf("cleared ghost not null in %s", w.Body)
	}

	// A rejected PUT changes nothing and publishes nothing.
	if w := f.put(t, user, `{"friends_level":"approx","nearby_level":"precise"}`); w.Code != 400 {
		t.Fatalf("invalid PUT: %d", w.Code)
	}
	if after, _ := f.s.Get(user); after != c {
		t.Error("invalid PUT changed the cache")
	}
	mu.Lock()
	if len(got) != 2 {
		t.Errorf("%d acl messages, want 2", len(got))
	}
	mu.Unlock()
}

func TestPutWithoutConnectionReadsStore(t *testing.T) {
	f := newFixture(t, false)
	ctx := context.Background()
	const user = "user-cold"
	if err := f.st.PutSettings(ctx, user, store.Settings{Friends: H, Team: H, Nearby: A, NotifyRadiusKm: 50}); err != nil {
		t.Fatal(err)
	}
	if w := f.put(t, user, `{"team_level":"precise"}`); w.Code != 200 {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
	got, _ := f.st.Settings(ctx, user)
	if got != (store.Settings{Friends: H, Team: P, Nearby: A, NotifyRadiusKm: 50}) {
		t.Fatalf("merged with defaults instead of the stored row: %+v", got)
	}
	if _, ok := f.s.Get(user); ok {
		t.Error("PUT cached settings for a user with no connection")
	}
}

func TestPutRateLimit(t *testing.T) {
	f := newFixture(t, false)
	const user = "user-rate"
	for i := range 120 {
		if w := f.put(t, user, `{}`); w.Code != 200 {
			t.Fatalf("request %d: %d", i, w.Code)
		}
	}
	if w := f.put(t, user, `{}`); w.Code != http.StatusTooManyRequests {
		t.Fatalf("121st request: %d", w.Code)
	}
	if w := f.put(t, "user-rate-other", `{}`); w.Code != 200 {
		t.Fatalf("limit leaked to another user: %d", w.Code)
	}
}

func TestStoreUnavailable(t *testing.T) {
	f := newFixture(t, true)
	if w := f.put(t, "6f1c1d1e-0000-4000-8000-000000000001", `{}`); w.Code != http.StatusServiceUnavailable {
		t.Fatalf("PUT with the database down: %d %s", w.Code, w.Body)
	}
	if _, err := f.s.Acquire(context.Background(), "6f1c1d1e-0000-4000-8000-000000000001"); err == nil {
		t.Fatal("Acquire with the database down succeeded")
	}
	if _, ok := f.s.Get("6f1c1d1e-0000-4000-8000-000000000001"); ok {
		t.Fatal("failed Acquire left a cache entry")
	}
}

func TestAcquireRelease(t *testing.T) {
	f := newFixture(t, false)
	ctx := context.Background()
	const user = "user-refs"
	if _, ok := f.s.Get(user); ok {
		t.Fatal("cached before Acquire")
	}
	s1, err := f.s.Acquire(ctx, user)
	if err != nil || s1 != store.DefaultSettings() {
		t.Fatalf("Acquire = %+v, %v", s1, err)
	}
	// The second connection gets the cached copy, not a fresh read.
	_ = f.st.PutSettings(ctx, user, store.Settings{Friends: H, Team: H, Nearby: H, NotifyRadiusKm: 5})
	if s2, _ := f.s.Acquire(ctx, user); s2 != s1 {
		t.Fatalf("second Acquire re-read the store: %+v", s2)
	}
	f.s.Release(user)
	if _, ok := f.s.Get(user); !ok {
		t.Fatal("released with a connection still open")
	}
	f.s.Release(user)
	if _, ok := f.s.Get(user); ok {
		t.Fatal("still cached after the last Release")
	}
	f.s.Release(user) // extra release is harmless
	f.s.Release("never-acquired")
	if s3, _ := f.s.Acquire(ctx, user); s3.Friends != H {
		t.Fatalf("re-Acquire after release served stale %+v", s3)
	}
}

func TestAcquireConcurrent(t *testing.T) {
	f := newFixture(t, false)
	ctx := context.Background()
	var wg sync.WaitGroup
	for range 50 {
		wg.Go(func() {
			if _, err := f.s.Acquire(ctx, "user-race"); err != nil {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	for range 49 {
		f.s.Release("user-race")
	}
	if _, ok := f.s.Get("user-race"); !ok {
		t.Fatal("refcount lost under concurrent Acquire")
	}
	f.s.Release("user-race")
	if _, ok := f.s.Get("user-race"); ok {
		t.Fatal("refcount too high under concurrent Acquire")
	}
}

func TestApply(t *testing.T) {
	f := newFixture(t, false)
	ctx := context.Background()
	const user = "user-apply"
	if _, ok := f.s.Apply(user, []byte(`{"friends_level":"hidden","team_level":"hidden","nearby_level":"hidden","notify_radius_km":5}`)); ok {
		t.Fatal("Apply cached a user with no connection")
	}
	_, _ = f.s.Acquire(ctx, user)
	ghost := time.Date(2030, 1, 1, 0, 0, 0, 0, time.UTC)
	next := store.Settings{Friends: A, Team: H, Nearby: A, GhostUntil: ghost, NotifyMeetsNearby: true, NotifyRadiusKm: 30}
	payload, _ := json.Marshal(toJSON(next))
	if got, ok := f.s.Apply(user, payload); !ok || got != next {
		t.Fatalf("Apply = %+v %v, want %+v", got, ok, next)
	}
	for name, p := range map[string]string{
		"empty":          ``,
		"garbage":        `{`,
		"invalid":        `{"friends_level":"precise","team_level":"precise","nearby_level":"precise","notify_radius_km":5}`,
		"zero radius":    `{"friends_level":"precise","team_level":"precise","nearby_level":"hidden"}`,
		"missing levels": `{"notify_radius_km":5}`,
	} {
		if got, ok := f.s.Apply(user, []byte(p)); !ok || got != next {
			t.Errorf("%s: Apply replaced the cache with %+v", name, got)
		}
	}
	// Round trip with no ghost leaves GhostUntil zero.
	clear := next
	clear.GhostUntil = time.Time{}
	payload, _ = json.Marshal(toJSON(clear))
	if got, _ := f.s.Apply(user, payload); !got.GhostUntil.IsZero() || got != clear {
		t.Fatalf("Apply without ghost = %+v", got)
	}
}
