package api

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"waypoints/server/internal/app"
	"waypoints/server/internal/auth"
	"waypoints/server/internal/store"
)

func TestAuthed(t *testing.T) {
	a := newApp(t, "")
	v := mustVerifier(a)
	var seen string
	h := Authed(v, func(w http.ResponseWriter, r *http.Request, c auth.Claims) { seen = c.UserID; w.WriteHeader(204) })

	call := func(header string) int {
		r := httptest.NewRequest("GET", "/", nil)
		if header != "" {
			r.Header.Set("Authorization", header)
		}
		w := httptest.NewRecorder()
		h(w, r)
		return w.Code
	}
	if call("") != 401 || call("Bearer nonsense") != 401 || call("Basic "+token(t, newUser())) != 401 {
		t.Fatal("bad credentials must be 401")
	}
	u := newUser()
	if call("Bearer "+token(t, u)) != 204 || seen != u {
		t.Fatalf("valid token: seen %q", seen)
	}
	for i := 1; i < 120; i++ {
		if c := call("Bearer " + token(t, u)); c != 204 {
			t.Fatalf("request %d = %d", i+1, c)
		}
	}
	if c := call("Bearer " + token(t, u)); c != 429 {
		t.Fatalf("121st request = %d, want 429", c)
	}
	if call("Bearer "+token(t, newUser())) != 204 {
		t.Fatal("the limit is per user")
	}
}

func TestDecode(t *testing.T) {
	type dto struct {
		A int `json:"a"`
	}
	cases := map[string]bool{
		`{"a":1}`:        true,
		` {"a":1}  `:     true,
		`{"a":1,"b":2}`:  false,
		`{"a":1}{"a":2}`: false,
		`{"a":1} x`:      false,
		`{"a":"x"}`:      false,
		``:               false,
		`{"a":` + strings.Repeat("1", 70<<10) + `}`: false,
	}
	for body, ok := range cases {
		var v dto
		err := Decode(httptest.NewRequest("POST", "/", strings.NewReader(body)), &v)
		if (err == nil) != ok {
			t.Errorf("Decode(%.40q) err = %v, want ok=%v", body, err, ok)
		}
	}
}

func TestJSONAndError(t *testing.T) {
	w := httptest.NewRecorder()
	Error(w, 418, "teapot")
	if w.Code != 418 || w.Body.String() != "{\"error\":\"teapot\"}\n" || w.Header().Get("Content-Type") != "application/json" {
		t.Fatalf("%d %q", w.Code, w.Body)
	}
	w = httptest.NewRecorder()
	JSON(w, 202, nil)
	if w.Code != 202 || w.Body.Len() != 0 {
		t.Fatalf("nil body: %d %q", w.Code, w.Body)
	}
}

func TestPoolUnavailable(t *testing.T) {
	a := newApp(t, "")
	w := httptest.NewRecorder()
	if Pool(w, mustStore(a)) != nil || w.Code != 503 || !strings.Contains(w.Body.String(), "database unavailable") {
		t.Fatalf("%d %q", w.Code, w.Body)
	}
}

func TestValidCoord(t *testing.T) {
	cases := []struct {
		lat, lng float64
		ok       bool
	}{
		{0, 0, true}, {90, 180, true}, {-90, -180, true}, {51.5, -0.12, true},
		{90.0001, 0, false}, {0, -180.0001, false},
		// These overflow int32 in geo.E7 and could wrap back into range.
		{429.4967296, 0, false}, {0, 429.4967296 + 10, false}, {1e300, 0, false},
	}
	for _, tc := range cases {
		if ValidCoord(tc.lat, tc.lng) != tc.ok {
			t.Errorf("ValidCoord(%v, %v) != %v", tc.lat, tc.lng, tc.ok)
		}
	}
}

func TestReportsRequireAuth(t *testing.T) {
	a := newApp(t, "")
	id := newUser()
	for _, rt := range [][2]string{{"POST", "/v1/reports"}, {"POST", "/v1/reports/" + id + "/vote"}, {"DELETE", "/v1/reports/" + id},
		{"POST", "/v1/meets"}, {"PATCH", "/v1/meets/" + id}, {"DELETE", "/v1/meets/" + id}, {"POST", "/v1/apple/revoke"}} {
		expect(t, do(t, a, rt[0], rt[1], "", `{}`), 401, "unauthorized")
	}
}

func TestPostReportValidation(t *testing.T) {
	a := newApp(t, "")
	u := newUser()
	cases := []struct {
		body, msg string
		code      int
	}{
		{`nope`, "bad body", 400},
		{`{"kind":"police","lat":1,"lng":1,"extra":true}`, "bad body", 400},
		{`{"kind":"ufo","lat":1,"lng":1}`, "kind", 400},
		{`{"kind":"","lat":1,"lng":1}`, "kind", 400},
		{`{"kind":"police","lat":91,"lng":1}`, "location", 400},
		{`{"kind":"police","lat":429.4967296,"lng":1}`, "location", 400},
		{`{"kind":"police","lat":1,"lng":1,"note":"` + strings.Repeat("é", 121) + `"}`, "note", 400},
		// Valid bodies reach the database, which this store does not have.
		{`{"kind":"police","lat":1,"lng":1,"note":"` + strings.Repeat("é", 120) + `"}`, "database unavailable", 503},
		{`{"kind":"speed_camera","lat":-33.9,"lng":151.2}`, "database unavailable", 503},
		{`{"kind":"pothole","lat":1,"lng":1,"note":null}`, "database unavailable", 503},
	}
	for _, tc := range cases {
		t.Run(tc.body, func(t *testing.T) { expect(t, do(t, a, "POST", "/v1/reports", u, tc.body), tc.code, tc.msg) })
	}
}

func TestReportKinds(t *testing.T) {
	for k := range lifetimes {
		if permanentKinds[k] {
			t.Errorf("%s is both temporary and permanent", k)
		}
	}
	if lifetimes["police"] != 45*60e9 || len(lifetimes)+len(permanentKinds) != 10 {
		t.Errorf("report kinds changed: %v %v", lifetimes, permanentKinds)
	}
}

func TestVoteAndUndoReport(t *testing.T) {
	a := newApp(t, "")
	u, id := newUser(), newUser()
	expect(t, do(t, a, "POST", "/v1/reports/not-a-uuid/vote", u, `{"still_there":true}`), 404, "not found")
	expect(t, do(t, a, "POST", "/v1/reports/"+id+"/vote", u, `{"still_there":"yes"}`), 400, "bad body")
	expect(t, do(t, a, "POST", "/v1/reports/"+id+"/vote", u, `{"still_there":true}`), 503, "database unavailable")
	expect(t, do(t, a, "DELETE", "/v1/reports/nope", u, ""), 404, "not found")
	expect(t, do(t, a, "DELETE", "/v1/reports/"+id, u, ""), 503, "database unavailable")
	// Votes and undos share one hourly budget of 60.
	for range 58 {
		do(t, a, "POST", "/v1/reports/"+id+"/vote", u, `{"still_there":false}`)
	}
	expect(t, do(t, a, "DELETE", "/v1/reports/"+id, u, ""), 429, "rate limited")
	expect(t, do(t, a, "POST", "/v1/reports/"+id+"/vote", u, `{"still_there":false}`), 429, "rate limited")
}

func TestReportsDatabaseErrors(t *testing.T) {
	a := newApp(t, deadDB)
	u, id := newUser(), newUser()
	expect(t, do(t, a, "POST", "/v1/reports", u, `{"kind":"hazard","lat":1,"lng":1}`), 500, "could not save report")
	expect(t, do(t, a, "POST", "/v1/reports/"+id+"/vote", u, `{"still_there":true}`), 500, "could not vote")
	expect(t, do(t, a, "DELETE", "/v1/reports/"+id, u, ""), 500, "could not undo")
}

func mustVerifier(a *app.App) *auth.Verifier { return app.MustLookup[*auth.Verifier](a) }

func mustStore(a *app.App) *store.Store { return app.MustLookup[*store.Store](a) }
