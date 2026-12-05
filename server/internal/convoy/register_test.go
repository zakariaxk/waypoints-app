package convoy

import (
	"encoding/json"
	"net/http"
	"slices"
	"strings"
	"testing"
	"time"

	"google.golang.org/protobuf/proto"

	"waypoints/server/internal/bus"
	"waypoints/server/internal/geo"
	"waypoints/server/internal/hub"
	"waypoints/server/internal/wire"
	"waypoints/server/internal/ws"
)

func TestValidJoinCode(t *testing.T) {
	for _, tc := range []struct {
		code string
		want bool
	}{
		{"ABC234", true},
		{"ZZZZZZ", true},
		{"", false},
		{"ABC23", false},
		{"ABC2345", false},
		{"abc234", false}, // join upper-cases before validating
		{"ABC23O", false}, // O, 0, I, 1 are not in the alphabet
		{"ABC230", false},
		{"ABCI23", false},
		{"ABC123", false},
		{"ABC 23", false},
		{"ÄBC23", false}, // multi-byte
	} {
		if got := validJoinCode(tc.code); got != tc.want {
			t.Errorf("validJoinCode(%q) = %v, want %v", tc.code, got, tc.want)
		}
	}
}

func TestRandomCode(t *testing.T) {
	seen := map[byte]bool{}
	for range 2000 {
		c := randomCode(6)
		if !validJoinCode(c) {
			t.Fatalf("randomCode(6) = %q is not a valid join code", c)
		}
		for i := 0; i < len(c); i++ {
			seen[c[i]] = true
		}
	}
	if len(seen) != len(codeAlphabet) {
		t.Errorf("12000 draws used %d of %d characters", len(seen), len(codeAlphabet))
	}
	if n := len(randomCode(12)); n != 12 {
		t.Errorf("randomCode(12) has length %d", n)
	}
}

func TestWire(t *testing.T) {
	at := time.UnixMilli(1_700_000_000_123)
	c := &Convoy{ID: "c1", LeaderUID: 7, MemberUIDs: []uint64{7, 9}, Polyline: "_p~iF~ps|U",
		Destination: &place{Lat: 40.5, Lng: -74.25, Name: "Bear Mountain"},
		Regroup:     &regroup{Lat: 41, Lng: -73.5, SetAt: at}}
	got := c.wire()
	want := &wire.ConvoyState{ConvoyId: "c1", LeaderUid: 7, MemberUids: []uint64{7, 9}, RoutePolyline: []byte("_p~iF~ps|U"),
		Destination: &wire.Destination{LatE7: 405_000_000, LngE7: -742_500_000, Name: "Bear Mountain"},
		Regroup:     &wire.Regroup{LatE7: 410_000_000, LngE7: -735_000_000, SetMs: 1_700_000_000_123}}
	if !proto.Equal(got, want) {
		t.Fatalf("wire() = %v, want %v", got, want)
	}
	got.MemberUids[0] = 99
	if c.MemberUIDs[0] != 7 {
		t.Error("wire() shares the member slice with the registry")
	}
	bare := (&Convoy{ID: "c2", Ended: true}).wire()
	if bare.Destination != nil || bare.Regroup != nil || !bare.Ended {
		t.Errorf("bare wire() = %v", bare)
	}
}

func TestCreateValidation(t *testing.T) {
	n := newNode(t, "a", nil)
	for _, tc := range []struct {
		name string
		user string
		body any
		want int
	}{
		{"no token", "", map[string]any{"name": "x"}, http.StatusUnauthorized},
		{"not json", newUser(), "{", http.StatusBadRequest},
		{"unknown field", newUser(), map[string]any{"name": "x", "leader_uid": 1}, http.StatusBadRequest},
		{"trailing data", newUser(), `{"name":"x"} {}`, http.StatusBadRequest},
		{"name 41 runes", newUser(), map[string]any{"name": strings.Repeat("é", 41)}, http.StatusBadRequest},
		{"latitude out of range", newUser(), map[string]any{"destination": map[string]any{"lat": 91, "lng": 0}}, http.StatusBadRequest},
		{"longitude out of range", newUser(), map[string]any{"destination": map[string]any{"lat": 0, "lng": -181}}, http.StatusBadRequest},
		{"polyline too long", newUser(), map[string]any{"route_polyline": strings.Repeat("a", maxPolyline+1)}, http.StatusBadRequest},
		{"name 40 runes", newUser(), map[string]any{"name": strings.Repeat("é", 40)}, http.StatusCreated},
		{"empty body object", newUser(), map[string]any{}, http.StatusCreated},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got, raw := n.do(t, http.MethodPost, "/v1/convoys", tc.user, tc.body); got != tc.want {
				t.Fatalf("got %d %s, want %d", got, raw, tc.want)
			}
		})
	}
}

func TestCreate(t *testing.T) {
	n := newNode(t, "a", nil)
	leader, other := newUser(), newUser()
	c := n.create(t, leader, map[string]any{"name": "Dawn patrol", "route_polyline": "abc",
		"destination": map[string]any{"lat": 40.5, "lng": -74.25, "name": "Summit"}})
	if len(c.ID) != 12 || !validJoinCode(c.JoinCode) {
		t.Fatalf("created %+v", c)
	}
	st := n.s.Snapshot(c.ID)
	lu := n.uid(t, leader)
	if st.LeaderUid != lu || !slices.Equal(st.MemberUids, []uint64{lu}) || string(st.RoutePolyline) != "abc" ||
		st.Destination.GetName() != "Summit" || st.Ended {
		t.Fatalf("snapshot %v", st)
	}
	if !n.s.IsMember(c.ID, lu) || n.s.IsMember(c.ID, n.uid(t, other)) || n.s.IsMember("nope", lu) {
		t.Error("IsMember wrong")
	}
	if n.s.Snapshot("nope") != nil {
		t.Error("Snapshot of an unknown convoy")
	}
}

func TestCreateRateLimit(t *testing.T) {
	n := newNode(t, "a", nil)
	u := newUser()
	for range 10 {
		n.create(t, u, nil)
	}
	if got, _ := n.do(t, http.MethodPost, "/v1/convoys", u, map[string]any{}); got != http.StatusTooManyRequests {
		t.Fatalf("11th create: %d, want 429", got)
	}
}

func TestJoin(t *testing.T) {
	n := newNode(t, "a", nil)
	leader, b := newUser(), newUser()
	c := n.create(t, leader, nil)

	for _, tc := range []struct {
		name, body string
		want       int
	}{
		{"bad body", `{"code":"x"}`, http.StatusBadRequest},
		{"malformed code", `{"join_code":"ABC"}`, http.StatusNotFound},
		{"unknown code", `{"join_code":"ZZZZZZ"}`, http.StatusNotFound},
	} {
		if got, _ := n.do(t, http.MethodPost, "/v1/convoys/join", newUser(), tc.body); got != tc.want {
			t.Errorf("%s: %d, want %d", tc.name, got, tc.want)
		}
	}

	// Lower case and padding are accepted; joining twice does not duplicate.
	for range 2 {
		code, raw := n.do(t, http.MethodPost, "/v1/convoys/join", b, map[string]string{"join_code": "  " + strings.ToLower(c.JoinCode) + " "})
		if code != http.StatusOK {
			t.Fatalf("join: %d %s", code, raw)
		}
		var got Convoy
		if err := json.Unmarshal(raw, &got); err != nil {
			t.Fatal(err)
		}
		if got.ID != c.ID || !slices.Equal(got.MemberUIDs, []uint64{n.uid(t, leader), n.uid(t, b)}) {
			t.Fatalf("join response %+v", got)
		}
	}
	if !n.s.IsMember(c.ID, n.uid(t, b)) {
		t.Error("joiner is not a member")
	}
	if got, _ := n.do(t, http.MethodDelete, "/v1/convoys/"+c.ID, leader, nil); got != http.StatusNoContent {
		t.Fatalf("end: %d", got)
	}
	if got, _ := n.do(t, http.MethodPost, "/v1/convoys/join", newUser(), map[string]string{"join_code": c.JoinCode}); got != http.StatusNotFound {
		t.Errorf("join ended convoy: %d, want 404", got)
	}
}

func TestJoinRateLimit(t *testing.T) {
	n := newNode(t, "a", nil)
	u := newUser()
	for i := range 30 {
		if got, _ := n.do(t, http.MethodPost, "/v1/convoys/join", u, map[string]string{"join_code": "ZZZZZZ"}); got != http.StatusNotFound {
			t.Fatalf("attempt %d: %d", i, got)
		}
	}
	c := n.create(t, newUser(), nil)
	if got, _ := n.do(t, http.MethodPost, "/v1/convoys/join", u, map[string]string{"join_code": c.JoinCode}); got != http.StatusNotFound {
		t.Fatalf("31st attempt with the right code: %d, want 404 (limited)", got)
	}
}

// TestPermissions covers who may change what: destination, Rolling, and end are
// the leader's; any member may drop the regroup point; outsiders see 404.
func TestPermissions(t *testing.T) {
	n := newNode(t, "a", nil)
	leader, member, outsider := newUser(), newUser(), newUser()
	c := n.create(t, leader, nil)
	n.join(t, member, c.JoinCode)
	base := "/v1/convoys/" + c.ID
	dest := map[string]any{"lat": 40.5, "lng": -74.25, "name": "Summit"}
	pt := map[string]any{"lat": 41, "lng": -73.5}

	for _, tc := range []struct {
		name, method, path, user string
		body                     any
		want                     int
	}{
		{"destination by member", http.MethodPut, base + "/destination", member, dest, http.StatusForbidden},
		{"destination by outsider", http.MethodPut, base + "/destination", outsider, dest, http.StatusForbidden},
		{"destination unknown convoy", http.MethodPut, "/v1/convoys/nope/destination", leader, dest, http.StatusNotFound},
		{"destination bad coords", http.MethodPut, base + "/destination", leader, map[string]any{"lat": 95, "lng": 0}, http.StatusBadRequest},
		{"destination bad body", http.MethodPut, base + "/destination", leader, `{"lat":"x"}`, http.StatusBadRequest},
		{"destination by leader", http.MethodPut, base + "/destination", leader, dest, http.StatusNoContent},
		{"regroup by outsider", http.MethodPut, base + "/regroup", outsider, pt, http.StatusNotFound},
		{"regroup unknown convoy", http.MethodPut, "/v1/convoys/nope/regroup", member, pt, http.StatusNotFound},
		{"regroup bad coords", http.MethodPut, base + "/regroup", member, map[string]any{"lat": 0, "lng": 200}, http.StatusBadRequest},
		{"regroup by member", http.MethodPut, base + "/regroup", member, pt, http.StatusNoContent},
		{"rolling by member", http.MethodDelete, base + "/regroup", member, nil, http.StatusForbidden},
		{"end by member", http.MethodDelete, base, member, nil, http.StatusForbidden},
		{"end by outsider", http.MethodDelete, base, outsider, nil, http.StatusForbidden},
	} {
		if got, raw := n.do(t, tc.method, tc.path, tc.user, tc.body); got != tc.want {
			t.Errorf("%s: %d %s, want %d", tc.name, got, raw, tc.want)
		}
	}
	st := n.s.Snapshot(c.ID)
	if st.Destination.GetName() != "Summit" || st.Destination.GetLatE7() != geo.E7(40.5) {
		t.Errorf("destination %v", st.Destination)
	}
	if st.Regroup.GetLatE7() != geo.E7(41) || st.Regroup.GetSetMs() == 0 {
		t.Errorf("regroup %v", st.Regroup)
	}
	if got, _ := n.do(t, http.MethodDelete, base+"/regroup", leader, nil); got != http.StatusNoContent {
		t.Fatalf("rolling by leader: %d", got)
	}
	if n.s.Snapshot(c.ID).Regroup != nil {
		t.Error("Rolling left the regroup point")
	}
	if got, _ := n.do(t, http.MethodDelete, base, leader, nil); got != http.StatusNoContent {
		t.Fatalf("end by leader: %d", got)
	}
	// Every endpoint answers 404 once the convoy has ended.
	for _, tc := range []struct {
		method, path string
		body         any
	}{
		{http.MethodPut, base + "/destination", dest},
		{http.MethodPut, base + "/regroup", pt},
		{http.MethodDelete, base + "/regroup", nil},
		{http.MethodDelete, base, nil},
		{http.MethodPost, base + "/invite", map[string]any{"user_ids": []string{"x"}}},
	} {
		if got, _ := n.do(t, tc.method, tc.path, leader, tc.body); got != http.StatusNotFound {
			t.Errorf("%s %s after end: %d, want 404", tc.method, tc.path, got)
		}
	}
}

func TestEnd(t *testing.T) {
	n := newNode(t, "a", nil)
	v := &voiceRec{}
	n.s.SetVoice(v)
	leader, member := newUser(), newUser()
	c := n.create(t, leader, nil)
	n.join(t, member, c.JoinCode)
	if got, _ := n.do(t, http.MethodDelete, "/v1/convoys/"+c.ID, leader, nil); got != http.StatusNoContent {
		t.Fatalf("end: %d", got)
	}
	if n.s.Snapshot(c.ID) != nil || n.s.IsMember(c.ID, n.uid(t, member)) || n.s.IsMember(c.ID, n.uid(t, leader)) {
		t.Error("ended convoy still in the registry")
	}
	n.s.mu.Lock()
	_, code := n.s.byCode[c.JoinCode]
	n.s.mu.Unlock()
	if code {
		t.Error("ended convoy's join code still indexed")
	}
	v.wait(t, nil, []string{c.ID})
}

func TestLeave(t *testing.T) {
	n := newNode(t, "a", nil)
	v := &voiceRec{}
	n.s.SetVoice(v)
	leader, b, c3 := newUser(), newUser(), newUser()
	cv := n.create(t, leader, nil)
	n.join(t, b, cv.JoinCode)
	n.join(t, c3, cv.JoinCode)
	lu, bu, cu := n.uid(t, leader), n.uid(t, b), n.uid(t, c3)

	n.s.Leave(cv.ID, 424242) // not a member: no change
	n.s.Leave("nope", lu)    // unknown convoy: no change
	if st := n.s.Snapshot(cv.ID); !slices.Equal(st.MemberUids, []uint64{lu, bu, cu}) {
		t.Fatalf("members %v", st.MemberUids)
	}

	// A member leaving keeps the leader.
	n.s.Leave(cv.ID, cu)
	if st := n.s.Snapshot(cv.ID); !slices.Equal(st.MemberUids, []uint64{lu, bu}) || st.LeaderUid != lu {
		t.Fatalf("after member left: %v", st)
	}
	// The leader leaving hands over to the next member, who then has the leader's rights.
	n.s.Leave(cv.ID, lu)
	if st := n.s.Snapshot(cv.ID); !slices.Equal(st.MemberUids, []uint64{bu}) || st.LeaderUid != bu {
		t.Fatalf("after leader left: %v", st)
	}
	if got, _ := n.do(t, http.MethodPut, "/v1/convoys/"+cv.ID+"/destination", b, map[string]any{"lat": 1, "lng": 1}); got != http.StatusNoContent {
		t.Errorf("new leader set destination: %d", got)
	}
	if got, _ := n.do(t, http.MethodPut, "/v1/convoys/"+cv.ID+"/destination", leader, map[string]any{"lat": 1, "lng": 1}); got != http.StatusNotFound && got != http.StatusForbidden {
		t.Errorf("former leader set destination: %d", got)
	}
	// The last member leaving ends the convoy.
	n.s.Leave(cv.ID, bu)
	if n.s.Snapshot(cv.ID) != nil {
		t.Fatal("empty convoy still in the registry")
	}
	eventually(t, func() bool {
		v.mu.Lock()
		defer v.mu.Unlock()
		return len(v.left) == 3 && len(v.ended) == 1
	}, func() string { return "voice calls missing" })
}

func TestInvite(t *testing.T) {
	n := newNode(t, "a", nil)
	leader, member, outsider := newUser(), newUser(), newUser()
	c := n.create(t, leader, nil)
	n.join(t, member, c.JoinCode)
	path := "/v1/convoys/" + c.ID + "/invite"
	many := make([]string, 51)
	for i := range many {
		many[i] = newUser()
	}
	for _, tc := range []struct {
		name, user string
		body       any
		want       int
	}{
		{"no ids", member, map[string]any{"user_ids": []string{}}, http.StatusBadRequest},
		{"51 ids", member, map[string]any{"user_ids": many}, http.StatusBadRequest},
		{"bad body", member, "[]", http.StatusBadRequest},
		{"outsider", outsider, map[string]any{"user_ids": []string{newUser()}}, http.StatusNotFound},
		{"member", member, map[string]any{"user_ids": many[:50]}, http.StatusAccepted},
	} {
		if got, raw := n.do(t, http.MethodPost, path, tc.user, tc.body); got != tc.want {
			t.Errorf("%s: %d %s, want %d", tc.name, got, raw, tc.want)
		}
	}
	if got, _ := n.do(t, http.MethodPost, "/v1/convoys/nope/invite", member, map[string]any{"user_ids": []string{"x"}}); got != http.StatusNotFound {
		t.Errorf("unknown convoy: %d", got)
	}
}

func TestExpireIdle(t *testing.T) {
	n := newNode(t, "a", nil)
	leader := newUser()
	idle := n.create(t, leader, nil)
	watched := n.create(t, leader, nil)
	cl := n.connect(t, leader)
	cl.joinConvoy(t, watched.ID)
	cl.waitFrame(t, "snapshot", convoyFrame(func(cs *wire.ConvoyState) bool { return cs.ConvoyId == watched.ID }))

	t0 := time.Now()
	n.s.expireIdle(t0)                               // starts idle's clock
	n.s.expireIdle(t0.Add(emptyGrace - time.Second)) // inside the grace
	if n.s.Snapshot(idle.ID) == nil {
		t.Fatal("evicted inside the grace")
	}
	n.s.expireIdle(t0.Add(emptyGrace))
	if n.s.Snapshot(idle.ID) != nil {
		t.Fatal("idle convoy not evicted after the grace")
	}
	if n.s.Snapshot(watched.ID) == nil {
		t.Fatal("convoy with a connected member evicted")
	}
	n.s.mu.Lock()
	_, timed := n.s.emptyAt[watched.ID]
	_, code := n.s.byCode[idle.JoinCode]
	n.s.mu.Unlock()
	if timed || code {
		t.Errorf("emptyAt has watched=%v, byCode has idle=%v", timed, code)
	}

	// A member reconnecting inside the grace resets the clock.
	cl.ws.CloseNow()
	eventually(t, func() bool { return n.ws.ConvoySize(watched.ID) == 0 }, func() string { return "socket still attached" })
	n.s.expireIdle(t0)
	again := n.connect(t, leader)
	again.joinConvoy(t, watched.ID)
	eventually(t, func() bool { return n.ws.ConvoySize(watched.ID) == 1 }, func() string { return "socket not attached" })
	n.s.expireIdle(t0.Add(emptyGrace - time.Second))
	n.s.expireIdle(t0.Add(2 * emptyGrace))
	if n.s.Snapshot(watched.ID) == nil {
		t.Fatal("reconnected convoy evicted")
	}
}

// TestMirrorRoundTrip is restart safety: the record changed writes to
// public.convoys.state, adopted by a fresh node, yields the same convoy.
func TestMirrorRoundTrip(t *testing.T) {
	a := newNode(t, "a", nil)
	leader, member := newUser(), newUser()
	c := a.create(t, leader, map[string]any{"name": "Night run", "route_polyline": "xyz",
		"destination": map[string]any{"lat": 40.5, "lng": -74.25, "name": "Summit"}})
	a.join(t, member, c.JoinCode)
	if got, _ := a.do(t, http.MethodPut, "/v1/convoys/"+c.ID+"/regroup", member, map[string]any{"lat": 41, "lng": -73.5}); got != http.StatusNoContent {
		t.Fatal(got)
	}
	a.s.mu.Lock()
	raw, err := json.Marshal(a.s.byID[c.ID])
	a.s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}

	b := newNode(t, "b", nil) // the restarted process
	got := b.s.adopt(raw)
	if got == nil || got.Name != "Night run" || got.JoinCode != c.JoinCode {
		t.Fatalf("adopt = %+v", got)
	}
	if !proto.Equal(b.s.Snapshot(c.ID), a.s.Snapshot(c.ID)) {
		t.Fatalf("restored %v, want %v", b.s.Snapshot(c.ID), a.s.Snapshot(c.ID))
	}
	if b.s.adopt(raw) != got {
		t.Error("adopting a registered convoy replaced it")
	}
	b.s.mu.Lock()
	id := b.s.byCode[c.JoinCode]
	b.s.mu.Unlock()
	if id != c.ID {
		t.Error("restored convoy's join code not indexed")
	}
	for _, bad := range []string{"not json", `{}`, `{"id":""}`} {
		if b.s.adopt([]byte(bad)) != nil {
			t.Errorf("adopt(%s) registered something", bad)
		}
	}
}

// TestSocketDelivery: members get ConvoyState on JoinConvoy and on every
// change, outsiders are refused, and an end detaches everyone.
func TestSocketDelivery(t *testing.T) {
	n := newNode(t, "a", nil)
	leader, member, outsider := newUser(), newUser(), newUser()
	c := n.create(t, leader, nil)
	n.join(t, member, c.JoinCode)
	lc, mc, oc := n.connect(t, leader), n.connect(t, member), n.connect(t, outsider)

	oc.joinConvoy(t, c.ID)
	oc.waitFrame(t, "unauthorized", func(f *wire.ServerFrame) bool { return f.GetError().GetCode() == wire.Error_UNAUTHORIZED })
	if n.ws.ConvoySize(c.ID) != 0 {
		t.Fatal("outsider attached")
	}
	lc.joinConvoy(t, c.ID)
	mc.joinConvoy(t, c.ID)
	mc.waitFrame(t, "snapshot", convoyFrame(func(cs *wire.ConvoyState) bool { return len(cs.MemberUids) == 2 }))
	eventually(t, func() bool { return n.ws.ConvoySize(c.ID) == 2 }, func() string { return "members not attached" })

	if got, _ := n.do(t, http.MethodPut, "/v1/convoys/"+c.ID+"/regroup", member, map[string]any{"lat": 41, "lng": -73.5}); got != http.StatusNoContent {
		t.Fatal(got)
	}
	lc.waitFrame(t, "regroup", convoyFrame(func(cs *wire.ConvoyState) bool { return cs.Regroup != nil }))

	if got, _ := n.do(t, http.MethodDelete, "/v1/convoys/"+c.ID, leader, nil); got != http.StatusNoContent {
		t.Fatal(got)
	}
	for _, cl := range []*client{lc, mc} {
		cl.waitFrame(t, "ended", convoyFrame(func(cs *wire.ConvoyState) bool { return cs.Ended }))
	}
	eventually(t, func() bool { return n.ws.ConvoySize(c.ID) == 0 }, func() string { return "members still attached after end" })
	if oc.count(convoyFrame(func(*wire.ConvoyState) bool { return true })) != 0 {
		t.Error("outsider received ConvoyState")
	}
}

// TestCrossNode runs two nodes on one bus: membership changes made on either
// node reach the other's registry and sockets, and positions cross nodes.
func TestCrossNode(t *testing.T) {
	b := sharedBus{bus.NewInProc()}
	na, nb := newNode(t, "a", b), newNode(t, "b", b)
	leader, rider, late := newUser(), newUser(), newUser()
	for _, n := range []*node{na, nb} { // same uids on both in-memory stores
		for _, u := range []string{leader, rider, late} {
			n.uid(t, u)
		}
	}
	lu, ru, xu := na.uid(t, leader), na.uid(t, rider), na.uid(t, late)
	c := na.create(t, leader, nil)

	// Node b picks the convoy up from the mirror (what load does), then a rider joins there.
	na.s.mu.Lock()
	raw, _ := json.Marshal(na.s.byID[c.ID])
	na.s.mu.Unlock()
	if nb.s.adopt(raw) == nil {
		t.Fatal("adopt")
	}
	nb.join(t, rider, c.JoinCode)
	if st := na.s.Snapshot(c.ID); !slices.Equal(st.MemberUids, []uint64{lu, ru}) {
		t.Fatalf("node a members %v after a join on b", st.MemberUids)
	}

	lc, rc := na.connect(t, leader), nb.connect(t, rider)
	lc.joinConvoy(t, c.ID)
	rc.joinConvoy(t, c.ID)
	eventually(t, func() bool { return na.ws.ConvoySize(c.ID) == 1 && nb.ws.ConvoySize(c.ID) == 1 },
		func() string { return "sockets not attached" })

	// A destination set on a reaches b's registry and b's socket.
	if got, _ := na.do(t, http.MethodPut, "/v1/convoys/"+c.ID+"/destination", leader, map[string]any{"lat": 40.5, "lng": -74.25, "name": "Summit"}); got != http.StatusNoContent {
		t.Fatal(got)
	}
	rc.waitFrame(t, "destination on b", convoyFrame(func(cs *wire.ConvoyState) bool { return cs.Destination.GetName() == "Summit" }))
	if nb.s.Snapshot(c.ID).Destination.GetName() != "Summit" {
		t.Error("b's registry missed the destination")
	}

	// A precise position published on b reaches the member on a.
	time.Sleep(200 * time.Millisecond)
	rc.send(t, &wire.ClientFrame{Body: &wire.ClientFrame_Location{Location: &wire.LocationUpdate{
		LatE7: 405_000_000, LngE7: -742_500_000, HeadingDeg: 90, AccuracyM: 5, ClientMs: uint64(time.Now().UnixMilli())}}})
	f := lc.waitFrame(t, "rider position on a", updateFrom(ru))
	for _, u := range f.GetBatch().GetUpdates() {
		if u.Uid == ru && (u.Tier != wire.Tier_PRECISE || u.LatE7 != 405_000_000) {
			t.Errorf("cross-node update %v", u)
		}
	}

	// The rider leaving on b detaches them on a; a later joiner on a reaches b.
	nb.s.Leave(c.ID, ru)
	eventually(t, func() bool { return !na.s.IsMember(c.ID, ru) }, func() string { return "a still lists the rider" })
	na.join(t, late, c.JoinCode)
	if st := nb.s.Snapshot(c.ID); !slices.Equal(st.MemberUids, []uint64{lu, xu}) {
		t.Fatalf("node b members %v", st.MemberUids)
	}

	// End on a removes the convoy from b too and unsubscribes both.
	if got, _ := na.do(t, http.MethodDelete, "/v1/convoys/"+c.ID, leader, nil); got != http.StatusNoContent {
		t.Fatal(got)
	}
	if nb.s.Snapshot(c.ID) != nil {
		t.Error("b kept the ended convoy")
	}
	for _, n := range []*node{na, nb} {
		n.s.mu.Lock()
		subs := len(n.s.unsub)
		n.s.mu.Unlock()
		if subs != 0 {
			t.Errorf("node %s still subscribed to %d convoy subjects", n.a.Config.Node, subs)
		}
	}
}

// TestIngest covers the bus messages a node ignores or applies.
func TestIngest(t *testing.T) {
	b := sharedBus{bus.NewInProc()}
	n := newNode(t, "a", b)
	leader := newUser()
	c := n.create(t, leader, nil)
	lu := n.uid(t, leader)
	msg := func(m ws.ConvoyBusMsg) []byte { raw, _ := json.Marshal(m); return raw }
	state := func(cv Convoy) json.RawMessage { raw, _ := json.Marshal(cv); return raw }

	// Garbage, our own echo, unknown ops, and a pos without a payload change nothing.
	foreign := Convoy{ID: c.ID, JoinCode: c.JoinCode, LeaderUID: lu, MemberUIDs: []uint64{lu, 77}}
	for _, data := range [][]byte{
		[]byte("{"),
		msg(ws.ConvoyBusMsg{Node: "a", Op: "state", State: state(foreign)}),
		msg(ws.ConvoyBusMsg{Node: "b", Op: "bogus"}),
		msg(ws.ConvoyBusMsg{Node: "b", Op: "pos", UID: 77}),
		msg(ws.ConvoyBusMsg{Node: "b", Op: "state", State: json.RawMessage(`"x"`)}),
		msg(ws.ConvoyBusMsg{Node: "b", Op: "state", State: state(Convoy{ID: "other", MemberUIDs: []uint64{5}})}),
	} {
		n.s.ingest(c.ID, data)
	}
	if st := n.s.Snapshot(c.ID); !slices.Equal(st.MemberUids, []uint64{lu}) {
		t.Fatalf("ignored messages changed members: %v", st.MemberUids)
	}
	if n.s.Snapshot("other") != nil {
		t.Fatal("state for another id registered")
	}

	// A remote state for a convoy this node lost is registered again.
	n.s.ingest("fresh", msg(ws.ConvoyBusMsg{Node: "b", Op: "state", State: state(Convoy{ID: "fresh", JoinCode: "FRESH2", MemberUIDs: []uint64{5}})}))
	if !n.s.IsMember("fresh", 5) {
		t.Fatal("remote state not registered")
	}

	// The registered pointer is updated in place (handlers may hold it).
	n.s.mu.Lock()
	held := n.s.byID[c.ID]
	n.s.mu.Unlock()
	n.s.ingest(c.ID, msg(ws.ConvoyBusMsg{Node: "b", Op: "state", State: state(foreign)}))
	if !held.has(77) {
		t.Fatal("remote state not applied to the registered convoy")
	}

	// Remote position identities are deduplicated by value.
	info := &hub.Info{DisplayName: "Kenji"}
	for range 2 {
		n.s.ingest(c.ID, msg(ws.ConvoyBusMsg{Node: "b", Op: "pos", UID: 77, Update: &ws.ConvoyBusUpdate{Info: info}}))
	}
	n.s.mu.Lock()
	first := n.s.infos[77]
	n.s.mu.Unlock()
	n.s.ingest(c.ID, msg(ws.ConvoyBusMsg{Node: "b", Op: "pos", UID: 77, Update: &ws.ConvoyBusUpdate{Info: &hub.Info{DisplayName: "Kenji"}}}))
	n.s.ingest(c.ID, msg(ws.ConvoyBusMsg{Node: "b", Op: "pos", UID: 77, Update: &ws.ConvoyBusUpdate{}}))
	n.s.mu.Lock()
	same := n.s.infos[77] == first
	n.s.mu.Unlock()
	if !same {
		t.Error("an equal Info replaced the cached pointer")
	}
	n.s.ingest(c.ID, msg(ws.ConvoyBusMsg{Node: "b", Op: "gone", UID: 77}))

	// A remote end flags held pointers and drops the convoy.
	ended := foreign
	ended.Ended = true
	n.s.ingest(c.ID, msg(ws.ConvoyBusMsg{Node: "b", Op: "state", State: state(ended)}))
	n.s.mu.Lock()
	flagged := held.Ended
	n.s.mu.Unlock()
	if !flagged || n.s.Snapshot(c.ID) != nil || n.s.IsMember(c.ID, lu) {
		t.Error("remote end not applied")
	}
}
