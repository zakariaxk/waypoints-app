package app

import (
	"bufio"
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func testApp(env string) *App {
	return New(Config{Env: env, Addr: "127.0.0.1:0", MetricsAddr: "127.0.0.1:0", LogFormat: "json",
		LogLevel: 12, ShutdownTimeout: 2 * time.Second})
}

func TestLimiter(t *testing.T) {
	l := NewLimiter(2, 50*time.Millisecond)
	if !l.Allow("a") || !l.Allow("a") {
		t.Fatal("first two must pass")
	}
	if l.Allow("a") {
		t.Fatal("third within the window must fail")
	}
	if !l.Allow("b") {
		t.Fatal("keys are independent")
	}
	time.Sleep(60 * time.Millisecond)
	if !l.Allow("a") {
		t.Fatal("window must slide")
	}

	// A rejected call does not consume a slot.
	l = NewLimiter(1, time.Hour)
	l.Allow("x")
	for range 5 {
		l.Allow("x")
	}
	if n := len(l.hits["x"]); n != 1 {
		t.Fatalf("rejections recorded: %d hits", n)
	}

	// The sweep evicts keys idle past the window and keeps live ones.
	l = NewLimiter(5, time.Minute)
	now := time.Now()
	l.hits["old"] = []time.Time{now.Add(-2 * time.Minute)}
	l.hits["empty"] = nil
	l.hits["live"] = []time.Time{now}
	l.sweep(now)
	if _, ok := l.hits["old"]; ok {
		t.Error("idle key kept")
	}
	if _, ok := l.hits["empty"]; ok {
		t.Error("empty key kept")
	}
	if _, ok := l.hits["live"]; !ok {
		t.Error("live key evicted")
	}
	l.lastSweep = now.Add(-2 * time.Minute)
	l.hits["old"] = []time.Time{now.Add(-2 * time.Minute)}
	l.Allow("other")
	if _, ok := l.hits["old"]; ok {
		t.Error("Allow must sweep once a minute")
	}
}

func TestClientIP(t *testing.T) {
	cases := []struct{ xff, remote, want string }{
		{"", "10.0.0.1:5555", "10.0.0.1"},
		{"1.1.1.1", "10.0.0.1:5555", "1.1.1.1"},
		{"6.6.6.6, 1.1.1.1", "10.0.0.1:5555", "1.1.1.1"},
		{"6.6.6.6, ", "10.0.0.1:5555", "10.0.0.1"},
		{"", "no-port", "no-port"},
	}
	for _, tc := range cases {
		r := httptest.NewRequest("GET", "/", nil)
		r.RemoteAddr = tc.remote
		if tc.xff != "" {
			r.Header.Set("X-Forwarded-For", tc.xff)
		}
		if got := ClientIP(r); got != tc.want {
			t.Errorf("ClientIP(xff=%q, remote=%q) = %q, want %q", tc.xff, tc.remote, got, tc.want)
		}
	}
}

func get(h http.Handler, path string) *httptest.ResponseRecorder {
	w := httptest.NewRecorder()
	h.ServeHTTP(w, httptest.NewRequest("GET", path, nil))
	return w
}

func TestHealthz(t *testing.T) {
	a := testApp("dev")
	w := get(a.Mux, "/healthz")
	if w.Code != 200 || w.Body.String() != "ok\n" {
		t.Fatalf("%d %q", w.Code, w.Body)
	}
	a.draining.Store(true)
	if w := get(a.Mux, "/healthz"); w.Code != 503 || !a.Draining() {
		t.Fatalf("draining healthz = %d", w.Code)
	}
}

func TestPublicHandlerLimitsAndRecovery(t *testing.T) {
	a := testApp("prod")
	a.Mux.HandleFunc("GET /v1/x", func(w http.ResponseWriter, _ *http.Request) {})
	a.Mux.HandleFunc("GET /internal/x", func(w http.ResponseWriter, _ *http.Request) {})
	a.Mux.HandleFunc("GET /v1/rt", func(w http.ResponseWriter, _ *http.Request) {})
	a.Mux.HandleFunc("GET /dev/x", func(w http.ResponseWriter, _ *http.Request) {})
	a.Mux.HandleFunc("GET /boom", func(http.ResponseWriter, *http.Request) { panic("boom") })
	a.Mux.HandleFunc("GET /fail", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(502) })
	h := a.publicHandler()

	count := func(path string) int {
		for i := range 2000 {
			if get(h, path).Code == http.StatusTooManyRequests {
				return i
			}
		}
		return -1
	}
	if n := count("/internal/x"); n != 300 {
		t.Errorf("/internal/ allowed %d, want 300", n)
	}
	if n := count("/v1/x"); n != 1200 {
		t.Errorf("/v1/ allowed %d, want 1200", n)
	}
	for _, p := range []string{"/healthz", "/v1/rt", "/dev/x"} {
		if code := get(h, p).Code; code == http.StatusTooManyRequests {
			t.Errorf("%s must be exempt, got 429", p)
		}
	}
	fresh := func(path string) int {
		w := httptest.NewRecorder()
		r := httptest.NewRequest("GET", path, nil)
		r.Header.Set("X-Forwarded-For", "9.9.9.9")
		h.ServeHTTP(w, r)
		return w.Code
	}
	if code := fresh("/boom"); code != 500 {
		t.Errorf("panic -> %d", code)
	}
	if code := fresh("/fail"); code != 502 {
		t.Errorf("fail -> %d", code)
	}
	var metrics strings.Builder
	w := get(a.DebugMux, "/metrics")
	metrics.WriteString(w.Body.String())
	for _, want := range []string{"http_rate_limited_total 2", "http_panics_total 1", "http_5xx_total 1"} {
		if !strings.Contains(metrics.String(), want) {
			t.Errorf("metrics missing %q", want)
		}
	}
}

func TestPublicHandlerBenchSkipsIPLimits(t *testing.T) {
	a := testApp("bench")
	a.Mux.HandleFunc("GET /v1/x", func(w http.ResponseWriter, _ *http.Request) {})
	h := a.publicHandler()
	for range 1300 {
		if get(h, "/v1/x").Code != 200 {
			t.Fatal("bench must not rate limit")
		}
	}
}

type hijackRecorder struct {
	*httptest.ResponseRecorder
	hijacked, flushed bool
}

func (h *hijackRecorder) Hijack() (net.Conn, *bufio.ReadWriter, error) {
	h.hijacked = true
	return nil, nil, nil
}
func (h *hijackRecorder) Flush() { h.flushed = true }

func TestStatusWriter(t *testing.T) {
	rec := &hijackRecorder{ResponseRecorder: httptest.NewRecorder()}
	sw := &statusWriter{ResponseWriter: rec, code: 200}
	sw.WriteHeader(418)
	if sw.code != 418 || rec.Code != 418 {
		t.Fatal("code not captured")
	}
	if _, _, err := sw.Hijack(); err != nil || !rec.hijacked {
		t.Fatal("hijack not forwarded")
	}
	sw.Flush()
	if !rec.flushed {
		t.Fatal("flush not forwarded")
	}
	if sw.Unwrap() != rec {
		t.Fatal("unwrap")
	}
	plain := &statusWriter{ResponseWriter: struct{ http.ResponseWriter }{httptest.NewRecorder()}}
	if _, _, err := plain.Hijack(); err == nil {
		t.Fatal("hijack on a non-hijacker must fail")
	}
	plain.Flush() // no panic
}

type svc struct{ n int }

func TestServiceRegistry(t *testing.T) {
	a := testApp("dev")
	if _, ok := Lookup[*svc](a); ok {
		t.Fatal("lookup before provide")
	}
	Provide(a, &svc{n: 1})
	if v := MustLookup[*svc](a); v.n != 1 {
		t.Fatal("wrong value")
	}
	mustPanic(t, "provided twice", func() { Provide(a, &svc{}) })
	mustPanic(t, "not provided", func() { MustLookup[int](a) })
}

func mustPanic(t *testing.T, want string, f func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil || !strings.Contains(r.(string), want) {
			t.Fatalf("panic = %v, want %q", r, want)
		}
	}()
	f()
}

func TestRunLifecycle(t *testing.T) {
	a := testApp("dev")
	var order []string
	add := func(s string) { order = append(order, s) }
	a.OnStart("one", func(context.Context) error { add("start1"); return nil })
	a.OnStart("two", func(context.Context) error { add("start2"); return nil })
	a.OnStop("one", func(context.Context) error { add("stop1"); return nil })
	a.OnStop("two", func(context.Context) error { add("stop2"); return errors.New("stop failed") })
	var taskDone atomic.Bool
	started := make(chan struct{})
	a.Go("task", func(ctx context.Context) { close(started); <-ctx.Done(); taskDone.Store(true) })
	a.Go("panicky", func(context.Context) { panic("task boom") })

	ctx, cancel := context.WithCancel(context.Background())
	errc := make(chan error, 1)
	go func() { errc <- a.Run(ctx) }()
	<-started
	mustPanic(t, "after Run", func() { a.Go("late", func(context.Context) {}) })
	mustPanic(t, "after Run", func() { a.OnStart("late", nil) })
	mustPanic(t, "after Run", func() { a.OnStop("late", nil) })
	cancel()
	err := <-errc
	if err == nil || !strings.Contains(err.Error(), "stop two: stop failed") {
		t.Fatalf("Run = %v", err)
	}
	if got := strings.Join(order, ","); got != "start1,start2,stop2,stop1" {
		t.Fatalf("order = %s", got)
	}
	if !taskDone.Load() || !a.Draining() {
		t.Fatal("task not cancelled or not draining")
	}
	select {
	case <-a.Done():
	default:
		t.Fatal("Done not closed")
	}
	mustPanic(t, "after Run", func() { a.Run(context.Background()) })
}

func TestRunServes(t *testing.T) {
	a := testApp("dev")
	addr := make(chan string, 1)
	a.Mux.HandleFunc("GET /v1/ping", func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "pong") })
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	// Bind a fixed free port so the test knows where to connect.
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	a.Config.Addr = ln.Addr().String()
	ln.Close()
	a.OnStart("addr", func(context.Context) error { addr <- a.Config.Addr; return nil })
	errc := make(chan error, 1)
	go func() { errc <- a.Run(ctx) }()
	resp, err := http.Get("http://" + <-addr + "/v1/ping")
	if err != nil {
		t.Fatal(err)
	}
	b, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(b) != "pong" {
		t.Fatalf("body %q", b)
	}
	cancel()
	if err := <-errc; err != nil {
		t.Fatal(err)
	}
}

func TestRunStartFailure(t *testing.T) {
	a := testApp("dev")
	stopped := false
	a.OnStart("bad", func(context.Context) error { return errors.New("nope") })
	a.OnStop("s", func(context.Context) error { stopped = true; return nil })
	err := a.Run(context.Background())
	if err == nil || err.Error() != "start bad: nope" {
		t.Fatalf("Run = %v", err)
	}
	if stopped {
		t.Fatal("stop hooks must not run after a failed start")
	}
}

func TestRunListenFailure(t *testing.T) {
	a := testApp("dev")
	a.Config.Addr = "256.0.0.1:1"
	if err := a.Run(context.Background()); err == nil || !strings.Contains(err.Error(), "listen 256.0.0.1:1") {
		t.Fatalf("Run = %v", err)
	}
	a = testApp("dev")
	a.Config.MetricsAddr = "256.0.0.1:1"
	if err := a.Run(context.Background()); err == nil || !strings.Contains(err.Error(), "listen 256.0.0.1:1") {
		t.Fatalf("Run = %v", err)
	}
}

func TestShutdownDeadline(t *testing.T) {
	a := testApp("dev")
	a.Config.ShutdownTimeout = 50 * time.Millisecond
	release := make(chan struct{})
	defer close(release)
	started := make(chan struct{})
	a.Go("stuck", func(context.Context) { close(started); <-release })
	ctx, cancel := context.WithCancel(context.Background())
	errc := make(chan error, 1)
	go func() { errc <- a.Run(ctx) }()
	<-started
	cancel()
	if err := <-errc; err == nil || !strings.Contains(err.Error(), "did not finish") {
		t.Fatalf("Run = %v", err)
	}
}

func TestNewTextLogger(t *testing.T) {
	a := New(Config{LogFormat: "text"})
	if a.Log == nil {
		t.Fatal("no logger")
	}
}
