#!/bin/bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
shell_dir=${OMARCHY_SHELL_DIR:-/usr/share/omarchy/shell}
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir "$tmp/Ui" "$tmp/bin" "$tmp/runtime"
ln -s "$shell_dir/Commons" "$tmp/Commons"
ln -s "$root/Panel.qml" "$tmp/AgentPanel.qml"
for file in "$shell_dir"/Ui/*; do
  [[ ${file##*/} == KeyboardPanel.qml ]] || ln -s "$file" "$tmp/Ui/"
done
# This check only renders the bar; avoid creating a layer-shell popup offscreen.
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
# Panel startup runs the Herdr adapter; do not touch real sessions in this test.
cat > "$tmp/bin/python3" <<'SH'
#!/bin/sh
printf '%s\n' '{"ok":true,"agents":[]}'
SH
chmod +x "$tmp/bin/python3"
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
  TextMetrics {
    id: glyphMetrics
  }
  Timer {
    running: true
    interval: 180
    onTriggered: {
      panel.agents = [{status: "working"}, {status: "blocked"}, {status: "done"}]
      var button = root.find(panel, function(item) { return "tooltipText" in item && "fixedWidth" in item })
      var glyph = button && root.find(button, function(item) { return item instanceof Text && item.text === "󰚩" })
      if (!glyph || panel.visibleStateCount !== 3) {
        console.log("RESULT fail: multi-state button did not render")
      } else {
        glyphMetrics.font = glyph.font
        glyphMetrics.text = glyph.text
        var ink = glyphMetrics.tightBoundingRect
        var rendered = glyph.mapToItem(button, ink.x, glyph.baselineOffset + ink.y, ink.width, ink.height)
        var size = Math.max(rendered.width, rendered.height)
        console.log("CHECK bar glyph ink: " + size + "px (target " + Style.bar.iconSize + "px)")
        console.log(size >= Style.bar.iconSize * 0.9 ? "RESULT pass" : "RESULT fail: glyph ink too small")
      }
      Qt.quit()
    }
  }
}
QML
output=$(env -u WAYLAND_DISPLAY QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software \
  XDG_RUNTIME_DIR="$tmp/runtime" PATH="$tmp/bin:$PATH" \
  timeout 10s quickshell -p "$tmp" --no-color 2>&1) || {
  printf '%s\n' "$output" >&2
  exit 1
}
printf '%s\n' "$output" | grep -E 'CHECK bar glyph|RESULT '
[[ $output == *'RESULT pass'* ]]
