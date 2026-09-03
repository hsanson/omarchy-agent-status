from __future__ import annotations

import json
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from typing import Any, BinaryIO


ROOT = Path(__file__).resolve().parents[1]
BROKER = ROOT / "scripts/broker.py"


class BrokerProtocolTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tempdir = tempfile.TemporaryDirectory()
        self.socket_path = Path(self.tempdir.name) / "agent.sock"
        self.process = subprocess.Popen(
            [sys.executable, str(BROKER), "--socket", str(self.socket_path), "--stale-after", "2"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        deadline = time.monotonic() + 3
        while not self.socket_path.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertTrue(self.socket_path.exists(), "broker did not create its socket")
        self.subscriber, self.stream = self.subscribe()

    def tearDown(self) -> None:
        self.stream.close()
        self.subscriber.close()
        self.process.terminate()
        self.process.wait(timeout=3)
        if self.process.stdout is not None:
            self.process.stdout.close()
        if self.process.stderr is not None:
            self.process.stderr.close()
        self.tempdir.cleanup()

    def subscribe(self) -> tuple[socket.socket, BinaryIO]:
        client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        client.settimeout(3)
        client.connect(str(self.socket_path))
        client.sendall(b'{"kind":"subscribe","client":"test"}\n')
        stream = client.makefile("rb")
        return client, stream

    @staticmethod
    def read_message(stream: BinaryIO) -> dict[str, Any]:
        line = stream.readline()
        if not line:
            raise AssertionError("broker closed subscriber connection")
        return json.loads(line)

    def publish(self, agent: dict[str, Any]) -> None:
        client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        client.connect(str(self.socket_path))
        client.sendall(json.dumps({"kind": "agent", "agent": agent}).encode() + b"\n")
        client.close()

    def test_snapshot_and_state_transition_notifications(self) -> None:
        self.assertEqual(self.read_message(self.stream), {"kind": "snapshot", "agents": []})

        base = {
            "id": "session-1",
            "provider": "omp",
            "name": "Agent one",
            "cwd": "/tmp/project",
            "pid": 123,
            "tokens": {"context": 42, "output": 7},
        }
        self.publish({**base, "status": "idle", "state": "Idle"})
        idle = self.read_message(self.stream)
        self.assertEqual(idle["agent"]["status"], "idle")
        self.assertEqual(idle["notify"], "")

        self.publish({**base, "status": "attention", "state": "Waiting for input"})
        attention = self.read_message(self.stream)
        self.assertEqual(attention["notify"], "attention")

        self.publish({**base, "status": "attention", "state": "Waiting for input"})
        heartbeat = self.read_message(self.stream)
        self.assertEqual(heartbeat["notify"], "")

        self.publish({**base, "status": "completed", "state": "Completed"})
        completed = self.read_message(self.stream)
        self.assertEqual(completed["notify"], "complete")

    def test_rejects_non_omp_providers(self) -> None:
        self.assertEqual(self.read_message(self.stream)["agents"], [])
        self.publish({"id": "claude-1", "provider": "claude", "status": "running"})

        second, second_stream = self.subscribe()
        try:
            self.assertEqual(self.read_message(second_stream)["agents"], [])
        finally:
            second_stream.close()
            second.close()

    def test_new_subscriber_receives_current_agents_and_removal(self) -> None:
        self.assertEqual(self.read_message(self.stream)["agents"], [])
        self.publish({"id": "session-2", "provider": "omp", "status": "running", "name": "Agent two"})
        self.assertEqual(self.read_message(self.stream)["agent"]["id"], "session-2")

        second, second_stream = self.subscribe()
        try:
            snapshot = self.read_message(second_stream)
            self.assertEqual([agent["id"] for agent in snapshot["agents"]], ["session-2"])

            self.publish({"id": "session-2", "status": "removed"})
            self.assertEqual(self.read_message(self.stream), {"kind": "event", "removed": "session-2"})
            self.assertEqual(self.read_message(second_stream), {"kind": "event", "removed": "session-2"})
        finally:
            second_stream.close()
            second.close()


if __name__ == "__main__":
    unittest.main()
