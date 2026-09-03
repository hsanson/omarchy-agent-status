import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

Panel {
  id: root
  moduleName: "com.github.hsanson.omp-agent-status"
  ipcTarget: moduleName

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  property var agents: []
  property bool socketWanted: true
  readonly property string stateHome: Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")
  readonly property string socketPath: Quickshell.env("OMP_AGENT_STATUS_SOCKET") || (stateHome + "/omarchy-omp.sock")
  readonly property string pluginRoot: Quickshell.env("HOME") + "/.config/omarchy/plugins/" + moduleName
  readonly property bool soundEnabled: setting("soundEnabled", true) === true
  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property color barDim: Qt.darker(barForeground, 1.55)
  readonly property color success: Color.accent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property int visibleStateCount: count("idle") + count("running") + count("attention") + count("completed") > 0
                                           ? (count("idle") > 0 ? 1 : 0) + (count("running") > 0 ? 1 : 0)
                                             + (count("attention") > 0 ? 1 : 0) + (count("completed") > 0 ? 1 : 0)
                                           : 1

  function count(status) {
    var total = 0
    for (var i = 0; i < agents.length; i++) if (agents[i].status === status) total++
    return total
  }

  function summaryItems() {
    var result = []
    var idle = count("idle")
    var running = count("running")
    var attention = count("attention")
    var completed = count("completed")
    if (idle > 0) result.push({ status: "idle", count: idle, icon: "󰚩", color: barDim })
    if (running > 0) result.push({ status: "running", count: running, icon: "󰚩", color: barForeground })
    if (attention > 0) result.push({ status: "attention", count: attention, icon: "", color: urgent })
    if (completed > 0) result.push({ status: "completed", count: completed, icon: "", color: success })
    if (result.length === 0) result.push({ status: "empty", count: 0, icon: "󰚩", color: barDim })
    return result
  }

  function sortedAgents() {
    var rank = { attention: 0, running: 1, idle: 2, completed: 3 }
    return agents.slice().sort(function(a, b) {
      var left = rank[a.status] === undefined ? 9 : rank[a.status]
      var right = rank[b.status] === undefined ? 9 : rank[b.status]
      if (left !== right) return left - right
      return Number(b.updatedAt || 0) - Number(a.updatedAt || 0)
    })
  }

  function statusLabel(agent) {
    if (agent.state) return String(agent.state)
    if (agent.status === "attention") return "Needs attention"
    if (agent.status === "running") return "Running"
    if (agent.status === "completed") return "Completed"
    return "Idle"
  }

  function statusColor(status) {
    if (status === "attention") return urgent
    if (status === "completed") return success
    if (status === "running") return foreground
    return dim
  }

  function compactNumber(value) {
    var amount = Number(value || 0)
    if (amount >= 1000000) return (amount / 1000000).toFixed(1) + "M"
    if (amount >= 1000) return (amount / 1000).toFixed(1) + "k"
    return String(amount)
  }

  function tokenText(agent) {
    var tokens = agent.tokens || {}
    var parts = []
    if (Number(tokens.context || 0) > 0) {
      var context = compactNumber(tokens.context)
      if (Number(tokens.contextWindow || 0) > 0) context += "/" + compactNumber(tokens.contextWindow)
      parts.push("context " + context)
    }
    if (Number(tokens.input || 0) > 0) parts.push("in " + compactNumber(tokens.input))
    if (Number(tokens.output || 0) > 0) parts.push("out " + compactNumber(tokens.output))
    return parts.join("  ·  ")
  }

  function replaceAgent(agent) {
    if (!agent || !agent.id) return
    var next = []
    var replaced = false
    for (var i = 0; i < agents.length; i++) {
      if (agents[i].id === agent.id) {
        next.push(agent)
        replaced = true
      } else {
        next.push(agents[i])
      }
    }
    if (!replaced) next.push(agent)
    agents = next
  }

  function removeAgent(id) {
    var next = []
    for (var i = 0; i < agents.length; i++) if (agents[i].id !== id) next.push(agents[i])
    agents = next
  }

  function handleSocketLine(line) {
    var message
    try {
      message = JSON.parse(String(line))
    } catch (error) {
      console.warn("OMP agent status ignored malformed socket data:", error)
      return
    }

    if (message.kind === "snapshot") {
      agents = message.agents instanceof Array ? message.agents : []
      return
    }
    if (message.kind !== "event") return
    if (message.removed) removeAgent(message.removed)
    else if (message.agent) replaceAgent(message.agent)

    if (soundEnabled && message.notify === "attention") playSound("/usr/share/sounds/freedesktop/stereo/message-new-instant.oga")
    else if (soundEnabled && message.notify === "complete") playSound("/usr/share/sounds/freedesktop/stereo/complete.oga")
  }

  function playSound(path) {
    Quickshell.execDetached(["canberra-gtk-play", "-f", path])
  }

  function persistSound(enabled) {
    if (!bar || !bar.shell || typeof bar.shell.updateEntryInline !== "function") return
    var entry = { id: moduleName }
    for (var key in settings) if (key !== "id") entry[key] = settings[key]
    entry.soundEnabled = enabled
    bar.shell.updateEntryInline(moduleName, entry)
  }

  function focusAgent(agent) {
    if (!agent || !agent.pid) return
    Quickshell.execDetached([pluginRoot + "/scripts/focus-agent.sh", String(agent.pid), String(agent.name || "")])
    close()
  }

  onOpenedChanged: if (opened) Qt.callLater(function() { keyCatcher.forceActiveFocus() })

  Process {
    id: bootstrapProcess
    command: ["bash", root.pluginRoot + "/scripts/install-omp.sh", "--quiet"]
    running: true
  }

  Socket {
    id: eventSocket
    path: root.socketPath
    connected: root.socketWanted

    onConnectionStateChanged: {
      if (connected) {
        write(JSON.stringify({ kind: "subscribe", client: root.moduleName }) + "\n")
        flush()
      } else if (root.socketWanted) {
        root.socketWanted = false
        reconnectTimer.restart()
      }
    }
    onError: function(_error) {
      root.socketWanted = false
      reconnectTimer.restart()
    }

    parser: SplitParser {
      splitMarker: "\n"
      onRead: function(line) { root.handleSocketLine(line) }
    }
  }

  Timer {
    id: reconnectTimer
    interval: 1000
    repeat: false
    onTriggered: root.socketWanted = true
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    slotSize: Math.max(Style.bar.iconSlot, Style.space(22) * root.visibleStateCount + Style.space(4))
    tooltipText: ""

    iconComponent: Component {
      Row {
        anchors.centerIn: parent
        spacing: Style.space(5)

        Repeater {
          model: root.summaryItems()

          Row {
            required property var modelData
            spacing: Style.space(2)

            Text {
              id: statusIcon
              anchors.verticalCenter: parent.verticalCenter
              text: modelData.icon
              color: modelData.color
              font.family: root.fontFamily
              font.pixelSize: Style.bar.iconFont

              SequentialAnimation on opacity {
                running: modelData.status === "running"
                loops: Animation.Infinite
                NumberAnimation { from: 1.0; to: 0.35; duration: 550; easing.type: Easing.InOutSine }
                NumberAnimation { from: 0.35; to: 1.0; duration: 550; easing.type: Easing.InOutSine }
              }
            }

            Text {
              visible: modelData.status !== "empty"
              anchors.verticalCenter: parent.verticalCenter
              text: modelData.count
              color: modelData.color
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.weight: Font.DemiBold
            }
          }
        }
      }
    }

    onPressed: function(buttonCode) {
      if (buttonCode === Qt.LeftButton) root.toggle()
    }
  }

  KeyboardPanel {
    id: popup
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: popup.fittedContentWidth(Style.space(430))
    contentHeight: popup.fittedContentHeight(contentColumn.implicitHeight, Style.space(580))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: contentColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: contentColumn
          width: flick.width
          spacing: Style.space(12)

          RowLayout {
            width: parent.width
            spacing: Style.space(10)

            Text {
              text: "󰚩"
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }

            ColumnLayout {
              Layout.fillWidth: true
              spacing: 0

              Text {
                text: "OMP agents"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.weight: Font.DemiBold
              }
              Text {
                text: root.agents.length === 0 ? "No active sessions" : root.agents.length + (root.agents.length === 1 ? " session" : " sessions")
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
            }

            ColumnLayout {
              spacing: Style.space(2)
              Text {
                Layout.alignment: Qt.AlignHCenter
                text: "Sound"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
              ToggleSwitch {
                Layout.alignment: Qt.AlignHCenter
                checked: root.soundEnabled
                foreground: root.foreground
                onToggled: root.persistSound(!root.soundEnabled)
              }
            }
          }

          PanelSeparator {
            width: parent.width
            foreground: root.foreground
          }

          Text {
            visible: root.agents.length === 0
            width: parent.width
            text: "Start OMP in any terminal to see it here."
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
          }

          Repeater {
            model: root.sortedAgents()

            Rectangle {
              required property var modelData
              width: contentColumn.width
              implicitHeight: agentContent.implicitHeight + Style.space(20)
              radius: Math.max(Style.space(3), Style.cornerRadius)
              color: agentMouse.containsMouse ? (root.bar ? Style.hoverFillFor(root.bar.foreground, Color.accent) : Qt.rgba(1, 1, 1, 0.08)) : "transparent"

              Column {
                id: agentContent
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.margins: Style.space(10)
                spacing: Style.space(4)

                RowLayout {
                  width: parent.width
                  spacing: Style.space(8)

                  Rectangle {
                    Layout.alignment: Qt.AlignVCenter
                    width: Style.space(8)
                    height: width
                    radius: width / 2
                    color: root.statusColor(modelData.status)

                    SequentialAnimation on opacity {
                      running: modelData.status === "running"
                      loops: Animation.Infinite
                      NumberAnimation { from: 1.0; to: 0.3; duration: 550 }
                      NumberAnimation { from: 0.3; to: 1.0; duration: 550 }
                    }
                  }

                  Text {
                    Layout.fillWidth: true
                    text: modelData.name || modelData.id
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                  }

                  Text {
                    text: root.statusLabel(modelData)
                    color: root.statusColor(modelData.status)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.weight: Font.DemiBold
                  }
                }

                Text {
                  width: parent.width
                  visible: String(modelData.prompt || "") !== ""
                  text: String(modelData.prompt || "")
                  color: root.foreground
                  opacity: 0.86
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  maximumLineCount: 2
                  elide: Text.ElideRight
                  wrapMode: Text.Wrap
                }

                Text {
                  width: parent.width
                  visible: String(modelData.tool || "") !== ""
                  text: "Tool  " + String(modelData.tool || "")
                        + ((modelData.recentTools instanceof Array && modelData.recentTools.length > 1)
                           ? "  ·  recent " + modelData.recentTools.slice(1).join(", ") : "")
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }

                Text {
                  width: parent.width
                  visible: root.tokenText(modelData) !== ""
                  text: root.tokenText(modelData)
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }

                Text {
                  width: parent.width
                  text: String(modelData.cwd || "")
                  color: root.dim
                  opacity: 0.8
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideMiddle
                }
              }

              MouseArea {
                id: agentMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.focusAgent(modelData)
              }

              PanelToolTip {
                visible: agentMouse.containsMouse
                text: "Focus this agent's terminal"
                fontFamily: root.fontFamily
              }
            }
          }
        }
      }
    }
  }
}
