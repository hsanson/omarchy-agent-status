#!/usr/bin/env python3
"""Short-lived Herdr adapter for the Omarchy agent-status widget."""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
from pathlib import Path
from typing import Any


SESSION_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
PANE_RE = re.compile(r"[A-Za-z0-9_-]{1,32}:[A-Za-z0-9_-]{1,32}")
ADDRESS_RE = re.compile(r"0x[0-9A-Fa-f]+")
STATUSES = {"idle", "working", "blocked", "done", "unknown"}
STATUS_RANK = {"blocked": 0, "working": 1, "done": 2, "unknown": 3, "idle": 4}


class CommandError(RuntimeError):
    pass


def _run(command: list[str], timeout: int = 10) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(command, capture_output=True, text=True, timeout=timeout)
    except (FileNotFoundError, subprocess.TimeoutExpired) as error:
        raise CommandError(str(error)) from error


def _json_command(command: list[str], timeout: int = 10) -> Any:
    result = _run(command, timeout)
    if result.returncode != 0:
        raise CommandError(result.stderr.strip() or "command failed")
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError as error:
        raise CommandError("command returned invalid JSON") from error


def _herdr(session: str, *arguments: str) -> list[str]:
    command = ["herdr"]
    if session != "default":
        command.extend(("--session", session))
    command.extend(arguments)
    return command


def _label(records: dict[str, dict[str, Any]], identifier: str) -> str:
    record = records.get(identifier, {})
    return str(record.get("label") or record.get("number") or identifier)


def _normalize_agents(session: str, snapshot: dict[str, Any]) -> list[dict[str, Any]]:
    workspaces = {
        str(item.get("workspace_id")): item
        for item in snapshot.get("workspaces", [])
        if isinstance(item, dict) and item.get("workspace_id")
    }
    tabs = {
        str(item.get("tab_id")): item
        for item in snapshot.get("tabs", [])
        if isinstance(item, dict) and item.get("tab_id")
    }
    normalized = []
    for agent in snapshot.get("agents", []):
        if not isinstance(agent, dict) or not agent.get("pane_id"):
            continue
        pane = str(agent["pane_id"])
        workspace = str(agent.get("workspace_id") or "")
        tab = str(agent.get("tab_id") or "")
        status = str(agent.get("agent_status") or "unknown")
        if status not in STATUSES:
            status = "unknown"
        labels = agent.get("state_labels") if isinstance(agent.get("state_labels"), dict) else {}
        tokens = agent.get("tokens") if isinstance(agent.get("tokens"), dict) else {}
        kind = str(agent.get("agent") or "agent")
        display_agent = str(agent.get("display_agent") or kind)
        title = str(
            agent.get("title")
            or agent.get("terminal_title_stripped")
            or agent.get("terminal_title")
            or display_agent
        )
        normalized.append(
            {
                "id": f"{session}/{pane}",
                "session": session,
                "pane": pane,
                "status": status,
                "state": str(labels.get(status) or status.capitalize()),
                "agent": kind,
                "displayAgent": display_agent,
                "title": title,
                "location": (
                    f"session {session} · workspace {_label(workspaces, workspace)}"
                    f" · tab {_label(tabs, tab)} · pane {pane}"
                ),
                "cwd": str(agent.get("foreground_cwd") or agent.get("cwd") or ""),
                "tokens": {str(key): str(value) for key, value in tokens.items()},
            }
        )
    return normalized


def list_agents() -> dict[str, Any]:
    try:
        payload = _json_command(["herdr", "session", "list", "--json"])
        if not isinstance(payload, dict):
            raise CommandError("session list missing")
    except CommandError:
        return {
            "ok": False,
            "inactive": True,
            "error": "Herdr unavailable",
            "failedSessions": 0,
            "agents": [],
        }

    sessions = [
        item
        for item in payload.get("sessions", [])
        if isinstance(item, dict) and item.get("running") is True and item.get("name")
    ]
    agents: list[dict[str, Any]] = []
    failed = 0
    for item in sessions:
        session = str(item["name"])
        if not SESSION_RE.fullmatch(session):
            failed += 1
            continue
        try:
            response = _json_command(_herdr(session, "api", "snapshot"))
            if not isinstance(response, dict):
                raise CommandError("snapshot missing")
            snapshot = response.get("result", {}).get("snapshot")
            if not isinstance(snapshot, dict):
                raise CommandError("snapshot missing")
            agents.extend(_normalize_agents(session, snapshot))
        except CommandError:
            failed += 1

    agents.sort(
        key=lambda agent: (
            STATUS_RANK[agent["status"]],
            agent["session"],
            agent["location"],
            agent["title"].casefold(),
        )
    )
    return {
        "ok": True,
        "inactive": not sessions,
        "error": f"{failed} Herdr session{'s' if failed != 1 else ''} unavailable" if failed else "",
        "runningSessions": len(sessions),
        "failedSessions": failed,
        "agents": agents,
    }


def _processes() -> dict[int, tuple[int, list[str]]]:
    processes: dict[int, tuple[int, list[str]]] = {}
    for directory in Path("/proc").iterdir():
        if not directory.name.isdigit():
            continue
        try:
            command = (directory / "cmdline").read_bytes().split(b"\0")
            arguments = [part.decode(errors="replace") for part in command if part]
            stat = (directory / "stat").read_text()
            parent = int(stat[stat.rfind(")") + 2 :].split()[1])
            processes[int(directory.name)] = (parent, arguments)
        except (FileNotFoundError, PermissionError, ValueError, IndexError):
            continue
    return processes


def _client_session(arguments: list[str]) -> str | None:
    executable = next(
        (index for index, argument in enumerate(arguments) if Path(argument).name == "herdr"),
        None,
    )
    if executable is None:
        return None
    session = "default"
    rest = arguments[executable + 1 :]
    index = 0
    while index < len(rest):
        argument = rest[index]
        if argument == "--session" and index + 1 < len(rest):
            session = rest[index + 1]
            index += 2
        elif argument.startswith("--session="):
            session = argument.split("=", 1)[1]
            index += 1
        else:
            return None
    return session if SESSION_RE.fullmatch(session) else None


def _matching_client(session: str) -> dict[str, Any] | None:
    clients_payload = _json_command(["hyprctl", "clients", "-j"])
    clients = clients_payload if isinstance(clients_payload, list) else []
    by_pid = {
        int(client["pid"]): client
        for client in clients
        if isinstance(client, dict) and isinstance(client.get("pid"), int)
    }
    processes = _processes()
    matches: dict[str, dict[str, Any]] = {}
    for pid, (_parent, arguments) in processes.items():
        if _client_session(arguments) != session:
            continue
        current = pid
        for _ in range(12):
            if current in by_pid:
                client = by_pid[current]
                address = str(client.get("address") or "")
                if ADDRESS_RE.fullmatch(address):
                    matches[address] = client
                break
            process = processes.get(current)
            if process is None or process[0] <= 1:
                break
            current = process[0]

    def history(client: dict[str, Any]) -> int:
        value = client.get("focusHistoryID")
        return value if isinstance(value, int) and value >= 0 else 2**31

    return min(matches.values(), key=history) if matches else None


def _launch_client(session: str) -> None:
    herdr = _herdr(session)
    if shutil.which("foot"):
        command = ["foot", "--app-id=org.omarchy.herdr", "-e", *herdr]
    elif shutil.which("xdg-terminal-exec"):
        command = ["xdg-terminal-exec", *herdr]
    else:
        raise CommandError("no terminal launcher found")
    if shutil.which("uwsm-app"):
        command = ["uwsm-app", "--", *command]
    subprocess.Popen(
        command,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def focus_agent(session: str, pane: str) -> dict[str, Any]:
    if not SESSION_RE.fullmatch(session) or not PANE_RE.fullmatch(pane):
        raise CommandError("invalid Herdr target")
    focused = _run(_herdr(session, "agent", "focus", pane), timeout=15)
    if focused.returncode != 0:
        raise CommandError("agent no longer available")

    client = _matching_client(session)
    if client is None:
        _launch_client(session)
        return {"ok": True, "opened": True}

    address = str(client.get("address") or "")
    if not ADDRESS_RE.fullmatch(address):
        raise CommandError("invalid terminal window")
    result = _run(
        ["hyprctl", "dispatch", f'hl.dsp.focus({{ window = "address:{address}" }})']
    )
    if result.returncode != 0:
        raise CommandError("could not focus terminal window")
    return {"ok": True, "opened": False}


def migrate() -> dict[str, Any]:
    home = Path.home()
    config_home = Path(os.environ.get("XDG_CONFIG_HOME", home / ".config"))
    state_home = Path(os.environ.get("XDG_STATE_HOME", home / ".local/state"))
    agent_dir = Path(os.environ.get("PI_CODING_AGENT_DIR", home / ".omp/agent"))
    service = config_home / "systemd/user/omp-agent-status-broker.service"
    wants = config_home / "systemd/user/default.target.wants/omp-agent-status-broker.service"
    extension = agent_dir / "extensions/com.github.hsanson.omp-agent-status.ts"
    socket_path = Path(os.environ.get("OMP_AGENT_STATUS_SOCKET", state_home / "omarchy-omp.sock"))
    artifacts = (service, wants, extension, socket_path)
    if not any(path.exists() or path.is_symlink() for path in artifacts):
        return {"ok": True, "changed": False}

    if shutil.which("systemctl"):
        _run(["systemctl", "--user", "disable", "--now", "omp-agent-status-broker.service"])
    for path in artifacts:
        try:
            path.unlink(missing_ok=True)
        except IsADirectoryError:
            pass
    if shutil.which("systemctl"):
        _run(["systemctl", "--user", "daemon-reload"])
    return {"ok": True, "changed": True}


def _emit(payload: dict[str, Any]) -> None:
    print(json.dumps(payload, separators=(",", ":")))


def main() -> int:
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("list")
    focus = commands.add_parser("focus")
    focus.add_argument("session")
    focus.add_argument("pane")
    commands.add_parser("migrate")
    arguments = parser.parse_args()

    if arguments.command == "list":
        _emit(list_agents())
        return 0
    try:
        if arguments.command == "focus":
            _emit(focus_agent(arguments.session, arguments.pane))
        else:
            _emit(migrate())
        return 0
    except CommandError as error:
        _emit({"ok": False, "error": str(error)})
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
