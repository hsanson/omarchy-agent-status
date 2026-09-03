# OMP Agent Status

An [Omarchy](https://omarchy.org/) QUATTRO bar plugin for monitoring [Oh My Pi (OMP)](https://github.com/can1357/oh-my-pi) coding-agent sessions.

The plugin shows a compact summary in the Quickshell bar and expands into a detailed list of active OMP agents. It receives live lifecycle events from an OMP extension through a local Unix socket.

## Features

### Status bar indicators

Only states with at least one agent are displayed:

- **Idle** — agent icon with the number of idle agents.
- **Running** — animated agent icon with the number of running agents.
- **Attention** — red warning icon for agents blocked on approval or waiting for user input.
- **Completed** — green completion icon with the number of agents that finished work.
- **No agents** — static OMP agent icon without a counter.

### Agent details

Click the bar widget to open the agent list. Each row can show:

- Agent and session name.
- Current state.
- Active prompt text.
- Active and recently used tools.
- Context, input, and output token counts.
- Working directory.

Click an agent row to focus the Hyprland terminal and workspace containing that OMP session.

### Sound notifications

When enabled, the plugin plays:

- `/usr/share/sounds/freedesktop/stereo/message-new-instant.oga` when an agent needs attention.
- `/usr/share/sounds/freedesktop/stereo/complete.oga` when an agent completes work.

Sound notifications can be enabled or disabled from the expanded panel. The setting is persisted in the Omarchy shell configuration.

## Installation

Install and enable the plugin directly with Omarchy:

```bash
omarchy plugin add https://github.com/hsanson/omarchy-agent-status.git --enable
```

Choose the desired bar section when prompted. For non-interactive installation, place it on the right side of the bar with:

```bash
omarchy plugin add https://github.com/hsanson/omarchy-agent-status.git --enable --yes
omarchy bar move com.github.hsanson.omp-agent-status --section right
```

On first load, the Omarchy plugin automatically:

1. Installs the OMP extension into `~/.omp/agent/extensions/`.
2. Installs and enables the `omp-agent-status-broker.service` systemd user service.
3. Creates the event socket at `$XDG_STATE_HOME/omarchy-omp.sock`, or `$HOME/.local/state/omarchy-omp.sock` when `XDG_STATE_HOME` is unset.

Start a new OMP session after installation. OMP extensions are loaded when a session starts, so sessions that were already running must be restarted before they appear in the widget.

## Usage

1. Start one or more OMP sessions in terminal windows.
2. Read the live state counters in the Omarchy bar.
3. Click the widget to inspect all reported agents.
4. Click an agent to focus its terminal and workspace.
5. Use the **Sound** toggle in the panel to control notification sounds.

## Requirements

- Omarchy with the QUATTRO Quickshell plugin system.
- OMP with extension lifecycle events; tested with OMP 18.1.2.
- Hyprland and `jq` for terminal/workspace focusing.
- Python 3 and systemd user services for the socket broker.
- `canberra-gtk-play` and the freedesktop sound theme for notifications.

## Architecture

```text
OMP session(s)
    │ lifecycle events and metadata
    ▼
OMP extension
    │ newline-delimited JSON
    ▼
~/.local/state/omarchy-omp.sock
    │ snapshot and event broadcasts
    ▼
Omarchy Quickshell widget
```

The broker accepts events from multiple OMP sessions, maintains their latest state, and broadcasts updates to connected Quickshell clients. Reconnecting widgets receive a complete snapshot before subsequent live events.

The event protocol currently accepts only `provider: "omp"`. Codex, Claude Code, Pi, and other coding-agent providers are not supported yet.

## Plugin identity

```text
com.github.hsanson.omp-agent-status
```

## Disclaimer

This plugin was entirely implemented by GPT-5.6-Sol on OMP.
