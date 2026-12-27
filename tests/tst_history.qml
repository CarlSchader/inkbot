// Started by TestHistoryPanel only. Verify the private fixture before the
// overlay opens and can send anything to a bridge on the fixed app port.
import QtQuick 2.15
import QtTest 1.3
import "../ui"

Item {
    width: 1404
    height: 1872
    readonly property bool rmAllowQtGrab: true
    readonly property var rmSceneView: page

    Rectangle {
        id: page
        anchors.fill: parent
        color: "white"
        property int page: 0
        property bool beta: false
        property var document: ({
            id: beta ? "22222222-2222-4222-8222-222222222222" : "11111111-1111-4111-8111-111111111111",
            visibleName: "SAME_TITLE", pageCount: 4,
            idForPage: () => "33333333-3333-4333-8333-333333333333"
        })
        function viewToScene(p) { return p }
        Rectangle { x: 30; y: 40; width: 70; height: 60; color: "black" }
    }

    ChatOverlay { id: chat }

    TestCase {
        name: "HistoryPanel"
        when: windowShown
        property var history

        function fixture(path = "") {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", "http://127.0.0.1:47831/fixture" + path)
            xhr.send()
            tryVerify(() => xhr.readyState === XMLHttpRequest.DONE, 5000, "Fixture not ready")
            compare(xhr.status, path ? 204 : 200)
            return path ? null : JSON.parse(xhr.responseText)
        }

        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, "Missing " + name)
            tryVerify(() => item.visible && item.enabled, 2000, "Inactive " + name)
            return item
        }

        function tap(name) {
            waitForRendering(chat, 80)
            mouseClick(control(name))
        }

        function loaded(count, remember = true) {
            tryVerify(() => !chat.busy && !chat.checking && history.available && !!history.revision
                      && history.document === page.document.id && !history.pending
                      && history.remember === remember && chat.messages.length === count,
                      6000, "Expected a loaded document and its own saving preference")
            verify(!history.error && !chat.changed)
            control("historyButton")
        }

        function send(text) {
            const revision = history.revision
            chat.draft = text
            tryCompare(chat, "canSend", true)
            tap("send")
            tryVerify(() => !chat.busy && !history.pending && chat.messages.length >= 2
                      && chat.messages[chat.messages.length - 2].text === text
                      && (!history.remember || history.revision !== revision), 12000,
                      "Expected the completed pair and its local acknowledgement")
            verify(!chat.errorText && !history.error)
        }

        function seed() {
            loaded(0)
            tap("inkMode")
            const pad = control("inkSurface")
            pad.addPoint(Qt.point(pad.width / 4, pad.height / 4), true)
            pad.addPoint(Qt.point(pad.width / 2, pad.height / 2), false)
            compare(pad.pointCount, 2)
            tap("attachView") // real offscreen image of the synthetic rectangle
            verify(chat.attachView)
            send("FIRST_ALPHA")
            loaded(2)
            verify(!chat.attachView)
            chat.draft = "UNSENT_DRAFT"
            page.page++
            tryVerify(() => control("contextIndicator").text.includes("p. 2"))
            compare(chat.draft, "UNSENT_DRAFT")
            compare(chat.messages.length, 2)

            // Switch while a real request is in flight. The mock completion is
            // released only once the document ID changes, or canceled first.
            chat.draft = "HOLD_ALPHA"
            tryCompare(chat, "canSend", true)
            tap("send")
            fixture("/started")
            verify(chat.busy)
            chat.draft = "UNSENT_DRAFT"
            page.beta = true
            fixture("/release")
            loaded(0)
            verify(!chat.draft && !chat.hasInk && !chat.partial && !chat.otherDraft)
            send("FIRST_BETA")
            loaded(2)
        }

        function restore() {
            loaded(2)
            const first = chat.messages[0]
            compare(first.text, "FIRST_ALPHA")
            compare(JSON.stringify(first.ink.strokes), "[[[360,180],[720,360]]]")
            verify(chat.messages[1].text === "## Alpha\n\n**Stored** \\(x^2\\)", "The raw reply changed")
            verify(!chat.draft && !chat.hasInk && !chat.attachView && !first.includedView)
            send("FOLLOW_ALPHA")
            tap("newChat")
            compare(chat.messages.length, 4, "First tap must not delete")
            tap("historyConfirm")
            loaded(0)
            page.beta = true
            loaded(2)
            compare(chat.messages[0].text, "FIRST_BETA")
            tap("historyButton")
            tap("historyToggle")
            verify(history.remember && chat.messages.length === 2)
            tap("historyConfirm")
            tryVerify(() => !history.pending && !history.remember)
            if (history.editing)
                tap("historyBack")
            loaded(0, false)
        }

        function test_history() {
            const token = Qt.application.arguments.find(arg => /^thread-[0-9a-f]{32}$/.test(arg))
            if (!token)
                skip("Run via the isolated TestHistoryPanel fixture")
            const setup = fixture()
            verify(setup.token === token, "Not the expected test bridge")
            const phase = setup.phase
            page.beta = phase === "optout" || phase === "verify"
            history = findChild(chat, "historyPanel")
            chat.opened = true
            if (phase === "seed") {
                seed()
            } else if (phase === "other" || phase === "rekey") {
                loaded(0)
                compare(chat.provider, phase === "other" ? "demo" : "custom")
                page.beta = true
                loaded(0)
            } else if (phase === "restore") {
                restore()
            } else if (phase === "optout") {
                loaded(0, false)
                send("OFF_BETA")
                tap("historyButton")
                tap("historyToggle")
                tryVerify(() => !history.pending && history.remember)
                if (history.editing)
                    tap("historyBack")
                send("FUTURE_BETA")
            } else if (phase === "verify") {
                loaded(2)
                compare(chat.messages[0].text, "FUTURE_BETA")
                page.beta = false
                loaded(0) // Alpha was cleared, not disabled
            } else if (phase === "fill") {
                loaded(0)
                for (let i = 100; i < 120; i++)
                    send("ROW_" + i)
                loaded(40)
            } else {
                compare(phase, "window")
                loaded(40)
                const grip = control("resizeHandle"), panel = control("chatPanel")
                const width = panel.width
                mouseDrag(grip, grip.width / 2, grip.height / 2, -60, 0)
                tryVerify(() => panel.width > width)
                compare(chat.messages[0].text, "ROW_100")
                send("ROW_120")
                send("ROW_121")
                loaded(40)
                compare(chat.messages[0].text, "ROW_102")
            }
        }
    }
}
