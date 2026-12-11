package transport

import (
	"context"
	"errors"
	"strings"
	"sync"
)

var (
	ErrNotConnected = errors.New("transport not connected")
	ErrConnectFail  = errors.New("connect failed")
)

// Broker is an in-memory broker. Delivery is synchronous and supports the MQTT
// wildcards + and #. Like AWS IoT Core, a second connection with the same
// client id drops the first.
type Broker struct {
	mu      sync.Mutex
	clients map[string]*Fake
	// FailConnects makes the next n Connect calls fail.
	failConnects int
}

// NewBroker returns an empty broker.
func NewBroker() *Broker { return &Broker{clients: map[string]*Fake{}} }

// FailNextConnects makes the next n Connect calls return ErrConnectFail.
func (b *Broker) FailNextConnects(n int) {
	b.mu.Lock()
	b.failConnects = n
	b.mu.Unlock()
}

// NewClient returns an unconnected Transport on this broker.
func (b *Broker) NewClient() *Fake { return &Fake{broker: b, subs: map[string]bool{}} }

// Drop simulates a network failure of the connection with the given client id.
func (b *Broker) Drop(clientID string) {
	b.mu.Lock()
	c := b.clients[clientID]
	b.mu.Unlock()
	if c != nil {
		c.lose(errors.New("connection dropped"))
	}
}

// Fake is a Transport backed by a Broker.
type Fake struct {
	broker *Broker

	mu        sync.Mutex
	clientID  string
	connected bool
	subs      map[string]bool
	onMsg     func(string, []byte)
	onLost    func(error)
}

var _ Transport = (*Fake)(nil)

func (f *Fake) OnMessage(h func(string, []byte)) { f.mu.Lock(); f.onMsg = h; f.mu.Unlock() }
func (f *Fake) OnConnectionLost(h func(error))   { f.mu.Lock(); f.onLost = h; f.mu.Unlock() }

// ClientID returns the id used by the last Connect.
func (f *Fake) ClientID() string { f.mu.Lock(); defer f.mu.Unlock(); return f.clientID }

func (f *Fake) Connect(ctx context.Context, clientID string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	b := f.broker
	b.mu.Lock()
	if b.failConnects > 0 {
		b.failConnects--
		b.mu.Unlock()
		return ErrConnectFail
	}
	old := b.clients[clientID]
	b.clients[clientID] = f
	b.mu.Unlock()
	if old != nil && old != f {
		old.lose(errors.New("session taken over by same client id"))
	}
	f.mu.Lock()
	f.clientID, f.connected, f.subs = clientID, true, map[string]bool{}
	f.mu.Unlock()
	return nil
}

func (f *Fake) Subscribe(topic string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if !f.connected {
		return ErrNotConnected
	}
	f.subs[topic] = true
	return nil
}

func (f *Fake) Unsubscribe(topic string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if !f.connected {
		return ErrNotConnected
	}
	delete(f.subs, topic)
	return nil
}

func (f *Fake) Publish(topic string, payload []byte) error {
	f.mu.Lock()
	ok := f.connected
	f.mu.Unlock()
	if !ok {
		return ErrNotConnected
	}
	b := f.broker
	b.mu.Lock()
	targets := make([]*Fake, 0, len(b.clients))
	for _, c := range b.clients {
		targets = append(targets, c)
	}
	b.mu.Unlock()
	for _, c := range targets {
		c.deliver(topic, payload)
	}
	return nil
}

func (f *Fake) deliver(topic string, payload []byte) {
	f.mu.Lock()
	match := false
	for filter := range f.subs {
		if matches(filter, topic) {
			match = true
			break
		}
	}
	h := f.onMsg
	f.mu.Unlock()
	if match && h != nil {
		h(topic, append([]byte{}, payload...))
	}
}

func (f *Fake) Disconnect() error {
	f.mu.Lock()
	id, was := f.clientID, f.connected
	f.connected = false
	f.mu.Unlock()
	if was {
		f.broker.mu.Lock()
		if f.broker.clients[id] == f {
			delete(f.broker.clients, id)
		}
		f.broker.mu.Unlock()
	}
	return nil
}

func (f *Fake) lose(err error) {
	f.mu.Lock()
	was := f.connected
	f.connected = false
	id := f.clientID
	h := f.onLost
	f.mu.Unlock()
	f.broker.mu.Lock()
	if f.broker.clients[id] == f {
		delete(f.broker.clients, id)
	}
	f.broker.mu.Unlock()
	if was && h != nil {
		h(err)
	}
}

func matches(filter, topic string) bool {
	fp, tp := strings.Split(filter, "/"), strings.Split(topic, "/")
	for i, p := range fp {
		if p == "#" {
			return true
		}
		if i >= len(tp) || (p != "+" && p != tp[i]) {
			return false
		}
	}
	return len(fp) == len(tp)
}
