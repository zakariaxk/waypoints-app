package help

import (
	"context"
	"encoding/json"
	"fmt"
	"math/rand/v2"
	"net/http"
	"os"
	"slices"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"waypoints/server/internal/geo"
)

// The lifecycle against the migrated local database (make dev), with PostGIS. The tests
// run only when WAYPOINTS_TEST_DB holds its URL, e.g.
// postgresql://postgres:postgres@127.0.0.1:54322/postgres.

type dbNode struct {
	*node
	pool *pgxpool.Pool
}

func newDBNode(t *testing.T) *dbNode {
	t.Helper()
	url := os.Getenv("WAYPOINTS_TEST_DB")
	if url == "" {
		t.Skip("WAYPOINTS_TEST_DB not set")
	}
	n := startNode(t, url)
	pool := n.store.Pool()
	if pool == nil {
		t.Fatal("store fell back to memory")
	}
	return &dbNode{n, pool}
}

func (d *dbNode) exec(t *testing.T, q string, args ...any) {
	t.Helper()
	if _, err := d.pool.Exec(context.Background(), q, args...); err != nil {
		t.Fatalf("%s: %v", q, err)
	}
}

// user inserts an auth user (the signup trigger writes the profile), deleted after the test.
func (d *dbNode) user(t *testing.T, name string) string {
	t.Helper()
	ctx := context.Background()
	var id string
	if err := d.pool.QueryRow(ctx, `insert into auth.users (id, raw_user_meta_data)
		values (gen_random_uuid(), jsonb_build_object('display_name', $1::text, 'birth_year', 1990)) returning id::text`,
		name).Scan(&id); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = d.pool.Exec(ctx, `delete from auth.users where id = $1`, id) })
	return id
}

func (d *dbNode) friends(t *testing.T, a, b string) {
	d.exec(t, `insert into public.friendships (requester_id, addressee_id, status) values ($1, $2, 'accepted')`, a, b)
}

// at puts the user's presence cell on a point.
func (d *dbNode) at(t *testing.T, user string, lat, lng float64) {
	d.exec(t, `insert into public.user_presence_cell (user_id, h3_r7) values ($1, $2)
		on conflict (user_id) do update set h3_r7 = excluded.h3_r7`, user, int64(geo.Cell(geo.E7(lat), geo.E7(lng), geo.ResCell)))
}

func decode[T any](t *testing.T, code int, raw string, want int) T {
	t.Helper()
	if code != want {
		t.Fatalf("code %d (%s), want %d", code, raw, want)
	}
	var v T
	if err := json.Unmarshal([]byte(raw), &v); err != nil {
		t.Fatalf("%s: %v", raw, err)
	}
	return v
}

// has reports whether user has the Activity row with dedupe key dedupe.
func (d *dbNode) has(t *testing.T, user, dedupe string) bool {
	t.Helper()
	var ok bool
	if err := d.pool.QueryRow(context.Background(), `select exists (select 1 from public.notifications
		where user_id = $1 and dedupe_key = $2)`, user, dedupe).Scan(&ok); err != nil {
		t.Fatal(err)
	}
	return ok
}

// notified waits up to 10 s for the row (pushes are sent in the background).
func (d *dbNode) notified(t *testing.T, user, dedupe string) bool {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for !d.has(t, user, dedupe) {
		if time.Now().After(deadline) {
			return false
		}
		time.Sleep(20 * time.Millisecond)
	}
	return true
}

func sameSet(a, b []uint64) bool {
	a, b = slices.Clone(a), slices.Clone(b)
	slices.Sort(a)
	slices.Sort(b)
	return slices.Equal(a, b)
}

func TestDBHelpLifecycle(t *testing.T) {
	d := newDBNode(t)
	me, friend, mate, stranger, blocker, far := d.user(t, "Priya"), d.user(t, "Friend"), d.user(t, "Mate"),
		d.user(t, "Stranger"), d.user(t, "Blocker"), d.user(t, "Far")
	// A random spot in the South Pacific, so other runs and the seed stay out of the bbox.
	lat, lng := -40-rand.Float64()*5, -130-rand.Float64()*5
	bbox := fmt.Sprintf("?min_lat=%f&min_lng=%f&max_lat=%f&max_lng=%f", lat-0.5, lng-0.5, lat+0.5, lng+0.5)

	var car string
	if err := d.pool.QueryRow(context.Background(), `insert into public.cars (owner_id, year, make, model)
		values ($1, 2004, 'Subaru', 'Impreza') returning id::text`, me).Scan(&car); err != nil {
		t.Fatal(err)
	}
	d.exec(t, `update public.profiles set primary_car_id = $2 where user_id = $1`, me, car)
	d.friends(t, me, friend)
	d.friends(t, blocker, me)
	d.friends(t, me, far)
	d.exec(t, `insert into public.blocks (blocker_id, blocked_id) values ($1, $2)`, blocker, me)
	var team string
	if err := d.pool.QueryRow(context.Background(), `insert into public.teams (owner_id, name, tag)
		values ($1, 'Help Test', 'HLP') returning id::text`, mate).Scan(&team); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = d.pool.Exec(context.Background(), `delete from public.teams where id = $1`, team) })
	d.exec(t, `insert into public.team_members (team_id, user_id) values ($1, $2)`, team, me) // the owner is a member already
	d.at(t, friend, lat+0.01, lng)                                                            // about a kilometre away: pushed
	d.at(t, mate, lat, lng)                                                                   // pushed
	d.at(t, blocker, lat, lng)                                                                // a block: never pushed
	d.at(t, far, lat+1, lng)                                                                  // 110 km: not pushed
	d.at(t, stranger, lat, lng)                                                               // not a friend: not pushed

	c := d.capture(t)
	code, raw := d.do(t, http.MethodPost, "/v1/help", me, map[string]any{"kind": "flat_tire", "lat": lat, "lng": lng,
		"note": "  Rear left  "})
	r := decode[requestJSON](t, code, raw, http.StatusCreated)
	if !r.Mine || r.RequesterID == nil || *r.RequesterID != me || r.Kind != "flat_tire" || *r.Note != "Rear left" ||
		*r.DisplayName != "Priya" || r.CarLabel == nil || *r.CarLabel != "2004 Subaru Impreza" ||
		r.Lat-lat > 1e-6 || lat-r.Lat > 1e-6 || time.Until(r.ExpiresAt) < 59*time.Minute || r.ShowNearby {
		t.Fatalf("created %s", raw)
	}
	dedupe := "help:" + r.ID
	// One statement records every recipient, so once one row is there all are.
	for user, want := range map[string]bool{friend: true, mate: true, blocker: false, far: false, stranger: false} {
		if want && !d.notified(t, user, dedupe) {
			t.Errorf("%s not pushed", user)
		}
	}
	for user, want := range map[string]bool{blocker: false, far: false, stranger: false} {
		if d.has(t, user, dedupe) != want {
			t.Errorf("%s pushed", user)
		}
	}
	// The map event reached the requester, the friend, the teammate and the far friend; not the blocker.
	waitFor(t, func() bool {
		c.mu.Lock()
		defer c.mu.Unlock()
		return len(c.delivers) == 1
	})
	c.mu.Lock()
	if want := []uint64{d.uid(t, me), d.uid(t, friend), d.uid(t, mate), d.uid(t, far)}; !sameSet(c.delivers[0].UIDs, want) || len(c.nearby) != 0 {
		t.Errorf("delivers %+v nearby %v, want %v", c.delivers, c.nearby, want)
	}
	c.mu.Unlock()

	// One active request at a time.
	code, raw = d.do(t, http.MethodPost, "/v1/help", me, map[string]any{"kind": "stuck", "lat": lat, "lng": lng})
	if code != http.StatusConflict {
		t.Fatalf("second active: %d %s", code, raw)
	}

	// Who sees it: friends and teammates with the name; nobody else, not across a block.
	for user, want := range map[string]int{me: 1, friend: 1, mate: 1, stranger: 0, blocker: 0} {
		code, raw := d.do(t, http.MethodGet, "/v1/help"+bbox, user, nil)
		list := decode[[]requestJSON](t, code, raw, http.StatusOK)
		if len(list) != want {
			t.Errorf("list for %s: %s", user, raw)
		} else if want == 1 && (list[0].DisplayName == nil || *list[0].DisplayName != "Priya" || list[0].ID != r.ID) {
			t.Errorf("list entry %s", raw)
		}
		wantGet := http.StatusOK
		if want == 0 {
			wantGet = http.StatusNotFound
		}
		if code, raw := d.do(t, http.MethodGet, "/v1/help/"+r.ID, user, nil); code != wantGet {
			t.Errorf("get for %s: %d %s", user, code, raw)
		}
	}
	// A bbox elsewhere holds only the viewer's own request.
	elsewhere := "?min_lat=10&min_lng=10&max_lat=11&max_lng=11"
	if code, raw := d.do(t, http.MethodGet, "/v1/help"+elsewhere, friend, nil); code != 200 || raw != "[]\n" {
		t.Errorf("friend elsewhere: %d %s", code, raw)
	}
	if list := get[[]requestJSON](t, d, "/v1/help"+elsewhere, me); len(list) != 1 {
		t.Errorf("own request elsewhere: %v", list)
	}

	// On my way: once per responder; the requester sees who, others only the count.
	if code, _ := d.do(t, http.MethodPost, "/v1/help/"+r.ID+"/respond", me, nil); code != http.StatusBadRequest {
		t.Errorf("own respond: %d", code)
	}
	if code, _ := d.do(t, http.MethodPost, "/v1/help/"+r.ID+"/respond", stranger, nil); code != http.StatusNotFound {
		t.Errorf("stranger respond: %d", code)
	}
	for range 2 {
		code, raw := d.do(t, http.MethodPost, "/v1/help/"+r.ID+"/respond", friend, nil)
		x := decode[requestJSON](t, code, raw, http.StatusOK)
		if !x.Coming || x.Count != 1 || len(x.Responders) != 0 || x.Mine {
			t.Fatalf("respond %s", raw)
		}
	}
	if !d.notified(t, me, "help_response:"+r.ID+":"+friend) {
		t.Error("the requester has no Activity row for the response")
	}
	x := get[requestJSON](t, d, "/v1/help/"+r.ID, me)
	if x.Count != 1 || len(x.Responders) != 1 || x.Responders[0].UserID != friend || x.Responders[0].DisplayName != "Friend" || x.Coming {
		t.Fatalf("requester view %+v", x)
	}
	if x := get[requestJSON](t, d, "/v1/help/"+r.ID, mate); x.Coming || x.Count != 1 || len(x.Responders) != 0 {
		t.Fatalf("teammate view %+v", x)
	}

	// Extend and end: the requester only.
	if code, _ := d.do(t, http.MethodPut, "/v1/help/"+r.ID+"/extend", friend, nil); code != http.StatusNotFound {
		t.Errorf("friend extend: %d", code)
	}
	d.exec(t, `update public.help_requests set expires_at = now() + interval '5 minutes' where id = $1`, r.ID)
	code, raw = d.do(t, http.MethodPut, "/v1/help/"+r.ID+"/extend", me, nil)
	if e := decode[requestJSON](t, code, raw, http.StatusOK); time.Until(e.ExpiresAt) < 59*time.Minute || len(e.Responders) != 1 {
		t.Fatalf("extend %s", raw)
	}
	if code, _ := d.do(t, http.MethodDelete, "/v1/help/"+r.ID, friend, nil); code != http.StatusNotFound {
		t.Errorf("friend end: %d", code)
	}
	if code, _ := d.do(t, http.MethodDelete, "/v1/help/"+r.ID, me, nil); code != http.StatusNoContent {
		t.Errorf("end: %d", code)
	}
	for _, tc := range []struct{ method, path string }{{http.MethodDelete, ""}, {http.MethodPut, "/extend"},
		{http.MethodGet, ""}, {http.MethodPost, "/respond"}} {
		if code, _ := d.do(t, tc.method, "/v1/help/"+r.ID+tc.path, me, nil); code != http.StatusNotFound {
			t.Errorf("%s after end: %d", tc.method+tc.path, code)
		}
	}
	waitFor(t, func() bool {
		c.mu.Lock()
		defer c.mu.Unlock()
		return len(c.delivers) >= 3 // create, respond, end
	})

	// The nearby form: strangers see it, without a name; the blocker still does not.
	code, raw = d.do(t, http.MethodPost, "/v1/help", me, map[string]any{"kind": "jump_start", "lat": lat, "lng": lng,
		"show_nearby": true, "note": "   "})
	n2 := decode[requestJSON](t, code, raw, http.StatusCreated)
	if n2.Note != nil || !n2.ShowNearby {
		t.Fatalf("nearby create %s", raw)
	}
	list := get[[]requestJSON](t, d, "/v1/help"+bbox, stranger)
	if len(list) != 1 || list[0].RequesterID != nil || list[0].DisplayName != nil || list[0].CarLabel != nil || list[0].Mine {
		t.Fatalf("stranger sees %+v", list)
	}
	if list := get[[]requestJSON](t, d, "/v1/help"+bbox, blocker); len(list) != 0 {
		t.Fatalf("blocker sees %+v", list)
	}
	waitFor(t, func() bool {
		c.mu.Lock()
		defer c.mu.Unlock()
		return len(c.nearby) == 1 && c.nearby[0].Id == n2.ID && c.nearby[0].Title == ""
	})

	// A suspended requester's request disappears for everyone else.
	d.exec(t, `update public.profiles set suspended_at = now() where user_id = $1`, me)
	if code, _ := d.do(t, http.MethodGet, "/v1/help/"+n2.ID, friend, nil); code != http.StatusNotFound {
		t.Errorf("suspended requester visible: %d", code)
	}
	if list := get[[]requestJSON](t, d, "/v1/help"+bbox, stranger); len(list) != 0 {
		t.Errorf("suspended requester listed: %+v", list)
	}
	d.exec(t, `update public.profiles set suspended_at = null where user_id = $1`, me)

	// Past its hour it is gone at once, and a new one replaces it (the create-time sweep).
	d.exec(t, `update public.help_requests set expires_at = now() - interval '1 second' where id = $1`, n2.ID)
	if code, _ := d.do(t, http.MethodGet, "/v1/help/"+n2.ID, friend, nil); code != http.StatusNotFound {
		t.Errorf("expired visible: %d", code)
	}
	if code, _ := d.do(t, http.MethodPut, "/v1/help/"+n2.ID+"/extend", me, nil); code != http.StatusNotFound {
		t.Errorf("expired extended: %d", code)
	}
	code, raw = d.do(t, http.MethodPost, "/v1/help", me, map[string]any{"kind": "out_of_fuel", "lat": lat, "lng": lng})
	n3 := decode[requestJSON](t, code, raw, http.StatusCreated)
	var ended bool
	if err := d.pool.QueryRow(context.Background(), `select ended_at is not null from public.help_requests where id = $1`,
		n2.ID).Scan(&ended); err != nil || !ended {
		t.Fatalf("create did not end the expired request: %v %v", ended, err)
	}

	// SAFE-9: three a day, counted in Postgres.
	if code, _ := d.do(t, http.MethodDelete, "/v1/help/"+n3.ID, me, nil); code != http.StatusNoContent {
		t.Fatalf("end third: %d", code)
	}
	if code, raw := d.do(t, http.MethodPost, "/v1/help", me, map[string]any{"kind": "other", "lat": lat, "lng": lng}); code != http.StatusTooManyRequests {
		t.Fatalf("fourth today: %d %s", code, raw)
	}
}

// TestDBHelpExpirySweep: the sweep ends expired requests and announces each once.
func TestDBHelpExpirySweep(t *testing.T) {
	d := newDBNode(t)
	me := d.user(t, "Sweep")
	c := d.capture(t)
	var id string
	if err := d.pool.QueryRow(context.Background(), `insert into public.help_requests (requester_id, kind, geom, expires_at)
		values ($1, 'stuck', st_setsrid(st_makepoint(1, 2), 4326)::geography, now() - interval '1 minute')
		returning id::text`, me).Scan(&id); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		d.s.expire(context.Background(), d.pool, `and h.id = $1::uuid`, id)
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if len(c.delivers) != 1 {
		t.Fatalf("%d announcements", len(c.delivers))
	}
	var e envelope = c.delivers[0]
	if len(e.UIDs) != 1 || e.UIDs[0] != d.uid(t, me) {
		t.Fatalf("delivered to %v", e.UIDs)
	}
	// A broken filter is logged, not fatal.
	d.s.expire(context.Background(), d.pool, `and nonsense`)
}

func get[T any](t *testing.T, d *dbNode, path, user string) T {
	t.Helper()
	code, raw := d.do(t, http.MethodGet, path, user, nil)
	return decode[T](t, code, raw, http.StatusOK)
}

func waitFor(t *testing.T, ok func() bool) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for !ok() {
		if time.Now().After(deadline) {
			t.Fatal("timed out")
		}
		time.Sleep(10 * time.Millisecond)
	}
}
