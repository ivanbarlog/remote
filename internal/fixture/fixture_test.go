// Package fixture_test validates testdata/protocol.json, the shared vector file
// that the Swift package tests also decode.
package fixture_test

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"os"
	"testing"

	"github.com/ivanbarlog/remote/pkg/chunk"
	"github.com/ivanbarlog/remote/pkg/proto"
	"github.com/ivanbarlog/remote/pkg/topic"
)

type vector struct {
	Frames []struct {
		Name string          `json:"name"`
		Hex  string          `json:"hex"`
		JSON json.RawMessage `json:"json"`
	} `json:"frames"`
	Chunks []struct {
		Name      string   `json:"name"`
		Envelopes []string `json:"envelopes"`
		BodyHex   string   `json:"bodyHex"`
	} `json:"chunks"`
	Topics struct {
		Valid   []struct{ Scope, Group, Channel, Topic string } `json:"valid"`
		Invalid []struct{ Scope, Group, Channel string }        `json:"invalid"`
	} `json:"topics"`
}

func load(t *testing.T) vector {
	t.Helper()
	b, err := os.ReadFile("../../testdata/protocol.json")
	if err != nil {
		t.Fatal(err)
	}
	var v vector
	if err := json.Unmarshal(b, &v); err != nil {
		t.Fatal(err)
	}
	return v
}

func TestFrames(t *testing.T) {
	for _, f := range load(t).Frames {
		raw, _ := hex.DecodeString(f.Hex)
		fromBin, err := proto.Decode(raw)
		if err != nil {
			t.Fatalf("%s: %v", f.Name, err)
		}
		var fromJSON proto.Message
		if err := json.Unmarshal(f.JSON, &fromJSON); err != nil {
			t.Fatalf("%s: %v", f.Name, err)
		}
		if a, _ := json.Marshal(fromBin); !bytes.Equal(a, mustCompact(t, f.JSON)) {
			t.Errorf("%s: binary decodes to %s, fixture json is %s", f.Name, a, f.JSON)
		}
		again, _ := fromJSON.Encode()
		if !bytes.Equal(again, raw) {
			t.Errorf("%s: json re-encodes to %x, want %x", f.Name, again, raw)
		}
	}
}

func mustCompact(t *testing.T, b []byte) []byte {
	var out bytes.Buffer
	if err := json.Compact(&out, b); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func TestChunks(t *testing.T) {
	for _, c := range load(t).Chunks {
		want, _ := hex.DecodeString(c.BodyHex)
		r := chunk.NewReassembler(nil)
		var got []byte
		for _, e := range c.Envelopes {
			b, err := r.Add([]byte(e))
			if err != nil {
				t.Fatalf("%s: %v", c.Name, err)
			}
			if b != nil {
				got = b
			}
		}
		if !bytes.Equal(got, want) {
			t.Errorf("%s: got %q want %q", c.Name, got, want)
		}
	}
}

func TestTopics(t *testing.T) {
	v := load(t)
	for _, c := range v.Topics.Valid {
		got, err := topic.Build(c.Scope, c.Group, c.Channel)
		if err != nil || got != c.Topic {
			t.Errorf("%+v: got %q %v", c, got, err)
		}
	}
	for _, c := range v.Topics.Invalid {
		if got, err := topic.Build(c.Scope, c.Group, c.Channel); err == nil {
			t.Errorf("%+v: expected error, got %q", c, got)
		}
	}
}
