package voice

import (
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"waypoints/server/internal/api"
	"waypoints/server/internal/app"
	"waypoints/server/internal/auth"
	"waypoints/server/internal/bus"
	"waypoints/server/internal/convoy"
	"waypoints/server/internal/hub"
	"waypoints/server/internal/privacy"
	"waypoints/server/internal/push"
	"waypoints/server/internal/store"
	"waypoints/server/internal/ws"
)

const (
	devSecret = "voice-test-secret"
	lkSecret  = "livekit-secret"
	deadDB    = "postgres://u:p@127.0.0.1:1/db?connect_timeout=1"
	channel   = "6f1c1d1e-0000-4000-8000-0000000000aa"
)

func livekit() app.Config {
	return app.Config{LiveKitURL: "wss://lk.example.com/", LiveKitAPIKey: "APIkey", LiveKitAPISecret: lkSecret}
}

func newApp(t *testing.T, cfg app.Config) (*app.App, *service) {
	t.Helper()
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", devSecret)
	cfg.Env, cfg.LogLevel, cfg.Addr, cfg.MetricsAddr, cfg.ShutdownTimeout = "dev", 12, "127.0.0.1:0", "127.0.0.1:0", time.Second
	a := app.New(cfg)
	for _, r := range []func(*app.App){store.Register, bus.Register, auth.Register, privacy.Register, hub.Register,
		push.Register, ws.Register, api.Register, convoy.Register} {
		r(a)
	}
	s := register(a)
	t.Cleanup(func() {
		if p := app.MustLookup[*store.Store](a).Pool(); p != nil {
			p.Close()
		}
	})
	return a, s
}

var userSeq int

func newUser() string {
	userSeq++
	n := strconv.Itoa(userSeq)
	return "00000000-0000-4000-8000-" + strings.Repeat("0", 12-len(n)) + n
}

func bearer(t *testing.T, sub string) string {
	s, err := jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.RegisteredClaims{Subject: sub,
		ExpiresAt: jwt.NewNumericDate(time.Now().Add(time.Hour))}).SignedString([]byte(devSecret))
	if err != nil {
		t.Fatal(err)
	}
	return "Bearer " + s
}

func do(t *testing.T, a *app.App, method, path, user, body string) (int, string) {
	t.Helper()
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	if user != "" {
		r.Header.Set("Authorization", bearer(t, user))
	}
	w := httptest.NewRecorder()
	a.Mux.ServeHTTP(w, r)
	return w.Code, w.Body.String()
}

func errOf(body string) string {
	var e struct{ Error string }
	_ = json.Unmarshal([]byte(body), &e)
	return e.Error
}

// fakeLiveKit records RoomService calls and answers ListParticipants.
type fakeLiveKit struct {
	mu     sync.Mutex
	calls  []string // method + " " + body
	tokens []jwt.MapClaims
	code   int
	body   string
	err    error
}

func (f *fakeLiveKit) RoundTrip(r *http.Request) (*http.Response, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.err != nil {
		return nil, f.err
	}
	b, _ := io.ReadAll(r.Body)
	method := strings.TrimPrefix(r.URL.Path, "/twirp/livekit.RoomService/")
	if r.URL.Scheme != "https" || r.URL.Host != "lk.example.com" || method == r.URL.Path || r.Header.Get("Content-Type") != "application/json" {
		return nil, errors.New("bad request " + r.URL.String())
	}
	var c jwt.MapClaims
	if _, err := jwt.ParseWithClaims(strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer "), &c,
		func(*jwt.Token) (any, error) { return []byte(lkSecret), nil }); err != nil {
		return nil, err
	}
	f.tokens = append(f.tokens, c)
	f.calls = append(f.calls, method+" "+string(b))
	code, body := f.code, f.body
	if code == 0 {
		code, body = 200, "{}"
	}
	return &http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(body))}, nil
}

func (f *fakeLiveKit) snapshot() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.calls...)
}

func TestTwirpURL(t *testing.T) {
	for in, want := range map[string]string{
		"wss://lk.example.com/":  "https://lk.example.com/twirp/livekit.RoomService/X",
		"ws://127.0.0.1:7880":    "http://127.0.0.1:7880/twirp/livekit.RoomService/X",
		"https://lk.example.com": "https://lk.example.com/twirp/livekit.RoomService/X",
	} {
		s := &service{cfg: app.Config{LiveKitURL: in}}
		if got := s.twirpURL("X"); got != want {
			t.Errorf("twirpURL(%q) = %q", in, got)
		}
	}
}

func TestSign(t *testing.T) {
	s := &service{cfg: livekit()}
	tok, err := s.sign("42", "Zak", 6*time.Hour, map[string]any{"room": "cv_abc", "roomJoin": true})
	if err != nil {
		t.Fatal(err)
	}
	var c jwt.MapClaims
	if _, err := jwt.ParseWithClaims(tok, &c, func(*jwt.Token) (any, error) { return []byte(lkSecret), nil },
		jwt.WithValidMethods([]string{"HS256"})); err != nil {
		t.Fatal(err)
	}
	video, _ := c["video"].(map[string]any)
	exp, _ := c.GetExpirationTime()
	nbf, _ := c.GetNotBefore()
	if c["iss"] != "APIkey" || c["sub"] != "42" || c["name"] != "Zak" || video["room"] != "cv_abc" || video["roomJoin"] != true ||
		exp.Sub(nbf.Time) != 6*time.Hour || time.Since(nbf.Time) > time.Minute {
		t.Fatalf("claims %v", c)
	}
	tok, _ = s.sign("gw", "", time.Minute, nil)
	c = jwt.MapClaims{}
	_, _ = jwt.ParseWithClaims(tok, &c, func(*jwt.Token) (any, error) { return []byte(lkSecret), nil })
	if _, has := c["name"]; has {
		t.Fatal("empty name must be omitted")
	}
}

func TestTokenValidation(t *testing.T) {
	a, _ := newApp(t, livekit())
	u := newUser()
	if code, _ := do(t, a, "POST", "/v1/voice/token", "", `{"channel_id":"`+channel+`"}`); code != 401 {
		t.Fatalf("no auth = %d", code)
	}
	for _, body := range []string{`{}`, `{"channel_id":"` + channel + `","convoy_id":"c"}`, `{"channel_id":"general"}`,
		`{"convoy_id":"` + strings.Repeat("x", 65) + `"}`, `{"channel_id":"` + channel + `","x":1}`, `nope`} {
		if code, b := do(t, a, "POST", "/v1/voice/token", u, body); code != 400 || errOf(b) != "bad body" {
			t.Errorf("%s = %d %s", body, code, b)
		}
	}
	if code, b := do(t, a, "POST", "/v1/voice/token", u, `{"convoy_id":"NOPE"}`); code != 403 || errOf(b) != "not a member" {
		t.Errorf("non-member = %d %s", code, b)
	}
	if code, b := do(t, a, "POST", "/v1/voice/token", u, `{"channel_id":"`+channel+`"}`); code != 503 || errOf(b) != "database unavailable" {
		t.Errorf("channel without database = %d %s", code, b)
	}
	// 30 tokens an hour per user, counting the calls above that passed validation.
	for range 28 {
		do(t, a, "POST", "/v1/voice/token", u, `{"convoy_id":"NOPE"}`)
	}
	if code, _ := do(t, a, "POST", "/v1/voice/token", u, `{"convoy_id":"NOPE"}`); code != 429 {
		t.Errorf("31st = %d", code)
	}
}

func TestTokenUnconfigured(t *testing.T) {
	a, _ := newApp(t, app.Config{})
	if code, b := do(t, a, "POST", "/v1/voice/token", newUser(), `{"convoy_id":"x"}`); code != 503 || errOf(b) != "voice unavailable" {
		t.Fatalf("%d %s", code, b)
	}
}

func TestTokenChannelDatabaseError(t *testing.T) {
	cfg := livekit()
	cfg.DatabaseURL = deadDB
	a, _ := newApp(t, cfg)
	if code, b := do(t, a, "POST", "/v1/voice/token", newUser(), `{"channel_id":"`+channel+`"}`); code != 500 || errOf(b) != "database error" {
		t.Fatalf("%d %s", code, b)
	}
}

func TestConvoyTokenAndRoomLifecycle(t *testing.T) {
	a, s := newApp(t, livekit())
	lk := &fakeLiveKit{}
	s.http = &http.Client{Transport: lk}
	leader := newUser()
	code, body := do(t, a, "POST", "/v1/convoys", leader, `{"name":"Sunday"}`)
	if code != 201 {
		t.Fatalf("create convoy %d %s", code, body)
	}
	var cv struct{ ID string }
	_ = json.Unmarshal([]byte(body), &cv)

	code, body = do(t, a, "POST", "/v1/voice/token", leader, `{"convoy_id":"`+cv.ID+`"}`)
	if code != 200 {
		t.Fatalf("token %d %s", code, body)
	}
	var out struct{ URL, Token string }
	_ = json.Unmarshal([]byte(body), &out)
	var c jwt.MapClaims
	if _, err := jwt.ParseWithClaims(out.Token, &c, func(*jwt.Token) (any, error) { return []byte(lkSecret), nil }); err != nil {
		t.Fatal(err)
	}
	p, _ := app.MustLookup[*store.Store](a).Profile(t.Context(), leader)
	video := c["video"].(map[string]any)
	if out.URL != "wss://lk.example.com/" || c["sub"] != strconv.FormatUint(p.UID, 10) || c["name"] != p.DisplayName ||
		video["room"] != "cv_"+cv.ID || video["canPublish"] != true || video["canSubscribe"] != true || video["roomAdmin"] != nil {
		t.Fatalf("token claims %v", c)
	}
	exp, _ := c.GetExpirationTime()
	if d := time.Until(exp.Time); d < 5*time.Hour || d > 6*time.Hour {
		t.Fatalf("expiry in %v", d)
	}

	s.ConvoyLeft(cv.ID, 7)
	s.ConvoyEnded(cv.ID)
	calls := lk.snapshot()
	if len(calls) != 2 || calls[0] != `RemoveParticipant {"identity":"7","room":"cv_`+cv.ID+`"}` || calls[1] != `DeleteRoom {"room":"cv_`+cv.ID+`"}` {
		t.Fatalf("calls %v", calls)
	}
	v := lk.tokens[0]["video"].(map[string]any)
	if v["roomAdmin"] != true || v["room"] != "cv_"+cv.ID {
		t.Fatalf("admin token %v", lk.tokens[0])
	}

	// Transport failures are logged, never surfaced.
	lk.err = errors.New("down")
	s.ConvoyEnded(cv.ID)
	// Unconfigured: no call at all.
	lk.err = nil
	s.cfg.LiveKitURL = ""
	s.ConvoyEnded(cv.ID)
	if len(lk.snapshot()) != 2 {
		t.Fatal("unconfigured must not call LiveKit")
	}
}

func TestListParticipants(t *testing.T) {
	lk := &fakeLiveKit{body: `{"participants":[{"identity":"u1","name":"One"},{"identity":"u2","name":""}]}`, code: 200}
	s := &service{cfg: livekit(), http: &http.Client{Transport: lk}, log: slog.New(slog.DiscardHandler)}
	got, err := s.listParticipants(t.Context(), "ch_x")
	if err != nil || len(got) != 2 || got[0] != (occupant{"u1", "One"}) || got[1] != (occupant{"u2", ""}) {
		t.Fatalf("%v %v", got, err)
	}
	if calls := lk.snapshot(); calls[0] != `ListParticipants {"room":"ch_x"}` {
		t.Fatalf("%v", calls)
	}
	lk.code, lk.body = 404, `{"code":"not_found"}`
	if got, err := s.listParticipants(t.Context(), "ch_x"); err != nil || got == nil || len(got) != 0 {
		t.Fatalf("missing room must read as empty: %v %v", got, err)
	}
	lk.code, lk.body = 200, `not json`
	if _, err := s.listParticipants(t.Context(), "ch_x"); err == nil {
		t.Fatal("bad json accepted")
	}
	lk.err = errors.New("down")
	if _, err := s.listParticipants(t.Context(), "ch_x"); err == nil {
		t.Fatal("transport error swallowed")
	}
}

func TestOccupants(t *testing.T) {
	a, _ := newApp(t, app.Config{})
	u := newUser()
	if code, b := do(t, a, "GET", "/v1/voice/occupants?channel_ids="+channel, u, ""); code != 200 || b != "{}\n" {
		t.Fatalf("unconfigured %d %q", code, b)
	}

	a, _ = newApp(t, livekit())
	if code, b := do(t, a, "GET", "/v1/voice/occupants?channel_ids=,%20,not-a-uuid", u, ""); code != 200 || b != "{}\n" {
		t.Fatalf("no valid ids %d %q", code, b)
	}
	if code, b := do(t, a, "GET", "/v1/voice/occupants?channel_ids="+channel, u, ""); code != 503 || errOf(b) != "database unavailable" {
		t.Fatalf("no database %d %q", code, b)
	}
	for range 28 {
		do(t, a, "GET", "/v1/voice/occupants", u, "")
	}
	if code, _ := do(t, a, "GET", "/v1/voice/occupants", u, ""); code != 429 {
		t.Fatalf("31st = %d", code)
	}

	// A failing membership query omits the channel and logs.
	cfg := livekit()
	cfg.DatabaseURL = deadDB
	a, s := newApp(t, cfg)
	var logs strings.Builder
	s.log = slog.New(slog.NewTextHandler(&logs, nil))
	ids := make([]string, 0, 60)
	for range 60 {
		ids = append(ids, channel)
	}
	if code, b := do(t, a, "GET", "/v1/voice/occupants?channel_ids="+strings.Join(ids, ","), newUser(), ""); code != 200 || b != "{}\n" {
		t.Fatalf("dead db %d %q", code, b)
	}
	if n := strings.Count(logs.String(), "voice channel membership"); n != 50 {
		t.Fatalf("queried %d channels, want the 50 cap", n)
	}
}
