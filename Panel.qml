import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

Panel {
  id: root
  moduleName: "brofrank.omnezia"
  ipcTarget: "brofrank.omnezia"
  manageIpc: false

  // The slot the bar gives the widget is sized from the widget's own implicit
  // size, so without this the root is 0x0 and the icon paints outside it.
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Content items are built lazily on first open, so they are null until then.
  readonly property Item panelFlick: panel.loadedContent ? panel.loadedContent.panelFlick : null
  readonly property Item hero: panel.loadedContent ? panel.loadedContent.hero : null
  readonly property Item keyField: panel.loadedContent ? panel.loadedContent.keyField : null

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color hoverFill: bar ? Style.hoverFillFor(bar.foreground, Commons.Color.accent) : "transparent"
  readonly property color selectedFill: bar ? Style.selectedFillFor(bar.foreground, Commons.Color.accent) : "transparent"
  readonly property color iconColor: service.active ? foreground : Qt.darker(foreground, 1.5)
  readonly property color barIconColor: service.active ? barForeground : Qt.darker(barForeground, 1.55)

  // One flat cursor across the header, the connection rows, and the two
  // bottom buttons, so Up/Down walks the whole panel without section juggling.
  property bool cursorActive: false
  property int cursorIndex: 0
  property string renameId: ""
  property bool deleteConfirmOpen: false
  property string deleteTargetId: ""

  readonly property bool dialogActive: deleteConfirmOpen
  readonly property var cursorTargets: buildCursorTargets()
  readonly property var selectedTarget: cursorTargets.length > 0 ? cursorTargets[Math.min(cursorIndex, cursorTargets.length - 1)] : null
  readonly property bool editorActive: panel.loadedContent
    ? (panel.loadedContent.keyFieldHasFocus || panel.loadedContent.renameFieldHasFocus)
    : false

  readonly property string stateText: {
    if (!service.backendInstalled) return strings.t("omnezia.backendMissing")
    if (service.actionKind === "up") return strings.t("omnezia.startingMeta").arg(nameFor(service.actionId))
    if (service.actionKind === "down") return strings.t("omnezia.stoppingMeta")
    if (service.active) return strings.t("omnezia.connectedMeta").arg(nameFor(service.activeId))
    if (service.connectionCount === 0) return strings.t("omnezia.emptyMeta")
    return strings.t("omnezia.idleMeta")
  }
  readonly property string versionsText: service.backendVersion !== ""
    ? strings.t("omnezia.versionsMeta").arg(service.pluginVersion).arg(service.backendVersion)
    : strings.t("omnezia.pluginVersion").arg(service.pluginVersion)
  readonly property string toggleHint: service.active
    ? strings.t("omnezia.turnOff")
    : (service.primaryId !== "" ? strings.t("omnezia.turnOn") : strings.t("omnezia.noConnections"))
  readonly property string missingHint: !service.backendInstalled
    ? strings.t("omnezia.backendMissingHint")
    : (!service.unitsInstalled ? strings.t("omnezia.unitMissingHint") : "")
  readonly property string errorText: strings.t(service.lastErrorKey, service.lastError)

  function nameFor(id) {
    var entry = service.connectionById(id)
    return entry ? entry.name : id
  }

  function buildCursorTargets() {
    var targets = [{ kind: "header", id: "" }]
    for (var i = 0; i < service.connections.length; i++) {
      targets.push({ kind: "connection", id: service.connections[i].id, index: i })
    }
    targets.push({ kind: "clipboard", id: "" })
    targets.push({ kind: "add", id: "" })
    return targets
  }

  function ensureCursor() {
    if (cursorTargets.length === 0) {
      cursorIndex = 0
      return
    }
    cursorIndex = Math.max(0, Math.min(cursorIndex, cursorTargets.length - 1))
  }

  function moveCursor(dx, dy) {
    if (root.dialogActive) {
      deleteConfirm.selectedIndex = deleteConfirm.selectedIndex === 0 ? 1 : 0
      return
    }
    if (dy === 0) return
    root.cursorActive = true
    cursorIndex = Math.max(0, Math.min(cursorTargets.length - 1, cursorIndex + dy))
  }

  function activateCursor() {
    if (root.dialogActive) {
      if (deleteConfirm.selectedIndex === 0) cancelDelete()
      else confirmDelete()
      return
    }
    var target = root.selectedTarget
    if (!target) return
    if (target.kind === "header") {
      service.togglePrimary()
    } else if (target.kind === "connection") {
      service.toggleConnection(target.id)
    } else if (target.kind === "clipboard") {
      service.readClipboard()
    } else if (target.kind === "add") {
      if (service.keyIsValid()) service.addKey(service.keyDraft)
    }
  }

  function askDelete(id) {
    var entry = service.connectionById(id)
    if (!entry) return
    root.deleteTargetId = id
    root.deleteConfirmOpen = true
    root.cursorActive = true
    deleteConfirm.selectedIndex = 1
  }

  function cancelDelete() {
    root.deleteConfirmOpen = false
    root.deleteTargetId = ""
  }

  function confirmDelete() {
    var id = root.deleteTargetId
    root.deleteConfirmOpen = false
    root.deleteTargetId = ""
    service.requestDelete(id)
    ensureCursor()
  }

  function beginRename(id) {
    root.renameId = id
    Qt.callLater(function() {
      if (panel.loadedContent && panel.loadedContent.renameField) panel.loadedContent.renameField.forceActiveFocus()
    })
  }

  function commitRename(id, name) {
    root.renameId = ""
    service.renameConnection(id, name)
  }

  Service {
    id: service
    settings: root.settings
  }

  Connections {
    target: service
    function onConnectionsChanged() { root.ensureCursor() }
  }

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { service.refresh(); return "ok" }
    function up(): string { service.togglePrimary(); return "ok" }
    function down(): string { if (service.activeId !== "") service.stopTunnel(service.activeId); return "ok" }
    function toggleVpn(): string { service.togglePrimary(); return "ok" }
    function status(): string { return service.statusText }
    function debug(): string {
      return JSON.stringify({
        ready: service.ready,
        units: service.unitsInstalled,
        backend: service.backendInstalled,
        checked: service.checkedEnvironment,
        count: service.connectionCount,
        primary: service.primaryId,
        active: service.activeId,
        action: service.actionKind,
        busy: service.busy,
        error: service.lastError
      })
    }
    function addKey(key: string): string { service.addKey(key); return service.lastError === "" ? "ok" : service.lastError }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    iconComponent: Component {
      Item {
        OmneziaIcon {
          x: (parent.width - width) / 2
          y: (parent.height - height) / 2
          iconSize: button.iconSize
          color: root.barIconColor
          busy: service.actionKind !== ""
        }
      }
    }
    onPressed: function(buttonCode) {
      // Right click is the everyday toggle for the primary connection; it
      // does not open the panel.
      if (buttonCode === Qt.RightButton) service.togglePrimary()
      else if (buttonCode === Qt.MiddleButton) service.refresh()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(340))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(620))

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias panelFlick: panelFlick
      property alias hero: hero
      property alias keyField: keyField
      property alias renameField: renameLoader.item
      readonly property bool keyFieldHasFocus: keyField ? keyField.activeFocus : false
      readonly property bool renameFieldHasFocus: renameLoader.item ? renameLoader.item.activeFocus : false

      anchors.fill: parent
      implicitHeight: column.implicitHeight
      blocked: root.editorActive
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: root.activateCursor()
      onCloseRequested: function() { root.dialogActive ? cancelDelete() : root.close() }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onDeleteRequested: function() {
        var target = root.selectedTarget
        if (target && target.kind === "connection") root.askDelete(target.id)
      }
      onTextKey: function(t) {
        if (t === "t" || t === "T") service.togglePrimary()
        else if (t === "c" || t === "C") service.readClipboard()
        else if (t === "r" || t === "R") {
          var target = root.selectedTarget
          if (target && target.kind === "connection") root.beginRename(target.id)
        } else if (t === "/" && !root.dialogActive) {
          root.cursorActive = false
          if (panel.loadedContent && panel.loadedContent.keyField) panel.loadedContent.keyField.forceActiveFocus()
        }
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          Item {
            id: header
            width: parent.width
            implicitHeight: hero.implicitHeight
            // PanelHero's trailingControl resolves `root` to PanelHero, so the
            // cursor ring has to be read from this item.
            readonly property bool ringVisible: root.cursorActive && root.cursorIndex === 0

            PanelHero {
              id: hero
              width: parent.width
              title: "omnezia"
              meta: root.versionsText
              detail: root.stateText
              foreground: root.foreground
              fontFamily: root.fontFamily
              iconOpacity: service.active ? 1.0 : 0.6
              iconComponent: Component {
                OmneziaIcon {
                  iconSize: Style.font.display
                  color: root.iconColor
                  busy: service.actionKind !== ""
                }
              }

              trailingControl: Component {
                ToggleSwitch {
                  id: powerSwitch
                  visible: service.ready && service.connectionCount > 0
                  checked: service.active
                  busy: service.busy
                  hasCursor: header.ringVisible
                  foreground: hero.foreground
                  onHovered: function(on) { if (on) { root.cursorActive = true; root.cursorIndex = 0 } }
                  onToggled: service.togglePrimary()

                  PanelToolTip {
                    visible: powerSwitch.containsMouse
                    text: root.toggleHint
                    fontFamily: hero.fontFamily
                  }
                }
              }
            }
          }

          Text {
            textFormat: Text.PlainText
            visible: service.lastError !== "" || root.missingHint !== ""
            width: parent.width
            text: service.lastError !== "" ? root.errorText : root.missingHint
            color: service.lastError !== "" ? root.urgent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          // Readouts for the tunnel that is actually up.
          GridLayout {
            visible: service.active
            width: parent.width
            columns: 2
            rowSpacing: Style.space(3)
            columnSpacing: Style.space(10)

            InfoLabel { text: strings.t("omnezia.infoServer") }
            InfoValue { text: service.activeConnection ? service.activeConnection.endpoint : "—" }
            InfoLabel { text: strings.t("omnezia.infoSpeed") }
            InfoValue {
              text: strings.t("omnezia.speedValue")
                .arg(Model.formatSpeed(service.speedRx))
                .arg(Model.formatSpeed(service.speedTx))
            }
            InfoLabel { text: strings.t("omnezia.infoPing") }
            InfoValue {
              text: service.pingPending
                ? strings.t("omnezia.probing")
                : (service.pingMs >= 0
                  ? strings.t("omnezia.pingValue").arg(Commons.I18n.formatNumber(service.pingMs, 0))
                  : strings.t("omnezia.unknownValue"))
            }
            InfoLabel { text: strings.t("omnezia.infoSession") }
            InfoValue {
              text: strings.t("omnezia.sessionValue")
                .arg(Model.formatBytes(service.sessionRx))
                .arg(Model.formatBytes(service.sessionTx))
            }
          }

          Text {
            textFormat: Text.PlainText
            visible: service.connectionCount > 0
            width: parent.width
            text: strings.tn("omnezia.connectionsCount", service.connectionCount)
              .arg(Commons.I18n.formatNumber(service.connectionCount))
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Repeater {
            model: service.connections

            ConnectionRow {
              required property int index
              required property var modelData
              connection: modelData
              rowIndex: index
            }
          }

          Loader {
            id: renameLoader
            readonly property var entry: root.renameId !== "" ? service.connectionById(root.renameId) : null
            active: root.renameId !== "" && entry !== null
            width: parent.width
            sourceComponent: Component {
              TextField {
                id: renameField
                width: parent ? parent.width : Style.space(300)
                foreground: root.foreground
                font.family: root.fontFamily
                placeholderText: strings.t("omnezia.renamePlaceholder")
                text: renameLoader.entry ? renameLoader.entry.name : ""
                onAccepted: root.commitRename(root.renameId, text)
                onEditingFinished: root.commitRename(root.renameId, text)
              }
            }
          }

          Item {
            width: parent.width
            implicitHeight: keyColumn.implicitHeight

            Column {
              id: keyColumn
              width: parent.width
              spacing: Style.space(8)

              Text {
                textFormat: Text.PlainText
                width: parent.width
                text: strings.t("omnezia.keyHeading")
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }

              TextField {
                id: keyField
                width: parent.width
                foreground: root.foreground
                font.family: root.fontFamily
                placeholderText: strings.t("omnezia.keyPlaceholder")
                text: service.keyDraft
                // Parsing on every keystroke keeps the Add button honest about
                // whether what is on screen is a usable key.
                onTextChanged: service.previewKey(text)
                onAccepted: function() { if (service.keyIsValid()) service.addKey(service.keyDraft) }
              }

              Text {
                textFormat: Text.PlainText
                visible: service.keyDraft !== "" && service.keyPreview && !service.keyPreview.ok
                width: parent.width
                text: service.keyPreview && !service.keyPreview.ok ? service.keyPreview.error : ""
                color: root.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
              }

              Row {
                spacing: Style.space(8)

                Button {
                  id: clipboardButton
                  text: strings.t("omnezia.fromClipboard")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  bordered: true
                  enabled: service.ready
                  hasCursor: root.cursorActive && root.cursorIndex === cursorTargets.length - 2
                  onHovered: function(on) { if (on) { root.cursorActive = true; root.cursorIndex = cursorTargets.length - 2 } }
                  onClicked: service.readClipboard()
                }

                Button {
                  id: addButton
                  text: strings.t("omnezia.addKey")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  bordered: true
                  enabled: service.ready && service.keyIsValid()
                  hasCursor: root.cursorActive && root.cursorIndex === cursorTargets.length - 1
                  onHovered: function(on) { if (on) { root.cursorActive = true; root.cursorIndex = cursorTargets.length - 1 } }
                  onClicked: service.addKey(service.keyDraft)
                }
              }
            }
          }

          Text {
            textFormat: Text.PlainText
            visible: service.connectionCount === 0
            width: parent.width
            text: strings.t("omnezia.emptyHint")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }
        }
      }

      ConfirmDialog {
        id: deleteConfirm
        anchors.fill: parent
        z: 10
        opened: root.deleteConfirmOpen
        message: root.deleteTargetId !== ""
          ? strings.t("omnezia.deleteConfirm").arg(nameFor(root.deleteTargetId))
          : ""
        cancelText: Commons.I18n.t("common.cancel")
        confirmText: Commons.I18n.t("common.delete")
        background: Commons.Color.background
        foreground: root.foreground
        fontFamily: root.fontFamily
        cornerRadius: Style.cornerRadius
        onCanceled: cancelDelete()
        onConfirmed: confirmDelete()
      }
    }
  }

  component InfoLabel: Text {
    textFormat: Text.PlainText
    text: ""
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
  }

  component InfoValue: Text {
    textFormat: Text.PlainText
    text: ""
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
    elide: Text.ElideRight
    Layout.fillWidth: true
  }

  component ConnectionRow: CursorSurface {
    id: row

    property var connection: null
    property int rowIndex: 0
    readonly property string id: row.connection ? row.connection.id : ""
    readonly property bool isActive: service.activeId === row.id
    readonly property bool isPrimary: row.connection ? row.connection.primary === true : false
    readonly property bool isPending: service.actionId === row.id && service.actionKind !== ""
    readonly property bool renaming: root.renameId === row.id

    foreground: root.foreground
    fill: root.hoverFill
    currentFill: root.selectedFill
    current: isActive || row.isPending
    hasCursor: root.cursorActive && root.cursorIndex === 1 + row.rowIndex
    visible: !renaming
    implicitHeight: rowInner.implicitHeight + Style.spacing.lg

    RowLayout {
      id: rowInner
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(6)
      anchors.rightMargin: Style.space(6)
      spacing: Style.space(6)

      Text {
        textFormat: Text.PlainText
        Layout.fillWidth: true
        text: row.connection ? row.connection.name : ""
        color: row.isActive ? root.foreground : root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: row.isPrimary || row.isActive
        elide: Text.ElideRight
      }

      Text {
        textFormat: Text.PlainText
        visible: row.isPrimary && !row.isActive
        text: strings.t("omnezia.primaryBadge")
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }

      Text {
        textFormat: Text.PlainText
        visible: row.isActive || row.isPending
        text: row.isPending ? strings.t("omnezia.pendingBadge") : strings.t("omnezia.activeBadge")
        color: row.isActive ? root.foreground : root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: row.isActive
      }

      PanelActionButton {
        iconText: "✎"
        tooltipText: strings.t("omnezia.renameTooltip")
        foreground: root.foreground
        fontFamily: root.fontFamily
        Layout.alignment: Qt.AlignVCenter
        onClicked: root.beginRename(row.id)
      }

      PanelActionButton {
        iconText: "★"
        tooltipText: strings.t("omnezia.primaryTooltip")
        foreground: row.isPrimary ? root.foreground : root.dim
        enabled: !row.isPrimary
        Layout.alignment: Qt.AlignVCenter
        onClicked: service.setPrimary(row.id)
      }

      PanelActionButton {
        iconText: "✕"
        tooltipText: strings.t("omnezia.deleteTooltip")
        foreground: root.dim
        Layout.alignment: Qt.AlignVCenter
        onClicked: root.askDelete(row.id)
      }
    }

    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: { root.cursorActive = true; root.cursorIndex = 1 + row.rowIndex }
      onClicked: service.toggleConnection(row.id)
    }

    PanelToolTip {
      visible: rowMouse.containsMouse
      text: row.isActive ? strings.t("omnezia.disconnectTooltip") : strings.t("omnezia.connectTooltip")
      fontFamily: root.fontFamily
    }
  }
}
