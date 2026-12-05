package api

import (
	"context"
	"math/rand/v2"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/protobuf/proto"

	"waypoints/server/internal/app"
	"waypoints/server/internal/geo"
	"waypoints/server/internal/wire"
	"waypoints/server/internal/ws"
)

func dbExec(t *testing.T, pool *pgxpool.Pool, q string, args ...any) {
	t.Helper()
	if _, err := pool.Exec(context.Background(), q, args...); err != nil {
		t.Fatalf("%s: %v", q, err)
	}
}

func dbID(t *testing.T, pool *pgxpool.Pool, q string, args ...any) string {
	t.Helper()
	var id string
	if err := pool.QueryRow(context.Background(), q, args...).Scan(&id); err != nil {
		t.Fatalf("%s: %v", q, err)
	}
	return id
}

func dbBool(t *testing.T, pool *pgxpool.Pool, q string, args ...any) bool {
	t.Helper()
	var ok bool
	if err := pool.QueryRow(context.Background(), q, args...).Scan(&ok); err != nil {
		t.Fatalf("%s: %v", q, err)
	}
	return ok
}

// eventually polls cond for up to 10 s: pushes are sent in the background.
func eventually(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out: %s", what)
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// insertMeet writes a public meet at lat, lng from start to end, hosted by host.
func insertMeet(t *testing.T, pool *pgxpool.Pool, host string, lat, lng float64, start, end time.Time, extra string) string {
	t.Helper()
	cols, vals := "", ""
	if extra != "" {
		cols, vals = ", recurrence, series_id, time_zone", ", 'weekly', gen_random_uuid(), "+extra
	}
	return dbID(t, pool, `insert into public.meets (host_id, title, kind, geom, starts_at, ends_at, visibility`+cols+`)
		values ($1, 'Sweep test', 'meet', st_setsrid(st_makepoint($3, $2), 4326)::geography, $4, $5, 'public'`+vals+`)
		returning id::text`, host, lat, lng, start, end)
}

func TestDBSuspendedAccount(t *testing.T) {
	a, user := dbApp(t)
	pool := mustStore(a).Pool()
	u := user("Suspended")
	ok := user("Active")
	dbExec(t, pool, `update public.profiles set suspended_at = now() where user_id = $1`, u)
	report := `{"kind":"hazard","lat":1,"lng":2}`
	expect(t, do(t, a, "POST", "/v1/reports", u, report), 403, "suspended")
	expect(t, do(t, a, "PUT", "/v1/privacy", u, `{"friends_level":"approx"}`), 403, "suspended")
	expect(t, do(t, a, "DELETE", "/v1/reports/"+newUser(), ok, ""), 404, "not found") // an active account passes Authed
}

// TestDBMeetSweeps runs each sweep once against rows made for it.
func TestDBMeetSweeps(t *testing.T) {
	a, user := dbApp(t)
	s := app.MustLookup[*Service](a)
	pool := mustStore(a).Pool()
	ctx := context.Background()
	host, near, away, promoted := user("Host"), user("Near"), user("Away"), user("Promoted")
	lat, lng := -50-rand.Float64()*5, 160+rand.Float64()*5 // open ocean, away from the seed

	// Waitlist promotions are handed out once and deleted.
	live := insertMeet(t, pool, host, lat, lng, time.Now().Add(-time.Hour), time.Now().Add(time.Hour), "")
	dbExec(t, pool, `insert into public.meet_promotions (meet_id, user_id) values ($1, $2)`, live, promoted)
	s.pushPromotions(ctx)
	if dbBool(t, pool, `select exists (select 1 from public.meet_promotions where meet_id = $1)`, live) {
		t.Fatal("promotion not consumed")
	}

	// Check-ins: a Going RSVP whose last fix is within 200 m while the meet is on.
	dbExec(t, pool, `insert into public.meet_rsvps (meet_id, user_id, status) values ($1, $2, 'going'), ($1, $3, 'going')`,
		live, near, away)
	srv := httptest.NewServer(a.Mux)
	defer srv.Close()
	fix(t, srv.URL, near, lat+0.001, lng) // ~110 m
	fix(t, srv.URL, away, lat+0.01, lng)  // ~1.1 km
	eventually(t, "fixes", func() bool {
		_, _, ok1 := s.ws.LastFix(near)
		_, _, ok2 := s.ws.LastFix(away)
		return ok1 && ok2
	})
	for range 2 { // the second pass finds nothing new
		s.recordCheckins(ctx)
	}
	checkedIn := func(meet, u string) bool {
		return dbBool(t, pool, `select exists (select 1 from public.meet_checkins where meet_id = $1 and user_id = $2)`, meet, u)
	}
	if !checkedIn(live, near) || checkedIn(live, away) {
		t.Fatalf("checkins near=%v away=%v", checkedIn(live, near), checkedIn(live, away))
	}

	// A weekly meet that ended eight days ago skips the missed week and lands six days out,
	// and the people who checked in are told once.
	start := time.Now().Add(-8 * 24 * time.Hour).Truncate(time.Second)
	old := insertMeet(t, pool, host, lat, lng, start, start.Add(2*time.Hour), "'America/New_York'")
	dbExec(t, pool, `insert into public.meet_checkins (meet_id, user_id) values ($1, $2)`, old, near)
	s.spawnSeries(ctx)
	var next string
	var nextStart time.Time
	if err := pool.QueryRow(ctx, `select n.id::text, n.starts_at from public.meets n join public.meets o on o.series_id = n.series_id
		where o.id = $1 and n.id <> o.id`, old).Scan(&next, &nextStart); err != nil {
		t.Fatalf("next occurrence: %v", err)
	}
	if want := start.AddDate(0, 0, 14); !nextStart.Equal(want) {
		t.Fatalf("next starts %v, want %v", nextStart, want)
	}
	eventually(t, "next-occurrence push", func() bool {
		return dbBool(t, pool, `select exists (select 1 from public.notifications where user_id = $1 and dedupe_key = $2)`,
			near, "meet-next:"+next)
	})
	// Spawning again is a no-op: the series already has a later occurrence.
	s.spawnNext(ctx, pool, meetJSON{ID: old, StartsAt: start, EndsAt: start.Add(2 * time.Hour), Recurrence: ptr("weekly")},
		ptr("America/New_York"))
	var n int
	if err := pool.QueryRow(ctx, `select count(*) from public.meets n join public.meets o on o.series_id = n.series_id
		where o.id = $1`, old).Scan(&n); err != nil || n != 2 {
		t.Fatalf("series has %d meets (%v)", n, err)
	}
	t.Cleanup(func() { _, _ = pool.Exec(ctx, `delete from public.meets where host_id = $1`, host) })
}

// fix connects user over the socket and sends one location fix.
func fix(t *testing.T, url, user string, lat, lng float64) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	c, _, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(url, "http")+"/v1/rt", nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.CloseNow() })
	send := func(f *wire.ClientFrame) {
		b, _ := proto.Marshal(f)
		if err := c.Write(ctx, websocket.MessageBinary, b); err != nil {
			t.Fatal(err)
		}
	}
	send(&wire.ClientFrame{Body: &wire.ClientFrame_Hello{Hello: &wire.Hello{AccessToken: token(t, user), Protocol: ws.Protocol}}})
	for {
		_, data, err := c.Read(ctx)
		if err != nil {
			t.Fatalf("welcome: %v", err)
		}
		var f wire.ServerFrame
		if proto.Unmarshal(data, &f) == nil && f.GetWelcome() != nil {
			break
		}
	}
	send(&wire.ClientFrame{Body: &wire.ClientFrame_Location{Location: &wire.LocationUpdate{LatE7: geo.E7(lat), LngE7: geo.E7(lng)}}})
	go func() { // drain, so the server never blocks on this socket
		for {
			if _, _, err := c.Read(context.Background()); err != nil {
				return
			}
		}
	}()
}

// TestDBMeetHostChanges: team hosting rights, and RSVPs told of a new time and a cancellation.
func TestDBMeetHostChanges(t *testing.T) {
	a, user := dbApp(t)
	pool := mustStore(a).Pool()
	ctx := context.Background()
	owner, organiser, member, guest := user("Owner"), user("Organiser"), user("Member"), user("Guest")
	team := dbID(t, pool, `insert into public.teams (owner_id, name, tag) values ($1, 'Meet Test', 'MTT') returning id::text`, owner)
	t.Cleanup(func() {
		_, _ = pool.Exec(ctx, `delete from public.meets where team_id = $1`, team)
		_, _ = pool.Exec(ctx, `delete from public.teams where id = $1`, team)
	})
	role := dbID(t, pool, `insert into public.team_roles (team_id, name, permissions) values ($1, 'Organiser', 32) returning id::text`, team)
	dbExec(t, pool, `insert into public.team_members (team_id, user_id, role_id) values ($1, $2, $3)`, team, organiser, role)
	dbExec(t, pool, `insert into public.team_members (team_id, user_id) values ($1, $2)`, team, member)

	start := time.Now().Add(48 * time.Hour).UTC().Truncate(time.Second)
	body := func(vis string, at time.Time) string {
		teamID := ""
		if vis == "team" {
			teamID = `,"team_id":"` + team + `"`
		}
		return `{"title":"Team night","kind":"meet","lat":-45,"lng":170,"starts_at":"` + at.Format(time.RFC3339) +
			`","ends_at":"` + at.Add(time.Hour).Format(time.RFC3339) + `","visibility":"` + vis + `"` + teamID + `}`
	}
	expect(t, do(t, a, "POST", "/v1/meets", member, body("team", start)), 403, "forbidden")
	expect(t, do(t, a, "POST", "/v1/meets", organiser, body("team", start)), 201, "")
	r := do(t, a, "POST", "/v1/meets", owner, body("public", start))
	expect(t, r, 201, "")
	m := decodeInto[meetJSON](t, r)
	dbExec(t, pool, `insert into public.meet_rsvps (meet_id, user_id, status) values ($1, $2, 'going')`, m.ID, guest)

	told := func(body string) bool {
		return dbBool(t, pool, `select exists (select 1 from public.notifications where user_id = $1 and subject_url = $2
			and body like $3)`, guest, "waypoints://meet/"+m.ID, body)
	}
	// Same time: nobody is told. A new time: the RSVPs are.
	expect(t, do(t, a, "PATCH", "/v1/meets/"+m.ID, owner, body("friends", start)), 200, "")
	expect(t, do(t, a, "PATCH", "/v1/meets/"+m.ID, owner, body("team", start.Add(time.Hour))), 200, "")
	eventually(t, "new time push", func() bool { return told("New time: %") })
	expect(t, do(t, a, "DELETE", "/v1/meets/"+m.ID, owner, ""), 204, "")
	eventually(t, "cancel push", func() bool { return told("Cancelled by the host.") })
	var cancelled bool
	if err := pool.QueryRow(ctx, `select cancelled_at is not null from public.meets where id = $1`, m.ID).Scan(&cancelled); err != nil || !cancelled {
		t.Fatalf("cancelled %v %v", cancelled, err)
	}
}

func TestNewLimiter(t *testing.T) {
	l := NewLimiter(1, time.Hour)
	if !l.Allow("a") || l.Allow("a") || !l.Allow("b") {
		t.Fatal("one per hour per key")
	}
}
