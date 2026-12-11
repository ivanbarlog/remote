package pty

import (
	"bytes"
	"io"
	"testing"
	"time"
)

func TestFake(t *testing.T) {
	f := NewFake()
	go f.Feed([]byte("hello"))
	buf := make([]byte, 5)
	if _, err := io.ReadFull(f, buf); err != nil || string(buf) != "hello" {
		t.Fatalf("%q %v", buf, err)
	}
	_, _ = f.Write([]byte("x"))
	_ = f.Resize(24, 80)
	if r, c := f.Size(); r != 24 || c != 80 || string(f.Written()) != "x" {
		t.Fatal("state")
	}
	_ = f.Close()
	if _, err := f.Read(buf); err == nil {
		t.Fatal("expected EOF after close")
	}
	f.Wait()
}

func TestStartEcho(t *testing.T) {
	p, err := Start("/bin/sh", "-c", "echo pty-ok")
	if err != nil {
		t.Skipf("pty unavailable: %v", err)
	}
	defer p.Close()
	var out bytes.Buffer
	done := make(chan struct{})
	go func() { _, _ = io.Copy(&out, p); close(done) }()
	_ = p.Wait()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
	}
	if !bytes.Contains(out.Bytes(), []byte("pty-ok")) {
		t.Fatalf("out=%q", out.Bytes())
	}
}
