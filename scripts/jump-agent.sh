#!/bin/bash
set -euo pipefail

address="${1:-}"
if (( $# != 1 )) || [[ ! "$address" =~ ^([A-Za-z0-9][A-Za-z0-9_.-]*/)?t[0-9a-z]+$ ]]; then
  echo "Usage: $0 <tN|machine/tN>" >&2
  exit 2
fi

# A bare launch opens or raises the app; `do` only sends a command.
herdr-app >/dev/null 2>&1 &

for attempt in {1..50}; do
  if listing="$(herdr-app ls 2>/dev/null)"; then
    break
  fi
  if (( attempt == 50 )); then
    echo "Herdr App did not become ready" >&2
    exit 1
  fi
  sleep 0.2
done

if ! action="$(jq -er --arg address "$address" '
  if any(.spaces[].tabs[].terminals[]; .terminal == $address and .pane != null)
  then "agent.focus" else "terminal.peek" end
' <<<"$listing")"; then
  echo "Invalid Herdr App terminal list" >&2
  exit 1
fi
exec herdr-app do "$action" --terminal "$address"
