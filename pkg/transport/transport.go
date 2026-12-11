// Package transport defines the pub/sub transport used by sessions. The MQTT
// implementation arrives in milestone M3; Broker is an in-memory fake for tests.
package transport

import "context"

// Transport is a connection to a topic-based message broker.
type Transport interface {
	Connect(ctx context.Context, clientID string) error
	Subscribe(topic string) error
	Unsubscribe(topic string) error
	Publish(topic string, payload []byte) error
	Disconnect() error
	// OnMessage sets the handler for inbound messages. Set it before Connect.
	OnMessage(func(topic string, payload []byte))
	// OnConnectionLost sets the handler called when an established connection drops
	// without Disconnect being called. Set it before Connect.
	OnConnectionLost(func(err error))
}
