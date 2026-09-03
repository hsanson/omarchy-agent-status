#!/usr/bin/env python3
"""Small Unix-socket fan-out broker for OMP agent status events."""

from __future__ import annotations

import argparse
import json
import os
import selectors
import signal
import socket
import time
from dataclasses import dataclass, field
from pathlib import Path
from types import FrameType
from typing import Any

MAX_LINE_BYTES = 128 * 1024
STALE_AFTER_SECONDS = 45


@dataclass
class Client:
    socket: socket.socket
    buffer: bytearray = field(default_factory=bytearray)
    subscribed: bool = False


class Broker:
    def __init__(self, socket_path: Path, stale_after: int = STALE_AFTER_SECONDS) -> None:
        self.socket_path = socket_path
        self.stale_after = stale_after
        self.selector = selectors.DefaultSelector()
        self.listener: socket.socket | None = None
        self.clients: dict[int, Client] = {}
        self.agents: dict[str, dict[str, Any]] = {}
        self.running = True

    def start(self) -> None:
        self.socket_path.parent.mkdir(parents=True, exist_ok=True)
        if self.socket_path.exists():
            probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            probe.settimeout(0.2)
            try:
                probe.connect(str(self.socket_path))
            except OSError:
                self.socket_path.unlink()
            else:
                raise RuntimeError(f"another broker is already listening on {self.socket_path}")
            finally:
                probe.close()

        listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        listener.bind(str(self.socket_path))
        os.chmod(self.socket_path, 0o600)
        listener.listen(64)
        listener.setblocking(False)
        self.listener = listener
        self.selector.register(listener, selectors.EVENT_READ, self._accept)

    def stop(self) -> None:
        self.running = False

    def close(self) -> None:
        for client in list(self.clients.values()):
            self._drop(client)
        if self.listener is not None:
            try:
                self.selector.unregister(self.listener)
            except (KeyError, ValueError):
                pass
            self.listener.close()
            self.listener = None
        self.selector.close()
        try:
            self.socket_path.unlink()
        except FileNotFoundError:
            pass

    def run(self) -> None:
        self.start()
        try:
            while self.running:
                for key, _mask in self.selector.select(timeout=1):
                    callback = key.data
                    callback(key.fileobj)
                self._expire_stale_agents()
        finally:
            self.close()

    def _accept(self, listener: socket.socket) -> None:
        connection, _address = listener.accept()
        connection.setblocking(False)
        client = Client(connection)
        self.clients[connection.fileno()] = client
        self.selector.register(connection, selectors.EVENT_READ, self._read)

    def _read(self, connection: socket.socket) -> None:
        client = self.clients.get(connection.fileno())
        if client is None:
            return
        try:
            chunk = connection.recv(65536)
        except (BlockingIOError, ConnectionResetError):
            return
        if not chunk:
            self._drop(client)
            return

        client.buffer.extend(chunk)
        if len(client.buffer) > MAX_LINE_BYTES:
            self._drop(client)
            return

        while b"\n" in client.buffer:
            raw, _, remainder = client.buffer.partition(b"\n")
            client.buffer = bytearray(remainder)
            if raw:
                self._handle_line(client, raw)
            if connection.fileno() < 0:
                return

    def _handle_line(self, client: Client, raw: bytes) -> None:
        try:
            message = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._drop(client)
            return
        if not isinstance(message, dict):
            self._drop(client)
            return

        if message.get("kind") == "subscribe":
            client.subscribed = True
            self._send(client, {"kind": "snapshot", "agents": self._snapshot()})
            return

        if message.get("kind") != "agent" or not isinstance(message.get("agent"), dict):
            self._drop(client)
            return

        self._apply_agent(message["agent"])

    def _apply_agent(self, incoming: dict[str, Any]) -> None:
        agent_id = incoming.get("id")
        status = incoming.get("status")
        if not isinstance(agent_id, str) or not agent_id or not isinstance(status, str):
            return

        if status == "removed":
            if self.agents.pop(agent_id, None) is not None:
                self._broadcast({"kind": "event", "removed": agent_id})
            return

        if status not in {"idle", "running", "attention", "completed"}:
            return
        if incoming.get("provider") != "omp":
            return

        previous = self.agents.get(agent_id)
        previous_status = previous.get("status") if previous else None
        now_ms = int(time.time() * 1000)
        agent = dict(previous or {})
        agent.update(incoming)
        agent["id"] = agent_id
        agent["provider"] = "omp"
        agent["status"] = status
        agent["updatedAt"] = now_ms
        agent["_seenMonotonic"] = time.monotonic()
        self.agents[agent_id] = agent

        notification = ""
        if status == "attention" and previous_status != "attention":
            notification = "attention"
        elif status == "completed" and previous_status != "completed":
            notification = "complete"

        public_agent = self._public_agent(agent)
        self._broadcast({"kind": "event", "agent": public_agent, "notify": notification})

    def _snapshot(self) -> list[dict[str, Any]]:
        agents = [self._public_agent(agent) for agent in self.agents.values()]
        return sorted(agents, key=lambda agent: int(agent.get("updatedAt", 0)), reverse=True)

    @staticmethod
    def _public_agent(agent: dict[str, Any]) -> dict[str, Any]:
        return {key: value for key, value in agent.items() if not key.startswith("_")}

    def _expire_stale_agents(self) -> None:
        cutoff = time.monotonic() - self.stale_after
        stale = [agent_id for agent_id, agent in self.agents.items() if agent.get("_seenMonotonic", 0) < cutoff]
        for agent_id in stale:
            self.agents.pop(agent_id, None)
            self._broadcast({"kind": "event", "removed": agent_id})

    def _broadcast(self, message: dict[str, Any]) -> None:
        for client in list(self.clients.values()):
            if client.subscribed:
                self._send(client, message)

    def _send(self, client: Client, message: dict[str, Any]) -> None:
        try:
            client.socket.sendall(json.dumps(message, separators=(",", ":")).encode("utf-8") + b"\n")
        except (BrokenPipeError, ConnectionResetError, OSError):
            self._drop(client)

    def _drop(self, client: Client) -> None:
        descriptor = client.socket.fileno()
        if descriptor < 0:
            return
        self.clients.pop(descriptor, None)
        try:
            self.selector.unregister(client.socket)
        except (KeyError, ValueError):
            pass
        client.socket.close()


def default_socket_path() -> Path:
    state_home = os.environ.get("XDG_STATE_HOME")
    return Path(state_home) / "omarchy-omp.sock" if state_home else Path.home() / ".local/state/omarchy-omp.sock"


def main() -> int:
    parser = argparse.ArgumentParser(description="Broadcast OMP status events over a Unix socket")
    parser.add_argument("--socket", type=Path, default=default_socket_path())
    parser.add_argument("--stale-after", type=int, default=STALE_AFTER_SECONDS)
    args = parser.parse_args()

    broker = Broker(args.socket.expanduser(), max(1, args.stale_after))

    def stop(_signal: int, _frame: FrameType | None) -> None:
        broker.stop()

    signal.signal(signal.SIGINT, stop)
    signal.signal(signal.SIGTERM, stop)
    broker.run()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
