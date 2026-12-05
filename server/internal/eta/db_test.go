package eta

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"testing"
	"time"

	"waypoints/server/internal/app"
	"waypoints/server/internal/auth"
	"waypoints/server/internal/push"
	"waypoints/server/internal/store"
)

// TestDBShare runs POST /v1/eta against the migrated local database (make dev); it
// skips unless WAYPOINTS_TEST_DB is set.
func TestDBShare(t *testing.T) {
	url := os.Getenv("WAYPOINTS_TEST_DB")
	if url == "" {
		t.Skip("WAYPOINTS_TEST_DB not set")
	}
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", secret)
	a := app.New(app.Config{Env: "dev", DatabaseURL: url})
	store.Register(a)
	auth.Register(a)
	push.Register(a)
	Register(a)
	pool := app.MustLookup[*store.Store](a).Pool()
	t.Cleanup(pool.Close)
	ctx := context.Background()
	user := func(name string) string {
		var id string
		if err := pool.QueryRow(ctx, `insert into auth.users (id, raw_user_meta_data)
			values (gen_random_uuid(), jsonb_build_object('display_name', $1::text, 'birth_year', 1990)) returning id::text`,
			name).Scan(&id); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _, _ = pool.Exec(ctx, `delete from auth.users where id = $1`, id) })
		return id
	}
	exec := func(q string, args ...any) {
		t.Helper()
		if _, err := pool.Exec(ctx, q, args...); err != nil {
			t.Fatalf("%s: %v", q, err)
		}
	}
	me, pal, blockedPal, stranger, host := user("Zak"), user("Pal"), user("Blocked"), user("Stranger"), user("Host")
	exec(`insert into public.friendships (requester_id, addressee_id, status) values ($1, $2, 'accepted'), ($3, $1, 'accepted')`,
		me, pal, blockedPal)
	exec(`insert into public.blocks (blocker_id, blocked_id) values ($1, $2)`, blockedPal, me)
	var meetID string
	if err := pool.QueryRow(ctx, `insert into public.meets (host_id, title, geom, starts_at, ends_at)
		values ($1, 'ETA meet', st_setsrid(st_makepoint(1, 1), 4326)::geography, now() + interval '1 hour', now() + interval '3 hours')
		returning id::text`, host).Scan(&meetID); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = pool.Exec(ctx, `delete from public.meets where id = $1`, meetID) })
	exec(`insert into public.meet_rsvps (meet_id, user_id, status) values ($1, $2, 'going')`, meetID, me)

	call := func(body string) result {
		t.Helper()
		w := post(t, a.Mux, me, body)
		if w.Code != http.StatusOK {
			t.Fatalf("%d %s", w.Code, w.Body)
		}
		var r result
		if err := json.Unmarshal(w.Body.Bytes(), &r); err != nil {
			t.Fatal(err)
		}
		return r
	}
	arrive := time.Now().Add(25 * time.Minute).UTC().Truncate(time.Second)
	r := call(fmt.Sprintf(`{"recipients":["%s","%s","%s"],"destination":"Bear Mountain","arrive_at":"%s","meet_id":"%s"}`,
		pal, blockedPal, stranger, arrive.Format(time.RFC3339), meetID))
	if r.Sent != 1 || !r.OnTheWay {
		t.Fatalf("result %+v: only the unblocked friend is sent, and the RSVP is on the way", r)
	}
	var until time.Time
	if err := pool.QueryRow(ctx, `select on_the_way_until from public.meet_rsvps where meet_id = $1 and user_id = $2`,
		meetID, me).Scan(&until); err != nil || !until.Equal(arrive.Add(onTheWayGrace)) {
		t.Fatalf("on_the_way_until %v (%v)", until, err)
	}
	dedupe := fmt.Sprintf("eta:%s:%d", me, arrive.Unix()/60)
	var title, link string
	deadline := time.Now().Add(10 * time.Second)
	for {
		err := pool.QueryRow(ctx, `select title, subject_url from public.notifications where user_id = $1 and dedupe_key = $2`,
			pal, dedupe).Scan(&title, &link)
		if err == nil || time.Now().After(deadline) {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if title != "Zak is on the way" || link != "waypoints://meet/"+meetID {
		t.Fatalf("activity %q %q", title, link)
	}

	// A meet the sender is not Going to is not marked; nobody to tell is fine.
	other := "6f1c1d1e-0000-4000-8000-" + host[24:]
	if r := call(fmt.Sprintf(`{"destination":"Home","arrive_at":"%s","meet_id":"%s"}`, arrive.Format(time.RFC3339), other)); r.Sent != 0 || r.OnTheWay {
		t.Fatalf("result %+v", r)
	}
	if r := call(fmt.Sprintf(`{"recipients":["%s"],"destination":"Home","arrive_at":"%s"}`, stranger, arrive.Format(time.RFC3339))); r.Sent != 0 {
		t.Fatalf("stranger sent %+v", r)
	}
}
