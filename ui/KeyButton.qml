import QtQuick 2.15

// One high-contrast, non-animating target for the keyboard and the chat controls.
Rectangle {
    id: button
    property string text
    property int pixelSize: Math.round(height * 0.41)
    property bool selected: false
    property bool shaded: false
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

    color: inverted ? "black" : shaded || !visuallyEnabled ? "#e6e6e6" : "white"
    radius: Math.round(height * 0.16)
    border.color: visuallyEnabled ? "#333333" : "#aaaaaa"
    border.width: Math.max(1, Math.round(height * 0.021))

    Text {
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
