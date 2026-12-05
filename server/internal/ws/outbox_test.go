package ws

import (
	"slices"
	"testing"
	"time"

	"waypoints/server/internal/hub"
	"waypoints/server/internal/wire"
)

var (
	userSrc = hub.UserTopic(1)
	cellSrc = hub.CellTopic(7)
	t0      = time.Unix(1_000_000, 0)
)

func upd(uid uint64, lat int32, tier wire.Tier, at time.Time, info *hub.Info) *hub.Update {
	return &hub.Update{UID: uid, LatE7: lat, Tier: tier, At: at, Info: info, OriginMs: 77}
}

func byUID(b *wire.Batch) map[uint64]*wire.EntityUpdate {
	m := map[uint64]*wire.EntityUpdate{}
	for _, u := range b.GetUpdates() {
		m[u.Uid] = u
	}
	return m
}

func TestOutboxConflatesNewestWins(t *testing.T) {
	o := newOutbox(9, nil, func() {})
	if o.take(t0, false) != nil {
		t.Fatal("empty outbox produced a batch")
	}
	info := &hub.Info{DisplayName: "ann", CarLabel: "car", MarkerIcon: "coupe", PaintRGB: 0xff}
	for i := range int32(5) {
		o.Deliver(userSrc, wire.Relation_FRIEND, upd(1, i, wire.Tier_PRECISE, t0, info))
	}
	o.Deliver(userSrc, wire.Relation_FRIEND, upd(9, 1, wire.Tier_PRECISE, t0, nil)) // self: ignored
	if o.depth() != 1 {
		t.Fatalf("depth %d", o.depth())
	}
	b := o.take(t0.Add(1250*time.Millisecond), false)
	if len(b.Updates) != 1 {
		t.Fatalf("updates %v", b.Updates)
	}
	u := b.Updates[0]
	if u.LatE7 != 4 || u.AgeDs != 12 || u.OriginMs != 0 || u.Info == nil ||
		u.Info.DisplayName != "ann" || u.Info.CarLabel != "car" || u.Info.Relation != wire.Relation_FRIEND || u.Info.PaintRgb != 0xff {
		t.Fatalf("update %v", u)
	}
	if b.ServerMs != uint64(t0.Add(1250*time.Millisecond).UnixMilli()) {
		t.Fatalf("server ms %d", b.ServerMs)
	}
	// Info only on first appearance and when it changes.
	o.Deliver(userSrc, wire.Relation_FRIEND, upd(1, 5, wire.Tier_PRECISE, t0, info))
	if u := o.take(t0, true).Updates[0]; u.Info != nil || u.OriginMs != 77 {
		t.Fatalf("repeat info or bench origin missing: %v", u)
	}
	info2 := &hub.Info{DisplayName: "ann2"}
	o.Deliver(userSrc, wire.Relation_FRIEND, upd(1, 6, wire.Tier_PRECISE, t0, info2))
	if u := o.take(t0, false).Updates[0]; u.Info.GetDisplayName() != "ann2" {
		t.Fatalf("changed info not sent: %v", u)
	}
}

func TestOutboxPreciseBeatsApproxAndDowngrades(t *testing.T) {
	o := newOutbox(9, nil, func() {})
	info := &hub.Info{DisplayName: "ann", CarLabel: "car"}
	o.Deliver(userSrc, wire.Relation_FRIEND, upd(1, 100, wire.Tier_PRECISE, t0, info))
	o.Deliver(cellSrc, wire.Relation_NEARBY, upd(1, 200, wire.Tier_APPROX, t0.Add(time.Second), info))
	u := o.take(t0, false).Updates[0]
	if u.Tier != wire.Tier_PRECISE || u.LatE7 != 100 || u.Info.Relation != wire.Relation_FRIEND {
		t.Fatalf("a newer approx displaced precise: %v", u)
	}
	// A newer nearby approx alone does not queue anything while precise is held.
	o.Deliver(cellSrc, wire.Relation_NEARBY, upd(1, 201, wire.Tier_APPROX, t0.Add(2*time.Second), info))
	if o.take(t0, false) != nil {
		t.Fatal("approx queued under a precise source")
	}
	// The precise source goes: the client is downgraded, not left on a precise fix.
	o.Gone(userSrc, 1)
	b := o.take(t0, false)
	if len(b.Gone) != 0 || len(b.Updates) != 1 {
		t.Fatalf("batch %v", b)
	}
	u = b.Updates[0]
	if u.Tier != wire.Tier_APPROX || u.LatE7 != 201 || u.Info == nil || u.Info.Relation != wire.Relation_NEARBY || u.Info.DisplayName != "" || u.Info.CarLabel != "" {
		t.Fatalf("downgrade %v (strangers must get no name)", u)
	}
	// Last source goes: gone.
	o.Gone(cellSrc, 1)
	o.Gone(cellSrc, 1)  // twice
	o.Gone(userSrc, 42) // unknown uid
	b = o.take(t0, false)
	if !slices.Equal(b.Gone, []uint64{1}) || len(b.Updates) != 0 {
		t.Fatalf("batch %v", b)
	}
	// Reappearing carries info again.
	o.Deliver(cellSrc, wire.Relation_NEARBY, upd(1, 1, wire.Tier_APPROX, t0, info))
	if u := o.take(t0, false).Updates[0]; u.Info == nil {
		t.Fatal("info missing after gone")
	}
}

func TestOutboxGoneForUnsentIsSilent(t *testing.T) {
	o := newOutbox(9, nil, func() {})
	o.Deliver(cellSrc, wire.Relation_NEARBY, upd(1, 1, wire.Tier_APPROX, t0, nil))
	o.Gone(cellSrc, 1) // never sent to the client
	if b := o.take(t0, false); b != nil {
		t.Fatalf("batch %v", b)
	}
	// Gone then deliver within one tick: just the update.
	o.Deliver(cellSrc, wire.Relation_NEARBY, upd(1, 1, wire.Tier_APPROX, t0, nil))
	o.take(t0, false)
	o.Gone(cellSrc, 1)
	o.Deliver(cellSrc, wire.Relation_NEARBY, upd(1, 2, wire.Tier_APPROX, t0, nil))
	b := o.take(t0, false)
	if len(b.Gone) != 0 || len(b.Updates) != 1 || b.Updates[0].Info.GetRelation() != wire.Relation_NEARBY {
		t.Fatalf("batch %v", b)
	}
	// Gone from a source that never showed the uid changes nothing.
	o.Gone(userSrc, 1)
	if b := o.take(t0, false); b != nil {
		t.Fatalf("batch %v", b)
	}
}

func TestOutboxDropSource(t *testing.T) {
	o := newOutbox(9, nil, func() {})
	cv := hub.Topic{Kind: KindConvoy, Key: 1}
	o.Deliver(cv, wire.Relation_CONVOY, upd(1, 1, wire.Tier_PRECISE, t0, nil))
	o.Deliver(cv, wire.Relation_CONVOY, upd(2, 2, wire.Tier_PRECISE, t0, nil))
	o.Deliver(cellSrc, wire.Relation_NEARBY, upd(2, 3, wire.Tier_APPROX, t0, nil))
	o.Deliver(userSrc, wire.Relation_FRIEND, upd(3, 3, wire.Tier_PRECISE, t0, nil))
	o.take(t0, false)
	o.DropSource(cv)
	b := o.take(t0, false)
	if !slices.Equal(b.Gone, []uint64{1}) || len(b.Updates) != 1 || b.Updates[0].Uid != 2 || b.Updates[0].Tier != wire.Tier_APPROX {
		t.Fatalf("batch %v", b)
	}
}

func TestOutboxAggregatesAndBlocks(t *testing.T) {
	o := newOutbox(9, []uint64{4, 5}, func() {})
	if !o.Blocks(4) || !o.Blocks(5) || o.Blocks(6) || o.ViewerUID() != 9 {
		t.Fatal("blocks")
	}
	o.SetBlocked(nil)
	if o.Blocks(4) {
		t.Fatal("block set not replaced")
	}
	o.Aggregate(hub.AggTopic(5), 5, 3)
	o.Aggregate(hub.AggTopic(5), 5, 4)
	b := o.take(t0, false)
	if len(b.Aggregates) != 1 || b.Aggregates[0].H3 != 5 || b.Aggregates[0].Count != 4 {
		t.Fatalf("aggs %v", b.Aggregates)
	}
}

func TestOutboxReliableOverflowOnce(t *testing.T) {
	n := 0
	o := newOutbox(9, nil, func() { n++ })
	for range ReliableQueue {
		o.Enqueue([]byte{1})
	}
	if n != 0 || o.depth() != ReliableQueue {
		t.Fatalf("overflowed early: %d depth %d", n, o.depth())
	}
	o.Enqueue([]byte{2})
	o.Enqueue([]byte{3})
	if n != 1 {
		t.Fatalf("overflow called %d times", n)
	}
}

func TestOutboxSignalCoalesces(t *testing.T) {
	o := newOutbox(9, nil, func() {})
	o.Deliver(cellSrc, wire.Relation_NEARBY, upd(1, 1, wire.Tier_APPROX, t0, nil))
	o.Deliver(cellSrc, wire.Relation_NEARBY, upd(2, 1, wire.Tier_APPROX, t0, nil))
	<-o.signal
	select {
	case <-o.signal:
		t.Fatal("signal not coalesced")
	default:
	}
}

func TestAgeDsAndTierRank(t *testing.T) {
	if ageDs(t0, t0.Add(time.Second)) != 0 || ageDs(t0.Add(time.Second), t0) != 10 {
		t.Fatal("ageDs")
	}
	if tierRank(wire.Tier_PRECISE) <= tierRank(wire.Tier_APPROX) || tierRank(wire.Tier_APPROX) <= tierRank(wire.Tier_TIER_UNSPECIFIED) {
		t.Fatal("tierRank")
	}
	if i := infoFor(nil, wire.Relation_FRIEND); i.Relation != wire.Relation_FRIEND || i.DisplayName != "" {
		t.Fatal("infoFor(nil)")
	}
}
