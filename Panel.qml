import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pipewire
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// Devices: the default microphone, the default camera, and cameras or capture
// cards switched off so apps stop grabbing them.
//
//   Microphones come live from PipeWire, as in the Audio panel; picking one
//   makes it the default input and moves what is recording onto it.
//   Cameras come from bin/devices-cameras (sysfs + pw-dump), polled while the
//   panel is open. Picking one makes it PipeWire's default video source
//   (wpctl set-default), which apps that use cameras through PipeWire follow.
//   The switch on a USB camera turns it off for every app, browsers included:
//   `sudo -n /usr/local/bin/devices-camera-power off <vid:pid>` (see install.sh).
//
// Keys: j/k or arrows move, Enter/Space makes the row the default (or turns a
// switched-off camera back on), h/l or Left/Right turn the camera off/on, Tab
// moves to the neighbouring panel, Esc closes.
//
// Open it with SUPER + CTRL + M, or: omarchy-shell shell toggle luisrioja.devices
Panel {
  id: root
  moduleName: "luisrioja.devices"
  ipcTarget: "luisrioja.devices"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string pluginDir: String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "").replace(/\/+$/, "")
  readonly property string helperPath: "/usr/local/bin/devices-camera-power"
  readonly property int maxCameras: 32

  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color mutedFg: Qt.darker(fg, 1.4)
  readonly property color hoverFill: Style.hoverFillFor(fg, Commons.Color.accent)
  readonly property color selectedFill: Style.selectedFillFor(fg, Commons.Color.accent)

  // ---------------------------------------------------------------- microphones

  readonly property var source: Pipewire.defaultAudioSource
  readonly property var nodes: Pipewire.nodes ? Pipewire.nodes.values : []
  readonly property var nodeNames: {
    var names = []
    for (var i = 0; i < nodes.length; i++)
      if (nodes[i] && nodes[i].name) names.push(String(nodes[i].name))
    return names
  }

  // Hardware and virtual inputs; not app streams, not the shell's own meters,
  // not a platform's always-recording audio processing. Quickshell leaves a
  // virtual source (a filter chain's output, such as a denoised mic) untyped,
  // with no .audio, so those count when PulseAudio lists them as sources, as
  // in the Audio panel.
  readonly property var candidateSources: {
    var list = []
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i]
      if (!n || n.isSink || n.isStream) continue
      var name = String(n.name || "")
      if (!n.audio && !Object.prototype.hasOwnProperty.call(sourceAvailability, name)) continue
      if (name === "" || name === "quickshell") continue
      if (AudioNodes.isShellLevelMeter(name) || AudioNodes.platformHides(name, nodeNames)) continue
      list.push(n)
    }
    return list
  }

  // Ports with nothing plugged in (a headset jack) stay out, as in Audio.
  property var sourceAvailability: ({})

  // Repeaters get id/name snapshots, never the live PwNode: PipeWire can delete
  // a node while Qt is still building the row (see the Audio panel). Every row
  // resolves its node through nodeFor().
  property var displayMics: []

  function refreshMics() {
    if (!opened) return
    var rows = []
    for (var i = 0; i < candidateSources.length; i++) {
      var n = candidateSources[i]
      var name = String(n.name || "")
      var current = source && source.id === n.id
      if (!current && sourceAvailability[name] === false) continue
      rows.push({ id: n.id, name: name })
    }
    displayMics = rows
    clampCursor()
  }

  function nodeFor(row) {
    if (!row) return null
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i]
      if (n && n.id === row.id && String(n.name || "") === row.name) return n
    }
    return null
  }

  function micLabel(node) {
    if (!node) return ""
    return String(node.nickname || node.description || node.name || "")
  }

  function micGlyph(node) {
    var blob = String((node ? (node.name + " " + node.description) : "")).toLowerCase()
    if (blob.indexOf("headset") !== -1) return "󰋋"
    if (blob.indexOf("bluez") !== -1 || blob.indexOf("bluetooth") !== -1) return "󰂯"
    if (blob.indexOf("webcam") !== -1 || blob.indexOf("camera") !== -1) return "󰄀"
    return "󰍬"
  }

  function setDefaultMic(node) {
    if (!node) return
    // Quickshell refuses an untyped node; the command below still selects it.
    if (node.audio) Pipewire.preferredDefaultAudioSource = node
    if (node.id !== undefined && node.name)
      Quickshell.execDetached(["omarchy-audio-input-set-default", String(node.id), String(node.name)])
  }

  onCandidateSourcesChanged: micRefreshTimer.restart()
  onSourceChanged: micRefreshTimer.restart()

  Timer {
    id: micRefreshTimer
    interval: 75
    onTriggered: root.refreshMics()
  }

  PwObjectTracker { objects: root.candidateSources }

  Process {
    id: availabilityProc
    command: ["omarchy-audio-sink-availability", "sources"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var next = {}
        var lines = String(text || "").split("\n")
        for (var i = 0; i < lines.length; i++) {
          var parts = lines[i].trim().split("\t")
          if (parts.length >= 2) next[parts[0]] = parts[1] !== "0"
        }
        root.sourceAvailability = next
        root.refreshMics()
      }
    }
  }

  // -------------------------------------------------------------------- cameras

  property var cameras: []
  property bool backend: false
  // key of the camera being switched off/on, while the helper runs.
  property string busyKey: ""
  property bool listStale: false

  readonly property var defaultCamera: {
    for (var i = 0; i < cameras.length; i++)
      if (cameras[i].isDefault) return cameras[i]
    return null
  }

  // devices-cameras output is trusted only as far as its shape: bounded,
  // typed, and plain text wherever it is shown.
  function parseCameras(raw) {
    var data
    try { data = JSON.parse(String(raw || "")) } catch (e) { return null }
    if (!data || !Array.isArray(data.cameras)) return null
    var list = []
    for (var i = 0; i < data.cameras.length && list.length < maxCameras; i++) {
      var c = data.cameras[i]
      if (!c || typeof c.key !== "string" || typeof c.name !== "string") continue
      var usb = typeof c.usb === "string" && /^[0-9a-f]{4}:[0-9a-f]{4}$/.test(c.usb) ? c.usb : ""
      list.push({
        key: c.key.slice(0, 160),
        name: c.name.slice(0, 80),
        usb: usb,
        on: c.on !== false,
        node: typeof c.node === "number" && isFinite(c.node) ? Math.floor(c.node) : -1,
        isDefault: c.isDefault === true
      })
    }
    return { backend: data.backend === true, cameras: list }
  }

  function refreshCameras() {
    if (listProc.running) { listStale = true; return }
    listProc.running = true
  }

  function cameraGlyph(cam) {
    if (!cam) return "󰖠"
    if (/capture|gamer|hdmi|cam ?link|elgato|avermedia/i.test(cam.name)) return cam.on ? "󰡁" : "󰕨"
    return cam.on ? "󰖠" : "󱜷"
  }

  function cameraStatus(cam) {
    if (!cam.on) return strings.t("camera.off")
    if (cam.node < 0) return strings.t("camera.unavailable")
    if (cam.isDefault) return strings.t("camera.default")
    return ""
  }

  function setDefaultCamera(cam) {
    if (!cam || !cam.on || cam.node < 0 || cam.isDefault) return
    var next = []
    for (var i = 0; i < cameras.length; i++) {
      var c = Object.assign({}, cameras[i])
      c.isDefault = c.key === cam.key
      next.push(c)
    }
    cameras = next
    Quickshell.execDetached(["wpctl", "set-default", String(cam.node)])
    cameraSettleTimer.restart()
  }

  function setCameraOn(cam, on) {
    if (!cam || !cam.usb || cam.on === on || busyKey !== "") return
    if (!backend) {
      notify(strings.t("backend.missing"))
      return
    }
    busyKey = cam.key
    powerProc.cameraName = cam.name
    powerProc.turningOn = on
    powerProc.command = ["sudo", "-n", helperPath, on ? "on" : "off", cam.usb]
    powerProc.running = true
  }

  function notify(body) {
    Quickshell.execDetached(["notify-send", "-a", strings.t("title"), "-i", "camera-web", strings.t("title"), String(body)])
  }

  Process {
    id: listProc
    command: [root.pluginDir + "/bin/devices-cameras"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var parsed = root.parseCameras(text)
        if (!parsed) return
        root.backend = parsed.backend
        root.cameras = parsed.cameras
        root.clampCursor()
      }
    }
    onExited: {
      if (!root.listStale) return
      root.listStale = false
      Qt.callLater(root.refreshCameras)
    }
  }

  Process {
    id: powerProc
    property string cameraName: ""
    property bool turningOn: false
    onExited: function(code) {
      root.busyKey = ""
      root.refreshCameras()
      // PipeWire adds or drops the camera's node a moment later.
      cameraSettleTimer.restart()
      if (code !== 0)
        root.notify((turningOn ? strings.t("error.on") : strings.t("error.off")).arg(cameraName))
    }
  }

  Timer {
    id: cameraSettleTimer
    interval: 1200
    onTriggered: root.refreshCameras()
  }

  Timer {
    interval: 3000
    running: root.opened
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refreshCameras()
  }

  // --------------------------------------------------------------------- cursor

  // One cursor over both lists: microphones first, then cameras. It stays
  // hidden until the first key or hover, like the built-in panels.
  property int cursorIndex: 0
  property bool cursorActive: false
  readonly property int rowCount: displayMics.length + cameras.length

  function isMicRow(index) { return index >= 0 && index < displayMics.length }
  function cameraAt(index) {
    var i = index - displayMics.length
    return i >= 0 && i < cameras.length ? cameras[i] : null
  }

  function clampCursor() {
    if (rowCount === 0) { cursorIndex = 0; return }
    cursorIndex = Math.max(0, Math.min(rowCount - 1, cursorIndex))
  }

  function activate(index) {
    if (isMicRow(index)) { setDefaultMic(nodeFor(displayMics[index])); return }
    var cam = cameraAt(index)
    if (!cam) return
    if (!cam.on) setCameraOn(cam, true)
    else setDefaultCamera(cam)
  }

  function hoverRow(index) {
    cursorActive = true
    cursorIndex = index
  }

  onOpenedChanged: {
    if (opened) {
      cursorActive = false
      cursorIndex = 0
      if (!availabilityProc.running) availabilityProc.running = true
      refreshMics()
      Qt.callLater(resetScroll)
    } else {
      micRefreshTimer.stop()
      displayMics = []
    }
  }

  function resetScroll() {
    var area = panel.loadedContent ? panel.loadedContent.scrollArea : null
    if (area && area.contentItem && area.contentItem.contentY !== undefined) area.contentItem.contentY = 0
  }

  function ensureCursorVisible(item) {
    var area = panel.loadedContent ? panel.loadedContent.scrollArea : null
    if (!item || !area) return
    var flick = area.contentItem
    if (!flick || flick.contentY === undefined) return
    var margin = 6
    var maxY = Math.max(0, (flick.contentHeight || 0) - flick.height)
    var top = item.mapToItem(flick.contentItem || flick, 0, 0).y
    var bottom = top + (item.height || 0)
    if (top < flick.contentY + margin) flick.contentY = Math.max(0, Math.min(maxY, top - margin))
    else if (bottom > flick.contentY + flick.height - margin)
      flick.contentY = Math.max(0, Math.min(maxY, bottom + margin - flick.height))
  }

  // ------------------------------------------------------------------------ bar

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰖠"
    tooltipText: strings.t("tooltip")
    onPressed: function(b) { root.toggle() }
  }

  // ---------------------------------------------------------------------- panel

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(560))

    content: PanelKeyCatcher {
      property alias scrollArea: scrollArea
      implicitHeight: panelColumn.implicitHeight
      anchors.fill: parent

      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        if (dy !== 0) {
          root.cursorIndex = Math.max(0, Math.min(root.rowCount - 1, root.cursorIndex + dy))
          return
        }
        var cam = root.cameraAt(root.cursorIndex)
        if (cam && dx !== 0) root.setCameraOn(cam, dx > 0)
      }
      onActivateRequested: if (root.cursorActive) root.activate(root.cursorIndex)
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      ScrollView {
        id: scrollArea
        anchors.fill: parent
        clip: true
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
        ScrollBar.vertical.policy: panelColumn.implicitHeight > height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
        Binding {
          target: scrollArea.contentItem
          property: "interactive"
          value: panelColumn.implicitHeight > scrollArea.height
        }

        Column {
          id: panelColumn
          width: scrollArea.availableWidth
          spacing: Style.space(14)

          // ---------- Hero ----------
          Item {
            width: parent.width
            implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight)

            PlainLabel {
              id: heroIcon
              text: "󰖠"
              font.pixelSize: Style.font.display
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
            }

            Column {
              id: heroLabels
              anchors.left: heroIcon.right
              anchors.leftMargin: Style.heroTitleInset(heroIcon.width)
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)

              PlainLabel {
                width: parent.width
                text: strings.t("title")
                font.pixelSize: Style.font.title
                font.bold: true
              }

              PlainLabel {
                width: parent.width
                text: (root.defaultCamera ? root.defaultCamera.name : strings.t("hero.noCamera")).toUpperCase()
                color: root.mutedFg
                font.pixelSize: Style.font.caption
                font.bold: true
                font.letterSpacing: 1.2
              }
            }
          }

          // ---------- Microphones ----------
          PanelSeparator { foreground: root.fg }

          Column {
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              text: strings.t("section.microphone")
              foreground: root.fg
              fontFamily: root.fontFamily
            }

            PlainLabel {
              visible: root.displayMics.length === 0
              width: parent.width
              leftPadding: Style.space(6)
              text: strings.t("mic.none")
              color: root.mutedFg
              font.pixelSize: Style.font.body
            }

            Repeater {
              model: root.displayMics

              MicRow {
                required property var modelData
                required property int index
                width: panelColumn.width
                node: root.nodeFor(modelData)
                rowIndex: index
              }
            }
          }

          // ---------- Cameras ----------
          PanelSeparator { foreground: root.fg }

          Column {
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              text: strings.t("section.camera")
              foreground: root.fg
              fontFamily: root.fontFamily
            }

            PlainLabel {
              visible: root.cameras.length === 0
              width: parent.width
              leftPadding: Style.space(6)
              text: strings.t("camera.none")
              color: root.mutedFg
              font.pixelSize: Style.font.body
            }

            Repeater {
              model: root.cameras

              CameraRow {
                required property var modelData
                required property int index
                width: panelColumn.width
                cam: modelData
                rowIndex: root.displayMics.length + index
              }
            }
          }

          // ---------- Hints ----------
          PlainLabel {
            width: parent.width
            topPadding: Style.space(2)
            text: root.backend || root.cameras.length === 0 ? strings.t("hint") : strings.t("backend.missing")
            color: root.mutedFg
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
            elide: Text.ElideNone
          }
        }
      }
    }
  }

  // ----------------------------------------------------------------- components

  component PlainLabel: Text {
    textFormat: Text.PlainText
    color: root.fg
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  component MicRow: CursorSurface {
    id: micRow
    required property var node
    required property int rowIndex

    readonly property bool isActive: !!(root.source && node && root.source.id === node.id)
    hasCursor: root.cursorActive && root.cursorIndex === rowIndex
    onHasCursorChanged: if (hasCursor) root.ensureCursorVisible(micRow)
    current: isActive
    foreground: root.fg
    fill: root.hoverFill
    currentFill: root.selectedFill
    implicitHeight: micInner.implicitHeight + Style.spacing.xl

    Row {
      id: micInner
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(6)
      anchors.rightMargin: Style.space(6)
      spacing: Style.space(8)

      PlainLabel {
        text: root.micGlyph(micRow.node)
        font.pixelSize: Style.font.title
        width: Style.space(22)
        horizontalAlignment: Text.AlignHCenter
        anchors.verticalCenter: parent.verticalCenter
      }

      PlainLabel {
        text: root.micLabel(micRow.node)
        font.bold: micRow.isActive
        width: parent.width - Style.space(22) - Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
      }
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onContainsMouseChanged: if (containsMouse) root.hoverRow(micRow.rowIndex)
      onClicked: root.setDefaultMic(micRow.node)
    }
  }

  component CameraRow: CursorSurface {
    id: camRow
    required property var cam
    required property int rowIndex

    readonly property bool switchable: cam.usb !== ""
    readonly property string status: root.cameraStatus(cam)
    hasCursor: root.cursorActive && root.cursorIndex === rowIndex
    onHasCursorChanged: if (hasCursor) root.ensureCursorVisible(camRow)
    current: cam.isDefault
    foreground: root.fg
    fill: root.hoverFill
    currentFill: root.selectedFill
    implicitHeight: Math.max(camLabels.implicitHeight, camSwitch.implicitHeight) + Style.spacing.xl

    // Under the switch, so the switch takes its own clicks.
    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onContainsMouseChanged: if (containsMouse) root.hoverRow(camRow.rowIndex)
      onClicked: root.activate(camRow.rowIndex)
    }

    PlainLabel {
      id: camGlyph
      text: root.cameraGlyph(camRow.cam)
      font.pixelSize: Style.font.title
      width: Style.space(22)
      horizontalAlignment: Text.AlignHCenter
      opacity: camRow.cam.on ? 1 : 0.5
      anchors.left: parent.left
      anchors.leftMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
    }

    Column {
      id: camLabels
      anchors.left: camGlyph.right
      anchors.leftMargin: Style.space(8)
      anchors.right: camSwitch.visible ? camSwitch.left : parent.right
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)

      PlainLabel {
        width: parent.width
        text: camRow.cam.name
        font.bold: camRow.cam.isDefault
        opacity: camRow.cam.on ? 1 : 0.5
      }

      PlainLabel {
        visible: camRow.status !== ""
        width: parent.width
        text: camRow.status
        color: root.mutedFg
        font.pixelSize: Style.font.caption
      }
    }

    ToggleSwitch {
      id: camSwitch
      visible: camRow.switchable
      checked: camRow.cam.on
      busy: root.busyKey === camRow.cam.key
      cursorRing: false
      foreground: root.fg
      anchors.right: parent.right
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      onHovered: function(on) { if (on) root.hoverRow(camRow.rowIndex) }
      onToggled: root.setCameraOn(camRow.cam, !camRow.cam.on)

      PanelToolTip {
        visible: camSwitch.containsMouse
        text: !root.backend ? strings.t("backend.missing")
          : (camRow.cam.on ? strings.t("switch.off") : strings.t("switch.on"))
        fontFamily: root.fontFamily
      }
    }
  }
}
