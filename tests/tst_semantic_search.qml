// Run via TestSemanticSearchPanel. Verifies opt-in local semantic search
// configuration (Custom server only), explicit Save / Build / Clear index,
// hybrid search finding semantic matches, graceful offline keyword fallback
// when the local embedding server is unreachable, explicit Insert excerpt into
// draft (never auto-sends), and zero LLM chat calls throughout.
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
        name: "SemanticSearchPanel"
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

        function test_semanticConfigureBuildHybridFallbackAndClear() {
            const nonce = Qt.application.arguments.find(a => /^semantic-[0-9a-f]{32}$/.test(a))
            if (!nonce) skip("Run via TestSemanticSearchPanel")
            const spec = fixture()
            verify(spec && spec.token === nonce && !!spec.id, "Not the expected semantic search fixture")
            paper.document = {id: spec.id, visibleName: "Thermodynamics", pageCount: 2}

            chat.opened = true
            tryVerify(() => chat.librarySearchSupported && chat.semanticSupported
                && !chat.checking && chat.bridgeState === "ready", 5000)
            verify(!chat.semanticEnabled && chat.semanticIndexedDocs === 0, "Semantic search must default OFF")
            compare(fixture().chats, 0)
            compare(fixture().embedCalls, 0)

            // Open Tools -> Search library; before enabling semantic, "plant sugar" has 0 keyword hits.
            tap("toolsButton")
            tap("librarySearchTool")
            const panel = findChild(chat, "librarySearchPanel")
            tryVerify(() => panel && panel.visible, 3000)
            compare(findChild(chat, "librarySemanticButton").text, "Semantic: Off")
            tryVerify(() => !!findChild(chat, "librarySearchKeyboard").item, 3000)

            typeText("plant sugar")
            tap("librarySearchGo")
            const list = findChild(chat, "librarySearchList")
            tryVerify(() => panel.searched && !panel.pending && findChild(chat, "librarySearchEmpty").visible, 5000)
            compare(list.count, 0)
            compare(findChild(chat, "librarySearchModeBadge").text, "Keyword · offline")
            compare(fixture().embedCalls, 0)
            compare(fixture().chats, 0)

            // Open inline Semantic Settings -> verify privacy disclosure -> pick saved Custom profile.
            tap("librarySemanticButton")
            tryVerify(() => findChild(chat, "semanticSettingsView").visible && panel.semanticLoaded && !panel.pending, 5000)
            const disclosure = findChild(chat, "semanticPrivacyDisclosure").text
            verify(disclosure.includes("Local server only") && disclosure.includes("chosen custom server"), disclosure)
            verify(panel.semanticCustomProfiles.length >= 1, "Expected saved custom profile")
            const profileIdx = panel.semanticCustomProfiles.findIndex(p => p.slug === spec.customSlug)
            verify(profileIdx >= 0, "Missing expected custom profile " + spec.customSlug)
            tap("semanticProfile_" + profileIdx)

            // Toggle Semantic search On and enter embedding model via keyboard editor.
            tap("semanticToggle")
            compare(findChild(chat, "semanticToggle").text, "Semantic search: On")
            tap("semanticModelField")
            tryVerify(() => findChild(chat, "semanticModelEditorView").visible
                && !!findChild(chat, "semanticModelKeyboard").item, 3000)
            if (panel.draftSemanticModel)
                tap("semanticModelClear")
            typeText(spec.embedModel)
            tap("semanticModelDone")
            tryVerify(() => findChild(chat, "semanticSettingsView").visible, 3000)

            // Explicit Save settings (must NOT auto-index!).
            tap("semanticSave")
            tryVerify(() => !panel.pending && panel.semanticEnabled && !panel.semanticDraftDirty, 5000)
            compare(fixture().embedCalls, 0, "Save settings must not auto-index")
            compare(fixture().chats, 0)

            // Explicit Build index -> indexes both notebooks against local mock embedder.
            tap("semanticBuild")
            tryVerify(() => !panel.pending && panel.semanticIndexedDocs >= 2 && panel.semanticIndexedChunks >= 2, 10000)
            verify(fixture().embedCalls > 0, "Build index should call custom embeddings endpoint")
            verify(findChild(chat, "semanticIndexStatus").text.includes("2 docs"))
            compare(chat.semanticEnabled, true)
            compare(chat.semanticIndexedDocs, 2)
            compare(fixture().chats, 0)

            // Return to Search library -> quiet header shows doc count -> re-run "plant sugar" in Hybrid mode!
            tap("librarySearchBack")
            tryVerify(() => !panel.semanticView && findChild(chat, "librarySemanticButton").visible, 3000)
            compare(findChild(chat, "librarySemanticButton").text, "Semantic: On · 2 docs")
            tap("librarySearchAgain")
            tryVerify(() => !panel.pending && list.visible && list.count >= 1
                && findChild(chat, "librarySearchModeBadge").text === "Hybrid · local server", 5000)
            verify(findChild(chat, "libraryResultTitle_0").text.includes("Photosynthesis"))
            compare(findChild(chat, "libraryResultPage_0").text, "p. 1")
            verify(!findChild(chat, "librarySearchFallbackNotice").visible)
            compare(fixture().chats, 0)

            // Inspect result and Insert excerpt into draft — NEVER auto-sends!
            tap("libraryResult_0")
            tryVerify(() => findChild(chat, "librarySearchDetail").visible, 3000)
            verify(findChild(chat, "libraryDetailTitle").text.includes("Photosynthesis"))
            tap("libraryInsertExcerpt")
            tryVerify(() => !panel.visible && chat.composing, 3000)
            verify(chat.draft.includes("Photosynthesis"), chat.draft)
            verify(chat.reviewDraft && chat.canSend)
            wait(250)
            compare(chat.messages.length, 0, "Insert excerpt must NEVER auto-send")
            compare(fixture().chats, 0, "Insert excerpt must NEVER contact the LLM")

            // Take local embedding server offline -> graceful Keyword fallback with clear notice!
            const down = fixture("/embed-down")
            verify(down.embedDown === true)
            tap("toolsButton")
            tap("librarySearchTool")
            tryVerify(() => panel.visible, 3000)
            tap("librarySearchToggleKeys")
            tap("librarySearchClear")
            typeText("Carnot")
            tap("librarySearchGo")
            tryVerify(() => !panel.pending && list.visible && list.count >= 1, 5000)
            compare(findChild(chat, "librarySearchModeBadge").text, "Keyword · offline")
            verify(findChild(chat, "librarySearchFallbackNotice").visible)
            verify(findChild(chat, "librarySearchFallbackNotice").text.toLowerCase().includes("keyword"))
            verify(findChild(chat, "libraryResultTitle_0").text.includes("Thermodynamics"))
            compare(findChild(chat, "libraryResultPage_0").text, "p. 2")
            compare(fixture().chats, 0)

            // Bring embedder back up, open Semantic settings, and Clear index cleanly (preserving settings).
            const up = fixture("/embed-up")
            verify(up.embedDown === false)
            tap("librarySemanticButton")
            tryVerify(() => findChild(chat, "semanticSettingsView").visible && panel.semanticLoaded && !panel.pending, 5000)
            tap("semanticClear")
            tryVerify(() => !panel.pending && panel.semanticIndexedDocs === 0 && panel.semanticIndexedChunks === 0, 5000)
            verify(panel.semanticEnabled && chat.semanticEnabled && chat.semanticIndexedDocs === 0)
            tap("librarySearchBack")
            tryVerify(() => !panel.semanticView && findChild(chat, "librarySemanticButton").text === "Semantic: On · 0 docs", 3000)
            tap("librarySearchBack")
            tryVerify(() => !panel.visible && chat.composing, 3000)
            compare(fixture().chats, 0)
            chat.opened = false
        }
    }
}
