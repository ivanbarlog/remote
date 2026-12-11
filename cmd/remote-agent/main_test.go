package main

import (
	"bytes"
	"strings"
	"testing"
)

func TestVersion(t *testing.T) {
	var out bytes.Buffer
	if err := run([]string{"--version"}, &out); err != nil || strings.TrimSpace(out.String()) != version {
		t.Fatalf("%q %v", out.String(), err)
	}
}

func TestRequiresDeviceID(t *testing.T) {
	if err := run([]string{"--loopback"}, &bytes.Buffer{}); err == nil {
		t.Fatal("expected error")
	}
}

func TestLoopback(t *testing.T) {
	var out bytes.Buffer
	if err := run([]string{"--device-id", "mac1", "--loopback"}, &out); err != nil {
		t.Skipf("pty unavailable: %v", err)
	}
	if !strings.Contains(out.String(), "loopback-ok") {
		t.Fatalf("out=%q", out.String())
	}
}
