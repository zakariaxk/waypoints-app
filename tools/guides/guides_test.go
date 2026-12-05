package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"unicode/utf8"
)

func TestHTMLText(t *testing.T) {
	doc := `<html><head><title>Forum</title><style>p{color:red}</style></head>
<body><header>Site header</header><script type="x">var a = "<p>";</script>
<nav><SCRIPT>evil()</SCRIPT ></nav>
<h1>Brake pads</h1><p>Loosen   the lug nuts&nbsp;first &amp; then jack.</p>
<ul><li>Step one</li><li>Step two</li></ul><form action="/x"><input name="q">Search</form>
<svg><path d="M0"/></svg>tail</body></html>`
	got := htmlText(doc)
	want := "Site header\nBrake pads\nLoosen the lug nuts\u00a0first & then jack.\nStep one\nStep two\ntail\n"
	if got != want {
		t.Errorf("htmlText =\n%q\nwant\n%q", got, want)
	}
	// A stray closing tag before an element must not stop the stripping.
	if got := htmlText(`</form>a<form>secret</form>b`); strings.Contains(got, "secret") {
		t.Errorf("form body kept: %q", got)
	}
}

func TestExtract(t *testing.T) {
	text := strings.Join([]string{
		"1. Loosen the lug nuts with a 19mm socket and a breaker bar",
		"Step 2) Raise the car with a floor jack and set it on jack stands",
		"3. Remove the caliper bolts; keep them safe",
		"Remove the caliper bolts; keep them safe", // duplicate after condensing
		"Bleed Car Brakes", // imperative nav title: no function word
		"Install the new brake pads from the kit",
		"Brake pads part number: BP-12345 cost $45.50 at the counter",
		"I paid $60 for mine",
		"Rotors are optional",
		"Do not let the caliper hang by the brake line, use a bungee",
		"Ceramic pads cost more, however they make less dust",
		"Torque the caliper bolts to 80 ft-lbs and the lugs to 100 Nm",
		"Use a torque wrench and wear gloves",
	}, "\n")
	f := extract(text)
	wantSteps := []string{
		"Loosen the lug nuts with a 19mm socket and a breaker bar",
		"Raise the car with a floor jack and set it on jack stands",
		"Remove the caliper bolts",
		"Install the new brake pads from the kit",
		"Do not let the caliper hang by the brake line, use a bungee", // "do" is not imperative, but "use" isn't first either
		"Torque the caliper bolts to 80 ft-lbs and the lugs to 100 Nm",
		"Use a torque wrench and wear gloves",
	}
	wantSteps = slices.DeleteFunc(wantSteps, func(s string) bool { return strings.HasPrefix(s, "Do not") })
	if !slices.Equal(f.steps, wantSteps) {
		t.Errorf("steps\n%q\nwant\n%q", f.steps, wantSteps)
	}
	for _, tool := range []string{"19mm socket", "breaker bar", "jack", "jack stands", "torque wrench", "gloves"} {
		if !slices.Contains(f.tools, tool) {
			t.Errorf("tool %q missing from %q", tool, f.tools)
		}
	}
	seen := map[string]bool{}
	for _, tool := range f.tools {
		if seen[tool] {
			t.Errorf("tool %q listed twice", tool)
		}
		seen[tool] = true
	}
	var pads *part
	for i, p := range f.parts {
		if p.Name == "brake pads" {
			pads = &f.parts[i]
		}
		if p.Name == "brake pad" {
			t.Error("singular and plural parts not merged")
		}
	}
	if pads == nil || pads.PartNumber != "BP-12345" {
		t.Fatalf("parts %+v", f.parts)
	}
	// Costs go to the newest part seen: $45.50 then $60 both land on the last part before them.
	last := f.parts[len(f.parts)-1]
	if last.Name == "brake pads" && (last.EstCostLow != 4550 || last.EstCostHigh != 6000) {
		t.Errorf("cost range %+v", last)
	}
	if !slices.ContainsFunc(f.cautions, func(c string) bool { return strings.HasPrefix(c, "Do not let the caliper") }) {
		t.Errorf("caution missing: %q", f.cautions)
	}
	if !slices.Contains(f.cautions, "Torque spec mentioned in source: 80 ft-lbs") ||
		!slices.Contains(f.cautions, "Torque spec mentioned in source: 100 Nm") {
		t.Errorf("torque cautions missing: %q", f.cautions)
	}
	if !slices.ContainsFunc(f.tradeoffs, func(s string) bool { return strings.HasPrefix(s, "Ceramic pads cost more") }) {
		t.Errorf("tradeoffs %q", f.tradeoffs)
	}
	if empty := extract(""); empty.steps != nil || empty.tools != nil || empty.parts != nil {
		t.Errorf("extract of nothing: %+v", empty)
	}
}

func TestPartNumberLabelCase(t *testing.T) {
	for _, line := range []string{"Oil filter Part Number: 15400-PLM-A02", "oil filter p/n: 15400-PLM-A02", "Oil filter OEM# 15400-PLM-A02"} {
		f := extract(line)
		if len(f.parts) != 1 || f.parts[0].PartNumber != "15400-PLM-A02" {
			t.Errorf("%q: %+v", line, f.parts)
		}
	}
	if f := extract("part number: 15400"); len(f.parts) != 0 {
		t.Errorf("number without a part: %+v", f.parts)
	}
}

func TestCondense(t *testing.T) {
	long := strings.Repeat("remove the bolt ", 10)
	for _, tc := range []struct{ in, want string }{
		{`  "Remove the wheel[1]"  `, "Remove the wheel"},
		{"Drain the oil: about 5 quarts", "Drain the oil"},
		{"Drain the oil — slowly", "Drain the oil"},
		{"Short", "Short"},
		{long, "remove the bolt remove the bolt remove the bolt remove the bolt remove…"},
	} {
		if got := condense(tc.in); got != tc.want {
			t.Errorf("condense(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
	// Multi-byte text is cut on a character, never inside one.
	if got := condense(strings.Repeat("é", 100)); !utf8.ValidString(got) || utf8.RuneCountInString(got) != 73 {
		t.Errorf("condense of multi-byte text = %q (%d runes)", got, utf8.RuneCountInString(got))
	}
}

func TestParseRobots(t *testing.T) {
	for _, tc := range []struct {
		name, body string
		want       []string
	}{
		{"star", "User-agent: *\nDisallow: /private\nDisallow:\n", []string{"/private"}},
		{"other agent only", "User-agent: googlebot\nDisallow: /\n", nil},
		{"named", "User-agent: Waypoints-Guides\nDisallow: /forum # no bots\n", []string{"/forum"}},
		{"shared group", "User-agent: googlebot\nUser-agent: *\nDisallow: /a\n", []string{"/a"}},
		{"star first in group", "User-agent: *\nUser-agent: googlebot\nDisallow: /b\n", []string{"/b"}},
		{"group ends", "User-agent: *\nDisallow: /a\nUser-agent: googlebot\nDisallow: /g\n", []string{"/a"}},
		{"allow ends the agent lines", "User-agent: *\nAllow: /\nUser-agent: bing\nDisallow: /x\n", nil},
		{"junk", "garbage\n\n# only a comment\n", nil},
	} {
		if got := parseRobots(strings.NewReader(tc.body)); !slices.Equal(got, tc.want) {
			t.Errorf("%s: %q, want %q", tc.name, got, tc.want)
		}
	}
}

// TestFetch runs against a local server: robots.txt is read once per host and enforced,
// and non-200 pages are errors.
func TestFetch(t *testing.T) {
	var robotsHits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/robots.txt":
			robotsHits.Add(1)
			w.Write([]byte("User-agent: *\nDisallow: /private\n"))
		case "/thread", "/thread2":
			if !strings.HasPrefix(r.UserAgent(), "waypoints-guides-drafter") {
				http.Error(w, "ua", http.StatusForbidden)
				return
			}
			w.Write([]byte("<p>ok</p>"))
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()
	ctx := context.Background()
	if b, err := fetch(ctx, srv.URL+"/thread"); err != nil || string(b) != "<p>ok</p>" {
		t.Fatalf("fetch: %q %v", b, err)
	}
	if _, err := fetch(ctx, srv.URL+"/thread2"); err != nil {
		t.Fatal(err)
	}
	if _, err := fetch(ctx, srv.URL+"/private/x"); err == nil || !strings.Contains(err.Error(), "robots") {
		t.Errorf("disallowed path: %v", err)
	}
	if _, err := fetch(ctx, srv.URL+"/missing"); err == nil {
		t.Error("404 fetched")
	}
	if n := robotsHits.Load(); n != 1 {
		t.Errorf("robots.txt fetched %d times, want once per host", n)
	}

	// No robots.txt allows everything.
	open := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/robots.txt" {
			http.NotFound(w, r)
			return
		}
		w.Write([]byte("x"))
	}))
	defer open.Close()
	if _, err := fetch(ctx, open.URL+"/private"); err != nil {
		t.Errorf("no robots.txt: %v", err)
	}
	if _, err := fetch(ctx, "http://[::1"); err == nil {
		t.Error("bad URL fetched")
	}
	u, _ := url.Parse(srv.URL + "/private")
	if err := allowRobots(ctx, u); err == nil {
		t.Error("cached rules not enforced")
	}
}

func TestGuideSQL(t *testing.T) {
	g := &guide{Task: "Driver's side pad swap", Make: "BMW", Difficulty: 2, TimeMin: 30, TimeMax: 90,
		Tools: []string{"jack"}, Parts: []part{{Name: "brake pads", EstCostLow: 4550}}, Steps: []string{"Remove the wheel"},
		Mistakes: []string{"Forgetting the sensor", "Over-torquing"}, Tradeoffs: nil, Sources: []string{"https://example.com/t?a=1&b='x'"}}
	sql, err := guideSQL(g, false)
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"VALUES ('Driver''s side pad swap', 'BMW', null, 2, 30, 90,",
		`$g$["jack"]$g$::jsonb`,
		`$g$[{"name":"brake pads","est_cost_cents_low":4550,"est_cost_cents_high":0}]$g$::jsonb`,
		"null, 'Forgetting the sensor\nOver-torquing',",
		`$g$["https://example.com/t?a=1\u0026b='x'"]$g$::jsonb, '[]'::jsonb);`,
	} {
		if !strings.Contains(sql, want) {
			t.Errorf("SQL lacks %q:\n%s", want, sql)
		}
	}
	g.Model = "E46 330i"
	if sql, _ := guideSQL(g, false); !strings.Contains(sql, "'BMW', 'E46 330i', 2") {
		t.Errorf("model: %s", sql)
	}
	// A value containing the dollar-quote tag falls back to an escaped string literal.
	if got := lit([]string{"a$g$b", "it's"}); got != `'["a$g$b","it''s"]'::jsonb` {
		t.Errorf("lit fallback = %s", got)
	}
	t.Setenv("DATABASE_URL", "")
	if _, err := guideSQL(g, true); err != nil {
		t.Errorf("dedupe without a database: %v", err)
	}
}

func TestRun(t *testing.T) {
	dir := t.TempDir()
	page := filepath.Join(dir, "thread.html")
	os.WriteFile(page, []byte(`<p>1. Remove the drain plug with a 17mm socket</p><p>Install a new crush washer on the plug</p><p>Oil filter $12</p>`), 0o644)
	ctx := context.Background()

	var out bytes.Buffer
	if err := run(ctx, []string{"-file", page, "-make", "Mazda", "-task", "Oil change", "-emit-sql"}, &out); err != nil {
		t.Fatal(err)
	}
	dec := json.NewDecoder(&out)
	var g guide
	if err := dec.Decode(&g); err != nil {
		t.Fatal(err)
	}
	if g.Make != "Mazda" || g.Task != "Oil change" || g.Difficulty != 3 || g.TimeMin != 30 || g.TimeMax != 120 ||
		len(g.Steps) != 2 || !slices.Contains(g.Tools, "17mm socket") || g.Sources[0] != "file://"+page ||
		len(g.Parts) == 0 || g.Tradeoffs == nil || g.Mistakes == nil {
		t.Errorf("guide %+v", g)
	}
	if rest, _ := io.ReadAll(dec.Buffered()); !strings.Contains(string(rest), "INSERT INTO public.repair_guides") {
		t.Errorf("no SQL after the JSON: %q", rest)
	}

	// Nothing extracted: curator TODOs, empty arrays (never null), written to -out.
	empty := filepath.Join(dir, "empty.html")
	os.WriteFile(empty, []byte("<p>nothing here</p>"), 0o644)
	dst := filepath.Join(dir, "draft.json")
	out.Reset()
	if err := run(ctx, []string{"-url", "file://" + empty, "-make", "BMW", "-task", "Pads", "-out", dst}, &out); err != nil {
		t.Fatal(err)
	}
	raw, _ := os.ReadFile(dst)
	if out.Len() != 0 || !strings.Contains(string(raw), `"tools": []`) || !strings.Contains(string(raw), "TODO(curator)") ||
		!strings.Contains(string(raw), `"sources": [`+"\n"+`    "file://`) {
		t.Errorf("draft %s (stdout %q)", raw, out.String())
	}

	for _, tc := range []struct {
		name string
		args []string
		want string
	}{
		{"no source", []string{"-make", "BMW", "-task", "Pads"}, "-url or -file"},
		{"no make", []string{"-file", page, "-task", "Pads"}, "-make and -task"},
		{"short task", []string{"-file", page, "-make", "BMW", "-task", "ab"}, "-task"},
		{"long make", []string{"-file", page, "-make", strings.Repeat("x", 41), "-task", "Pads"}, "-make"},
		{"difficulty", []string{"-file", page, "-make", "BMW", "-task", "Pads", "-difficulty", "6"}, "-difficulty"},
		{"time", []string{"-file", page, "-make", "BMW", "-task", "Pads", "-time-min", "60", "-time-max", "30"}, "-time-max"},
		{"missing file", []string{"-file", filepath.Join(dir, "nope"), "-make", "BMW", "-task", "Pads"}, "no such file"},
		{"bad flag", []string{"-bogus"}, "bogus"},
	} {
		if err := run(ctx, tc.args, io.Discard); err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("%s: %v, want %q", tc.name, err, tc.want)
		}
	}
}

// TestCheckDupe stands in a fake psql on PATH.
func TestCheckDupe(t *testing.T) {
	bin := t.TempDir()
	psql := filepath.Join(bin, "psql")
	t.Setenv("PATH", bin)
	t.Setenv("DATABASE_URL", "postgres://local/x")
	g := &guide{Make: "BMW", Task: "Pads"}
	for _, tc := range []struct{ script, want string }{
		{"#!/bin/sh\necho 0\n", ""},
		{"#!/bin/sh\necho 1\n", "already exists"},
		{"#!/bin/sh\necho 'connection refused' >&2\nexit 2\n", "connection refused"},
	} {
		os.WriteFile(psql, []byte(tc.script), 0o755)
		_, err := guideSQL(g, true)
		if tc.want == "" && err != nil || tc.want != "" && (err == nil || !strings.Contains(err.Error(), tc.want)) {
			t.Errorf("%q: %v, want %q", tc.script, err, tc.want)
		}
	}
}
