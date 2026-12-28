// Desktop Qt only: compare the actual compositor output, including the
// inter-key gaps and rounded corners, rather than just the item bounds.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    id: stage
    width: 1872
    height: 1872
    Item {
        id: host
        property int presses: 0
        MultiPointTouchArea {
            anchors.fill: parent
            mouseEnabled: false
            onPressed: ++host.presses
        }
    }
    Item { id: editorRegion }
    Item { id: keyRegion }
    Component {
        id: overlay
        ChatOverlay {
            function checkHealth() {} // Synthetic turns, no requests.
        }
    }
    Component {
        id: underlay
        Rectangle { z: -1; anchors.fill: parent; color: "black" }
    }
    Component {
        id: projectedReply
        Rectangle { anchors.top: parent.bottom; width: parent.width; color: "black" }
    }
    TestCase {
        name: "KeyboardBounds"
        when: windowShown
        property var chat
        function cleanup() { chat.opened = false }
        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function history() {
            const plain = "MMMMMMMMMMMMMMM\n".repeat(12)
            const rich = "## Heading\n**Bold** and _italic_ on a long line\n\n- One\n- Two\n---\n".repeat(2)
            const rows = []
            for (let i = 0; i < 20; ++i) {
                rows.push({role: "user", text: "Question " + i})
                rows.push({role: "assistant", text: i === 19 ? "Short" : i % 2 ? rich : plain})
            }
            return rows
        }
        // QtTest crops in physical pixels on some software render loops,
        // in logical pixels on others. Calibrate using the captured width.
        function referenceImage(region, others = []) {
            const width = region.width, scale = Screen.devicePixelRatio
            let reference = grabImage(region)
            if (Math.abs(reference.width - width * scale) > 2) {
                for (const box of [region].concat(others)) {
                    box.x = Math.round(box.x * scale)
                    box.y = Math.round(box.y * scale)
                    box.width = Math.round(box.width * scale)
                    box.height = Math.round(box.height * scale)
                }
                reference = grabImage(region)
            }
            verify(Math.abs(reference.width - width * scale) <= 2)
            return reference
        }
        function checkEditor(reference, step) {
            const actual = grabImage(editorRegion)
            if (reference.equals(actual)) return
            compare(actual.size, reference.size)
            // At 1×, Qt software partial redraws can drop two antialiased
            // border pixels to white. Never allow a new dark pixel or glyph.
            let cleared = 0
            for (let y = 0; y < actual.height; ++y) {
                for (let x = 0; x < actual.width; ++x) {
                    const before = reference.pixel(x, y), after = actual.pixel(x, y)
                    if (Qt.colorEqual(before, after)) continue
                    if (!before.r || before.r === 1 || !Qt.colorEqual(after, "white") || ++cleared > 2)
                        fail(step + ": changed editor pixel at " + x + "," + y)
                }
            }
        }
        function test_band_data() {
            const rows = []
            for (const mode of ["read", "type", "ink"])
                rows.push({tag: "side-" + mode, mode}, {tag: "bottom-" + mode, mode, bottom: true})
            return rows
        }
        function test_band(data) {
            host.width = 1404
            host.height = 1872
            chat = createTemporaryObject(overlay, host)
            chat.opened = true
            chat.bottomDocked = !!data.bottom
            // Test a Bottom layout where the reply and actions share a lane.
            control("chatPanel").heightRatio = 0.68
            chat.messages = history()
            chat.mode = data.mode
            chat.draft = "Next question"
            chat.errorText = "Temporarily unavailable. Try again."
            const transcript = control("transcript").parent, send = control("send")
            waitForRendering(chat, 80)
            const start = transcript.mapToItem(stage, 0, transcript.height)
            editorRegion.x = start.x
            editorRegion.y = Math.ceil(start.y) + 1
            editorRegion.width = transcript.width
            editorRegion.height = host.height - editorRegion.y
            verify(send.mapToItem(stage, 0, 0).y > editorRegion.y)
            const reference = referenceImage(editorRegion)

            // Model a renderer ignoring the outer clip. A keyboard backing
            // alone cannot protect the status, mode row and space above it.
            transcript.clip = false
            const dark = createTemporaryObject(projectedReply, transcript, {height: host.height})
            waitForRendering(chat, 80)
            verify(dark.visible && dark.y === transcript.height)
            verify(reference.equals(grabImage(editorRegion)), "Offscreen reply showed through the composer")
            compare(send.text, "Retry")
            mousePress(send)
            verify(send.pressed)
            chat.errorText = ""
            mouseRelease(send)
            verify(!chat.preparing && send.text === "Send", "A held Retry must not submit")
            mouseClick(control("typeMode"))
            compare(chat.mode, "type")
            keyClick(Qt.Key_End)
            mouseClick(control("key_q"))
            compare(chat.draft, "Next questionq")
        }
        function test_pixels_data() {
            return [{tag: "side", w: 1404, h: 1872}, {tag: "wide", w: 1872, h: 1404},
                    {tag: "bottom", w: 1404, h: 1872, bottom: true},
                    {tag: "panoramic", w: 1872, h: 1404, bottom: true},
                    {tag: "compact", w: 480, h: 720}, {tag: "stacked", w: 480, h: 720, bottom: true}]
        }
        function test_pixels(data) {
            host.width = data.w
            host.height = data.h
            chat = createTemporaryObject(overlay, host)
            chat.opened = true
            chat.forceActiveFocus()
            chat.bottomDocked = !!data.bottom
            const panel = control("chatPanel")
            panel.widthRatio = panel.heightRatio = 0.1
            chat.provider = "openrouter"
            chat.session = "1".repeat(32)
            chat.bridgeState = "ready"
            chat.historySupported = chat.documentsAvailable = true
            chat.web.identify({session: chat.session, webEngine: "exa", webSearch: true, webPending: false})
            verify(chat.web.allowed)
            chat.draft = "Next question"
            keyClick(Qt.Key_End)
            const list = control("transcript"), editor = control("textDraft"), key = control("key_q")
            const keyboard = key.parent.parent.parent
            tryVerify(() => key.visible && key.width > 0 && keyboard.height > 4 * key.height)
            waitForRendering(chat, 80)
            const corner = keyboard.mapToItem(stage, 0, 0)
            editorRegion.x = keyRegion.x = corner.x
            editorRegion.y = corner.y
            editorRegion.width = keyRegion.width = keyboard.width
            editorRegion.height = keyboard.height
            keyRegion.y = key.mapToItem(stage, 0, 0).y - keyboard.gap
            keyRegion.height = corner.y + keyboard.height - keyRegion.y
            const reference = referenceImage(editorRegion, [keyRegion]), keys = grabImage(keyRegion)

            // Put real rendered rows in the same pixels before switching modes.
            const rows = history()
            chat.mode = "read"
            chat.messages = rows
            tryVerify(() => list.contentHeight > 3 * list.height)
            waitForRendering(chat, 80)
            verify(!reference.equals(grabImage(editorRegion)), "Read must actually replace these pixels")
            mouseClick(control("typeMode"))
            compare(chat.mode, "type")
            verify(reference.equals(grabImage(editorRegion)), "Read → Type left stale pixels")
            list.contentY = Math.floor(list.contentHeight * 0.45)
            list.parent.following = false
            list.parent.rememberPosition()
            waitForRendering(chat, 80)
            verify(!list.atYEnd)
            checkEditor(reference, "Off-end rows")

            const prompt = {role: "user", text: "Explain"}
            chat.turn = {display: rows.concat([prompt, {role: "assistant", pending: true}])}
            chat.partial = "Streaming text\n".repeat(140)
            waitForRendering(chat, 80)
            checkEditor(reference, "Partial reply")
            chat.messages = rows.concat([prompt, {role: "assistant", text: rows[3].text}])
            chat.turn = null
            chat.partial = ""
            for (let i = 0; i < 5; ++i) {
                chat.mode = "read"
                chat.mode = "type"
            }
            waitForRendering(chat, 80)
            checkEditor(reference, "Final reply and rapid toggles")

            // Independent fault injection: the editor must also cover a dark
            // sibling beneath it. This is not a simulation of e-ink ghosting.
            const dark = createTemporaryObject(underlay, keyboard.parent)
            waitForRendering(chat, 80)
            verify(dark.visible && dark.width >= keyboard.width && dark.height >= keyboard.height)
            verify(reference.equals(grabImage(editorRegion)), "Underlying pixels visible through keys or gaps")
            touchEvent(host).press(0, host, 2, 2).commit().release(0).commit()
            verify(host.presses > 0, "The synthetic page must accept exposed touches")
            host.presses = 0
            const top = list.contentY
            touchEvent(key).press(0).commit().release(0).commit()
            const gap = key.mapToItem(keyboard, key.width + keyboard.gap / 2, key.height / 2)
            touchEvent(keyboard).press(0, keyboard, gap.x, gap.y).commit().release(0).commit()
            compare(chat.draft, "Next questionq")
            compare(list.contentY, top)
            compare(host.presses, 0)

            // The editor itself can be far taller than its clipped text field.
            for (const text of ["long wrapped line with spaces ".repeat(128), "x".repeat(3990)]) {
                chat.draft = text
                keyClick(Qt.Key_End)
                tryVerify(() => editor.y < -editor.parent.height)
                host.height = data.w
                host.width = data.h
                waitForRendering(chat, 80)
                host.width = data.w
                host.height = data.h
                waitForRendering(chat, 80)
                verify(keys.equals(grabImage(keyRegion)), "Wrapped draft leaked onto keys after resize")
                keyClick(Qt.Key_Home)
                tryCompare(editor, "y", 0)
                verify(keys.equals(grabImage(keyRegion)), "Draft lines below the caret leaked onto keys")
            }
        }
    }
}
