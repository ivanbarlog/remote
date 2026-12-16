# ADR-006: Persistence via tmux

## Status

Accepted

## Context

Phone connections drop often: network changes, app suspension, locked screen. The `kiro-cli` process must survive these and also survive an agent restart. The PTY child dies when its PTY master closes.

## Decision

The agent runs `kiro-cli` inside a named tmux session and attaches to it through the PTY (`tmux new-session -A -s <name>`). Detaching the agent leaves the program running. On reconnect with an unreplayable gap, the agent captures the pane (`tmux capture-pane -p -e`) and sends it as a snapshot, then resumes the live stream. Resize is applied to the attached client.

### Implementation (M6)

- The agent runs `tmux -S <state dir>/tmux.sock -f <state dir>/tmux.conf new-session -A -s remote-<session> <command>`
  on its PTY. A socket file in the state directory (not `-L`) keeps the socket independent of `TMPDIR`, which differs
  between a terminal and launchd. Attach locally with `tmux -S "$HOME/Library/Application Support/remote/tmux.sock"
  attach -t remote-<session>`.
- The config hides the status line, sets `escape-time 0` (Esc reaches vim and kiro-cli at once), `window-size latest`,
  and `detach-on-destroy on`. tmux 3.8 otherwise moves a client to another session when its session ends, which would
  put the phone into an unrelated session.
- Before attaching, the agent creates the session detached through `Process` and logs tmux's error if that fails. An
  attached client prints errors on the PTY, where nobody reads them.
- Screen recovery uses `tmux refresh-client -t <agent pty>` instead of `capture-pane`: tmux repaints the whole screen
  through the normal stream, so the phone needs no separate snapshot path. It runs when a new phone process connects
  and when the phone reports lost output (signal `REDRAW`).
- SIGINT and SIGTERM detach the agent (no `close` to the phone). Only the command itself ending sends `close`.
- Agent restarts are followed by the protocol: each side announces an epoch in `hello` and counters restart for a new
  peer (see docs/architecture.md).
- tmux is found on PATH or in Homebrew and mise install directories, never through a version-manager shim (shims fail
  under launchd). `--tmux PATH` overrides, `--no-tmux` runs the command directly.

## Consequences

- Sessions outlive phone disconnects and agent restarts.
- The Mac user can attach locally to the same session.
- tmux becomes a runtime dependency, checked at agent start.
- Snapshot capture loses scrollback fidelity for some sequences, which is acceptable.
- tmux status bar and key bindings need configuring (hide status, set prefix) for a clean mobile view.

## Alternatives

- **Agent holds the PTY only**: simplest, but the process dies with the agent.
- **GNU screen**: similar, but weaker capture and scripting.
- **dtach or abduco**: lighter, but no screen snapshot, so resume is worse.
- **Own session daemon**: full control, but reimplements tmux.
