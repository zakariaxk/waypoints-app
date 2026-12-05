package store

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"os"
	"slices"
	"testing"
	"time"
)

// These run against a migrated local database (make dev) only when
// WAYPOINTS_TEST_DB holds its URL, e.g.
// postgresql://postgres:postgres@127.0.0.1:54322/postgres.
func testPG(t *testing.T) *pgBackend {
	t.Helper()
	url := os.Getenv("WAYPOINTS_TEST_DB")
	if url == "" {
		t.Skip("WAYPOINTS_TEST_DB not set")
	}
	pg, err := newPG(url)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pg.Close)
	if err := pg.ping(context.Background()); err != nil {
		t.Fatal(err)
	}
	return pg
}

func newUUID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:])
}

// newUser inserts an auth user; the signup trigger creates the profile and
// privacy row.
func newUser(t *testing.T, pg *pgBackend, name string) string {
	t.Helper()
	id := newUUID()
	ctx := context.Background()
	_, err := pg.pool.Exec(ctx, `insert into auth.users (id, raw_user_meta_data)
		values ($1, jsonb_build_object('display_name', $2::text, 'birth_year', 1990))`, id, name)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = pg.pool.Exec(ctx, `delete from auth.users where id = $1`, id) })
	return id
}

func TestPGProfileAndSettings(t *testing.T) {
	pg := testPG(t)
	ctx := context.Background()
	id := newUser(t, pg, "Tester")

	p, err := pg.Profile(ctx, id)
	if err != nil || p.UserID != id || p.UID == 0 || p.DisplayName != "Tester" || p.MarkerIcon != "coupe" || p.CarLabel != "" {
		t.Fatalf("%+v %v", p, err)
	}
	if _, err := pg.Profile(ctx, newUUID()); !errors.Is(err, ErrNotFound) {
		t.Fatalf("unknown user: %v", err)
	}

	s, err := pg.Settings(ctx, id)
	if err != nil || s != DefaultSettings() {
		t.Fatalf("defaults %+v %v", s, err)
	}
	if s, err := pg.Settings(ctx, newUUID()); err != nil || s != DefaultSettings() {
		t.Fatalf("no row: %+v %v", s, err)
	}
	want := Settings{Friends: Approx, Team: Hidden, Nearby: Approx, GhostUntil: time.Now().Add(time.Hour).Truncate(time.Microsecond),
		NotifyMeetsNearby: true, NotifyRadiusKm: 42}
	if err := pg.PutSettings(ctx, id, want); err != nil {
		t.Fatal(err)
	}
	got, err := pg.Settings(ctx, id)
	if err != nil || !got.GhostUntil.Equal(want.GhostUntil) {
		t.Fatalf("%+v %v", got, err)
	}
	got.GhostUntil = want.GhostUntil
	if got != want {
		t.Fatalf("got %+v want %+v", got, want)
	}
	want.GhostUntil = time.Time{}
	if err := pg.PutSettings(ctx, id, want); err != nil {
		t.Fatal(err)
	}
	if got, _ := pg.Settings(ctx, id); !got.GhostUntil.IsZero() {
		t.Fatal("ghost not cleared")
	}
}

func TestPGRelationsAndPresence(t *testing.T) {
	pg := testPG(t)
	ctx := context.Background()
	a, b, c, d := newUser(t, pg, "A"), newUser(t, pg, "B"), newUser(t, pg, "C"), newUser(t, pg, "D")
	exec := func(q string, args ...any) {
		t.Helper()
		if _, err := pg.pool.Exec(ctx, q, args...); err != nil {
			t.Fatal(err)
		}
	}
	exec(`insert into public.friendships (requester_id, addressee_id, status) values ($1, $2, 'accepted'), ($3, $1, 'accepted'), ($1, $4, 'pending')`, a, b, c, d)
	exec(`insert into public.blocks (blocker_id, blocked_id) values ($1, $2)`, c, a)
	uidOf := func(id string) uint64 {
		p, err := pg.Profile(ctx, id)
		if err != nil {
			t.Fatal(err)
		}
		return p.UID
	}
	r, err := pg.Relations(ctx, a)
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(r.Friends, []uint64{uidOf(b)}) || !slices.Equal(r.Blocked, []uint64{uidOf(c)}) || len(r.Teammates) != 0 {
		t.Fatalf("%+v", r)
	}

	if err := pg.WritePresence(ctx, map[string]uint64{a: 0x872830828ffffff, newUUID(): 1}); err != nil {
		t.Fatal(err)
	}
	var h int64
	if err := pg.pool.QueryRow(ctx, `select h3_r7 from public.user_presence_cell where user_id = $1`, a).Scan(&h); err != nil || h != 0x872830828ffffff {
		t.Fatalf("presence %x %v", h, err)
	}
}
