package privacy

import (
	"context"
	"net/http"
	"os"
	"testing"

	"waypoints/server/internal/app"
	"waypoints/server/internal/auth"
	"waypoints/server/internal/bus"
	"waypoints/server/internal/store"
)

// TestDBPutSuspended: a suspended account's privacy write is refused with 403 (T-G3).
// Needs the migrated local database named by WAYPOINTS_TEST_DB (make dev).
func TestDBPutSuspended(t *testing.T) {
	url := os.Getenv("WAYPOINTS_TEST_DB")
	if url == "" {
		t.Skip("WAYPOINTS_TEST_DB not set")
	}
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", secret)
	a := app.New(app.Config{Env: "dev", DatabaseURL: url})
	store.Register(a)
	bus.Register(a)
	auth.Register(a)
	Register(a)
	f := fixture{s: app.MustLookup[*Service](a), st: app.MustLookup[*store.Store](a), bus: bus.From(a)}
	pool := f.st.Pool()
	ctx := context.Background()
	var id string
	if err := pool.QueryRow(ctx, `insert into auth.users (id, raw_user_meta_data)
		values (gen_random_uuid(), '{"display_name":"Susp","birth_year":1990}') returning id::text`).Scan(&id); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = pool.Exec(ctx, `delete from auth.users where id = $1`, id) })
	if _, err := pool.Exec(ctx, `update public.profiles set suspended_at = now() where user_id = $1`, id); err != nil {
		t.Fatal(err)
	}
	if w := f.put(t, id, `{}`); w.Code != http.StatusForbidden {
		t.Fatalf("suspended put: %d %s", w.Code, w.Body)
	}
}
