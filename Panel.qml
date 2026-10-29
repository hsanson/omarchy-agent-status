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
  property bool loaded: false
  property bool herdrAvailable: false
  property bool herdrInactive: false
  property int failedSessions: 0
  property string errorText: ""
  property string focusError: ""
  property string pendingId: ""
  readonly property string adapter: Qt.resolvedUrl("scripts/herdr_agents.py").toString().replace(/^file:\/\//, "")
  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property color barDim: Qt.darker(barForeground, 1.55)
  readonly property color success: Color.accent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property int visibleStateCount: summaryItems().length

  function count(status) {
    var total = 0
    for (var i = 0; i < agents.length; i++) if (agents[i].status === status) total++
    return total
  }

  function summaryItems() {
    var result = []
    var idle = count("idle")
    var working = count("working")
    var blocked = count("blocked")
    var done = count("done")
    var unknown = count("unknown")
    if (idle > 0) result.push({ status: "idle", count: idle, icon: "󰚩", color: barDim })
    if (working > 0) result.push({ status: "working", count: working, icon: "󰚩", color: barForeground })
    if (blocked > 0) result.push({ status: "blocked", count: blocked, icon: "", color: urgent })
    if (done > 0) result.push({ status: "done", count: done, icon: "", color: success })
    if (unknown > 0) result.push({ status: "unknown", count: unknown, icon: "?", color: barDim })
    if (result.length === 0) result.push({ status: "empty", count: 0, icon: "󰚩", color: barDim })
    return result
  }

  function statusLabel(agent) {
    if (agent.state) return String(agent.state)
    if (agent.status === "working") return "Working"
    if (agent.status === "blocked") return "Blocked"
    if (agent.status === "done") return "Done"
    if (agent.status === "unknown") return "Unknown"
    return "Idle"
  }

  function statusColor(status) {
    if (status === "blocked") return urgent
    if (status === "done") return success
    if (status === "working") return foreground
    return dim
  }

  function tokenText(agent) {
    var tokens = agent.tokens || {}
    var keys = Object.keys(tokens).sort()
    var parts = []
    for (var i = 0; i < keys.length; i++) parts.push(keys[i] + " " + String(tokens[keys[i]]))
    return parts.join("  ·  ")
  }

  function subtitle() {
    if (!loaded) return "Loading agents…"
    if (!herdrAvailable) return errorText || "Herdr unavailable"
    if (herdrInactive) return "Herdr inactive"
    var text = agents.length + (agents.length === 1 ? " agent" : " agents")
    if (failedSessions > 0) text += "  ·  " + failedSessions + (failedSessions === 1 ? " session unavailable" : " sessions unavailable")
    return text
  }

  function emptyText() {
    if (!loaded) return "Loading Herdr agents…"
    if (!herdrAvailable) return "Herdr is unavailable."
    if (herdrInactive) return "Start Herdr to monitor its agents."
    return "No active agents."
  }

  function applyPayload(text) {
    try {
      var data = JSON.parse(text)
      loaded = true
      herdrAvailable = data.ok === true
      herdrInactive = data.inactive === true
      failedSessions = Number(data.failedSessions || 0)
      errorText = String(data.error || "")
      agents = data.agents instanceof Array ? data.agents : []
    } catch (error) {
      loaded = true
      herdrAvailable = false
      herdrInactive = false
      failedSessions = 0
      agents = []
      errorText = "Unexpected output from Herdr adapter"
    }
  }

  function refresh() {
    if (listProcess.running) return
    listProcess.command = ["python3", adapter, "list"]
    listProcess.running = true
  }

  function validSession(session) {
    return /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(String(session))
  }

  function validPane(pane) {
    return /^[A-Za-z0-9_-]{1,32}:[A-Za-z0-9_-]{1,32}$/.test(String(pane))
  }

  function focusAgent(agent) {
    if (!agent || actionProcess.running || !validSession(agent.session) || !validPane(agent.pane)) return
    focusError = ""
    pendingId = String(agent.id || "")
    actionProcess.command = ["python3", adapter, "focus", String(agent.session), String(agent.pane)]
    actionProcess.running = true
  }

  onOpenedChanged: {
    if (opened) {
      Qt.callLater(function() { keyCatcher.forceActiveFocus() })
      refresh()
    }
  }

  Process {
    command: ["python3", root.adapter, "migrate"]
    running: true
  }

  Process {
    id: listProcess
    stdout: StdioCollector {
      onStreamFinished: root.applyPayload(text)
    }
  }

  Process {
    id: actionProcess
    onExited: function(exitCode) {
      root.pendingId = ""
      if (exitCode === 0) {
        root.close()
      } else {
        root.focusError = "Could not focus that agent; the list was refreshed."
        root.refresh()
      }
    }
  }

  Timer {
    interval: 2000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    opacity: root.loaded && !root.herdrAvailable ? 0.5 : 1
    slotSize: Math.max(Style.bar.iconSlot, Style.space(22) * root.visibleStateCount + Style.space(4))
    tooltipText: root.subtitle()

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
              anchors.verticalCenter: parent.verticalCenter
              text: modelData.icon
              color: modelData.color
              font.family: root.fontFamily
              font.pixelSize: Style.bar.iconFont

              SequentialAnimation on opacity {
                running: modelData.status === "working"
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
                text: "Herdr agents"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.weight: Font.DemiBold
              }
              Text {
                text: root.subtitle()
                textFormat: Text.PlainText
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
            }
          }

          PanelSeparator {
            width: parent.width
            foreground: root.foreground
          }

          Text {
            visible: root.focusError !== ""
            width: parent.width
            text: root.focusError
            textFormat: Text.PlainText
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          Text {
            visible: root.agents.length === 0
            width: parent.width
            text: root.emptyText()
            textFormat: Text.PlainText
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
          }

          Repeater {
            model: root.agents

            Rectangle {
              required property var modelData
              width: contentColumn.width
              implicitHeight: agentContent.implicitHeight + Style.space(20)
              radius: Math.max(Style.space(3), Style.cornerRadius)
              opacity: root.pendingId === String(modelData.id || "") ? 0.55 : 1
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
                      running: modelData.status === "working"
                      loops: Animation.Infinite
                      NumberAnimation { from: 1.0; to: 0.3; duration: 550 }
                      NumberAnimation { from: 0.3; to: 1.0; duration: 550 }
                    }
                  }

                  Text {
                    Layout.fillWidth: true
                    text: String(modelData.title || modelData.displayAgent || modelData.agent || modelData.id)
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
                  text: String(modelData.displayAgent || modelData.agent || "Agent") + "  ·  " + String(modelData.location || "")
                  textFormat: Text.PlainText
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideMiddle
                }

                Text {
                  width: parent.width
                  visible: root.tokenText(modelData) !== ""
                  text: root.tokenText(modelData)
                  textFormat: Text.PlainText
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }

                Text {
                  width: parent.width
                  visible: String(modelData.cwd || "") !== ""
                  text: String(modelData.cwd || "")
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
                enabled: !actionProcess.running
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.focusAgent(modelData)
              }

              PanelToolTip {
                visible: agentMouse.containsMouse
                text: "Focus this agent in Herdr"
                fontFamily: root.fontFamily
              }
            }
          }
        }
      }
    }
  }
}
