package metrics

import (
	"math"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

func render(r *Registry) string {
	var b strings.Builder
	r.Render(&b)
	return b.String()
}

func TestCounterGauge(t *testing.T) {
	r := NewRegistry()
	c := r.Counter("c_total", "a counter", nil)
	g := r.Gauge("g", "a gauge", Labels{"b": "2", "a": "1"})
	c.Inc()
	c.Add(41)
	g.Inc()
	g.Inc()
	g.Dec()
	if c.Value() != 42 || g.Value() != 1 {
		t.Fatalf("counter %d gauge %d", c.Value(), g.Value())
	}
	out := render(r)
	for _, want := range []string{
		"# HELP c_total a counter\n# TYPE c_total counter\nc_total 42\n",
		"# HELP g a gauge\n# TYPE g gauge\n" + `g{a="1",b="2"} 1` + "\n",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("missing %q in\n%s", want, out)
		}
	}
	if strings.Index(out, "c_total") > strings.Index(out, "# HELP g ") {
		t.Errorf("families not sorted by name:\n%s", out)
	}
}

func TestFuncs(t *testing.T) {
	r := NewRegistry()
	v := 1.5
	r.GaugeFunc("gf", "h", nil, func() float64 { return v })
	r.CounterFunc("cf_total", "h", nil, func() float64 { return 3 })
	if out := render(r); !strings.Contains(out, "gf 1.5\n") || !strings.Contains(out, "# TYPE cf_total counter\ncf_total 3\n") {
		t.Fatalf("got\n%s", out)
	}
	v = 2
	if out := render(r); !strings.Contains(out, "gf 2\n") {
		t.Fatalf("gauge func not re-read at render:\n%s", out)
	}
}

func TestSharedNameDistinctLabels(t *testing.T) {
	r := NewRegistry()
	r.Counter("x_total", "h", Labels{"k": "a"}).Inc()
	r.Counter("x_total", "h", Labels{"k": "b"}).Add(2)
	out := render(r)
	if strings.Count(out, "# HELP x_total") != 1 || !strings.Contains(out, `x_total{k="a"} 1`) || !strings.Contains(out, `x_total{k="b"} 2`) {
		t.Fatalf("got\n%s", out)
	}
}

func mustPanic(t *testing.T, name string, f func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Errorf("%s: no panic", name)
		}
	}()
	f()
}

func TestRegistrationPanics(t *testing.T) {
	r := NewRegistry()
	r.Counter("dup", "h", nil)
	mustPanic(t, "duplicate series", func() { r.Counter("dup", "h", nil) })
	mustPanic(t, "kind mismatch", func() { r.Gauge("dup", "h", Labels{"x": "y"}) })
	mustPanic(t, "unsorted bounds", func() { r.Histogram("h", "h", nil, []float64{2, 1}) })
}

func TestHistogram(t *testing.T) {
	r := NewRegistry()
	h := r.Histogram("lat_seconds", "h", Labels{"op": "w"}, []float64{0.1, 1})
	for _, v := range []float64{0.05, 0.1, 0.5, 1, 5} {
		h.Observe(v)
	}
	h.ObserveDuration(2 * time.Second)
	out := render(r)
	for _, want := range []string{
		`lat_seconds_bucket{op="w",le="0.1"} 2` + "\n", // a value equal to a bound falls in it
		`lat_seconds_bucket{op="w",le="1"} 4` + "\n",
		`lat_seconds_bucket{op="w",le="+Inf"} 6` + "\n",
		`lat_seconds_sum{op="w"} 8.65` + "\n",
		`lat_seconds_count{op="w"} 6` + "\n",
		"# TYPE lat_seconds histogram\n",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("missing %q in\n%s", want, out)
		}
	}
}

func TestHistogramBoundsCopied(t *testing.T) {
	r := NewRegistry()
	b := []float64{1, 2}
	h := r.Histogram("h", "h", nil, b)
	b[0] = 100
	h.Observe(1.5)
	if out := render(r); !strings.Contains(out, `h_bucket{le="1"} 0`) || !strings.Contains(out, `h_bucket{le="2"} 1`) {
		t.Fatalf("caller's slice leaked into the histogram:\n%s", out)
	}
}

func TestConcurrent(t *testing.T) {
	r := NewRegistry()
	c := r.Counter("c_total", "h", nil)
	h := r.Histogram("h", "h", nil, LatencyBuckets)
	var wg sync.WaitGroup
	for range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 1000 {
				c.Inc()
				h.Observe(0.5)
				_ = render(r)
			}
		}()
	}
	wg.Wait()
	out := render(r)
	if c.Value() != 8000 || !strings.Contains(out, "h_count 8000\n") || !strings.Contains(out, "h_sum 4000\n") {
		t.Fatalf("lost updates: counter %d\n%s", c.Value(), out)
	}
}

func TestFormatFloat(t *testing.T) {
	for in, want := range map[float64]string{math.Inf(1): "+Inf", math.Inf(-1): "-Inf", math.NaN(): "NaN", 0.25: "0.25", 1e21: "1e+21"} {
		if got := formatFloat(in); got != want {
			t.Errorf("formatFloat(%v) = %q, want %q", in, got, want)
		}
	}
}

func TestHandlerAndRuntime(t *testing.T) {
	r := NewRegistry()
	r.RegisterRuntime()
	rec := httptest.NewRecorder()
	r.Handler().ServeHTTP(rec, httptest.NewRequest("GET", "/metrics", nil))
	if ct := rec.Header().Get("Content-Type"); ct != "text/plain; version=0.0.4; charset=utf-8" {
		t.Errorf("content type %q", ct)
	}
	body := rec.Body.String()
	for _, name := range []string{"process_start_time_seconds", "go_goroutines", "go_gomaxprocs",
		"go_memstats_heap_alloc_bytes", "go_memstats_sys_bytes", "go_gc_cycles_total", "go_gc_pause_seconds_total"} {
		if !strings.Contains(body, "\n"+name+" ") {
			t.Errorf("missing %s", name)
		}
	}
}
