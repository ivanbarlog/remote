// Package session holds the reconnect state machine. Sequence numbers, ack and
// the replay buffer are added in milestone M1/M2 on top of it.
package session

import (
	"context"
	"fmt"
	"sync"
	"time"

	"github.com/ivanbarlog/remote/pkg/transport"
)

// State is the connection state.
type State string

const (
	Disconnected State = "disconnected"
	Connecting   State = "connecting"
	Connected    State = "connected"
	Backoff      State = "backoff"
	Closed       State = "closed"
)

const (
	BaseDelay = time.Second
	MaxDelay  = 30 * time.Second
)

// Delay returns the full-jitter backoff for the given 0-based retry count:
// rand(0, min(30s, 1s*2^n)), floored at 1s. r must return a value in [0,1).
func Delay(n int, r func() float64) time.Duration {
	ceiling := MaxDelay
	if n < 6 { // 1s<<5 = 32s already exceeds the cap
		ceiling = min(MaxDelay, BaseDelay<<n)
	}
	return max(BaseDelay, time.Duration(r()*float64(ceiling)))
}

// Config configures a Machine.
type Config struct {
	Transport transport.Transport
	// ClientIDPrefix is combined with a counter and random suffix per attempt.
	ClientIDPrefix string
	// Rand returns a float in [0,1). Required.
	Rand func() float64
	// Sleep waits for d or until ctx is done. Required. Injectable clock.
	Sleep func(ctx context.Context, d time.Duration) error
	// RandSuffix returns a random string for client ids. Required.
	RandSuffix func() string
	// OnState is called on every state change. Optional.
	OnState func(State)
	// OnConnected is called after each successful connect, before waiting for
	// loss. Subscribe here. A returned error counts as a failed attempt.
	OnConnected func(clientID string) error
}

// Machine reconnects a Transport with full-jitter backoff and a fresh client id
// per attempt. Callbacks from older attempts are ignored.
type Machine struct {
	cfg Config

	mu       sync.Mutex
	state    State
	attempt  int
	failures int
}

// New returns a Machine in the Disconnected state.
func New(cfg Config) *Machine {
	return &Machine{cfg: cfg, state: Disconnected}
}

// State returns the current state.
func (m *Machine) State() State { m.mu.Lock(); defer m.mu.Unlock(); return m.state }

// Attempt returns the id of the latest connection attempt.
func (m *Machine) Attempt() int { m.mu.Lock(); defer m.mu.Unlock(); return m.attempt }

// MarkHandshakeOK resets the backoff counter. Call it after a successful hello exchange.
func (m *Machine) MarkHandshakeOK() { m.mu.Lock(); m.failures = 0; m.mu.Unlock() }

func (m *Machine) set(s State) {
	m.mu.Lock()
	m.state = s
	m.mu.Unlock()
	if m.cfg.OnState != nil {
		m.cfg.OnState(s)
	}
}

// Run connects and reconnects until ctx is done, then disconnects and returns ctx.Err().
func (m *Machine) Run(ctx context.Context) error {
	for ctx.Err() == nil {
		m.set(Connecting)
		lost, err := m.connect(ctx)
		if err == nil {
			m.set(Connected)
			select {
			case <-lost:
			case <-ctx.Done():
			}
			if ctx.Err() != nil {
				break
			}
			m.set(Disconnected)
		}
		if ctx.Err() != nil {
			break
		}
		m.mu.Lock()
		n := m.failures
		m.failures++
		m.mu.Unlock()
		m.set(Backoff)
		if err := m.cfg.Sleep(ctx, Delay(n, m.cfg.Rand)); err != nil {
			break
		}
	}
	_ = m.cfg.Transport.Disconnect()
	m.set(Closed)
	return ctx.Err()
}

func (m *Machine) connect(ctx context.Context) (<-chan error, error) {
	m.mu.Lock()
	m.attempt++
	attempt := m.attempt
	lost := make(chan error, 1)
	m.mu.Unlock()

	id := fmt.Sprintf("%s-%d-%s", m.cfg.ClientIDPrefix, attempt, m.cfg.RandSuffix())
	m.cfg.Transport.OnConnectionLost(func(err error) {
		m.mu.Lock()
		current := m.attempt == attempt
		m.mu.Unlock()
		if !current {
			return // stale callback from an older attempt
		}
		select {
		case lost <- err:
		default:
		}
	})
	if err := m.cfg.Transport.Connect(ctx, id); err != nil {
		return nil, err
	}
	if m.cfg.OnConnected != nil {
		if err := m.cfg.OnConnected(id); err != nil {
			_ = m.cfg.Transport.Disconnect()
			return nil, err
		}
	}
	return lost, nil
}
