import QtQuick
import Quickshell
import Quickshell.Io

// Omarchy's dictation (Voxtype) as the panel sees it.
//
// Voxtype writes idle, recording, streaming or transcribing into
// $XDG_RUNTIME_DIR/voxtype/state, and types what was said into the focused
// field with wtype. The panel starts and stops it from the mic button, and
// sends the request when a dictation that changed the field has ended.
QtObject {
  id: root

  readonly property string statePath: Quickshell.env("XDG_RUNTIME_DIR") + "/voxtype/state"
  // idle, recording, streaming, transcribing; "" while voxtype is not running.
  property string phase: ""
  // The daemon wrote its state file, so dictation can be used.
  property bool available: false
  readonly property bool listening: phase === "recording" || phase === "streaming"
  readonly property bool writing: phase === "transcribing"

  function toggle() {
    if (available && !toggler.running) toggler.running = true
  }

  property Process toggler: Process {
    command: ["voxtype", "record", "toggle"]
  }

  function take(text) {
    // The daemon rewrites the file in place; a read can catch it empty.
    var next = String(text || "").trim()
    if (next === "") return
    available = true
    if (next !== phase) phase = next
  }

  property FileView stateFile: FileView {
    path: root.statePath
    watchChanges: true
    printErrors: false
    onLoaded: root.take(text())
    onLoadFailed: { root.available = false; root.phase = "" }
    onFileChanged: reload()
  }

  // inotify can miss a rewrite; half a second is quick enough for a button.
  property Timer poll: Timer {
    interval: 500
    running: true
    repeat: true
    onTriggered: stateFile.reload()
  }
}
