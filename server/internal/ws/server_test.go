package ws

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"strings"
	"sync"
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
)

const secret = "test-secret"

// httpc holds no idle connections, which would hold up the gateway's graceful shutdown.
var httpc = &http.Client{Transport: &http.Transport{DisableKeepAlives: true}}

// Times Square, and a viewport of a few hundred metres around it.
const (
	lat0 int32 = 407580000
	lng0 int32 = -739855000
	span int32 = 30000
)

type gw struct {
	t    *testing.T
	base string
	a    *app.App
	s    *Server
}

func freeAddr(t *testing.T) string {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	return ln.Addr().String()
}

// start runs a real gateway (memory store, in-process bus, live shards) on loopback.
func start(t *testing.T) *gw {
	t.Helper()
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", secret)
	*tickFlag = 20 * time.Millisecond
	addr := freeAddr(t)
	a := app.New(app.Config{Env: "dev", Node: "t", Addr: addr, MetricsAddr: freeAddr(t), ShutdownTimeout: 3 * time.Second, LogLevel: 12})
	for _, r := range []func(*app.App){store.Register, bus.Register, auth.Register, privacy.Register, hub.Register, Register} {
		r(a)
	}
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- a.Run(ctx) }()
	g := &gw{t: t, base: "http://" + addr, a: a, s: app.MustLookup[*Server](a)}
	t.Cleanup(func() {
		cancel()
		if err := <-done; err != nil {
			t.Errorf("gateway shutdown: %v", err)
		}
	})
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		if r, err := httpc.Get(g.base + "/healthz"); err == nil {
			r.Body.Close()
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("gateway did not start")
		}
	}
	return g
}

func token(user string, ttl time.Duration) string {
	s, _ := jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.RegisteredClaims{
		Subject: user, ExpiresAt: jwt.NewNumericDate(time.Now().Add(ttl)),
	}).SignedString([]byte(secret))
	return s
}

func (g *gw) post(path string, body any, user string) {
	g.t.Helper()
	b, _ := json.Marshal(body)
	method := http.MethodPost
	if path == "/v1/privacy" {
		method = http.MethodPut
	}
	req, _ := http.NewRequest(method, g.base+path, bytes.NewReader(b))
	req.Header.Set("Content-Type", "application/json")
	if user != "" {
		req.Header.Set("Authorization", "Bearer "+token(user, time.Hour))
	}
	r, err := httpc.Do(req)
	if err != nil {
		g.t.Fatal(err)
	}
	r.Body.Close()
	if r.StatusCode >= 300 {
		g.t.Fatalf("%s %s: %d", method, path, r.StatusCode)
	}
}

func (g *gw) friends(a, b string)                      { g.post("/dev/friends", map[string]string{"a": a, "b": b}, "") }
func (g *gw) privacy(user string, body map[string]any) { g.post("/v1/privacy", body, user) }

type client struct {
	t      *testing.T
	ws     *websocket.Conn
	uid    uint64
	frames chan *wire.ServerFrame
	closed chan error // the read error that ended the reader
}

func (g *gw) dialRaw() *websocket.Conn {
	g.t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	c, _, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(g.base, "http")+"/v1/rt", nil)
	if err != nil {
		g.t.Fatal(err)
	}
	g.t.Cleanup(func() { c.CloseNow() })
	return c
}

func send(t *testing.T, c *websocket.Conn, f *wire.ClientFrame) {
	t.Helper()
	b, _ := proto.Marshal(f)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := c.Write(ctx, websocket.MessageBinary, b); err != nil {
		t.Fatal(err)
	}
}

func hello(user string) *wire.ClientFrame {
	return &wire.ClientFrame{Body: &wire.ClientFrame_Hello{Hello: &wire.Hello{AccessToken: token(user, time.Hour), Protocol: Protocol}}}
}

func readFrame(c *websocket.Conn, d time.Duration) (*wire.ServerFrame, error) {
	ctx, cancel := context.WithTimeout(context.Background(), d)
	defer cancel()
	_, b, err := c.Read(ctx)
	if err != nil {
		return nil, err
	}
	var f wire.ServerFrame
	return &f, proto.Unmarshal(b, &f)
}

// connect says hello, waits for Welcome, and starts a reader.
func (g *gw) connect(user string) *client {
	g.t.Helper()
	ws := g.dialRaw()
	send(g.t, ws, hello(user))
	f, err := readFrame(ws, 5*time.Second)
	if err != nil || f.GetWelcome() == nil {
		g.t.Fatalf("%s: no welcome: %v %v", user, f, err)
	}
	c := &client{t: g.t, ws: ws, uid: f.GetWelcome().Uid, frames: make(chan *wire.ServerFrame, 4096), closed: make(chan error, 1)}
	go func() {
		for {
			_, b, err := ws.Read(context.Background())
			if err != nil {
				c.closed <- err
				return
			}
			var f wire.ServerFrame
			if proto.Unmarshal(b, &f) == nil {
				c.frames <- &f
			}
		}
	}()
	return c
}

func (c *client) send(f *wire.ClientFrame) { c.t.Helper(); send(c.t, c.ws, f) }

func (c *client) locate(lat, lng int32) {
	c.send(&wire.ClientFrame{Body: &wire.ClientFrame_Location{Location: &wire.LocationUpdate{LatE7: lat, LngE7: lng, HeadingDeg: 90, ClientMs: 5}}})
}

func (c *client) viewport(lat, lng int32) {
	c.send(&wire.ClientFrame{Body: &wire.ClientFrame_Viewport{Viewport: &wire.SetViewport{
		MinLatE7: lat - span, MinLngE7: lng - span, MaxLatE7: lat + span, MaxLngE7: lng + span}}})
}

// next waits for a frame matching ok.
func (c *client) next(what string, ok func(*wire.ServerFrame) bool) *wire.ServerFrame {
	c.t.Helper()
	timeout := time.After(5 * time.Second)
	for {
		select {
		case f := <-c.frames:
			if ok(f) {
				return f
			}
		case err := <-c.closed:
			c.closed <- err // the reader exits after its last frame: drain those first
			select {
			case f := <-c.frames:
				if ok(f) {
					return f
				}
				continue
			default:
			}
			c.t.Fatalf("closed waiting for %s: %v", what, err)
		case <-timeout:
			c.t.Fatalf("timed out waiting for %s", what)
		}
	}
}

func (c *client) update(uid uint64) *wire.EntityUpdate {
	c.t.Helper()
	var out *wire.EntityUpdate
	c.next(fmt.Sprintf("update of %d", uid), func(f *wire.ServerFrame) bool {
		for _, u := range f.GetBatch().GetUpdates() {
			if u.Uid == uid {
				out = u
				return true
			}
		}
		return false
	})
	return out
}

func (c *client) gone(uid uint64) {
	c.t.Helper()
	c.next(fmt.Sprintf("gone of %d", uid), func(f *wire.ServerFrame) bool {
		for _, g := range f.GetBatch().GetGone() {
			if g == uid {
				return true
			}
		}
		return false
	})
}

// quiet asserts no update of uid arrives for d.
func (c *client) quiet(uid uint64, d time.Duration) {
	c.t.Helper()
	timeout := time.After(d)
	for {
		select {
		case f := <-c.frames:
			for _, u := range f.GetBatch().GetUpdates() {
				if u.Uid == uid {
					c.t.Fatalf("unexpected update of %d: %v", uid, u)
				}
			}
		case <-timeout:
			return
		}
	}
}

func (c *client) closeCode() websocket.StatusCode {
	c.t.Helper()
	select {
	case err := <-c.closed:
		return websocket.CloseStatus(err)
	case <-time.After(10 * time.Second):
		c.t.Fatal("not closed")
	}
	return 0
}

func step() { time.Sleep(minInterval + 50*time.Millisecond) }

func TestFanOutOnlyToPermittedViewers(t *testing.T) {
	g := start(t)
	g.post("/dev/profile", map[string]any{"user_id": "ann", "display_name": "Ann", "car_label": "Miata"}, "")
	g.friends("ann", "bob")
	ann, bob, eve := g.connect("ann"), g.connect("bob"), g.connect("eve")
	eve.viewport(lat0, lng0)
	bob.viewport(lat0, lng0)
	ann.locate(lat0, lng0)

	u := bob.update(ann.uid)
	if u.Tier != wire.Tier_PRECISE || u.LatE7 != lat0 || u.LngE7 != lng0 || u.HeadingDeg != 90 || u.OriginMs != 0 {
		t.Fatalf("friend update %v", u)
	}
	if u.Info.GetRelation() != wire.Relation_FRIEND || u.Info.GetDisplayName() != "Ann" || u.Info.GetCarLabel() != "Miata" {
		t.Fatalf("friend info %v", u.Info)
	}
	eve.quiet(ann.uid, 300*time.Millisecond) // nearby defaults to hidden

	// Nearby approximate: the stranger sees an unnamed, approximate marker.
	g.privacy("ann", map[string]any{"nearby_level": "approx"})
	step()
	ann.locate(lat0, lng0)
	n := eve.update(ann.uid)
	if n.Tier != wire.Tier_APPROX || n.HeadingDeg != 360 || n.LatE7 == lat0 || n.Info.GetRelation() != wire.Relation_NEARBY || n.Info.GetDisplayName() != "" || n.Info.GetCarLabel() != "" {
		t.Fatalf("nearby update %v", n)
	}
	// The friend in the same viewport keeps the precise form.
	if u := bob.update(ann.uid); u.Tier != wire.Tier_PRECISE {
		t.Fatalf("friend downgraded by the nearby duplicate: %v", u)
	}
	ann.quiet(ann.uid, 200*time.Millisecond) // never yourself
}

func TestGhostAndHomeZone(t *testing.T) {
	g := start(t)
	g.friends("ann", "bob")
	ann, bob := g.connect("ann"), g.connect("bob")
	ann.locate(lat0, lng0)
	bob.update(ann.uid)

	g.privacy("ann", map[string]any{"ghost_until": time.Now().Add(time.Hour).Format(time.RFC3339)})
	bob.gone(ann.uid)
	step()
	ann.locate(lat0, lng0)
	bob.quiet(ann.uid, 300*time.Millisecond)

	g.privacy("ann", map[string]any{"ghost_until": nil})
	step()
	ann.locate(lat0, lng0)
	if u := bob.update(ann.uid); u.Tier != wire.Tier_PRECISE {
		t.Fatalf("after ghost: %v", u)
	}

	// Inside a home zone friends get at most the approximate form, and leaving it never
	// surfaces a fix taken inside.
	ann.send(&wire.ClientFrame{Body: &wire.ClientFrame_HomeZones{HomeZones: &wire.SetHomeZones{Zones: []*wire.Zone{{LatE7: lat0, LngE7: lng0, RadiusM: 200}}}}})
	step()
	ann.locate(lat0+10, lng0)
	if u := bob.update(ann.uid); u.Tier != wire.Tier_APPROX {
		t.Fatalf("home zone leaked %v", u)
	}
	step()
	ann.locate(lat0+20, lng0)
	bob.quiet(ann.uid, 300*time.Millisecond) // approx is at most every 15 s; precise must not arrive
	ann.send(&wire.ClientFrame{Body: &wire.ClientFrame_HomeZones{HomeZones: &wire.SetHomeZones{}}})
	bob.quiet(ann.uid, 300*time.Millisecond) // policy reopened: the in-zone fix stays unseen
	step()
	ann.locate(lat0+30, lng0)
	if u := bob.update(ann.uid); u.Tier != wire.Tier_PRECISE || u.LatE7 != lat0+30 {
		t.Fatalf("after leaving the zone %v", u)
	}
}

func TestBlockMidSessionStopsDelivery(t *testing.T) {
	g := start(t)
	g.friends("ann", "bob")
	ann, bob := g.connect("ann"), g.connect("bob")
	ann.locate(lat0, lng0)
	bob.update(ann.uid)

	g.post("/dev/block", map[string]string{"blocker": "ann", "blocked": "bob"}, "")
	g.s.refreshRelations(context.Background()) // what the 45 s sweep does
	bob.gone(ann.uid)
	step()
	ann.locate(lat0, lng0)
	bob.quiet(ann.uid, 300*time.Millisecond)

	// Nearby does not route around the block either.
	g.privacy("ann", map[string]any{"nearby_level": "approx"})
	bob.viewport(lat0, lng0)
	step()
	ann.locate(lat0, lng0)
	bob.quiet(ann.uid, 300*time.Millisecond)
}

func TestViewportSwapAndAggregates(t *testing.T) {
	g := start(t)
	ann, eve := g.connect("ann"), g.connect("eve")
	g.privacy("ann", map[string]any{"nearby_level": "approx"})
	step()
	ann.locate(lat0, lng0)
	time.Sleep(100 * time.Millisecond)
	eve.viewport(lat0, lng0) // subscribes after the publish: snapshot
	eve.update(ann.uid)
	eve.viewport(lat0+20_000_000, lng0) // far away: unsubscribes, ann is gone
	eve.gone(ann.uid)
	eve.viewport(lat0, lng0)
	eve.update(ann.uid)

	// A viewport too large for resolution 7 switches to resolution 5 counts.
	big := int32(1_500_000)
	eve.send(&wire.ClientFrame{Body: &wire.ClientFrame_Viewport{Viewport: &wire.SetViewport{
		MinLatE7: lat0 - big, MinLngE7: lng0 - big, MaxLatE7: lat0 + big, MaxLngE7: lng0 + big}}})
	eve.gone(ann.uid)
	eve.next("aggregate count", func(f *wire.ServerFrame) bool {
		for _, a := range f.GetBatch().GetAggregates() {
			if a.Count == 1 {
				return true
			}
		}
		return false
	})
}

func TestReconnectGetsCurrentState(t *testing.T) {
	g := start(t)
	g.friends("ann", "bob")
	ann, bob := g.connect("ann"), g.connect("bob")
	ann.locate(lat0, lng0)
	bob.update(ann.uid)
	bob.ws.Close(websocket.StatusNormalClosure, "")
	bob2 := g.connect("bob")
	if bob2.uid != bob.uid {
		t.Fatal("uid changed")
	}
	if u := bob2.update(ann.uid); u.LatE7 != lat0 || u.Info == nil {
		t.Fatalf("snapshot %v", u)
	}
	// The publisher's last connection closing takes it offline for viewers.
	ann.ws.Close(websocket.StatusNormalClosure, "")
	bob2.gone(ann.uid)
	ann2 := g.connect("ann")
	ann2.locate(lat0+1, lng0)
	if u := bob2.update(ann.uid); u.LatE7 != lat0+1 {
		t.Fatalf("after publisher reconnect %v", u)
	}
}

// MAP-5: the client drops every marker the first Batch after (re)connect omits, so a
// connection with nothing to show still gets one, empty, as its first frame after Welcome.
func TestFirstBatchSentWhenNothingVisible(t *testing.T) {
	g := start(t)
	c := g.connect("cal")
	c.viewport(lat0, lng0)
	f := c.next("first frame", func(*wire.ServerFrame) bool { return true })
	if b := f.GetBatch(); b == nil || len(b.Updates)+len(b.Gone)+len(b.Aggregates) != 0 {
		t.Fatalf("first frame %v, want an empty batch", f)
	}
}

func TestTwoSocketsClosingTogetherGoOffline(t *testing.T) {
	g := start(t)
	g.friends("ann", "bob")
	a1, a2, bob := g.connect("ann"), g.connect("ann"), g.connect("bob")
	a1.locate(lat0, lng0)
	bob.update(a1.uid)
	go a1.ws.Close(websocket.StatusNormalClosure, "")
	go a2.ws.Close(websocket.StatusNormalClosure, "")
	bob.gone(a1.uid)
}

func (g *gw) uidOf(user string) uint64 {
	g.t.Helper()
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
		g.s.mu.RLock()
		for c := range g.s.conns {
			if c.userID == user {
				g.s.mu.RUnlock()
				return c.uid
			}
		}
		g.s.mu.RUnlock()
	}
	g.t.Fatalf("%s never registered", user)
	return 0
}

func TestSlowConsumerClosedHealthyContinues(t *testing.T) {
	g := start(t)
	g.friends("ann", "cat")
	ann, cat := g.connect("ann"), g.connect("cat")

	// bob says hello and then never reads: the reliable lane overflows.
	bobWS := g.dialRaw()
	bobWS.SetReadLimit(-1)
	send(t, bobWS, hello("bob"))
	bobUID := g.uidOf("bob")
	// Frames larger than the socket buffers stall the writer, so the lane backs up.
	big := &wire.ServerFrame{Body: &wire.ServerFrame_Error{Error: &wire.Error{Message: strings.Repeat("x", 1<<20)}}}
	for range ReliableQueue * 3 {
		g.s.SendToUID(bobUID, big)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	var err error
	for err == nil {
		_, _, err = bobWS.Read(ctx)
	}
	if code := websocket.CloseStatus(err); code != closeSlowConsumer {
		t.Fatalf("close %d (%v), want 4008", code, err)
	}
	if g.s.m.slowClosed.Value() == 0 {
		t.Fatal("slow consumer not counted")
	}
	// cat, healthy, still gets updates.
	ann.locate(lat0, lng0)
	cat.update(ann.uid)
}

func TestStalledReaderClosedByPing(t *testing.T) {
	if testing.Short() {
		t.Skip("waits for a ping timeout")
	}
	g := start(t)
	c := g.dialRaw()
	send(t, c, hello("zed"))
	g.uidOf("zed")
	// Never read: pongs are only answered while reading.
	time.Sleep(pingEvery + pongTimeout + time.Second)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	var err error
	for err == nil {
		_, _, err = c.Read(ctx)
	}
	if code := websocket.CloseStatus(err); code != closeSlowConsumer {
		t.Fatalf("close %d (%v), want 4008", code, err)
	}
}

func TestLocationRateLimitAndValidation(t *testing.T) {
	g := start(t)
	g.friends("ann", "bob")
	ann, bob := g.connect("ann"), g.connect("bob")
	ann.locate(lat0, lng0)
	bob.update(ann.uid)
	ann.locate(lat0+5, lng0) // inside 400 ms: dropped
	bob.quiet(ann.uid, 300*time.Millisecond)
	if g.s.m.rateDrops.Value() != 1 {
		t.Fatalf("rate drops %d", g.s.m.rateDrops.Value())
	}
	step()
	ann.locate(910_000_000, lng0) // invalid latitude
	bob.quiet(ann.uid, 200*time.Millisecond)
	ann.send(&wire.ClientFrame{Body: &wire.ClientFrame_Location{Location: &wire.LocationUpdate{LatE7: lat0 + 7, LngE7: lng0, HeadingDeg: 999}}})
	if u := bob.update(ann.uid); u.HeadingDeg != 360 || u.LatE7 != lat0+7 {
		t.Fatalf("heading not clamped: %v", u)
	}
}

func TestPingPong(t *testing.T) {
	g := start(t)
	c := g.connect("ann")
	c.send(&wire.ClientFrame{Body: &wire.ClientFrame_Ping{Ping: &wire.Ping{ClientMs: 1234}}})
	f := c.next("pong", func(f *wire.ServerFrame) bool { return f.GetPong() != nil })
	if f.GetPong().ClientMs != 1234 || f.GetPong().ServerMs == 0 {
		t.Fatalf("pong %v", f.GetPong())
	}
	// A second Hello mid-session is ignored.
	c.send(hello("ann"))
	c.send(&wire.ClientFrame{Body: &wire.ClientFrame_Ping{Ping: &wire.Ping{ClientMs: 1}}})
	c.next("pong", func(f *wire.ServerFrame) bool { return f.GetPong() != nil })
	if g.s.m.badFrames.Value() != 0 {
		t.Fatal("hello counted as bad")
	}
}

func TestBadFramesClose(t *testing.T) {
	g := start(t)
	c := g.connect("ann")
	for i := range maxBadFrames {
		if i%2 == 0 {
			_ = c.ws.Write(context.Background(), websocket.MessageText, []byte("hi"))
		} else {
			c.send(&wire.ClientFrame{}) // empty body
		}
	}
	f := c.next("bad frame error", func(f *wire.ServerFrame) bool { return f.GetError() != nil })
	if f.GetError().Code != wire.Error_BAD_FRAME {
		t.Fatalf("error %v", f.GetError())
	}
	if code := c.closeCode(); code != closeBadFrame {
		t.Fatalf("close %d", code)
	}
}

func TestHandshakeFailures(t *testing.T) {
	g := start(t)
	cases := []struct {
		name  string
		first *wire.ClientFrame
		code  websocket.StatusCode
		err   wire.Error_Code
	}{
		{"not hello", &wire.ClientFrame{Body: &wire.ClientFrame_Ping{Ping: &wire.Ping{}}}, closeBadFrame, 0},
		{"protocol", &wire.ClientFrame{Body: &wire.ClientFrame_Hello{Hello: &wire.Hello{AccessToken: token("x", time.Hour), Protocol: 99}}}, closeBadFrame, wire.Error_PROTOCOL_VERSION},
		{"bad token", &wire.ClientFrame{Body: &wire.ClientFrame_Hello{Hello: &wire.Hello{AccessToken: "nope", Protocol: Protocol}}}, closeUnauthorized, wire.Error_UNAUTHORIZED},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c := g.dialRaw()
			send(t, c, tc.first)
			f, err := readFrame(c, 5*time.Second)
			if tc.err != 0 {
				if err != nil || f.GetError().GetCode() != tc.err {
					t.Fatalf("frame %v err %v", f, err)
				}
				_, err = readFrame(c, 5*time.Second)
			}
			if code := websocket.CloseStatus(err); code != tc.code {
				t.Fatalf("close %d (%v), want %d", code, err, tc.code)
			}
		})
	}
}

func TestTokenExpiryAndRefresh(t *testing.T) {
	g := start(t)
	c := g.dialRaw()
	// jwt leeway is 30 s: a token expired 29 s ago still says hello, then the reader rejects it.
	send(t, c, &wire.ClientFrame{Body: &wire.ClientFrame_Hello{Hello: &wire.Hello{AccessToken: token("ann", -29*time.Second), Protocol: Protocol}}})
	if f, err := readFrame(c, 5*time.Second); err != nil || f.GetWelcome() == nil {
		t.Fatalf("welcome %v %v", f, err)
	}
	send(t, c, &wire.ClientFrame{Body: &wire.ClientFrame_Ping{Ping: &wire.Ping{}}})
	for {
		f, err := readFrame(c, 5*time.Second)
		if err != nil {
			t.Fatalf("no unauthorized error: %v", err)
		}
		if f.GetError().GetCode() == wire.Error_UNAUTHORIZED {
			break
		}
	}

	// A refresh for another user closes the connection.
	d := g.connect("dan")
	d.send(&wire.ClientFrame{Body: &wire.ClientFrame_RefreshToken{RefreshToken: &wire.RefreshToken{AccessToken: token("other", time.Hour)}}})
	if code := d.closeCode(); code != closeUnauthorized {
		t.Fatalf("close %d", code)
	}
	// A valid refresh keeps it open.
	e := g.connect("eve")
	e.send(&wire.ClientFrame{Body: &wire.ClientFrame_RefreshToken{RefreshToken: &wire.RefreshToken{AccessToken: token("eve", 2*time.Hour)}}})
	e.send(&wire.ClientFrame{Body: &wire.ClientFrame_Ping{Ping: &wire.Ping{}}})
	e.next("pong", func(f *wire.ServerFrame) bool { return f.GetPong() != nil })
}

func TestPerUserConnectionCap(t *testing.T) {
	g := start(t)
	for range maxConnsPerUser {
		g.connect("ann")
	}
	c := g.dialRaw()
	send(t, c, hello("ann"))
	f, err := readFrame(c, 5*time.Second)
	if err != nil || f.GetError().GetCode() != wire.Error_RATE_LIMITED {
		t.Fatalf("frame %v err %v", f, err)
	}
	if got := g.s.m.conns.Value(); got != maxConnsPerUser {
		t.Fatalf("ws_connections %d", got)
	}
}

func TestMapEventsByViewport(t *testing.T) {
	g := start(t)
	in, out := g.connect("ann"), g.connect("bob")
	in.viewport(lat0, lng0)
	out.viewport(lat0+20_000_000, lng0)
	time.Sleep(100 * time.Millisecond)
	g.s.PublishMapEvent(&wire.MapEvent{Kind: wire.MapEvent_REPORT, Id: "r1", Op: wire.MapEvent_UPSERT, LatE7: lat0, LngE7: lng0})
	if f := in.next("map event", func(f *wire.ServerFrame) bool { return f.GetMapEvent() != nil }); f.GetMapEvent().Id != "r1" {
		t.Fatal(f)
	}
	timeout := time.After(300 * time.Millisecond)
wait:
	for {
		select {
		case f := <-out.frames:
			if f.GetMapEvent() != nil {
				t.Fatal("map event outside the viewport")
			}
		case <-timeout:
			break wait
		}
	}
	g.s.fanMapEvent([]byte("garbage"))
	g.s.fanMapEvent(mustMarshal(&wire.ServerFrame{})) // not a map event
}

func mustMarshal(f *wire.ServerFrame) []byte { b, _ := proto.Marshal(f); return b }

type convoys struct {
	mu      sync.Mutex
	members map[uint64]bool
	left    []uint64
}

func (c *convoys) IsMember(id string, uid uint64) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return id == "cv1" && c.members[uid]
}
func (c *convoys) Snapshot(id string) *wire.ConvoyState { return &wire.ConvoyState{ConvoyId: id} }
func (c *convoys) Leave(id string, uid uint64) {
	c.mu.Lock()
	c.left = append(c.left, uid)
	c.mu.Unlock()
}

var joinCV1 = &wire.ClientFrame{Body: &wire.ClientFrame_JoinConvoy{JoinConvoy: &wire.JoinConvoy{ConvoyId: "cv1"}}}

func TestConvoyPreciseSharing(t *testing.T) {
	g := start(t)
	// Strangers with friends and team hidden still see each other precisely inside a convoy.
	ann, bob, eve := g.connect("ann"), g.connect("bob"), g.connect("eve")
	g.privacy("ann", map[string]any{"friends_level": "hidden", "team_level": "hidden"})
	g.s.SetConvoys(&convoys{members: map[uint64]bool{ann.uid: true, bob.uid: true}})
	g.s.multi = true // publish for other nodes, as under NATS
	msgs := make(chan ConvoyBusMsg, 16)
	_, _ = g.s.bus.Subscribe(ConvoySubject("cv1"), func(m bus.Msg) {
		var cm ConvoyBusMsg
		_ = json.Unmarshal(m.Data, &cm)
		msgs <- cm
	})

	ann.send(joinCV1)
	bob.send(joinCV1)
	eve.send(joinCV1)
	ann.next("convoy state", func(f *wire.ServerFrame) bool { return f.GetConvoy().GetConvoyId() == "cv1" })
	bob.next("convoy state", func(f *wire.ServerFrame) bool { return f.GetConvoy() != nil })
	if f := eve.next("refusal", func(f *wire.ServerFrame) bool { return f.GetError() != nil }); f.GetError().Code != wire.Error_UNAUTHORIZED {
		t.Fatal(f)
	}
	if n := g.s.ConvoySize("cv1"); n != 2 {
		t.Fatalf("size %d", n)
	}

	ann.locate(lat0, lng0)
	if u := bob.update(ann.uid); u.Tier != wire.Tier_PRECISE || u.LatE7 != lat0 || u.Info.GetRelation() != wire.Relation_CONVOY {
		t.Fatalf("convoy update %v", u)
	}
	eve.quiet(ann.uid, 200*time.Millisecond)
	if m := <-msgs; m.Op != "pos" || m.UID != ann.uid || m.Node != "t" || m.Update.LatE7 != lat0 {
		t.Fatalf("bus pos %+v", m)
	}

	// Remote members arrive through DeliverConvoy and leave through DropConvoyMember.
	g.s.DeliverConvoy("cv1", &hub.Update{UID: 4242, LatE7: lat0, LngE7: lng0, Tier: wire.Tier_PRECISE, At: time.Now()})
	ann.update(4242)
	g.s.DropConvoyMember("cv1", 4242)
	ann.gone(4242)

	// Leaving: the leaver drops every convoy source, members drop the leaver, other nodes are told.
	ann.send(&wire.ClientFrame{Body: &wire.ClientFrame_LeaveConvoy{LeaveConvoy: &wire.LeaveConvoy{}}})
	if m := <-msgs; m.Op != "gone" || m.UID != ann.uid {
		t.Fatalf("bus gone %+v", m)
	}
	bob.gone(ann.uid)
	step()
	ann.locate(lat0+1, lng0)
	bob.quiet(ann.uid, 300*time.Millisecond)
}

func TestConvoyLeaveTellsMembers(t *testing.T) {
	g := start(t)
	ann, bob := g.connect("ann"), g.connect("bob")
	cv := &convoys{members: map[uint64]bool{ann.uid: true, bob.uid: true}}
	g.s.SetConvoys(cv)
	ann.send(joinCV1)
	bob.send(joinCV1)
	ann.next("state", func(f *wire.ServerFrame) bool { return f.GetConvoy() != nil })
	bob.next("state", func(f *wire.ServerFrame) bool { return f.GetConvoy() != nil })
	ann.locate(lat0, lng0)
	bob.locate(lat0, lng0)
	ann.update(bob.uid)
	bob.update(ann.uid)

	bob.send(&wire.ClientFrame{Body: &wire.ClientFrame_LeaveConvoy{LeaveConvoy: &wire.LeaveConvoy{}}})
	ann.gone(bob.uid)
	bob.gone(ann.uid)
	for deadline := time.Now().Add(2 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		cv.mu.Lock()
		n := len(cv.left)
		cv.mu.Unlock()
		if n == 1 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("authority not told")
		}
	}
	if n := g.s.ConvoySize("cv1"); n != 1 {
		t.Fatalf("size %d", n)
	}
	g.s.DropFromConvoy("cv1", ann.uid) // the convoy ends
	if g.s.ConvoySize("cv1") != 0 {
		t.Fatal("not dropped")
	}
}

func TestLastFixMetricsAndShutdown(t *testing.T) {
	g := start(t)
	ann := g.connect("ann")
	if _, _, ok := g.s.LastFix("ann"); ok {
		t.Fatal("fix before any location")
	}
	ann.locate(lat0, lng0)
	for deadline := time.Now().Add(2 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		if la, ln, ok := g.s.LastFix("ann"); ok {
			if la != lat0 || ln != lng0 {
				t.Fatal(la, ln)
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("no fix")
		}
	}
	if _, _, ok := g.s.LastFix("nobody"); ok {
		t.Fatal("fix for unknown user")
	}
	var b strings.Builder
	g.a.Metrics.Render(&b)
	for _, m := range []string{"ws_connections 1\n", `ws_flush_seconds_bucket{le="0.001"}`, "ws_outbox_depth ", "ws_frames_in_total 1\n"} {
		if !strings.Contains(b.String(), m) {
			t.Errorf("metrics missing %q", m)
		}
	}
	g.s.closeSuspended(context.Background()) // memory store: nothing is suspended
	g.s.closeAll(context.Background())
	if f := ann.next("shutdown", func(f *wire.ServerFrame) bool { return f.GetError() != nil }); f.GetError().Code != wire.Error_SHUTTING_DOWN {
		t.Fatal(f)
	}
	if code := ann.closeCode(); code != websocket.StatusGoingAway {
		t.Fatalf("close %d", code)
	}
}
