package push

import (
	"context"
	"io"
	"math/rand/v2"
	"net/http"
	"net/http/httptest"
	"os"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"waypoints/server/internal/geo"
)

// Recording, dedupe, preferences, mutes, the daily cap and token cleanup against the
// migrated local database (make dev). Runs only when WAYPOINTS_TEST_DB is set.

type dbFixture struct {
	s    *Service
	pool *pgxpool.Pool
	logs *strings.Builder

	mu   sync.Mutex
	sent []string // device tokens APNs was asked to deliver to
}

func newDB(t *testing.T) *dbFixture {
	t.Helper()
	url := os.Getenv("WAYPOINTS_TEST_DB")
	if url == "" {
		t.Skip("WAYPOINTS_TEST_DB not set")
	}
	cfg := configured(t)
	cfg.DatabaseURL = url
	_, s, logs := newApp(t, cfg)
	f := &dbFixture{s: s, pool: s.store.Pool(), logs: logs}
	s.client = &http.Client{Transport: roundTrip(func(r *http.Request) (*http.Response, error) {
		tok := strings.TrimPrefix(r.URL.Path, "/3/device/")
		f.mu.Lock()
		f.sent = append(f.sent, tok)
		f.mu.Unlock()
		code, body := 200, `{}`
		if strings.HasPrefix(tok, "dead") {
			code, body = 410, `{"reason":"Unregistered"}`
		}
		return &http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(body))}, nil
	})}
	return f
}

func (f *dbFixture) exec(t *testing.T, q string, args ...any) {
	t.Helper()
	if _, err := f.pool.Exec(context.Background(), q, args...); err != nil {
		t.Fatalf("%s: %v", q, err)
	}
}

func (f *dbFixture) user(t *testing.T, name string) string {
	t.Helper()
	ctx := context.Background()
	var id string
	if err := f.pool.QueryRow(ctx, `insert into auth.users (id, raw_user_meta_data)
		values (gen_random_uuid(), jsonb_build_object('display_name', $1::text, 'birth_year', 1990)) returning id::text`,
		name).Scan(&id); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = f.pool.Exec(ctx, `delete from auth.users where id = $1`, id) })
	return id
}

// device registers a token for user; the token names the user so assertions read plainly.
func (f *dbFixture) device(t *testing.T, user, token string) {
	f.exec(t, `insert into public.device_tokens (user_id, apns_token, environment) values ($1, $2, 'sandbox')`, user, token)
}

func (f *dbFixture) count(t *testing.T, user, kind string) int {
	t.Helper()
	var n int
	if err := f.pool.QueryRow(context.Background(), `select count(*) from public.notifications where user_id = $1 and kind = $2`,
		user, kind).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

func (f *dbFixture) takeSent() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	out := f.sent
	f.sent = nil
	slices.Sort(out)
	return out
}

func TestDBSend(t *testing.T) {
	f := newDB(t)
	ctx := context.Background()
	actor, plain, blocked, muted, prefOff, mutedThread := f.user(t, "Actor"), f.user(t, "Plain"), f.user(t, "Blocked"),
		f.user(t, "Muted"), f.user(t, "PrefOff"), f.user(t, "MutedThread")
	thread := "6f1c1d1e-0000-4000-8000-0000000000ff"
	for u, tok := range map[string]string{actor: "actor", plain: "plain", blocked: "blocked", muted: "muted",
		prefOff: "prefoff", mutedThread: "mutedthread"} {
		f.device(t, u, tok+"-"+u[:8])
	}
	f.exec(t, `insert into public.blocks (blocker_id, blocked_id) values ($1, $2)`, blocked, actor)
	f.exec(t, `insert into public.mutes (owner_id, target_kind, target_id) values ($1, 'user', $2)`, muted, actor)
	f.exec(t, `insert into public.mutes (owner_id, target_kind, target_id) values ($1, 'thread', $2)`, mutedThread, thread)
	f.exec(t, `insert into public.notification_prefs (user_id, messages) values ($1, false)
		on conflict (user_id) do update set messages = false`, prefOff)

	all := []string{actor, plain, blocked, muted, prefOff, mutedThread}
	n := Note{Kind: Messages, Title: "Actor", Body: "hi", URL: "waypoints://thread/" + thread, ActorID: actor, Dedupe: "dm:" + thread}
	f.s.Send(ctx, all, n)
	// Recorded for everyone but the actor, the block and the mutes; pushed to those minus
	// the one with messages turned off.
	for u, want := range map[string]int{actor: 0, plain: 1, blocked: 0, muted: 0, prefOff: 1, mutedThread: 0} {
		if got := f.count(t, u, "dm"); got != want {
			t.Errorf("%s has %d dm rows, want %d", u[:8], got, want)
		}
	}
	if got := f.takeSent(); !slices.Equal(got, []string{"plain-" + plain[:8]}) {
		t.Errorf("pushed to %v", got)
	}
	// The same event again records and pushes nothing.
	f.s.Send(ctx, all, n)
	if got := f.takeSent(); len(got) != 0 || f.count(t, plain, "dm") != 1 {
		t.Errorf("repeat pushed to %v", got)
	}
	// Recorded by a trigger: Send only pushes, still honouring mutes and preferences.
	n.Recorded, n.Dedupe = true, ""
	f.s.Send(ctx, all, n)
	if got := f.takeSent(); !slices.Equal(got, []string{"actor-" + actor[:8], "blocked-" + blocked[:8], "plain-" + plain[:8]}) {
		t.Errorf("recorded send pushed to %v", got)
	}
	if f.count(t, plain, "dm") != 1 {
		t.Error("a recorded note was written again")
	}

	// A dead token is deleted.
	f.device(t, plain, "dead-"+plain[:8])
	f.s.Send(ctx, []string{plain}, Note{Kind: Messages, Title: "x", Recorded: true})
	var left int
	if err := f.pool.QueryRow(ctx, `select count(*) from public.device_tokens where user_id = $1`, plain).Scan(&left); err != nil || left != 1 {
		t.Fatalf("tokens left %d (%v)", left, err)
	}
	if got := f.takeSent(); !slices.Equal(got, []string{"dead-" + plain[:8], "plain-" + plain[:8]}) {
		t.Errorf("pushed to %v", got)
	}

	// Unconfigured APNs records but sends nothing.
	f.s.key = nil
	f.s.Send(ctx, []string{plain}, Note{Kind: Messages, Title: "y", Dedupe: "unconfigured"})
	if got := f.takeSent(); len(got) != 0 || f.count(t, plain, "dm") != 2 {
		t.Errorf("unconfigured: sent %v, rows %d", got, f.count(t, plain, "dm"))
	}
	// Everyone dropped by record: nothing more to do.
	f.s.Send(ctx, []string{actor}, Note{Kind: Messages, ActorID: actor})
}

func TestDBMeetNearbyAndCap(t *testing.T) {
	f := newDB(t)
	ctx := context.Background()
	host, near, wide, far, off, capped, blocker := f.user(t, "Host"), f.user(t, "Near"), f.user(t, "Wide"), f.user(t, "Far"),
		f.user(t, "Off"), f.user(t, "Capped"), f.user(t, "Blocker")
	lat, lng := -55-rand.Float64()*5, -100-rand.Float64()*5 // open ocean
	at := func(u string, dLat float64, notify bool, km int) {
		f.exec(t, `insert into public.user_presence_cell (user_id, h3_r7) values ($1, $2)
			on conflict (user_id) do update set h3_r7 = excluded.h3_r7`, u, int64(geo.Cell(geo.E7(lat+dLat), geo.E7(lng), geo.ResCell)))
		f.exec(t, `insert into public.privacy_settings (user_id, notify_meets_nearby, notify_radius_km) values ($1, $2, $3)
			on conflict (user_id) do update set notify_meets_nearby = excluded.notify_meets_nearby,
			notify_radius_km = excluded.notify_radius_km`, u, notify, km)
	}
	at(host, 0, true, 15)    // the host is never told of their own meet
	at(near, 0.05, true, 15) // ~5.5 km
	at(wide, 0.3, true, 50)  // ~33 km, inside a 50 km radius
	at(far, 0.3, true, 15)   // ~33 km, outside 15
	at(off, 0, false, 15)    // turned off
	at(capped, 0, true, 15)  // already had three today
	at(blocker, 0, true, 15) // blocked the host
	f.exec(t, `insert into public.blocks (blocker_id, blocked_id) values ($1, $2)`, blocker, host)
	for i := range meetsNearbyPerDay {
		f.exec(t, `insert into public.notifications (user_id, kind, title, dedupe_key) values ($1, 'meet_nearby', 'Earlier', $2)`,
			capped, "earlier:"+string(rune('a'+i)))
	}

	meet := "6f1c1d1e-0000-4000-8000-" + host[24:]
	f.s.MeetNearby(ctx, host, meet, "Night meet", geo.E7(lat), geo.E7(lng))
	for u, want := range map[string]int{host: 0, near: 1, wide: 1, far: 0, off: 0, capped: meetsNearbyPerDay, blocker: 0} {
		if got := f.count(t, u, "meet_nearby"); got != want {
			t.Errorf("%s has %d meet_nearby rows, want %d", u[:8], got, want)
		}
	}
	// Once per meet.
	f.s.MeetNearby(ctx, host, meet, "Night meet", geo.E7(lat), geo.E7(lng))
	if f.count(t, near, "meet_nearby") != 1 {
		t.Error("meets nearby repeated")
	}
	// Three a day.
	for i := range 2 {
		other := "6f1c1d1e-0000-4000-8001-" + host[24:]
		other = other[:len(other)-1] + string(rune('a'+i))
		f.s.MeetNearby(ctx, host, other, "Another", geo.E7(lat), geo.E7(lng))
	}
	if got := f.count(t, near, "meet_nearby"); got != meetsNearbyPerDay {
		t.Errorf("near has %d after four meets, want the cap %d", got, meetsNearbyPerDay)
	}
}

func TestDBMeetChangedAndNotify(t *testing.T) {
	f := newDB(t)
	ctx := context.Background()
	host, going, maybe := f.user(t, "Host"), f.user(t, "Going"), f.user(t, "Maybe")
	var meet string
	if err := f.pool.QueryRow(ctx, `insert into public.meets (host_id, title, geom, starts_at, ends_at)
		values ($1, 'Changed', st_setsrid(st_makepoint(1, 1), 4326)::geography, now() + interval '1 day', now() + interval '25 hours')
		returning id::text`, host).Scan(&meet); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = f.pool.Exec(ctx, `delete from public.meets where id = $1`, meet) })
	f.exec(t, `insert into public.meet_rsvps (meet_id, user_id, status) values ($1, $2, 'going'), ($1, $3, 'maybe')`, meet, going, maybe)
	f.device(t, going, "going-"+going[:8])
	f.s.MeetChanged(ctx, meet, "Changed", "New time: Sat 9:00 PM")
	for _, u := range []string{going, maybe} {
		if f.count(t, u, "meet_changed") != 1 {
			t.Errorf("%s not told", u[:8])
		}
	}
	if got := f.takeSent(); !slices.Equal(got, []string{"going-" + going[:8]}) {
		t.Errorf("pushed to %v", got)
	}

	// /internal/notify names the actor from their profile and only pushes.
	r := httptest.NewRequest("POST", "/internal/notify", strings.NewReader(
		`{"kind":"friend_request","recipient_id":"`+going+`","actor_id":"`+host+`"}`))
	r.Header.Set("X-Waypoints-Secret", "shh")
	w := httptest.NewRecorder()
	f.s.handleNotify(w, r)
	if w.Code != http.StatusAccepted {
		t.Fatalf("notify %d", w.Code)
	}
	var got []string
	for deadline := time.Now().Add(10 * time.Second); len(got) == 0 && time.Now().Before(deadline); {
		time.Sleep(20 * time.Millisecond)
		got = f.takeSent()
	}
	if !slices.Equal(got, []string{"going-" + going[:8]}) || f.count(t, going, "friend_request") != 0 {
		t.Errorf("notify pushed to %v", got)
	}
}
