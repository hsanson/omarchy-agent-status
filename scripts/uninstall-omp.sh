#!/bin/bash
set -euo pipefail

agent_dir="${PI_CODING_AGENT_DIR:-$HOME/.omp/agent}"
service_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
extension_target="$agent_dir/extensions/com.github.hsanson.omp-agent-status.ts"
service_target="$service_dir/omp-agent-status-broker.service"

systemctl --user disable --now omp-agent-status-broker.service >/dev/null 2>&1 || true
rm -f "$extension_target" "$service_target"
systemctl --user daemon-reload

echo "Removed the OMP agent-status extension and socket broker."
