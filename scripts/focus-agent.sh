#!/bin/bash
set -euo pipefail

pid="${1:-}"
name="${2:-}"
[[ "$pid" =~ ^[0-9]+$ ]] || exit 2
command -v hyprctl >/dev/null 2>&1 || exit 3
command -v jq >/dev/null 2>&1 || exit 3

clients="$(hyprctl clients -j)"
current="$pid"

while [[ "$current" =~ ^[0-9]+$ ]] && (( current > 1 )); do
  address="$(
    jq -r --argjson pid "$current" --arg name "$name" '
      [.[] | select(.pid == $pid)] as $matches
      | if ($matches | length) == 1 then
          $matches[0].address
        elif $name != "" then
          ($matches[] | select((.title // "") | contains($name)) | .address)
        else
          empty
        end
    ' <<<"$clients" | sed -n '1p'
  )"
  if [[ "$address" =~ ^0x[0-9A-Fa-f]+$ ]]; then
    hyprctl dispatch "hl.dsp.focus({ window = \"address:$address\" })" >/dev/null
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
