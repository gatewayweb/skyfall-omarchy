import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// What goes on, and the buttons that belong to it. The panel and the card that
// comes up by itself both show it.
Column {
  id: root

  required property var service
  required property var words
  // The card takes no keyboard, so nothing in it can have the focus.
  property bool focusable: true
  property bool showRequest: true

  // Before an answer is sent: a panel closes, and the app gets the keyboard back.
  signal answered(var send)
  signal replyRequested()

  readonly property var news: service.news
  readonly property string phase: news.phase
  readonly property color dim: Qt.darker(Commons.Color.popups.text, 1.5)
  // The button that changes nothing: Enter lands there first.
  readonly property Item safeButton: phase === "permission" ? showButton : phase === "confirm" ? cancelButton : null

  function strip(text) { return String(text === undefined || text === null ? "" : text).slice(0, 4000) }

  readonly property string headline: {
    if (service.problem !== "") return service.problem
    switch (phase) {
    case "permission": return words.t("allow.question").arg(strip(news.app) || words.t("allow.anyApp"))
    case "confirm": return strip(news.action) || words.t("confirm.question")
    case "paused": return words.t("phase.paused").arg(strip(news.text))
    case "shown": return words.t("phase.shown").arg(strip(news.text))
    case "stopped": return strip(news.text) || words.t("phase.stopped")
    case "failed": return strip(news.text) || words.t("phase.failed")
    case "done": return words.t("phase.done")
    case "working": return strip(news.text) || words.t("phase.working")
    default: return strip(news.text)
    }
  }

  spacing: Style.space(8)

  PlainText {
    width: parent.width
    visible: root.showRequest && text !== ""
    text: root.strip(root.news.request)
    color: root.dim
    font.pixelSize: Style.font.caption
    maximumLineCount: 2
    elide: Text.ElideRight
  }

  PlainText {
    width: parent.width
    visible: text !== ""
    text: root.news.by ? root.words.t("by").arg(root.strip(root.news.by)) : ""
    color: root.dim
    font.pixelSize: Style.font.caption
  }

  Column {
    width: parent.width
    spacing: Style.space(3)
    visible: root.service.busy && steps.count > 0

    Repeater {
      id: steps
      model: root.news.steps.slice(-5)

      Row {
        required property var modelData
        width: parent.width
        spacing: Style.space(6)

        PlainText {
          width: Style.space(16)
          text: modelData.state === "done" ? "󰄬" : "·"
          color: root.dim
          horizontalAlignment: Text.AlignHCenter
        }
        PlainText {
          width: parent.width - Style.space(22)
          text: root.strip(modelData.title)
          color: modelData.state === "now" ? Commons.Color.popups.text : root.dim
          wrapMode: Text.NoWrap
          elide: Text.ElideRight
        }
      }
    }
  }

  PlainText {
    width: parent.width
    visible: text !== ""
    text: root.headline
    font.bold: root.phase === "permission" || root.phase === "confirm"
    maximumLineCount: 14
    elide: Text.ElideRight
  }

  PlainText {
    width: parent.width
    visible: text !== ""
    text: root.phase !== "confirm" && root.phase !== "permission" ? ""
      : [root.news.isPointedAt === true ? root.words.t("confirm.pointed") : "", root.strip(root.news.doubt)].filter(Boolean).join("\n")
    color: root.dim
  }

  Flow {
    width: parent.width
    spacing: Style.space(6)
    visible: root.phase === "permission"

    Button {
      id: showButton
      text: root.words.t("allow.show")
      bordered: true
      focusable: root.focusable
      onClicked: root.answered({ act: "allow", value: "show", request: root.news.id })
    }
    Button {
      text: root.words.t("allow.once")
      bordered: true
      focusable: root.focusable
      onClicked: root.answered({ act: "allow", value: "once", request: root.news.id })
    }
    Button {
      text: root.words.t("allow.always")
      visible: root.news.canAlways === true
      bordered: true
      focusable: root.focusable
      onClicked: root.answered({ act: "allow", value: "always", request: root.news.id })
    }
    Button {
      text: root.words.t("confirm.no")
      focusable: root.focusable
      onClicked: root.answered({ act: "stop" })
    }
  }

  Flow {
    width: parent.width
    spacing: Style.space(6)
    visible: root.phase === "confirm"

    Button {
      id: cancelButton
      text: root.words.t("confirm.no")
      bordered: true
      focusable: root.focusable
      onClicked: root.answered({ act: "stop" })
    }
    Button {
      text: root.words.t("confirm.yes")
      bordered: true
      focusable: root.focusable
      onClicked: root.answered({ act: "confirm", request: root.news.id })
    }
  }

  Flow {
    width: parent.width
    spacing: Style.space(6)
    visible: root.phase === "question"

    Button {
      text: root.words.t("yes")
      visible: root.news.yesNo === true
      bordered: true
      focusable: root.focusable
      onClicked: root.answered({ act: "answer", value: "yes" })
    }
    Button {
      text: root.words.t("no")
      visible: root.news.yesNo === true
      bordered: true
      focusable: root.focusable
      onClicked: root.answered({ act: "answer", value: "no" })
    }
    Button {
      // In the panel the text field is right above.
      text: root.words.t("reply")
      visible: !root.focusable
      bordered: true
      onClicked: root.replyRequested()
    }
  }

  Flow {
    width: parent.width
    spacing: Style.space(6)
    visible: root.phase === "working" || root.phase === "paused"

    Button {
      text: root.words.t("resume")
      visible: root.phase === "paused"
      bordered: true
      focusable: root.focusable
      onClicked: root.answered({ act: "resume" })
    }
    Button {
      text: root.words.t("stop")
      bordered: true
      focusable: root.focusable
      onClicked: root.answered({ act: "stop" })
    }
  }

  Button {
    text: root.words.t("undo")
    visible: root.phase === "done" && !!root.news.undo
    bordered: true
    focusable: root.focusable
    onClicked: root.answered({ act: "undo" })
  }
}
