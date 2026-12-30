import QtQuick
import Quickshell
import Quickshell.Hyprland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Skyfall in the bar. A click or a hotkey opens a field for what should be
// done; it closes at once, so that the app in front has the keyboard again.
// When Skyfall needs a yes or has something to say, a card comes up by itself.
// The card never takes the keyboard: someone who is typing says nothing by it.
Panel {
  id: root
  moduleName: "gatewayweb.skyfall"
  ipcTarget: "gatewayweb.skyfall"

  readonly property string phase: link.phase
  readonly property bool waitsForPerson: ["permission", "confirm", "question", "paused"].indexOf(phase) >= 0
  readonly property bool hasResult: ["answer", "declined", "failed", "stopped", "shown"].indexOf(phase) >= 0
  property bool cardOpen: false
  property bool settingsOpen: false
  // What was asked, the latest last, for the Up key.
  property var asked: []
  property int recall: -1
  property real pulse: 1

  // Every monitor has a bar; the card belongs on the one in use.
  readonly property bool onFocusedScreen: {
    var window = button.QsWindow.window
    var monitor = Hyprland.focusedMonitor
    return !window || !window.screen || !monitor || window.screen.name === monitor.name
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  function closeCard() { cardOpen = false }

  function ask(text, show) {
    text = String(text).trim()
    if (text === "") return
    asked = asked.filter(function(old) { return old !== text }).concat([text]).slice(-30)
    recall = -1
    closeThenSend({ act: "ask", text: text, show: show })
  }

  // The keyboard goes back to the app before Skyfall starts to use it.
  function closeThenSend(call) {
    var wasOpen = root.opened
    root.close()
    root.closeCard()
    if (!wasOpen) return link.send(call.act, call)
    later.call = call
    later.restart()
  }

  function noteNews() {
    if (root.opened) return
    if ((waitsForPerson || hasResult) && onFocusedScreen) {
      cardOpen = true
      if (hasResult) fade.restart()
      else fade.stop()
    } else {
      cardOpen = false
    }
  }

  onPhaseChanged: Qt.callLater(noteNews)
  onOpenedChanged: {
    if (!opened) return
    cardOpen = false
    link.start()
    // Loading the model takes a few seconds; it starts while the person types.
    if (link.connected && !link.busy) link.send("warm")
  }

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }
  Link { id: link }
  Dictation { id: dictation; watching: root.opened }

  Connections {
    target: link
    function onNewsChanged() { if (root.cardOpen && root.hasResult) fade.restart() }
    function onProblemChanged() { if (link.problem !== "" && !root.opened && root.onFocusedScreen) { root.cardOpen = true; fade.restart() } }
  }

  SequentialAnimation on pulse {
    running: root.phase === "working" && Style.duration(1) > 0
    loops: Animation.Infinite
    onStopped: root.pulse = 1
    NumberAnimation { to: 0.35; duration: 500; easing.type: Easing.InOutSine }
    NumberAnimation { to: 1; duration: 500; easing.type: Easing.InOutSine }
  }

  Timer {
    id: later
    property var call: null
    interval: 150
    onTriggered: if (call) { link.send(call.act, call); call = null }
  }

  // Long enough to read it, and longer while the pointer is on it.
  Timer {
    id: fade
    interval: Math.min(30000, 5000 + 60 * String(link.news.text || link.problem || "").length)
    onTriggered: card.containsMouse ? restart() : root.closeCard()
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.waitsForPerson ? "󰘥" : "󰳽"
    active: root.waitsForPerson
    dimmed: !link.connected
    opacity: (dimmed ? 0.45 : 1) * root.pulse
    tooltipText: root.phase === "working"
      ? strings.t("tooltip.working").arg(news.strip(link.news.text).replace(/[<>&]/g, " ").slice(0, 120))
      : strings.t("tooltip")
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton && link.busy) link.send("stop")
      else root.toggle()
    }

  }

  PopupCard {
    id: card
    anchorItem: button
    bar: root.bar
    owner: cardOwner
    open: root.cardOpen && !root.opened
    triggerMode: "hover"
    contentWidth: card.fittedContentWidth(Style.space(340))
    contentHeight: card.fittedContentHeight(news.implicitHeight, Style.space(420))
    // Skyfall waits with a picture of the screen until the card is gone.
    onVisibleChanged: link.tell("card", visible ? "open" : "closed")

    News {
      id: news
      width: parent.width
      service: link
      words: strings
      focusable: false
      onAnswered: function(call) { root.closeThenSend(call) }
      onReplyRequested: root.open()
    }
  }

  QtObject {
    id: cardOwner
    function close() { root.closeCard() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent ? panel.loadedContent.first() : null
    contentWidth: panel.fittedContentWidth(Style.space(420))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(620))

    content: Item {
      id: content
      anchors.fill: parent
      implicitHeight: column.implicitHeight

      function first() { return status.safeButton && status.safeButton.visible ? status.safeButton : field }

      // A dictation through Omarchy's dictation types into this field. When
      // one that changed the field ends while the panel is open, the request
      // is sent without pressing Enter; the typing has to settle first.
      property string beforeDictation: ""
      property bool heardDictation: false
      property bool dictationPending: false

      function dictationChanged() {
        var phase = dictation.phase
        if (!root.opened || !field.visible) {
          heardDictation = false
          dictationPending = false
          settle.stop()
          return
        }
        if (phase === "recording" || phase === "streaming") {
          if (!heardDictation) {
            beforeDictation = field.text
            heardDictation = true
          }
          dictationPending = false
          settle.stop()
        } else if ((phase === "idle" || phase === "") && heardDictation) {
          heardDictation = false
          dictationPending = true
          settle.restart()
        }
      }

      // The backend's stop has finished. For Hex that is after the paste, so
      // the words may arrive later than the state change did.
      function dictationFinished() {
        if (!root.opened || !field.visible) return
        dictationPending = true
        settle.restart()
      }

      Connections {
        target: dictation
        function onPhaseChanged() { content.dictationChanged() }
        function onStopped() { content.dictationFinished() }
      }

      Timer {
        id: settle
        interval: 400
        onTriggered: {
          if (!content.dictationPending) return
          content.dictationPending = false
          if (!root.opened || !field.visible || link.busy) return
          var text = String(field.text).trim()
          if (text === "" || text === content.beforeDictation.trim()) return
          root.ask(text, false)
        }
      }

      Keys.onEscapePressed: root.close()

      Connections {
        target: root
        function onOpenedChanged() {
          if (!root.opened) {
            content.heardDictation = false
            content.dictationPending = false
            settle.stop()
            dictation.reset()
            return
          }
          field.text = ""
          root.recall = -1
          content.beforeDictation = ""
          content.dictationPending = false
          settle.stop()
          // A recording that began before the panel opened still counts.
          content.heardDictation = dictation.listening
          dictation.pollNow()
          Qt.callLater(function() { content.first().forceActiveFocus() })
        }
      }
      Connections {
        target: link
        // A question that comes while the panel is open.
        function onPhaseChanged() { if (root.opened && status.safeButton) Qt.callLater(function() { content.first().forceActiveFocus() }) }
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(10)

        TextField {
          id: field
          width: parent.width
          visible: !link.busy
          placeholderText: root.phase === "question" ? strings.t("answer") : strings.t("ask")
          maximumLength: 4000
          // A backend may type one key at a time, or paste after it is idle.
          onTextChanged: if (settle.running) settle.restart()
          Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
              root.ask(field.text, !!(event.modifiers & Qt.ShiftModifier))
              event.accepted = true
            } else if (event.key === Qt.Key_Up && root.asked.length > 0) {
              root.recall = root.recall < 0 ? root.asked.length - 1 : Math.max(0, root.recall - 1)
              field.text = root.asked[root.recall]
              event.accepted = true
            } else if (event.key === Qt.Key_Down && root.recall >= 0) {
              root.recall = root.recall + 1 < root.asked.length ? root.recall + 1 : -1
              field.text = root.recall < 0 ? "" : root.asked[root.recall]
              event.accepted = true
            }
          }
        }

        News {
          id: status
          width: parent.width
          visible: root.phase !== "idle" || link.problem !== ""
          service: link
          words: strings
          onAnswered: function(call) { root.closeThenSend(call) }
        }

        PlainText {
          width: parent.width
          visible: !link.connected
          text: link.starting ? strings.t("starting") : strings.t("notRunning")
          color: status.dim
          font.pixelSize: Style.font.caption
        }

        Item {
          width: parent.width
          height: Math.max(hint.implicitHeight, actions.implicitHeight)

          PlainText {
            id: hint
            anchors.left: parent.left
            anchors.right: actions.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            text: dictation.available ? strings.t("hint.voice") : strings.t("hint")
            color: status.dim
            font.pixelSize: Style.font.caption
          }
          Row {
            id: actions
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(6)

            PanelActionButton {
              id: mic
              visible: dictation.available && field.visible
              enabled: !dictation.writing
              iconText: "󰍬"
              foreground: dictation.listening ? Commons.Color.accent : Commons.Color.foreground
              tooltipText: dictation.listening ? strings.t("dictate.listening")
                : dictation.writing ? strings.t("dictate.writing") : strings.t("dictate")
              onClicked: {
                dictation.toggle()
                // The pointer clicked a button; the words still go in the field.
                Qt.callLater(function() { field.forceActiveFocus() })
              }
            }
            PanelActionButton {
              id: gear
              iconText: "󰒓"
              tooltipText: strings.t("settings")
              focusable: true
              onClicked: root.settingsOpen = !root.settingsOpen
            }
          }
        }

        Column {
          width: parent.width
          spacing: Style.space(8)
          visible: root.settingsOpen && link.connected

          PanelSeparator { width: parent.width }

          PlainText { text: strings.t("policy"); color: status.dim; font.pixelSize: Style.font.caption }
          ButtonGroup {
            fontSize: Style.font.caption
            options: [
              { value: "ask", label: strings.t("policy.ask") },
              { value: "always", label: strings.t("policy.always") },
              { value: "showOnly", label: strings.t("policy.showOnly") }
            ]
            value: link.news.policy
            onChanged: function(value) { link.send("policy", { value: value }) }
          }
          PlainText {
            width: parent.width
            text: strings.t(link.news.policy === "neverAsk" ? "policy.neverNote" : "policy.note")
            color: status.dim
            font.pixelSize: Style.font.caption
          }

          PlainText { text: strings.t("agents"); color: status.dim; font.pixelSize: Style.font.caption }
          ButtonGroup {
            fontSize: Style.font.caption
            options: [
              { value: "off", label: strings.t("agents.off") },
              { value: "look", label: strings.t("agents.look") },
              { value: "act", label: strings.t("agents.act") }
            ]
            value: link.news.agents
            onChanged: function(value) { link.send("agents", { value: value }) }
          }

          PlainText {
            width: parent.width
            visible: !!link.news.model
            text: strings.t("model").arg(status.strip(link.news.model))
            color: status.dim
            font.pixelSize: Style.font.caption
          }
        }
      }
    }
  }
}
