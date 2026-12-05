package main

import (
	"slices"
	"testing"
)

func TestNorm(t *testing.T) {
	for in, want := range map[string]string{"F-150": "f150", "f 150": "f150", "Mercedes-Benz": "mercedesbenz", "": "", "--": "", "Škoda": "škoda"} {
		if got := norm(in); got != want {
			t.Errorf("norm(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestWords(t *testing.T) {
	if got := words("Impreza/Outback Sport, AWD  x"); !slices.Equal(got, []string{"Impreza", "Outback", "Sport", "AWD", "x"}) {
		t.Errorf("words = %q", got)
	}
}

func TestIsNoise(t *testing.T) {
	for w, want := range map[string]bool{"4Dr": true, "AWD": true, "Coupe": true, "C1500": true, "K2500": true, "k": false,
		"Targa": false, "GT": false, "-": true, "C15000": false, "Si": false} {
		if got := isNoise(w); got != want {
			t.Errorf("isNoise(%q) = %v, want %v", w, got, want)
		}
	}
}

func TestDisplayName(t *testing.T) {
	for in, want := range map[string]string{
		"MUSTANG":         "Mustang",
		"WRX":             "WRX",
		"F-150":           "F-150",
		"GRAND  CHEROKEE": "Grand Cherokee",
		"Model 3":         "Model 3",
		"CR-V":            "CR-V",
		"MX-5 MIATA":      "MX-5 Miata",
		"GOLF GTI":        "Golf GTI",
	} {
		if got := displayName(in); got != want {
			t.Errorf("displayName(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestAspirationOf(t *testing.T) {
	for _, tc := range []struct {
		turbo, super bool
		want         string
	}{{false, false, "natural"}, {true, false, "turbo"}, {false, true, "supercharged"}, {true, true, "twincharged"}} {
		if got := aspirationOf(tc.turbo, tc.super); got != tc.want {
			t.Errorf("aspirationOf(%v, %v) = %q", tc.turbo, tc.super, got)
		}
	}
}

func TestDriveOf(t *testing.T) {
	for in, want := range map[string]string{
		"Front-Wheel Drive": "fwd", "Rear-Wheel Drive": "rwd", "All-Wheel Drive": "awd",
		"4-Wheel or All-Wheel Drive": "awd", "4-Wheel Drive": "4wd", "Part-time 4WD": "4wd", "2-Wheel Drive": "", "": "",
	} {
		if got := driveOf(in); got != want {
			t.Errorf("driveOf(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestTransmissionOf(t *testing.T) {
	for in, want := range map[string]string{
		"Automatic (S10)":                  "10-speed automatic",
		"Automatic 4-spd":                  "4-speed automatic",
		"Manual 6-spd":                     "6-speed manual",
		"Automatic (AM-S7)":                "7-speed dual-clutch",
		"Automatic (AV-S6)":                "CVT",
		"Automatic (variable gear ratios)": "CVT",
		"Automatic (A1)":                   "single-speed",
		"Automatic (AM6)":                  "6-speed dual-clutch",
		"Automatic":                        "automatic",
		"":                                 "",
	} {
		if got := transmissionOf(in); got != want {
			t.Errorf("transmissionOf(%q) = %q, want %q", in, got, want)
		}
	}
	if transKind("6-speed manual") != "manual" || transKind("CVT") != "automatic" || transKind("") != "automatic" {
		t.Error("transKind")
	}
}

func TestLayout(t *testing.T) {
	for _, tc := range []struct {
		make, model string
		cyl         int
		displ       float64
		want        string
	}{
		{"Subaru", "WRX", 4, 2.0, "H"},
		{"Subaru", "Ascent", 6, 3.6, "H"},
		{"Porsche", "911 Carrera", 6, 3.0, "H"},
		{"Porsche", "Cayenne", 6, 3.0, "V"},
		{"Honda", "Civic", 4, 2.0, "I"},
		{"Audi", "RS 3", 5, 2.5, "I"},
		{"BMW", "M3", 6, 3.0, "I"},
		{"Toyota", "GR Supra", 6, 3.0, "I"},
		{"Toyota", "Tacoma", 6, 3.5, "V"},
		{"Jeep", "Wrangler", 6, 4.0, "I"},
		{"Ford", "Mustang", 8, 5.0, "V"},
		{"Bentley", "Continental GT", 12, 6.0, "W"},
		{"Ferrari", "812", 12, 6.5, "V"},
		{"Bugatti", "Chiron", 16, 8.0, "W"},
	} {
		if got := layout(tc.make, tc.model, tc.cyl, tc.displ); got != tc.want {
			t.Errorf("layout(%s %s %d %.1f) = %s, want %s", tc.make, tc.model, tc.cyl, tc.displ, got, tc.want)
		}
	}
}

func TestEngineOf(t *testing.T) {
	for _, tc := range []struct {
		r    epaRow
		want string
	}{
		{epaRow{Make: "Tesla", Model: "Model 3"}, "Electric"},
		{epaRow{Make: "Mazda", Model: "RX-8", Displ: 1.3}, "1.3 L rotary"},
		{epaRow{Make: "Mazda", Model: "Cosmo", Displ: 1.3, EngDscr: "ROTARY"}, "1.3 L rotary"},
		{epaRow{Make: "Subaru", Model: "WRX", Displ: 2.0, Cyl: 4, Turbo: true}, "2.0 L H4 turbo"},
		{epaRow{Make: "Ford", Model: "Mustang", Displ: 5.2, Cyl: 8, Super: true}, "5.2 L V8 supercharged"},
		{epaRow{Make: "Volvo", Model: "XC90", Displ: 2.0, Cyl: 4, Turbo: true, Super: true}, "2.0 L I4 twincharged"},
		{epaRow{Make: "Toyota", Model: "Prius", Displ: 1.8, Cyl: 4, ATVType: "Hybrid"}, "1.8 L I4 hybrid"},
		{epaRow{Make: "Toyota", Model: "Prius Prime", Displ: 1.8, Cyl: 4, ATVType: "Plug-in Hybrid"}, "1.8 L I4 plug-in hybrid"},
		{epaRow{Make: "Honda", Model: "Accord", Displ: 2.0, Cyl: 4, EngDscr: "HEV"}, "2.0 L I4 hybrid"},
		{epaRow{Make: "Ford", Model: "X", Displ: 3.0}, "3.0 L"},
	} {
		if got := engineOf(tc.r); got != tc.want {
			t.Errorf("engineOf(%+v) = %q, want %q", tc.r, got, tc.want)
		}
	}
}

func TestFTSText(t *testing.T) {
	for _, tc := range []struct{ make, model, trim, want string }{
		{"Ford", "F-150", "Raptor", "ford f-150 raptor f150"},
		{"Chevrolet", "Camaro", "", "chevrolet camaro  chevy"},
		{"Mercedes-Benz", "C-Class", "AMG C 63", "mercedes-benz c-class amg c 63 mercedes benz merc mercedesbenz cclass"},
	} {
		if got := ftsText(tc.make, tc.model, tc.trim); got != tc.want {
			t.Errorf("ftsText(%s, %s, %s) = %q, want %q", tc.make, tc.model, tc.trim, got, tc.want)
		}
	}
}
