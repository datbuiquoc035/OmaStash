import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../lib/Transforms.js" as Transforms

Flow {
  id: bar

  required property var service
  required property var itemData
  property color foreground: Commons.Color.menu.text
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.menuFamily

  readonly property string kind: itemData ? String(itemData.kind || "text") : ""
  readonly property bool isImage: kind === "image"
  readonly property bool isFile: kind === "file" || isImage
  readonly property bool isText: !isFile && !!itemData
  readonly property bool isJson: isText && itemData && Transforms.formatJson(itemData.text).ok

  spacing: Style.spacing.sm

  component ActionPill: Rectangle {
    id: pill
    property string label: ""
    property string glyph: ""
    property bool active: false
    property bool danger: false
    property bool enabledAction: true
    signal triggered()

    width: row.implicitWidth + Style.spacing.md * 2
    height: Style.space(26)
    radius: Math.max(0, Style.cornerRadius - Style.space(2))
    opacity: enabledAction ? 1.0 : 0.45
    color: {
      if (!enabledAction) return Util.alpha(bar.foreground, 0.04)
      if (danger && pillMouse.containsMouse) return Util.alpha(Commons.Color.urgent, 0.22)
      if (active) return Util.alpha(bar.accent, 0.2)
      return pillMouse.containsMouse ? Util.alpha(bar.accent, 0.16) : Util.alpha(bar.foreground, 0.08)
    }
    border.width: Style.spacing.hairline
    border.color: active ? bar.accent : Util.alpha(bar.foreground, 0.16)

    Row {
      id: row
      anchors.centerIn: parent
      spacing: Style.spacing.xs

      Text {
        visible: pill.glyph !== ""
        text: pill.glyph
        color: pill.danger ? Commons.Color.urgent : (pill.active ? bar.accent : bar.foreground)
        font.family: bar.fontFamily
        font.pixelSize: Style.font.iconSmall
        anchors.verticalCenter: parent.verticalCenter
      }

      Text {
        textFormat: Text.PlainText
        text: pill.label
        color: pill.danger ? Commons.Color.urgent : bar.foreground
        font.family: bar.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: pill.active
        anchors.verticalCenter: parent.verticalCenter
      }
    }

    MouseArea {
      id: pillMouse
      anchors.fill: parent
      enabled: pill.enabledAction
      hoverEnabled: true
      cursorShape: pill.enabledAction ? Qt.PointingHandCursor : Qt.ArrowCursor
      onClicked: pill.triggered()
    }
  }

  ActionPill {
    visible: !!bar.itemData
    glyph: "\u{f018f}"
    label: "Copy"
    onTriggered: bar.service.copyItem(bar.itemData)
  }

  ActionPill {
    visible: !!bar.itemData
    glyph: "\u{f02c6}"
    label: bar.itemData && bar.itemData.stashed ? "Unshelf" : "Send to Shelf"
    active: !!(bar.itemData && bar.itemData.stashed)
    onTriggered: {
      if (bar.itemData.stashed) bar.service.unstashItemById(bar.itemData.id)
      else bar.service.stashItemById(bar.itemData.id)
    }
  }

  ActionPill {
    visible: !!bar.itemData
    glyph: "\u{f0403}"
    label: bar.itemData && bar.itemData.pinned ? "Unpin" : "Pin"
    active: !!(bar.itemData && bar.itemData.pinned)
    onTriggered: bar.service.togglePin(bar.itemData.id)
  }

  ActionPill {
    visible: bar.isImage
    glyph: "\u{f0483}"
    label: "OCR"
    enabledAction: !!bar.service.caps.tesseract && bar.service.busyAction === ""
    onTriggered: bar.service.runOcr(bar.itemData.id)
  }

  ActionPill {
    visible: bar.isImage
    glyph: "\u{f0a17}"
    label: "Strip EXIF / WebP"
    enabledAction: !!bar.service.caps.magick && bar.service.busyAction === ""
    onTriggered: bar.service.runOptimize(bar.itemData.id)
  }

  ActionPill {
    visible: bar.isImage
    glyph: "\u{f0432}"
    label: "Decode QR"
    enabledAction: !!bar.service.caps.zbarimg && bar.service.busyAction === ""
    onTriggered: bar.service.runQrDecode(bar.itemData.id)
  }

  ActionPill {
    visible: bar.isText
    glyph: "\u{f0483}"
    label: "Redact Secrets"
    onTriggered: bar.service.runRedact(bar.itemData.id)
  }

  ActionPill {
    visible: bar.isText
    glyph: "\u{f0432}"
    label: "Make QR"
    enabledAction: !!bar.service.caps.qrencode && bar.service.busyAction === ""
    onTriggered: bar.service.runQrEncode(bar.itemData.id)
  }

  ActionPill {
    visible: bar.isJson
    glyph: "\u{f0626}"
    label: "Pretty JSON"
    onTriggered: bar.service.runPrettyJson(bar.itemData.id)
  }

  ActionPill {
    visible: bar.isFile
    glyph: "\u{f03cc}"
    label: "Open"
    onTriggered: bar.service.openFileItem(bar.itemData)
  }

  ActionPill {
    visible: !!bar.itemData
    glyph: "\u{f01b4}"
    label: "Delete"
    danger: true
    onTriggered: bar.service.removeItem(bar.itemData.id)
  }
}
