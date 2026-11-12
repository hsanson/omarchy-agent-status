# Herdr Agent Status

An [Omarchy](https://omarchy.org/) QUATTRO bar plugin for monitoring AI agents running inside [Herdr](https://herdr.dev/).

The widget reads Herdr's native agent state across every running local session.

## Features

- Counts Herdr's native `idle`, `working`, `blocked`, `done`, and `unknown` states in the bar without shrinking icons when several states appear.
- Lists every agent kind recognized by Herdr, including OMP, Codex, Claude, and Pi.
- Shows the agent title, native state label, kind, session/workspace/tab/pane location, working directory, and available Herdr metadata tokens.
- Keeps healthy session results visible when another local session is temporarily unavailable.
- Focuses the agent's Herdr workspace, tab, and pane before focusing its existing terminal window.
- Opens a Herdr terminal only when no window is already attached to the corresponding session.

## Installation

Install and enable the plugin directly with Omarchy:

```bash
omarchy plugin add https://github.com/hsanson/omarchy-agent-status.git --enable
```

For non-interactive installation on the right side of the bar:

```bash
omarchy plugin add https://github.com/hsanson/omarchy-agent-status.git --enable --yes
omarchy bar move com.github.hsanson.omp-agent-status --section right
```

Plugin ID: `com.github.hsanson.omp-agent-status`

## Requirements

- Omarchy with the QUATTRO Quickshell plugin system.
- Herdr 0.9.1 or newer.
- Python 3 and Hyprland.
- `foot` or `xdg-terminal-exec` when an attached Herdr terminal is not already open.

Only running local Herdr sessions are monitored. Remote machine profiles are intentionally excluded.

## Usage

1. Run an AI agent inside Herdr.
2. Read the native state counters in the Omarchy bar.
3. Click the widget to inspect recognized agents.
4. Click an agent to focus its Herdr workspace, tab, pane, and terminal.

The widget polls Herdr every two seconds through `scripts/herdr_agents.py`.

## Data and focus flow

```mermaid
flowchart TD
    H[Running local Herdr sessions] -->|Session list and snapshots| A[scripts/herdr_agents.py]
    A -->|Normalized JSON every two seconds| Q[Omarchy Quickshell widget]
    Q -->|Agent activation| F[Herdr workspace, tab, and pane focus]
    F --> W{Matching terminal exists?}
    W -->|Yes| E[Focus existing Hyprland window]
    W -->|No| N[Open a Herdr terminal]
```

