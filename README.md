# Herdr Agent Status

An [Omarchy](https://omarchy.org/) bar plugin for coding agents running in Herdr. It reads Herdr Core's live agent events and shows status in the bar; no OMP extension or socket broker is needed.

## Features

- The bar shows one standard-size icon without a counter: attention first, then completed, running (blinking), unknown, and idle. Idle also appears when there are no agents. Completed stays visible until Herdr reports a different state or the terminal closes.
- Open the widget to inspect reported, live agents and their current states. Agents on remote machines configured in Herdr appear alongside local agents; disconnected machines are marked unavailable instead of counting stale agents.
- Select an agent to open its terminal in Herdr. If its terminal has no pane, Herdr peeks at it instead. The command also opens Herdr App if its window is closed.
- When enabled, sounds play for new attention and completion transitions on local or remote agents, not on startup or reconnect. The **Sound** toggle persists in Omarchy's plugin settings.

The old OMP prompt, tool-history, and token counters are not available from Herdr's agent events.

## Installation

Install Herdr Core (0.1.23 or newer) and Herdr App (0.1.20 or newer). Herdr agents must emit **OSC 7501** terminal events for status tracking. Install and enable the plugin:

```bash
omarchy plugin add https://github.com/hsanson/omarchy-agent-status.git --enable
```

For non-interactive installation on the right side of the bar:

```bash
omarchy plugin add https://github.com/hsanson/omarchy-agent-status.git --enable --yes
omarchy bar move com.github.hsanson.omp-agent-status --section right
```

The plugin retains its original ID, `com.github.hsanson.omp-agent-status`, so existing bar placement and the `soundEnabled` setting survive an upgrade.

## Using the widget

Run a coding agent in a Herdr terminal, then open the bar widget to see its status. Click an agent to jump to its terminal. The same action supports local terminals (`t7`) and remote machine terminals (`machine/t7`). Herdr App opens if needed; agents without an attached pane open in a peek view. Use the **Sound** toggle to turn notifications on or off.

## Upgrading from the OMP version

On load, the plugin disables the old `omp-agent-status-broker.service`. It removes the installed OMP extension and generated systemd unit **only when their contents match the shipped legacy versions**. Customized files are left untouched for manual review. The migration never deletes the old socket or other user files, and it does not change the sound setting. The script is safe to run again.

## Requirements

- Omarchy with the Quickshell plugin system.
- Herdr Core 0.1.23+ and Herdr App 0.1.20+, with Herdr's OSC 7501 agent events enabled in agent terminals.
- `python3` and `systemctl --user` for one-time migration of the old OMP integration; `jq` for terminal jump selection.
- `canberra-gtk-play` and the freedesktop sound theme for notification sounds.
