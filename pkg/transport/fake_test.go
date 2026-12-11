package transport

import (
	"context"
	"errors"
	"testing"
)

func connect(t *testing.T, b *Broker, id string) (*Fake, *[]string) {
	t.Helper()
	c := b.NewClient()
	var got []string
	c.OnMessage(func(topic string, p []byte) { got = append(got, topic+"="+string(p)) })
	if err := c.Connect(context.Background(), id); err != nil {
		t.Fatal(err)
	}
	return c, &got
}

func TestPubSub(t *testing.T) {
	b := NewBroker()
	a, _ := connect(t, b, "a")
	c, got := connect(t, b, "c")
	_ = c.Subscribe("remote/+/s1/out")
	_ = c.Subscribe("x/#")
	_ = a.Publish("remote/dev/s1/out", []byte("1"))
	_ = a.Publish("remote/dev/s1/in", []byte("2"))
	_ = a.Publish("x/y/z", []byte("3"))
	if len(*got) != 2 || (*got)[0] != "remote/dev/s1/out=1" || (*got)[1] != "x/y/z=3" {
		t.Fatalf("got %v", *got)
	}
	_ = c.Unsubscribe("x/#")
	_ = a.Publish("x/y", []byte("4"))
	if len(*got) != 2 {
		t.Fatalf("got %v", *got)
	}
}

func TestNotConnected(t *testing.T) {
	c := NewBroker().NewClient()
	if err := c.Publish("t", nil); !errors.Is(err, ErrNotConnected) {
		t.Fatal(err)
	}
	if err := c.Subscribe("t"); !errors.Is(err, ErrNotConnected) {
		t.Fatal(err)
	}
}

func TestSameClientIDTakesOver(t *testing.T) {
	b := NewBroker()
	first := b.NewClient()
	lost := 0
	first.OnConnectionLost(func(error) { lost++ })
	_ = first.Connect(context.Background(), "same")
	second := b.NewClient()
	_ = second.Connect(context.Background(), "same")
	if lost != 1 {
		t.Fatalf("lost=%d", lost)
	}
	if err := first.Publish("t", nil); !errors.Is(err, ErrNotConnected) {
		t.Fatal(err)
	}
}

func TestDropAndFailConnects(t *testing.T) {
	b := NewBroker()
	c := b.NewClient()
	lost := 0
	c.OnConnectionLost(func(error) { lost++ })
	b.FailNextConnects(1)
	if err := c.Connect(context.Background(), "x"); !errors.Is(err, ErrConnectFail) {
		t.Fatal(err)
	}
	_ = c.Connect(context.Background(), "x")
	b.Drop("x")
	b.Drop("x")
	if lost != 1 {
		t.Fatalf("lost=%d", lost)
	}
	_ = c.Disconnect()
}
