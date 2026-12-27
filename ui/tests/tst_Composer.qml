// Local component checks only. No network requests or running bridge needed.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 1024
    height: 768
    ChatOverlay {
        id: chat
        function checkHealth() {} // Local editor tests never contact the bridge.
    }

    // QtTest crops the captured window in physical pixels, even for a
    // nested item. Request the whole frame and map the test points into it.
    Item {
        id: frame
        width: chat.width * Screen.devicePixelRatio
        height: chat.height * Screen.devicePixelRatio
    }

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

        function hasInkAt(item, fx, fy) {
            const image = grabImage(frame)
            const center = item.mapToItem(chat, fx * item.width, fy * item.height)
            const x = Math.round(center.x * image.width / chat.width)
            const y = Math.round(center.y * image.height / chat.height)
            for (let i = x - 2; i <= x + 2; ++i)
                for (let j = y - 2; j <= y + 2; ++j)
                    if (image.pixel(i, j).r < 0.55)
                        return true
            return false
        }

        function test_heldPen() {
            chat.mode = "ink"
            const pad = control("inkSurface")
            const canvas = pad.children.find(child => child instanceof Canvas)
            const w = pad.width, h = pad.height
            // Even if texture painting is delayed, the moving Marker must
            // leave a visible trace in the frame, not just a saved point.
            canvas.visible = false
            mousePress(pad, w / 4, h / 8)
            try {
                verify(pad.writing && !chat.canSend)
                tryVerify(() => hasInkAt(pad, 0.25, 0.125), 1000, "Missing pen-down dot")
                mouseMove(pad, w / 2, h / 8)
                tryVerify(() => hasInkAt(pad, 0.375, 0.125), 1000, "Missing first held segment")
                mouseMove(pad, w / 2, h / 2)
                tryVerify(() => hasInkAt(pad, 0.5, 0.375), 1000, "Missing turn before pen-up")
                verify(pad.writing && hasInkAt(pad, 0.375, 0.125))
                canvas.visible = true
                // Exceed the tip ring and make sure the older line survives.
                for (let i = 1; i <= 128; i++)
                    mouseMove(pad, w / 2 + i, h / 2 + i / 2, 1)
                tryVerify(() => hasInkAt(pad, 0.375, 0.125)
                          && hasInkAt(pad, 0.5 + 124 / w, 0.5 + 62 / h), 1000, "Long held stroke")
                verify(pad.writing && pad.pointCount > 110)
            } finally {
                canvas.visible = true
                mouseRelease(pad, w / 2 + 128, h / 2 + 64)
            }
            verify(!pad.writing && chat.canSend)
            compare(pad.strokes.length, 1)
            tryVerify(() => hasInkAt(pad, 0.375, 0.125))
            pad.undo()
            tryVerify(() => !hasInkAt(pad, 0.375, 0.125))
        }

        function test_inkPixels() {
            chat.mode = "ink"
            const pad = control("inkSurface")
            const w = pad.width, h = pad.height
            mousePress(pad, w / 4, h / 8)
            mouseMove(pad, 3 * w / 4, 3 * h / 8)
            mouseRelease(pad, 3 * w / 4, 3 * h / 8)
            tryVerify(() => hasInkAt(pad, 0.5, 0.25), 1000, "Diagonal missing in the pad")
            const samples = pad.strokes[0].length
            mouseClick(pad, w / 4, 3 * h / 4)
            compare(pad.strokes[0].length, samples, "A tap must start a new stroke")
            compare(pad.strokes[1].length, 1)
            tryVerify(() => hasInkAt(pad, 0.25, 0.75), 1000, "Dot missing in the pad")
            pad.undo()
            tryVerify(() => !hasInkAt(pad, 0.25, 0.75))
            verify(hasInkAt(pad, 0.5, 0.25))
            mouseClick(pad, w / 4, 3 * h / 4)
            const sketch = pad.snapshot()
            pad.clear()
            tryVerify(() => !hasInkAt(pad, 0.5, 0.25) && !hasInkAt(pad, 0.25, 0.75))

            chat.mode = "read"
            chat.messages = [{role: "user", ink: sketch}]
            const thumbnail = control("inkPreview")
            tryVerify(() => hasInkAt(thumbnail, 0.5, 0.25) && hasInkAt(thumbnail, 0.25, 0.75),
                      1000, "Sent sketch missing in the transcript")
        }

        function test_fingerInk() {
            chat.mode = "ink"
            const pad = control("inkSurface")
            const w = pad.width, h = pad.height
            const finger = touchEvent(pad)
            finger.press(0, pad, w / 4, h / 4).commit()
            finger.move(0, pad, 3 * w / 4, h / 4).commit()
            tryVerify(() => pad.writing && hasInkAt(pad, 0.5, 0.25), 1000, "Finger line before release")
            finger.release(0, pad, 3 * w / 4, h / 4).commit()
            tryVerify(() => hasInkAt(pad, 0.5, 0.25), 1000, "Finger line missing in the pad")
            verify(pad.strokes[0].length > 1)
        }

        function test_longStroke() {
            chat.mode = "ink"
            const pad = control("inkSurface")
            // Repeated straight passes exercise the full input limit without
            // exceeding the bridge's separate per-canvas line-step budget.
            for (let i = 0; i <= 16384; ++i) {
                const x = 1 - Math.abs((i % 2880) / 1440 - 1)
                pad.addPoint(Qt.point(x * pad.width, pad.height / 4), i === 0)
            }
            verify(pad.full)
            compare(pad.snapshot().strokes[0].length, 16384)
            tryVerify(() => hasInkAt(pad, 0.5, 0.25))
            pad.undo()
            verify(!pad.full && !chat.hasInk)
            tryVerify(() => !hasInkAt(pad, 0.5, 0.25))
        }

        function test_review_data() {
            return ["cancel", "escape", "hide", "stale"].map(tag => ({tag: tag}))
        }

        function test_review(row) {
            // Stage a one-pixel preview, not a real capture or bridge. No
            // current document exists, so even an explicit Send must fail.
            const page = chat.children.find(child => child instanceof PageContext)
            chat.draft = "keep this"
            chat.attachView = true
            chat.preparing = true
            page.viewPreview = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQAAAAA3bvkkAAAACklEQVQI12NgAAAAAgAB4iG8MwAAAABJRU5ErkJggg=="
            const preview = control("viewPreview")
            const confirm = control("confirmView")
            tryCompare(preview, "status", Image.Ready)
            verify(!preview.cache && confirm.visible && confirm.enabled)
            verify(!control("send").visible && !control("key_q").visible)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            verify(chat.reviewingView && !chat.request)

            let result = ""
            page.pending = {bounds: {}, callback: function(fields, error) {
                result = fields ? "sent" : error
                chat.preparing = false
            }}
            if (row.tag === "cancel") mouseClick(control("cancelView"))
            if (row.tag === "escape") keyClick(Qt.Key_Escape)
            if (row.tag === "hide") chat.opened = false
            if (row.tag === "stale") mouseClick(confirm)
            if (row.tag === "hide") compare(result, "")
            else verify(result.includes(row.tag === "stale" ? "changed" : "canceled"))
            tryCompare(preview, "status", Image.Null)
            verify(!chat.busy && !confirm.visible && !page.pending && !page.viewPreview)
            compare(chat.messages.length, 0)
            compare(chat.draft, "keep this")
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
