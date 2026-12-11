// Package proto defines the terminal protocol messages and their two codecs.
//
// Binary frame (the wire format, used after encryption):
//
//	[type byte][uvarint seq][body]
//
// Types: 1 hello, 2 data, 3 resize, 4 signal, 5 ack, 6 close. Unknown types
// decode to ErrUnknownType and must be ignored by receivers. The protocol
// version travels in the hello body, not in every frame.
//
// Bodies:
//
//	hello:  [version byte][uvarint lastSeq][capabilities, UTF-8, comma separated]
//	data:   raw bytes
//	resize: [uvarint rows][uvarint cols]
//	signal: signal name, UTF-8 (for example INT)
//	ack:    empty, the acked seq is the frame seq
//	close:  optional reason, UTF-8
//
// JSON codec (debug only): see MarshalJSON and UnmarshalJSON.
package proto

import (
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
)

// Version is the protocol version carried in hello.
const Version = 1

// Type is the frame type byte.
type Type byte

const (
	TypeHello  Type = 1
	TypeData   Type = 2
	TypeResize Type = 3
	TypeSignal Type = 4
	TypeAck    Type = 5
	TypeClose  Type = 6
)

var typeNames = map[Type]string{
	TypeHello: "hello", TypeData: "data", TypeResize: "resize",
	TypeSignal: "signal", TypeAck: "ack", TypeClose: "close",
}

func (t Type) String() string {
	if n, ok := typeNames[t]; ok {
		return n
	}
	return fmt.Sprintf("unknown(%d)", byte(t))
}

var (
	ErrUnknownType = errors.New("unknown frame type")
	ErrShortFrame  = errors.New("short or malformed frame")
	ErrBadJSON     = errors.New("invalid json message")
)

// Message is one protocol message. Only the fields of its Type are used.
type Message struct {
	Type    Type
	Seq     uint64 // data seq, or highest contiguous seq for ack
	Version uint8  // hello
	LastSeq uint64 // hello
	Caps    []string
	Data    []byte // data
	Rows    uint16 // resize
	Cols    uint16 // resize
	Signal  string // signal
	Reason  string // close
}

// Encode returns the binary frame.
func (m Message) Encode() ([]byte, error) {
	if _, ok := typeNames[m.Type]; !ok {
		return nil, ErrUnknownType
	}
	b := []byte{byte(m.Type)}
	b = binary.AppendUvarint(b, m.Seq)
	switch m.Type {
	case TypeHello:
		b = append(b, m.Version)
		b = binary.AppendUvarint(b, m.LastSeq)
		b = append(b, strings.Join(m.Caps, ",")...)
	case TypeData:
		b = append(b, m.Data...)
	case TypeResize:
		b = binary.AppendUvarint(b, uint64(m.Rows))
		b = binary.AppendUvarint(b, uint64(m.Cols))
	case TypeSignal:
		b = append(b, m.Signal...)
	case TypeClose:
		b = append(b, m.Reason...)
	}
	return b, nil
}

// Decode parses a binary frame.
func Decode(b []byte) (Message, error) {
	var m Message
	if len(b) < 2 {
		return m, ErrShortFrame
	}
	m.Type = Type(b[0])
	if _, ok := typeNames[m.Type]; !ok {
		return m, fmt.Errorf("%w: %d", ErrUnknownType, b[0])
	}
	seq, n := binary.Uvarint(b[1:])
	if n <= 0 {
		return m, ErrShortFrame
	}
	m.Seq = seq
	body := b[1+n:]
	switch m.Type {
	case TypeHello:
		if len(body) < 2 {
			return m, ErrShortFrame
		}
		m.Version = body[0]
		last, k := binary.Uvarint(body[1:])
		if k <= 0 {
			return m, ErrShortFrame
		}
		m.LastSeq = last
		if caps := string(body[1+k:]); caps != "" {
			m.Caps = strings.Split(caps, ",")
		}
	case TypeData:
		m.Data = append([]byte{}, body...)
	case TypeResize:
		rows, k := binary.Uvarint(body)
		if k <= 0 || rows > 0xFFFF {
			return m, ErrShortFrame
		}
		cols, k2 := binary.Uvarint(body[k:])
		if k2 <= 0 || cols > 0xFFFF || k+k2 != len(body) {
			return m, ErrShortFrame
		}
		m.Rows, m.Cols = uint16(rows), uint16(cols)
	case TypeSignal:
		m.Signal = string(body)
	case TypeClose:
		m.Reason = string(body)
	case TypeAck:
		if len(body) != 0 {
			return m, ErrShortFrame
		}
	}
	return m, nil
}

type jsonMessage struct {
	V       int      `json:"v"`
	Type    string   `json:"type"`
	Seq     uint64   `json:"seq"`
	Version uint8    `json:"version,omitempty"`
	LastSeq uint64   `json:"lastSeq,omitempty"`
	Caps    []string `json:"caps,omitempty"`
	Data    []byte   `json:"data,omitempty"` // base64
	Rows    uint16   `json:"rows,omitempty"`
	Cols    uint16   `json:"cols,omitempty"`
	Signal  string   `json:"signal,omitempty"`
	Reason  string   `json:"reason,omitempty"`
}

// MarshalJSON is the debug codec. The "v" field is the codec version.
func (m Message) MarshalJSON() ([]byte, error) {
	if _, ok := typeNames[m.Type]; !ok {
		return nil, ErrUnknownType
	}
	return json.Marshal(jsonMessage{V: 1, Type: m.Type.String(), Seq: m.Seq, Version: m.Version,
		LastSeq: m.LastSeq, Caps: m.Caps, Data: m.Data, Rows: m.Rows, Cols: m.Cols,
		Signal: m.Signal, Reason: m.Reason})
}

// UnmarshalJSON decodes the debug codec.
func (m *Message) UnmarshalJSON(b []byte) error {
	var j jsonMessage
	if err := json.Unmarshal(b, &j); err != nil {
		return fmt.Errorf("%w: %v", ErrBadJSON, err)
	}
	if j.V != 1 {
		return fmt.Errorf("%w: unsupported v %d", ErrBadJSON, j.V)
	}
	var t Type
	for k, name := range typeNames {
		if name == j.Type {
			t = k
		}
	}
	if t == 0 {
		return fmt.Errorf("%w: %q", ErrUnknownType, j.Type)
	}
	*m = Message{Type: t, Seq: j.Seq, Version: j.Version, LastSeq: j.LastSeq, Caps: j.Caps,
		Data: j.Data, Rows: j.Rows, Cols: j.Cols, Signal: j.Signal, Reason: j.Reason}
	return nil
}
