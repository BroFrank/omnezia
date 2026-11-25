import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "Model.js" as Model

// Owns the connection store, the tunnel lifecycle, and the readouts.
//
// Start and stop ask systemd for `omnezia-tunnel@<id>.service`, which runs the
// root helper (helper/omnezia-tunnel). The polkit rule installed by install.sh
// answers `manage-units` for those unit names only, so toggling the VPN costs
// no password and no sudoers entry is needed. Everything the widget *reads* —
// interface presence, byte counters, ping — is world-readable, so the status
// poll needs no privilege at all.
Item {
  id: root

  property var settings: ({})

  readonly property string pluginVersion: "0.1.0"
  readonly property string configDir: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/omnezia"
  readonly property string confDir: configDir + "/conf"
  readonly property string connectionsPath: configDir + "/connections.json"
  readonly property string helperPath: "/usr/local/bin/omnezia-tunnel"
  readonly property string unitTemplate: "omnezia-tunnel@.service"
  readonly property string ownerRecord: "/etc/omnezia/owner"

  // Tri-state so a half-installed setup says what is missing rather than
  // looking like an empty VPN.
  property bool unitsInstalled: false
  property bool backendInstalled: false
  property string backendVersion: ""
  property bool checkedEnvironment: false

  property var connections: []
  property string primaryId: ""
  property string activeId: ""
  property string actionId: ""
  property string actionKind: ""
  property string lastError: ""
  // Catalog key for the error, when it is one we have words for. The panel
  // falls back to the raw text, so a technical message still shows.
  property string lastErrorKey: ""
  property string statusText: "Checking…"  // i18n: ignore — answers the IPC status() call
  property bool busy: false

  // Readouts for the active tunnel.
  property double sessionRx: 0
  property double sessionTx: 0
  property double speedRx: 0
  property double speedTx: 0
  property double pingMs: -1
  property bool pingPending: false
  property int activeMtu: -1

  property string keyDraft: ""
  property var keyPreview: null

  readonly property bool active: activeId !== ""
  readonly property var activeConnection: connectionById(activeId)
  readonly property int refreshIntervalSec: intSetting("refreshIntervalSec", 5, 2, 60)
  readonly property bool ready: unitsInstalled && backendInstalled
  readonly property int connectionCount: connections.length

  property string _pendingWrite: ""
  property string _pendingDeleteId: ""
  property string _deleteConfPath: ""
  property double _lastStatsMs: 0
  property double _baseRx: 0
  property double _baseTx: 0
  property double _prevRx: 0
  property double _prevTx: 0
  property string _connectionsSig: "[]"

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function intSetting(name, fallback, min, max) {
    var n = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(n)) n = fallback
    if (n < min) n = min
    if (n > max) n = max
    return n
  }

  function connectionById(id) {
    for (var i = 0; i < connections.length; i++) {
      if (connections[i].id === id) return connections[i]
    }
    return null
  }

  function confPathFor(id) {
    return confDir + "/" + id + ".conf"
  }

  function unitNameFor(id) {
    return "omnezia-tunnel@" + id + ".service"
  }

  // ---------------------------------------------------------------- store

  function publishConnections(next) {
    var sig = JSON.stringify(next)
    if (sig === _connectionsSig) return
    _connectionsSig = sig
    connections = next
    var primary = ""
    for (var i = 0; i < next.length; i++) {
      if (next[i].primary) { primary = next[i].id; break }
    }
    if (primary === "" && next.length > 0) primary = next[0].id
    primaryId = primary
  }

  function loadConnections() {
    publishConnections(Model.parseConnections(connectionsFile.text()))
  }

  function queueWrite() {
    _pendingWrite = Model.serializeConnections(connections)
    if (!writeProcess.running) runWrite()
  }

  function runWrite() {
    if (_pendingWrite === "" || writeProcess.running) return
    var payload = _pendingWrite
    _pendingWrite = ""
    root.busy = true
    writeProcess.command = ["bash", "-c",
      "umask 077; mkdir -p " + Util.shellQuote(configDir) + "; printf %s " + Util.shellQuote(payload) + " > " + Util.shellQuote(connectionsPath)]
    writeProcess.running = true
  }

  // ---------------------------------------------------------------- keys

  // Validates the draft without storing it, so the Add button can stay off
  // until the key actually parses.
  function previewKey(rawKey) {
    root.keyDraft = String(rawKey || "")
    root.keyPreview = Model.validatePayload(root.keyDraft)
  }

  function keyIsValid() {
    return root.keyPreview && root.keyPreview.ok === true
  }

  function readClipboard() {
    if (clipboardProcess.running) return
    root.busy = true
    clipboardProcess.command = ["wl-paste", "-n"]
    clipboardProcess.running = true
  }

  function addKey(rawKey) {
    var preview = Model.validatePayload(String(rawKey || ""))
    if (!preview.ok) {
      root.lastError = preview.error
      return
    }
    var existing = []
    for (var i = 0; i < connections.length; i++) existing.push(connections[i].id)
    var id = Model.uniqueId(existing, preview.name !== "" ? preview.name : preview.host)
    var entry = {
      id: id,
      name: Model.displayName(preview.name, preview.host, connections.length),
      endpoint: preview.endpoint,
      address: preview.address,
      dns: preview.dns.join(", "),
      mtu: preview.mtu,
      kind: preview.kind,
      awgVersion: preview.awgVersion,
      primary: connections.length === 0
    }

    // The private key never reaches connections.json: it lives in its own
    // 0600 file that only the root helper opens.
    var json = Model.serializeConnections(connections.concat([entry]))
    root.busy = true
    addProcess.command = ["bash", "-c",
      "umask 077; mkdir -p " + Util.shellQuote(confDir) +
      "; printf %s " + Util.shellQuote(preview.confText) + " > " + Util.shellQuote(confPathFor(id)) +
      "; chmod 600 " + Util.shellQuote(confPathFor(id)) +
      "; mkdir -p " + Util.shellQuote(configDir) +
      "; printf %s " + Util.shellQuote(json) + " > " + Util.shellQuote(connectionsPath)]
    addProcess.running = true
    root.keyDraft = ""
    root.keyPreview = null
  }

  function renameConnection(id, name) {
    var entry = connectionById(id)
    if (!entry) return
    var trimmed = String(name || "").trim()
    entry.name = trimmed === "" ? entry.endpoint || entry.id : trimmed.slice(0, 40)
    publishConnections(connections.slice())
    queueWrite()
  }

  function setPrimary(id) {
    if (!connectionById(id)) return
    var next = []
    for (var i = 0; i < connections.length; i++) {
      next.push({
        id: connections[i].id,
        name: connections[i].name,
        endpoint: connections[i].endpoint,
        address: connections[i].address,
        dns: connections[i].dns,
        mtu: connections[i].mtu,
        kind: connections[i].kind,
        awgVersion: connections[i].awgVersion,
        primary: connections[i].id === id
      })
    }
    publishConnections(next)
    queueWrite()
  }

  function requestDelete(id) {
    var entry = connectionById(id)
    if (!entry) return
    if (activeId === id) {
      // Tear the tunnel down first; removing the conf underneath a live
      // interface would leave amneziawg-go running with nothing to clean up.
      root._pendingDeleteId = id
      root._deleteConfPath = confPathFor(id)
      stopTunnel(id)
      return
    }
    deleteNow(id)
  }

  function deleteNow(id) {
    var next = []
    for (var i = 0; i < connections.length; i++) {
      if (connections[i].id !== id) next.push(connections[i])
    }
    publishConnections(next)
    queueWrite()
    root.busy = true
    removeProcess.command = ["rm", "-f", confPathFor(id)]
    removeProcess.running = true
  }

  // ---------------------------------------------------------------- tunnel

  function startTunnel(id) {
    if (!root.ready || id === "" || root.actionKind === "up") return
    root.actionId = id
    root.actionKind = "up"
    root.busy = true
    root.lastError = ""
    tunnelProcess.command = ["systemctl", "start", root.unitNameFor(id)]
    tunnelProcess.running = true
  }

  function stopTunnel(id) {
    if (!root.ready || id === "" || root.actionKind === "down") return
    var target = id !== "" ? id : root.activeId
    if (target === "") return
    root.actionId = target
    root.actionKind = "down"
    root.busy = true
    root.lastError = ""
    tunnelProcess.command = ["systemctl", "stop", root.unitNameFor(target)]
    tunnelProcess.running = true
  }

  function toggleConnection(id) {
    if (root.activeId === id) stopTunnel(id)
    else startTunnel(id)
  }

  function togglePrimary() {
    if (root.activeId !== "") { stopTunnel(root.activeId); return }
    if (root.primaryId !== "") startTunnel(root.primaryId)
  }

  // ---------------------------------------------------------------- poll

  function refresh() {
    if (!checkedEnvironment) {
      checkEnvironment()
      return
    }
    if (!linkProcess.running) {
      root.busy = true
      linkProcess.command = ["ip", "-o", "link", "show"]
      linkProcess.running = true
    }
    if (root.activeId !== "" && !statsProcess.running) {
      statsProcess.command = ["bash", "-c",
        "cat " + Util.shellQuote(confStatsPath(root.activeId, "rx_bytes")) + " " + Util.shellQuote(confStatsPath(root.activeId, "tx_bytes"))]
      statsProcess.running = true
    }
    var active = root.activeConnection
    if (active && active.endpoint !== "" && !pingProcess.running) {
      root.pingPending = true
      pingProcess.command = ["ping", "-c", "1", "-W", "2", active.endpoint.split(":")[0]]
      pingProcess.running = true
    }
  }

  function confStatsPath(id, file) {
    return "/sys/class/net/" + id + "/statistics/" + file
  }

  function checkEnvironment() {
    if (!envCheckProcess.running) {
      envCheckProcess.command = ["bash", "-c",
        "test -x " + Util.shellQuote(root.helperPath) +
        " && ( test -f /etc/systemd/system/" + root.unitTemplate + " || test -f /usr/lib/systemd/system/" + root.unitTemplate + " )" +
        " && test -f " + Util.shellQuote(root.ownerRecord) + " && echo units; " +
        "command -v awg-quick >/dev/null && command -v amneziawg-go >/dev/null && echo backend"]
      envCheckProcess.running = true
    }
    if (!versionProcess.running) {
      versionProcess.command = ["bash", "-c",
        "pacman -Q amneziawg-go 2>/dev/null | awk '{print $2}' || amneziawg-go --version"]
      versionProcess.running = true
    }
  }

  function applyLinks(raw) {
    var links = Model.parseLinks(raw)
    var found = ""
    var mtu = -1
    for (var i = 0; i < connections.length; i++) {
      var link = links[connections[i].id]
      if (link && link.up) {
        found = connections[i].id
        mtu = link.mtu
        break
      }
    }
    if (found !== root.activeId) {
      root.activeId = found
      root.activeMtu = mtu
      root.sessionRx = 0
      root.sessionTx = 0
      root.speedRx = 0
      root.speedTx = 0
      root.pingMs = -1
      root._lastStatsMs = 0
      root._baseRx = 0
      root._baseTx = 0
      root._prevRx = 0
      root._prevTx = 0
    } else if (mtu >= 0) {
      root.activeMtu = mtu
    }
    if (root.actionKind !== "") {
      // The helper finished; reality decides whether we are up or down.
      var expectingUp = root.actionKind === "up"
      if (expectingUp && found === root.actionId) root.actionKind = ""
      if (!expectingUp && found !== root.actionId) root.actionKind = ""
    }
    root.statusText = root.activeId !== "" ? "Connected" : (root.backendInstalled ? "Not connected" : "Not installed")
    root.busy = root.actionKind !== ""
  }

  function applyTransfer(raw) {
    var transfer = Model.parseTransfer(raw)
    if (transfer.rx < 0 || transfer.tx < 0) return
    var now = Date.now()
    if (root._lastStatsMs === 0) {
      root._lastStatsMs = now
      root._baseRx = transfer.rx
      root._baseTx = transfer.tx
      root._prevRx = transfer.rx
      root._prevTx = transfer.tx
      return
    }
    var elapsed = Math.max(0.001, (now - root._lastStatsMs) / 1000)
    root._lastStatsMs = now
    root.sessionRx = Math.max(0, transfer.rx - root._baseRx)
    root.sessionTx = Math.max(0, transfer.tx - root._baseTx)
    root.speedRx = Math.max(0, (transfer.rx - root._prevRx) / elapsed)
    root.speedTx = Math.max(0, (transfer.tx - root._prevTx) / elapsed)
    root._prevRx = transfer.rx
    root._prevTx = transfer.tx
  }

  function formatBytes(bytes) {
    return Model.formatBytes(bytes)
  }

  function formatSpeed(bytesPerSecond) {
    return Model.formatSpeed(bytesPerSecond)
  }

  Timer {
    id: refreshTimer
    interval: root.refreshIntervalSec * 1000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Timer {
    id: delayedRefresh
    interval: 500
    repeat: false
    onTriggered: root.refresh()
  }

  Timer {
    // A stuck ping or a hung systemctl (polkit waiting on an agent that never
    // answers) would otherwise freeze the poll forever. This reaps the probes;
    // the tunnel itself is systemd's problem, not ours.
    id: pollWatchdog
    interval: 12000
    repeat: false
    onTriggered: {
      if (linkProcess.running) linkProcess.running = false
      if (statsProcess.running) statsProcess.running = false
      if (pingProcess.running) {
        pingProcess.running = false
        root.pingPending = false
        root.pingMs = -1
      }
    }
  }

  Timer {
    id: errorFade
    interval: 6000
    repeat: false
    onTriggered: root.lastError = ""
  }

  FileView {
    id: connectionsFile
    path: root.connectionsPath
    watchChanges: true
    blockLoading: true
    printErrors: false
    onTextChanged: root.loadConnections()
    onLoaded: root.loadConnections()
  }

  Process {
    id: envCheckProcess
    running: false
    command: []
    stdout: StdioCollector { id: envStdout; waitForEnd: true }
    onExited: function(exitCode) {
      var text = String(envStdout.text || "")
      root.unitsInstalled = text.indexOf("units") >= 0
      root.backendInstalled = text.indexOf("backend") >= 0
      root.checkedEnvironment = true
      if (!root.unitsInstalled) {
        root.lastErrorKey = "omnezia.unitMissing"
        root.lastError = "Tunnel unit or owner record not installed — run omnezia's install.sh"
      } else if (!root.backendInstalled) {
        root.lastErrorKey = "omnezia.backendMissing"
        root.lastError = "amneziawg-go and amneziawg-tools are not installed"
      }
    }
  }

  Process {
    id: versionProcess
    running: false
    command: []
    stdout: StdioCollector { id: versionStdout; waitForEnd: true }
    onExited: function(exitCode) {
      var text = String(versionStdout.text || "").split(/\r?\n/)[0].trim()
      root.backendVersion = exitCode === 0 ? text : ""
    }
  }

  Process {
    id: linkProcess
    running: false
    command: []
    stdout: StdioCollector { id: linkStdout; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode === 0) root.applyLinks(String(linkStdout.text || ""))
      else {
        root.applyLinks("")
        root.lastError = "Could not read the interface list"
      }
      root.busy = root.actionKind !== "" || writeProcess.running || addProcess.running
    }
  }

  Process {
    id: statsProcess
    running: false
    command: []
    stdout: StdioCollector { id: statsStdout; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode === 0) root.applyTransfer(String(statsStdout.text || ""))
      root.busy = root.actionKind !== "" || writeProcess.running || addProcess.running
    }
  }

  Process {
    id: pingProcess
    running: false
    command: []
    stdout: StdioCollector { id: pingStdout; waitForEnd: true }
    onExited: function(exitCode) {
      root.pingPending = false
      if (exitCode === 0) root.pingMs = Model.parsePingOutput(String(pingStdout.text || ""))
      else root.pingMs = -1
    }
  }

  Process {
    id: clipboardProcess
    running: false
    command: []
    stdout: StdioCollector { id: clipboardStdout; waitForEnd: true }
    stderr: StdioCollector { id: clipboardStderr; waitForEnd: true }
    onExited: function(exitCode) {
      root.busy = root.actionKind !== ""
      if (exitCode !== 0) {
        root.lastError = String(clipboardStderr.text || "").trim() || "Clipboard is unreadable"
        errorFade.restart()
        return
      }
      var text = String(clipboardStdout.text || "")
      if (text === "") {
        root.lastError = "Clipboard is empty"
        errorFade.restart()
        return
      }
      root.previewKey(text)
    }
  }

  Process {
    id: tunnelProcess
    running: false
    command: []
    stdout: StdioCollector { id: tunnelStdout; waitForEnd: true }
    stderr: StdioCollector { id: tunnelStderr; waitForEnd: true }
    onExited: function(exitCode) {
      var out = String(tunnelStdout.text || "").trim()
      var err = String(tunnelStderr.text || "").trim()
      if (exitCode !== 0) {
        root.actionKind = ""
        root.actionId = ""
        root.lastError = err !== "" ? err : (out !== "" ? out : "Tunnel command failed")
        errorFade.restart()
        // A delete that was waiting on the teardown goes ahead regardless:
        // leaving a conf file for a tunnel that failed to stop is worse than
        // deleting it.
        if (root._pendingDeleteId !== "") {
          var pending = root._pendingDeleteId
          root._pendingDeleteId = ""
          root._deleteConfPath = ""
          root.deleteNow(pending)
        }
      } else {
        root.lastError = ""
        if (root._pendingDeleteId !== "") {
          var pendingId = root._pendingDeleteId
          root._pendingDeleteId = ""
          root._deleteConfPath = ""
          root.deleteNow(pendingId)
        }
      }
      delayedRefresh.restart()
    }
  }

  Process {
    id: addProcess
    running: false
    command: []
    stderr: StdioCollector { id: addStderr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.lastError = String(addStderr.text || "").trim() || "Could not save the key"
        errorFade.restart()
      } else {
        root.lastError = ""
      }
      root.busy = root.actionKind !== ""
      delayedRefresh.restart()
    }
  }

  Process {
    id: writeProcess
    running: false
    command: []
    stderr: StdioCollector { id: writeStderr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.lastError = String(writeStderr.text || "").trim() || "Could not save the connection list"
        errorFade.restart()
      }
      root.busy = root.actionKind !== ""
      if (root._pendingWrite !== "") runWrite()
    }
  }

  Process {
    id: removeProcess
    running: false
    command: []
    stderr: StdioCollector { id: removeStderr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.lastError = String(removeStderr.text || "").trim() || "Could not remove the key file"
        errorFade.restart()
      }
      root.busy = root.actionKind !== ""
      delayedRefresh.restart()
    }
  }
}
