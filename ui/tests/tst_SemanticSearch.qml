// Synthetic opt-in local semantic search UI checks. Verifies strict opt-in default,
// privacy disclosure, custom-profile-only picker, keyboard model editor, explicit
// Save / Build / Clear index actions, hybrid vs offline keyword fallback badges,
// explicit Insert excerpt into draft (never auto-sends), errors, 409, doc switch,
// and bounds across all five device layout sizes.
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
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function viewToScene(p) { return Qt.point(p.x - width / 2, p.y) }
        }
    }
    Component {
        id: overlay
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const r = {
                    open: (method, path) => { r.path = path; r.method = method },
                    setRequestHeader: (k, v) => { r[k] = v },
                    send: data => { r.data = data ? JSON.parse(data) : null; sent.push(r) },
                    abort: () => { r.aborted = true },
                    reply: function(result, status = 200) {
                        r.status = status
                        r.responseText = JSON.stringify(result)
                        r.readyState = XMLHttpRequest.DONE
                        if (r.onreadystatechange) r.onreadystatechange()
                    }
                }
                return r
            }
        }
    }
    TestCase {
        name: "SemanticSearch"
        when: windowShown
        property var chat
        property var panel
        readonly property string docA: "11111111-1111-4111-8111-111111111111"
        readonly property string docB: "22222222-2222-4222-8222-222222222222"
        readonly property string sess: "a".repeat(32)

        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function inside(name) {
            const item = control(name)
            const container = control("chatPanel")
            const pt = item.mapToItem(container, 0, 0)
            verify(item.visible && item.width > 0 && item.height > 0 && pt.x >= -1 && pt.y >= -1
                   && pt.x + item.width <= container.width + 1 && pt.y + item.height <= container.height + 1,
                   name + " outside panel " + pt + " " + item.width + "x" + item.height)
            return item
        }
        function tap(name) {
            waitForRendering(chat, 45)
            const item = inside(name)
            verify(item.enabled, name + " disabled")
            mouseClick(item)
        }
        function takeHealth(extra = {}) {
            const r = chat.sent.shift()
            verify(!!r && r.path === "http://127.0.0.1:47831/health")
            compare(r["X-InkBot-LibrarySearch"], "1")
            compare(r["X-InkBot-Semantic"], "1")
            r.reply(Object.assign({
                ok: true, provider: "custom", demo: false, session: sess,
                version: "0.19.0", updates: false, documents: true,
                documentAccess: {text: true, library: false, images: false},
                librarySearch: true, semantic: true,
                semanticEnabled: false, semanticIndexedDocs: 0
            }, extra))
        }
        function takeSemantic(expectedAction) {
            const r = chat.sent.shift()
            verify(!!r, "Missing /v1/semantic request for " + expectedAction)
            compare(r.method, "POST")
            compare(r.path, "http://127.0.0.1:47831/v1/semantic")
            compare(r["Content-Type"], "application/json")
            compare(r["X-InkBot-Semantic"], "1")
            compare(r.data.session, sess)
            compare(r.data.action, expectedAction)
            return r
        }
        function takeSearch() {
            const r = chat.sent.shift()
            verify(!!r, "Missing /v1/library-search request")
            compare(r.method, "POST")
            compare(r.path, "http://127.0.0.1:47831/v1/library-search")
            compare(r["Content-Type"], "application/json")
            compare(r["X-InkBot-LibrarySearch"], "1")
            compare(r.data.session, sess)
            return r
        }
        function statusPayload(extra = {}) {
            return Object.assign({
                enabled: false,
                customSlug: "",
                model: "",
                indexedDocs: 0,
                indexedChunks: 0,
                lastIndexedAt: 0,
                building: false,
                lastError: "",
                customProfiles: [
                    {slug: "", label: "Custom server", model: "qwen3"},
                    {slug: "local-embed", label: "Custom · local-embed", model: "nomic-embed-text"}
                ]
            }, extra)
        }
        function init() {
            host.width = 1404
            host.height = 1872
            paper.document = {id: docA, visibleName: "Thermodynamics", pageCount: 2}
            chat = createTemporaryObject(overlay, host)
            panel = control("librarySearchPanel")
            chat.opened = true
        }
        function cleanup() {
            chat.opened = false
            compare(chat.sent.length, 0, "Unexpected request")
        }

        function test_capabilityGatingAndHeaderStatus() {
            // Demo mode hides Semantic button even if bridge sets semantic:true.
            takeHealth({provider: "demo", demo: true, documents: false, semantic: true, semanticEnabled: true, semanticIndexedDocs: 3})
            verify(chat.librarySearchSupported && !chat.semanticSupported)
            tap("toolsButton")
            tap("librarySearchTool")
            verify(!control("librarySemanticButton").visible)
            compare(chat.sent.length, 0)
            tap("librarySearchBack")

            // Bridge omitting semantic keeps v0.18.0 keyword-only UI unchanged.
            chat.resetBridge("", "")
            takeHealth({semantic: undefined, semanticEnabled: undefined, semanticIndexedDocs: undefined})
            verify(chat.librarySearchSupported && !chat.semanticSupported)
            tap("toolsButton")
            tap("librarySearchTool")
            verify(!control("librarySemanticButton").visible)
            compare(chat.sent.length, 0)
            tap("librarySearchBack")

            // Supported bridge with semantic Off shows quiet "Semantic: Off" with zero extra /v1/semantic calls on open.
            chat.resetBridge("", "")
            takeHealth({semantic: true, semanticEnabled: false, semanticIndexedDocs: 0})
            verify(chat.semanticSupported && !chat.semanticEnabled && chat.semanticIndexedDocs === 0)
            tap("toolsButton")
            verify(control("librarySearchTool").detail.includes("nothing sent to AI"))
            tap("librarySearchTool")
            compare(control("librarySemanticButton").visible, true)
            compare(control("librarySemanticButton").text, "Semantic: Off")
            compare(chat.sent.length, 0)
            tap("librarySearchBack")

            // Supported bridge with semantic On shows doc count in Tools detail and Search header.
            chat.resetBridge("", "")
            takeHealth({semantic: true, semanticEnabled: true, semanticIndexedDocs: 4})
            verify(chat.semanticSupported && chat.semanticEnabled && chat.semanticIndexedDocs === 4)
            tap("toolsButton")
            verify(control("librarySearchTool").detail.includes("4 docs indexed"))
            tap("librarySearchTool")
            compare(control("librarySemanticButton").text, "Semantic: On · 4 docs")
            verify(control("librarySearchDisclosure").text.includes("chosen local server"))
            compare(chat.sent.length, 0)
            tap("librarySearchBack")
        }

        function test_noCustomProfilesGuidanceAndTurnOffRecovery() {
            takeHealth()
            tap("toolsButton")
            tap("librarySearchTool")
            tap("librarySemanticButton")
            verify(control("semanticSettingsView").visible)
            verify(control("semanticPrivacyDisclosure").text.includes("Local server only — sends saved text only to your chosen custom server."))
            takeSemantic("status").reply(statusPayload({customProfiles: []}))

            verify(control("semanticNoCustomProfile").visible)
            verify(control("semanticNoCustomProfile").text.includes("Save a Custom server in Connections first"))
            verify(!control("semanticToggle").enabled)
            verify(!control("semanticBuild").enabled)
            verify(!control("semanticClear").enabled)
            verify(control("semanticSave").enabled)

            // If previously enabled on disk and the custom profile was later removed, user can still turn it Off and save.
            tap("librarySearchBack")
            tap("librarySemanticButton")
            takeSemantic("status").reply(statusPayload({enabled: true, customSlug: "gone", model: "nomic-embed-text", customProfiles: []}))
            verify(control("semanticToggle").enabled)
            verify(!control("semanticSave").enabled)
            verify(!control("semanticBuild").enabled)
            tap("semanticToggle")
            compare(control("semanticToggle").text, "Semantic search: Off")
            verify(control("semanticSave").enabled)
            tap("semanticSave")
            const req = takeSemantic("configure")
            compare(req.data, {session: sess, action: "configure", enabled: false, customSlug: "", model: "nomic-embed-text"})
            req.reply(statusPayload({enabled: false, customSlug: "", model: "nomic-embed-text", customProfiles: []}))
            verify(!chat.semanticEnabled)
            tap("librarySearchBack")
            tap("librarySearchBack")
        }

        function test_configureBuildClearAndHybridInsertNoAutoSend() {
            takeHealth()
            tap("toolsButton")
            tap("librarySearchTool")
            tap("librarySemanticButton")
            takeSemantic("status").reply(statusPayload())

            // Pick second custom profile, toggle On, confirm Save stays disabled without model.
            tap("semanticProfile_1")
            tap("semanticToggle")
            compare(control("semanticToggle").text, "Semantic search: On")
            verify(!control("semanticSave").enabled)
            verify(!control("semanticBuild").enabled)

            // Reject invalid model IDs via model keyboard editor.
            tap("semanticModelField")
            verify(control("semanticModelEditorView").visible)
            const kbd = control("semanticModelKeyboard").item
            verify(!!kbd)
            for (const ch of "https://evil") keyClick(ch)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(chat.sent.length, 0)
            tap("semanticModelDone")
            verify(!control("semanticSave").enabled)

            // Enter valid embedding model using Clear + on-screen keyboard.
            tap("semanticModelField")
            tap("semanticModelClear")
            const mkbd = control("semanticModelKeyboard").item
            verify(!!mkbd)
            for (const ch of "nomic") mouseClick(findChild(mkbd, "key_" + ch))
            for (const ch of "-embed-text") keyClick(ch)
            compare(panel.draftSemanticModel, "nomic-embed-text")
            tap("semanticModelDone")
            verify(control("semanticSave").enabled)
            verify(!control("semanticBuild").enabled) // Must Save settings before Build index!

            // Explicit Save settings (no auto-indexing!).
            tap("semanticSave")
            const cfg = takeSemantic("configure")
            compare(cfg.data, {session: sess, action: "configure", enabled: true, customSlug: "local-embed", model: "nomic-embed-text"})
            cfg.reply(statusPayload({enabled: true, customSlug: "local-embed", model: "nomic-embed-text"}))
            verify(chat.semanticEnabled && chat.semanticIndexedDocs === 0)
            verify(control("semanticBuild").enabled)
            verify(!control("semanticClear").enabled)
            compare(chat.sent.length, 0)

            // Explicit Build index with progress text & chat.busy while in-flight.
            tap("semanticBuild")
            const build = takeSemantic("rebuild")
            compare(build.data, {session: sess, action: "rebuild"})
            verify(chat.busy)
            verify(control("semanticIndexStatus").text.includes("Building index"))
            compare(control("semanticBuild").text, "Indexing…")
            build.reply(statusPayload({
                enabled: true, customSlug: "local-embed", model: "nomic-embed-text",
                indexedDocs: 2, indexedChunks: 5, lastIndexedAt: 1735600000000
            }))
            verify(!chat.busy)
            verify(control("semanticIndexStatus").text.includes("2 docs · 5 chunks"))
            verify(control("semanticClear").enabled)
            compare(chat.semanticIndexedDocs, 2)

            // Back to search -> quiet header shows updated count -> hybrid search & explicit Insert without auto-send!
            tap("librarySearchBack")
            compare(control("librarySemanticButton").text, "Semantic: On · 2 docs")
            panel.queryText = "plant sugar"
            tap("librarySearchGo")
            const sreq = takeSearch()
            compare(sreq.data, {session: sess, query: "plant sugar", limit: 10})
            sreq.reply({
                query: "plant sugar",
                totalMatches: 1,
                truncated: false,
                mode: "hybrid",
                results: [{
                    docId: docB, title: "Botany/Photosynthesis", page: 1, unit: "page",
                    snippet: "Chlorophyll pigments absorb sunlight to convert carbon dioxide into glucose.", score: 0.92
                }]
            })
            verify(control("librarySearchModeBadge").visible)
            compare(control("librarySearchModeBadge").text, "Hybrid · local server")
            verify(!control("librarySearchFallbackNotice").visible)
            tap("libraryResult_0")
            tap("libraryInsertExcerpt")
            verify(!panel.visible && chat.composing)
            verify(chat.draft.includes("Botany/Photosynthesis"))
            verify(chat.draft.includes("glucose"))
            verify(chat.reviewDraft)
            compare(chat.sent.length, 0, "Insert excerpt must NEVER auto-send")

            // Clear index preserves settings and updates header doc count to 0.
            tap("toolsButton")
            tap("librarySearchTool")
            tap("librarySemanticButton")
            takeSemantic("status").reply(statusPayload({
                enabled: true, customSlug: "local-embed", model: "nomic-embed-text",
                indexedDocs: 2, indexedChunks: 5, lastIndexedAt: 1735600000000
            }))
            tap("semanticClear")
            const clr = takeSemantic("clear")
            compare(clr.data, {session: sess, action: "clear"})
            clr.reply(statusPayload({
                enabled: true, customSlug: "local-embed", model: "nomic-embed-text",
                indexedDocs: 0, indexedChunks: 0, lastIndexedAt: 0
            }))
            verify(chat.semanticEnabled && chat.semanticIndexedDocs === 0)
            verify(!control("semanticClear").enabled)
            tap("librarySearchBack")
            compare(control("librarySemanticButton").text, "Semantic: On · 0 docs")
            tap("librarySearchBack")
        }

        function test_longModelIdUpTo256CharsAccepted() {
            takeHealth()
            tap("toolsButton")
            tap("librarySearchTool")
            tap("librarySemanticButton")
            const longProfileModel = "org/custom-" + "a".repeat(189) // 200 chars
            const maxEmbedModel = "embed/" + "b".repeat(250) // 256 chars
            takeSemantic("status").reply(statusPayload({
                enabled: false,
                customSlug: "local-embed",
                model: "",
                customProfiles: [
                    {slug: "local-embed", label: "Custom · local-embed", model: longProfileModel}
                ]
            }))
            verify(panel.semanticLoaded && panel.hasCustomProfiles)
            tap("semanticToggle")

            // 257 chars rejected cleanly.
            panel.draftSemanticModel = maxEmbedModel + "x"
            verify(!control("semanticSave").enabled)

            // Exact 256 chars accepted and saved cleanly.
            panel.draftSemanticModel = maxEmbedModel
            verify(control("semanticSave").enabled)
            tap("semanticSave")
            const cfg = takeSemantic("configure")
            compare(cfg.data, {session: sess, action: "configure", enabled: true, customSlug: "local-embed", model: maxEmbedModel})
            cfg.reply(statusPayload({
                enabled: true, customSlug: "local-embed", model: maxEmbedModel,
                customProfiles: [{slug: "local-embed", label: "Custom · local-embed", model: longProfileModel}]
            }))
            compare(panel.semanticModel, maxEmbedModel)
            verify(control("semanticBuild").enabled)
            tap("librarySearchBack")
            tap("librarySearchBack")
        }

        function test_fallbackErrorsStale409AndDocSwitch() {
            takeHealth({semanticEnabled: true, semanticIndexedDocs: 2})
            tap("toolsButton")
            tap("librarySearchTool")
            panel.queryText = "Carnot"
            tap("librarySearchGo")
            takeSearch().reply({
                query: "Carnot", totalMatches: 1, truncated: false,
                mode: "keyword",
                fallbackNotice: "Keyword search (local embedding server unavailable)",
                results: [{
                    docId: docA, title: "Physics/Thermodynamics", page: 2, unit: "page",
                    snippet: "Carnot efficiency depends on absolute temperature.", score: 5.2
                }]
            })
            compare(control("librarySearchModeBadge").text, "Keyword · offline")
            verify(control("librarySearchFallbackNotice").visible)
            compare(control("librarySearchFallbackNotice").textFormat, Text.PlainText)
            compare(control("librarySearchFallbackNotice").text, "Keyword search (local embedding server unavailable)")

            // Malformed search mode is rejected safely.
            tap("librarySearchAgain")
            takeSearch().reply({query: "Carnot", totalMatches: 0, truncated: false, mode: "cloud", results: []})
            verify(control("librarySearchStatus").text.includes("Could not search"))

            // 503 on rebuild preserves prior counts and renders error as plain text.
            tap("librarySemanticButton")
            takeSemantic("status").reply(statusPayload({
                enabled: true, customSlug: "local-embed", model: "nomic-embed-text",
                indexedDocs: 2, indexedChunks: 4, lastIndexedAt: 1735600000000
            }))
            tap("semanticBuild")
            takeSemantic("rebuild").reply({error: "<b>Embedding server unavailable</b>"}, 503)
            compare(control("semanticStatusMessage").textFormat, Text.PlainText)
            verify(control("semanticStatusMessage").text.includes("<b>Embedding server unavailable</b>"))
            compare(panel.semanticIndexedDocs, 2)

            // Malformed 200 payload from /v1/semantic is rejected safely.
            tap("semanticBuild")
            takeSemantic("rebuild").reply({enabled: "yes"}, 200)
            verify(control("semanticStatusMessage").text.includes("Could not reach"))

            // In-flight rebuild aborted cleanly on document switch.
            tap("semanticBuild")
            const inflight = takeSemantic("rebuild")
            paper.document = {id: docB, visibleName: "Other", pageCount: 1}
            verify(inflight.aborted && !panel.visible && !panel.semanticView)

            // 409 stale session locks bridge.
            tap("toolsButton")
            tap("librarySearchTool")
            tap("librarySemanticButton")
            takeSemantic("status").reply({error: "stale"}, 409)
            compare(chat.bridgeState, "changed")
            verify(!panel.visible && !chat.canSend)
        }

        function test_sizes_data() {
            return [
                {tag: "compact-side", w: 480, h: 720, bottom: false},
                {tag: "move-side", w: 954, h: 1696, bottom: false},
                {tag: "pro-bottom", w: 1620, h: 2160, bottom: true},
                {tag: "flat-bottom", w: 576, h: 576, bottom: true},
                {tag: "landscape-bottom", w: 1696, h: 954, bottom: true}
            ]
        }
        function test_sizes(row) {
            takeHealth({semanticEnabled: true, semanticIndexedDocs: 12})
            host.width = row.w
            host.height = row.h
            chat.bottomDocked = row.bottom
            tap("toolsButton")
            tap("librarySearchTool")
            waitForRendering(chat, 60)
            const title = inside("librarySearchTitle")
            const semBtn = inside("librarySemanticButton")
            const backBtn = inside("librarySearchBack")
            // Ensure zero horizontal overlap across header controls.
            verify(title.x + title.width <= semBtn.x + 1, "Title overlapped Semantic button")
            verify(semBtn.x + semBtn.width <= backBtn.x + 1, "Semantic button overlapped Back button")

            tap("librarySemanticButton")
            takeSemantic("status").reply(statusPayload({
                enabled: true, customSlug: "local-embed", model: "nomic-embed-text",
                indexedDocs: 12, indexedChunks: 30, lastIndexedAt: 1735600000000
            }))
            waitForRendering(chat, 60)
            inside("librarySearchBack")
            inside("semanticPrivacyDisclosure")
            inside("semanticIndexStatus")
            inside("semanticSave")
            inside("semanticBuild")
            inside("semanticClear")

            // Open model keyboard editor and confirm all controls remain inside panel.
            tap("semanticModelField")
            waitForRendering(chat, 60)
            inside("semanticModelPrompt")
            inside("semanticModelClear")
            inside("semanticModelDone")
            inside("semanticModelKeyboard")

            // Escape pops model editor -> Escape pops semantic settings -> check results badges.
            keyClick(Qt.Key_Escape)
            verify(control("semanticSettingsView").visible && !control("semanticModelEditorView").visible)
            keyClick(Qt.Key_Escape)
            verify(!panel.semanticView && panel.visible)

            panel.queryText = "entropy"
            tap("librarySearchGo")
            takeSearch().reply({
                query: "entropy", totalMatches: 1, truncated: false,
                mode: "keyword",
                fallbackNotice: "Keyword search (local embedding server unavailable)",
                results: [{docId: docA, title: "Physics/Thermodynamics", page: 1, unit: "page",
                           snippet: "Introduction to entropy.", score: 4.1}]
            })
            waitForRendering(chat, 60)
            inside("librarySearchModeBadge")
            inside("librarySearchFallbackNotice")
            inside("libraryResult_0")
            keyClick(Qt.Key_Escape)
            verify(!panel.visible && chat.composing)
        }
    }
}
