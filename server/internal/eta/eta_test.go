package eta

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"waypoints/server/internal/app"
	"waypoints/server/internal/auth"
	"waypoints/server/internal/push"
	"waypoints/server/internal/store"
)

const (
	secret = "eta-test-secret"
	friend = "6f1c1d1e-0000-4000-8000-000000000002"
	meet   = "6f1c1d1e-0000-4000-8000-0000000000aa"
)

func newMux(t *testing.T, deadDB bool) *http.ServeMux {
	t.Helper()
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", secret)
	cfg := app.Config{Env: "dev"}
	if deadDB {
		cfg.DatabaseURL = "postgres://u:p@127.0.0.1:1/db?connect_timeout=1"
	}
	a := app.New(cfg)
	store.Register(a)
	auth.Register(a)
	push.Register(a)
	Register(a)
	return a.Mux
}

func post(t *testing.T, mux *http.ServeMux, user, body string) *httptest.ResponseRecorder {
	t.Helper()
	tok, _ := jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.MapClaims{
		"sub": user, "exp": time.Now().Add(time.Hour).Unix()}).SignedString([]byte(secret))
	r := httptest.NewRequest(http.MethodPost, "/v1/eta", strings.NewReader(body))
	r.Header.Set("Authorization", "Bearer "+tok)
	w := httptest.NewRecorder()
	mux.ServeHTTP(w, r)
	return w
}

func at(d time.Duration) string { return time.Now().Add(d).UTC().Format(time.RFC3339) }

func TestValidation(t *testing.T) {
	mux := newMux(t, false)
	many := make([]string, maxRecipients+1)
	for i := range many {
		many[i] = fmt.Sprintf(`"6f1c1d1e-0000-4000-8000-%012d"`, i)
	}
	for i, tc := range []struct {
		name, body, err string
		code            int
	}{
		{"not json", `x`, "bad body", 400},
		{"unknown field", `{"recipients":["` + friend + `"],"destination":"Pub","arrive_at":"` + at(time.Hour) + `","lat":1}`, "bad body", 400},
		{"empty destination", `{"recipients":["` + friend + `"],"destination":"  ","arrive_at":"` + at(time.Hour) + `"}`, "destination", 400},
		{"destination 81 runes", `{"recipients":["` + friend + `"],"destination":"` + strings.Repeat("é", 81) + `","arrive_at":"` + at(time.Hour) + `"}`, "destination", 400},
		{"arrival in the past", `{"recipients":["` + friend + `"],"destination":"Pub","arrive_at":"` + at(-2*time.Minute) + `"}`, "arrive_at", 400},
		{"arrival too far", `{"recipients":["` + friend + `"],"destination":"Pub","arrive_at":"` + at(25*time.Hour) + `"}`, "arrive_at", 400},
		{"missing arrival", `{"recipients":["` + friend + `"],"destination":"Pub"}`, "arrive_at", 400},
		{"no recipients and no meet", `{"recipients":[],"destination":"Pub","arrive_at":"` + at(time.Hour) + `"}`, "recipients", 400},
		{"empty meet id and no recipients", `{"destination":"Pub","arrive_at":"` + at(time.Hour) + `","meet_id":""}`, "recipients", 400},
		{"too many recipients", `{"recipients":[` + strings.Join(many, ",") + `],"destination":"Pub","arrive_at":"` + at(time.Hour) + `"}`, "recipients", 400},
		{"recipient not a uuid", `{"recipients":["bob"],"destination":"Pub","arrive_at":"` + at(time.Hour) + `"}`, "recipients", 400},
		{"meet id not a uuid", `{"destination":"Pub","arrive_at":"` + at(time.Hour) + `","meet_id":"m1"}`, "meet_id", 400},
		// Valid bodies reach the database, which memory mode does not have.
		{"20 recipients, just past", `{"recipients":[` + strings.Join(many[:maxRecipients], ",") + `],"destination":"` + strings.Repeat("é", 80) + `","arrive_at":"` + at(-30*time.Second) + `"}`, "database unavailable", 503},
		{"meet only", `{"destination":"Pub","arrive_at":"` + at(23*time.Hour) + `","meet_id":"` + meet + `"}`, "database unavailable", 503},
	} {
		// A fresh user per case keeps the 10-per-hour limit out of the way.
		w := post(t, mux, fmt.Sprintf("6f1c1d1e-0000-4000-8000-1000000000%02d", i), tc.body)
		if w.Code != tc.code || !strings.Contains(w.Body.String(), `"`+tc.err+`"`) {
			t.Errorf("%s: %d %s, want %d %q", tc.name, w.Code, w.Body, tc.code, tc.err)
		}
	}
}

func TestUnauthenticated(t *testing.T) {
	mux := newMux(t, false)
	r := httptest.NewRequest(http.MethodPost, "/v1/eta", strings.NewReader(`{}`))
	w := httptest.NewRecorder()
	mux.ServeHTTP(w, r)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("no token: %d", w.Code)
	}
}

func TestRateLimit(t *testing.T) {
	mux := newMux(t, false)
	const user = "6f1c1d1e-0000-4000-8000-200000000000"
	body := `{"recipients":["` + friend + `"],"destination":"Pub","arrive_at":"` + at(time.Hour) + `"}`
	for i := range 10 {
		if w := post(t, mux, user, body); w.Code != http.StatusServiceUnavailable {
			t.Fatalf("request %d: %d", i, w.Code)
		}
	}
	if w := post(t, mux, user, body); w.Code != http.StatusTooManyRequests {
		t.Fatalf("11th request: %d", w.Code)
	}
	// Invalid bodies do not spend the budget.
	const other = "6f1c1d1e-0000-4000-8000-200000000001"
	for range 15 {
		post(t, mux, other, `{"destination":""}`)
	}
	if w := post(t, mux, other, body); w.Code == http.StatusTooManyRequests {
		t.Fatal("invalid requests consumed the rate limit")
	}
}

// A database outage is a 503, never a silent "sent 0" or a 400.
func TestDatabaseErrors(t *testing.T) {
	mux := newMux(t, true)
	for i, body := range []string{
		`{"recipients":["` + friend + `"],"destination":"Pub","arrive_at":"` + at(time.Hour) + `"}`,
		`{"destination":"Pub","arrive_at":"` + at(time.Hour) + `","meet_id":"` + meet + `"}`,
	} {
		w := post(t, mux, fmt.Sprintf("6f1c1d1e-0000-4000-8000-30000000000%d", i), body)
		if w.Code != http.StatusServiceUnavailable {
			t.Errorf("body %d: %d %s", i, w.Code, w.Body)
		}
	}
}

func TestNote(t *testing.T) {
	now := time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC)
	const me = "6f1c1d1e-0000-4000-8000-000000000001"
	b := body{Destination: "Ace Cafe", ArriveAt: now.Add(65*time.Minute + 20*time.Second)}
	n := note(me, "Ana", b, now)
	want := push.Note{Kind: "eta", Title: "Ana is on the way", Body: "To Ace Cafe. Arriving in about 1 h 5 min.",
		URL: "waypoints://profile/" + me, ActorID: me, Dedupe: fmt.Sprintf("eta:%s:%d", me, b.ArriveAt.Unix()/60)}
	if n.Kind != want.Kind || n.Title != want.Title || n.Body != want.Body || n.URL != want.URL ||
		n.ActorID != want.ActorID || n.Dedupe != want.Dedupe {
		t.Fatalf("note = %+v\nwant   %+v", n, want)
	}
	b.MeetID = meet
	if n := note(me, "", b, now); n.Title != "A friend is on the way" || n.URL != "waypoints://meet/"+meet {
		t.Fatalf("meet note without a name: %+v", n)
	}
	// Two shares for the same arrival minute dedupe; a different minute does not.
	same := b
	same.ArriveAt = b.ArriveAt.Truncate(time.Minute).Add(59 * time.Second)
	if note(me, "", same, now).Dedupe != note(me, "", b, now).Dedupe {
		t.Error("same minute, different dedupe key")
	}
	same.ArriveAt = same.ArriveAt.Add(time.Second)
	if note(me, "", same, now).Dedupe == note(me, "", b, now).Dedupe {
		t.Error("next minute shares the dedupe key")
	}
}

func TestInAbout(t *testing.T) {
	for _, tc := range []struct {
		d    time.Duration
		want string
	}{
		{-time.Minute, "1 min"},
		{0, "1 min"},
		{29 * time.Second, "1 min"},
		{90 * time.Second, "2 min"},
		{12 * time.Minute, "12 min"},
		{59*time.Minute + 29*time.Second, "59 min"},
		{59*time.Minute + 30*time.Second, "1 h"},
		{60 * time.Minute, "1 h"},
		{65 * time.Minute, "1 h 5 min"},
		{120 * time.Minute, "2 h"},
		{23*time.Hour + 59*time.Minute, "23 h 59 min"},
		{24 * time.Hour, "24 h"},
	} {
		if got := inAbout(tc.d); got != tc.want {
			t.Errorf("inAbout(%v) = %q, want %q", tc.d, got, tc.want)
		}
	}
}
