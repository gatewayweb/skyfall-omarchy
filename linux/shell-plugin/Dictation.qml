import QtQuick
import Quickshell
import Quickshell.Io

// Omarchy's dictation as the panel sees it.
//
// Omarchy picks one backend in ~/.config/omarchy/defaults/dictation and
// controls it through `omarchy-dictation start|stop|toggle`. Voxtype writes
// idle, recording, streaming or transcribing into $XDG_RUNTIME_DIR/voxtype/state;
// Hex and Superwhisper are asked for their state while the panel is open.
// Each backend types what was said into the focused field in its own way.
// The panel starts and stops dictation from the mic button, and sends the
// request when a dictation that changed the field has ended.
QtObject {
  id: root

  readonly property string runtime: Quickshell.env("XDG_RUNTIME_DIR")
  readonly property string configHome: Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")
  readonly property string statePath: runtime + "/voxtype/state"
  readonly property string backendPath: configHome + "/omarchy/defaults/dictation"
  readonly property string finishedPath: runtime + "/skyfall/dictation-finished"
  // Backends this panel knows how to follow. Others leave the mic button hidden.
  readonly property var known: ["voxtype", "hex", "superwhisper"]

  // idle, recording, streaming, transcribing; "" when nothing runs or nothing
  // has been asked yet.
  property string phase: ""
  // voxtype, hex or superwhisper, from Omarchy's chosen backend.
  property string backend: ""
  // The backend's program is installed (and, for Voxtype, its daemon runs).
  property bool available: false
  // The panel is open, so the polled backends are worth asking.
  property bool watching: false
  // The last toggle was a stop, so its end can send the request.
  property bool stopping: false
  readonly property bool listening: phase === "recording" || phase === "streaming"
  readonly property bool writing: phase === "transcribing"

  // Emitted when a stop has finished its work (for Hex, after the paste).
  signal stopped()

  function toggle() {
    if (!available || toggler.running) return
    stopping = listening || writing
    // Hex and Superwhisper report a start a moment later; show it at once.
    if (backend !== "voxtype" && !stopping) phase = "recording"
    toggler.running = true
  }

  function reset() {
    if (backend !== "voxtype") phase = ""
  }

  function pollNow() {
    if (!watching || backend === "" || backend === "voxtype") return
    if (backend === "hex" && !hexStatus.running) hexStatus.running = true
    else if (backend === "superwhisper" && !swStatus.running) swStatus.running = true
  }

  function takeBackend(text) {
    var name = String(text || "").trim().split(/\s+/)[0] || ""
    if (name === backend) return
    backend = name
    phase = ""
    available = false
    if (name === "voxtype") stateFile.reload()
    else if (known.indexOf(name) >= 0) probe.running = true
  }

  // Voxtype's state file.
  function take(text) {
    if (backend !== "voxtype") return
    // The daemon rewrites the file in place; a read can catch it empty.
    var next = String(text || "").trim()
    if (next === "") return
    available = true
    if (next !== phase) phase = next
  }

  // Hex: capture.state is recording, transcribing, idle or unknown, and
  // capture.recording is "dictation" while it records.
  function takeHex(text) {
    if (backend !== "hex" || !watching) return
    var answer
    try { answer = JSON.parse(String(text || "").trim()) } catch (e) { answer = null }
    var capture = answer && answer.capture ? answer.capture : {}
    var next = capture.state === "recording" && capture.recording === "dictation" ? "recording"
      : capture.state === "transcribing" ? "transcribing"
      : "idle"
    if (next !== phase) phase = next
  }

  // Superwhisper: phase is recording, stopping, transcribing, vocabulary,
  // cleaning, delivering, idle or warming.
  function takeSuperwhisper(text) {
    if (backend !== "superwhisper" || !watching) return
    var answer
    try { answer = JSON.parse(String(text || "").trim()) } catch (e) { answer = null }
    var value = answer && typeof answer.phase === "string" ? answer.phase : "idle"
    var next = value === "recording" ? "recording"
      : ["stopping", "transcribing", "vocabulary", "cleaning", "delivering"].indexOf(value) >= 0 ? "transcribing"
      : "idle"
    if (next !== phase) phase = next
  }

  // The helper behind Super+Ctrl+Shift+Y writes this after stopping, once
  // the backend's stop command has finished.
  property bool finishedReady: false
  property string lastFinished: ""
  function takeFinished(text) {
    var next = String(text || "").trim()
    if (!finishedReady) {
      finishedReady = true
      lastFinished = next
      return
    }
    if (next !== "" && next !== lastFinished) {
      lastFinished = next
      stopped()
    }
  }

  property FileView backendFile: FileView {
    path: root.backendPath
    watchChanges: true
    printErrors: false
    onLoaded: root.takeBackend(text())
    onLoadFailed: root.takeBackend("")
    onFileChanged: reload()
  }

  property FileView stateFile: FileView {
    path: root.statePath
    watchChanges: true
    printErrors: false
    onLoaded: root.take(text())
    onLoadFailed: {
      if (root.backend === "voxtype") {
        root.available = false
        root.phase = ""
      }
    }
    onFileChanged: reload()
  }

  property FileView finishedFile: FileView {
    path: root.finishedPath
    watchChanges: true
    printErrors: false
    onLoaded: root.takeFinished(text())
    onLoadFailed: {
      root.finishedReady = true
      root.lastFinished = ""
    }
    onFileChanged: reload()
  }

  // Whether the chosen backend's program is there.
  property Process probe: Process {
    command: ["sh", "-c", "command -v \"$1\" >/dev/null 2>&1", "skyfall-dictation", root.backend]
    onExited: function(code) {
      if (root.backend === "voxtype") return
      root.available = code === 0 && root.known.indexOf(root.backend) >= 0
    }
  }

  property Process toggler: Process {
    command: ["omarchy-dictation", "toggle"]
    onExited: function(code) {
      var wasStopping = root.stopping
      root.stopping = false
      if (root.backend === "voxtype") return
      root.pollNow()
      if (wasStopping) root.stopped()
    }
  }

  property Process hexStatus: Process {
    command: ["hex", "status", "--json"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.takeHex(text)
    }
    onExited: function(code) {
      if (root.backend === "hex" && root.watching && code !== 0 && root.phase !== "") root.phase = "idle"
    }
  }

  property Process swStatus: Process {
    command: ["superwhisper", "status"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.takeSuperwhisper(text)
    }
    onExited: function(code) {
      if (root.backend === "superwhisper" && root.watching && code !== 0 && root.phase !== "") root.phase = "idle"
    }
  }

  // inotify can miss a rewrite, and Hex and Superwhisper have no file to watch.
  property Timer poll: Timer {
    interval: 300
    running: root.watching && root.backend !== "" && root.backend !== "voxtype"
    repeat: true
    onTriggered: root.pollNow()
  }
}
