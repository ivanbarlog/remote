package chunk

import (
	"bytes"
	"encoding/base64"
	"errors"
	"fmt"
	"math/rand"
	"testing"
	"time"
)

func body(n int) []byte {
	b := make([]byte, n)
	rand.New(rand.NewSource(1)).Read(b)
	return b
}

func TestRoundTrip(t *testing.T) {
	for _, n := range []int{0, 1, 1000, 100 * 1024, 350 * 1024} {
		in := body(n)
		parts, err := Split(in, 0, "")
		if err != nil {
			t.Fatal(err)
		}
		for _, p := range parts {
			if len(p) > DefaultMaxChunkBytes {
				t.Fatalf("chunk %d bytes exceeds limit", len(p))
			}
		}
		r := NewReassembler(nil)
		var out []byte
		for _, p := range parts {
			if out, err = r.Add(p); err != nil {
				t.Fatal(err)
			}
		}
		if !bytes.Equal(out, in) {
			t.Fatalf("n=%d roundtrip mismatch", n)
		}
	}
}

func TestOutOfOrderAndDuplicates(t *testing.T) {
	in := body(2000)
	parts, err := Split(in, 400, "abcdefgh")
	if err != nil || len(parts) < 3 {
		t.Fatalf("parts=%d err=%v", len(parts), err)
	}
	r := NewReassembler(nil)
	var out []byte
	for i := len(parts) - 1; i >= 0; i-- {
		if got, err := r.Add(parts[i]); err != nil {
			t.Fatal(err)
		} else if got != nil {
			out = got
		}
		if i == 1 {
			if _, err := r.Add(parts[i]); err != nil { // duplicate mid-flight
				t.Fatal(err)
			}
		}
	}
	if !bytes.Equal(out, in) {
		t.Fatal("mismatch")
	}
	// replay after completion is ignored
	for _, p := range parts {
		if got, err := r.Add(p); got != nil || err != nil {
			t.Fatalf("replay got=%v err=%v", got, err)
		}
	}
	if r.Pending() != 0 {
		t.Fatal("pending assemblies")
	}
}

func TestSplitLimits(t *testing.T) {
	if _, err := Split([]byte("x"), 10, ""); !errors.Is(err, ErrTooSmall) {
		t.Fatalf("err=%v", err)
	}
	if _, err := Split(body(MaxChunkCount*100), 200, ""); !errors.Is(err, ErrTooManyChunks) {
		t.Fatalf("err=%v", err)
	}
	if _, err := Split([]byte("x"), 0, "bad id"); !errors.Is(err, ErrMalformed) {
		t.Fatalf("err=%v", err)
	}
}

func TestMalformed(t *testing.T) {
	for _, p := range []string{
		`{"$rt":2,"id":"abcdefgh","seq":0,"total":1,"len":0,"data":""}`,
		`{"$rt":1,"id":"short","seq":0,"total":1,"len":0,"data":""}`,
		`{"$rt":1,"id":"abcdefgh","seq":1,"total":1,"len":0,"data":""}`,
		`{"$rt":1,"id":"abcdefgh","seq":0,"total":4097,"len":0,"data":""}`,
		`{"$rt":1,"id":"abcdefgh","seq":0,"total":1,"len":33554433,"data":""}`,
		`{"$rt":1,"id":"abcdefgh","seq":0,"total":1,"len":1,"data":"!!"}`,
		`{"$rt":1,"id":"abcdefgh","seq":0,"total":1,"len":0,"data":"AAAA"}`,
		`{"$rt":1,`,
	} {
		if _, err := NewReassembler(nil).Add([]byte(p)); !errors.Is(err, ErrMalformed) {
			t.Errorf("%s: err=%v", p, err)
		}
	}
	if IsChunk([]byte{1, 2, 3}) {
		t.Fatal("binary frame detected as chunk")
	}
}

func TestInconsistent(t *testing.T) {
	r := NewReassembler(nil)
	a := `{"$rt":1,"id":"abcdefgh","seq":0,"total":2,"len":4,"data":"AAA="}`
	b := `{"$rt":1,"id":"abcdefgh","seq":1,"total":3,"len":4,"data":"AAA="}`
	if _, err := r.Add([]byte(a)); err != nil {
		t.Fatal(err)
	}
	if _, err := r.Add([]byte(b)); !errors.Is(err, ErrInconsistent) {
		t.Fatalf("err=%v", err)
	}
}

func TestTooManyAssemblies(t *testing.T) {
	r := NewReassembler(nil)
	for i := 0; i < MaxAssemblies; i++ {
		p := fmt.Sprintf(`{"$rt":1,"id":"id%06d","seq":0,"total":2,"len":2,"data":"AA=="}`, i)
		if _, err := r.Add([]byte(p)); err != nil {
			t.Fatal(err)
		}
	}
	p := `{"$rt":1,"id":"overflow1","seq":0,"total":2,"len":2,"data":"AA=="}`
	if _, err := r.Add([]byte(p)); !errors.Is(err, ErrTooManyActive) {
		t.Fatalf("err=%v", err)
	}
}

func TestMemoryBudget(t *testing.T) {
	r := NewReassembler(nil)
	// each assembly announces 16 MiB and delivers 9 MiB in its first chunk
	big := body(9 * 1024 * 1024)
	var err error
	for i := 0; i < 4 && err == nil; i++ {
		env := fmt.Sprintf(`{"$rt":1,"id":"budget%02d","seq":0,"total":2,"len":%d,"data":"%s"}`, i, 16<<20, b64(big))
		_, err = r.Add([]byte(env))
	}
	if !errors.Is(err, ErrBudgetExceeded) {
		t.Fatalf("err=%v", err)
	}
}

func TestTimeout(t *testing.T) {
	now := time.Unix(0, 0)
	r := NewReassembler(func() time.Time { return now })
	p := `{"$rt":1,"id":"abcdefgh","seq":0,"total":2,"len":2,"data":"AA=="}`
	if _, err := r.Add([]byte(p)); err != nil || r.Pending() != 1 {
		t.Fatal("setup")
	}
	now = now.Add(AssemblyTimeout)
	q := `{"$rt":1,"id":"zzzzzzzz","seq":0,"total":2,"len":2,"data":"AA=="}`
	if _, err := r.Add([]byte(q)); err != nil {
		t.Fatal(err)
	}
	if r.Pending() != 1 {
		t.Fatalf("pending=%d, old assembly should have expired", r.Pending())
	}
}

func b64(b []byte) string { return base64.StdEncoding.EncodeToString(b) }
