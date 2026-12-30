// Run via TestLibrarySearchPanel. Verifies 100% local offline BM25 / phrase
// library search (zero LLM calls even with AI Search library off) and explicit
// Insert excerpt into draft (never auto-sends).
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
        name: "LibrarySearchPanel"
        when: windowShown

        function fixture(path = "") {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", "http://127.0.0.1:47831/fixture" + path)
            xhr.send()
            tryVerify(() => xhr.readyState === XMLHttpRequest.DONE, 5000)
            compare(xhr.status, 200)
            return JSON.parse(xhr.responseText)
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

        function typeText(text) {
            for (let i = 0; i < text.length; ++i)
                keyClick(text.charAt(i))
        }

        function test_localSearchAndExplicitDraftInsert() {
            const nonce = Qt.application.arguments.find(a => /^libsearch-[0-9a-f]{32}$/.test(a))
            if (!nonce) skip("Run via TestLibrarySearchPanel")
            const spec = fixture()
            verify(spec && spec.token === nonce && !!spec.id, "Not the expected library search fixture")
            paper.document = {id: spec.id, visibleName: "Thermodynamics", pageCount: 2}

            chat.opened = true
            tryVerify(() => chat.librarySearchSupported && !chat.checking && chat.bridgeState === "ready", 5000)
            compare(fixture().chats, 0)

            // Open Tools -> Search library (works locally even when AI Search library is off).
            tap("toolsButton")
            tap("librarySearchTool")
            const panel = findChild(chat, "librarySearchPanel")
            tryVerify(() => panel && panel.visible, 3000)
            verify(findChild(chat, "librarySearchDisclosure").text.includes("Local search — nothing sent to AI"))
            tryVerify(() => !!findChild(chat, "librarySearchKeyboard").item, 3000)

            // Exact quoted phrase search -> Physics/Thermodynamics p. 2, zero LLM calls.
            typeText("\"absolute temperature\"")
            tap("librarySearchGo")
            const list = findChild(chat, "librarySearchList")
            tryVerify(() => list && list.visible && list.count >= 1, 5000)
            verify(findChild(chat, "libraryResultTitle_0").text.includes("Thermodynamics"))
            compare(findChild(chat, "libraryResultPage_0").text, "p. 2")
            verify(findChild(chat, "libraryResultSnippet_0").text.toLowerCase().includes("absolute temperature"))
            compare(fixture().chats, 0, "Local search must NEVER contact the LLM")

            // Refine query to Quantum Notes -> inspect result -> Insert excerpt into draft.
            tap("librarySearchToggleKeys")
            tap("librarySearchClear")
            typeText("quantum entanglement")
            tap("librarySearchGo")
            tryVerify(() => list.count >= 1 && findChild(chat, "libraryResultTitle_0").text.includes("Quantum Notes"), 5000)
            compare(findChild(chat, "libraryResultPage_0").text, "p. 1")
            compare(fixture().chats, 0)

            tap("libraryResult_0")
            tryVerify(() => findChild(chat, "librarySearchDetail").visible, 3000)
            verify(findChild(chat, "libraryDetailTitle").text.includes("Quantum Notes"))
            verify(findChild(chat, "libraryDetailExcerpt").text.toLowerCase().includes("entanglement"))
            compare(fixture().chats, 0)

            // Insert excerpt into draft — NEVER auto-sends!
            tap("libraryInsertExcerpt")
            tryVerify(() => !panel.visible && chat.composing, 3000)
            verify(chat.draft.includes("Quantum Notes"), chat.draft)
            verify(chat.draft.toLowerCase().includes("entanglement"), chat.draft)
            verify(chat.reviewDraft && chat.canSend)
            wait(250)
            compare(chat.messages.length, 0, "Inserting excerpt must NEVER auto-send")
            compare(fixture().chats, 0, "Inserting excerpt must NEVER contact the LLM")

            // Multi-doc BM25 + title-boost ranking for "Carnot efficiency" (still 0 LLM calls).
            tap("toolsButton")
            tap("librarySearchTool")
            tap("librarySearchToggleKeys")
            tap("librarySearchClear")
            typeText("Carnot efficiency")
            tap("librarySearchGo")
            tryVerify(() => list.visible && list.count >= 2, 5000)
            compare(fixture().chats, 0, "Ranked local search must NEVER contact the LLM")
            tap("librarySearchBack")
            tryVerify(() => !panel.visible && chat.composing, 3000)
            chat.opened = false
        }
    }
}
