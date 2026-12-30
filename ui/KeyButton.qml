import QtQuick 2.15

// One high-contrast, non-animating target for the keyboard and the chat controls.
Rectangle {
    id: button
    property string text
    property int pixelSize: Math.round(height * 0.41)
    property bool selected: false
    property bool shaded: false
    property bool customLabel: false
    property bool inkChat: false
    property bool inkChatBusy: false
    property var inkChatView: null
    // Qt can deliver a held tap after a sheet closes and reopens. Once
    // invalidated, only a fresh press can authorize this button again.
    property var pressScope: null // Optional fresh identity check at both ends of the tap.
    property bool validPress: false
    readonly property bool pressed: tap.pressed && validPress
    onTextChanged: validPress = false
    onVisibleChanged: if (!visible) validPress = false
    onEnabledChanged: if (!enabled) validPress = false
    property bool visuallyEnabled: enabled
    readonly property bool inverted: visuallyEnabled && selected !== pressed
    signal clicked()

    color: inkChat ? "transparent" : inverted ? "black" : shaded || !visuallyEnabled ? "#e6e6e6" : "white"
    radius: Math.round(height * 0.16)
    border.color: visuallyEnabled ? "#333333" : "#aaaaaa"
    border.width: inkChat ? 0 : Math.max(1, Math.round(height * 0.021))

    Text {
        visible: !button.inkChat && !button.customLabel
        anchors.centerIn: parent
        width: parent.width * 0.92
        height: parent.height * 0.88
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        text: button.text
        textFormat: Text.PlainText
        color: button.inverted ? "white" : button.visuallyEnabled ? "black" : "#666666"
        font.pixelSize: button.pixelSize
        font.weight: button.selected ? Font.DemiBold : Font.Normal
        fontSizeMode: Text.Fit
        minimumPixelSize: Math.max(8, Math.round(button.pixelSize * 0.64))
    }

    // Load the mark only for the launcher. Its square hit area is independent
    // of the saved chat size, dock and keyboard layout.
    Loader {
        active: button.inkChat
        visible: active
        width: active ? parent.width : 0
        height: active ? parent.height : 0
        sourceComponent: Canvas {
            id: mark
            objectName: "inkChatMark"
            readonly property var launcher: parent && parent.parent // Canvas → Loader → KeyButton
            readonly property Item host: launcher ? launcher.parent : null
            readonly property int edge: host ? Math.floor(Math.min(host.width, host.height)) : 0
            readonly property int size: Math.min(edge, 96, Math.max(48, Math.round(edge * 0.075)))
            readonly property int slot: Math.min(112, Math.max(56, Math.round(edge * 0.12)))
            readonly property point corner: placement()
            readonly property bool pressed: !!launcher && launcher.pressed
            readonly property bool busy: !!launcher && launcher.inkChatBusy
            Binding { target: mark.launcher; property: "width"; value: mark.size }
            Binding { target: mark.launcher; property: "height"; value: mark.size }
            Binding { target: mark.launcher; property: "x"; value: mark.corner.x }
            Binding { target: mark.launcher; property: "y"; value: mark.corner.y }

            // The injected document view has no stable battery rectangle.
            // Center below its top-right status slot. Reserve a second slot
            // horizontally if a right-hand toolbar may be present.
            function placement() {
                if (!host)
                    return Qt.point(0, 0)
                const gap = Math.round(slot / 16)
                let top = slot, right = slot
                try {
                    const bar = launcher.inkChatView && launcher.inkChatView.toolbar
                    if (bar && (bar.visible === false || bar.expanded === false)) {
                        right = 0
                    } else if (bar) {
                        // Stock toolbar positions: top, right, bottom, left.
                        if ([0, 2, 3].includes(bar.position))
                            right = 0
                        if (typeof bar.mapToItem === "function" && [bar.x, bar.y, bar.width, bar.height].every(Number.isFinite)) {
                            const rect = bar.mapToItem(host, 0, 0, bar.width, bar.height)
                            if (rect.width > 0 && rect.height > 0 && rect.x >= host.width / 2 && rect.x < host.width
                                    && rect.y < top + size + gap && rect.y + rect.height > top)
                                right = Math.max(right, host.width - rect.x)
                            if (rect.width > host.width / 2 && rect.y <= gap && rect.y + rect.height < host.height / 2)
                                top = Math.max(top, rect.y + rect.height)
                        }
                    }
                } catch (e) { /* Keep the reserved corner on unknown firmware. */ }
                return Qt.point(Math.max(0, Math.floor(host.width - right - (slot + size) / 2)),
                                Math.max(0, Math.min(host.height - size, Math.ceil(top) + gap)))
            }

            Component.onCompleted: {
                if (typeof Accessible !== "undefined") {
                    launcher.Accessible.role = Accessible.Button
                    launcher.Accessible.name = "InkBot"
                    launcher.Accessible.description = Qt.binding(() => busy ? "InkBot is working" : "Open InkBot")
                    launcher.Accessible.pressAction.connect(() => {
                        if (launcher.visible && launcher.enabled)
                            launcher.clicked()
                    })
                }
            }
            onAvailableChanged: if (available && visible) requestPaint()
            onVisibleChanged: if (visible && available) requestPaint()
            onWidthChanged: if (visible && available) requestPaint()
            onHeightChanged: if (visible && available) requestPaint()
            onBusyChanged: if (visible && available) requestPaint()
            onPressedChanged: if (visible && available) requestPaint()
            onPaint: {
                // Same 64-unit paths as docs/images/ink-chat.svg. A thin keyline
                // keeps the edge visible over a dark drawing and when pressed.
                const ctx = getContext("2d")
                ctx.reset()
                ctx.clearRect(0, 0, width, height)
                ctx.setTransform(width / 64, 0, 0, height / 64, 0, 0)
                ctx.fillStyle = pressed ? "white" : "black"
                ctx.strokeStyle = pressed ? "black" : "white"
                ctx.lineJoin = "round"
                ctx.lineWidth = 3
                ctx.beginPath()
                ctx.moveTo(21, 8)
                ctx.lineTo(43, 8)
                ctx.quadraticCurveTo(61, 8, 61, 26)
                ctx.lineTo(61, 33)
                ctx.quadraticCurveTo(61, 51, 43, 51)
                ctx.lineTo(28, 51)
                ctx.lineTo(11, 61)
                ctx.lineTo(14, 50)
                ctx.quadraticCurveTo(3, 47, 3, 33)
                ctx.lineTo(3, 26)
                ctx.quadraticCurveTo(3, 8, 21, 8)
                ctx.closePath()
                ctx.stroke()
                ctx.fill()
                if (busy) {
                    ctx.fillStyle = ctx.strokeStyle
                    for (let x = 19; x <= 45; x += 13) {
                        ctx.beginPath()
                        ctx.arc(x, 29.5, 3.8, 0, 2 * Math.PI)
                        ctx.fill()
                    }
                } else {
                    ctx.lineWidth = 5.2
                    ctx.lineCap = "round"
                    ctx.beginPath()
                    ctx.moveTo(13, 34)
                    ctx.bezierCurveTo(20, 31, 23, 19, 27, 21)
                    ctx.bezierCurveTo(31, 23, 21, 41, 29, 36)
                    ctx.bezierCurveTo(37, 31, 39, 21, 41, 26)
                    ctx.bezierCurveTo(43, 31, 37, 39, 51, 30)
                    ctx.stroke()
                }
            }
        }
    }

    // Unlike TapHandler's default passive policy this takes the press, so a
    // finger/Marker tap can't also turn a page or write behind the button.
    TapHandler {
        id: tap
        gesturePolicy: TapHandler.ReleaseWithinBounds
        grabPermissions: PointerHandler.TakeOverForbidden
        property var initialScope: null
        onPressedChanged: if (pressed) {
            initialScope = button.pressScope ? button.pressScope() : null
            button.validPress = button.visible && button.enabled
        }
        onCanceled: initialScope = null
        onTapped: {
            const valid = button.validPress && button.visible && button.enabled
                          && (!button.pressScope || initialScope === button.pressScope())
            initialScope = null
            button.validPress = false
            if (valid) button.clicked()
        }
    }
}
