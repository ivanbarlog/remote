// Command remote-agent runs the Mac side of remote. Only the loopback mode is
// wired so far, the IoT transport arrives in milestone M3.
package main

import (
	"bytes"
	"context"
	"flag"
	"fmt"
	"io"
	"os"
	"time"

	"github.com/ivanbarlog/remote/internal/pty"
	"github.com/ivanbarlog/remote/pkg/proto"
	"github.com/ivanbarlog/remote/pkg/topic"
	"github.com/ivanbarlog/remote/pkg/transport"
)

var version = "0.0.0-dev"

func main() {
	if err := run(os.Args[1:], os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, "remote-agent:", err)
		os.Exit(1)
	}
}

func run(args []string, stdout io.Writer) error {
	fs := flag.NewFlagSet("remote-agent", flag.ContinueOnError)
	deviceID := fs.String("device-id", "", "device id used in topics")
	endpoint := fs.String("endpoint", "", "AWS IoT endpoint (unused until M3)")
	showVersion := fs.Bool("version", false, "print version and exit")
	loopback := fs.Bool("loopback", false, "run /bin/sh over an in-memory broker and print its output")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *showVersion {
		fmt.Fprintln(stdout, version)
		return nil
	}
	if !topic.IsSafeID(*deviceID) {
		return fmt.Errorf("--device-id is required and must match [A-Za-z0-9_-]{1,128}")
	}
	if *loopback {
		return runLoopback(stdout, *deviceID)
	}
	_ = endpoint
	return fmt.Errorf("only --loopback is implemented so far")
}

// runLoopback runs a shell on a PTY, publishes its output as data frames over a
// fake broker, and reads them back as the phone side would.
func runLoopback(stdout io.Writer, deviceID string) error {
	const sessionID = "loopback"
	outCh, _ := topic.SessionChannel(sessionID, "out")
	outTopic, err := topic.Build("remote", deviceID, outCh)
	if err != nil {
		return err
	}

	broker := transport.NewBroker()
	agent, phone := broker.NewClient(), broker.NewClient()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()

	var got bytes.Buffer
	phone.OnMessage(func(_ string, payload []byte) {
		if m, err := proto.Decode(payload); err == nil && m.Type == proto.TypeData {
			got.Write(m.Data)
		}
	})
	if err := agent.Connect(ctx, "agent-loopback"); err != nil {
		return err
	}
	if err := phone.Connect(ctx, "phone-loopback"); err != nil {
		return err
	}
	if err := phone.Subscribe(outTopic); err != nil {
		return err
	}

	p, err := pty.Start("/bin/sh", "-c", "echo loopback-ok")
	if err != nil {
		return err
	}
	defer p.Close()
	go func() {
		buf := make([]byte, 4096)
		var seq uint64
		for {
			n, err := p.Read(buf)
			if n > 0 {
				seq++
				if b, e := (proto.Message{Type: proto.TypeData, Seq: seq, Data: buf[:n]}).Encode(); e == nil {
					_ = agent.Publish(outTopic, b)
				}
			}
			if err != nil {
				cancel()
				return
			}
		}
	}()
	_ = p.Wait()
	<-ctx.Done()
	_, err = stdout.Write(got.Bytes())
	return err
}
