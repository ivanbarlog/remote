package topic

import (
	"errors"
	"strings"
	"testing"
)

func TestBuild(t *testing.T) {
	long := strings.Repeat("a", 128)
	tests := []struct {
		name                  string
		scope, group, channel string
		want                  string
		err                   error
	}{
		{"simple", "remote", "dev1", "s1/out", "remote/dev1/s1/out", nil},
		{"six levels", "remote", "dev1", "a/b/c/d/e/f", "remote/dev1/a/b/c/d/e/f", nil},
		{"seven levels", "remote", "dev1", "a/b/c/d/e/f/g", "", ErrInvalidChannel},
		{"bad scope", "re mote", "dev1", "out", "", ErrInvalidID},
		{"empty group", "remote", "", "out", "", ErrInvalidID},
		{"slash in group", "remote", "a/b", "out", "", ErrInvalidID},
		{"wildcard channel", "remote", "dev1", "+", "", ErrInvalidChannel},
		{"empty channel", "remote", "dev1", "", "", ErrInvalidChannel},
		{"trailing slash", "remote", "dev1", "a/", "", ErrInvalidChannel},
		{"id too long", strings.Repeat("a", 129), "g", "c", "", ErrInvalidID},
		{"topic too long", long, long, "c", "", ErrTooLong},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			got, err := Build(tc.scope, tc.group, tc.channel)
			if !errors.Is(err, tc.err) {
				t.Fatalf("err = %v, want %v", err, tc.err)
			}
			if got != tc.want {
				t.Fatalf("got %q, want %q", got, tc.want)
			}
		})
	}
}

func TestParse(t *testing.T) {
	g, c, err := Parse("remote", "remote/dev1/s1/ctl")
	if err != nil || g != "dev1" || c != "s1/ctl" {
		t.Fatalf("got %q %q %v", g, c, err)
	}
	for _, bad := range []string{"other/dev1/out", "remote/dev1", "remote//out", "remote/dev1/", "remote/d v/out", "remote"} {
		if _, _, err := Parse("remote", bad); !errors.Is(err, ErrMalformed) {
			t.Errorf("Parse(%q) err = %v", bad, err)
		}
	}
	if _, _, err := Parse("bad scope", "x"); !errors.Is(err, ErrInvalidID) {
		t.Errorf("bad scope err = %v", err)
	}
}

func TestSessionChannel(t *testing.T) {
	c, err := SessionChannel("s1", "out")
	if err != nil || c != "s1/out" {
		t.Fatalf("got %q %v", c, err)
	}
	if _, err := SessionChannel("s/1", "out"); err == nil {
		t.Fatal("expected error")
	}
}
