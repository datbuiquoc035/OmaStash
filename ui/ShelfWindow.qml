import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../lib/Sanitize.js" as Sanitize

PanelWindow {
  id: shelf

  required property var service

  readonly property bool isRight: service.shelfEdge !== "left"
  readonly property var shelfModel: service.shelfItems
  readonly property int shelfWidth: Style.space(296)
  readonly property int maxListHeight: Style.space(340)
  readonly property int computedHeight: headerBox.height + bundleRow.height + listWrap.height + footerBox.height + Style.spacing.md * 2 + Style.space(12)

  property bool draggingOut: false

  readonly property var targetScreen: {
    var mon = Hyprland.focusedMonitor
    var name = mon ? String(mon.name || "") : ""
    for (var i = 0; i < Quickshell.screens.length; i++) {
      if (Quickshell.screens[i].name === name) return Quickshell.screens[i]
    }
    return Quickshell.screens.length > 0 ? Quickshell.screens[0] : null
  }

  function bundleMimeData() {
    var uris = []
    var texts = []
    for (var i = 0; i < shelfModel.length; i++) {
      var it = shelfModel[i]
      if (it.path) uris.push(Sanitize.fileUri(it.path))
      else if (it.text) texts.push(it.text)
    }
    if (uris.length > 0) return ({ "text/uri-list": uris.join("\n") + "\n" })
    return ({ "text/plain": texts.join("\n\n") })
  }

  visible: service.shelfVisible && !!targetScreen
  screen: targetScreen
  anchors {
    right: isRight
    left: !isRight
  }
  margins {
    right: isRight ? Style.gapsOut : 0
    left: !isRight ? Style.gapsOut : 0
  }
  implicitWidth: shelfWidth
  implicitHeight: Math.max(Style.space(180), computedHeight)
  color: "transparent"
  exclusionMode: ExclusionMode.Ignore
  WlrLayershell.namespace: "omastash-shelf"
  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

  BorderSurface {
    id: card
    anchors.fill: parent
    radius: Style.cornerRadius
    color: Commons.Color.menu.background
    borderSpec: dropZone.containsDrag
      ? Border.uniformSpec(Commons.Color.accent, Math.max(2, Style.space(2)))
      : Border.surfaceSpec("menu", "border", Commons.Color.menu.border, Math.max(1, Style.space(2)))
    padding: Style.spacing.md

    DropArea {
      id: dropZone
      anchors.fill: parent
      onDropped: function(drop) {
        if (service.stashDroppedData(drop)) drop.acceptProposedAction()
      }
    }

    Column {
      anchors.fill: parent
      anchors.margins: Style.spacing.md
      spacing: Style.spacing.sm

      Item {
        id: headerBox
        width: parent.width
        height: Style.space(28)

        Row {
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.spacing.sm

          Text {
            text: "\u{f02c6}"
            color: Commons.Color.accent
            font.family: Style.font.menuFamily
            font.pixelSize: Style.font.icon
            anchors.verticalCenter: parent.verticalCenter
          }

          Text {
            textFormat: Text.PlainText
            text: "OmaStash (" + service.shelfCount + ")"
            color: Commons.Color.menu.text
            font.family: Style.font.menuFamily
            font.pixelSize: Style.font.body
            font.bold: true
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        Row {
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.spacing.xs

          component HeaderIcon: Rectangle {
            property string glyph: ""
            property bool danger: false
            signal clicked()
            width: Style.space(24)
            height: Style.space(24)
            radius: Math.max(0, Style.cornerRadius - Style.space(3))
            color: hMouse.containsMouse
              ? Util.alpha(danger ? Commons.Color.urgent : Commons.Color.accent, 0.16)
              : "transparent"
            Text {
              anchors.centerIn: parent
              text: glyph
              color: danger && hMouse.containsMouse ? Commons.Color.urgent : Commons.Color.menu.text
              font.family: Style.font.menuFamily
              font.pixelSize: Style.font.iconSmall
            }
            MouseArea {
              id: hMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: parent.clicked()
            }
          }

          HeaderIcon {
            glyph: "\u{f04e1}"
            onClicked: shelf.service.flipShelfEdge()
          }
          HeaderIcon {
            glyph: "\u{f0349}"
            onClicked: shelf.service.openStudio()
          }
          HeaderIcon {
            visible: shelf.service.shelfCount > 0
            glyph: "\u{f01b4}"
            danger: true
            onClicked: shelf.service.clearShelf()
          }
          HeaderIcon {
            glyph: "\u{f0156}"
            onClicked: shelf.service.hideShelf()
          }
        }
      }

      Rectangle {
        id: bundleRow
        width: parent.width
        height: shelf.shelfCount > 0 ? Style.space(30) : 0
        visible: shelf.shelfCount > 0
        radius: Math.max(0, Style.cornerRadius - Style.space(2))
        color: bundleMouse.containsMouse
          ? Util.alpha(Commons.Color.accent, 0.22)
          : Util.alpha(Commons.Color.accent, 0.12)
        border.width: Style.spacing.hairline
        border.color: Util.alpha(Commons.Color.accent, 0.45)

        Item {
          id: bundleProxy
          anchors.fill: parent
          Drag.dragType: Drag.Automatic
          Drag.supportedActions: Qt.CopyAction
          Drag.mimeData: shelf.bundleMimeData()
          Drag.active: bundleMouse.drag.active
          Drag.hotSpot.x: width / 2
          Drag.hotSpot.y: height / 2
          Drag.onActiveChanged: shelf.draggingOut = Drag.active
        }

        Row {
          anchors.centerIn: parent
          spacing: Style.spacing.sm

          Text {
            text: "\u{f01dd}"
            color: Commons.Color.accent
            font.family: Style.font.menuFamily
            font.pixelSize: Style.font.iconSmall
            anchors.verticalCenter: parent.verticalCenter
          }
          Text {
            textFormat: Text.PlainText
            text: "Drag all (" + shelf.shelfCount + ") or click to copy"
            color: Commons.Color.menu.text
            font.family: Style.font.menuFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        MouseArea {
          id: bundleMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: drag.active ? Qt.ClosedHandCursor : Qt.OpenHandCursor
          drag.target: bundleProxy
          drag.threshold: Style.space(5)
          onPressed: bundleRow.grabToImage(function(res) { bundleProxy.Drag.imageSource = res.url })
          onClicked: shelf.service.copyAllShelfUris()
        }
      }

      Item {
        id: listWrap
        width: parent.width
        height: shelf.shelfCount === 0
          ? Style.space(96)
          : Math.min(shelf.maxListHeight, shelf.shelfCount * Style.space(54))

        Column {
          visible: shelf.shelfCount === 0
          anchors.centerIn: parent
          spacing: Style.spacing.xs

          Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: dropZone.containsDrag ? "\u{f01da}" : "\u{f02c6}"
            color: dropZone.containsDrag ? Commons.Color.accent : Util.alpha(Commons.Color.menu.text, 0.45)
            font.family: Style.font.menuFamily
            font.pixelSize: Style.font.display
          }
          Text {
            anchors.horizontalCenter: parent.horizontalCenter
            textFormat: Text.PlainText
            text: dropZone.containsDrag ? "Release to stash" : "Drop files, images, or text here"
            color: Util.alpha(Commons.Color.menu.text, 0.65)
            font.family: Style.font.menuFamily
            font.pixelSize: Style.font.caption
          }
        }

        ListView {
          id: shelfList
          anchors.fill: parent
          visible: shelf.shelfCount > 0
          clip: true
          spacing: Style.spacing.xs
          interactive: !shelf.draggingOut
          boundsBehavior: Flickable.StopAtBounds
          model: shelf.shelfModel

          delegate: ItemCard {
            required property var modelData
            width: shelfList.width
            compact: true
            itemData: modelData
            onActivated: shelf.service.openStudio()
            onCopyClicked: shelf.service.copyItem(modelData)
            onToggleStashClicked: shelf.service.unstashItemById(modelData.id)
            onRemoveClicked: shelf.service.removeItem(modelData.id)
            onDragStarted: shelf.draggingOut = true
            onDragEnded: shelf.draggingOut = false
          }
        }
      }

      Item {
        id: footerBox
        width: parent.width
        height: Style.space(20)

        Text {
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: shelf.service.busyAction || shelf.service.statusMessage || "Drag items out across any workspace"
          color: (shelf.service.busyAction || shelf.service.statusMessage)
            ? Commons.Color.accent
            : Util.alpha(Commons.Color.menu.text, 0.5)
          font.family: Style.font.menuFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }
    }
  }
}
