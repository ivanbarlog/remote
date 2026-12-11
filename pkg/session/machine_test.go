package session

import (
	"context"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ivanbarlog/remote/pkg/transport"
)

func TestDelay(t *testing.T) {
	one := func() float64 { return 0.999999 }
	zero := func() float64 { return 0 }
	want := []time.Duration{1, 2, 4, 8, 16, 30, 30, 30}
	for n, w := range want {
		got := Delay(n, one)
		if got > w*time.Second || got < w*time.Second-time.Millisecond {
			t.Errorf("n=%d got %v want ~%vs", n, got, w)
		}
		if Delay(n, zero) != time.Second {
			t.Errorf("n=%d floor not applied", n)
		}
	}
	if Delay(1000, one) > MaxDelay {
		t.Error("cap exceeded")
	}
}

type harness struct {
	mu     sync.Mutex
	sleeps []time.Duration
	states []State
	ids    []string
}

func run(t *testing.T, b *transport.Broker, h *harness, cancelAfterSleeps int) (*Machine, *transport.Fake, error) {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	tr := b.NewClient()
	n := 0
	m := New(Config{
		Transport:      tr,
		ClientIDPrefix: "agent",
		Rand:           func() float64 { return 0.999999 },
		RandSuffix:     func() string { n++; return fmt.Sprint("r", n) },
		Sleep: func(ctx context.Context, d time.Duration) error {
			h.mu.Lock()
			h.sleeps = append(h.sleeps, d)
			c := len(h.sleeps)
			h.mu.Unlock()
			if c >= cancelAfterSleeps {
				cancel()
				return ctx.Err()
			}
			return nil
		},
		OnState:     func(s State) { h.mu.Lock(); h.states = append(h.states, s); h.mu.Unlock() },
		OnConnected: func(id string) error { h.mu.Lock(); h.ids = append(h.ids, id); h.mu.Unlock(); return tr.Subscribe("t") },
	})
	return m, tr, m.Run(ctx)
}

func TestBackoffOnConnectFailures(t *testing.T) {
	b := transport.NewBroker()
	b.FailNextConnects(100)
	h := &harness{}
	m, _, err := run(t, b, h, 7)
	if err == nil || m.State() != Closed {
		t.Fatalf("err=%v state=%v", err, m.State())
	}
	if len(h.sleeps) != 7 {
		t.Fatalf("sleeps=%v", h.sleeps)
	}
	for i, w := range []int{1, 2, 4, 8, 16, 30, 30} {
		if h.sleeps[i] < time.Duration(w)*time.Second-time.Millisecond || h.sleeps[i] > time.Duration(w)*time.Second {
			t.Errorf("sleep %d = %v want ~%ds", i, h.sleeps[i], w)
		}
	}
	if m.Attempt() != 7 {
		t.Errorf("attempt=%d", m.Attempt())
	}
}

func TestReconnectUsesFreshClientID(t *testing.T) {
	b := transport.NewBroker()
	h := &harness{}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	tr := b.NewClient()
	n := 0
	connected := make(chan string, 4)
	m := New(Config{
		Transport: tr, ClientIDPrefix: "agent",
		Rand:       func() float64 { return 0.5 },
		RandSuffix: func() string { n++; return fmt.Sprint("r", n) },
		Sleep: func(ctx context.Context, d time.Duration) error {
			h.mu.Lock()
			h.sleeps = append(h.sleeps, d)
			h.mu.Unlock()
			return nil
		},
		OnConnected: func(id string) error {
			connected <- id
			return nil
		},
	})
	done := make(chan error)
	go func() { done <- m.Run(ctx) }()
	first := <-connected
	b.Drop(first)
	second := <-connected
	if first == second || !strings.HasPrefix(second, "agent-2-") {
		t.Fatalf("ids %q %q", first, second)
	}
	cancel()
	<-done
	if m.State() != Closed {
		t.Fatalf("state=%v", m.State())
	}
}

func TestStaleLossIgnored(t *testing.T) {
	b := transport.NewBroker()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	tr := b.NewClient()
	var staleHandler func(error)
	wrapped := &captureLost{Fake: tr, capture: func(h func(error)) {
		if staleHandler == nil {
			staleHandler = h
		}
	}}
	connected := make(chan string, 4)
	m := New(Config{
		Transport: wrapped, ClientIDPrefix: "a",
		Rand: func() float64 { return 0.5 }, RandSuffix: func() string { return "x" },
		Sleep:       func(ctx context.Context, d time.Duration) error { return nil },
		OnConnected: func(id string) error { connected <- id; return nil },
	})
	done := make(chan error)
	go func() { done <- m.Run(ctx) }()
	first := <-connected
	b.Drop(first)
	<-connected // attempt 2 connected
	staleHandler(fmt.Errorf("late event from attempt 1"))
	time.Sleep(20 * time.Millisecond)
	if m.State() != Connected || m.Attempt() != 2 {
		t.Fatalf("stale callback tore down newer connection: state=%v attempt=%d", m.State(), m.Attempt())
	}
	cancel()
	<-done
}

type captureLost struct {
	*transport.Fake
	capture func(func(error))
}

func (c *captureLost) OnConnectionLost(h func(error)) {
	c.capture(h)
	c.Fake.OnConnectionLost(h)
}

func TestHandshakeResetsBackoff(t *testing.T) {
	m := New(Config{})
	m.failures = 5
	m.MarkHandshakeOK()
	if m.failures != 0 {
		t.Fatal("not reset")
	}
}
