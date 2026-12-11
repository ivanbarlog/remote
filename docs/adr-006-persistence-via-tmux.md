# ADR-006: Persistence via tmux

## Status

Accepted

## Context

Phone connections drop often: network changes, app suspension, locked screen. The `kiro-cli` process must survive these and also survive an agent restart. The PTY child dies when its PTY master closes.

## Decision

The agent runs `kiro-cli` inside a named tmux session and attaches to it through the PTY (`tmux new-session -A -s <name>`). Detaching the agent leaves the program running. On reconnect with an unreplayable gap, the agent captures the pane (`tmux capture-pane -p -e`) and sends it as a snapshot, then resumes the live stream. Resize is applied to the attached client.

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
