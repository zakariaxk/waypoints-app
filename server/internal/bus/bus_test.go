package bus

import (
	"context"
	"slices"
	"sync"
	"testing"
	"time"

	"waypoints/server/internal/app"
)

func TestPublishOrderAndFanout(t *testing.T) {
	b := NewInProc()
	var got1, got2 []string
	un1, _ := b.Subscribe("s", func(m Msg) { got1 = append(got1, m.Subject+":"+string(m.Data)) })
	_, _ = b.Subscribe("s", func(m Msg) { got2 = append(got2, string(m.Data)) })
	_, _ = b.Subscribe("other", func(Msg) { t.Error("delivered to another subject") })
	for _, d := range []string{"1", "2", "3"} {
		if err := b.Publish("s", []byte(d)); err != nil {
			t.Fatal(err)
		}
	}
	if !slices.Equal(got1, []string{"s:1", "s:2", "s:3"}) || !slices.Equal(got2, []string{"1", "2", "3"}) {
		t.Fatalf("got %v %v", got1, got2)
	}
	un1()
	un1() // idempotent
	_ = b.Publish("s", []byte("4"))
	if len(got1) != 3 || len(got2) != 4 {
		t.Fatalf("after unsubscribe: %v %v", got1, got2)
	}
	if err := b.Publish("nobody", nil); err != nil {
		t.Fatal(err)
	}
}

func TestUnsubscribeLastDropsSubject(t *testing.T) {
	b := NewInProc()
	un, _ := b.Subscribe("s", func(Msg) {})
	un()
	if _, ok := b.subs["s"]; ok {
		t.Fatal("empty subject kept")
	}
}

func TestSubscribeDuringPublishSeesSnapshot(t *testing.T) {
	b := NewInProc()
	var late int
	_, _ = b.Subscribe("s", func(Msg) {
		_, _ = b.Subscribe("s", func(Msg) { late++ })
	})
	_ = b.Publish("s", nil)
	if late != 0 {
		t.Fatal("a handler added mid-publish ran in the same publish")
	}
	_ = b.Publish("s", nil)
	if late != 1 {
		t.Fatalf("late = %d", late)
	}
}

func TestHandlerPanicIsContained(t *testing.T) {
	b := NewInProc()
	var after bool
	_, _ = b.Subscribe("s", func(Msg) { panic("boom") })
	_, _ = b.Subscribe("s", func(Msg) { after = true })
	_ = b.Publish("s", nil)
	if !after {
		t.Fatal("a panicking handler stopped the next one")
	}
}

func TestRequest(t *testing.T) {
	b := NewInProc()
	_, _ = b.Subscribe("who", func(m Msg) { m.Reply(append([]byte("a:"), m.Data...)) })
	_, _ = b.Subscribe("who", func(m Msg) {})
	_, _ = b.Subscribe("who", func(m Msg) { m.Reply([]byte("b")) })
	_, _ = b.Subscribe("pub", func(m Msg) {
		if m.Reply != nil {
			t.Error("plain publish carried a reply func")
		}
	})
	_ = b.Publish("pub", nil)
	out, err := b.Request(context.Background(), "who", []byte("q"), time.Second)
	if err != nil || len(out) != 2 || string(out[0]) != "a:q" || string(out[1]) != "b" {
		t.Fatalf("out %q err %v", out, err)
	}
	out, err = b.Request(context.Background(), "none", nil, time.Second)
	if err != nil || len(out) != 0 {
		t.Fatalf("no subscribers: %q %v", out, err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if out, err := b.Request(ctx, "who", nil, time.Second); err == nil || len(out) != 0 {
		t.Fatalf("cancelled: %q %v", out, err)
	}
}

func TestConcurrentUse(t *testing.T) {
	b := NewInProc()
	var mu sync.Mutex
	n := 0
	var wg sync.WaitGroup
	for range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 200 {
				un, _ := b.Subscribe("s", func(Msg) { mu.Lock(); n++; mu.Unlock() })
				_ = b.Publish("s", nil)
				_, _ = b.Request(context.Background(), "s", nil, 0)
				un()
			}
		}()
	}
	wg.Wait()
	if n < 8*200*2 {
		t.Fatalf("each publish reaches at least its own subscriber: %d", n)
	}
	if len(b.subs) != 0 {
		t.Fatalf("subscriptions leaked: %d", len(b.subs))
	}
}

func TestRegister(t *testing.T) {
	a := app.New(app.Config{})
	Register(a)
	if b := From(a); !b.Local() {
		t.Fatal("in-process bus must be local")
	}
	a = app.New(app.Config{NATSURL: "nats://x"})
	Register(a)
	if _, ok := app.Lookup[Bus](a); ok {
		t.Fatal("NATS_URL set: the in-process bus must not register")
	}
}
