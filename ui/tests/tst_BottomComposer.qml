// Exercise the actual dock and editor with a synthetic page, no bridge or capture.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 2160
    height: 2160
    Item {
        id: host
        readonly property var rmSceneView: paper
        Item {
            id: paper
            anchors.fill: parent
            property var document
            property int page: 0
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function viewToScene(p) { return p }
            property int contacts: 0
            MouseArea { anchors.fill: parent; onPressed: ++paper.contacts }
            MultiPointTouchArea { anchors.fill: parent; mouseEnabled: false; onPressed: ++paper.contacts }
        }
    }
    Component {
        id: overlay
        ChatOverlay {
            property int sends: 0
            function checkHealth(opening = false) {
                if (!opening) ++sends
                else finishHealth({ok: true, session: "a".repeat(32), demo: false, provider: "custom",
                                   documents: true, documentActions: true})
            }
        }
    }
    TestCase {
        name: "BottomComposer"
        when: windowShown
        property var chat
        property var dock
        property var pad

        function item(name) {
            const child = findChild(chat, name)
            verify(!!child, name)
            return child
        }
        function box(child) {
            return child.mapToItem(dock, 0, 0, child.width, child.height)
        }
        function init() {
            host.width = 1404
            host.height = 1872
            paper.contacts = paper.page = 0
            paper.document = {id: "11111111-1111-4111-8111-111111111111", visibleName: "Notes", pageCount: 4}
            chat = createTemporaryObject(overlay, host)
            chat.opened = true
            chat.bottomDocked = true
            chat.draft = "<b>Ridge</b>\nExplain the steepest part of this sketch. ".repeat(4)
            dock = item("chatPanel")
            pad = item("inkSurface")
            chat.forceActiveFocus()
        }
        function cleanup() {
            compare(paper.contacts, 0, "Panel gesture escaped to the notebook")
            compare(chat.sends, 0, "Implicit Send")
            chat.opened = false
        }
        function profiles() {
            const rows = []
            for (const [w, h] of [[1404, 1872], [1620, 2160], [954, 1696]])
                rows.push({tag: w + " portrait", w, h}, {tag: w + " landscape", w: h, h: w})
            return rows
        }
        function test_layout_data() { return profiles() }
        function test_layout(row) {
            host.width = row.w
            host.height = row.h
            // Grow up to, but not through, the stacked-layout breakpoint.
            for (const ratio of [0, Math.min(0.6, 0.79 * row.w / row.h)]) {
                dock.heightRatio = ratio
                chat.mode = "type"
                waitForRendering(chat, 60)
                verify(dock.separateEditor)
                const field = item("textDraft").parent.parent
                const keyboard = field.parent, key = item("key_q")
                const first = box(key), last = box(item("key_Enter")), send = box(item("send"))
                const list = box(item("transcript"))
                const draft = box(field)
                verify(draft.y >= dock.margin && draft.y <= dock.margin + (dock.panoramic ? 0 : 2 * chat.em),
                       "Fill the lane except for the grip and one progress line")
                compare(send.y, dock.height - dock.margin - chat.navHeight)
                compare(last.y + last.height, send.y - chat.gap)
                compare(first.y, last.y - 3 * (key.height + keyboard.gap))
                compare(box(field).y + field.height + 2 * keyboard.gap, first.y)
                verify(list.x + list.width <= dock.inputX)
                chat.partial = "Reply in progress"
                waitForRendering(chat, 60)
                compare(box(field), draft, "Streaming must not move the draft")
                chat.partial = ""
                chat.errorText = "Check the connection before resending. ".repeat(4)
                chat.otherDraft = {mode: "type", text: "Parked"}
                waitForRendering(chat, 60)
                compare(box(key), first)
                compare(box(item("key_Enter")), last)
                verify(box(item("chatError")).y >= dock.margin - 1)
                if (!dock.panoramic) {
                    const swap = box(item("swapDraft"))
                    verify(swap.y + swap.height <= box(field).y)
                }
                chat.otherDraft = null
                chat.errorText = ""
                chat.mode = "ink"
                waitForRendering(chat, 60)
                compare(box(item("send")), send)
                compare(box(item("transcript")), list)
                const ink = box(pad), clear = box(item("clearInk"))
                compare(ink.width, 2 * ink.height)
                compare(ink.y + ink.height, send.y - chat.gap)
                if (row.w < row.h || (ratio && row.w >= 1872))
                    compare(ink.width, dock.inputWidth, "Use the entire available width")
                if (!ratio && row.w >= 1872) {
                    verify(ink.width > 0.67 * dock.inputWidth, "Use the spare landscape height")
                    verify(clear.x + clear.width <= ink.x - chat.gap)
                    verify(send.y - clear.y - clear.height >= chat.buttonHeight, "Keep Clear away from the footer")
                }
                const hint = item("inkDraftExcerpt")
                if (dock.panoramic) verify(!hint.visible)
                else {
                    verify(hint.visible && hint.text.startsWith("<b>Ridge</b>") && hint.lineCount <= 3)
                    compare(hint.textFormat, Text.PlainText)
                    verify(box(hint).y + hint.height <= Math.min(ink.y, box(item("fullInk")).y))
                    mouseClick(hint)
                    verify(!chat.hasInk)
                }
            }
        }
        function test_tallFallbackGlyphs() {
            dock.heightRatio = 652 / host.height
            chat.draft = "山の手帳".repeat(110)
            chat.mode = "ink"
            const hint = item("inkDraftExcerpt")
            // Simulate taller fallback metrics even on hosts without CJK fonts.
            hint.font.pixelSize = Math.round(chat.em * 1.4)
            waitForRendering(chat, 60)
            verify(!hint.visible || (box(hint).y >= dock.margin && hint.contentHeight <= hint.height))
            const label = item("fullInk").parent.children.find(c => c instanceof Text && c.text === "Text included")
            verify(label && label.visible)
            compare(chat.draft, "山の手帳".repeat(110))
        }
        function test_tapToEdit_data() {
            return [{tag: "Side", bottom: false}, {tag: "Bottom", bottom: true}]
        }
        function test_tapToEdit(row) {
            chat.bottomDocked = row.bottom
            chat.draft = "lines above\n".repeat(30) + "abcdefgh"
            keyClick(Qt.Key_End)
            const editor = item("textDraft")
            tryVerify(() => editor.y < 0)
            const before = chat.draft
            for (const finger of [false, true]) {
                const rect = editor.positionToRectangle(before.length - 4)
                const x = Math.round(rect.x), y = Math.round(rect.y + rect.height / 2)
                if (finger) touchEvent(editor).press(0, editor, x, y).commit().release(0, editor, x, y).commit()
                else mouseClick(editor, x, y)
                compare(editor.cursorPosition, before.length - 4)
                mouseClick(item("key_q"))
                verify(chat.draft.endsWith("abcdqefgh"))
                mouseClick(item("key_Back"))
                compare(chat.draft, before)
                keyClick(Qt.Key_End)
            }
        }
        function test_staleContact_data() {
            const rows = []
            for (const target of ["key_q", "key_Back", "textDraft"]) {
                for (const change of ["document", "page", "mode", "reopen", "resize", "draft", "disable", "layer", "focus"])
                    rows.push({tag: target + "-" + change, target, change})
            }
            return rows
        }
        function test_staleContact(row) {
            chat.draft = "Original"
            keyClick(Qt.Key_End)
            const editor = item("textDraft"), target = item(row.target)
            const caret = editor.positionToRectangle(2)
            const p = target === editor ? editor.mapToItem(host, caret.x, caret.y + caret.height / 2) :
                                          target.mapToItem(host, target.width / 2, target.height / 2)
            const held = touchEvent(host)
            held.press(0, host, p.x, p.y).commit()
            if (target !== editor) verify(target.pressed)
            // End at the very same pixels, sometimes even the same label and
            // text. The earlier contact still belongs to the previous field.
            switch (row.change) {
            case "document":
                paper.document = {id: "22222222-2222-4222-8222-222222222222", visibleName: "Notes", pageCount: 4}
                if (row.target !== "key_q") chat.draft = "Next book"
                break
            case "page": ++paper.page; break
            case "mode": chat.mode = "ink"; chat.mode = "type"; break
            case "reopen": chat.opened = false; chat.opened = true; break
            case "resize": dock.heightRatio = 0.5; dock.heightRatio = 0; break
            case "draft": chat.draft = "Replacement"; chat.draft = "Original"; break
            case "disable": chat.preparing = true; chat.preparing = false; break
            case "layer": mouseClick(item("key_123")); mouseClick(item("key_ABC")); break
            case "focus": paper.forceActiveFocus(); chat.forceActiveFocus(); break
            }
            keyClick(Qt.Key_End)
            const expected = chat.draft
            held.release(0, host, p.x, p.y).commit()
            compare(chat.draft, expected)
            compare(editor.cursorPosition, expected.length)
            mouseClick(item("key_q"))
            compare(chat.draft, expected + "q", "A fresh press still works")
        }
        function test_shortcuts() {
            const before = chat.draft
            keyClick(Qt.Key_End)
            keyClick(Qt.Key_Z, Qt.ControlModifier)
            keyClick(Qt.Key_V, Qt.MetaModifier)
            keyClick(Qt.Key_Backspace, Qt.ControlModifier)
            compare(chat.draft, before)
        }
        function test_stableInk_data() { return profiles() }
        function test_stableInk(row) {
            host.width = row.w
            host.height = row.h
            chat.mode = "ink"
            chat.errorText = "Connection lost. Retry may cost extra."
            waitForRendering(chat, 60)
            const ink = box(pad)
            for (const x of [ink.x - 4, ink.x + ink.width + 4]) {
                if (x <= dock.inputX || x >= dock.inputX + dock.inputWidth) continue
                const y = ink.y + ink.height / 2
                mouseClick(dock, x, y)
                touchEvent(dock).press(0, dock, x, y).commit().release(0, dock, x, y).commit()
                compare(pad.pointCount, 0, "Letterbox contact became ink")
            }
            mousePress(pad, ink.width / 4, ink.height / 2)
            try {
                verify(pad.writing && !chat.errorText)
                compare(box(pad), ink, "Clearing an error must not move the pen")
                chat.errorText = "A late warning while writing. ".repeat(6)
                chat.otherDraft = {mode: "type", text: "Parked"}
                waitForRendering(chat, 60)
                compare(box(pad), ink, "A notice must not move the pen")
                verify(!item("clearInk").enabled && !item("send").enabled)
            } finally { mouseRelease(pad, 3 * ink.width / 4, ink.height / 2) }
            const original = JSON.stringify(pad.snapshot())
            mouseClick(item("fullInk"))
            verify(item("inkSheet").visible && !chat.canSend)
            mouseClick(item("doneInk"))
            compare(JSON.stringify(pad.snapshot()), original)
            mouseClick(item("undoInk"))
            verify(!chat.hasInk && chat.hasText)
            compare(chat.otherDraft.text, "Parked")
        }
        function test_gripAndRotation() {
            host.width = 1872
            host.height = 1404
            chat.mode = "ink"
            mouseClick(pad)
            chat.attachView = true
            const original = JSON.stringify(chat.saveDraft()), grants = chat.permissions()
            const grip = item("resizeHandle"), clear = item("clearInk"), send = item("send")
            const old = box(pad)
            mousePress(grip)
            try {
                mouseMove(grip, 120, -100)
                verify(dock.resizing && !clear.enabled && !send.enabled && !pad.enabled)
                compare(box(pad), old)
                for (const target of [clear, send]) touchEvent(target).press(0).commit().release(0).commit()
                keyClick(Qt.Key_Return, Qt.ControlModifier)
                compare(JSON.stringify(chat.saveDraft()), original)
            } finally { mouseRelease(grip, 120, -100) }
            verify(!chat.attachView && chat.permissions().revision > grants.revision)
            verify(clear.enabled && send.enabled && box(pad).height > old.height)
            compare(JSON.stringify(chat.saveDraft()), original)
            chat.attachView = true
            mousePress(pad, 50, 50)
            mouseMove(pad, 120, 90)
            const accepted = JSON.stringify(chat.saveDraft())
            host.width = 1404
            host.height = 1872
            mouseRelease(pad, 300, 180)
            verify(!chat.attachView && !pad.writing)
            compare(JSON.stringify(chat.saveDraft()), accepted, "Do not join two coordinate spaces")
        }
    }
}
