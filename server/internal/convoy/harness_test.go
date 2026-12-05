package convoy

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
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
	"waypoints/server/internal/store"
	"waypoints/server/internal/wire"
	"waypoints/server/internal/ws"
)

const testSecret = "convoy-test-secret"

// sharedBus is one in-process bus that two nodes share while claiming to be
// remote, so both run their multi-node (NATS) code paths.
type sharedBus struct{ *bus.InProc }

func (sharedBus) Local() bool { return false }

type node struct {
	a     *app.App
	s     *Service
	ws    *ws.Server
	store *store.Store
	url   string
}

// newNode runs a real gateway (in-memory store) with the convoy service. b is
// nil for single-node mode.
func newNode(t *testing.T, name string, b bus.Bus) *node {
	t.Helper()
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", testSecret)
	a := app.New(app.Config{Env: "dev", Node: name, Addr: "127.0.0.1:0", MetricsAddr: "127.0.0.1:0",
		ShutdownTimeout: 2 * time.Second, LogLevel: slog.LevelError + 4})
	store.Register(a)
	if b != nil {
		app.Provide(a, b)
	} else {
		bus.Register(a)
	}
	auth.Register(a)
	privacy.Register(a)
	hub.Register(a)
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
	return &node{a: a, s: app.MustLookup[*Service](a), ws: app.MustLookup[*ws.Server](a),
		store: app.MustLookup[*store.Store](a), url: srv.URL}
}

var userSeq atomic.Int64

// newUser returns a user id unique to the test binary: the package-level rate
// limiters key on it.
func newUser() string { return fmt.Sprintf("user-%d-%d", time.Now().UnixNano(), userSeq.Add(1)) }

func token(user string) string {
	s, err := jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.RegisteredClaims{Subject: user,
		ExpiresAt: jwt.NewNumericDate(time.Now().Add(time.Hour))}).SignedString([]byte(testSecret))
	if err != nil {
		panic(err)
	}
	return s
}

func (n *node) uid(t *testing.T, user string) uint64 {
	t.Helper()
	p, err := n.store.Profile(context.Background(), user)
	if err != nil {
		t.Fatal(err)
	}
	return p.UID
}

// do sends an authenticated request; body is JSON-encoded unless it is a string.
func (n *node) do(t *testing.T, method, path, user string, body any) (int, []byte) {
	t.Helper()
	var rd io.Reader
	switch b := body.(type) {
	case nil:
	case string:
		rd = strings.NewReader(b)
	default:
		raw, err := json.Marshal(b)
		if err != nil {
			t.Fatal(err)
		}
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
	return res.StatusCode, out
}

type created struct {
	ID       string `json:"id"`
	JoinCode string `json:"join_code"`
}

func (n *node) create(t *testing.T, leader string, body any) created {
	t.Helper()
	if body == nil {
		body = map[string]any{"name": "Route 206 run"}
	}
	code, raw := n.do(t, http.MethodPost, "/v1/convoys", leader, body)
	if code != http.StatusCreated {
		t.Fatalf("create: %d %s", code, raw)
	}
	var c created
	if err := json.Unmarshal(raw, &c); err != nil {
		t.Fatal(err)
	}
	return c
}

func (n *node) join(t *testing.T, user, code string) {
	t.Helper()
	if st, raw := n.do(t, http.MethodPost, "/v1/convoys/join", user, map[string]string{"join_code": code}); st != http.StatusOK {
		t.Fatalf("join: %d %s", st, raw)
	}
}

// voiceRec records VoiceRooms calls, which the service makes on goroutines.
type voiceRec struct {
	mu    sync.Mutex
	left  []string
	ended []string
}

func (v *voiceRec) ConvoyLeft(id string, uid uint64) {
	v.mu.Lock()
	defer v.mu.Unlock()
	v.left = append(v.left, fmt.Sprintf("%s/%d", id, uid))
}

func (v *voiceRec) ConvoyEnded(id string) {
	v.mu.Lock()
	defer v.mu.Unlock()
	v.ended = append(v.ended, id)
}

func (v *voiceRec) wait(t *testing.T, left, ended []string) {
	t.Helper()
	eventually(t, func() bool {
		v.mu.Lock()
		defer v.mu.Unlock()
		return fmt.Sprint(v.left) == fmt.Sprint(left) && fmt.Sprint(v.ended) == fmt.Sprint(ended)
	}, func() string {
		v.mu.Lock()
		defer v.mu.Unlock()
		return fmt.Sprintf("voice left=%v ended=%v, want left=%v ended=%v", v.left, v.ended, left, ended)
	})
}

func eventually(t *testing.T, ok func() bool, msg func() string) {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for !ok() {
		if time.Now().After(deadline) {
			t.Fatal(msg())
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// client is a realtime socket that records every frame it receives.
type client struct {
	ws  *websocket.Conn
	uid uint64

	mu     sync.Mutex
	frames []*wire.ServerFrame
}

func (n *node) connect(t *testing.T, user string) *client {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	c, _, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(n.url, "http")+"/v1/rt", nil)
	if err != nil {
		t.Fatal(err)
	}
	c.SetReadLimit(1 << 20)
	cl := &client{ws: c}
	cl.send(t, &wire.ClientFrame{Body: &wire.ClientFrame_Hello{Hello: &wire.Hello{AccessToken: token(user), Protocol: ws.Protocol}}})
	for cl.uid == 0 {
		_, data, err := c.Read(ctx)
		if err != nil {
			t.Fatalf("welcome: %v", err)
		}
		var f wire.ServerFrame
		if err := proto.Unmarshal(data, &f); err != nil {
			t.Fatal(err)
		}
		if w := f.GetWelcome(); w != nil {
			cl.uid = w.Uid
		}
	}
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
	t.Cleanup(func() { c.CloseNow() })
	return cl
}

func (c *client) send(t *testing.T, f *wire.ClientFrame) {
	t.Helper()
	b, _ := proto.Marshal(f)
	if err := c.ws.Write(context.Background(), websocket.MessageBinary, b); err != nil {
		t.Fatal(err)
	}
}

func (c *client) joinConvoy(t *testing.T, id string) {
	c.send(t, &wire.ClientFrame{Body: &wire.ClientFrame_JoinConvoy{JoinConvoy: &wire.JoinConvoy{ConvoyId: id}}})
}

// waitFrame waits for a frame matching pred and returns it.
func (c *client) waitFrame(t *testing.T, what string, pred func(*wire.ServerFrame) bool) *wire.ServerFrame {
	t.Helper()
	var hit *wire.ServerFrame
	eventually(t, func() bool {
		c.mu.Lock()
		defer c.mu.Unlock()
		for _, f := range c.frames {
			if pred(f) {
				hit = f
				return true
			}
		}
		return false
	}, func() string { return "no frame: " + what })
	return hit
}

// count reports how many received frames match pred.
func (c *client) count(pred func(*wire.ServerFrame) bool) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	n := 0
	for _, f := range c.frames {
		if pred(f) {
			n++
		}
	}
	return n
}

func convoyFrame(pred func(*wire.ConvoyState) bool) func(*wire.ServerFrame) bool {
	return func(f *wire.ServerFrame) bool { cs := f.GetConvoy(); return cs != nil && pred(cs) }
}

func updateFrom(uid uint64) func(*wire.ServerFrame) bool {
	return func(f *wire.ServerFrame) bool {
		for _, u := range f.GetBatch().GetUpdates() {
			if u.Uid == uid {
				return true
			}
		}
		return false
	}
}
