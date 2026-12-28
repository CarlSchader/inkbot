// The top-level controls must be safe to use without generating a chat,
// changing a grant, or moving a held Send target underneath another finger.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 2160
    height: 2160
    Item {
        id: host
        readonly property var rmSceneView: paper
        readonly property bool rmAllowQtGrab: true
        Item {
            id: paper
            anchors.fill: parent
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            readonly property var document: ({id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", visibleName: "Field notes", pageCount: 10})
            property int page: 2
            property int presses: 0
            function viewToScene(p) { return p }
            MouseArea { anchors.fill: parent; onPressed: paper.presses++ }
        }
    }
    Component {
        id: panel
        ChatOverlay {
            property var calls: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.url = url },
                    setRequestHeader: function() {},
                    abort: function() {},
                    send: function() { calls.push(xhr) },
                    reply: function(value, status = 200) {
                        xhr.status = status
                        xhr.responseText = JSON.stringify(value)
                        xhr.readyState = XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }
    TestCase {
        name: "Sheets"
        when: windowShown
        property var chat
        readonly property string owner: "a".repeat(32)
        readonly property var ready: ({ok: true, provider: "custom", demo: false, session: owner,
            version: "0.11.0", updates: false, history: true, historyThreads: true,
            documents: true, documentAccess: {text: true, library: true, images: true},
            documentActions: true, webEngine: "exa", webSearch: true, webPending: false})
        function take(path) {
            const call = chat.calls.shift()
            verify(!!call && call.url === "http://127.0.0.1:47831" + path, path)
            return call
        }
        function init() {
            host.width = 1404
            host.height = 1872
            paper.presses = 0
            paper.page = 2
            chat = createTemporaryObject(panel, host)
            chat.opened = true
            take("/health").reply(ready)
            take("/v1/history").reply({revision: "b".repeat(32), thread: "", remember: true, messages: []})
            chat.draft = "Keep this"
        }
        function cleanup() {
            chat.opened = false
            compare(chat.calls.length, 0, "Unrequested bridge call")
            compare(paper.presses, 0, "Panel input leaked to the paper")
        }
        function item(name) {
            const target = findChild(chat, name)
            verify(!!target, name)
            return target
        }
        function tap(name) {
            waitForRendering(chat, 40)
            const target = item(name)
            verify(target.visible && target.enabled, name)
            mouseClick(target)
        }
        function test_navigation() {
            for (const name of ["tools", "menu", "sharing"]) {
                tap(name + "Button")
                compare(chat.sheet, name)
                keyClick(Qt.Key_Return, Qt.ControlModifier)
                verify(!chat.canSend && !item("send").visible)
                keyClick(Qt.Key_Escape)
                verify(chat.opened && chat.canSend)
            }
            tap("sharingButton")
            tap("historySettingsLink")
            verify(item("historyToggle").visible && !item("historyList").visible)
            tap("historyBack")
            tap("toolsButton")
            verify(!item("attachView").detail.includes("Review"), "Desktop attachments have no review step")
            tap("attachView")
            verify(chat.attachView && item("webDisclosure").text.includes("once without preview"))
            compare(item("send").text, "Send")
            tap("toolsButton")
            tap("attachView")
            verify(!chat.attachView)
            tap("toolsButton")
            tap("circle")
            compare(item("toolsButton").text, "Cancel")
            tap("toolsButton")
            verify(chat.canSend && !chat.sheet)
            compare(chat.draft, "Keep this")
            tap("closeChat")
            verify(!chat.opened)
        }

        function test_staleRelease_data() {
            return ["circle", "attachView", "quickActions", "documentAccess", "webButton", "historySettingsLink",
                    "dockToggle", "newChat", "updates"].map(tag => ({tag: tag}))
        }
        function test_staleRelease(row) {
            const action = item(row.tag)
            const menu = action.sourceSheet
            tap(menu + "Button")
            waitForRendering(chat, 50)
            const held = touchEvent(action)
            held.press(0).commit()
            verify(action.pressed)
            tap("sheetBack")
            tap(menu + "Button")
            held.release(0).commit()
            compare(chat.sheet, menu, "A stale activation opened a different page")
            verify(!chat.confirmClear && !chat.attachView && !chat.bottomDocked && !chat.layoutSaving)
            tap("sheetBack")
            verify(chat.canSend && chat.draft === "Keep this")
        }

        function test_inkShield_data() {
            const rows = []
            for (const name of ["toolsButton", "sharingButton", "menuButton", "providerButton", "historyButton", "send", "closeChat"])
                for (const after of [false, true])
                    rows.push({tag: name + (after ? "-after" : "-during"), name, after})
            return rows
        }
        function test_inkShield(row) {
            tap("inkMode")
            const target = item(row.name), held = touchEvent(target)
            held.press(0).commit()
            verify(target.pressed)
            const before = JSON.stringify(chat.permissions())
            tap("fullInk")
            const shield = item("inkSheet")
            verify(shield.visible && !target.enabled && !target.pressed)
            for (const name of ["menuButton", "toolsButton", "sharingButton", "providerButton", "historyButton", "send", "closeChat"]) {
                const covered = item(name)
                verify(!covered.enabled)
                mouseClick(covered)
            }
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            if (row.after) tap("doneInk")
            held.release(0).commit()
            verify(!chat.sheet && !chat.showModel && !chat.history.editing && chat.opened && !chat.busy)
            compare(shield.visible, !row.after)
            if (!row.after) tap("doneInk")
            compare(JSON.stringify(chat.permissions()), before)
            compare(chat.draft, "Keep this")
        }
        function test_heldExpandAcrossMenu() {
            tap("inkMode")
            const expand = item("fullInk"), held = touchEvent(expand)
            held.press(0).commit()
            verify(expand.pressed)
            tap("menuButton")
            verify(!expand.visible && !expand.pressed)
            tap("sheetBack")
            held.release(0).commit()
            verify(!item("inkSheet").visible && chat.canSend)
        }

        function test_directHistoryRecovery() {
            chat.opened = false
            chat.opened = true
            take("/health").reply(Object.assign({}, ready, {documents: false, webEngine: undefined, webSearch: undefined, webPending: undefined}))
            take("/v1/history").reply({error: "private"}, 503)
            verify(!chat.documentsAvailable && !chat.web.available)
            verify(item("historyButton").text.includes("!") && item("historyStatusLabel").text.includes("memory"))
            verify(item("chatError").visible && !item("chatError").text.includes("private"))
            tap("historyButton")
            verify(item("historyRetry").visible && item("historyRetry").enabled && !chat.canSend)
            tap("historyBack")
            compare(chat.draft, "Keep this")
        }

        function test_readerAndKeyboard() {
            chat.messages = [{role: "user", text: "Example"},
                             {role: "assistant", text: "**A long reply.** More details here.\n".repeat(180)}]
            const thread = item("transcript")
            const editor = item("editorArea")
            for (const bottom of [false, true]) {
                chat.bottomDocked = bottom
                tap("readMode")
                waitForRendering(chat, 50)
                tryVerify(() => thread.contentHeight > 3 * thread.height)
                mouseDrag(thread, thread.width / 2, thread.height * 0.7, 0, -thread.height * 0.45,
                          Qt.LeftButton, Qt.NoModifier, 25)
                tryVerify(() => thread.contentY > 0 && !thread.moving && !thread.parent.following)
                const y = thread.contentY, height = thread.height
                for (const sheet of ["toolsButton", "sharingButton", "menuButton"]) {
                    tap(sheet)
                    tap("sheetBack")
                    waitForRendering(chat, 40)
                    compare(thread.height, height)
                    compare(thread.contentY, y)
                }
                tap("typeMode")
                chat.draft = "Line of a long draft.\n".repeat(120)
                keyClick(Qt.Key_End)
                tap("key_q")
                verify(chat.draft.endsWith("q"))
                const corner = thread.mapToItem(editor, thread.width, thread.height)
                verify(corner.x <= 0 || corner.y <= 0, "Long reply must stop at the editor boundary")
            }
        }

        function test_failureWhileReadingMenu() {
            tap("send")
            take("/health").reply(ready)
            const post = take("/v1/chat")
            tap("menuButton")
            verify(!item("newChat").enabled && item("dockToggle").enabled)
            post.reply({error: "Try again"}, 503)
            verify(chat.composing && !chat.sheet && item("chatError").visible)
            compare(item("send").text, "Retry")
            compare(chat.draft, "Keep this")
        }

        function test_draftDisclosure_data() {
            return [{tag: "portrait", w: 1404, h: 1872}, {tag: "move", w: 954, h: 1696},
                    {tag: "landscape", w: 1696, h: 954}, {tag: "compact", w: 480, h: 720},
                    {tag: "small-wide", w: 800, h: 600}, {tag: "minimum", w: 576, h: 720}]
        }
        function test_draftDisclosure(row) {
            host.width = row.w
            host.height = row.h
            const dock = item("chatPanel")
            const exposure = item("webDisclosure")
            const send = item("send")
            const position = () => send.mapToItem(host, 0, 0)
            for (const bottom of [false, true]) {
                chat.bottomDocked = bottom
                dock.heightRatio = 0.01
                chat.draft = "Question"
                chat.mode = "type"
                waitForRendering(chat, 70)
                const before = position()
                verify(position().y + send.height >= host.height - 2 * chat.em)
                for (const mode of ["type", "ink", "read"]) {
                    chat.mode = mode
                    chat.errorText = "Connection problem. ".repeat(10)
                    waitForRendering(chat, 50)
                    compare(position(), before, "A mode or status change moved Send")
                    const note = exposure.text
                    verify(exposure.visible && note.includes("Exa") && note.includes("local AI") && note.includes("cost"))
                    verify(note.includes("one saved page") && note.includes("without preview"))
                    verify(item("historyStatusLabel").text.includes("unencrypted"))
                    verify(item("webSummary").text.includes("On") && item("documentAccessSummary").text.includes("Library on"))
                    const area = item("editorArea")
                    const list = item("transcript")
                    verify(list.mapToItem(area, list.width, list.height).x <= 1
                        || list.mapToItem(area, list.width, list.height).y <= 1, "Transcript over editor")
                    verify(exposure.mapToItem(dock, exposure.width, exposure.height).y < dock.height)
                    verify(area.mapToItem(send, 0, area.height).y <= 1)
                }
                chat.draft = ""
                waitForRendering(chat, 50)
                verify(!exposure.visible && item("sharingButton").visible && !chat.canSend)
                compare(position(), before)
            }
        }

        function test_pendingWebDisclosure_data() {
            return [{tag: "portrait", w: 1404, h: 1872}, {tag: "move", w: 954, h: 1696},
                    {tag: "landscape", w: 1696, h: 954}, {tag: "compact", w: 480, h: 720},
                    {tag: "small-wide", w: 800, h: 600}, {tag: "minimum", w: 576, h: 720}]
        }
        function test_pendingWebDisclosure(row) {
            chat.opened = false
            host.width = row.w
            host.height = row.h
            chat.opened = true
            take("/health").reply(Object.assign({}, ready, {webSearch: false, webPending: true}))
            take("/v1/history").reply({revision: "b".repeat(32), thread: "", remember: true, messages: []})
            chat.draft = "Question"
            const dock = item("chatPanel"), exposure = item("webDisclosure"), send = item("send")
            for (const bottom of [false, true]) {
                chat.bottomDocked = bottom
                dock.heightRatio = 0.01
                waitForRendering(chat, 60)
                compare(item("webSummary").text, "Web: Choose")
                verify(exposure.visible && exposure.text.includes("Web is off until you choose Exa."))
                verify(exposure.contentWidth <= exposure.width + 1 && exposure.contentHeight <= exposure.height + 1)
                verify(exposure.mapToItem(dock, exposure.width, exposure.height).y < dock.height)
                verify(item("editorArea").mapToItem(send, 0, item("editorArea").height).y <= 1)
            }
            tap("sharingButton")
            compare(item("webButton").text, "Web: Choose")
            verify(item("webButton").detail.includes("Exa"))
            tap("sheetBack")
            // Both Send and Ctrl+Enter open the Exa choice sheet without
            // sending /health or /v1/chat, and keep drafts and attachments.
            tap("toolsButton")
            tap("attachView")
            verify(chat.attachView)
            for (const shortcut of [false, true]) {
                if (shortcut) keyClick(Qt.Key_Return, Qt.ControlModifier)
                else tap("send")
                verify(chat.web.editing && !chat.composing && !chat.preparing && !chat.calls.length)
                keyClick(Qt.Key_Return, Qt.ControlModifier)
                verify(chat.web.editing && !chat.calls.length)
                keyClick(Qt.Key_Escape)
                verify(!chat.web.editing && chat.composing && chat.web.needsChoice && !chat.web.allowed)
                verify(chat.attachView && chat.draft === "Question" && !chat.calls.length)
            }
        }
    }
}
