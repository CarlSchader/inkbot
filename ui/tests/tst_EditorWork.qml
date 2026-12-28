// Work-count and pixel checks, not desktop timing thresholds for e-ink.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    id: root
    width: 1404
    height: 1872
    Item { id: host }
    Component {
        id: panel
        ChatOverlay {
            function checkHealth() {} // No bridge or network needed.
        }
    }
    Item {
        id: frame
        width: root.width * Screen.devicePixelRatio
        height: root.height * Screen.devicePixelRatio
    }
    TestCase {
        name: "EditorWork"
        when: windowShown
        property var chat
        property var pad
        function init() {
            host.width = root.width
            host.height = root.height
            chat = createTemporaryObject(panel, host)
            chat.opened = true
            chat.mode = "ink"
            chat.forceActiveFocus()
            pad = findChild(chat, "inkSurface")
            tryVerify(() => pad.visible && pad.width > 0)
        }

        function test_utf8Boundaries_data() {
            return [
                {tag: "ascii", text: "word ".repeat(819) + "a"},
                {tag: "two-byte", text: "é".repeat(2048)},
                {tag: "three-byte", text: "霜".repeat(1365) + "a"},
                {tag: "surrogates", text: "🌿".repeat(1024)},
                {tag: "mixed", text: "aé霜🌿".repeat(409) + "aé霜"}
            ]
        }
        function test_utf8Boundaries(row) {
            chat.mode = "type"
            chat.draft = row.text
            keyClick(Qt.Key_End)
            compare(chat.utf8Length(chat.draft), 4096)
            verify(chat.canSend && !chat.tooLong)
            keyClick(Qt.Key_X)
            verify(chat.tooLong && !chat.canSend)
            keyClick(Qt.Key_Backspace)
            compare(chat.draft, row.text)
            verify(!chat.tooLong && chat.canSend)
        }
        function test_unbrokenToken() {
            chat.mode = "type"
            const editor = findChild(chat, "textDraft")
            chat.draft = "Explain " + "x".repeat(3990)
            keyClick(Qt.Key_End)
            compare(editor.wrapMode, TextEdit.WrapAnywhere)
            verify(editor.cursorRectangle.x <= editor.width + 1)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Z)
            compare(chat.draft, "Explain " + "x".repeat(3989) + "zx")
            // Return to word wrapping as soon as the tail is ordinary prose.
            chat.draft += " normal paragraph".repeat(6)
            compare(editor.wrapMode, TextEdit.Wrap)
            chat.draft = " \n".repeat(2048)
            verify(!chat.tooLong && !chat.hasText && !chat.canSend)
        }

        function test_undoBudget() {
            pad.addPoint(Qt.point(20, 20), true)
            pad.addPoint(Qt.point(120, 20), false)
            const before = pad.lineSteps
            for (let i = 0; i < 4096; ++i) {
                const x = 1 - Math.abs((i % 2880) / 1440 - 1)
                pad.addPoint(Qt.point(x * pad.width, 60), i === 0)
            }
            let changes = 0
            const changed = () => ++changes
            pad.lineStepsChanged.connect(changed)
            pad.undo()
            pad.lineStepsChanged.disconnect(changed)
            compare(pad.lineSteps, before)
            compare(pad.pointCount, 2)
            compare(changes, 1, "Publish only the final line-step count")
        }

        function darkAt(fx, fy) {
            const image = grabImage(frame)
            const p = pad.mapToItem(root, fx * pad.width, fy * pad.height)
            const x = Math.round(p.x * image.width / root.width)
            const y = Math.round(p.y * image.height / root.height)
            for (let i = -2; i <= 2; ++i)
                for (let j = -2; j <= 2; ++j)
                    if (image.pixel(x + i, y + j).r < 0.55) return true
            return false
        }

        function test_archiveAfterLift() {
            const paper = pad.children.find(c => c instanceof Canvas)
            const tip = pad.children.find(c => c.serial !== undefined)
            const x = pad.width / 4
            const y = pad.height / 4
            mousePress(pad, x, y)
            mouseRelease(pad, 3 * x, y)
            compare(pad.pointCount, 2)
            tryVerify(() => paper.archived === tip.serial &&
                      !tip.children.some(item => item instanceof Rectangle && item.visible))
            tryVerify(() => darkAt(0.5, 0.25))
        }

        function test_rapidLifts() {
            const paper = pad.children.find(c => c instanceof Canvas)
            const tip = pad.children.find(c => c.serial !== undefined)
            // Hold the idle timer open while inspecting actual frames. A slow
            // test machine must not accidentally test the archived image.
            const timer = pad.data.find(c => c instanceof Timer)
            if (timer) timer.interval = 60000
            tryVerify(() => paper.available)
            waitForRendering(chat, 50)
            const w = pad.width, h = pad.height
            mousePress(pad, w / 8, h / 4)
            try {
                verify(pad.writing && !chat.canSend)
                tryVerify(() => darkAt(1 / 8, 1 / 4))
            } finally {
                // No intervening move: the long final segment must also be live.
                mouseRelease(pad, 7 * w / 8, h / 4)
            }
            tryVerify(() => darkAt(3 / 4, 1 / 4))
            for (let i = 1; i <= 4; i++) {
                mouseClick(pad, i * w / 6, 3 * h / 4)
                tryVerify(() => darkAt(i / 6, 3 / 4))
            }
            compare(pad.pointCount, 6)
            compare(tip.serial, pad.pointCount)
            compare(paper.archived, 0, "No Canvas archive per short pen lift")
            verify(chat.canSend && !pad.writing)
            pad.undo()
            tryVerify(() => !darkAt(4 / 6, 3 / 4) && darkAt(3 / 6, 3 / 4))
            const saved = pad.saveDraft()
            const ink = JSON.stringify(pad.snapshot())
            pad.clear() // detach the saved draft exactly as the composer does
            mouseClick(pad, w / 6, h / 8)
            tryVerify(() => darkAt(1 / 6, 1 / 8))
            pad.clear()
            tryVerify(() => !darkAt(1 / 6, 1 / 8) && !darkAt(3 / 4, 1 / 4))
            pad.restoreDraft(saved)
            tryVerify(() => darkAt(3 / 4, 1 / 4) && darkAt(3 / 6, 3 / 4))
            compare(JSON.stringify(pad.snapshot()), ink)
            mouseClick(pad, w / 6, h / 8)
            const rotated = JSON.stringify(pad.snapshot())
            host.width = 1280
            host.height = 850
            tryVerify(() => darkAt(3 / 4, 1 / 4) && darkAt(1 / 6, 1 / 8))
            compare(JSON.stringify(pad.snapshot()), rotated)
        }
    }
}
