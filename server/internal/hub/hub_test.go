package hub

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"waypoints/server/internal/app"
	"waypoints/server/internal/bus"
	"waypoints/server/internal/metrics"
	"waypoints/server/internal/privacy"
	"waypoints/server/internal/store"
	"waypoints/server/internal/wire"
)

// rec is a Sink that records what it is handed.
type rec struct {
	uid     uint64
	blocked map[uint64]bool
	mu      sync.Mutex
	log     []string
}

func newRec(uid uint64, blocked ...uint64) *rec {
	r := &rec{uid: uid, blocked: map[uint64]bool{}}
	for _, b := range blocked {
		r.blocked[b] = true
	}
	return r
}

func (r *rec) ViewerUID() uint64      { return r.uid }
func (r *rec) Blocks(uid uint64) bool { return r.blocked[uid] }
func (r *rec) add(s string)           { r.mu.Lock(); r.log = append(r.log, s); r.mu.Unlock() }
func (r *rec) Deliver(src Topic, rel wire.Relation, u *Update) {
	r.add(fmt.Sprintf("d %d/%d %d %s %s %d", src.Kind, src.Key, u.UID, rel, u.Tier, u.LatE7))
}
func (r *rec) Gone(src Topic, uid uint64) { r.add(fmt.Sprintf("g %d/%d %d", src.Kind, src.Key, uid)) }
func (r *rec) Aggregate(src Topic, h3 uint64, n uint32) {
	r.add(fmt.Sprintf("a %d %d", h3, n))
}

// take returns and clears the log.
func (r *rec) take() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	out := r.log
	r.log = nil
	return out
}

func expect(t *testing.T, r *rec, want ...string) {
	t.Helper()
	got := r.take()
	slices.Sort(got)
	slices.Sort(want)
	if !slices.Equal(got, want) && !(len(got) == 0 && len(want) == 0) {
		t.Fatalf("viewer %d got\n  %s\nwant\n  %s", r.uid, strings.Join(got, "\n  "), strings.Join(want, "\n  "))
	}
}

// drain runs every queued command on the calling goroutine.
func (h *Hub) drain() {
	for again := true; again; {
		again = false
		for _, s := range h.shards {
			for len(s.in) > 0 {
				s.handle(<-s.in)
				again = true
			}
		}
	}
}

func pos(uid uint64, lat int32, tier wire.Tier) *Update {
	return &Update{UID: uid, LatE7: lat, Tier: tier, At: time.Now()}
}

var (
	precise = privacy.Policy{Friends: store.Precise, Team: store.Approx, Nearby: store.Hidden}
	approx  = privacy.Policy{Friends: store.Approx, Team: store.Approx, Nearby: store.Approx}
	hidden  = privacy.HiddenPolicy
	P, A    = wire.Tier_PRECISE, wire.Tier_APPROX
)

func TestUserTopicFormsByRelation(t *testing.T) {
	h := New(3, metrics.NewRegistry())
	friend, mate := newRec(2), newRec(3)
	h.SetPolicy(1, precise)
	h.Subscribe(UserTopic(1), friend, wire.Relation_FRIEND)
	h.Subscribe(UserTopic(1), mate, wire.Relation_TEAMMATE)
	h.drain()
	expect(t, friend) // nothing published yet: empty snapshot
	expect(t, mate)

	h.PublishUser(1, pos(1, 10, P), pos(1, 11, A))
	h.drain()
	expect(t, friend, "d 1/1 1 FRIEND PRECISE 10")
	expect(t, mate, "d 1/1 1 TEAMMATE APPROX 11")

	// Approx is produced at most every 15 s: a publish without one leaves teammates alone.
	h.PublishUser(1, pos(1, 20, P), nil)
	h.drain()
	expect(t, friend, "d 1/1 1 FRIEND PRECISE 20")
	expect(t, mate)

	// Late subscribers get the snapshot of their form.
	late := newRec(4)
	h.Subscribe(UserTopic(1), late, wire.Relation_TEAMMATE)
	h.drain()
	expect(t, late, "d 1/1 1 TEAMMATE APPROX 11")

	// Unknown relation is hidden.
	odd := newRec(5)
	h.Subscribe(UserTopic(1), odd, wire.Relation_NEARBY)
	h.PublishUser(1, pos(1, 30, P), pos(1, 31, A))
	h.drain()
	expect(t, odd)
	expect(t, friend, "d 1/1 1 FRIEND PRECISE 30")
	expect(t, mate, "d 1/1 1 TEAMMATE APPROX 31")
	expect(t, late, "d 1/1 1 TEAMMATE APPROX 31")
}

func TestPolicyChanges(t *testing.T) {
	h := New(2, metrics.NewRegistry())
	friend, mate := newRec(2), newRec(3)
	h.SetPolicy(1, precise)
	h.Subscribe(UserTopic(1), friend, wire.Relation_FRIEND)
	h.Subscribe(UserTopic(1), mate, wire.Relation_TEAMMATE)
	h.PublishUser(1, pos(1, 10, P), pos(1, 11, A))
	h.drain()
	friend.take()
	mate.take()

	// Friends drop to approx: they get the approx form now; teammates unchanged.
	h.SetPolicy(1, approx)
	h.drain()
	expect(t, friend, "d 1/1 1 FRIEND APPROX 11")
	expect(t, mate)

	// Same policy again: nothing.
	h.SetPolicy(1, approx)
	h.drain()
	expect(t, friend)

	// Ghost: everyone loses visibility.
	h.SetPolicy(1, hidden)
	h.drain()
	expect(t, friend, "g 1/1 1")
	expect(t, mate, "g 1/1 1")

	// Back to precise. The precise fix from before the ghost was dropped, so friends keep
	// nothing until a fresh publish; teammates get the held approx.
	h.SetPolicy(1, precise)
	h.drain()
	expect(t, friend)
	expect(t, mate, "d 1/1 1 TEAMMATE APPROX 11")
}

// A precise fix taken while no audience may see it precisely (home zone) must never be
// shown once the policy opens again.
func TestPreciseHeldUnderApproxNeverSurfaces(t *testing.T) {
	h := New(1, metrics.NewRegistry())
	friend := newRec(2)
	h.SetPolicy(1, precise)
	h.Subscribe(UserTopic(1), friend, wire.Relation_FRIEND)
	h.PublishUser(1, pos(1, 10, P), pos(1, 11, A))
	h.drain()
	expect(t, friend, "d 1/1 1 FRIEND PRECISE 10")

	h.SetPolicy(1, approx) // enters home zone
	h.PublishUser(1, pos(1, 99, P), nil)
	h.drain()
	expect(t, friend, "d 1/1 1 FRIEND APPROX 11")

	h.SetPolicy(1, precise) // leaves it; the in-zone fix 99 must not be delivered
	h.drain()
	expect(t, friend)
	late := newRec(3)
	h.Subscribe(UserTopic(1), late, wire.Relation_FRIEND)
	h.drain()
	expect(t, late)

	h.PublishUser(1, pos(1, 50, P), nil)
	h.drain()
	expect(t, friend, "d 1/1 1 FRIEND PRECISE 50")
	expect(t, late, "d 1/1 1 FRIEND PRECISE 50")
}

func TestPolicyWithoutHeldFormSendsGone(t *testing.T) {
	h := New(1, metrics.NewRegistry())
	friend := newRec(2)
	h.SetPolicy(1, precise)
	h.Subscribe(UserTopic(1), friend, wire.Relation_FRIEND)
	h.PublishUser(1, pos(1, 10, P), nil) // no approx yet
	h.drain()
	friend.take()
	h.SetPolicy(1, approx)
	h.drain()
	expect(t, friend, "g 1/1 1") // a precise view must not linger
}

func TestUnsubscribeAndOffline(t *testing.T) {
	reg := metrics.NewRegistry()
	h := New(2, reg)
	a, b := newRec(2), newRec(3)
	h.SetPolicy(1, precise)
	h.Subscribe(UserTopic(1), a, wire.Relation_FRIEND)
	h.Subscribe(UserTopic(1), b, wire.Relation_FRIEND)
	h.PublishUser(1, pos(1, 10, P), nil)
	h.drain()
	a.take()
	b.take()

	h.Unsubscribe(UserTopic(1), a)
	h.Unsubscribe(UserTopic(1), a) // twice: only one gone
	h.Unsubscribe(UserTopic(77), a)
	h.drain()
	expect(t, a, "g 1/1 1")
	h.PublishUser(1, pos(1, 11, P), nil)
	h.drain()
	expect(t, a)
	expect(t, b, "d 1/1 1 FRIEND PRECISE 11")

	h.Offline(1)
	h.Offline(99) // unknown: no-op
	h.drain()
	expect(t, b, "g 1/1 1")
	h.Unsubscribe(UserTopic(1), b)
	h.drain()
	b.take()
	if n := topics(h); n != 0 {
		t.Fatalf("%d topics left after everyone left", n)
	}
}

func topics(h *Hub) int {
	n := 0
	for _, s := range h.shards {
		n += len(s.users) + len(s.cells) + len(s.aggs)
	}
	return n
}

func TestCellTopic(t *testing.T) {
	h := New(4, metrics.NewRegistry())
	viewer, blocker, self := newRec(2), newRec(3, 1), newRec(1)
	h.PublishCell(7, pos(1, 10, A))
	h.PublishCell(7, pos(5, 50, A))
	h.drain()
	h.Subscribe(CellTopic(7), viewer, wire.Relation_NEARBY)
	h.Subscribe(CellTopic(7), blocker, wire.Relation_NEARBY)
	h.Subscribe(CellTopic(7), self, wire.Relation_NEARBY)
	h.drain()
	expect(t, viewer, "d 2/7 1 NEARBY APPROX 10", "d 2/7 5 NEARBY APPROX 50")
	expect(t, blocker, "d 2/7 5 NEARBY APPROX 50") // block hides 1
	expect(t, self, "d 2/7 5 NEARBY APPROX 50")    // never yourself

	h.PublishCell(7, pos(1, 12, A))
	h.drain()
	expect(t, viewer, "d 2/7 1 NEARBY APPROX 12")
	expect(t, blocker)
	expect(t, self)

	h.LeaveCell(7, 1)
	h.LeaveCell(7, 1) // already gone
	h.LeaveCell(8, 1) // unknown cell
	h.drain()
	expect(t, viewer, "g 2/7 1")
	expect(t, blocker, "g 2/7 1") // gone for a uid it never saw is harmless; the outbox ignores it
	expect(t, self, "g 2/7 1")

	h.Unsubscribe(CellTopic(7), viewer)
	h.Unsubscribe(CellTopic(8), viewer)
	h.drain()
	expect(t, viewer, "g 2/7 5")
	h.Unsubscribe(CellTopic(7), blocker)
	h.Unsubscribe(CellTopic(7), self)
	h.LeaveCell(7, 5)
	h.drain()
	if n := topics(h); n != 0 {
		t.Fatalf("%d topics left", n)
	}
}

func TestViewportSwap(t *testing.T) {
	h := New(4, metrics.NewRegistry())
	v := newRec(9)
	h.PublishCell(1, pos(1, 10, A))
	h.PublishCell(2, pos(2, 20, A))
	h.drain()
	h.Subscribe(CellTopic(1), v, wire.Relation_NEARBY)
	h.drain()
	expect(t, v, "d 2/1 1 NEARBY APPROX 10")
	// Swap the viewport from cell 1 to cell 2.
	h.Unsubscribe(CellTopic(1), v)
	h.Subscribe(CellTopic(2), v, wire.Relation_NEARBY)
	h.drain()
	expect(t, v, "g 2/1 1", "d 2/2 2 NEARBY APPROX 20")
	h.PublishCell(1, pos(1, 11, A))
	h.drain()
	expect(t, v)
}

func TestAggregates(t *testing.T) {
	h := New(2, metrics.NewRegistry())
	v := newRec(9)
	h.JoinAgg(5, 1)
	h.JoinAgg(5, 1) // idempotent
	h.JoinAgg(5, 2)
	h.drain()
	h.Subscribe(AggTopic(5), v, wire.Relation_NEARBY)
	h.drain()
	expect(t, v, "a 5 2")
	for _, s := range h.shards {
		s.flushAggs()
	}
	expect(t, v, "a 5 2") // dirty from the joins
	for _, s := range h.shards {
		s.flushAggs()
	}
	expect(t, v) // unchanged: nothing
	h.LeaveAgg(5, 2)
	h.LeaveAgg(5, 3) // not a member
	h.LeaveAgg(6, 1) // unknown
	h.drain()
	for _, s := range h.shards {
		s.flushAggs()
	}
	expect(t, v, "a 5 1")
	h.Unsubscribe(AggTopic(5), v)
	h.LeaveAgg(5, 1)
	h.drain()
	for _, s := range h.shards {
		s.flushAggs()
	}
	expect(t, v)
	if n := topics(h); n != 0 {
		t.Fatalf("%d topics left", n)
	}
}

func TestPublishDroppedWhenShardFull(t *testing.T) {
	reg := metrics.NewRegistry()
	h := New(1, reg)
	for range QueueSize {
		h.PublishCell(1, pos(1, 1, A))
	}
	h.PublishCell(1, pos(1, 2, A))
	h.PublishUser(1, pos(1, 2, P), nil)
	if got := h.m.dropped.Value(); got != 2 {
		t.Fatalf("dropped %d, want 2", got)
	}
	var b strings.Builder
	reg.Render(&b)
	if !strings.Contains(b.String(), fmt.Sprintf("hub_queue_depth %d\n", QueueSize)) || !strings.Contains(b.String(), "hub_shards 1\n") {
		t.Fatalf("gauges:\n%s", b.String())
	}
	h.drain()
	if h.m.publishes.Value() != QueueSize {
		t.Fatalf("publishes %d", h.m.publishes.Value())
	}
}

func TestNewClampsShards(t *testing.T) {
	if n := len(New(0, metrics.NewRegistry()).shards); n != 1 {
		t.Fatalf("%d shards", n)
	}
}

func TestShardForSpreads(t *testing.T) {
	h := New(8, metrics.NewRegistry())
	used := map[*shard]bool{}
	for i := range uint64(256) {
		s := h.shardFor(CellTopic(i))
		if s != h.shardFor(CellTopic(i)) {
			t.Fatal("not stable")
		}
		used[s] = true
	}
	if len(used) != 8 {
		t.Fatalf("only %d of 8 shards used", len(used))
	}
}

// Live shards, many goroutines: exercised under -race.
func TestRegisterRunsShards(t *testing.T) {
	a := app.New(app.Config{})
	bus.Register(a)
	Register(a)
	h := app.MustLookup[*Hub](a)
	if h.br != nil {
		t.Fatal("single node must not bridge")
	}
	ctx, cancel := context.WithCancel(context.Background())
	var wg sync.WaitGroup
	for _, s := range h.shards {
		wg.Add(1)
		go func() { defer wg.Done(); s.run(ctx) }()
	}
	v := newRec(1000)
	h.Subscribe(AggTopic(3), v, wire.Relation_NEARBY)
	var pub sync.WaitGroup
	for p := range uint64(16) {
		pub.Add(1)
		go func() {
			defer pub.Done()
			h.SetPolicy(p, precise)
			h.Subscribe(UserTopic((p+1)%16), v, wire.Relation_FRIEND)
			h.JoinAgg(3, p)
			for i := range 50 {
				h.PublishUser(p, pos(p, int32(i), P), nil)
				h.PublishCell(p%4, pos(p, int32(i), A))
			}
			h.Offline(p)
		}()
	}
	pub.Wait()
	deadline := time.Now().Add(3 * time.Second)
	for {
		v.mu.Lock()
		got := slices.Contains(v.log, "a 3 16")
		v.mu.Unlock()
		if got {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("aggregate flush never reported 16 members")
		}
		time.Sleep(50 * time.Millisecond)
	}
	cancel()
	wg.Wait()
}

// remote is an in-process bus that claims to span nodes, so two hubs can bridge over it.
type remote struct{ *bus.InProc }

func (remote) Local() bool { return false }

func pair(t *testing.T) (a, b *Hub) {
	t.Helper()
	bs := remote{bus.NewInProc()}
	a, b = New(2, metrics.NewRegistry()), New(2, metrics.NewRegistry())
	a.br, b.br = newBridge(a, bs, "A"), newBridge(b, bs, "B")
	return a, b
}

func TestBridgeUserAcrossNodes(t *testing.T) {
	a, b := pair(t)
	friend, mate := newRec(2), newRec(3)
	a.SetPolicy(1, precise) // publisher on A
	a.drain()
	b.Subscribe(UserTopic(1), friend, wire.Relation_FRIEND)
	b.Subscribe(UserTopic(1), mate, wire.Relation_TEAMMATE)
	b.drain()

	info := &Info{DisplayName: "ann"}
	p1 := pos(1, 10, P)
	p1.Info = info
	a1 := pos(1, 11, A)
	a1.Info = info
	a.PublishUser(1, p1, a1)
	a.drain()
	b.drain()
	expect(t, friend, "d 1/1 1 FRIEND PRECISE 10")
	expect(t, mate, "d 1/1 1 TEAMMATE APPROX 11")

	// The receiving node keeps one Info per publisher while unchanged (pointer is the version).
	b.br.mu.Lock()
	i1 := b.br.infos[1]
	b.br.mu.Unlock()
	a.PublishUser(1, &Update{UID: 1, LatE7: 12, Tier: P, At: time.Now(), Info: &Info{DisplayName: "ann"}}, nil)
	b.drain()
	b.br.mu.Lock()
	if b.br.infos[1] != i1 || i1.DisplayName != "ann" {
		t.Fatal("unchanged info got a new pointer")
	}
	b.br.mu.Unlock()
	friend.take()

	// A policy change on A re-decides on B.
	a.SetPolicy(1, hidden)
	b.drain()
	expect(t, friend, "g 1/1 1")
	expect(t, mate, "g 1/1 1")
	a.SetPolicy(1, precise)
	a.PublishUser(1, pos(1, 13, P), nil)
	b.drain()
	expect(t, friend, "d 1/1 1 FRIEND PRECISE 13")
	expect(t, mate, "d 1/1 1 TEAMMATE APPROX 11")

	// Offline on A clears B's copy.
	a.Offline(1)
	b.drain()
	expect(t, friend, "g 1/1 1")
	expect(t, mate, "g 1/1 1")
	// After offline the next policy must count as a change on B.
	a.SetPolicy(1, precise)
	a.PublishUser(1, pos(1, 14, P), nil)
	b.drain()
	expect(t, friend, "d 1/1 1 FRIEND PRECISE 14")

	// The publisher's own node delivers once: its bus echo is ignored.
	local := newRec(5)
	a.Subscribe(UserTopic(1), local, wire.Relation_FRIEND)
	a.drain()
	local.take()
	a.PublishUser(1, pos(1, 15, P), nil)
	a.drain()
	expect(t, local, "d 1/1 1 FRIEND PRECISE 15")
}

func TestBridgeRefcountAndForget(t *testing.T) {
	a, b := pair(t)
	v1, v2 := newRec(2), newRec(3)
	b.Subscribe(CellTopic(7), v1, wire.Relation_NEARBY)
	b.Subscribe(CellTopic(7), v2, wire.Relation_NEARBY)
	b.Subscribe(AggTopic(7), v1, wire.Relation_NEARBY) // aggregates never cross the bus
	b.drain()
	v1.take()
	if b.br.refs["cell.7"] != 2 || len(b.br.unsubs) != 1 {
		t.Fatalf("refs %v unsubs %d", b.br.refs, len(b.br.unsubs))
	}
	a.PublishCell(7, pos(1, 10, A))
	b.drain()
	expect(t, v1, "d 2/7 1 NEARBY APPROX 10")
	expect(t, v2, "d 2/7 1 NEARBY APPROX 10")
	a.LeaveCell(7, 1)
	b.drain()
	expect(t, v1, "g 2/7 1")
	expect(t, v2, "g 2/7 1")
	a.PublishCell(7, pos(1, 11, A))
	b.drain()
	v1.take()
	v2.take()

	b.Unsubscribe(CellTopic(7), v1)
	b.drain()
	expect(t, v1, "g 2/7 1")
	b.Unsubscribe(CellTopic(7), v2) // last local interest: drop the bus subscription and remote state
	b.drain()
	expect(t, v2, "g 2/7 1")
	if len(b.br.refs) != 0 || len(b.br.unsubs) != 0 {
		t.Fatalf("refs %v unsubs %d", b.br.refs, len(b.br.unsubs))
	}
	a.PublishCell(7, pos(1, 12, A))
	b.drain()
	late := newRec(4)
	b.Subscribe(CellTopic(7), late, wire.Relation_NEARBY)
	b.drain()
	expect(t, late) // no stale remote position survived the gap

	// User topic: the last unsubscribe forgets a remote publisher's state.
	a.SetPolicy(1, precise)
	f := newRec(5)
	b.Subscribe(UserTopic(1), f, wire.Relation_FRIEND)
	a.PublishUser(1, pos(1, 20, P), nil)
	b.drain()
	expect(t, f, "d 1/1 1 FRIEND PRECISE 20")
	b.Unsubscribe(UserTopic(1), f)
	b.drain()
	f.take()
	b.br.mu.Lock()
	_, kept := b.br.pols[1]
	b.br.mu.Unlock()
	if kept {
		t.Fatal("remote policy kept after the last local subscriber left")
	}
	b.Subscribe(UserTopic(1), f, wire.Relation_FRIEND)
	b.drain()
	expect(t, f)
}

func TestBridgeIgnoresGarbage(t *testing.T) {
	_, b := pair(t)
	v := newRec(2)
	b.Subscribe(CellTopic(7), v, wire.Relation_NEARBY)
	b.drain()
	_ = b.br.bus.Publish("cell.7", []byte("not json"))
	_ = b.br.bus.Publish("cell.7", []byte(`{"n":"A","op":"cell"}`)) // no update
	_ = b.br.bus.Publish("cell.7", []byte(`{"n":"A","op":"what"}`))
	b.drain()
	expect(t, v)
}

func TestSubjects(t *testing.T) {
	for tp, want := range map[Topic]string{UserTopic(5): "u.5", CellTopic(6): "cell.6", AggTopic(7): ""} {
		if got := subject(tp); got != want {
			t.Errorf("subject(%v) = %q, want %q", tp, got, want)
		}
	}
	if encodeUpdate(nil) != nil {
		t.Error("encodeUpdate(nil)")
	}
}

// run starts h's shards until the test ends.
func run(t *testing.T, h *Hub) {
	ctx, cancel := context.WithCancel(context.Background())
	var wg sync.WaitGroup
	for _, s := range h.shards {
		wg.Add(1)
		go func() { defer wg.Done(); s.run(ctx) }()
	}
	t.Cleanup(func() { cancel(); wg.Wait() })
}

// await polls r until its log holds want (order ignored), or fails.
func await(t *testing.T, r *rec, want ...string) {
	t.Helper()
	slices.Sort(want)
	var got []string
	for deadline := time.Now().Add(2 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
		r.mu.Lock()
		got = slices.Clone(r.log)
		r.mu.Unlock()
		slices.Sort(got)
		if slices.Equal(got, want) {
			r.take()
			return
		}
	}
	t.Fatalf("viewer %d got\n  %s\nwant\n  %s", r.uid, strings.Join(got, "\n  "), strings.Join(want, "\n  "))
}

// A viewer on another node sees publishers at once (section 7.5), not at their next update,
// and only in the form the publisher's policy gives it: the precise fix of a publisher whose
// friends get approximate never crosses, a blocked publisher never shows.
func TestBridgeSnapshotAcrossNodes(t *testing.T) {
	a, b := pair(t)
	run(t, a)
	run(t, b)
	a.SetPolicy(1, precise)
	a.PublishUser(1, pos(1, 10, P), pos(1, 11, A))
	a.SetPolicy(2, approx)
	a.PublishUser(2, pos(2, 20, P), pos(2, 21, A))
	a.PublishCell(7, pos(2, 21, A))
	a.SetPolicy(3, approx)
	a.PublishCell(7, pos(3, 31, A))
	a.SetPolicy(4, hidden)
	a.PublishUser(4, pos(4, 40, P), pos(4, 41, A))
	time.Sleep(20 * time.Millisecond) // A's shards have taken the publishes

	friend, viewer := newRec(9), newRec(8, 3)
	for _, uid := range []uint64{1, 2, 4} {
		b.Subscribe(UserTopic(uid), friend, wire.Relation_FRIEND)
	}
	b.Subscribe(CellTopic(7), viewer, wire.Relation_NEARBY)
	await(t, friend, "d 1/1 1 FRIEND PRECISE 10", "d 1/2 2 FRIEND APPROX 21")
	await(t, viewer, "d 2/7 2 NEARBY APPROX 21")

	// A second local subscriber is served by B's own copy, which live traffic keeps current.
	late := newRec(7)
	b.Subscribe(CellTopic(7), late, wire.Relation_NEARBY)
	await(t, late, "d 2/7 2 NEARBY APPROX 21", "d 2/7 3 NEARBY APPROX 31")
	a.LeaveCell(7, 2)
	await(t, viewer, "g 2/7 2")
	await(t, late, "g 2/7 2")
}

// A snapshot is older than any live change that reached the shard after the subscribe.
func TestSnapshotYieldsToLiveChanges(t *testing.T) {
	h := New(1, metrics.NewRegistry())
	v := newRec(9)
	h.send(cmd{op: opSub, topic: CellTopic(7), sink: v, fetch: true})
	h.LeaveCell(7, 2) // left after the snapshot was taken
	h.PublishCell(7, pos(3, 32, A))
	h.send(cmd{op: opSnapshot, topic: CellTopic(7), snap: []*Update{pos(2, 21, A), pos(3, 31, A), pos(4, 41, A)}})
	h.drain()
	expect(t, v, "d 2/7 3 NEARBY APPROX 32", "d 2/7 4 NEARBY APPROX 41")

	f := newRec(8)
	h.send(cmd{op: opSub, topic: UserTopic(1), sink: f, rel: wire.Relation_FRIEND, fetch: true})
	h.Offline(1)
	h.send(cmd{op: opSnapshot, topic: UserTopic(1), policy: precise, precise: pos(1, 10, P)})
	h.drain()
	expect(t, f, "g 1/1 1") // the offline's own gone; the older snapshot shows nothing

	// After the subscription's bus interest ends, a late snapshot is dropped.
	h.send(cmd{op: opSub, topic: CellTopic(8), sink: v, fetch: true})
	h.PublishCell(8, pos(5, 50, A))
	h.send(cmd{op: opForget, topic: CellTopic(8)})
	h.send(cmd{op: opSnapshot, topic: CellTopic(8), snap: []*Update{pos(6, 60, A)}})
	h.drain()
	expect(t, v, "d 2/8 5 NEARBY APPROX 50")
}
