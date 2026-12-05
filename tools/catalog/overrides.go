package main

import (
	"fmt"
	"log"
	"regexp"
	"strconv"
	"strings"
)

// override is one row of overrides.csv: a named trim with enthusiast specs for a range of
// model years. Match columns (displ, cyl, aspiration, trans, epa_contains) pick the EPA
// variants it labels; when a year has none, the row is inserted as its own variant.
type override struct {
	Make, Model string
	From, To    int
	Trim        string
	Displ       float64
	Cyl         int
	Asp         string
	Trans       string // "manual", "automatic", an exact "6-speed manual", or "" for any; also the inserted transmission
	EPAContains []string
	Drive       string
	HP, Torque  int
	Weight      int
	Redline     int
	Gears       string
	Source      string // page the numbers were read from (PRD GAR-8)
	MatchOnly   bool   // label matching EPA variants but never insert a variant of its own
}

var exactTrans = regexp.MustCompile(`^\d{1,2}-speed (manual|automatic|dual-clutch)$`)

func loadOverrides(path string) ([]override, error) {
	recs, err := readCSV(path)
	if err != nil || len(recs) == 0 {
		return nil, err
	}
	col := columns(recs[0])
	var out []override
	seen := map[string][]override{} // match key -> rows, to catch overlapping years
	for n, rec := range recs[1:] {
		line := n + 2
		var bad []string
		get := func(k string) string { return field(rec, col, k) }
		// num parses an optional integer column that must lie in [lo, hi] when present.
		num := func(k string, lo, hi int) int {
			s := get(k)
			if s == "" {
				return 0
			}
			v, err := strconv.Atoi(s)
			if err != nil || v < lo || v > hi {
				bad = append(bad, fmt.Sprintf("%s %q outside %d..%d", k, s, lo, hi))
			}
			return v
		}
		o := override{
			Make: get("make"), Model: get("model"), From: num("year_from", 1886, lastYear), To: num("year_to", 1886, lastYear),
			Trim: get("trim"), Cyl: num("cyl", 1, 16), Asp: get("aspiration"), Trans: get("trans"),
			Drive: get("drive"), HP: num("hp", 40, 2000), Torque: num("torque_lbft", 40, 2000), Weight: num("weight_lb", 1000, 10000),
			Redline: num("redline", 3000, 12000), Source: get("source_url"), MatchOnly: get("match_only") == "1",
		}
		if d := get("displ"); d != "" {
			if o.Displ, err = strconv.ParseFloat(d, 64); err != nil || o.Displ < 0.5 || o.Displ > 10 {
				bad = append(bad, fmt.Sprintf("displ %q outside 0.5..10", d))
			}
		}
		if e := get("epa_contains"); e != "" {
			// Spaces are kept so " si " matches the word and not "SIDI".
			o.EPAContains = strings.Split(strings.ToLower(rec[col["epa_contains"]]), "|")
		}
		if g := get("gears"); g != "" {
			for _, r := range strings.Split(g, ";") {
				if x, err := strconv.ParseFloat(r, 64); err != nil || x <= 0 || x > 10 {
					bad = append(bad, fmt.Sprintf("gear ratio %q", r))
				}
			}
			o.Gears = "[" + strings.ReplaceAll(g, ";", ",") + "]"
		}
		switch o.Asp {
		case "", "natural", "turbo", "supercharged", "twincharged":
		default:
			bad = append(bad, "aspiration "+o.Asp)
		}
		switch o.Drive {
		case "", "fwd", "rwd", "awd", "4wd":
		default:
			bad = append(bad, "drive "+o.Drive)
		}
		if o.Trans != "" && o.Trans != "manual" && o.Trans != "automatic" && o.Trans != "CVT" && !exactTrans.MatchString(o.Trans) {
			bad = append(bad, "trans "+o.Trans)
		}
		if m := get("match_only"); m != "" && m != "1" {
			bad = append(bad, "match_only "+m)
		}
		if o.Make == "" || o.Model == "" || o.From == 0 || o.To < o.From {
			bad = append(bad, "make, model, and years are required")
		}
		if !validSource(o.Source) {
			bad = append(bad, "source_url is required")
		}
		// Two rows that select the same variants over overlapping years: the first labels them
		// and the second never sees them (matches skips labelled variants).
		key := strings.ToLower(strings.Join([]string{o.Make, o.Model, o.Trim, get("displ"), get("cyl"), o.Asp, o.Trans,
			strings.Join(o.EPAContains, "|")}, ","))
		for _, p := range seen[key] {
			if o.From <= p.To && p.From <= o.To {
				bad = append(bad, fmt.Sprintf("years overlap another row for %s %s %d-%d", p.Make, p.Model, p.From, p.To))
			}
		}
		if len(bad) > 0 {
			return nil, fmt.Errorf("%s line %d: %s", path, line, strings.Join(bad, "; "))
		}
		seen[key] = append(seen[key], o)
		out = append(out, o)
	}
	return out, nil
}

func (o override) matches(v variantRow) bool {
	if v.fromOverride || v.Source == "vpic" || !strings.EqualFold(v.Make, o.Make) || !strings.EqualFold(v.Model, o.Model) ||
		v.Year < o.From || v.Year > o.To {
		return false
	}
	if o.Displ != 0 && abs(v.Displ-o.Displ) > 0.051 {
		return false
	}
	if o.Cyl != 0 && v.Cyl != o.Cyl {
		return false
	}
	if o.Asp != "" && v.Asp != o.Asp {
		return false
	}
	if o.Trans != "" && !o.transMatches(v.Trans) {
		return false
	}
	if len(o.EPAContains) > 0 {
		raw := " " + strings.ToLower(v.EPAModel+" "+v.EngDscr) + " "
		for _, s := range o.EPAContains {
			if strings.Contains(raw, s) {
				return true
			}
		}
		return false
	}
	return v.Trim == ""
}

func applyOverrides(vs []variantRow, os []override) []variantRow {
	known := map[string]bool{}
	for _, v := range vs {
		known[strings.ToLower(v.Make+"|"+v.Model)] = true
	}
	for _, o := range os {
		if !known[strings.ToLower(o.Make+"|"+o.Model)] {
			log.Printf("overrides.csv: no catalog model %s %s; row skipped", o.Make, o.Model)
			continue
		}
		hit := map[int]bool{}
		for i := range vs {
			if o.matches(vs[i]) {
				v := &vs[i]
				if o.Trim != "" {
					v.Trim = o.Trim
				}
				o.fill(v)
				hit[v.Year] = true
			}
		}
		if (o.Displ == 0 && o.Cyl == 0) || o.MatchOnly {
			continue
		}
		for y := o.From; y <= o.To; y++ {
			if hit[y] || y > lastYear {
				continue
			}
			v := variantRow{
				Make: o.Make, Model: o.Model, Year: y, Trim: o.Trim, Displ: o.Displ, Cyl: o.Cyl,
				Asp: o.Asp, Drive: o.Drive,
			}
			if v.Asp == "" {
				v.Asp = "natural"
			}
			v.Engine = engineOf(epaRow{Make: o.Make, Model: o.Model, Displ: o.Displ, Cyl: o.Cyl,
				Turbo: v.Asp == "turbo" || v.Asp == "twincharged", Super: v.Asp == "supercharged" || v.Asp == "twincharged"})
			v.Trans = o.Trans
			o.fill(&v)
			vs = append(vs, v)
		}
	}
	return vs
}

// transMatches compares a transmission class ("manual", "automatic") or, when the row names
// one ("6-speed manual"), the exact transmission, which separates trims EPA lists alike.
func (o override) transMatches(t string) bool {
	if strings.Contains(o.Trans, "speed") || o.Trans == "CVT" {
		return strings.EqualFold(t, o.Trans)
	}
	return transKind(t) == o.Trans
}

func (o override) fill(v *variantRow) {
	v.fromOverride = true
	v.Source = "override"
	if o.HP > 0 {
		v.HP = o.HP
	}
	if o.Torque > 0 {
		v.Torque = o.Torque
	}
	if o.Weight > 0 {
		v.Weight = o.Weight
	}
	if o.Redline > 0 {
		v.Redline = o.Redline
	}
	if o.Gears != "" {
		v.Gears = o.Gears
	}
	if v.Drive == "" {
		v.Drive = o.Drive
	}
}
