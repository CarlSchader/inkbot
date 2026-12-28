import QtQuick 2.15

Rectangle {
    id: keyboard
    // Cover the entire editor, including key gaps and rounded corners,
    // independently of the transcript's clip or the previous frame.
    color: "white"
    property int em: 20
    property alias text: editor.text
    property string placeholder: "Write a message…"
    property bool shifted: false
    property int page: 0
    readonly property int keyHeight: Math.round(em * 2.22)
    readonly property int gap: Math.max(2, Math.round(em * 0.2))
    readonly property real keyWidth: (width - 9 * gap) / 10
    // Only the draft grows. The keys keep their bottom anchors and hit areas.
    readonly property int keysHeight: 5 * gap + 4 * keyHeight
    implicitHeight: Math.round(em * 3.25) + keysHeight

    // A held key or caret tap belongs to one editor state, even if the
    // layout, key label or draft changes back before lift. Sample the owner
    // only at press and release; never retain draft text in a press token.
    property var pressScope: null
    property int contactRevision: 0
    onVisibleChanged: ++contactRevision
    onEnabledChanged: ++contactRevision
    onWidthChanged: ++contactRevision
    onHeightChanged: ++contactRevision
    onPageChanged: ++contactRevision
    onShiftedChanged: ++contactRevision
    onTextChanged: ++contactRevision
    function contactScope() {
        return keyboard.contactRevision + ":" + (keyboard.pressScope ? keyboard.pressScope() : "")
    }

    // Uppercase is one-shot. Both symbol pages return straight to letters.
    readonly property var layouts: [
        ["qwertyuiop", "asdfghjkl'", "zxcvbnm"],
        ["1234567890", "!?@#$%&*()", "-+/=;:\""],
        ["[]{}<>~\\_|", "`^£€¥@#$%&", "+-=*/:;"]
    ]
    readonly property var rows: [
        layouts[page][0].split(""),
        layouts[page][1].split(""),
        [page === 0 ? "Shift" : page === 1 ? "#+=" : "123"]
            .concat(layouts[page][2].split(""), ["Back"]),
        [page === 0 ? "123" : "ABC", "Left", "Right", ",", "Space", ".", "Enter"]
    ]

    function reset() {
        ++contactRevision
        editor.clear()
        page = 0
        shifted = false
    }

    // Never split a UTF-16 surrogate pair when moving the caret or erasing.
    function nextPosition(direction) {
        let pos = editor.cursorPosition + direction
        if (pos < 0 || pos > text.length)
            return editor.cursorPosition
        const code = text.charCodeAt(pos)
        return code >= 0xdc00 && code <= 0xdfff ? pos + direction : pos
    }

    function insertText(value) {
        const pos = editor.cursorPosition
        editor.insert(pos, value)
        editor.cursorPosition = pos + value.length
        shifted = false
    }

    function press(key) {
        switch (key) {
        case "ABC": page = 0; break
        case "123": page = 1; shifted = false; break
        case "#+=": page = 2; break
        case "Shift": shifted = !shifted; break
        case "Left": editor.cursorPosition = nextPosition(-1); break
        case "Right": editor.cursorPosition = nextPosition(1); break
        case "Back": editor.remove(nextPosition(-1), editor.cursorPosition); break
        case "Delete": editor.remove(editor.cursorPosition, nextPosition(1)); break
        case "Space": insertText(" "); break
        case "Enter": insertText("\n"); break
        default: insertText(shifted ? key.toUpperCase() : key)
        }
    }

    function hardwareKey(event) {
        // Explicit shortcuts (such as Send) are handled by the caller.
        if (event.modifiers & (Qt.ControlModifier | Qt.MetaModifier))
            return
        switch (event.key) {
        case Qt.Key_Backspace: press("Back"); break
        case Qt.Key_Delete: press("Delete"); break
        case Qt.Key_Left: press("Left"); break
        case Qt.Key_Right: press("Right"); break
        case Qt.Key_Home: editor.cursorPosition = 0; break
        case Qt.Key_End: editor.cursorPosition = text.length; break
        case Qt.Key_Return:
        case Qt.Key_Enter: press("Enter"); break
        default:
            if (event.text && event.text.charCodeAt(0) >= 32)
                insertText(event.text)
        }
    }

    Rectangle {
        id: field
        width: parent.width
        height: Math.max(0, keyboard.height - keyboard.keysHeight)
        color: "white"
        border.width: Math.max(1, Math.round(keyboard.em * 0.055))
        radius: keyboard.em * 0.3

        Item {
            // In an expanded field show whole lines above the caret, not a
            // sliver of the preceding line at the top of a scrolled draft.
            readonly property int inset: Math.round(keyboard.em * 0.25)
            readonly property real room: field.height - 2 * inset
            readonly property real line: Math.max(1, editor.cursorRectangle.height)
            x: inset
            y: inset
            width: field.width - 2 * inset
            height: keyboard.height > keyboard.implicitHeight && room >= line ? Math.floor(room / line) * line : room
            clip: true

            // The in-panel keyboard is the editor. Read-only Qt input avoids
            // opening a second system keyboard or a blinking e-ink cursor.
            TextEdit {
                id: editor
                objectName: "textDraft"
                x: keyboard.gap
                y: Math.min(0, parent.height - cursorRectangle.y - cursorRectangle.height)
                width: parent.width - 2 * keyboard.gap
                font.pixelSize: keyboard.em
                textFormat: TextEdit.PlainText
                // Word wrapping repeatedly scans long unbroken text. Sample
                // just the last 160 units so the check stays bounded, even
                // when appending one more character to a full draft.
                wrapMode: length >= 80 && /\S{80}/.test(text.slice(-160)) ? TextEdit.WrapAnywhere : TextEdit.Wrap
                readOnly: true
                activeFocusOnPress: false
                selectByMouse: false
                cursorVisible: false
                onCursorPositionChanged: ++keyboard.contactRevision
            }
            Text {
                objectName: "draftPlaceholder"
                x: editor.x + keyboard.gap
                visible: editor.length === 0
                font.pixelSize: keyboard.em
                color: "#666666"
                textFormat: Text.PlainText
                text: keyboard.placeholder
            }
            Rectangle {
                x: editor.x + editor.cursorRectangle.x
                y: editor.y + editor.cursorRectangle.y
                height: editor.cursorRectangle.height
                width: Math.max(1, Math.round(keyboard.em * 0.07))
                color: "black"
            }
            // Hit-test before the read-only TextEdit, which otherwise takes
            // the press without delivering the tap to its parent's handler.
            Item {
                anchors.fill: parent
                TapHandler {
                    gesturePolicy: TapHandler.ReleaseWithinBounds
                    grabPermissions: PointerHandler.TakeOverForbidden
                    property string initialScope: ""
                    onPressedChanged: if (pressed) initialScope = keyboard.contactScope()
                    onCanceled: initialScope = ""
                    onTapped: function(point) {
                        const valid = keyboard.visible && keyboard.enabled && initialScope === keyboard.contactScope()
                        initialScope = ""
                        if (valid)
                            editor.cursorPosition = editor.positionAt(point.position.x - editor.x,
                                                                      point.position.y - editor.y)
                    }
                }
            }
        }
    }

    Column {
        anchors.bottom: parent.bottom
        spacing: keyboard.gap
        Repeater {
            // Keep the same key targets while switching pages. Replacing
            // delegates can lose a quick second tap before the next polish.
            model: 4
            delegate: Row {
                id: keyRow
                required property int index
                readonly property var keys: keyboard.rows[index]
                spacing: keyboard.gap
                Repeater {
                    model: keyRow.keys.length
                    delegate: KeyButton {
                        required property int index
                        readonly property string key: keyRow.keys[index]
                        readonly property real units: key === "Space" ? 3 :
                            key.length === 1 || key === "Left" || key === "Right" ? 1 : 1.5
                        objectName: "key_" + key
                        width: units * (keyboard.keyWidth + keyboard.gap) - keyboard.gap
                        height: keyboard.keyHeight
                        pixelSize: Math.round(keyboard.em * (units === 1 ? 1.12 : 0.84))
                        text: key === "Left" ? "←" : key === "Right" ? "→" :
                            key.length === 1 && keyboard.shifted ? key.toUpperCase() : key
                        selected: key === "Shift" && keyboard.shifted
                        shaded: key.length > 1 && key !== "Space"
                        pressScope: keyboard.contactScope
                        onClicked: keyboard.press(key)
                    }
                }
            }
        }
    }
}
