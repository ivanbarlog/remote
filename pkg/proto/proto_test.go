package proto

import (
	"encoding/json"
	"errors"
	"reflect"
	"testing"
)

var samples = []Message{
	{Type: TypeHello, Version: Version, LastSeq: 300, Caps: []string{"resize", "tmux"}},
	{Type: TypeHello, Version: Version},
	{Type: TypeData, Seq: 1, Data: []byte("ls -la\r")},
	{Type: TypeData, Seq: 1 << 40, Data: []byte{0, 255, 10}},
	{Type: TypeResize, Rows: 40, Cols: 120},
	{Type: TypeSignal, Signal: "INT"},
	{Type: TypeAck, Seq: 12345},
	{Type: TypeClose, Reason: "bye"},
	{Type: TypeClose},
}

func TestBinaryRoundTrip(t *testing.T) {
	for _, m := range samples {
		b, err := m.Encode()
		if err != nil {
			t.Fatal(err)
		}
		got, err := Decode(b)
		if err != nil {
			t.Fatalf("%v: %v", m.Type, err)
		}
		if m.Type == TypeData && m.Data == nil {
			m.Data = []byte{}
		}
		if !reflect.DeepEqual(got, m) {
			t.Fatalf("got %+v want %+v", got, m)
		}
	}
}

func TestJSONRoundTrip(t *testing.T) {
	for _, m := range samples {
		b, err := json.Marshal(m)
		if err != nil {
			t.Fatal(err)
		}
		var got Message
		if err := json.Unmarshal(b, &got); err != nil {
			t.Fatalf("%s: %v", b, err)
		}
		if !reflect.DeepEqual(got, m) {
			t.Fatalf("%s: got %+v want %+v", b, got, m)
		}
	}
}

func TestDecodeErrors(t *testing.T) {
	cases := map[string][]byte{
		"empty":         {},
		"type only":     {2},
		"bad varint":    {2, 0x80},
		"hello short":   {1, 0, 1},
		"resize short":  {3, 0, 5},
		"resize extra":  {3, 0, 5, 5, 5},
		"resize big":    {3, 0, 0xff, 0xff, 0x7f, 1},
		"ack with body": {5, 1, 9},
	}
	for name, b := range cases {
		if _, err := Decode(b); !errors.Is(err, ErrShortFrame) {
			t.Errorf("%s: err=%v", name, err)
		}
	}
	if _, err := Decode([]byte{99, 0}); !errors.Is(err, ErrUnknownType) {
		t.Errorf("unknown type err=%v", err)
	}
	if _, err := (Message{Type: 77}).Encode(); !errors.Is(err, ErrUnknownType) {
		t.Errorf("encode unknown err=%v", err)
	}
	var m Message
	if err := json.Unmarshal([]byte(`{"v":2,"type":"data"}`), &m); !errors.Is(err, ErrBadJSON) {
		t.Errorf("v2 err=%v", err)
	}
	if err := json.Unmarshal([]byte(`{"v":1,"type":"nope"}`), &m); !errors.Is(err, ErrUnknownType) {
		t.Errorf("type err=%v", err)
	}
}
