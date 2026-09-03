#!/bin/bash
set -euo pipefail

quiet=0
if [[ "${1:-}" == "--quiet" ]]; then
  quiet=1
elif [[ $# -gt 0 ]]; then
  echo "Usage: $0 [--quiet]" >&2
  exit 2
fi

plugin_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
agent_dir="${PI_CODING_AGENT_DIR:-$HOME/.omp/agent}"
extension_dir="$agent_dir/extensions"
extension_target="$extension_dir/com.github.hsanson.omp-agent-status.ts"
service_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
service_target="$service_dir/omp-agent-status-broker.service"
state_dir="${XDG_STATE_HOME:-$HOME/.local/state}"
socket_path="${OMP_AGENT_STATUS_SOCKET:-$state_dir/omarchy-omp.sock}"
socket_dir="$(dirname -- "$socket_path")"
changed=0

mkdir -p "$extension_dir" "$service_dir" "$socket_dir"

if [[ ! -f "$extension_target" ]] || ! cmp -s "$plugin_dir/omp-plugin/index.ts" "$extension_target"; then
  install -m 0644 "$plugin_dir/omp-plugin/index.ts" "$extension_target"
  changed=1
fi

rendered="$(mktemp)"
trap 'rm -f "$rendered"' EXIT
escape_sed_replacement() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//&/\\&}"
  value="${value//|/\\|}"
  printf '%s' "$value"
}
escaped_plugin_dir="$(escape_sed_replacement "$plugin_dir")"
escaped_socket_path="$(escape_sed_replacement "$socket_path")"
sed \
  -e "s|@PLUGIN_DIR@|$escaped_plugin_dir|g" \
  -e "s|@SOCKET_PATH@|$escaped_socket_path|g" \
  "$plugin_dir/systemd/omp-agent-status-broker.service" > "$rendered"
if [[ ! -f "$service_target" ]] || ! cmp -s "$rendered" "$service_target"; then
  install -m 0644 "$rendered" "$service_target"
  changed=1
fi

if (( changed )); then
  systemctl --user daemon-reload
fi
if ! systemctl --user is-enabled --quiet omp-agent-status-broker.service; then
  systemctl --user enable --now omp-agent-status-broker.service >/dev/null
elif ! systemctl --user is-active --quiet omp-agent-status-broker.service; then
  systemctl --user start omp-agent-status-broker.service
elif (( changed )); then
  systemctl --user restart omp-agent-status-broker.service
fi

if (( ! quiet )); then
  echo "Installed OMP extension: $extension_target"
  echo "Started socket broker: $service_target"
  echo "New OMP sessions will report to $socket_path"
fi
