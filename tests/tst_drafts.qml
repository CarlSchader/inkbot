// Run via TestDraftsPanel. Verifies offline draft queue save, persistence,
// explicit-Send load (never auto-send), and delete against a real Go bridge.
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
        property int page: 0
        property var document
        readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
        function viewToScene(p) { return Qt.point(p.x - width / 2, p.y) }
    }
    ChatOverlay { id: chat }
    TestCase {
        name: "DraftsPanel"
        when: windowShown

        function fixture(path = "") {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", "http://127.0.0.1:47831/fixture" + path)
            xhr.send()
            tryVerify(() => xhr.readyState === XMLHttpRequest.DONE, 5000)
            verify(xhr.status === 200 || xhr.status === 204, "Fixture " + path + " status " + xhr.status)
            return xhr.status === 200 && xhr.responseText ? JSON.parse(xhr.responseText) : null
        }

        function control(name) {
            let item
            tryVerify(() => {
                item = findChild(chat, name)
                return item && item.visible && item.enabled
            }, 5000, name)
            return item
        }

        function tap(name) {
            const item = control(name)
            waitForRendering(chat, 50)
            mouseClick(item)
        }

        function test_offlineQueueAndExplicitSend() {
            const nonce = Qt.application.arguments.find(a => /^drafts-[0-9a-f]{32}$/.test(a))
            if (!nonce) skip("Run via TestDraftsPanel")
            const spec = fixture()
            verify(spec && spec.token === nonce && !!spec.id, "Not the expected drafts fixture")
            paper.document = {id: spec.id, visibleName: "Field notes", pageCount: 3}

            chat.opened = true
            tryVerify(() => chat.draftsSupported && !chat.checking && chat.bridgeState === "ready", 5000)

            // Compose text + ink draft and trigger offline send failure.
            chat.draft = "Offline question about page 1"
            tap("inkMode")
            const pad = control("inkSurface")
            mouseDrag(pad, 25, 25, 110, 65)
            verify(chat.hasText && chat.hasInk)

            tap("send")
            tryVerify(() => !chat.busy && !!chat.errorText, 6000)
            compare(chat.messages.length, 0)

            // Save failed draft locally via inline Save draft button.
            tap("saveDraftLater")
            tryVerify(() => !chat.draft && !chat.hasInk && chat.actionNote.includes("Draft saved locally"), 5000)
            compare(chat.messages.length, 0)

            // Close and reopen InkBot to confirm local persistence.
            chat.opened = false
            chat.opened = true
            tryVerify(() => chat.draftsSupported && !chat.checking && chat.bridgeState === "ready", 5000)

            tap("toolsButton")
            tryVerify(() => findChild(chat, "savedDrafts").text === "Saved drafts (1)", 5000)
            tap("savedDrafts")
            tap("draftLoad_0")

            // Loading restores text + ink and NEVER auto-sends!
            tryVerify(() => chat.composing && chat.draft === "Offline question about page 1" && chat.hasInk, 5000)
            verify(chat.reviewDraft && chat.actionNote.includes("Review Sharing"))
            wait(250)
            compare(chat.messages.length, 0, "Queued draft must NEVER auto-send")

            // Go online and explicitly tap Send.
            fixture("/online")
            tap("send")
            tryVerify(() => !chat.busy && chat.messages.length === 2, 6000)
            verify(chat.messages[1].text.length > 0 && !chat.errorText)

            // Delete the queued draft explicitly.
            tap("toolsButton")
            tap("savedDrafts")
            tap("draftDelete_0")
            tryVerify(() => findChild(chat, "draftsEmpty").visible, 5000)
            tap("draftsBack")
            chat.opened = false
        }
    }
}
