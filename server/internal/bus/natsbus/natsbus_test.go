package natsbus

import (
	"context"
	"net"
	"os/exec"
	"slices"
	"strconv"
	"sync"
	"testing"
	"time"

	"waypoints/server/internal/app"
	"waypoints/server/internal/bus"
)

// startServer runs a throwaway nats-server and returns its URL.
func startServer(t *testing.T) string {
	t.Helper()
	bin, err := exec.LookPath("nats-server")
	if err != nil {
		t.Skip("nats-server not installed")
	}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := ln.Addr().(*net.TCPAddr).Port
	ln.Close()
	cmd := exec.Command(bin, "-a", "127.0.0.1", "-p", strconv.Itoa(port))
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = cmd.Process.Kill(); _ = cmd.Wait() })
	addr := "127.0.0.1:" + strconv.Itoa(port)
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(20 * time.Millisecond) {
		if c, err := net.Dial("tcp", addr); err == nil {
			c.Close()
			return "nats://" + addr
		}
	}
	t.Fatal("nats-server did not start")
	return ""
}

func node(t *testing.T, url, name string) bus.Bus {
	t.Helper()
	a := app.New(app.Config{NATSURL: url, Node: name})
	Register(a)
	b := app.MustLookup[bus.Bus](a)
	t.Cleanup(func() { _ = b.(*Bus).nc.Drain() })
	return b
}

func TestPublishSubscribeAcrossNodes(t *testing.T) {
	url := startServer(t)
	a, b := node(t, url, "a"), node(t, url, "b")
	if a.Local() {
		t.Fatal("NATS bus must not be local")
	}
	var mu sync.Mutex
	var got []string
	done := make(chan struct{})
	un, err := b.Subscribe("u.1", func(m bus.Msg) {
		if m.Reply != nil {
			t.Error("plain publish carried a reply")
		}
		mu.Lock()
		got = append(got, string(m.Data))
		if len(got) == 100 {
			close(done)
		}
		mu.Unlock()
	})
	if err != nil {
		t.Fatal(err)
	}
	_ = b.(*Bus).nc.Flush() // the interest must reach the server before a publishes
	want := make([]string, 100)
	for i := range want {
		want[i] = strconv.Itoa(i)
		if err := a.Publish("u.1", []byte(want[i])); err != nil {
			t.Fatal(err)
		}
	}
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("timed out")
	}
	mu.Lock()
	if !slices.Equal(got, want) {
		t.Fatalf("order lost: %v", got)
	}
	mu.Unlock()

	un()
	un()
	_ = b.(*Bus).nc.Flush()
	_ = a.Publish("u.1", []byte("late"))
	_ = a.(*Bus).nc.Flush()
	time.Sleep(100 * time.Millisecond)
	mu.Lock()
	defer mu.Unlock()
	if len(got) != 100 {
		t.Fatalf("delivered after unsubscribe: %v", got[100:])
	}
}

func TestHandlerPanicKeepsDelivering(t *testing.T) {
	url := startServer(t)
	a := node(t, url, "a")
	got := make(chan string, 2)
	_, _ = a.Subscribe("s", func(m bus.Msg) {
		if string(m.Data) == "boom" {
			panic("boom")
		}
		got <- string(m.Data)
	})
	_ = a.Publish("s", []byte("boom"))
	_ = a.Publish("s", []byte("ok"))
	select {
	case v := <-got:
		if v != "ok" {
			t.Fatal(v)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("delivery stopped after a handler panic")
	}
}

func TestRequestCollectsWindow(t *testing.T) {
	url := startServer(t)
	a, b, c := node(t, url, "a"), node(t, url, "b"), node(t, url, "c")
	for i, n := range []bus.Bus{b, c} {
		_, _ = n.Subscribe("who.cell.7", func(m bus.Msg) { m.Reply([]byte{byte('0' + i), m.Data[0]}) })
		_ = n.(*Bus).nc.Flush()
	}
	start := time.Now()
	out, err := a.Request(context.Background(), "who.cell.7", []byte("q"), 150*time.Millisecond)
	if err != nil {
		t.Fatal(err)
	}
	if took := time.Since(start); took < 150*time.Millisecond {
		t.Fatalf("returned before the window: %v", took)
	}
	strs := []string{}
	for _, o := range out {
		strs = append(strs, string(o))
	}
	slices.Sort(strs)
	if !slices.Equal(strs, []string{"0q", "1q"}) {
		t.Fatalf("replies %v", strs)
	}

	out, err = a.Request(context.Background(), "who.none", nil, 50*time.Millisecond)
	if err != nil || len(out) != 0 {
		t.Fatalf("no responders: %v %v", out, err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Millisecond)
	defer cancel()
	if _, err := a.Request(ctx, "who.none", nil, time.Minute); err == nil {
		t.Fatal("ctx deadline ignored")
	}
}

func TestRegister(t *testing.T) {
	a := app.New(app.Config{})
	Register(a)
	if _, ok := app.Lookup[bus.Bus](a); ok {
		t.Fatal("registered without NATS_URL")
	}
	// Unreachable server: a stand-in bus lets later Register calls wire, and startup fails.
	a = app.New(app.Config{NATSURL: "nats://127.0.0.1:1", Addr: "127.0.0.1:0", MetricsAddr: "127.0.0.1:0", ShutdownTimeout: time.Second})
	Register(a)
	if _, ok := app.Lookup[bus.Bus](a); !ok {
		t.Fatal("no stand-in bus")
	}
	if err := a.Run(context.Background()); err == nil {
		t.Fatal("startup did not fail")
	}
}
