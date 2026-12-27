// Local component checks only. No network requests or running bridge needed.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 1024
    height: 768
    ChatOverlay { id: chat }

    TestCase {
        name: "Composer"
        when: windowShown

        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }

        function init() {
            chat.opened = true
            chat.newChat()
            chat.forceActiveFocus()
        }

        function test_edit() {
            keyClick(Qt.Key_A)
            keyClick(Qt.Key_Return)
            mouseClick(control("key_123"))
            mouseClick(control("key_#+="))
            mouseClick(control("key_~"))
            mouseClick(control("key_ABC"))
            mouseClick(control("key_Left"))
            mouseClick(control("key_x"))
            compare(chat.draft, "a\nx~")
            mouseClick(control("key_Right"))
            mouseClick(control("key_Back"))
            compare(chat.draft, "a\nx")

            chat.draft = "A🌿B"
            keyClick(Qt.Key_End)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Backspace)
            compare(chat.draft, "AB")
            chat.draft = "🌿".repeat(1024)
            verify(chat.canSend)
            keyClick(Qt.Key_X)
            verify(!chat.canSend)
            verify(control("chatError").visible)
        }

        function test_fastSwitching() {
            for (let i = 0; i < 20; ++i) {
                for (const key of ["123", "1", "ABC", "q"]) {
                    const item = control("key_" + key)
                    touchEvent(item).press(0).commit().release(0).commit()
                }
            }
            compare(chat.draft, "1q".repeat(20))
        }

        function test_inkBoundsAndUndo() {
            chat.mode = "ink"
            const pad = control("inkSurface")
            const corner = Qt.point(-3, -4)
            const end = Qt.point(pad.width + 44, pad.height + 1)
            pad.addPoint(corner, true)
            pad.addPoint(corner, false)
            pad.addPoint(end, false)
            const snapshot = pad.snapshot()
            compare(snapshot.strokes, [[[0, 0], [snapshot.width, snapshot.height]]])
            pad.clear()
            compare(snapshot.strokes.length, 1, "A sent sketch must survive clearing the pad")

            for (let i = 0; i < 1025; ++i)
                pad.addPoint(corner, true)
            verify(pad.full)
            compare(pad.pointCount, 1024)
            pad.undo()
            verify(!pad.full)
            compare(pad.pointCount, 1023)
            pad.clear()
            for (let j = 0; j < 300; ++j)
                pad.addPoint(j % 2 ? end : corner, j === 0)
            verify(pad.full)
            verify(pad.lineSteps <= 250000)
            pad.undo()
            compare(pad.pointCount, 0)
            compare(pad.lineSteps, 0)
        }

        function test_longReply() {
            chat.mode = "read"
            chat.messages = [
                {role: "user", text: "A question"},
                {role: "assistant", text: "<b>Plain text</b>\n".repeat(80)}
            ]
            const list = control("transcript")
            tryVerify(() => list.contentHeight > list.height * 2 && list.contentY > 0)
            const atStart = list.contentY
            verify(atStart < list.height, "Start on the first screen of the answer")
            waitForRendering(chat)
            const drag = touchEvent(list)
            drag.press(0, list, 100, 300).commit()
            drag.move(0, list, 100, 255).commit()
            drag.move(0, list, 100, 175).commit()
            drag.move(0, list, 100, 155).commit()
            drag.release(0, list, 100, 155).commit()
            tryVerify(() => list.contentY > atStart, 1000, "Finger drag should scroll the reply")
        }
    }
}
