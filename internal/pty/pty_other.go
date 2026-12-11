//go:build !unix

package pty

// Start is unsupported on this platform.
func Start(name string, args ...string) (PTY, error) { return nil, ErrUnsupported }
