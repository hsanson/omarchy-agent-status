from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
JUMP = ROOT / "scripts/jump-agent.sh"
MIGRATE = ROOT / "scripts/migrate-omp.sh"
UNIT = """[Unit]
Description=OMP agent status socket broker
After=graphical-session.target
ConditionPathExists=/old/plugin/scripts/broker.py

[Service]
Type=simple
ExecStart=/usr/bin/python3 "/old/plugin/scripts/broker.py" --socket "/old/state/omarchy-omp.sock"
Restart=on-failure
RestartSec=1

[Install]
WantedBy=default.target
"""


class ScriptIntegrationTest(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.temp = Path(self.directory.name)
        bin_dir = self.temp / "bin"
        bin_dir.mkdir()
        self.calls = self.temp / "calls"
        app = bin_dir / "herdr-app"
        app.write_text(
            '#!/bin/bash\nprintf "%s\\n" "${*:-launch}" >> "$CALLS"\n'
            'if [[ $# == 0 ]]; then\n'
            '  [[ "$MODE" == startup ]] && sleep 0.3\n'
            '  touch "$READY"\n'
            'elif [[ "$1" == ls ]]; then\n'
            '  [[ -f "$READY" ]] || { echo "app not ready" >&2; exit 1; }\n'
            '  if [[ "$MODE" == no-pane ]]; then echo \'{"spaces":[]}\'; else\n'
            '    printf \'{"spaces":[{"tabs":[{"terminals":[{"terminal":"%s","pane":"p1"}]}]}]}\\n\' "$ADDRESS"\n'
            '  fi\n'
            'elif [[ "$MODE" == failure ]]; then echo \'{"error":"cannot find pane for unknown terminal"}\' >&2; exit 1\n'
            'fi\n'
        )
        app.chmod(0o755)
        systemctl = bin_dir / "systemctl"
        systemctl.write_text('#!/bin/bash\nprintf "%s\\n" "$*" >> "$CALLS"\n')
        systemctl.chmod(0o755)
        self.env = os.environ | {
            "HOME": str(self.temp / "home"),
            "XDG_CONFIG_HOME": str(self.temp / "config"),
            "PI_CODING_AGENT_DIR": str(self.temp / "agent"),
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "CALLS": str(self.calls),
            "READY": str(self.temp / "ready"),
            "MODE": "success",
        }

    def run_jump(self, address: str, mode: str = "success") -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [str(JUMP), address], env=self.env | {"MODE": mode, "ADDRESS": address},
            capture_output=True, text=True,
        )

    def test_local_and_remote_terminal_addresses(self) -> None:
        for address in ("t7", "vps-1/t42", "machine/t1b"):
            with self.subTest(address=address):
                (self.temp / "ready").unlink(missing_ok=True)
                self.assertEqual(self.run_jump(address).returncode, 0)
        calls = self.calls.read_text().splitlines()
        for address in ("t7", "vps-1/t42", "machine/t1b"):
            self.assertIn(f"do agent.focus --terminal {address}", calls)
        self.assertEqual(calls.count("launch"), 3)
        self.assertGreaterEqual(calls.count("ls"), 3)

    def test_running_app_is_raised_before_jump(self) -> None:
        (self.temp / "ready").touch()
        self.assertEqual(self.run_jump("t1b").returncode, 0)
        calls = self.calls.read_text().splitlines()
        self.assertIn("launch", calls)
        self.assertIn("ls", calls)
        self.assertIn("do agent.focus --terminal t1b", calls)

    def test_closed_app_launches_and_waits_for_command_endpoint(self) -> None:
        self.assertEqual(self.run_jump("t3", "startup").returncode, 0)
        calls = self.calls.read_text().splitlines()
        self.assertIn("launch", calls)
        self.assertGreaterEqual(calls.count("ls"), 2)
        self.assertEqual(calls.count("do agent.focus --terminal t3"), 1)

    def test_unattached_agent_uses_peek(self) -> None:
        self.assertEqual(self.run_jump("remote/t9", "no-pane").returncode, 0)
        calls = self.calls.read_text().splitlines()
        self.assertIn("launch", calls)
        self.assertIn("ls", calls)
        self.assertIn("do terminal.peek --terminal remote/t9", calls)
        self.assertNotIn("do agent.focus --terminal remote/t9", calls)

    def test_other_errors_do_not_peek_and_invalid_addresses_are_rejected(self) -> None:
        self.assertNotEqual(self.run_jump("t3", "failure").returncode, 0)
        self.assertNotIn("terminal.peek", self.calls.read_text())
        self.calls.unlink()
        for address in ("t3;touch /tmp/unsafe", "../t4", "machine/t4/extra", "", "t-4"):
            with self.subTest(address=address):
                self.assertEqual(self.run_jump(address).returncode, 2)
        self.assertFalse(self.calls.exists())

    def test_migration_removes_only_shipped_unit_and_keeps_other_files(self) -> None:
        service = self.temp / "config/systemd/user/omp-agent-status-broker.service"
        service.parent.mkdir(parents=True)
        service.write_text(UNIT)
        extension = self.temp / "agent/extensions/com.github.hsanson.omp-agent-status.ts"
        extension.parent.mkdir(parents=True)
        extension.write_text("// customized OMP extension\n")
        socket = self.temp / "state/omarchy-omp.sock"
        socket.parent.mkdir()
        socket.write_text("user data")
        subprocess.run([str(MIGRATE), "--quiet"], env=self.env, check=True)
        self.assertFalse(service.exists())
        self.assertEqual(extension.read_text(), "// customized OMP extension\n")
        self.assertEqual(socket.read_text(), "user data")
        self.assertEqual(self.calls.read_text().splitlines(), [
            "--user disable --now omp-agent-status-broker.service", "--user daemon-reload",
        ])
        subprocess.run([str(MIGRATE), "--quiet"], env=self.env, check=True)
        self.assertEqual(self.calls.read_text().count("daemon-reload"), 1)

    def test_migration_removes_the_exact_shipped_extension(self) -> None:
        # The pre-migration revision retains the original source without shipping it again.
        legacy = subprocess.run(
            ["git", "show", "7b77228e0cfda4c80a77d95583518d3e20f791fd:omp-plugin/index.ts"],
            cwd=ROOT, capture_output=True, check=True,
        ).stdout
        extension = self.temp / "agent/extensions/com.github.hsanson.omp-agent-status.ts"
        extension.parent.mkdir(parents=True)
        extension.write_bytes(legacy)
        subprocess.run([str(MIGRATE), "--quiet"], env=self.env, check=True)
        self.assertFalse(extension.exists())

    def test_migration_preserves_custom_and_linked_units(self) -> None:
        service = self.temp / "config/systemd/user/omp-agent-status-broker.service"
        service.parent.mkdir(parents=True)
        service.write_text(UNIT + "# user modification\n")
        subprocess.run([str(MIGRATE), "--quiet"], env=self.env, check=True)
        self.assertTrue(service.exists())
        self.assertNotIn("daemon-reload", self.calls.read_text())
        service.unlink()
        original = self.temp / "custom-unit"
        original.write_text(UNIT)
        service.symlink_to(original)
        subprocess.run([str(MIGRATE), "--quiet"], env=self.env, check=True)
        self.assertTrue(service.is_symlink())
        self.assertTrue(original.exists())


if __name__ == "__main__":
    unittest.main()
