package main

import (
	"context"
	"io"
	"net"
	"net/http"
	"testing"
	"time"

	"waypoints/server/internal/app"
)

func freeAddr(t *testing.T) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	return ln.Addr().String()
}

// TestGatewayBoots runs every registration in cmd/gateway order (a MustLookup
// out of order panics), serves, answers the probes, and shuts down cleanly.
func TestGatewayBoots(t *testing.T) {
	seen := map[string]bool{}
	for _, r := range registrations {
		if seen[r.name] {
			t.Fatalf("%s registered twice", r.name)
		}
		seen[r.name] = true
	}
	addr := freeAddr(t)
	a := app.New(app.Config{Env: "dev", Addr: addr, MetricsAddr: freeAddr(t), Node: "test", LogLevel: 12,
		LogFormat: "json", ShutdownTimeout: 2 * time.Second, MaxConns: 10})
	for _, r := range registrations {
		r.register(a)
	}
	ready := make(chan struct{})
	a.OnStart("test", func(context.Context) error { close(ready); return nil })
	ctx, cancel := context.WithCancel(context.Background())
	errc := make(chan error, 1)
	go func() { errc <- a.Run(ctx) }()
	<-ready
	for _, path := range []string{"/healthz", "/readyz"} {
		var resp *http.Response
		var err error
		for range 50 { // serving starts just after the start hooks
			if resp, err = http.Get("http://" + addr + path); err == nil {
				break
			}
			time.Sleep(10 * time.Millisecond)
		}
		if err != nil {
			t.Fatal(err)
		}
		b, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if resp.StatusCode != 200 || string(b) != "ok\n" {
			t.Fatalf("%s = %d %q", path, resp.StatusCode, b)
		}
	}
	resp, err := http.Get("http://" + addr + "/v1/meets")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("GET /v1/meets = %d, want 405 (route mounted for POST)", resp.StatusCode)
	}
	cancel()
	if err := <-errc; err != nil {
		t.Fatal(err)
	}
}
