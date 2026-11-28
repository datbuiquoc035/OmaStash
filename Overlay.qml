import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "lib/Sanitize.js" as Sanitize
import "lib/Store.js" as Store
import "ui"

Item {
  id: root

  property var shell: null
  property var manifest: null
  property var service: null
  property string omarchyPath: ""

  property bool opened: false
  property string activeTab: "all"
  property string filterText: ""
  property int selectedIndex: 0
  property bool draggingOut: false

  readonly property var tabs: [
    { id: "shelf", label: "Shelf" },
    { id: "all", label: "All" },
    { id: "images", label: "Images" },
    { id: "files", label: "Files" },
    { id: "text", label: "Text" },
    { id: "pinned", label: "Pinned" }
  ]

  readonly property var allItems: service ? service.items : []
  readonly property var tabCounts: Store.counts(allItems)
  readonly property var filteredItems: Store.filterItems(allItems, activeTab, filterText)
  readonly property var selectedItem: (selectedIndex >= 0 && selectedIndex < filteredItems.length)
    ? filteredItems[selectedIndex] : null

  property color background: Commons.Color.menu.background
  property color foreground: Commons.Color.menu.text
  property color border: Commons.Color.menu.border
  property var borderSpec: Border.surfaceSpec("menu", "border", border, Math.max(1, Style.space(2)))
  property color scrim: Commons.Color.menu.scrim
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.menuFamily

  function open(payloadJson) {
    filterText = ""
    selectedIndex = 0
    if (service && service.shelfCount > 0 && activeTab === "all") {
      // Default to All unless caller requested a specific tab.
      activeTab = "all"
    }
    try {
      var p = JSON.parse(payloadJson || "{}")
      if (p && typeof p.tab === "string") activeTab = p.tab
    } catch (e) {}
    opened = true
    Qt.callLater(function() { searchInput.forceActiveFocus() })
  }

  function close() {
    opened = false
    draggingOut = false
  }

  function dismiss() {
    close()
    if (shell && typeof shell.hide === "function") {
      shell.hide((manifest && manifest.id) || "io.github.datbuiquoc035.omastash")
    }
  }

  function moveSelection(delta) {
    if (filteredItems.length === 0) { selectedIndex = 0; return }
    selectedIndex = (selectedIndex + delta + filteredItems.length) % filteredItems.length
    itemList.positionViewAtIndex(selectedIndex, ListView.Contain)
  }

  function stepTab(dir) {
    var idx = 0
    for (var i = 0; i < tabs.length; i++) {
      if (tabs[i].id === activeTab) { idx = i; break }
    }
    activeTab = tabs[(idx + dir + tabs.length) % tabs.length].id
    selectedIndex = 0
  }

  onFilteredItemsChanged: {
    if (filteredItems.length === 0) selectedIndex = 0
    else if (selectedIndex >= filteredItems.length) selectedIndex = filteredItems.length - 1
  }

  OverlayWindow {
    id: panel
    shown: root.opened
    WlrLayershell.namespace: "omastash-studio"

    Rectangle {
      anchors.fill: parent
      color: root.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.dismiss()
    }

    BorderSurface {
      id: card
      width: Math.min(Style.space(940), panel.width - Style.gapsOut * 2)
      height: Math.min(Style.space(620), panel.height - Style.gapsOut * 2)
      anchors.centerIn: parent
      radius: Style.cornerRadius
      color: root.background
      borderSpec: root.borderSpec
      padding: Style.spacing.panelPadding

      MouseArea { anchors.fill: parent; onClicked: {} }

      Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true
        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          var ctrl = !!(event.modifiers & Qt.ControlModifier)
          var shift = !!(event.modifiers & Qt.ShiftModifier)

          if (event.key === Qt.Key_Escape) {
            if (root.filterText.length > 0) root.filterText = ""
            else root.dismiss()
            event.accepted = true
            return
          }
          if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
            root.stepTab(shift || event.key === Qt.Key_Backtab ? -1 : 1)
            event.accepted = true
            return
          }
          if (event.key === Qt.Key_Down || (ctrl && event.key === Qt.Key_J)) {
            root.moveSelection(1); event.accepted = true; return
          }
          if (event.key === Qt.Key_Up || (ctrl && event.key === Qt.Key_K)) {
            root.moveSelection(-1); event.accepted = true; return
          }
          if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (root.selectedItem && root.service) {
              if (shift) root.service.stashItemById(root.selectedItem.id)
              else {
                root.service.copyItem(root.selectedItem)
                root.dismiss()
              }
            }
            event.accepted = true
            return
          }
          if (event.key === Qt.Key_Delete || (ctrl && event.key === Qt.Key_D)) {
            if (root.selectedItem && root.service) root.service.removeItem(root.selectedItem.id)
            event.accepted = true
            return
          }
          if (ctrl && event.key === Qt.Key_S) {
            if (root.selectedItem && root.service) {
              if (root.selectedItem.stashed) root.service.unstashItemById(root.selectedItem.id)
              else root.service.stashItemById(root.selectedItem.id)
            }
            event.accepted = true
            return
          }
          if (ctrl && event.key === Qt.Key_P) {
            if (root.selectedItem && root.service) root.service.togglePin(root.selectedItem.id)
            event.accepted = true
            return
          }
          if (ctrl && event.key === Qt.Key_R) {
            if (root.selectedItem && root.service) root.service.runRedact(root.selectedItem.id)
            event.accepted = true
            return
          }
          if (ctrl && event.key >= Qt.Key_1 && event.key <= Qt.Key_9) {
            var idx = event.key - Qt.Key_1
            if (idx < root.filteredItems.length && root.service) {
              root.service.copyItem(root.filteredItems[idx])
              root.dismiss()
            }
            event.accepted = true
            return
          }
        }

        Column {
          anchors.fill: parent
          anchors.margins: Style.spacing.panelPadding
          spacing: Style.spacing.md

          // Header + Search
          Row {
            id: topRow
            width: parent.width
            height: Style.space(36)
            spacing: Style.spacing.md

            Row {
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.spacing.sm

              Text {
                text: "\u{f02c6}"
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.iconLarge
                anchors.verticalCenter: parent.verticalCenter
              }
              Text {
                textFormat: Text.PlainText
                text: "OmaStash Studio"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.bold: true
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            Rectangle {
              width: Math.max(Style.space(180), topRow.width - Style.space(340))
              height: Style.space(32)
              anchors.verticalCenter: parent.verticalCenter
              radius: Math.max(0, Style.cornerRadius - Style.space(2))
              color: Util.alpha(root.foreground, 0.06)
              border.width: Style.spacing.hairline
              border.color: searchInput.activeFocus ? root.accent : Util.alpha(root.foreground, 0.16)

              Text {
                anchors.left: parent.left
                anchors.leftMargin: Style.spacing.md
                anchors.verticalCenter: parent.verticalCenter
                visible: root.filterText === ""
                textFormat: Text.PlainText
                text: "Filter shelf, clipboard, paths, mime…"
                color: Util.alpha(root.foreground, 0.45)
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }

              FilterInput {
                id: searchInput
                anchors.fill: parent
                anchors.leftMargin: Style.spacing.md
                anchors.rightMargin: Style.spacing.md
                verticalAlignment: TextInput.AlignVCenter
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                keyHandler: keyCatcher
                text: root.filterText
                onTextEdited: {
                  root.filterText = text
                  root.selectedIndex = 0
                }
              }
            }

            Rectangle {
              width: shelfBtnText.implicitWidth + Style.spacing.lg * 2
              height: Style.space(32)
              anchors.verticalCenter: parent.verticalCenter
              radius: Math.max(0, Style.cornerRadius - Style.space(2))
              color: root.service && root.service.shelfVisible
                ? Util.alpha(root.accent, 0.2)
                : Util.alpha(root.foreground, 0.08)
              border.width: Style.spacing.hairline
              border.color: root.service && root.service.shelfVisible ? root.accent : Util.alpha(root.foreground, 0.18)

              Text {
                id: shelfBtnText
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: "Shelf (" + (root.service ? root.service.shelfCount : 0) + ")"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }

              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: if (root.service) root.service.toggleShelf()
              }
            }
          }

          // Category Tabs
          Row {
            id: tabRow
            width: parent.width
            height: Style.space(28)
            spacing: Style.spacing.xs

            Repeater {
              model: root.tabs
              delegate: Rectangle {
                required property var modelData
                readonly property bool isActive: root.activeTab === modelData.id
                readonly property int count: root.tabCounts[modelData.id] || 0

                width: tabLabel.implicitWidth + Style.spacing.lg * 2
                height: Style.space(26)
                radius: Math.max(0, Style.cornerRadius - Style.space(2))
                color: isActive ? Util.alpha(root.accent, 0.2) : Util.alpha(root.foreground, 0.05)
                border.width: Style.spacing.hairline
                border.color: isActive ? root.accent : "transparent"

                Text {
                  id: tabLabel
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: modelData.label + " · " + count
                  color: isActive ? root.accent : Util.alpha(root.foreground, 0.78)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: isActive
                }

                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: {
                    root.activeTab = modelData.id
                    root.selectedIndex = 0
                  }
                }
              }
            }
          }

          // Split Body: List + Inspector
          Row {
            id: splitRow
            width: parent.width
            height: parent.height - topRow.height - tabRow.height - footerRow.height - Style.spacing.md * 3
            spacing: Style.spacing.md

            // Left list pane
            Rectangle {
              width: Math.round(splitRow.width * 0.44)
              height: parent.height
              radius: Math.max(0, Style.cornerRadius - Style.space(2))
              color: Util.alpha(root.foreground, 0.03)
              border.width: Style.spacing.hairline
              border.color: Util.alpha(root.foreground, 0.12)

              ListView {
                id: itemList
                anchors.fill: parent
                anchors.margins: Style.spacing.xs
                clip: true
                spacing: Style.spacing.xs
                interactive: !root.draggingOut
                boundsBehavior: Flickable.StopAtBounds
                model: root.filteredItems

                delegate: ItemCard {
                  required property var modelData
                  required property int index
                  width: itemList.width
                  selected: index === root.selectedIndex
                  shortcutIndex: index
                  itemData: modelData
                  onActivated: root.selectedIndex = index
                  onCopyClicked: {
                    if (root.service) {
                      root.service.copyItem(modelData)
                      root.dismiss()
                    }
                  }
                  onDragStarted: root.draggingOut = true
                  onDragEnded: root.draggingOut = false
                }
              }

              Text {
                anchors.centerIn: parent
                visible: root.filteredItems.length === 0
                textFormat: Text.PlainText
                text: "No matching items"
                color: Util.alpha(root.foreground, 0.5)
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
            }

            // Right preview + smart actions pane
            Rectangle {
              width: splitRow.width - Math.round(splitRow.width * 0.44) - splitRow.spacing
              height: parent.height
              radius: Math.max(0, Style.cornerRadius - Style.space(2))
              color: Util.alpha(root.foreground, 0.03)
              border.width: Style.spacing.hairline
              border.color: Util.alpha(root.foreground, 0.12)

              Column {
                anchors.fill: parent
                anchors.margins: Style.spacing.md
                spacing: Style.spacing.md
                visible: !!root.selectedItem

                Text {
                  width: parent.width
                  textFormat: Text.PlainText
                  text: root.selectedItem ? Sanitize.oneLine(root.selectedItem.title, 120) : ""
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.subtitle
                  font.bold: true
                  elide: Text.ElideMiddle
                }

                Text {
                  width: parent.width
                  textFormat: Text.PlainText
                  text: root.selectedItem
                    ? (root.selectedItem.path ? Sanitize.plainText(root.selectedItem.path, 240) : root.selectedItem.subtitle)
                    : ""
                  color: Util.alpha(root.foreground, 0.6)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideMiddle
                }

                // Color swatches strip when colors detected
                Flow {
                  width: parent.width
                  spacing: Style.spacing.sm
                  visible: !!(root.selectedItem && root.selectedItem.colors && root.selectedItem.colors.length > 0)

                  Repeater {
                    model: root.selectedItem ? root.selectedItem.colors : []
                    delegate: Rectangle {
                      required property string modelData
                      width: swatchLabel.implicitWidth + Style.space(24)
                      height: Style.space(24)
                      radius: Math.max(0, Style.cornerRadius - Style.space(2))
                      color: Util.alpha(root.foreground, 0.08)
                      border.width: Style.spacing.hairline
                      border.color: Util.alpha(root.foreground, 0.2)

                      Row {
                        anchors.centerIn: parent
                        spacing: Style.spacing.xs
                        Rectangle {
                          width: Style.space(12)
                          height: Style.space(12)
                          radius: width / 2
                          color: modelData
                          anchors.verticalCenter: parent.verticalCenter
                        }
                        Text {
                          id: swatchLabel
                          textFormat: Text.PlainText
                          text: modelData
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          anchors.verticalCenter: parent.verticalCenter
                        }
                      }

                      MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (root.service) root.service.copyColor(modelData)
                      }
                    }
                  }
                }

                // Preview area (Image or Text)
                Rectangle {
                  id: previewBox
                  width: parent.width
                  height: Math.max(Style.space(120), parent.height - Style.space(148))
                  radius: Math.max(0, Style.cornerRadius - Style.space(3))
                  color: Util.alpha(root.background, 0.6)
                  border.width: Style.spacing.hairline
                  border.color: Util.alpha(root.foreground, 0.1)
                  clip: true

                  Image {
                    anchors.fill: parent
                    anchors.margins: Style.spacing.sm
                    visible: !!(root.selectedItem && root.selectedItem.kind === "image")
                    source: root.selectedItem && root.selectedItem.path ? Sanitize.fileUri(root.selectedItem.path) : ""
                    fillMode: Image.PreserveAspectFit
                    asynchronous: true
                    cache: false
                  }

                  Flickable {
                    anchors.fill: parent
                    anchors.margins: Style.spacing.md
                    visible: !(root.selectedItem && root.selectedItem.kind === "image")
                    contentWidth: width
                    contentHeight: previewText.implicitHeight
                    clip: true

                    Text {
                      id: previewText
                      width: parent.width
                      wrapMode: Text.WrapAnywhere
                      textFormat: Text.PlainText
                      text: root.selectedItem
                        ? (root.selectedItem.text
                          ? Sanitize.plainText(root.selectedItem.text, 12000)
                          : Sanitize.plainText(root.selectedItem.path || root.selectedItem.subtitle, 1000))
                        : ""
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                    }
                  }
                }

                ActionBar {
                  width: parent.width
                  service: root.service
                  itemData: root.selectedItem
                }
              }

              Text {
                anchors.centerIn: parent
                visible: !root.selectedItem
                textFormat: Text.PlainText
                text: "Select an item to preview or transform"
                color: Util.alpha(root.foreground, 0.5)
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
            }
          }

          // Footer hints + live status
          Item {
            id: footerRow
            width: parent.width
            height: Style.space(20)

            Text {
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: "↵ Copy · Shift+↵ Shelf · Ctrl+P Pin · Ctrl+R Redact · Ctrl+1–9 Quick Pick · Tab Filter · Esc Close"
              color: Util.alpha(root.foreground, 0.55)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Text {
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: root.service ? (root.service.busyAction || root.service.statusMessage) : ""
              color: root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }
        }
      }
    }
  }
}
