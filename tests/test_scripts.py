from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
ADAPTER = ROOT / "scripts/herdr_agents.py"
SPEC = importlib.util.spec_from_file_location("herdr_agents", ADAPTER)
assert SPEC and SPEC.loader
herdr_agents = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(herdr_agents)


class HerdrAdapterTest(unittest.TestCase):
    def test_list_joins_all_running_sessions_and_keeps_partial_results(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            temp = Path(directory)
            fake_bin = temp / "bin"
            fixtures = temp / "fixtures"
            fake_bin.mkdir()
            fixtures.mkdir()
            (fixtures / "sessions.json").write_text(
                json.dumps(
                    {
                        "sessions": [
                            {"name": "default", "running": True},
                            {"name": "team", "running": True},
                            {"name": "broken", "running": True},
                            {"name": "stopped", "running": False},
                        ]
                    }
                )
            )
            (fixtures / "default.json").write_text(
                self.snapshot(
                    "omp",
                    "blocked",
                    title="Review command",
                    state_labels={"blocked": "Needs approval"},
                )
            )
            (fixtures / "team.json").write_text(
                self.snapshot("claude", "done", tokens={"model": "sonnet"})
            )
            herdr = fake_bin / "herdr"
            herdr.write_text(
                "#!/bin/sh\n"
                "case \"$*\" in\n"
                "  'session list --json') cat \"$FIXTURES/sessions.json\" ;;\n"
                "  'api snapshot') cat \"$FIXTURES/default.json\" ;;\n"
                "  '--session team api snapshot') cat \"$FIXTURES/team.json\" ;;\n"
                "  '--session broken api snapshot') exit 1 ;;\n"
                "  *) exit 2 ;;\n"
                "esac\n"
            )
            herdr.chmod(0o755)
            env = os.environ.copy()
            env.update({"PATH": f"{fake_bin}:{env['PATH']}", "FIXTURES": str(fixtures)})

            result = subprocess.run(
                [sys.executable, str(ADAPTER), "list"],
                check=True,
                capture_output=True,
                text=True,
                env=env,
            )
            payload = json.loads(result.stdout)

            self.assertTrue(payload["ok"])
            self.assertFalse(payload["inactive"])
            self.assertEqual(payload["failedSessions"], 1)
            self.assertEqual([agent["agent"] for agent in payload["agents"]], ["omp", "claude"])
            self.assertEqual(payload["agents"][0]["state"], "Needs approval")
            self.assertIn("workspace Project", payload["agents"][0]["location"])
            self.assertEqual(payload["agents"][1]["tokens"], {"model": "sonnet"})

    def test_focus_uses_herdr_first_and_reuses_most_recent_window(self) -> None:
        calls: list[list[str]] = []

        def fake_run(command: list[str], timeout: int = 10) -> subprocess.CompletedProcess[str]:
            calls.append(command)
            if command == ["hyprctl", "clients", "-j"]:
                clients = [
                    {"pid": 10, "address": "0xaaa", "focusHistoryID": 4},
                    {"pid": 20, "address": "0xbbb", "focusHistoryID": 1},
                ]
                return subprocess.CompletedProcess(command, 0, json.dumps(clients), "")
            return subprocess.CompletedProcess(command, 0, "", "")

        processes = {
            10: (1, ["foot"]),
            20: (1, ["foot"]),
            101: (10, ["/usr/bin/herdr"]),
            102: (20, ["/usr/bin/herdr"]),
        }
        with mock.patch.object(herdr_agents, "_run", side_effect=fake_run), mock.patch.object(
            herdr_agents, "_processes", return_value=processes
        ):
            result = herdr_agents.focus_agent("default", "w1:p1")

        self.assertEqual(result, {"ok": True, "opened": False})
        self.assertEqual(calls[0], ["herdr", "agent", "focus", "w1:p1"])
        self.assertEqual(calls[1], ["hyprctl", "clients", "-j"])
        self.assertIn("address:0xbbb", calls[2][-1])

    def test_failed_herdr_focus_does_not_touch_a_terminal(self) -> None:
        failed = subprocess.CompletedProcess(["herdr"], 1, "", "gone")
        with mock.patch.object(herdr_agents, "_run", return_value=failed), mock.patch.object(
            herdr_agents, "_matching_client"
        ) as matching_client:
            with self.assertRaises(herdr_agents.CommandError):
                herdr_agents.focus_agent("default", "w1:p1")
        matching_client.assert_not_called()

    def test_migration_removes_only_legacy_plugin_artifacts_once(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            temp = Path(directory)
            home = temp / "home"
            config = temp / "config"
            state = temp / "state"
            agent_dir = temp / "agent"
            fake_bin = temp / "bin"
            fake_bin.mkdir()
            log = temp / "systemctl.log"
            systemctl = fake_bin / "systemctl"
            systemctl.write_text("#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"$SYSTEMCTL_LOG\"\n")
            systemctl.chmod(0o755)

            service = config / "systemd/user/omp-agent-status-broker.service"
            extension = agent_dir / "extensions/com.github.hsanson.omp-agent-status.ts"
            herdr_extension = agent_dir / "extensions/herdr-omp-agent-state.ts"
            socket = state / "omarchy-omp.sock"
            for path in (service, extension, herdr_extension, socket):
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("owned")

            env = os.environ.copy()
            env.update(
                {
                    "HOME": str(home),
                    "XDG_CONFIG_HOME": str(config),
                    "XDG_STATE_HOME": str(state),
                    "PI_CODING_AGENT_DIR": str(agent_dir),
                    "PATH": f"{fake_bin}:{env['PATH']}",
                    "SYSTEMCTL_LOG": str(log),
                }
            )
            first = subprocess.run(
                [sys.executable, str(ADAPTER), "migrate"],
                check=True,
                capture_output=True,
                text=True,
                env=env,
            )
            calls = log.read_text()
            second = subprocess.run(
                [sys.executable, str(ADAPTER), "migrate"],
                check=True,
                capture_output=True,
                text=True,
                env=env,
            )

            self.assertTrue(json.loads(first.stdout)["changed"])
            self.assertFalse(json.loads(second.stdout)["changed"])
            self.assertFalse(service.exists())
            self.assertFalse(extension.exists())
            self.assertFalse(socket.exists())
            self.assertTrue(herdr_extension.exists())
            self.assertEqual(log.read_text(), calls)

    @staticmethod
    def snapshot(
        agent: str,
        status: str,
        *,
        title: str | None = None,
        state_labels: dict[str, str] | None = None,
        tokens: dict[str, str] | None = None,
    ) -> str:
        record = {
            "agent": agent,
            "agent_status": status,
            "pane_id": "w1:p1",
            "workspace_id": "w1",
            "tab_id": "w1:t1",
            "terminal_title_stripped": f"{agent} terminal",
            "foreground_cwd": "/project",
        }
        if title:
            record["title"] = title
        if state_labels:
            record["state_labels"] = state_labels
        if tokens:
            record["tokens"] = tokens
        return json.dumps(
            {
                "result": {
                    "snapshot": {
                        "workspaces": [{"workspace_id": "w1", "label": "Project"}],
                        "tabs": [{"tab_id": "w1:t1", "label": "Agent"}],
                        "agents": [record],
                    }
                }
            }
        )


if __name__ == "__main__":
    unittest.main()
