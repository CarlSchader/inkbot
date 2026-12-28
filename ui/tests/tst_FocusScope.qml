// A finger can still be on a panel control when another pointer focuses the
// exposed notebook. No bridge, capture or provider is involved here.
import QtQuick 2.15
import QtQuick.Window 2.15
import QtTest 1.3
import ".."

Item {
    id: host
    width: 1404
    height: 1872
    readonly property var rmSceneView: paper
    Item {
        id: paper
        anchors.fill: parent
        readonly property var document: ({id: "11111111-1111-4111-8111-111111111111", visibleName: "Notes", pageCount: 2})
        readonly property int page: 0
        readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
        function viewToScene(p) { return p }
        TextInput { id: first; x: 20; y: 100; width: 360; height: 80; text: "First line" }
        TextInput { id: second; x: 20; y: 300; width: 360; height: 80; text: "Second line" }
    }
    Item { id: carrier; width: host.width; height: host.height }
    Window { id: peer; transientParent: null; visible: false; width: 120; height: 100 }
    Component {
        id: overlay
        ChatOverlay {
            id: panel
            readonly property var info: ({ok: true, session: "a".repeat(32), provider: "custom", demo: false,
                                          documents: true, documentAccess: {text: true, library: true, images: true}})
            property int checks: 0
            property var posted: null
            function checkHealth(opening = false) {
                if (opening) finishHealth(info)
                else ++checks // Hold the submit check until the test supplies a reply.
            }
            function createRequest() {
                return {open: () => {}, setRequestHeader: () => {}, abort: () => {},
                        send: body => { panel.posted = JSON.parse(body) }}
            }
        }
    }
    TestCase {
        name: "FocusScope"
        when: windowShown
        property var chat

        function item(name) {
            const target = findChild(chat, name)
            verify(target && target.visible && target.enabled, name)
            return target
        }
        function init() {
            chat = createTemporaryObject(overlay, host)
            chat.opened = true
            chat.draft = "Original draft"
            verify(chat.activeFocus && chat.canSend && chat.permissions().images)
        }
        function cleanup() {
            if (chat.request) chat.stop()
            chat.opened = false
        }
        function test_held_data() {
            const rows = []
            for (const name of ["send", "confirmView", "clearInk"]) {
                for (const change of ["paper", "return", "second"])
                    rows.push({tag: name + "-" + change, name, change})
            }
            rows.push({tag: "expanded-confirm", name: "confirmClearInk", change: "return"})
            return rows
        }
        function test_held(row) {
            const expanded = row.name === "confirmClearInk"
            if (row.name === "confirmView") {
                // Exercise the real Send once button, counting activation before
                // broker validation. Never request a screenshot in this test.
                chat.attachView = true
                chat.preparing = true
                const page = chat.children.find(child => child instanceof PageContext)
                page.viewPreview = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
                tryCompare(item("viewPreview"), "status", Image.Ready)
            } else if (row.name === "clearInk" || expanded) {
                chat.mode = "ink"
                mouseClick(item("inkSurface"))
                if (expanded) {
                    mouseClick(item("fullInk"))
                    mouseClick(item("clearFullInk"))
                }
            }
            if (row.change === "second") {
                mouseClick(first)
                verify(first.activeFocus)
            }
            const target = item(row.name), held = touchEvent(target)
            const draft = JSON.stringify(chat.saveDraft()), grants = JSON.stringify(chat.permissions())
            let clicks = 0
            target.clicked.connect(() => ++clicks)
            held.press(0).commit()
            verify(target.pressed)
            const next = row.change === "second" ? second : first
            if (expanded) next.forceActiveFocus() // Full ink shields the notebook from actual clicks.
            else mouseClick(next)
            verify(next.activeFocus && !chat.activeFocus)
            if (row.change === "return") {
                if (row.name === "send") mouseClick(item("typeMode"))
                else chat.forceActiveFocus()
                verify(chat.activeFocus)
            }
            held.release(0).commit()
            compare(clicks, 0, "The earlier contact cannot authorize a new action")
            compare(chat.checks, 0)
            compare(JSON.stringify(chat.saveDraft()), draft)
            compare(JSON.stringify(chat.permissions()), grants)
            // No refocus tap should be necessary. A pending Clear confirmation
            // still refers to this same draft, not to the stale contact.
            touchEvent(target).press(0).commit().release(0).commit()
            compare(clicks, 1)
            if (row.name === "send") compare(chat.checks, 1)
            if (row.name === "clearInk" || expanded) verify(!chat.hasInk)
        }
        function test_window_data() { return [{tag: "hide"}, {tag: "replace"}] }
        function test_window(row) {
            const win = host.Window.window
            const replace = row.tag === "replace"
            if (replace) {
                // No changing page identity or viewport to invalidate this
                // press for us. Focus stays on the original notebook field.
                chat.parent = carrier
                chat.draft = "Draft without page context"
                peer.show()
                peer.requestActivate()
                tryVerify(() => peer.active && !win.active)
                win.requestActivate()
                tryVerify(() => win.active && !peer.active)
                mouseClick(first)
                verify(first.activeFocus)
            }
            const send = item("send"), held = touchEvent(send)
            const before = chat.draft
            held.press(0).commit()
            try {
                verify(send.pressed)
                if (replace) {
                    carrier.parent = peer.contentItem
                    compare(chat.Window.window, peer)
                } else {
                    win.hide() // Some backends do not change active focus here.
                    verify(!win.visible)
                }
            } finally {
                carrier.parent = host
                peer.hide()
                win.show()
                win.requestActivate()
                held.release(0).commit()
            }
            compare(chat.checks, 0)
            compare(chat.draft, before)
            tryVerify(() => win.active)
            mouseClick(item("send"))
            compare(chat.checks, 1)
        }
        function test_deliberateSend() {
            mouseClick(first, 5, 8)
            verify(first.activeFocus)
            const send = item("send"), held = touchEvent(send)
            held.press(0).commit()
            mouseClick(first, 65, 8) // A caret move in the same owner is not a focus change.
            verify(first.activeFocus && send.pressed)
            held.release(0).commit()
            compare(chat.checks, 1)
            verify(chat.preparing && !chat.posted)
            mouseClick(second)
            verify(second.activeFocus)
            chat.finishHealth(chat.info)
            const request = chat.request
            verify(request && chat.posted)
            compare(chat.posted.messages[0].text, "Original draft")
            mouseClick(first)
            verify(first.activeFocus && chat.request === request)
            compare(chat.checks, 1)
        }
    }
}
