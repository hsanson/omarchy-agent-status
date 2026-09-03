from __future__ import annotations

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
INSTALLER = ROOT / "scripts/install-omp.sh"
FOCUS_HELPER = ROOT / "scripts/focus-agent.sh"


class ScriptIntegrationTest(unittest.TestCase):
    def test_installer_copies_extension_and_configures_custom_socket(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            temp = Path(directory)
            fake_bin = temp / "bin"
            fake_bin.mkdir()
            systemctl_log = temp / "systemctl.log"
            systemctl = fake_bin / "systemctl"
            systemctl.write_text(
                "#!/bin/bash\n"
                "printf '%s\\n' \"$*\" >> \"$SYSTEMCTL_LOG\"\n"
                "if [[ \"$*\" == *\" is-enabled \"* || \"$*\" == *\" is-active \"* ]]; then exit 1; fi\n"
                "exit 0\n"
            )
            systemctl.chmod(0o755)

            env = os.environ.copy()
            env.update(
                {
                    "HOME": str(temp / "home"),
                    "XDG_CONFIG_HOME": str(temp / "config"),
                    "XDG_STATE_HOME": str(temp / "state"),
                    "PI_CODING_AGENT_DIR": str(temp / "agent"),
                    "OMP_AGENT_STATUS_SOCKET": str(temp / "custom-state/agents.sock"),
                    "PATH": f"{fake_bin}:{env['PATH']}",
                    "SYSTEMCTL_LOG": str(systemctl_log),
                }
            )
            subprocess.run([str(INSTALLER), "--quiet"], check=True, env=env)

            installed_extension = temp / "agent/extensions/com.github.hsanson.omp-agent-status.ts"
            self.assertEqual(installed_extension.read_bytes(), (ROOT / "omp-plugin/index.ts").read_bytes())

            unit = (temp / "config/systemd/user/omp-agent-status-broker.service").read_text()
            self.assertIn(str(ROOT / "scripts/broker.py"), unit)
            self.assertIn(str(temp / "custom-state/agents.sock"), unit)
            self.assertNotIn("@PLUGIN_DIR@", unit)
            self.assertNotIn("@SOCKET_PATH@", unit)

            calls = systemctl_log.read_text()
            self.assertIn("--user daemon-reload", calls)
            self.assertIn("--user enable --now omp-agent-status-broker.service", calls)

    def test_focus_helper_matches_named_window_on_agent_ancestor(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            temp = Path(directory)
            fake_bin = temp / "bin"
            fake_bin.mkdir()
            hyprctl_log = temp / "hyprctl.log"
            terminal_pid = os.getppid()
            clients = [
                {
                    "address": "0xwrong",
                    "pid": terminal_pid,
                    "title": "π ⠸ Other agent",
                    "workspace": {"id": 9},
                },
                {
                    "address": "0xabc",
                    "pid": terminal_pid,
                    "title": "π ⠸ Target agent",
                    "workspace": {"id": 3},
                },
            ]
            hyprctl = fake_bin / "hyprctl"
            hyprctl.write_text(
                "#!/bin/bash\n"
                "if [[ \"${1:-}\" == clients ]]; then printf '%s\\n' \"$HYPR_CLIENTS\"; exit 0; fi\n"
                "printf '%s\\n' \"$*\" >> \"$HYPRCTL_LOG\"\n"
            )
            hyprctl.chmod(0o755)

            env = os.environ.copy()
            env.update(
                {
                    "PATH": f"{fake_bin}:{env['PATH']}",
                    "HYPR_CLIENTS": json.dumps(clients),
                    "HYPRCTL_LOG": str(hyprctl_log),
                }
            )
            subprocess.run(
                [str(FOCUS_HELPER), str(os.getpid()), "Target agent"],
                check=True,
                env=env,
            )

            calls = hyprctl_log.read_text().splitlines()
            self.assertEqual(
                calls,
                ['dispatch hl.dsp.focus({ window = "address:0xabc" })'],
            )


if __name__ == "__main__":
    unittest.main()
