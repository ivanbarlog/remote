// Package chunk splits large payloads into envelopes that fit an MQTT publish
// and reassembles them with bounded memory. Ported from BeeSolve realtime-core.
//
// Envelope: {"$rt":1,"id":...,"seq":n,"total":n,"len":n,"data":"<base64>"}.
// "len" is the byte length of the complete body. "data" is the standard base64
// encoding of one slice of the body. The envelope is JSON text and begins with
// {"$rt": so receivers can tell it apart from a binary frame, whose first byte
// is a small type number.
package chunk

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"time"
)

const (
	DefaultMaxChunkBytes = 100 * 1024
	MaxBodyBytes         = 32 * 1024 * 1024
	MaxChunkCount        = 4096
	MaxAssemblies        = 64
	AssemblyTimeout      = 30 * time.Second
	settledCacheSize     = 256
	prefix               = `{"$rt":`
)

var (
	idPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{8,32}$`)

	ErrTooSmall       = errors.New("maxChunkBytes too small")
	ErrTooManyChunks  = errors.New("payload needs too many chunks")
	ErrMalformed      = errors.New("malformed chunk")
	ErrTooManyActive  = errors.New("too many concurrent assemblies")
	ErrBudgetExceeded = errors.New("reassembly memory budget exceeded")
	ErrInconsistent   = errors.New("chunk disagrees with earlier chunks of the same id")
)

// Envelope is one chunk on the wire.
type Envelope struct {
	RT    int    `json:"$rt"`
	ID    string `json:"id"`
	Seq   int    `json:"seq"`
	Total int    `json:"total"`
	Len   int    `json:"len"`
	Data  string `json:"data"`
}

// IsChunk reports whether payload looks like a chunk envelope.
func IsChunk(payload []byte) bool {
	return len(payload) >= len(prefix) && string(payload[:len(prefix)]) == prefix
}

// NewID returns a random chunk id.
func NewID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

// Split returns serialized envelopes, each at most maxChunkBytes bytes
// (DefaultMaxChunkBytes when zero). An empty id gets a random one.
func Split(body []byte, maxChunkBytes int, id string) ([][]byte, error) {
	if maxChunkBytes == 0 {
		maxChunkBytes = DefaultMaxChunkBytes
	}
	if id == "" {
		id = NewID()
	}
	if !idPattern.MatchString(id) {
		return nil, fmt.Errorf("chunk id %q: %w", id, ErrMalformed)
	}
	if len(body) > MaxBodyBytes {
		return nil, ErrTooManyChunks
	}
	overhead, _ := json.Marshal(Envelope{RT: 1, ID: id, Seq: 9999999999, Total: 9999999999, Len: len(body)})
	budget := maxChunkBytes - len(overhead)
	raw := budget / 4 * 3
	if raw < 1 {
		return nil, fmt.Errorf("%w: use at least %d", ErrTooSmall, len(overhead)+4)
	}
	total := (len(body) + raw - 1) / raw
	if total == 0 {
		total = 1
	}
	if total > MaxChunkCount {
		return nil, fmt.Errorf("%w: %d > %d", ErrTooManyChunks, total, MaxChunkCount)
	}
	out := make([][]byte, 0, total)
	for i := 0; i < total; i++ {
		lo, hi := i*raw, min((i+1)*raw, len(body))
		b, err := json.Marshal(Envelope{RT: 1, ID: id, Seq: i, Total: total, Len: len(body), Data: base64.StdEncoding.EncodeToString(body[lo:hi])})
		if err != nil {
			return nil, err
		}
		out = append(out, b)
	}
	return out, nil
}

// Parse decodes and validates one envelope.
func Parse(payload []byte) (Envelope, []byte, error) {
	var e Envelope
	if !IsChunk(payload) {
		return e, nil, fmt.Errorf("%w: missing prefix", ErrMalformed)
	}
	if err := json.Unmarshal(payload, &e); err != nil {
		return e, nil, fmt.Errorf("%w: %v", ErrMalformed, err)
	}
	switch {
	case e.RT != 1:
		return e, nil, fmt.Errorf("%w: unsupported version", ErrMalformed)
	case !idPattern.MatchString(e.ID):
		return e, nil, fmt.Errorf("%w: bad id", ErrMalformed)
	case e.Total < 1 || e.Total > MaxChunkCount:
		return e, nil, fmt.Errorf("%w: bad total", ErrMalformed)
	case e.Seq < 0 || e.Seq >= e.Total:
		return e, nil, fmt.Errorf("%w: bad seq", ErrMalformed)
	case e.Len < 0 || e.Len > MaxBodyBytes:
		return e, nil, fmt.Errorf("%w: bad len", ErrMalformed)
	}
	data, err := base64.StdEncoding.DecodeString(e.Data)
	if err != nil {
		return e, nil, fmt.Errorf("%w: bad data", ErrMalformed)
	}
	if len(data) > e.Len {
		return e, nil, fmt.Errorf("%w: data longer than len", ErrMalformed)
	}
	return e, data, nil
}

type assembly struct {
	total, length int
	parts         [][]byte
	got           int
	bytes         int
	started       time.Time
}

// Reassembler collects chunks. It is not safe for concurrent use.
type Reassembler struct {
	Now func() time.Time

	active  map[string]*assembly
	settled map[string]struct{}
	order   []string
	bytes   int
}

// NewReassembler returns a Reassembler using time.Now when now is nil.
func NewReassembler(now func() time.Time) *Reassembler {
	if now == nil {
		now = time.Now
	}
	return &Reassembler{Now: now, active: map[string]*assembly{}, settled: map[string]struct{}{}}
}

// Add feeds one payload. It returns the complete body once the last chunk
// arrives, otherwise nil. Chunks of an already completed id are ignored.
func (r *Reassembler) Add(payload []byte) ([]byte, error) {
	r.expire()
	e, data, err := Parse(payload)
	if err != nil {
		return nil, err
	}
	if _, done := r.settled[e.ID]; done {
		return nil, nil
	}
	a, ok := r.active[e.ID]
	if !ok {
		if len(r.active) >= MaxAssemblies {
			return nil, ErrTooManyActive
		}
		a = &assembly{total: e.Total, length: e.Len, parts: make([][]byte, e.Total), started: r.Now()}
		r.active[e.ID] = a
	} else if a.total != e.Total || a.length != e.Len {
		r.drop(e.ID)
		return nil, ErrInconsistent
	}
	if a.parts[e.Seq] != nil {
		return nil, nil
	}
	if r.bytes+len(data) > MaxBodyBytes || a.bytes+len(data) > a.length {
		r.drop(e.ID)
		return nil, ErrBudgetExceeded
	}
	if data == nil {
		data = []byte{}
	}
	a.parts[e.Seq] = data
	a.got++
	a.bytes += len(data)
	r.bytes += len(data)
	if a.got < a.total {
		return nil, nil
	}
	body := make([]byte, 0, a.length)
	for _, p := range a.parts {
		body = append(body, p...)
	}
	r.drop(e.ID)
	r.settle(e.ID)
	if len(body) != a.length {
		return nil, fmt.Errorf("%w: length mismatch", ErrInconsistent)
	}
	return body, nil
}

// Pending returns the number of incomplete assemblies.
func (r *Reassembler) Pending() int { return len(r.active) }

func (r *Reassembler) expire() {
	now := r.Now()
	for id, a := range r.active {
		if now.Sub(a.started) >= AssemblyTimeout {
			r.drop(id)
		}
	}
}

func (r *Reassembler) drop(id string) {
	if a, ok := r.active[id]; ok {
		r.bytes -= a.bytes
		delete(r.active, id)
	}
}

func (r *Reassembler) settle(id string) {
	r.settled[id] = struct{}{}
	r.order = append(r.order, id)
	if len(r.order) > settledCacheSize {
		delete(r.settled, r.order[0])
		r.order = r.order[1:]
	}
}
