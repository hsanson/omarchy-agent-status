#!/bin/bash
set -euo pipefail

pid="${1:-}"
[[ "$pid" =~ ^[0-9]+$ ]] || exit 2
command -v hyprctl >/dev/null 2>&1 || exit 3
command -v jq >/dev/null 2>&1 || exit 3

clients="$(hyprctl clients -j)"
current="$pid"

while [[ "$current" =~ ^[0-9]+$ ]] && (( current > 1 )); do
  address="$(jq -r --argjson pid "$current" '.[] | select(.pid == $pid) | .address' <<<"$clients" | sed -n '1p')"
  if [[ -n "$address" && "$address" != "null" ]]; then
    workspace="$(jq -r --arg address "$address" '.[] | select(.address == $address) | .workspace.id' <<<"$clients" | sed -n '1p')"
    if [[ "$workspace" =~ ^[0-9]+$ ]] && (( workspace > 0 )); then
      hyprctl dispatch workspace "$workspace" >/dev/null
    fi
    hyprctl dispatch focuswindow "address:$address" >/dev/null
    exit 0
  fi

  parent=""
  if [[ -r "/proc/$current/status" ]]; then
    while read -r key value _rest; do
      if [[ "$key" == "PPid:" ]]; then
        parent="$value"
        break
      fi
    done < "/proc/$current/status"
  fi
  [[ "$parent" =~ ^[0-9]+$ ]] || break
  current="$parent"
done

exit 4
