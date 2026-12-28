// Run via tests/integration.sh. Exercise the same local-file Loader as the tablet.
import QtQuick 2.15
import QtTest 1.3

Item {
    width: 2160
    height: 2160

    Item {
        id: page
        Rectangle {
            id: scene
            anchors.fill: parent
            color: "white"
            property var document: ({id: "811b44d5-08e3-4643-91e7-0996f62a0dee", visibleName: "Sketches", pageCount: 8})
            property int page: 2
            function viewToScene(p) { return Qt.point(p.x / 2 + 45, p.y / 2 + 85) }

            Rectangle { x: 12; y: 24; width: 80; height: 60; color: "steelblue" }
            MouseArea {
                anchors.fill: parent
                onPressed: test.pageEvents++
                onWheel: test.pageEvents++
            }
            MultiPointTouchArea {
                anchors.fill: parent
                mouseEnabled: false
                minimumTouchPoints: 2
                maximumTouchPoints: 2
                onPressed: test.pageEvents++
            }
        }
        Loader {
            id: loader
            property var rmSceneView: scene
            readonly property bool rmAllowQtGrab: true
            active: false
            anchors.fill: parent
            source: "../ui/ChatOverlay.qml"
        }
    }

    TestCase {
        id: test
        name: "Chat"
        when: windowShown
        property int pageEvents: 0
        readonly property var chat: loader.item

        function initTestCase() {
            // Refuse to post if another HTTP bridge (possibly billable) is present.
            compare(health(), null, "Stop the bridge on port 47831 before running this test")
        }

        function cleanup() {
            loader.active = false
            scene.visible = true
            loader.rmSceneView = scene
            pageEvents = 0
        }

        function control(name) {
            const item = findChild(chat, name)
            verify(item && item.visible && item.width > 0 && item.height > 0, name + " not visible")
            const p = item.mapToItem(page, 0, 0)
            verify(p.x >= -1 && p.y >= -1 && p.x + item.width <= page.width + 1
                   && p.y + item.height <= page.height + 1, name + " outside viewport")
            return item
        }

        function tap(name) {
            const item = control(name)
            touchEvent(item).press(0).commit().release(0).commit()
        }

        function openChat(width, height) {
            page.width = width
            page.height = height
            loader.active = true
            compare(loader.status, Loader.Ready)
            verify(waitForRendering(page))
            compare(chat.opened, false)
            mouseClick(page, 10, 10)
            compare(pageEvents, 1, "Launcher must leave the page interactive")
            compare(control("chatTab").text, "InkBot")
            tap("chatTab")
            tryCompare(chat, "opened", true)
            tryCompare(chat, "checking", false)
            compare(control("chatTitle").text, "InkBot")
            compare(pageEvents, 1, "Launcher tap leaked onto page")
        }

        function test_layout_data() {
            // Distinct display sizes: https://remarkable.com/shop/compare
            // These are synthetic Qt viewports, not firmware or DPI claims:
            // tests/rmemu/README.md notes a smaller active UI on Paper Pro.
            const displays = [
                [1404, 1872], // reMarkable 1, 2 and Paper Pure
                [1620, 2160], // Paper Pro
                [954, 1696]   // Paper Pro Move
            ]
            const rows = []
            function add(w, h) {
                for (const bottom of [false, true])
                    rows.push({tag: w + "x" + h + (bottom ? "-bottom" : "-side"), w, h, bottom})
            }
            for (const [w, h] of displays) {
                add(w, h)
                add(h, w)
            }
            add(480, 720) // Additional compact stress cases, not tablet models.
            add(800, 600)
            return rows
        }

        function inPanel(panel, name) {
            const item = control(name)
            const p = item.mapToItem(panel, 0, 0)
            verify(p.x >= -1 && p.y >= -1 && p.x + item.width <= panel.width + 1
                   && p.y + item.height <= panel.height + 1, name + " outside chat panel")
            return item
        }

        function twoFingers(item) {
            const gesture = touchEvent(item)
            gesture.press(0, item, 4, 20).press(1, item, 4, 90).commit()
            gesture.release(0, item, 4, 20).release(1, item, 4, 90).commit()
        }

        function test_layout(size) {
            openChat(size.w, size.h)
            // Set presentation directly: this matrix must not save layout
            // preferences. The real toggle + persistence run in tst_actions.qml.
            if (size.bottom) chat.bottomDocked = true
            waitForRendering(page, 100)
            const panel = control("chatPanel")
            const edge = panel.mapToItem(page, 0, 0)
            compare(edge.x + panel.width, page.width)
            compare(edge.y + panel.height, page.height)
            verify(size.bottom ? edge.x === 0 && edge.y > 0 : edge.y === 0 && edge.x > 0,
                   "Leave the page exposed above Bottom or to the left of Side")
            compare(inPanel(panel, "dockToggle").text, size.bottom ? "Side" : "Bottom")
            for (const name of ["chatTitle", "providerStatus", "documentAccessSummary"]) {
                const label = inPanel(panel, name)
                verify(!label.truncated && label.contentWidth <= label.width + 1 && label.contentHeight <= label.height + 1,
                       name + " does not fit")
            }
            for (const name of ["newChat", "closeChat", "circle", "attachView", "quickActions", "resizeHandle",
                                "typeMode", "inkMode", "readMode", "send",
                                "key_q", "key_p", "key_Shift", "key_Back", "key_123", "key_Enter"])
                inPanel(panel, name)
            mouseDrag(scene, 5, 10, 0, 110)
            compare(pageEvents, 2, "Exposed page should accept drawing")
            mouseWheel(scene, 4, 20, 0, 120)
            compare(pageEvents, 3, "Exposed page should accept scrolling")
            twoFingers(scene)
            verify(pageEvents > 3, "Exposed page should accept multi-touch")
            const before = pageEvents
            mouseWheel(panel, 4, 20, 0, 120)
            compare(pageEvents, before, "Wheel event leaked through panel")
            twoFingers(panel)
            compare(pageEvents, before, "Multi-touch leaked through panel")
            tap("key_q")
            keyClick("x")
            compare(chat.draft, "qx")
            keyClick(Qt.Key_Backspace)
            compare(chat.draft, "q")
            verify(control("send").enabled)
            tap("inkMode")
            waitForRendering(page, 100)
            const pad = inPanel(panel, "inkSurface")
            inPanel(panel, "undoInk")
            inPanel(panel, "clearInk")
            mouseDrag(pad, 10, 10, pad.width / 2, pad.height / 2)
            compare(pad.strokes.length, 1)
            verify(pad.strokes[0].length > 1 && chat.hasText && chat.hasInk && chat.canSend)
            tap("clearInk")
            compare(pad.strokes.length, 0)
            tap("readMode")
            chat.messages = [{role: "user", text: "Example"},
                             {role: "assistant", text: "A line of the reply.\n".repeat(140)}]
            const thread = inPanel(panel, "transcript")
            tryVerify(() => thread.contentHeight > 2 * thread.height)
            waitForRendering(page, 100)
            // A reader can move away from the end of a completed reply.
            thread.contentY = thread.contentHeight - thread.height
            tryVerify(() => thread.atYEnd)
            const end = thread.contentY
            mouseDrag(thread, thread.width / 2, thread.height * 0.25, 0, Math.min(160, thread.height * 0.4))
            tryVerify(() => !thread.moving && !thread.atYEnd && thread.contentY < end - 10, 2000,
                      "Reply must scroll within the panel")
            verify(!chat.layoutSaving && !chat.busy)
            compare(pageEvents, before, "Input on the panel leaked through to the page")
            tap("closeChat")
            compare(chat.opened, false)
            mouseClick(page, page.width - 5, page.height - 10)
            compare(pageEvents, before + 1, "Hidden panel must restore page input")
            tap("chatTab")
            compare(chat.draft, "q", "Hide/show should preserve the draft")
        }

        function test_unavailableCapture() {
            openChat(954, 1696)
            tap("key_q")
            tap("inkMode")
            const pad = control("inkSurface")
            mouseDrag(pad, 10, 10, 60, 60)
            const strokes = JSON.stringify(pad.strokes)
            page.width = 1696
            page.height = 954
            verify(waitForRendering(page))
            tap("attachView")
            compare(control("attachView").selected, true)
            scene.visible = false
            tap("send")
            tryVerify(() => !chat.busy && chat.errorText.length > 0)
            verify(/view|page|capture/i.test(chat.errorText), "Do not silently drop a requested attachment")
            compare(chat.messages.length, 0)
            compare(chat.draft, "q")
            compare(JSON.stringify(pad.strokes), strokes)
        }

        function health() {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", "http://127.0.0.1:47831/health")
            xhr.send()
            tryCompare(xhr, "readyState", XMLHttpRequest.DONE, 2000)
            if (xhr.status === 0) return null
            compare(xhr.status, 200)
            return JSON.parse(xhr.responseText)
        }

        function sendAndCheckReply(text, ink, image = false) {
            tryCompare(chat, "canSend", true)
            tap("send")
            tryCompare(chat, "busy", false, image ? 12000 : 5000, image ? "Page capture/send" : "Send")
            compare(chat.errorText, "", image ? "Page capture/send" : "Send")
            compare(chat.draft, "")
            compare(chat.mode, "read")
            compare(chat.provider, "demo")
            verify(control("providerStatus").text.includes("Offline demo"))
            verify(!findChild(chat, "documentAccess").visible, "Demo cannot grant saved file access")
            const transcript = control("transcript")
            tryVerify(() => transcript.contentHeight > 0)
            const messages = chat.messages
            const user = messages[messages.length - 2]
            const reply = messages[messages.length - 1]
            compare(user.role, "user")
            compare(user.text || "", text)
            compare(!!user.ink, ink)
            compare(reply.role, "assistant")
            const kind = ink ? (text ? "text and ink" : "ink") : "text"
            verify(reply.text.indexOf("Offline demo: received your " + kind) === 0)
            compare(reply.text.includes("context"), !!loader.rmSceneView)
            compare(reply.text.includes("page image"), image)
            verify(!JSON.stringify(messages).includes("data:image/"), "Page images must not persist in chat")
        }

        function test_conversation() {
            openChat(1404, 1872)
            const label = control("contextIndicator")
            tryVerify(() => label.text.includes("Sketches"))
            const first = label.text
            scene.page++
            tryVerify(() => label.text !== first, 2000, "Page change did not reach the header")
            const view = control("attachView")
            tryCompare(view, "enabled", true)
            compare(view.selected, false)
            tap("attachView")
            compare(view.selected, true)
            tap("closeChat")
            tap("chatTab")
            tryCompare(chat, "checking", false)
            compare(view.selected, false, "Closing should disarm capture")
            tap("attachView")
            compare(view.selected, true)
            scene.document = {id: "0a773171-91d9-46a6-ba51-2a542cf5d2d7", visibleName: "Journal", pageCount: 6}
            tryVerify(() => label.text.includes("Journal"))
            compare(view.selected, false, "Document switch should disarm capture")

            tap("key_Shift")
            tap("key_q")
            tap("key_Space")
            tap("key_q")
            tap("key_Back")
            // Page switches relabel the same targets; a new frame isn't guaranteed.
            const firstKey = control("key_q")
            const switchKey = control("key_123")
            tap("key_123")
            tryCompare(firstKey, "text", "1")
            tryCompare(switchKey, "text", "ABC")
            tap("key_1")
            tap("key_ABC")
            tryCompare(firstKey, "text", "q")
            tryCompare(switchKey, "text", "123")
            compare(chat.draft, "Q 1")
            tap("inkMode")
            const pad = control("inkSurface")
            mouseDrag(pad, 15, 15, pad.width / 2, pad.height / 2)
            mouseClick(pad)
            compare(pad.strokes.length, 2)
            tap("undoInk")
            compare(pad.strokes.length, 1)
            verify(pad.strokes[0].length > 1)

            tap("send")
            tryVerify(() => !chat.busy && chat.errorText.length > 0)
            verify(control("chatError").text.includes("InkBot"))
            compare(chat.messages.length, 0)
            compare(chat.draft, "Q 1")
            compare(pad.strokes.length, 1)
            console.info("INKBOT_TEST_START_DEMO")
            tryVerify(() => {
                const state = health()
                return state && state.ok && state.demo === true && state.provider === "demo" && !state.documents
                        && /^[0-9a-f]{32}$/.test(state.session)
            }, 5000, "Waiting for local -demo bridge")

            sendAndCheckReply("Q 1", true)
            compare(chat.messages.length, 2)
            compare(control("assistantLabel").text, "OFFLINE DEMO")
            tap("inkMode")
            tap("inkSurface")
            tap("attachView")
            sendAndCheckReply("", true, true)
            compare(view.selected, false, "Capture must be one shot")
            for (let i = 0; i < 5; ++i) {
                tap("typeMode")
                tap("key_q")
                sendAndCheckReply("q", false)
            }
            compare(chat.messages.length, 10, "Keep only the most recent five pairs")
            const thread = control("transcript")
            const readHeight = thread.height
            tap("typeMode")
            tryCompare(chat, "mode", "type")
            // The keyboard can already be painted by the time the tap returns.
            tryVerify(() => thread.height > 0 && thread.height < readHeight && !thread.moving
                      && thread.contentHeight > thread.height + 40, 2000, "Typing should leave a scrollable transcript")
            const from = thread.contentY
            mouseDrag(thread, thread.width / 2, thread.height / 2, 0, from > 30 ? 120 : -120)
            tryVerify(() => Math.abs(thread.contentY - from) > 10, 1000, "Transcript should scroll")
            tap("attachView")
            tap("newChat")
            compare(chat.messages.length, 10, "New Chat should require confirmation")
            tap("newChat")
            compare(chat.messages.length, 0)
            compare(chat.draft, "")
            compare(chat.errorText, "")
            compare(view.selected, false, "New chat should disarm capture")
            loader.rmSceneView = null
            tryCompare(view, "enabled", false)
            tap("typeMode")
            tap("key_q")
            sendAndCheckReply("q", false)
            compare(pageEvents, 1)
        }
    }
}
