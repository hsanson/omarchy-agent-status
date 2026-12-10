#!/bin/bash
set -euo pipefail

if (( $# > 1 )) || { (( $# == 1 )) && [[ "$1" != "--quiet" ]]; }; then
  echo "Usage: $0 [--quiet]" >&2
  exit 2
fi

unit=omp-agent-status-broker.service
systemctl --user disable --now "$unit" >/dev/null 2>&1 || true

python3 - "${PI_CODING_AGENT_DIR:-$HOME/.omp/agent}/extensions/com.github.hsanson.omp-agent-status.ts" \
  "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$unit" "${1:-}" <<'PY'
import hashlib
import re
import subprocess
import sys
from pathlib import Path

extension, service = map(Path, sys.argv[1:3])
quiet = sys.argv[3] == "--quiet"
legacy_extension = "c48fcb08061dd4f2f553ca25552c50d7566d65cd9913b6f654a5b64f5becb6f4"
# Match exactly the unit rendered by the former installer, with its two substituted paths.
legacy_unit = re.compile(
    rb'\[Unit\]\nDescription=OMP agent status socket broker\n'
    rb'After=graphical-session\.target\nConditionPathExists=(?P<plugin>[^\n]+)'
    rb'/scripts/broker\.py\n\n\[Service\]\nType=simple\n'
    rb'ExecStart=/usr/bin/python3 "(?P=plugin)/scripts/broker\.py" --socket "[^"\n]+"\n'
    rb'Restart=on-failure\nRestartSec=1\n\n\[Install\]\nWantedBy=default\.target\n'
)


def shipped_file(path, matches):
    return path.is_file() and not path.is_symlink() and matches(path.read_bytes())


if shipped_file(extension, lambda data: hashlib.sha256(data).hexdigest() == legacy_extension):
    extension.unlink()
    if not quiet:
        print(f"Removed legacy extension: {extension}")

if shipped_file(service, lambda data: legacy_unit.fullmatch(data) is not None):
    service.unlink()
    subprocess.run(["systemctl", "--user", "daemon-reload"], check=True)
    if not quiet:
        print(f"Removed legacy broker unit: {service}")
PY
