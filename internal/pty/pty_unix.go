//go:build unix

package pty

import (
	"os"
	"os/exec"

	creack "github.com/creack/pty"
)

type unixPTY struct {
	f   *os.File
	cmd *exec.Cmd
}

// Start runs name with args on a new PTY.
func Start(name string, args ...string) (PTY, error) {
	cmd := exec.Command(name, args...)
	f, err := creack.Start(cmd)
	if err != nil {
		return nil, err
	}
	return &unixPTY{f: f, cmd: cmd}, nil
}

func (p *unixPTY) Read(b []byte) (int, error)  { return p.f.Read(b) }
func (p *unixPTY) Write(b []byte) (int, error) { return p.f.Write(b) }
func (p *unixPTY) Wait() error                 { return p.cmd.Wait() }

func (p *unixPTY) Resize(rows, cols uint16) error {
	return creack.Setsize(p.f, &creack.Winsize{Rows: rows, Cols: cols})
}

func (p *unixPTY) Close() error {
	if p.cmd.Process != nil {
		_ = p.cmd.Process.Kill()
	}
	return p.f.Close()
}
