#!/bin/bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
shell_dir=${OMARCHY_SHELL_DIR:-/usr/share/omarchy/shell}
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/Ui" "$tmp/bin" "$tmp/runtime" "$tmp/home/.config/omarchy/plugins/com.github.hsanson.omp-agent-status/scripts"
ln -s "$shell_dir/Commons" "$tmp/Commons"
ln -s "$root/Panel.qml" "$tmp/AgentPanel.qml"
ln -s "$root/HerdrState.js" "$tmp/HerdrState.js"
for file in "$shell_dir"/Ui/*; do
  [[ ${file##*/} == KeyboardPanel.qml ]] || ln -s "$file" "$tmp/Ui/"
done
# A layer-shell popup cannot render offscreen; the test exercises the bar only.
cat > "$tmp/Ui/KeyboardPanel.qml" <<'QML'
import QtQuick
Item {
  property Item anchorItem: null
  property var owner: null
  property var bar: null
  property bool open: false
  property Item focusTarget: null
  property int contentWidth: 0
  property int contentHeight: 0
  function fittedContentWidth(size) { return size }
  function fittedContentHeight(size, maximum) { return size }
}
QML
cat > "$tmp/bin/hc" <<'SH'
#!/bin/sh
if [ "$1" = events ]; then
  printf '%s\n' '{"seq":0,"terminals":[]}'
  sleep 2
else
  printf '%s\n' '{"machines":[]}'
fi
SH
chmod +x "$tmp/bin/hc"
printf '#!/bin/sh\nexit 0\n' > "$tmp/home/.config/omarchy/plugins/com.github.hsanson.omp-agent-status/scripts/migrate-omp.sh"
cat > "$tmp/shell.qml" <<'QML'
import QtQuick
import Quickshell
import qs.Commons
import qs.Ui
import "." as Plugin

ShellRoot {
  id: root
  function find(item, match) {
    if (match(item)) return item
    for (var i = 0; i < item.children.length; i++) {
      var child = find(item.children[i], match)
      if (child) return child
    }
    return null
  }
  QtObject {
    id: testBar
    property bool vertical: false
    property int barSize: Style.bar.sizeHorizontal
    property string fontFamily: Style.font.family
    property color foreground: "white"
    property color barForeground: "white"
    property color urgent: "red"
    property bool foregroundAnimationEnabled: false
    property string position: "top"
    function registerClickTarget(item) {}
    function unregisterClickTarget(item) {}
    function hideTooltip(item) {}
    function showTooltip(item, text) {}
  }
  FloatingWindow {
    visible: true
    implicitWidth: 220
    implicitHeight: 70
    color: "black"
    Plugin.AgentPanel {
      id: panel
      bar: testBar
      width: implicitWidth
      height: implicitHeight
    }
  }
  function selected(states) {
    panel.agents = states.map(function(status, i) { return {id: "t" + i, status: status} })
    return panel.barStatus.status
  }
  property bool prioritiesPass: false
  Timer {
    running: true
    interval: 250
    onTriggered: {
      var states = [
        selected(["attention", "completed", "running", "idle"]),
        selected(["completed", "running", "idle"]),
        selected(["running", "idle", "idle"]),
        selected(["unknown", "idle"]),
        selected(["unknown"]),
        selected(["idle", "idle"]),
        selected([])
      ].join(",")
      panel.agents = [
        {id: "t1", status: "attention"}, {id: "t2", status: "completed"},
        {id: "t3", status: "running"}, {id: "t4", status: "idle"},
        {id: "t5", status: "unknown"}
      ]
      var rows = panel.sortedAgents().map(function(item) { return item.status }).join(",")
      var button = root.find(panel, function(item) { return "componentPaintedWidth" in item })
      var waiting = button && root.find(button, function(item) { return item instanceof Text && item.text === "" })
      var painted = button && Math.max(button.componentPaintedWidth, button.componentPaintedHeight)
      prioritiesPass = states === "attention,completed,running,unknown,unknown,idle,idle"
        && rows === "attention,completed,running,idle,unknown"
        && waiting && button.implicitWidth === Style.bar.iconSlot
        && Math.abs(painted - Style.bar.iconSize) < 0.5
        && !root.find(button, function(item) { return item instanceof Text && /^[0-9]+$/.test(item.text) })
      console.log("CHECK states=" + states + " rows=" + rows + " painted=" + painted + "px slot=" + button.implicitWidth)
      selected(["running"])
      blinkTimer.start()
    }
  }
  Timer {
    id: blinkTimer
    interval: 300
    onTriggered: {
      var button = root.find(panel, function(item) { return "componentPaintedWidth" in item })
      var glyph = root.find(button, function(item) { return item instanceof Text && item.text === "󰚩" })
      var blinked = glyph && glyph.opacity < 0.98
      selected(["idle"])
      var reset = glyph && glyph.opacity === 1
      console.log("CHECK runningBlink=" + blinked + " idleReset=" + reset)
      console.log(prioritiesPass && blinked && reset ? "RESULT pass" : "RESULT fail: priority, size, or blink")
      Qt.quit()
    }
  }
}
QML
output=$(env -u WAYLAND_DISPLAY QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software \
  HOME="$tmp/home" XDG_RUNTIME_DIR="$tmp/runtime" PATH="$tmp/bin:$PATH" \
  timeout 10s quickshell -p "$tmp" --no-color 2>&1) || {
  printf '%s\n' "$output" >&2
  exit 1
}
printf '%s\n' "$output" | grep -E 'CHECK states|CHECK runningBlink|RESULT '
[[ $output == *'RESULT pass'* ]]
