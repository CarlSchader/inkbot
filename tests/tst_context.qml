// TestContextPanel uses a throwaway bridge. Never open the panel before
// verifying its nonce, even if another app is using the normal local port.
import QtQuick 2.15
import QtTest 1.3
import "../ui"

Item {
    id: host
    width: 1404
    height: 1872
    readonly property bool rmAllowQtGrab: true
    readonly property var rmSceneView: paper
    Item {
        id: paper
        anchors.fill: parent
        property int page: 1
        property var document
        readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
        function viewToScene(p) { return Qt.point(p.x - width / 2, p.y) }
    }
    ChatOverlay { id: chat }
    TestCase {
        name: "ContextPanel"
        when: windowShown
        function fixture(path = "") {
            const x = new XMLHttpRequest()
            x.open("GET", "http://127.0.0.1:47831/fixture" + path)
            x.send()
            tryVerify(() => x.readyState === XMLHttpRequest.DONE, 5000)
            compare(x.status, path ? 204 : 200)
            return path ? null : JSON.parse(x.responseText)
        }
        function control(name) {
            let item
            tryVerify(() => {
                item = findChild(chat, name)
                return item && item.enabled && item.visible
            }, 5000, name)
            return item
        }
        function tap(name) {
            const item = control(name)
            waitForRendering(chat, 50)
            mouseClick(item)
        }
        function openReview() {
            tryVerify(() => chat.contextReady)
            tap("toolsButton")
            tap("contextReview")
            verify(control("contextSheet").active && !chat.sheet)
        }
        function waitForChat(count) {
            tryVerify(() => chat.messages.length === count && !chat.busy && !chat.checking, 6000)
            verify(!chat.history.error && !chat.errorText && !chat.reviewOnly)
        }
        function checkWeb(choice) {
            verify(chat.web.available && !chat.web.editing && !chat.web.pending)
            compare(chat.web.choiceState, choice)
            compare(chat.web.needsChoice, choice === "pending")
            compare(chat.web.allowed, choice === "on")
        }
        function test_context() {
            const nonce = Qt.application.arguments.find(a => /^context-[0-9a-f]{32}$/.test(a))
            if (!nonce) skip("Use the isolated TestContextPanel fixture")
            const spec = fixture()
            verify(spec.token === nonce)
            paper.document = {id: spec.id, visibleName: "PRIVATE TITLE", pageCount: 2, idForPage: i => spec.pages[i]}
            tap("chatTab")
            waitForChat(18)
            verify(chat.bottomDocked && chat.history.remember)
            const choice = spec.web === "legacy" ? "pending" : spec.web
            checkWeb(choice)
            chat.draft = "TEXT_Q"
            tap("inkMode")
            tap("fullInk")
            const pad = control("inkSurface")
            mouseDrag(pad, 100, 100, 100, 70)
            verify(pad.pointCount > 1 && !chat.contextReady)
            const ink = JSON.stringify(pad.snapshot())
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            tap("doneInk")
            compare(JSON.stringify(pad.snapshot()), ink)
            openReview()
            tap("contextPreview")
            const literal = control("contextText")
            compare(literal.textFormat, Text.PlainText)
            compare(literal.text, "Page 1\n**SAVED** <i>東京</i>\n\nPage 2\nother page")
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            tap("contextCancel")
            compare(chat.draft, "TEXT_Q")
            compare(JSON.stringify(pad.snapshot()), ink)
            compare(fixture().chats, 0)
            checkWeb(choice)
            tap("send") // reviewed draft: reopen, never prompt for Web or send with wider grants
            verify(!chat.web.editing && control("contextSheet").active)
            tap("contextPreview")
            tap("contextSendOnce")
            waitForChat(20)
            compare(JSON.stringify(chat.messages[18].ink), ink)
            compare(chat.messages[19].text, "TEXT_REPLY")
            checkWeb(choice)

            paper.page = 0
            chat.draft = "BOX_Q"
            openReview()
            tap("contextArea")
            tap("contextPreview")
            verify(control("contextIssue").text.includes("Crop image"))
            tap("contextCropImage")
            tap("contextPreview")
            tryCompare(control("contextImage"), "status", Image.Ready)
            tap("contextCancel")
            compare(fixture().chats, 1)
            tap("send")
            tap("contextBox")
            mouseDrag(control("selectionSurface"), 710, 30, 140, 80)
            compare(control("send").text, "Review")
            tap("send")
            verify(!control("contextCropImage").selected)
            tap("contextCropImage")
            tap("contextPreview")
            const image = control("contextImage")
            tryCompare(image, "status", Image.Ready)
            compare([image.sourceSize.width, image.sourceSize.height], [281, 161])
            tap("contextSendOnce")
            fixture("/started")
            paper.page = 1 // reply and history completion must still refer to page one
            fixture("/release")
            waitForChat(22)
            compare(chat.messages[21].text, "BOX_REPLY")
            verify(!chat.attachView && !chat.needsSelection)
            checkWeb(choice)
            tap("closeChat")
        }
    }
}
