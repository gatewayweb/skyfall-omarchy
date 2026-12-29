import QtQuick
import Quickshell
import Quickshell.Io

// The connection to the program that acts. It sends its whole state each time
// something changed, so there is nothing to ask for in between.
Item {
  id: root
  visible: false

  readonly property var idle: ({ phase: "idle", steps: [], policy: "ask", agents: "off", model: "" })
  property var news: idle
  readonly property bool connected: socket.connected
  // Why the last thing asked was refused.
  property string problem: ""
  property bool starting: false
  // Sent once the connection is there.
  property var waiting: []
  property int attempt: 0

  readonly property string phase: news.phase
  readonly property bool busy: ["working", "paused", "permission", "confirm"].indexOf(phase) >= 0

  function send(act, more) {
    var call = more || {}
    call.act = act
    problem = ""
    if (socket.connected) {
      socket.write(JSON.stringify(call) + "\n")
      socket.flush()
    } else {
      waiting = waiting.concat([call])
      start()
    }
  }

  // News for the service that nobody waits for.
  function tell(act, value) {
    if (!socket.connected) return
    socket.write(JSON.stringify({ act: act, value: value }) + "\n")
    socket.flush()
  }

  // The service starts with the session; this is for when it was ended.
  function start() {
    if (socket.connected || starting) return
    starting = true
    attempt = 0
    launch.running = true
    retry.restart()
  }

  function take(line) {
    if (line.length > 200000) return
    var answer
    try { answer = JSON.parse(line) } catch (e) { return }
    if (!answer || typeof answer !== "object") return
    if (typeof answer.phase === "string") {
      if (!Array.isArray(answer.steps)) answer.steps = []
      news = answer
    } else if (typeof answer.error === "string") {
      problem = answer.error.slice(0, 400)
    }
  }

  Process {
    id: launch
    command: ["systemctl", "--user", "start", "skyfall.service"]
  }

  Socket {
    id: socket
    path: Quickshell.env("XDG_RUNTIME_DIR") + "/skyfall/control.sock"
    parser: SplitParser { onRead: function(line) { root.take(line) } }
    onConnectionStateChanged: {
      if (connected) {
        root.starting = false
        root.attempt = 0
        write('{"act":"watch"}\n')
        for (var i = 0; i < root.waiting.length; i++) write(JSON.stringify(root.waiting[i]) + "\n")
        flush()
        root.waiting = []
      } else {
        root.news = root.idle
        retry.restart()
      }
    }
    onError: if (!connected) retry.restart()
  }

  // Soon at first, for the start of the session and a new version; then it
  // gives up until the panel is opened.
  Timer {
    id: retry
    interval: Math.min(8000, 250 * Math.pow(2, root.attempt))
    onTriggered: {
      if (socket.connected) return
      root.attempt++
      if (root.attempt > 8) {
        root.starting = false
        root.waiting = []
        return
      }
      socket.connected = false
      socket.connected = true
    }
  }

  Component.onCompleted: socket.connected = true
}
