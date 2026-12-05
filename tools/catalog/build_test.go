package main

import (
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
)

func refsOf(names ...string) []modelRef {
	var out []modelRef
	for _, n := range names {
		out = append(out, modelRef{name: n, toks: normWords(n), years: map[int]bool{2020: true}})
	}
	return out
}

func TestAssignModel(t *testing.T) {
	refs := refsOf("Mustang", "F-150", "Mustang Mach-E", "Civic")
	for _, tc := range []struct {
		r           epaRow
		model, trim string
	}{
		{epaRow{Year: 2020, Model: "Shelby GT350 Mustang"}, "Mustang", "Shelby GT350"},
		{epaRow{Year: 2020, Model: "Mustang Convertible"}, "Mustang", ""},
		{epaRow{Year: 2020, Model: "Mustang Mach-E AWD"}, "Mustang Mach-E", ""}, // longest match wins
		{epaRow{Year: 2020, Model: "F150 Pickup 4WD"}, "F-150", ""},             // joined spelling
		{epaRow{Year: 2020, Model: "Civic 4Dr Si"}, "Civic", "Si"},
		{epaRow{Year: 2020, Model: "Ranger 2WD", BaseModel: "Ranger"}, "Ranger", ""},               // not in vPIC: EPA base model
		{epaRow{Year: 2020, Model: "Impreza Wagon/Outback Sport AWD"}, "Impreza", "Outback Sport"}, // cut at the slash
		{epaRow{Year: 2020, Model: "Sport Trac", BaseModel: "Explorer"}, "Explorer", "Sport Trac"},
		{epaRow{Year: 2020, Model: "4WD Coupe"}, "", ""}, // nothing but noise
	} {
		model, trim := assignModel(refs, tc.r)
		if model != tc.model || trim != tc.trim {
			t.Errorf("assignModel(%q) = %q, %q; want %q, %q", tc.r.Model, model, trim, tc.model, tc.trim)
		}
	}
	// A model sold that year beats a longer one that was not.
	refs = []modelRef{{name: "Cooper", toks: []string{"cooper"}, years: map[int]bool{2020: true}},
		{name: "Cooper Countryman", toks: []string{"cooper", "countryman"}, years: map[int]bool{2010: true}}}
	if m, trim := assignModel(refs, epaRow{Year: 2020, Model: "Cooper Countryman"}); m != "Cooper" || trim != "Countryman" {
		t.Errorf("year preference: %q %q", m, trim)
	}
}

func TestFindRun(t *testing.T) {
	hay := []string{"shelby", "gt350", "mustang"}
	for _, tc := range []struct {
		needle []string
		want   int
	}{{[]string{"mustang"}, 2}, {[]string{"gt350", "mustang"}, 1}, {[]string{"mustang", "x"}, -1}, {nil, -1},
		{[]string{"a", "b", "c", "d"}, -1}} {
		if got := findRun(hay, tc.needle); got != tc.want {
			t.Errorf("findRun(%v) = %d, want %d", tc.needle, got, tc.want)
		}
	}
	if findJoined([]string{"f150", "pickup"}, "f150") != 0 || findJoined([]string{"x"}, "f150") != -1 {
		t.Error("findJoined")
	}
}

func TestOverrideMatches(t *testing.T) {
	o := override{Make: "Honda", Model: "Civic", From: 2017, To: 2021, Displ: 2.0, Cyl: 4, Asp: "turbo", Trans: "manual"}
	base := variantRow{Make: "honda", Model: "CIVIC", Year: 2019, Displ: 2.04, Cyl: 4, Asp: "turbo", Trans: "6-speed manual", Source: "epa"}
	for _, tc := range []struct {
		name string
		edit func(*variantRow)
		want bool
	}{
		{"match, case-insensitive names", func(*variantRow) {}, true},
		{"before", func(v *variantRow) { v.Year = 2016 }, false},
		{"after", func(v *variantRow) { v.Year = 2022 }, false},
		{"other model", func(v *variantRow) { v.Model = "Accord" }, false},
		{"displ off", func(v *variantRow) { v.Displ = 1.5 }, false},
		{"cyl off", func(v *variantRow) { v.Cyl = 6 }, false},
		{"natural", func(v *variantRow) { v.Asp = "natural" }, false},
		{"automatic", func(v *variantRow) { v.Trans = "CVT" }, false},
		{"already labelled", func(v *variantRow) { v.fromOverride = true }, false},
		{"bare vPIC row", func(v *variantRow) { v.Source = "vpic" }, false},
		{"trimmed variant without epa_contains", func(v *variantRow) { v.Trim = "Si" }, false},
	} {
		v := base
		tc.edit(&v)
		if got := o.matches(v); got != tc.want {
			t.Errorf("%s: %v", tc.name, got)
		}
	}
	o.EPAContains = []string{" type r ", "si "}
	for raw, want := range map[string]bool{"Civic 5Dr Type R": true, "Civic Si": true, "Civic SIDI": false, "Civic": false} {
		v := base
		v.EPAModel, v.Trim = raw, "x"
		if got := o.matches(v); got != want {
			t.Errorf("epa_contains vs %q: %v", raw, got)
		}
	}
	exact := override{Trans: "6-speed manual"}
	if !exact.transMatches("6-Speed Manual") || exact.transMatches("5-speed manual") {
		t.Error("exact transmission")
	}
	if !(override{Trans: "CVT"}).transMatches("CVT") || !(override{Trans: "automatic"}).transMatches("10-speed automatic") {
		t.Error("CVT / class transmission")
	}
}

func TestApplyOverrides(t *testing.T) {
	vs := []variantRow{
		{Make: "Honda", Model: "Civic", Year: 2019, Displ: 2.0, Cyl: 4, Asp: "turbo", Trans: "6-speed manual", Source: "epa", Drive: "fwd", HP: 280, Weight: 3000},
		{Make: "Honda", Model: "Civic", Year: 2019, Displ: 1.5, Cyl: 4, Asp: "turbo", Trans: "CVT", Source: "epa"},
	}
	os := []override{
		{Make: "Honda", Model: "Civic", From: 2018, To: 2020, Trim: "Type R", Displ: 2.0, Cyl: 4, Asp: "turbo", Trans: "6-speed manual",
			Drive: "awd", HP: 306, Torque: 295, Redline: 7000, Gears: "[3.6]"},
		{Make: "Honda", Model: "Civic", From: 2019, To: 2019, Trim: "Sport", Displ: 1.5, Cyl: 4, Asp: "turbo", Trans: "CVT", HP: 180, MatchOnly: true},
		{Make: "Honda", Model: "Civic", From: 2030, To: 2031, Displ: 2.0, Cyl: 4},   // past lastYear: never inserted
		{Make: "Honda", Model: "Prelude", From: 1990, To: 1991, Displ: 2.0, Cyl: 4}, // model not in the catalog: skipped
		{Make: "Honda", Model: "Civic", From: 2010, To: 2010, Trim: "Label only"},   // no displ or cyl: never inserted
	}
	out := applyOverrides(slices.Clone(vs), os)
	if len(out) != 4 {
		t.Fatalf("%d variants: %+v", len(out), out)
	}
	tr := out[0]
	if tr.Trim != "Type R" || tr.HP != 306 || tr.Torque != 295 || tr.Redline != 7000 || tr.Gears != "[3.6]" || tr.Weight != 3000 ||
		tr.Drive != "fwd" || tr.Source != "override" || !tr.fromOverride {
		t.Errorf("labelled %+v", tr)
	}
	if out[1].Trim != "Sport" || out[1].HP != 180 {
		t.Errorf("match only %+v", out[1])
	}
	var years []int
	for _, v := range out[2:] {
		years = append(years, v.Year)
		if v.Trim != "Type R" || v.Engine != "2.0 L I4 turbo" || v.Drive != "awd" || v.Trans != "6-speed manual" || v.Source != "override" {
			t.Errorf("inserted %+v", v)
		}
	}
	if !slices.Equal(years, []int{2018, 2020}) {
		t.Errorf("inserted years %v, want 2018 and 2020", years)
	}
	ins := applyOverrides([]variantRow{{Make: "Mazda", Model: "RX-7", Year: 1990, Source: "vpic"}},
		[]override{{Make: "Mazda", Model: "RX-7", From: 1993, To: 1993, Displ: 1.3, Cyl: 2, Asp: "twincharged"}})
	if len(ins) != 2 || ins[1].Engine != "1.3 L rotary twincharged" {
		t.Errorf("inserted %+v", ins)
	}
	nat := applyOverrides([]variantRow{{Make: "Honda", Model: "S2000", Year: 2000, Source: "vpic"}},
		[]override{{Make: "Honda", Model: "S2000", From: 2001, To: 2001, Displ: 2.0, Cyl: 4}})
	if nat[1].Asp != "natural" || nat[1].Engine != "2.0 L I4" {
		t.Errorf("default aspiration %+v", nat[1])
	}
}

func TestApplySupplement(t *testing.T) {
	vs := []variantRow{
		{Make: "Chevrolet", Model: "Camaro", Year: 1982, Source: "epa"},
		{Make: "Chevrolet", Model: "Camaro", Year: 1969, Source: "vpic"}, // bare: does not cover the year
		{Make: "Chevrolet", Model: "Corvette", Year: 1965, Source: "epa"},
	}
	rows := []supplementRow{
		{Make: "chevrolet", Model: "CAMARO", From: 1968, To: 1969, Trim: "First generation"},
		{Make: "Chevrolet", Model: "Camaro", From: 1968, To: 1968, Trim: "first generation"}, // same trim, other case: added once
		{Make: "Chevrolet", Model: "Corvette", From: 1965, To: 1966},
		{Make: "Chevrolet", Model: "Nomad", From: lastYear, To: lastYear + 3},
		{Make: "Tatra", Model: "T87", From: 1937, To: 1950},
	}
	out := applySupplement(vs, rows)
	var got []string
	for _, v := range out[len(vs):] {
		if v.Source != "supplement" {
			t.Errorf("source %q", v.Source)
		}
		got = append(got, v.Make+" "+v.Model+" "+itoa(v.Year)+" "+v.Trim)
	}
	want := []string{"Chevrolet Camaro 1968 First generation", "Chevrolet Camaro 1969 First generation", "Chevrolet Corvette 1966 ",
		"Chevrolet Nomad " + itoa(lastYear) + " "}
	if !slices.Equal(got, want) {
		t.Errorf("added %q, want %q", got, want)
	}
}

var itoa = strconv.Itoa

func TestAttachTestCars(t *testing.T) {
	vs := []variantRow{
		{Make: "Ford", Model: "Mustang", Year: 2020, Displ: 5.0, Cyl: 8, Trans: "6-speed manual", Source: "epa"},
		{Make: "Ford", Model: "Mustang", Year: 2020, Trim: "Shelby GT350", Displ: 5.2, Cyl: 8, Trans: "6-speed manual", Source: "epa"},
		{Make: "Ford", Model: "Mustang", Year: 2020, Displ: 2.3, Cyl: 4, Trans: "10-speed automatic", Source: "epa"},
		{Make: "Ford", Model: "Mustang", Year: 2019, Source: "vpic"},
		{Make: "Tesla", Model: "Model 3", Year: 2020, Source: "epa"},
	}
	tests := []testCar{
		{Year: 2020, Make: "ford", Model: "Mustang GT", Displ: 5.0, Cyl: 8, Trans: "manual", HP: 460, ETW: 4000},
		{Year: 2020, Make: "ford", Model: "Mustang GT", Displ: 5.0, Cyl: 8, Trans: "manual", HP: 460, ETW: 3875},
		{Year: 2020, Make: "ford", Model: "Mustang Bullitt", Displ: 5.0, Cyl: 8, Trans: "manual", HP: 480, ETW: 3750},
		{Year: 2020, Make: "ford", Model: "Mustang Shelby GT350", Displ: 5.2, Cyl: 8, Trans: "manual", HP: 526, ETW: 4000},
		{Year: 2020, Make: "ford", Model: "Mustang Shelby GT500", Displ: 5.2, Cyl: 8, Trans: "manual", HP: 760, ETW: 4500},
		{Year: 2020, Make: "ford", Model: "Explorer", Displ: 2.3, Cyl: 4, Trans: "automatic", HP: 300, ETW: 4500},
	}
	attachTestCars(vs, tests)
	if v := vs[0]; v.HP != 460 || v.Weight != 3575 || v.Source != "epa+test" {
		t.Errorf("mode hp and lightest weight: %+v", v)
	}
	if v := vs[1]; v.HP != 526 {
		t.Errorf("trim word preferred: %+v", v)
	}
	if v := vs[2]; v.HP != 0 || v.Source != "epa" {
		t.Errorf("no shared model word: %+v", v)
	}
	if vs[3].Source != "vpic" || vs[4].HP != 0 {
		t.Error("bare and electric rows are left alone")
	}
}

func TestModeHP(t *testing.T) {
	hp, etw := modeHP([]testCar{{HP: 300, ETW: 4000}, {HP: 300, ETW: 0}, {HP: 300, ETW: 3500}, {HP: 250, ETW: 3000}})
	if hp != 300 || etw != 3500 {
		t.Errorf("modeHP = %d, %d", hp, etw)
	}
	if hp, _ := modeHP([]testCar{{HP: 310}, {HP: 300}}); hp != 300 {
		t.Errorf("ties go low: %d", hp)
	}
}

func TestDedupe(t *testing.T) {
	vs := []variantRow{
		{Make: "Ford", Model: "Mustang", Year: 2020, Engine: "5.0 L V8", Trans: "6-speed manual", Source: "epa", Weight: 3800},
		{Make: "Ford", Model: "MUSTANG", Year: 2020, Engine: "5.0 L V8", Trans: "6-speed manual", Source: "epa+test", HP: 460, Weight: 3700},
		{Make: "Ford", Model: "Mustang", Year: 2020, Source: "vpic"},
		{Make: "Ford", Model: "Mustang", Year: 1975, Source: "vpic"},
		{Make: "Ford", Model: "Mustang", Year: 2021, Engine: "5.0 L V8", Source: "override", Weight: 3900, fromOverride: true},
		{Make: "Ford", Model: "Mustang", Year: 2021, Engine: "5.0 L V8", Source: "epa", Weight: 3600},
	}
	out := dedupe(vs)
	if len(out) != 3 {
		t.Fatalf("%d rows: %+v", len(out), out)
	}
	if out[0].HP != 460 || out[0].Weight != 3700 || out[0].Source != "epa" {
		t.Errorf("merged %+v", out[0])
	}
	if out[1].Year != 1975 || out[1].Source != "vpic" {
		t.Errorf("bare year kept %+v", out[1])
	}
	if out[2].Weight != 3900 {
		t.Errorf("override weight replaced: %+v", out[2])
	}
}

func TestStableID(t *testing.T) {
	used := map[int64]bool{}
	a := stableID("variant|x", 1<<40, used)
	if a < 1 || a >= 1<<40 {
		t.Fatalf("id %d out of range", a)
	}
	if b := stableID("variant|x", 1<<40, map[int64]bool{}); b != a {
		t.Error("ids are not stable")
	}
	if b := stableID("variant|x", 1<<40, used); b == a || !used[b] {
		t.Error("collision not probed")
	}
	// Probing wraps to 1 past the limit.
	small := map[int64]bool{}
	for range 3 {
		stableID("k", 4, small)
	}
	if len(small) != 3 || small[0] || small[4] {
		t.Errorf("small ids %v", small)
	}
}

func fixtureCatalog() *catalog {
	vp := map[string]*vpicMake{
		"Ford": {models: map[int]string{1: "MUSTANG", 2: "Mustang", 3: "'Quoted", 4: "Bronco"},
			years: map[int]map[int]bool{1: {2020: true}, 2: {2021: true}, 3: {2020: true}, 4: {}}},
	}
	rows := []epaRow{
		{Year: 2020, Make: "Ford", Model: "Mustang Convertible", Displ: 5.0, Cyl: 8, Drive: "Rear-Wheel Drive", Trany: "Manual 6-spd"},
		{Year: 2020, Make: "Ford", Model: "Mustang", Displ: 5.0, Cyl: 8, Drive: "Rear-Wheel Drive", Trany: "Manual 6-spd"},
		{Year: 2020, Make: "Ford", Model: "Mustang Mach-E AWD", Drive: "All-Wheel Drive", Trany: "Automatic (A1)", Turbo: true},
	}
	tests := []testCar{{Year: 2020, Make: "ford", Model: "Mustang GT", Displ: 5.0, Cyl: 8, Trans: "manual", HP: 460, ETW: 4000}}
	sup := []supplementRow{{Make: "Ford", Model: "Mustang", From: 1965, To: 1966, Source: "https://e.com"}}
	ovr := []override{{Make: "Ford", Model: "Mustang", From: 2020, To: 2020, Displ: 5.0, Cyl: 8, Trans: "manual", Torque: 420, Redline: 7500}}
	return build(vp, rows, tests, sup, ovr)
}

func TestBuild(t *testing.T) {
	c := fixtureCatalog()
	if len(c.makes) != 1 || c.makes[0].Name != "Ford" || c.makes[0].Popular == 0 {
		t.Fatalf("makes %+v", c.makes)
	}
	var models []string
	for _, m := range c.models {
		models = append(models, m.Name+" "+itoa(m.YearFrom)+"-"+itoa(m.YearTo))
	}
	slices.Sort(models)
	if !slices.Equal(models, []string{"Mustang 1965-2021"}) {
		t.Fatalf("models %q", models)
	}
	var got []string
	for _, v := range c.variants {
		got = append(got, strings.Join([]string{v.Model, itoa(v.Year), v.Trim, v.Engine, v.Asp, v.Drive, v.Trans, v.Source,
			itoa(v.HP), itoa(v.Torque), itoa(v.Weight), itoa(v.Redline)}, "|"))
		if v.ID == 0 || v.ModelID == 0 {
			t.Errorf("unassigned ids %+v", v)
		}
	}
	want := []string{
		"Mustang|2021||||||vpic|0|0|0|0",
		"Mustang|2020||5.0 L V8|natural|rwd|6-speed manual|override|460|420|3700|7500", // coupe and convertible collapse
		"Mustang|2020|Mach-E|Electric||awd|single-speed|epa|0|0|0|0",                   // no vPIC Mach-E: the leftover word is the trim
		"Mustang|1966||||||supplement|0|0|0|0",
		"Mustang|1965||||||supplement|0|0|0|0",
	}
	if !slices.Equal(got, want) {
		t.Errorf("variants\n%s\nwant\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
	// Ids survive a rebuild.
	again := fixtureCatalog()
	for i := range c.variants {
		if again.variants[i].ID != c.variants[i].ID {
			t.Fatal("variant ids changed between builds")
		}
	}
}

func TestWriteSQLite(t *testing.T) {
	path := filepath.Join(t.TempDir(), "sub", "catalog.sqlite")
	if err := writeSQLite(path, fixtureCatalog(), "2026.01.02"); err != nil {
		t.Fatal(err)
	}
	if err := writeSQLite(path, fixtureCatalog(), "2026.01.03"); err != nil { // replaces the old file
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var version string
	var makes, models, variants, nullTrim, match int
	db.QueryRow(`SELECT value FROM meta WHERE key = 'version'`).Scan(&version)
	db.QueryRow(`SELECT count(*) FROM make`).Scan(&makes)
	db.QueryRow(`SELECT count(*) FROM model`).Scan(&models)
	db.QueryRow(`SELECT count(*) FROM variant`).Scan(&variants)
	db.QueryRow(`SELECT count(*) FROM variant WHERE trim IS NULL AND hp IS NULL AND spec_source = 'supplement'`).Scan(&nullTrim)
	db.QueryRow(`SELECT count(*) FROM variant_fts WHERE variant_fts MATCH 'mache'`).Scan(&match)
	if version != "2026.01.03" || makes != 1 || models != 1 || variants != 5 || nullTrim != 2 || match != 1 {
		t.Fatalf("version %s, %d makes, %d models, %d variants, %d null-spec supplement rows, %d fts hits", version, makes, models, variants, nullTrim, match)
	}
	var orphans int
	db.QueryRow(`SELECT count(*) FROM variant v LEFT JOIN model m ON m.id = v.model_id WHERE m.id IS NULL`).Scan(&orphans)
	if orphans != 0 {
		t.Errorf("%d variants without a model", orphans)
	}
	var hp, torque int
	var gears sql.NullString
	db.QueryRow(`SELECT hp, torque_lbft, gears_json FROM variant WHERE spec_source = 'override'`).Scan(&hp, &torque, &gears)
	if hp != 460 || torque != 420 || gears.Valid {
		t.Errorf("override row hp %d torque %d gears %v", hp, torque, gears)
	}
}

func TestWriteManifest(t *testing.T) {
	dir := t.TempDir()
	out := filepath.Join(dir, "catalog.sqlite.lzfse")
	os.WriteFile(out, []byte("abc"), 0o644)
	if err := writeManifest(out, "https://cdn.example.com/catalog.sqlite.lzfse", "v1"); err != nil {
		t.Fatal(err)
	}
	raw, _ := os.ReadFile(filepath.Join(dir, "manifest.json"))
	var m map[string]any
	if err := json.Unmarshal(raw, &m); err != nil {
		t.Fatal(err)
	}
	if m["version"] != "v1" || m["url"] != "https://cdn.example.com/catalog.sqlite.lzfse" || m["bytes"] != 3.0 ||
		m["sha256"] != "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" {
		t.Errorf("manifest %v", m)
	}
	if err := writeManifest(filepath.Join(dir, "missing"), "u", ""); err == nil {
		t.Error("manifest for a missing file")
	}
}

func TestNulls(t *testing.T) {
	if nullS("") != nil || nullS("x") != "x" || nullI(0) != nil || nullI(3) != 3 || nullF(0) != nil || nullF(1.5) != 1.5 {
		t.Error("null helpers")
	}
}
