import QtQuick
import qs.Commons
import qs.Commons as Commons

// What a page or a model wrote is shown as it is, and never read as markup.
Text {
  textFormat: Text.PlainText
  color: Commons.Color.popups.text
  font.family: Style.font.family
  font.pixelSize: Style.font.body
  wrapMode: Text.Wrap
}
