import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root

  moduleName: "io.github.datbuiquoc035.omastash"

  readonly property var service: bar && bar.shell
    ? bar.shell.serviceFor("io.github.datbuiquoc035.omastash") : null
  readonly property int shelfCount: service ? service.shelfCount : 0
  readonly property bool shelfOpen: service ? service.shelfVisible : false
  readonly property color fg: bar ? bar.barForeground : Commons.Color.foreground
  readonly property color accentColor: Commons.Color.accent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  onServiceChanged: if (service) service.applySettings(root.settings)
  onSettingsChanged: if (service) service.applySettings(root.settings)

  implicitWidth: row.implicitWidth + Style.space(12)
  implicitHeight: barSize

  DropArea {
    id: barDrop
    anchors.fill: parent
    onDropped: function(drop) {
      if (root.service && root.service.stashDroppedData(drop)) {
        drop.acceptProposedAction()
      }
    }
  }

  Rectangle {
    anchors.fill: parent
    anchors.margins: Style.space(2)
    radius: Math.max(0, Style.cornerRadius - Style.space(2))
    color: {
      if (barDrop.containsDrag) return Util.alpha(root.accentColor, 0.28)
      if (root.shelfOpen) return Util.alpha(root.accentColor, 0.16)
      if (mouseArea.containsMouse) return Util.alpha(root.fg, 0.1)
      return "transparent"
    }
    border.width: barDrop.containsDrag ? Style.spacing.hairline : 0
    border.color: root.accentColor
  }

  Row {
    id: row
    anchors.centerIn: parent
    spacing: Style.space(4)

    Text {
      text: "\u{f02c6}"
      color: (barDrop.containsDrag || root.shelfOpen || root.shelfCount > 0) ? root.accentColor : root.fg
      font.family: root.fontFamily
      font.pixelSize: Style.font.iconSmall
      anchors.verticalCenter: parent.verticalCenter
    }

    Text {
      visible: root.shelfCount > 0 && !root.vertical
      textFormat: Text.PlainText
      text: String(root.shelfCount)
      color: root.fg
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
      anchors.verticalCenter: parent.verticalCenter
    }
  }

  MouseArea {
    id: mouseArea
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
    cursorShape: Qt.PointingHandCursor
    onEntered: {
      if (root.bar && typeof root.bar.showTooltip === "function") {
        root.bar.showTooltip(root, "OmaStash (" + root.shelfCount + " staged)\nLeft: Shelf · Right: Studio · Drop files to stash")
      }
    }
    onExited: {
      if (root.bar && typeof root.bar.hideTooltip === "function") {
        root.bar.hideTooltip(root)
      }
    }
    onClicked: function(mouse) {
      if (!root.service) return
      if (mouse.button === Qt.RightButton) root.service.toggleStudio()
      else if (mouse.button === Qt.MiddleButton) root.service.stashClipboardNow()
      else root.service.toggleShelf()
    }
  }
}
