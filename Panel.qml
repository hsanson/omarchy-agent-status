import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "HerdrState.js" as Herdr

Panel {
  id: root
  moduleName: "com.github.hsanson.omp-agent-status"
  ipcTarget: moduleName

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  property var coreState: Herdr.empty()
  property var agents: []
  property var machines: []
  property bool streamWanted: true
  readonly property bool coreOnline: coreState.ready
  readonly property var offlineMachines: Herdr.unavailable(machines, coreOnline)
  readonly property string pluginRoot: Quickshell.env("HOME") + "/.config/omarchy/plugins/" + moduleName
  readonly property bool soundEnabled: setting("soundEnabled", true) === true
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property color barDim: Qt.darker(barForeground, 1.55)
  readonly property color success: Commons.Color.accent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  function count(status) {
    var total = 0
    for (var i = 0; i < agents.length; i++) if (agents[i].status === status) total++
    return total
  }

  function summaryItem() {
    if (count("attention")) return { status: "attention", icon: "", color: urgent }
    if (count("completed")) return { status: "completed", icon: "", color: success }
    if (count("running")) return { status: "running", icon: "󰚩", color: barForeground }
    if (count("unknown")) return { status: "unknown", icon: "?", color: barDim }
    return { status: "idle", icon: "󰚩", color: barDim }
  }

  readonly property var barStatus: summaryItem()

  function sortedAgents() {
    var rank = { attention: 0, completed: 1, running: 2, idle: 3, unknown: 4 }
    return agents.slice().sort(function(a, b) {
      var left = rank[a.status] === undefined ? 9 : rank[a.status]
      var right = rank[b.status] === undefined ? 9 : rank[b.status]
      if (left !== right) return left - right
      return Number(b.updatedAt || 0) - Number(a.updatedAt || 0)
    })
  }

  function statusLabel(agent) {
    if (agent.state === "blocked") return "Needs attention"
    if (agent.state === "error") return "Error"
    if (agent.status === "running") return "Running"
    if (agent.status === "completed") return "Completed"
    if (agent.status === "idle") return "Idle"
    return agent.state
  }

  function statusColor(status) {
    if (status === "attention") return urgent
    if (status === "completed") return success
    if (status === "running") return foreground
    return dim
  }

  function updateAgents() {
    agents = Herdr.visible(coreState, machines)
  }

  function handleEvent(line) {
    try {
      var previous = coreState
      var next = Herdr.step(previous, JSON.parse(String(line)), machines)
      if (next === previous) return
      coreState = next
      if (next.terminals !== previous.terminals) updateAgents()
      if (soundEnabled && next.notify === "attention") playSound("/usr/share/sounds/freedesktop/stereo/message-new-instant.oga")
      else if (soundEnabled && next.notify === "completed") playSound("/usr/share/sounds/freedesktop/stereo/complete.oga")
    } catch (error) {
      console.warn("Herdr agent status ignored malformed event:", error)
    }
  }

  function handleMachines(text) {
    try {
      var response = JSON.parse(String(text))
      if (!(response.machines instanceof Array)) return
      machines = response.machines.filter(function(machine) { return machine && machine.temporary !== true })
      updateAgents()
    } catch (error) {
      console.warn("Herdr agent status ignored malformed machine list:", error)
    }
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
    if (!agent || !agent.id) return
    Quickshell.execDetached([pluginRoot + "/scripts/jump-agent.sh", String(agent.id)])
    close()
  }

  onOpenedChanged: if (opened) Qt.callLater(function() { keyCatcher.forceActiveFocus() })

  Process {
    command: ["bash", root.pluginRoot + "/scripts/migrate-omp.sh", "--quiet"]
    running: true
  }

  Process {
    id: eventProcess
    command: ["hc", "events", "--json"]
    running: root.streamWanted
    stdout: SplitParser {
      splitMarker: "\n"
      onRead: function(line) { root.handleEvent(line) }
    }
    onExited: {
      root.coreState = Herdr.empty()
      root.updateAgents()
      root.streamWanted = false
      reconnectTimer.restart()
    }
  }

  Timer {
    id: reconnectTimer
    interval: 1000
    repeat: false
    onTriggered: root.streamWanted = true
  }

  Process {
    id: machineProcess
    command: ["hc", "machine", "ls", "--json"]
    stdout: StdioCollector { id: machineOutput; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode === 0) root.handleMachines(machineOutput.text)
    }
  }

  Timer {
    interval: 15000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: if (!machineProcess.running) machineProcess.running = true
  }
  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    tooltipText: ""

    iconComponent: Component {
      Text {
        id: statusGlyph
        textFormat: Text.PlainText
        text: root.barStatus.icon
        color: root.barStatus.color
        font.family: root.fontFamily
        font.pixelSize: Style.bar.iconFont

        SequentialAnimation on opacity {
          running: root.barStatus.status === "running"
          loops: Animation.Infinite
          onRunningChanged: if (!running) statusGlyph.opacity = 1
          NumberAnimation { from: 1.0; to: 0.35; duration: Style.duration(550); easing.type: Easing.InOutSine }
          NumberAnimation { from: 0.35; to: 1.0; duration: Style.duration(550); easing.type: Easing.InOutSine }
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
                text: "Herdr agents"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.weight: Font.DemiBold
              }
              Text {
                text: !root.coreOnline ? "Waiting for herdr-core" : root.agents.length === 0 ? "No reporting agents" : root.agents.length + (root.agents.length === 1 ? " agent" : " agents")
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
            visible: root.coreOnline && root.agents.length === 0
            width: parent.width
            text: "Start an agent that reports status to Herdr to see it here."
            textFormat: Text.PlainText
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
          }

          Repeater {
            model: root.offlineMachines
            Text {
              required property var modelData
              width: contentColumn.width
              text: modelData.name + " · " + modelData.state
              textFormat: Text.PlainText
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
            }
          }

          Repeater {
            model: root.sortedAgents()

            Rectangle {
              required property var modelData
              width: contentColumn.width
              implicitHeight: agentContent.implicitHeight + Style.space(20)
              radius: Math.max(Style.space(3), Style.cornerRadius)
              color: agentMouse.containsMouse ? (root.bar ? Style.hoverFillFor(root.bar.foreground, Commons.Color.accent) : Qt.rgba(1, 1, 1, 0.08)) : "transparent"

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
                      NumberAnimation { from: 1.0; to: 0.3; duration: Style.duration(550) }
                      NumberAnimation { from: 0.3; to: 1.0; duration: Style.duration(550) }
                    }
                  }

                  Text {
                    Layout.fillWidth: true
                    text: modelData.name || modelData.id
                    textFormat: Text.PlainText
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                  }

                  Text {
                    text: root.statusLabel(modelData)
                    textFormat: Text.PlainText
                    color: root.statusColor(modelData.status)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.weight: Font.DemiBold
                  }
                }

                Text {
                  width: parent.width
                  visible: modelData.detail !== ""
                  text: modelData.detail
                  textFormat: Text.PlainText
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
                  text: modelData.host + " · " + modelData.id.slice(modelData.id.lastIndexOf("/") + 1) + (modelData.cwd ? " · " + modelData.cwd : "")
                  textFormat: Text.PlainText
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
                text: "Open this agent in Herdr"
                fontFamily: root.fontFamily
              }
            }
          }
        }
      }
    }
  }
}
