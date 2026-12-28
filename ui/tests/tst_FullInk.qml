// Real input events against the overlay; no notebook, capture or bridge.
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
            property var stateOfPaper: ({pan: 0})
            property int contacts: 0
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function viewToScene(p) { return Qt.point(p.x, p.y + stateOfPaper.pan) }
            MouseArea {
                anchors.fill: parent
                onPressed: ++paper.contacts
                onWheel: ++paper.contacts
            }
            MultiPointTouchArea {
                anchors.fill: parent
                mouseEnabled: false
                onPressed: ++paper.contacts
            }
        }
    }
    // Request the whole frame whether QtTest crops in logical or physical pixels.
    Item {
        id: frame
        width: parent.width * Screen.devicePixelRatio
        height: parent.height * Screen.devicePixelRatio
    }
    Component {
        id: overlay
        ChatOverlay {
            id: panel
            property int sends: 0
            property var posted: null
            function checkHealth(opening = false) {
                if (!opening) ++sends
                finishHealth({ok: true, provider: "demo", demo: true, session: "a".repeat(32)})
            }
            function createRequest() {
                return {open: () => {}, setRequestHeader: () => {}, abort: () => {},
                        send: data => { panel.posted = JSON.parse(data) }}
            }
        }
    }
    TestCase {
        name: "FullInk"
        when: windowShown
        property var chat
        property var pad
        property var sheet

        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function tap(name) {
            const button = control(name)
            verify(button.visible && button.enabled, name)
            mouseClick(button)
        }
        function init() {
            host.width = 954
            host.height = 1696
            paper.contacts = 0
            paper.page = 0
            paper.stateOfPaper.pan = 0
            paper.document = {id: "11111111-1111-4111-8111-111111111111", visibleName: "Sketches", pageCount: 4}
            chat = createTemporaryObject(overlay, host)
            chat.opened = true
            chat.draft = "Compare these diagrams."
            chat.mode = "ink"
            pad = control("inkSurface")
            sheet = control("inkSheet")
        }
        function cleanup() {
            compare(paper.contacts, 0, "Contact reached the notebook")
            compare(chat.sends, 0, "An implicit Send was attempted")
            chat.opened = false
        }
        function test_roundTrip_data() {
            const rows = []
            for (const size of [[1404,1872], [1620,2160], [954,1696], [480,720]]) {
                for (const [w,h] of [size, [size[1],size[0]]]) {
                    for (const bottom of [false,true])
                        rows.push({tag: w + "x" + h + (bottom ? " Bottom" : " Side"), w, h, bottom})
                }
            }
            return rows
        }
        function test_roundTrip(row) {
            host.width = row.w
            host.height = row.h
            chat.bottomDocked = row.bottom
            chat.messages = [{role: "user", text: "Question"},
                             {role: "assistant", text: "Read here.\n".repeat(80)}]
            chat.otherDraft = {mode: "type", text: "parked"}
            chat.attachView = true
            const list = control("transcript")
            tryVerify(() => list.contentHeight > list.height * 2)
            waitForRendering(chat, 100)
            list.contentY = Math.floor(list.contentHeight / 3)
            const position = list.contentY, height = list.height, inlineWidth = pad.width
            const grants = JSON.stringify(chat.permissions())
            mouseClick(pad, pad.width / 4, pad.height / 4)
            const original = JSON.stringify(pad.saveDraft())
            tap("fullInk")
            verify(sheet.visible && pad.enabled && !control("chatPanel").enabled)
            verify(!chat.canSend && !control("send").enabled && !control("resizeHandle").enabled)
            compare(pad, control("inkSurface"))
            compare(pad.width, pad.height * 2)
            verify(pad.width >= 0.9 * Math.max(row.w, row.h) && pad.width > inlineWidth)
            for (const item of [pad, control("undoFullInk"), control("clearFullInk"), control("doneInk")]) {
                const r = item.mapToItem(host, 0, 0, item.width, item.height)
                verify(r.x >= -1 && r.y >= -1 && r.x + r.width <= row.w + 1 && r.y + r.height <= row.h + 1,
                       item.objectName + " off screen")
            }
            compare(JSON.stringify(pad.saveDraft()), original)
            compare(list.height, height)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            const w = pad.width, h = pad.height
            const finger = touchEvent(pad)
            finger.press(0, pad, w / 4, h / 2).commit()
            finger.move(0, pad, 3 * w / 4, h / 2).commit()
            verify(pad.writing && !control("doneInk").enabled)
            keyClick(Qt.Key_Escape)
            finger.release(0, pad, 3 * w / 4, h / 2).commit()
            verify(sheet.visible && !pad.writing)
            compare(pad.strokes.length, 2)
            const line = pad.strokes[1]
            verify(Math.abs(line[0][0] - 360) < 4 && Math.abs(line[line.length - 1][0] - 1080) < 4)
            verify(line.every(p => Math.abs(p[1] - 360) < 4))
            const edited = JSON.stringify(chat.saveDraft())
            tap("doneInk")
            waitForRendering(chat, 100)
            verify(chat.opened && chat.mode === "ink" && !sheet.visible && pad.enabled)
            compare(pad.width, inlineWidth)
            compare(JSON.stringify(chat.saveDraft()), edited)
            compare(chat.otherDraft.text, "parked")
            compare(JSON.stringify(chat.permissions()), grants)
            compare(list.contentY, position)
            tap("undoInk")
            compare(JSON.stringify(pad.saveDraft()), original)
        }
        function inkAtQuarterHeight() {
            const image = grabImage(frame)
            const loc = pad.mapToItem(host, pad.width / 2, pad.height / 4)
            const x = Math.round(loc.x * image.width / frame.parent.width)
            const y = Math.round(loc.y * image.height / frame.parent.height)
            for (let i = x - 2; i <= x + 2; ++i)
                for (let j = y - 2; j <= y + 2; ++j)
                    if (image.pixel(i, j).r < 0.55) return true
            return false
        }
        function test_heldTraceAndReturn() {
            tap("fullInk")
            mousePress(pad, pad.width / 4, pad.height / 4)
            try {
                mouseMove(pad, 3 * pad.width / 4, pad.height / 4)
                tryVerify(inkAtQuarterHeight, 1000, "Missing live trace on the turned pad")
            } finally { mouseRelease(pad, 3 * pad.width / 4, pad.height / 4) }
            tap("doneInk")
            tryVerify(inkAtQuarterHeight, 1000, "Missing trace after returning to chat")
            tap("fullInk")
            tryVerify(inkAtQuarterHeight, 1000, "Missing trace after reopening")
            tap("undoFullInk")
            tryVerify(() => !inkAtQuarterHeight())
        }
        function test_rotationDuringStroke() {
            chat.attachView = true
            tap("fullInk")
            mousePress(pad, 100, 100)
            mouseMove(pad, 300, 300)
            const accepted = JSON.stringify(pad.saveDraft())
            verify(pad.writing && pad.pointCount > 1)
            host.width = 1696
            host.height = 954
            mouseMove(pad, 600, 500)
            verify(pad.writing && !control("undoFullInk").enabled)
            mouseRelease(pad, 700, 500)
            compare(JSON.stringify(pad.saveDraft()), accepted)
            verify(sheet.visible && !chat.attachView)
            mouseClick(pad)
            compare(pad.strokes.length, 2)
            tap("undoFullInk")
            compare(JSON.stringify(pad.saveDraft()), accepted)
            tap("doneInk")
            verify(!chat.attachView)
        }
        function test_maskClearAndReturn() {
            tap("fullInk")
            mouseClick(host, 2, 2)
            mouseWheel(host, 2, 2, 0, -120)
            touchEvent(host).press(0, host, 2, 2).commit().release(0, host, 2, 2).commit()
            mouseClick(pad)
            const before = JSON.stringify(pad.saveDraft())
            tap("clearFullInk")
            verify(!pad.enabled)
            mouseClick(pad)
            compare(JSON.stringify(pad.saveDraft()), before)
            keyClick(Qt.Key_Escape)
            verify(sheet.visible && pad.enabled)
            tap("clearFullInk")
            tap("cancelClearInk")
            compare(JSON.stringify(pad.saveDraft()), before)
            tap("clearFullInk")
            tap("confirmClearInk")
            verify(sheet.visible && !chat.hasInk)
            compare(chat.draft, "Compare these diagrams.")
            keyClick(Qt.Key_Escape)
            verify(!sheet.visible && chat.opened)
        }
        function test_staleControlsAndGrant() {
            const expand = control("fullInk")
            mousePress(expand)
            ++paper.page
            mouseRelease(expand)
            verify(!sheet.visible)
            chat.attachView = true
            tap("fullInk")
            mouseClick(pad)
            tap("clearFullInk")
            const confirm = control("confirmClearInk")
            mousePress(confirm)
            ++paper.page
            mouseRelease(confirm)
            verify(chat.hasInk && sheet.visible)
            if (confirm.visible) mouseClick(confirm) // even a fresh press can't confirm the old draft
            verify(chat.hasInk)
            tap("doneInk")
            verify(!chat.attachView && chat.hasInk)
            chat.attachView = true
            tap("fullInk")
            paper.stateOfPaper.pan = 20 // no QML notification
            tap("doneInk")
            verify(!chat.attachView)
        }
        function test_selectionAndPermission() {
            const page = chat.children.find(item => item instanceof PageContext)
            const access = control("chatPanel").children.find(item => item instanceof DocumentAccess)
            chat.documentActions = true
            verify(page.startSelection())
            verify(!control("fullInk").enabled)
            const surface = control("selectionSurface")
            mousePress(surface, 30, 60)
            mouseMove(surface, 80, 120)
            mouseRelease(surface, 30, 60)
            verify(chat.needsSelection && page.hasSelection)
            access.selectionImages = true
            const grants = JSON.stringify(chat.permissions())
            tap("fullInk")
            mouseClick(pad)
            tap("doneInk")
            compare(JSON.stringify(chat.permissions()), grants)
            verify(page.hasSelection && access.selectionImages)
            tap("fullInk")
            paper.stateOfPaper.pan = 30
            tap("doneInk")
            verify(chat.hasInk && chat.needsSelection && !chat.canSend)
            verify(!page.hasSelection && !access.selectionImages)
        }
        function test_hideMidStrokeAndSilentDocumentChange() {
            tap("fullInk")
            mousePress(pad, 200, 300)
            mouseMove(pad, 450, 500)
            const before = JSON.stringify(pad.saveDraft())
            chat.opened = false
            chat.opened = true
            mouseRelease(pad, 100, 100)
            verify(!sheet.visible && !pad.writing)
            compare(JSON.stringify(pad.saveDraft()), before)
            tap("fullInk")
            paper.document.id = "22222222-2222-4222-8222-222222222222"
            tap("doneInk")
            verify(chat.staleDocument && !sheet.visible && !chat.hasInk && !chat.draft)
        }
        function test_onlyExplicitSendAfterDone() {
            tap("fullInk")
            mouseClick(pad)
            const snapshot = JSON.stringify(pad.snapshot())
            tap("doneInk")
            verify(!chat.posted && !chat.sends)
            tap("send")
            compare(chat.sends, 1)
            chat.sends = 0
            const user = chat.posted.messages[0]
            compare(user.ink.width, 1440)
            compare(user.ink.height, 720)
            compare(JSON.stringify(user.ink), snapshot)
            compare(user.text, "Compare these diagrams.")
            chat.stop()
            compare(JSON.stringify(pad.snapshot()), snapshot)
        }
    }
}
