package pty

import (
	"io"
	"sync"
)

// Fake is an in-memory PTY. Bytes written by the test with Feed are returned by
// Read. Bytes written with Write are collected and returned by Written.
type Fake struct {
	out *io.PipeReader
	in  *io.PipeWriter

	mu      sync.Mutex
	written []byte
	rows    uint16
	cols    uint16
	done    chan struct{}
	once    sync.Once
}

// NewFake returns an open Fake.
func NewFake() *Fake {
	r, w := io.Pipe()
	return &Fake{out: r, in: w, done: make(chan struct{})}
}

// Feed makes b readable, as if the program printed it.
func (f *Fake) Feed(b []byte) { _, _ = f.in.Write(b) }

func (f *Fake) Read(b []byte) (int, error) { return f.out.Read(b) }

func (f *Fake) Write(b []byte) (int, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.written = append(f.written, b...)
	return len(b), nil
}

// Written returns everything written so far.
func (f *Fake) Written() []byte {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]byte{}, f.written...)
}

func (f *Fake) Resize(rows, cols uint16) error {
	f.mu.Lock()
	f.rows, f.cols = rows, cols
	f.mu.Unlock()
	return nil
}

// Size returns the last size set.
func (f *Fake) Size() (rows, cols uint16) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.rows, f.cols
}

func (f *Fake) Wait() error { <-f.done; return nil }

func (f *Fake) Close() error {
	f.once.Do(func() { close(f.done); _ = f.in.Close() })
	return nil
}
