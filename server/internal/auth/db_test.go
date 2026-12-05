package auth

import (
	"context"
	"errors"
	"fmt"
	"os"
	"slices"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"waypoints/server/internal/app"
	"waypoints/server/internal/store"
)

// dbVerifier is a Verifier on the migrated local database named by WAYPOINTS_TEST_DB
// (make dev); the test skips without it.
func dbVerifier(t *testing.T) (*Verifier, *pgxpool.Pool) {
	t.Helper()
	url := os.Getenv("WAYPOINTS_TEST_DB")
	if url == "" {
		t.Skip("WAYPOINTS_TEST_DB not set")
	}
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", "dev-secret")
	a := newApp(t, app.Config{Env: "dev", DatabaseURL: url}, false)
	pool := app.MustLookup[*store.Store](a).Pool()
	t.Cleanup(pool.Close)
	if err := pool.Ping(context.Background()); err != nil {
		t.Fatal(err)
	}
	return verifier(t, a), pool
}

// dbUser inserts an auth user (the signup trigger makes the profile) and deletes it after.
func dbUser(t *testing.T, pool *pgxpool.Pool) string {
	t.Helper()
	ctx := context.Background()
	var id string
	if err := pool.QueryRow(ctx, `insert into auth.users (id, raw_user_meta_data)
		values (gen_random_uuid(), '{"display_name":"Susp","birth_year":1990}') returning id::text`).Scan(&id); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = pool.Exec(ctx, `delete from auth.users where id = $1`, id) })
	return id
}

func suspend(t *testing.T, pool *pgxpool.Pool, id string, on bool) {
	t.Helper()
	q := `update public.profiles set suspended_at = null where user_id = $1`
	if on {
		q = `update public.profiles set suspended_at = now() where user_id = $1`
	}
	if tag, err := pool.Exec(context.Background(), q, id); err != nil || tag.RowsAffected() != 1 {
		t.Fatalf("suspend %s: %v %v", id, tag, err)
	}
}

func TestDBSuspension(t *testing.T) {
	v, pool := dbVerifier(t)
	ctx := context.Background()
	bad, good := dbUser(t, pool), dbUser(t, pool)
	suspend(t, pool, bad, true)
	tok := func(id string) string {
		c := claims("", time.Hour)
		c["sub"] = id
		return sign(t, jwt.SigningMethodHS256, "", []byte("dev-secret"), c)
	}

	if _, err := v.Verify(ctx, tok(bad)); !errors.Is(err, ErrSuspended) {
		t.Fatalf("suspended account verified: %v", err)
	}
	if c, err := v.Verify(ctx, tok(good)); err != nil || c.UserID != good {
		t.Fatalf("active account: %v %v", c, err)
	}
	// The answer is cached for the TTL: lifting the suspension is not seen until it lapses.
	suspend(t, pool, bad, false)
	if _, err := v.Verify(ctx, tok(bad)); !errors.Is(err, ErrSuspended) {
		t.Fatalf("cache not used: %v", err)
	}

	// The sweep reads Postgres directly, refreshes the cache, and skips non-uuids.
	suspend(t, pool, good, true)
	if got := v.SuspendedAmong(ctx, []string{bad, good, "dev-user"}); !slices.Equal(got, []string{good}) {
		t.Fatalf("SuspendedAmong = %v, want [%s]", got, good)
	}
	if _, err := v.Verify(ctx, tok(bad)); err != nil {
		t.Fatalf("sweep did not clear the cached suspension: %v", err)
	}
	if _, err := v.Verify(ctx, tok(good)); !errors.Is(err, ErrSuspended) {
		t.Fatalf("sweep did not cache the new suspension: %v", err)
	}
	if got := v.SuspendedAmong(ctx, nil); got != nil {
		t.Fatalf("empty sweep = %v", got)
	}
}

// TestDBSuspensionCacheBound: past 50,000 entries a fresh read drops the stale ones.
func TestDBSuspensionCacheBound(t *testing.T) {
	v, pool := dbVerifier(t)
	id := dbUser(t, pool)
	old := time.Now().Add(-2 * suspensionTTL)
	v.susp.mu.Lock()
	for i := range 50_001 {
		v.susp.cache[fmt.Sprint("stale-", i)] = suspensionEntry{checked: old}
	}
	v.susp.cache["fresh"] = suspensionEntry{checked: time.Now()}
	v.susp.mu.Unlock()
	if v.susp.suspended(context.Background(), id) {
		t.Fatal("active user suspended")
	}
	v.susp.mu.Lock()
	defer v.susp.mu.Unlock()
	if _, ok := v.susp.cache["fresh"]; len(v.susp.cache) != 2 || !ok {
		t.Fatalf("cache has %d entries after the sweep", len(v.susp.cache))
	}
}
