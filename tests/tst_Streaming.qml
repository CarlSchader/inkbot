// Only run by tests/streaming_test.go against its disposable custom model.
// Unlike a fake request object, this exercises Qt's cumulative responseText.
import QtQuick 2.15
import QtTest 1.3
import "../ui"

Item {
    width: 1404
    height: 1872
    readonly property bool rmAllowQtGrab: true
    readonly property var rmSceneView: scene
    Item {
        id: scene
        anchors.fill: parent
        readonly property int page: 0
        readonly property var document: ({
            id: "22222222-2222-4222-8222-222222222222", visibleName: "Atlas", pageCount: 1,
            idForPage: () => "55555555-5555-4555-8555-555555555555"
        })
        function viewToScene(p) { return p }
        MouseArea {
            anchors.fill: parent
            onPressed: test.pagePresses++
        }
    }
    ChatOverlay { id: chat }

    TestCase {
        id: test
        name: "Streaming"
        when: windowShown
        property int pagePresses: 0

        function control(name) {
            const item = findChild(chat, name)
            verify(item && item.visible, name + " not visible")
            return item
        }

        function submit() {
            verify(chat.canSend)
            const question = chat.draft
            mouseClick(control("send"))
            tryVerify(() => !!chat.request || !chat.busy, 1500, question + " was not posted")
            verify(!!chat.request && chat.mode === "read", question + ": " + chat.errorText)
            verify(control("stop").enabled && !!chat.turn.cancel, "Expected cancelable question")
            return control("liveReply")
        }

        function test_live() {
            // Fail closed if launched on its own, or with a different bridge.
            const fixture = Qt.application.arguments.find(arg => /^inkbot-[0-9a-f]{32}$/.test(arg))
            if (!fixture)
                skip("Run via the isolated Go integration fixture")
            chat.opened = true
            tryCompare(chat, "checking", false)
            verify(chat.provider === "custom" && chat.streamingAvailable && chat.documentsAvailable
                   && chat.web.available && chat.web.needsChoice && !chat.web.allowed
                   && chat.web.choiceState === "pending"
                   && "inkbot-" + chat.session === fixture, "Not the expected test bridge")

            // Fresh tool-capable profiles require an explicit first Web choice
            // before sending. Confirming Exa returns to the draft without sending.
            chat.draft = "go"
            mouseClick(control("send"))
            tryVerify(() => chat.web.editing, 1500, "Pending Web choice did not open before first Send")
            verify(!chat.request && !chat.busy && chat.draft === "go" && chat.messages.length === 0)
            waitForRendering(chat, 50)
            const enable = control("webToggle")
            tryVerify(() => enable.enabled, 1500)
            compare(enable.text, "Use Exa")
            mouseClick(enable)
            tryVerify(() => !chat.web.editing && !chat.web.pending && chat.web.allowed, 3000, "Use Exa did not save")
            verify(!chat.web.needsChoice && chat.web.choiceState === "on")
            verify(!chat.request && !chat.busy && chat.draft === "go" && chat.messages.length === 0)

            const start = Date.now()
            const reply = submit()
            compare(control("userMessage").text, "go")
            // The model withholds the rest for two seconds. Measure first
            // visible text, not just receipt of a header or first byte.
            tryCompare(reply, "text", "First fragment", 1500)
            verify(Date.now() - start < 1800 && reply.paintedHeight > 0)
            compare(chat.request.readyState, XMLHttpRequest.LOADING)
            compare(chat.messages.length, 0)
            mouseClick(scene, 15, 15)
            compare(pagePresses, 1)
            mouseClick(control("typeMode"))
            for (const key of [Qt.Key_S, Qt.Key_T, Qt.Key_O, Qt.Key_P])
                keyClick(key)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(chat.draft, "stop")
            tryCompare(chat, "busy", false, 5000)
            compare(chat.draft, "stop", "Finishing the answer erased the next draft")
            compare(control("assistantMessage").text, "First fragment · finished")
            compare(chat.messages.length, 2)

            const pending = submit()
            tryCompare(pending, "text", "Partial only", 1500)
            mouseClick(control("stop"))
            verify(!chat.partial && !chat.turn)
            tryCompare(chat, "busy", false, 2000, "Stop must reach the bridge")
            compare(chat.errorText, "Reply stopped.")
            compare(chat.draft, "stop")
            compare(chat.messages.length, 2)

            chat.draft = "tool"
            const tool = submit()
            tryCompare(tool, "text", "Checking", 1500)
            // Exa was explicitly enabled above. The fake provider requests
            // only a document, so no external lookup happens, and reset is generic.
            verify(chat.turn.webSearch)
            tryCompare(control("chatError"), "text", "Checking sources…", 1500)
            verify(chat.busy && !chat.partial && !tool.text.includes("Checking"))
            tryCompare(chat, "busy", false, 5000)
            compare(chat.messages.length, 4)
            compare(chat.messages[3].text, "Read complete")
            verify(control("sourceLabels").text.includes("Atlas"))
            verify(!JSON.stringify(chat.messages).includes("Checking"))

            mouseClick(control("typeMode"))
            chat.draft = "truncated"
            mouseClick(control("send"))
            tryVerify(() => !chat.busy && !!chat.errorText)
            verify(!chat.partial && !chat.turn)
            compare(chat.draft, "truncated")
            compare(chat.messages.length, 4, "A truncated model stream is not history")
        }
    }
}
