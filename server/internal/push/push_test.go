package push

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"waypoints/server/internal/app"
	"waypoints/server/internal/store"
)

const deadDB = "postgres://u:p@127.0.0.1:1/db?connect_timeout=1"

func writeKey(t *testing.T) (*ecdsa.PrivateKey, string) {
	t.Helper()
	k, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	der, _ := x509.MarshalPKCS8PrivateKey(k)
	path := filepath.Join(t.TempDir(), "AuthKey.p8")
	if err := os.WriteFile(path, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}), 0o600); err != nil {
		t.Fatal(err)
	}
	return k, path
}

func newApp(t *testing.T, cfg app.Config) (*app.App, *Service, *strings.Builder) {
	t.Helper()
	cfg.Env, cfg.LogLevel, cfg.Addr, cfg.MetricsAddr = "dev", -4, "127.0.0.1:0", "127.0.0.1:0"
	a := app.New(cfg)
	store.Register(a)
	Register(a)
	t.Cleanup(func() {
		if p := app.MustLookup[*store.Store](a).Pool(); p != nil {
			p.Close()
		}
	})
	s := app.MustLookup[*Service](a)
	logs := &strings.Builder{}
	s.log = slog.New(slog.NewTextHandler(&syncWriter{w: logs}, &slog.HandlerOptions{Level: slog.LevelDebug}))
	return a, s, logs
}

type syncWriter struct {
	mu sync.Mutex
	w  io.Writer
}

func (s *syncWriter) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.w.Write(p)
}

func configured(t *testing.T) app.Config {
	_, path := writeKey(t)
	return app.Config{APNsKeyPath: path, APNsKeyID: "KID", APNsTeamID: "TEAM", APNsTopic: "app.waypoints.ios", InternalSecret: "shh"}
}

func TestRegisterConfiguration(t *testing.T) {
	if _, s, _ := newApp(t, app.Config{}); s.key != nil {
		t.Fatal("unconfigured has no key")
	}
	if _, s, _ := newApp(t, configured(t)); s.key == nil {
		t.Fatal("configured has a key")
	}
	partial := configured(t)
	partial.APNsTopic = ""
	if _, s, _ := newApp(t, partial); s.key != nil {
		t.Fatal("a missing topic means unconfigured")
	}
	bad := configured(t)
	bad.APNsKeyPath = filepath.Join(t.TempDir(), "missing.p8")
	if _, s, _ := newApp(t, bad); s.key != nil {
		t.Fatal("unreadable key")
	}
}

func TestLoadKey(t *testing.T) {
	k, path := writeKey(t)
	got, err := loadKey(path)
	if err != nil || !got.Equal(k) {
		t.Fatal(err)
	}
	dir := t.TempDir()
	rk, _ := rsa.GenerateKey(rand.Reader, 1024)
	der, _ := x509.MarshalPKCS8PrivateKey(rk)
	for name, content := range map[string][]byte{
		"not pem":   []byte("hello"),
		"not pkcs8": pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: []byte("junk")}),
		"rsa":       pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}),
	} {
		p := filepath.Join(dir, name)
		_ = os.WriteFile(p, content, 0o600)
		if _, err := loadKey(p); err == nil {
			t.Errorf("%s accepted", name)
		}
	}
	if _, err := loadKey(filepath.Join(dir, "none")); err == nil {
		t.Error("missing file accepted")
	}
}

func TestProviderToken(t *testing.T) {
	_, s, _ := newApp(t, configured(t))
	tok, err := s.providerToken()
	if err != nil {
		t.Fatal(err)
	}
	var claims jwt.MapClaims
	parsed, err := jwt.ParseWithClaims(tok, &claims, func(*jwt.Token) (any, error) { return &s.key.PublicKey, nil },
		jwt.WithValidMethods([]string{"ES256"}))
	if err != nil || parsed.Header["kid"] != "KID" || claims["iss"] != "TEAM" || claims["iat"] == nil {
		t.Fatalf("%v %v %v", err, parsed.Header, claims)
	}
	again, _ := s.providerToken()
	if again != tok {
		t.Fatal("token must be reused within 50 minutes")
	}
	s.issued = time.Now().Add(-51 * time.Minute)
	if fresh, _ := s.providerToken(); fresh == tok {
		t.Fatal("token must be refreshed after 50 minutes")
	}
}

func TestPayload(t *testing.T) {
	var p struct {
		APS struct {
			Alert struct{ Title, Body string }
			Sound string
		}
		URL  string
		Kind string
	}
	raw := payload(Note{Kind: Messages, Title: "Zak", Body: "hi \"there\"", URL: "waypoints://thread/1", ActorID: "secret-actor"})
	if err := json.Unmarshal(raw, &p); err != nil {
		t.Fatal(err)
	}
	if p.APS.Alert.Title != "Zak" || p.APS.Alert.Body != `hi "there"` || p.APS.Sound != "default" || p.URL != "waypoints://thread/1" || p.Kind != "messages" {
		t.Fatalf("%+v", p)
	}
	if strings.Contains(string(raw), "secret-actor") {
		t.Fatal("internal fields must not reach the device")
	}
}

func TestActivityKind(t *testing.T) {
	want := map[Kind]string{MeetsNearby: "meet_nearby", FriendRequests: "friend_request", Messages: "dm", Mentions: "mention",
		ConvoyInvites: "convoy_invite", MeetReminders: "meet_changed", "other": "other"}
	for k, v := range want {
		if activityKind(k) != v {
			t.Errorf("activityKind(%s) = %s", k, activityKind(k))
		}
	}
}

type roundTrip func(*http.Request) (*http.Response, error)

func (f roundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestDeliver(t *testing.T) {
	cases := []struct {
		name, env, reason string
		code              int
		host              string
		sent, failed      uint64
		deleteToken       bool
	}{
		{"ok production", "production", "", 200, "api.push.apple.com", 1, 0, false},
		{"ok sandbox", "sandbox", "", 200, "api.sandbox.push.apple.com", 1, 0, false},
		{"unregistered", "production", "Unregistered", 410, "api.push.apple.com", 0, 1, true},
		{"bad device token", "production", "BadDeviceToken", 400, "api.push.apple.com", 0, 1, true},
		{"wrong topic token", "production", "DeviceTokenNotForTopic", 400, "api.push.apple.com", 0, 1, true},
		{"our bug keeps the token", "production", "BadTopic", 400, "api.push.apple.com", 0, 1, false},
		{"server error keeps the token", "production", "InternalServerError", 500, "api.push.apple.com", 0, 1, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, s, logs := newApp(t, configured(t))
			s.client = &http.Client{Transport: roundTrip(func(r *http.Request) (*http.Response, error) {
				if r.URL.Host != tc.host || r.URL.Path != "/3/device/tok123" || r.Header.Get("apns-topic") != "app.waypoints.ios" ||
					r.Header.Get("apns-push-type") != "alert" || !strings.HasPrefix(r.Header.Get("authorization"), "bearer ") {
					t.Errorf("request %s %v", r.URL, r.Header)
				}
				body, _ := io.ReadAll(r.Body)
				if !strings.Contains(string(body), `"title":"T"`) {
					t.Errorf("body %s", body)
				}
				return &http.Response{StatusCode: tc.code, Body: io.NopCloser(strings.NewReader(`{"reason":"` + tc.reason + `"}`))}, nil
			})}
			s.deliver(context.Background(), "tok123", tc.env, Note{Kind: Messages, Title: "T", Body: "B"})
			if s.sent.Value() != tc.sent || s.failed.Value() != tc.failed {
				t.Fatalf("sent %d failed %d", s.sent.Value(), s.failed.Value())
			}
			if tc.failed > 0 && !strings.Contains(logs.String(), tc.reason) {
				t.Errorf("rejection not logged: %s", logs.String())
			}
		})
	}
	// A dead token is deleted; a database error doing so is logged.
	_, s, logs := newApp(t, func() app.Config { c := configured(t); c.DatabaseURL = deadDB; return c }())
	s.client = &http.Client{Transport: roundTrip(func(*http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 410, Body: io.NopCloser(strings.NewReader(`{"reason":"Unregistered"}`))}, nil
	})}
	s.deliver(context.Background(), "tok", "production", Note{})
	if !strings.Contains(logs.String(), "device token delete") {
		t.Errorf("logs: %s", logs.String())
	}

	// Transport failure and a token that cannot form a URL both count as failed.
	_, s, _ = newApp(t, configured(t))
	s.client = &http.Client{Transport: roundTrip(func(*http.Request) (*http.Response, error) { return nil, errors.New("offline") })}
	s.deliver(context.Background(), "tok", "production", Note{})
	s.deliver(context.Background(), "bad token\x7f", "production", Note{})
	if s.failed.Value() != 2 {
		t.Fatalf("failed %d", s.failed.Value())
	}
}

func TestSendWithoutDatabase(t *testing.T) {
	_, s, logs := newApp(t, configured(t))
	s.client = &http.Client{Transport: roundTrip(func(*http.Request) (*http.Response, error) {
		t.Error("nothing may be sent without a database")
		return nil, errors.New("no")
	})}
	s.Send(context.Background(), nil, Note{Kind: Messages})
	if logs.Len() != 0 {
		t.Fatalf("no recipients must be silent: %s", logs.String())
	}
	s.Send(context.Background(), []string{"u"}, Note{Kind: Messages, Title: "hi"})
	if !strings.Contains(logs.String(), "push (no database)") {
		t.Fatalf("logs: %s", logs.String())
	}
	s.MeetNearby(context.Background(), "h", "m", "t", 0, 0)
	s.MeetChanged(context.Background(), "m", "t", "b")
}

func TestSendDatabaseErrorsFailClosed(t *testing.T) {
	cfg := configured(t)
	cfg.DatabaseURL = deadDB
	_, s, logs := newApp(t, cfg)
	s.client = &http.Client{Transport: roundTrip(func(*http.Request) (*http.Response, error) {
		t.Error("a failed activity insert must not push")
		return nil, errors.New("no")
	})}
	ctx := context.Background()
	s.Send(ctx, []string{"00000000-0000-4000-8000-000000000001"}, Note{Kind: Messages})
	if !strings.Contains(logs.String(), "activity insert") {
		t.Errorf("logs: %s", logs.String())
	}
	s.Send(ctx, []string{"00000000-0000-4000-8000-000000000001"}, Note{Kind: Messages, Recorded: true})
	if !strings.Contains(logs.String(), "push query") {
		t.Errorf("logs: %s", logs.String())
	}
	s.MeetNearby(ctx, "h", "m", "t", 0, 0)
	s.MeetChanged(ctx, "m", "t", "b")
	if got := s.underDailyCap(ctx, s.store.Pool(), []string{"a"}); got != nil {
		t.Errorf("a failed cap count must send nothing, got %v", got)
	}
	if got := s.underDailyCap(ctx, nil, nil); got != nil {
		t.Errorf("no ids: %v", got)
	}
	for _, want := range []string{"meets nearby query", "meet rsvps query", "meets nearby cap"} {
		if !strings.Contains(logs.String(), want) {
			t.Errorf("missing %q: %s", want, logs.String())
		}
	}
}

func TestHandleNotify(t *testing.T) {
	cfg := configured(t)
	_, s, _ := newApp(t, cfg)

	call := func(secret, body string) int {
		r := httptest.NewRequest("POST", "/internal/notify", strings.NewReader(body))
		if secret != "" {
			r.Header.Set("X-Waypoints-Secret", secret)
		}
		w := httptest.NewRecorder()
		s.handleNotify(w, r)
		return w.Code
	}
	ok := `{"kind":"dm","recipient_id":"u2","actor_id":"u1","ref_id":"t1","preview":"hi"}`
	if call("", ok) != 403 || call("wrong", ok) != 403 {
		t.Fatal("secret required")
	}
	if call("shh", "{") != 400 || call("shh", `{"kind":"marketing"}`) != 400 {
		t.Fatal("bad body / kind")
	}
	for _, kind := range []string{"dm", "mention", "friend_request", "convoy_invite"} {
		if c := call("shh", `{"kind":"`+kind+`","recipients":["u2","u3"],"actor_id":"u1","ref_id":"r"}`); c != 202 {
			t.Errorf("%s = %d", kind, c)
		}
	}
	if c := call("shh", `{"kind":"dm","recipient_id":"u2","preview":"`+strings.Repeat("x", 17<<10)+`"}`); c != 400 {
		t.Errorf("oversized = %d", c)
	}

	// Without an internal secret the endpoint is closed.
	_, s2, _ := newApp(t, app.Config{})
	r := httptest.NewRequest("POST", "/internal/notify", strings.NewReader(ok))
	r.Header.Set("X-Waypoints-Secret", "")
	w := httptest.NewRecorder()
	s2.handleNotify(w, r)
	if w.Code != 403 {
		t.Fatalf("no secret configured = %d", w.Code)
	}
}

func TestNoteFor(t *testing.T) {
	cases := []struct {
		kind, name string
		want       Note
	}{
		{"dm", "Zak", Note{Kind: Messages, Title: "Zak", Body: "hi", URL: "waypoints://thread/r"}},
		{"mention", "Zak", Note{Kind: Mentions, Title: "Zak mentioned you", Body: "hi", URL: "waypoints://channel/r"}},
		{"friend_request", "Zak", Note{Kind: FriendRequests, Title: "Friend request", Body: "Zak wants to be friends.", URL: "waypoints://profile/a"}},
		{"convoy_invite", "Someone", Note{Kind: ConvoyInvites, Title: "Convoy invite", Body: "Someone invited you to a convoy.", URL: "waypoints://convoy/r"}},
	}
	for _, tc := range cases {
		got, ok := noteFor(notifyBody{Kind: tc.kind, ActorID: "a", RefID: "r", Preview: "hi"}, tc.name)
		if !ok || got != tc.want {
			t.Errorf("%s: %+v", tc.kind, got)
		}
	}
	if _, ok := noteFor(notifyBody{Kind: "x"}, "n"); ok {
		t.Error("unknown kind")
	}
}
