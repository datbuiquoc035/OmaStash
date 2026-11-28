import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../lib/Sanitize.js" as Sanitize

Item {
  id: card

  required property var itemData
  property bool selected: false
  property bool compact: false
  property int shortcutIndex: -1
  property color background: Commons.Color.menu.background
  property color foreground: Commons.Color.menu.text
  property color selectedBackground: Commons.Color.menu.selectedBackground
  property color selectedText: Commons.Color.menu.selectedText
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.menuFamily

  signal activated()
  signal copyClicked()
  signal toggleStashClicked()
  signal removeClicked()
  signal dragStarted()
  signal dragEnded()

  readonly property string itemKind: itemData ? String(itemData.kind || "text") : "text"
  readonly property bool isImage: itemKind === "image"
  readonly property bool isFile: itemKind === "file" || isImage
  readonly property bool isPinned: !!(itemData && itemData.pinned)
  readonly property bool isStashed: !!(itemData && itemData.stashed)
  readonly property var swatches: (itemData && Array.isArray(itemData.colors)) ? itemData.colors : []

  function kindIcon() {
    if (itemKind === "image") return "\u{f021f}"
    if (itemKind === "file") return itemData && itemData.isDir ? "\u{f024b}" : "\u{f0214}"
    if (itemKind === "url") return "\u{f0339}"
    if (itemKind === "color") return "\u{f03d8}"
    return "\u{f021a}"
  }

  function kindColor() {
    if (isImage) return accent
    if (itemKind === "url") return accent
    if (itemKind === "color" && swatches.length > 0) return swatches[0]
    return Util.alpha(foreground, 0.72)
  }

  implicitHeight: compact ? Style.space(52) : Style.space(58)

  Rectangle {
    anchors.fill: parent
    radius: Math.max(0, Style.cornerRadius - Style.space(2))
    color: card.selected
      ? card.selectedBackground
      : (hoverArea.containsMouse ? Util.alpha(card.foreground, 0.06) : "transparent")
    border.width: card.selected ? Style.spacing.hairline : 0
    border.color: card.selected ? Util.alpha(card.accent, 0.45) : "transparent"
  }

  Rectangle {
    width: Style.space(3)
    height: parent.height - Style.space(10)
    anchors.verticalCenter: parent.verticalCenter
    anchors.left: parent.left
    radius: Style.space(2)
    color: card.accent
    visible: card.selected
  }

  Item {
    id: dragProxy
    width: thumbBox.width
    height: thumbBox.height
    x: thumbBox.x
    y: thumbBox.y

    Drag.dragType: Drag.Automatic
    Drag.supportedActions: Qt.CopyAction
    Drag.mimeData: card.isFile && card.itemData && card.itemData.path
      ? ({ "text/uri-list": Sanitize.fileUri(card.itemData.path) + "\n" })
      : ({ "text/plain": card.itemData ? String(card.itemData.text || "") : "" })
    Drag.active: hoverArea.drag.active
    Drag.hotSpot.x: width / 2
    Drag.hotSpot.y: height / 2
    Drag.onActiveChanged: {
      if (Drag.active) card.dragStarted()
      else card.dragEnded()
    }
  }

  MouseArea {
    id: hoverArea
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    cursorShape: hoverArea.drag.active ? Qt.ClosedHandCursor : Qt.PointingHandCursor
    drag.target: dragProxy
    drag.threshold: Style.space(6)
    onPressed: thumbBox.grabToImage(function(res) { dragProxy.Drag.imageSource = res.url })
    onClicked: function(mouse) {
      if (mouse.button === Qt.RightButton) card.copyClicked()
      else card.activated()
    }
    onDoubleClicked: card.copyClicked()
  }

  Row {
    id: contentRow
    anchors.fill: parent
    anchors.leftMargin: Style.spacing.md + Style.space(4)
    anchors.rightMargin: Style.spacing.md
    spacing: Style.spacing.md

    Rectangle {
      id: thumbBox
      width: card.compact ? Style.space(34) : Style.space(38)
      height: card.compact ? Style.space(34) : Style.space(38)
      anchors.verticalCenter: parent.verticalCenter
      radius: Math.max(0, Style.cornerRadius - Style.space(3))
      color: Util.alpha(card.foreground, 0.06)
      clip: true

      Text {
        anchors.centerIn: parent
        visible: !thumbImg.visible
        text: card.kindIcon()
        color: card.kindColor()
        font.family: card.fontFamily
        font.pixelSize: Style.font.iconLarge
      }

      Image {
        id: thumbImg
        anchors.fill: parent
        visible: card.isImage && status === Image.Ready
        source: card.isImage && card.itemData && card.itemData.path ? Sanitize.fileUri(card.itemData.path) : ""
        sourceSize.width: width * 2
        sourceSize.height: height * 2
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: false
      }
    }

    Column {
      id: textCol
      width: Math.max(Style.space(60), contentRow.width - thumbBox.width - trailingRow.width - contentRow.spacing * 2)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: Sanitize.oneLine(card.itemData ? card.itemData.title : "", 96)
        color: card.selected ? card.selectedText : card.foreground
        font.family: card.fontFamily
        font.pixelSize: card.compact ? Style.font.bodySmall : Style.font.body
        font.bold: true
        elide: Text.ElideRight
      }

      Row {
        width: parent.width
        spacing: Style.spacing.xs

        Repeater {
          model: card.swatches.slice(0, 4)
          delegate: Rectangle {
            required property string modelData
            width: Style.space(9)
            height: Style.space(9)
            radius: width / 2
            color: modelData
            border.width: Style.spacing.hairline
            border.color: Util.alpha(card.foreground, 0.3)
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        Text {
          textFormat: Text.PlainText
          text: Sanitize.oneLine(card.itemData ? card.itemData.subtitle : "", 60)
            + (card.itemData && card.itemData.updatedAt ? " · " + Sanitize.relativeAge(card.itemData.updatedAt, Date.now()) : "")
          color: Util.alpha(card.foreground, 0.6)
          font.family: card.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
          anchors.verticalCenter: parent.verticalCenter
        }
      }
    }

    Row {
      id: trailingRow
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.spacing.xs

      Text {
        visible: card.isPinned
        text: "\u{f0403}"
        color: card.accent
        font.family: card.fontFamily
        font.pixelSize: Style.font.iconSmall
        anchors.verticalCenter: parent.verticalCenter
      }

      Text {
        visible: !card.compact && card.isStashed
        text: "\u{f02c6}"
        color: card.accent
        font.family: card.fontFamily
        font.pixelSize: Style.font.iconSmall
        anchors.verticalCenter: parent.verticalCenter
      }

      Text {
        visible: !card.compact && card.shortcutIndex >= 0 && card.shortcutIndex < 9
        textFormat: Text.PlainText
        text: String(card.shortcutIndex + 1)
        color: Util.alpha(card.foreground, 0.45)
        font.family: card.fontFamily
        font.pixelSize: Style.font.caption
        anchors.verticalCenter: parent.verticalCenter
      }

      Rectangle {
        visible: card.compact && hoverArea.containsMouse
        width: Style.space(22)
        height: Style.space(22)
        radius: Style.space(4)
        color: copyBtnArea.containsMouse ? Util.alpha(card.accent, 0.2) : "transparent"
        anchors.verticalCenter: parent.verticalCenter

        Text {
          anchors.centerIn: parent
          text: "\u{f018f}"
          color: card.foreground
          font.family: card.fontFamily
          font.pixelSize: Style.font.iconSmall
        }
        MouseArea {
          id: copyBtnArea
          anchors.fill: parent
          hoverEnabled: true
          onClicked: card.copyClicked()
        }
      }

      Rectangle {
        visible: card.compact && hoverArea.containsMouse
        width: Style.space(22)
        height: Style.space(22)
        radius: Style.space(4)
        color: rmBtnArea.containsMouse ? Util.alpha(Commons.Color.urgent, 0.22) : "transparent"
        anchors.verticalCenter: parent.verticalCenter

        Text {
          anchors.centerIn: parent
          text: "\u{f0156}"
          color: Commons.Color.urgent
          font.family: card.fontFamily
          font.pixelSize: Style.font.iconSmall
        }
        MouseArea {
          id: rmBtnArea
          anchors.fill: parent
          hoverEnabled: true
          onClicked: card.toggleStashClicked()
        }
      }
    }
  }
}
