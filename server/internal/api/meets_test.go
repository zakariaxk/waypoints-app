package api

import (
	"context"
	"log/slog"
	"strings"
	"testing"
	"time"

	"waypoints/server/internal/app"
)

func validMeet() meetBody {
	start := time.Date(2026, 12, 5, 18, 0, 0, 0, time.UTC)
	return meetBody{Title: "Friday night", Kind: "meet", Lat: 51.5, Lng: -0.1, StartsAt: start, EndsAt: start.Add(2 * time.Hour),
		Visibility: "public"}
}

func ptr[T any](v T) *T { return &v }

func TestMeetValidate(t *testing.T) {
	uuid := "6f1c1d1e-0000-4000-8000-000000000001"
	cases := []struct {
		name string
		mut  func(*meetBody)
		want string
	}{
		{"valid", func(*meetBody) {}, ""},
		{"title 50 runes", func(b *meetBody) { b.Title = strings.Repeat("é", 50) }, ""},
		{"all optional fields", func(b *meetBody) {
			b.Kind, b.Visibility, b.TeamID = "cruise", "team", ptr(uuid)
			b.Recurrence, b.TimeZone, b.RoadID, b.Capacity = ptr("monthly"), ptr("Europe/London"), ptr(uuid), ptr(999)
			b.Destination = &destJSON{Lat: -90, Lng: 180, Name: strings.Repeat("x", 80)}
		}, ""},
		{"empty title", func(b *meetBody) { b.Title = "" }, "title"},
		{"long title", func(b *meetBody) { b.Title = strings.Repeat("x", 51) }, "title"},
		{"kind", func(b *meetBody) { b.Kind = "rave" }, "kind"},
		{"lat", func(b *meetBody) { b.Lat = 90.5 }, "location"},
		{"lat overflow", func(b *meetBody) { b.Lat = 429.4967296 }, "location"},
		{"place", func(b *meetBody) { b.PlaceName = strings.Repeat("x", 81) }, "text"},
		{"details", func(b *meetBody) { b.Details = strings.Repeat("x", 501) }, "text"},
		{"no start", func(b *meetBody) { b.StartsAt = time.Time{}; b.EndsAt = time.Now() }, "starts_at"},
		{"ends before start", func(b *meetBody) { b.EndsAt = b.StartsAt }, "ends_at"},
		{"visibility", func(b *meetBody) { b.Visibility = "secret" }, "visibility"},
		{"team without id", func(b *meetBody) { b.Visibility = "team" }, "team_id"},
		{"id without team", func(b *meetBody) { b.TeamID = ptr(uuid) }, "team_id"},
		{"bad team id", func(b *meetBody) { b.Visibility, b.TeamID = "team", ptr("team-1") }, "team_id"},
		{"recurrence", func(b *meetBody) { b.Recurrence = ptr("daily") }, "recurrence"},
		{"zone unknown", func(b *meetBody) { b.TimeZone = ptr("Mars/Olympus") }, "time_zone"},
		{"zone empty", func(b *meetBody) { b.TimeZone = ptr("") }, "time_zone"},
		{"zone local", func(b *meetBody) { b.TimeZone = ptr("Local") }, "time_zone"},
		{"destination", func(b *meetBody) { b.Destination = &destJSON{Lat: 100} }, "destination"},
		{"destination name", func(b *meetBody) { b.Destination = &destJSON{Name: strings.Repeat("x", 81)} }, "destination"},
		{"road id", func(b *meetBody) { b.RoadID = ptr("road") }, "road_id"},
		{"capacity 0", func(b *meetBody) { b.Capacity = ptr(0) }, "capacity"},
		{"capacity 1000", func(b *meetBody) { b.Capacity = ptr(1000) }, "capacity"},
	}
	for _, tc := range cases {
		b := validMeet()
		tc.mut(&b)
		if got := b.validate(); got != tc.want {
			t.Errorf("%s: validate = %q, want %q", tc.name, got, tc.want)
		}
	}
}

func TestDestArgs(t *testing.T) {
	b := validMeet()
	if lat, lng, name := b.destArgs(); lat != nil || lng != nil || name != nil {
		t.Fatal("no destination must be three nulls")
	}
	b.Destination = &destJSON{Lat: 1, Lng: 2, Name: "pub"}
	if lat, lng, name := b.destArgs(); *lat != 1 || *lng != 2 || *name != "pub" {
		t.Fatal("destination columns")
	}
}

func TestNextStart(t *testing.T) {
	ny, err := time.LoadLocation("America/New_York")
	if err != nil {
		t.Fatal(err)
	}
	at := func(y int, m time.Month, d, h int, loc *time.Location) time.Time {
		return time.Date(y, m, d, h, 0, 0, 0, loc)
	}
	cases := []struct {
		name string
		from time.Time
		rule string
		want time.Time
	}{
		{"weekly", at(2026, 1, 1, 19, time.UTC), "weekly", at(2026, 1, 8, 19, time.UTC)},
		{"biweekly over month end", at(2026, 1, 25, 19, time.UTC), "biweekly", at(2026, 2, 8, 19, time.UTC)},
		// The first Thursday of January 2026 is the 1st; the first of February is the 5th.
		{"monthly first weekday", at(2026, 1, 1, 19, time.UTC), "monthly", at(2026, 2, 5, 19, time.UTC)},
		// Third Saturday: 17 Jan -> 21 Feb.
		{"monthly third weekday", at(2026, 1, 17, 10, time.UTC), "monthly", at(2026, 2, 21, 10, time.UTC)},
		// Fifth Friday of January (30th); February 2026 has four Fridays, so the last (27th).
		{"monthly fifth falls back to last", at(2026, 1, 30, 20, time.UTC), "monthly", at(2026, 2, 27, 20, time.UTC)},
		{"monthly across year end", at(2026, 12, 3, 20, time.UTC), "monthly", at(2027, 1, 7, 20, time.UTC)},
		// 7 pm New York stays 7 pm across the March DST change.
		{"weekly keeps wall clock over DST", at(2026, 3, 5, 19, ny), "weekly", at(2026, 3, 12, 19, ny)},
	}
	for _, tc := range cases {
		loc := tc.from.Location()
		got := nextStart(tc.from.UTC(), tc.rule, loc)
		if !got.Equal(tc.want) || got.In(loc).Hour() != tc.want.Hour() {
			t.Errorf("%s: nextStart = %v, want %v", tc.name, got, tc.want)
		}
	}
}

func TestZone(t *testing.T) {
	if zone(nil) != time.UTC || zone(ptr("Nowhere/Else")) != time.UTC {
		t.Fatal("unknown zones are UTC")
	}
	if zone(ptr("Asia/Tokyo")).String() != "Asia/Tokyo" {
		t.Fatal("known zone")
	}
}

const meetJSONBody = `{"title":"Night meet","kind":"meet","lat":40.7,"lng":-74,"starts_at":"2026-12-05T18:00:00Z",
	"ends_at":"2026-12-05T20:00:00Z","visibility":"public"}`

func TestMeetHandlersValidation(t *testing.T) {
	a := newApp(t, "")
	u, id := newUser(), newUser()
	expect(t, do(t, a, "POST", "/v1/meets", u, `{"title":1}`), 400, "bad body")
	expect(t, do(t, a, "POST", "/v1/meets", u, strings.Replace(meetJSONBody, `"meet"`, `"rave"`, 1)), 400, "kind")
	expect(t, do(t, a, "POST", "/v1/meets", u, meetJSONBody), 503, "database unavailable")

	expect(t, do(t, a, "PATCH", "/v1/meets/xyz", u, meetJSONBody), 404, "not found")
	expect(t, do(t, a, "PATCH", "/v1/meets/"+id, u, `{`), 400, "bad body")
	expect(t, do(t, a, "PATCH", "/v1/meets/"+id, u, strings.Replace(meetJSONBody, `"public"`, `"team"`, 1)), 400, "team_id")
	expect(t, do(t, a, "PATCH", "/v1/meets/"+id, u, meetJSONBody), 503, "database unavailable")

	expect(t, do(t, a, "DELETE", "/v1/meets/xyz", u, ""), 404, "not found")
	expect(t, do(t, a, "DELETE", "/v1/meets/"+id, u, `{"scope":`), 400, "bad body")
	expect(t, do(t, a, "DELETE", "/v1/meets/"+id, u, `{"scope":"following","x":1}`), 400, "bad body")
	expect(t, do(t, a, "DELETE", "/v1/meets/"+id, u, ""), 503, "database unavailable")
	expect(t, do(t, a, "DELETE", "/v1/meets/"+id+"?scope=following", u, `{"scope":"following"}`), 503, "database unavailable")
}

func TestMeetWriteLimit(t *testing.T) {
	a := newApp(t, "")
	u, id := newUser(), newUser()
	// Edits and cancellations share 30 an hour.
	for i := range 30 {
		method, body := "PATCH", meetJSONBody
		if i%2 == 1 {
			method, body = "DELETE", ""
		}
		expect(t, do(t, a, method, "/v1/meets/"+id, u, body), 503, "")
	}
	expect(t, do(t, a, "PATCH", "/v1/meets/"+id, u, meetJSONBody), 429, "rate limited")
	expect(t, do(t, a, "DELETE", "/v1/meets/"+id, u, ""), 429, "rate limited")
}

func TestMeetDatabaseErrors(t *testing.T) {
	a := newApp(t, deadDB)
	u, id := newUser(), newUser()
	expect(t, do(t, a, "POST", "/v1/meets", u, meetJSONBody), 500, "database error")
	team := strings.Replace(meetJSONBody, `"visibility":"public"`, `"visibility":"team","team_id":"`+id+`"`, 1)
	expect(t, do(t, a, "POST", "/v1/meets", u, team), 500, "database error")
	expect(t, do(t, a, "PATCH", "/v1/meets/"+id, u, meetJSONBody), 500, "database error")
	expect(t, do(t, a, "DELETE", "/v1/meets/"+id, u, ""), 500, "database error")
}

func TestEvery(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	calls := 0
	every(ctx, time.Millisecond, func(context.Context) {
		if calls++; calls == 3 {
			cancel()
		}
	})
	if calls != 3 {
		t.Fatalf("calls = %d", calls)
	}
}

func TestSweepsLogDatabaseErrors(t *testing.T) {
	for _, url := range []string{"", deadDB} {
		a := newApp(t, url)
		s := app.MustLookup[*Service](a)
		var logs strings.Builder
		s.log = slog.New(slog.NewTextHandler(&logs, nil))
		ctx := context.Background()
		s.settleChoice(ctx)
		s.pushPromotions(ctx)
		s.recordCheckins(ctx)
		s.spawnSeries(ctx)
		if url == "" {
			if logs.Len() != 0 {
				t.Fatalf("no database must be silent: %s", logs.String())
			}
			continue
		}
		for _, want := range []string{"peoples choice settle", "meet waitlist promotions", "meet checkins", "meet series"} {
			if !strings.Contains(logs.String(), want) {
				t.Errorf("missing %q in %s", want, logs.String())
			}
		}
		logs.Reset()
		old := meetJSON{ID: newUser(), Recurrence: ptr("weekly"), StartsAt: time.Now().AddDate(-1, 0, 0)}
		old.EndsAt = old.StartsAt.Add(time.Hour)
		s.spawnNext(ctx, mustStore(a).Pool(), old, ptr("Europe/London"))
		if !strings.Contains(logs.String(), "meet series insert") {
			t.Errorf("spawnNext: %s", logs.String())
		}
	}
}
