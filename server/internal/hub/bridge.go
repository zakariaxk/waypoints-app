package hub

import (
	"context"
	"encoding/json"
	"strconv"
	"sync"
	"time"

	"waypoints/server/internal/bus"
	"waypoints/server/internal/privacy"
	"waypoints/server/internal/wire"
)

// bridge carries location between nodes over the bus (section 7.6). A node subscribes to
// u.<uid> and cell.<h3> only while it has a local subscriber to that topic, so updates for
// topics nobody watches elsewhere stay on the publisher's node. Received updates are fed to
// the local shards and never re-published.
type bridge struct {
	h    *Hub
	bus  bus.Bus
	node string

	mu     sync.Mutex
	refs   map[string]int
	unsubs map[string]func()
	infos  map[uint64]*Info
	pols   map[uint64]privacy.Policy      // remote publishers, as last received
	local  map[uint64]privacy.Policy      // local publishers, sent with every update
	whos   map[string]func()              // who.* subjects this node answers
	cells  map[uint64]map[uint64]struct{} // local publishers per cell
}

// WhoWindow is how long a node collects replies to a snapshot request (section 7.5).
const WhoWindow = 50 * time.Millisecond

func whoSubject(t Topic) string { return "who." + subject(t) }

func (b *bridge) setLocalPolicy(uid uint64, p privacy.Policy) {
	b.mu.Lock()
	b.local[uid] = p
	b.answer(UserTopic(uid), true)
	b.mu.Unlock()
}

// answer starts or stops answering snapshot requests for t. Call with b.mu held.
func (b *bridge) answer(t Topic, on bool) {
	s := whoSubject(t)
	un := b.whos[s]
	switch {
	case on && un == nil:
		if un, err := b.bus.Subscribe(s, func(m bus.Msg) { b.reply(t, m) }); err == nil {
			b.whos[s] = un
		}
	case !on && un != nil:
		un()
		delete(b.whos, s)
	}
}

// joinCell and leaveCell track the local publishers in a cell, so the node answers
// who.cell.<h3> exactly while it holds one.
func (b *bridge) joinCell(h3, uid uint64) {
	b.mu.Lock()
	defer b.mu.Unlock()
	pubs := b.cells[h3]
	if pubs == nil {
		pubs = map[uint64]struct{}{}
		b.cells[h3] = pubs
		b.answer(CellTopic(h3), true)
	}
	pubs[uid] = struct{}{}
}

func (b *bridge) leaveCell(h3, uid uint64) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if pubs := b.cells[h3]; pubs != nil {
		delete(pubs, uid)
		if len(pubs) == 0 {
			delete(b.cells, h3)
			b.answer(CellTopic(h3), false)
		}
	}
}

// reply answers another node's snapshot request with what this node's shard holds for its
// local publishers: the same forms and policy a live update carries, so the asking node
// applies privacy and blocks exactly as it does for live traffic.
func (b *bridge) reply(t Topic, m bus.Msg) {
	var q remoteMsg
	if m.Reply == nil || json.Unmarshal(m.Data, &q) != nil || q.Node == b.node {
		return
	}
	ch := make(chan []*Update, 1)
	select {
	case b.h.shardFor(t).in <- cmd{op: opWho, topic: t, who: ch}:
	default:
		return
	}
	var held []*Update
	select {
	case held = <-ch:
	case <-time.After(WhoWindow):
		return
	}
	var out []remoteMsg
	if t.Kind == KindUser {
		if held[0] == nil && held[1] == nil {
			return
		}
		p := b.localPolicy(t.Key)
		out = append(out, remoteMsg{Node: b.node, Op: "user", UID: t.Key, Precise: encodeUpdate(held[0]), Approx: encodeUpdate(held[1]), Policy: &p})
	} else {
		for _, u := range held {
			out = append(out, remoteMsg{Node: b.node, Op: "cell", UID: u.UID, Precise: encodeUpdate(u)})
		}
	}
	if data, err := json.Marshal(out); err == nil {
		m.Reply(data)
	}
}

// fetch asks the other nodes for t's current state and hands it to the shard as a snapshot.
func (b *bridge) fetch(t Topic) {
	q, _ := json.Marshal(remoteMsg{Node: b.node, Op: "who"})
	replies, _ := b.bus.Request(context.Background(), whoSubject(t), q, WhoWindow)
	c := cmd{op: opSnapshot, topic: t}
	for _, r := range replies {
		var ms []remoteMsg
		if json.Unmarshal(r, &ms) != nil {
			continue
		}
		for _, m := range ms {
			switch {
			case t.Kind == KindCell && m.Op == "cell" && m.Precise != nil:
				c.snap = append(c.snap, b.decodeUpdate(m.Precise))
			case t.Kind == KindUser && m.Op == "user" && m.Policy != nil && m.UID == t.Key && c.precise == nil && c.approx == nil:
				c.policy, c.precise, c.approx = *m.Policy, b.decodeUpdate(m.Precise), b.decodeUpdate(m.Approx)
			}
		}
	}
	b.h.send(c)
}

func (b *bridge) localPolicy(uid uint64) privacy.Policy {
	b.mu.Lock()
	defer b.mu.Unlock()
	if p, ok := b.local[uid]; ok {
		return p
	}
	return privacy.HiddenPolicy
}

type remoteUpdate struct {
	UID      uint64    `json:"u"`
	LatE7    int32     `json:"la"`
	LngE7    int32     `json:"ln"`
	Heading  uint32    `json:"h"`
	Tier     wire.Tier `json:"t"`
	AtMs     int64     `json:"at"`
	OriginMs uint64    `json:"o,omitempty"`
	Info     *Info     `json:"i,omitempty"`
}

type remoteMsg struct {
	Node    string          `json:"n"`
	Op      string          `json:"op"` // user, policy, offline, cell, leave
	UID     uint64          `json:"uid"`
	Precise *remoteUpdate   `json:"p,omitempty"`
	Approx  *remoteUpdate   `json:"a,omitempty"`
	Policy  *privacy.Policy `json:"pol,omitempty"`
}

func newBridge(h *Hub, b bus.Bus, node string) *bridge {
	return &bridge{h: h, bus: b, node: node, refs: map[string]int{}, unsubs: map[string]func(){},
		infos: map[uint64]*Info{}, pols: map[uint64]privacy.Policy{}, local: map[uint64]privacy.Policy{},
		whos: map[string]func(){}, cells: map[uint64]map[uint64]struct{}{}}
}

func subject(t Topic) string {
	switch t.Kind {
	case KindUser:
		return "u." + strconv.FormatUint(t.Key, 10)
	case KindCell:
		return "cell." + strconv.FormatUint(t.Key, 10)
	}
	return ""
}

func encodeUpdate(u *Update) *remoteUpdate {
	if u == nil {
		return nil
	}
	return &remoteUpdate{UID: u.UID, LatE7: u.LatE7, LngE7: u.LngE7, Heading: u.Heading, Tier: u.Tier,
		AtMs: u.At.UnixMilli(), OriginMs: u.OriginMs, Info: u.Info}
}

// decodeUpdate reuses one *Info per publisher while it is unchanged, because outboxes treat
// the pointer as the info version.
func (b *bridge) decodeUpdate(r *remoteUpdate) *Update {
	if r == nil {
		return nil
	}
	b.mu.Lock()
	info := b.infos[r.UID]
	if r.Info != nil && (info == nil || *info != *r.Info) {
		info = r.Info
		b.infos[r.UID] = info
	}
	b.mu.Unlock()
	return &Update{UID: r.UID, LatE7: r.LatE7, LngE7: r.LngE7, Heading: r.Heading, Tier: r.Tier,
		At: time.UnixMilli(r.AtMs), OriginMs: r.OriginMs, Info: info, Remote: true}
}

func (b *bridge) publish(t Topic, m remoteMsg) {
	m.Node = b.node
	if data, err := json.Marshal(m); err == nil {
		_ = b.bus.Publish(subject(t), data)
	}
}

// ref tracks local interest in a topic and keeps the bus subscription in step. It reports
// whether it just made the subscription.
func (b *bridge) ref(t Topic, delta int) (made bool) {
	s := subject(t)
	if s == "" {
		return false
	}
	b.mu.Lock()
	b.refs[s] += delta
	var drop *cmd
	switch n := b.refs[s]; {
	case n > 0 && b.unsubs[s] == nil:
		if un, err := b.bus.Subscribe(s, func(m bus.Msg) { b.ingest(t, m.Data) }); err == nil {
			b.unsubs[s] = un
			made = true
		}
	case n <= 0:
		delete(b.refs, s)
		if un := b.unsubs[s]; un != nil {
			un()
			delete(b.unsubs, s)
			// Nothing keeps what other nodes published here current from now on. Drop it, so
			// a later subscriber is never shown a position its publisher has since hidden.
			if t.Kind == KindCell {
				drop = &cmd{op: opForget, topic: t}
			} else if _, here := b.local[t.Key]; !here {
				delete(b.pols, t.Key)
				delete(b.infos, t.Key)
				drop = &cmd{op: opOffline, topic: t}
			}
		}
	}
	b.mu.Unlock()
	// `h.send` blocks on a bounded shard queue; never call it holding b.mu.
	if drop != nil {
		b.h.send(*drop)
	}
	return made
}

func (b *bridge) ingest(t Topic, data []byte) {
	var m remoteMsg
	if json.Unmarshal(data, &m) != nil || m.Node == b.node {
		return
	}
	h := b.h
	if m.Policy != nil {
		b.mu.Lock()
		old, seen := b.pols[m.UID]
		changed := !seen || old != *m.Policy
		b.pols[m.UID] = *m.Policy
		b.mu.Unlock()
		if changed {
			h.send(cmd{op: opPolicy, topic: UserTopic(m.UID), policy: *m.Policy})
		}
	}
	switch m.Op {
	case "user":
		h.trySend(cmd{op: opPublishUser, topic: t, precise: b.decodeUpdate(m.Precise), approx: b.decodeUpdate(m.Approx)})
	case "offline":
		b.mu.Lock()
		delete(b.pols, m.UID) // the shard forgets the policy too; the next one must count as a change
		delete(b.infos, m.UID)
		b.mu.Unlock()
		h.send(cmd{op: opOffline, topic: t})
	case "cell":
		if u := b.decodeUpdate(m.Precise); u != nil {
			h.trySend(cmd{op: opPublishCell, topic: t, precise: u})
		}
	case "leave":
		h.send(cmd{op: opLeaveCell, topic: t, uid: m.UID})
	}
}
