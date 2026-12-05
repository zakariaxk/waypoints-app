package api

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"waypoints/server/internal/app"
	"waypoints/server/internal/auth"
	"waypoints/server/internal/bus"
	"waypoints/server/internal/hub"
	"waypoints/server/internal/privacy"
	"waypoints/server/internal/push"
	"waypoints/server/internal/store"
	"waypoints/server/internal/ws"
)

const devSecret = "api-test-secret"

// deadDB points the store at a closed port: Pool() is non-nil and every query
// fails fast, which exercises the database error paths without a database.
const deadDB = "postgres://u:p@127.0.0.1:1/db?connect_timeout=1"

// newApp wires the packages api depends on, in cmd/gateway order. It never
// calls Run, so the store keeps whatever backend Register chose.
func newApp(t *testing.T, dbURL string) *app.App {
	t.Helper()
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", devSecret)
	a := app.New(app.Config{Env: "dev", DatabaseURL: dbURL, Addr: "127.0.0.1:0", MetricsAddr: "127.0.0.1:0",
		LogLevel: 12, ShutdownTimeout: time.Second})
	for _, r := range []func(*app.App){store.Register, bus.Register, auth.Register, privacy.Register, hub.Register,
		push.Register, ws.Register, Register} {
		r(a)
	}
	t.Cleanup(func() {
		if p := app.MustLookup[*store.Store](a).Pool(); p != nil {
			p.Close()
		}
	})
	return a
}

func token(t *testing.T, sub string) string {
	t.Helper()
	s, err := jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.RegisteredClaims{Subject: sub,
		ExpiresAt: jwt.NewNumericDate(time.Now().Add(time.Hour))}).SignedString([]byte(devSecret))
	if err != nil {
		t.Fatal(err)
	}
	return s
}

var userSeq int

// newUser returns a fresh uuid subject, so the shared per-user limiters
// never leak between tests.
func newUser() string {
	userSeq++
	return "00000000-0000-4000-8000-" + strings.Repeat("0", 12-len(itoa(userSeq))) + itoa(userSeq)
}

func itoa(n int) string {
	b, _ := json.Marshal(n)
	return string(b)
}

type resp struct {
	code int
	body string
}

func (r resp) errMsg(t *testing.T) string {
	t.Helper()
	var e struct{ Error string }
	if err := json.Unmarshal([]byte(r.body), &e); err != nil {
		t.Fatalf("body %q is not {\"error\"}: %v", r.body, err)
	}
	return e.Error
}

func do(t *testing.T, a *app.App, method, path, user, body string) resp {
	t.Helper()
	var rd io.Reader
	if body != "" {
		rd = strings.NewReader(body)
	}
	r := httptest.NewRequest(method, path, rd)
	if user != "" {
		r.Header.Set("Authorization", "Bearer "+token(t, user))
	}
	w := httptest.NewRecorder()
	a.Mux.ServeHTTP(w, r)
	if w.Code != http.StatusNoContent && w.Code != http.StatusNotFound && w.Header().Get("Content-Type") != "application/json" {
		t.Fatalf("%s %s: content type %q (code %d, body %q)", method, path, w.Header().Get("Content-Type"), w.Code, w.Body)
	}
	return resp{w.Code, w.Body.String()}
}

// expect checks the status and, for errors, the {"error": msg} body.
func expect(t *testing.T, got resp, code int, msg string) {
	t.Helper()
	if got.code != code {
		t.Fatalf("code %d (%s), want %d", got.code, got.body, code)
	}
	if msg != "" {
		if m := got.errMsg(t); m != msg {
			t.Fatalf("error %q, want %q", m, msg)
		}
	}
}
