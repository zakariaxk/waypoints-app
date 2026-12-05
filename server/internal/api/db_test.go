package api

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"

	"waypoints/server/internal/app"
)

// End-to-end handler tests against a migrated local database (make dev). They
// run only when WAYPOINTS_TEST_DB holds its URL, e.g.
// postgresql://postgres:postgres@127.0.0.1:54322/postgres.
func dbApp(t *testing.T) (*app.App, func(name string) string) {
	t.Helper()
	url := os.Getenv("WAYPOINTS_TEST_DB")
	if url == "" {
		t.Skip("WAYPOINTS_TEST_DB not set")
	}
	a := newApp(t, url)
	pool := mustStore(a).Pool()
	ctx := context.Background()
	if err := pool.Ping(ctx); err != nil {
		t.Fatal(err)
	}
	user := func(name string) string {
		// A random id: the signup trigger derives the default handle from the
		// id's first 12 hex digits, which newUser's sequential ids all share.
		var id string
		if err := pool.QueryRow(ctx, `select gen_random_uuid()::text`).Scan(&id); err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx, `insert into auth.users (id, raw_user_meta_data)
			values ($1, jsonb_build_object('display_name', $2::text, 'birth_year', 1990))`, id, name); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _, _ = pool.Exec(ctx, `delete from auth.users where id = $1`, id) })
		return id
	}
	return a, user
}

func decodeInto[T any](t *testing.T, r resp) T {
	t.Helper()
	var v T
	if err := json.Unmarshal([]byte(r.body), &v); err != nil {
		t.Fatalf("%s: %v", r.body, err)
	}
	return v
}

func TestDBReportsFlow(t *testing.T) {
	a, user := dbApp(t)
	ua, ub, uc := user("A"), user("B"), user("C")
	// A random spot so earlier runs' reports do not merge.
	lat := 10 + float64(time.Now().UnixNano()%1_000_000)/1e5
	body := func(dLat float64) string {
		return `{"kind":"hazard","lat":` + jsonNum(lat+dLat) + `,"lng":20,"note":"oil"}`
	}

	r := do(t, a, "POST", "/v1/reports", ua, body(0))
	expect(t, r, 201, "")
	rep := decodeInto[reportJSON](t, r)
	if rep.AuthorID != ua || rep.Kind != "hazard" || rep.Confirmations != 1 || rep.Permanent || rep.ExpiresAt == nil ||
		*rep.Note != "oil" || rep.Lat-lat > 1e-6 {
		t.Fatalf("created %+v", rep)
	}

	// Within 30 m it is a confirmation of the same report.
	r = do(t, a, "POST", "/v1/reports", ub, body(0.0001))
	expect(t, r, 201, "")
	if m := decodeInto[reportJSON](t, r); m.ID != rep.ID || m.Confirmations != 2 {
		t.Fatalf("merge %+v", m)
	}
	// A repeat "still there" does not inflate the count.
	r = do(t, a, "POST", "/v1/reports/"+rep.ID+"/vote", ub, `{"still_there":true}`)
	expect(t, r, 200, "")
	if m := decodeInto[reportJSON](t, r); m.Confirmations != 2 {
		t.Fatalf("repeat vote %+v", m)
	}

	// Two "gone" votes after the last "still there" remove it.
	expect(t, do(t, a, "POST", "/v1/reports/"+rep.ID+"/vote", ua, `{"still_there":false}`), 200, "")
	expect(t, do(t, a, "POST", "/v1/reports/"+rep.ID+"/vote", uc, `{"still_there":false}`), 200, "")
	expect(t, do(t, a, "POST", "/v1/reports/"+rep.ID+"/vote", ub, `{"still_there":true}`), 404, "not found")

	// Undo: the author only, once.
	r = do(t, a, "POST", "/v1/reports", ua, `{"kind":"speed_bump","lat":`+jsonNum(lat)+`,"lng":21}`)
	expect(t, r, 201, "")
	perm := decodeInto[reportJSON](t, r)
	if !perm.Permanent || perm.ExpiresAt != nil {
		t.Fatalf("permanent %+v", perm)
	}
	expect(t, do(t, a, "DELETE", "/v1/reports/"+perm.ID, ub, ""), 404, "not found")
	expect(t, do(t, a, "DELETE", "/v1/reports/"+perm.ID, ua, ""), 204, "")
	expect(t, do(t, a, "DELETE", "/v1/reports/"+perm.ID, ua, ""), 404, "not found")
}

func jsonNum(f float64) string { b, _ := json.Marshal(f); return string(b) }

func TestDBMeetsFlow(t *testing.T) {
	a, user := dbApp(t)
	host, other := user("Host"), user("Other")
	start := time.Now().Add(24 * time.Hour).UTC().Truncate(time.Second)
	body := func(title string) string {
		return `{"title":"` + title + `","kind":"cruise","lat":40.7,"lng":-74,"starts_at":"` + start.Format(time.RFC3339) +
			`","ends_at":"` + start.Add(2*time.Hour).Format(time.RFC3339) + `","visibility":"public","recurrence":"weekly",` +
			`"time_zone":"America/New_York","destination":{"lat":41,"lng":-73.5,"name":"Bear Mountain"},"capacity":20}`
	}
	r := do(t, a, "POST", "/v1/meets", host, body("Sunday cruise"))
	expect(t, r, 201, "")
	m := decodeInto[meetJSON](t, r)
	if m.HostID != host || m.SeriesID == nil || *m.Recurrence != "weekly" || m.Destination == nil ||
		m.Destination.Name != "Bear Mountain" || *m.Capacity != 20 || !m.StartsAt.Equal(start) {
		t.Fatalf("created %+v", m)
	}

	expect(t, do(t, a, "PATCH", "/v1/meets/"+m.ID, other, body("Hijack")), 403, "forbidden")
	expect(t, do(t, a, "PATCH", "/v1/meets/"+newUser(), host, body("Missing")), 404, "not found")
	r = do(t, a, "PATCH", "/v1/meets/"+m.ID, host, body("Renamed"))
	expect(t, r, 200, "")
	if u := decodeInto[meetJSON](t, r); u.Title != "Renamed" || u.SeriesID == nil || *u.SeriesID != *m.SeriesID {
		t.Fatalf("updated %+v", u)
	}

	expect(t, do(t, a, "DELETE", "/v1/meets/"+m.ID, other, ""), 403, "forbidden")
	expect(t, do(t, a, "DELETE", "/v1/meets/"+m.ID, host, `{"scope":"following"}`), 204, "")
	expect(t, do(t, a, "PATCH", "/v1/meets/"+m.ID, host, body("Back")), 409, "cancelled")
	expect(t, do(t, a, "DELETE", "/v1/meets/"+m.ID, host, ""), 204, "") // already cancelled: idempotent

	// Three new meets a day per host.
	for i := range 2 {
		expect(t, do(t, a, "POST", "/v1/meets", host, body("Extra "+jsonNum(float64(i)))), 201, "")
	}
	expect(t, do(t, a, "POST", "/v1/meets", host, body("One too many")), 429, "daily meet limit")

	team := strings.Replace(body("Team"), `"visibility":"public"`, `"visibility":"team","team_id":"`+newUser()+`"`, 1)
	expect(t, do(t, a, "POST", "/v1/meets", other, team), 403, "forbidden")
}
