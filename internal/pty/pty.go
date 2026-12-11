// Package pty runs a command on a pseudo terminal.
package pty

import (
	"errors"
	"io"
)

// ErrUnsupported is returned on platforms without PTY support.
var ErrUnsupported = errors.New("pty: unsupported platform")

// PTY is a running command attached to a pseudo terminal.
type PTY interface {
	io.ReadWriteCloser
	Resize(rows, cols uint16) error
	// Wait blocks until the command exits.
	Wait() error
}
