// Synthetic local library search checks. Verifies 100% local/offline operation,
// ranked results display, explicit Insert excerpt into draft (never auto-sends), and layout bounds.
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
        name: "LibrarySearch"
        when: windowShown
        property var chat
        property var panel
        readonly property string docA: "11111111-1111-4111-8111-111111111111"
        readonly property string docB: "22222222-2222-4222-8222-222222222222"
        readonly property string docC: "33333333-3333-4333-8333-333333333333"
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
            r.reply(Object.assign({
                ok: true, provider: "demo", demo: true, session: sess,
                version: "0.18.0", updates: false, documents: false, librarySearch: true
            }, extra))
        }
        function takeSearch() {
            const r = chat.sent.shift()
            verify(!!r, "Missing library search request")
            compare(r.method, "POST")
            compare(r.path, "http://127.0.0.1:47831/v1/library-search")
            compare(r["Content-Type"], "application/json")
            compare(r["X-InkBot-LibrarySearch"], "1")
            compare(r.data.session, sess)
            return r
        }
        function init() {
            host.width = 1404
            host.height = 1872
            paper.document = {id: docA, visibleName: "Physics", pageCount: 2}
            chat = createTemporaryObject(overlay, host)
            panel = control("librarySearchPanel")
            chat.opened = true
        }
        function cleanup() {
            chat.opened = false
            compare(chat.sent.length, 0, "Unexpected request")
        }

        function test_capabilityWorksLocallyInDemoAndWithLibraryOff() {
            // Hidden when bridge omits librarySearch.
            takeHealth({librarySearch: undefined})
            verify(!chat.librarySearchSupported)
            tap("toolsButton")
            verify(!control("librarySearchTool").visible)
            tap("sheetBack")

            // Enabled in demo mode AND when AI Sharing -> Search library is OFF.
            chat.resetBridge("", "")
            takeHealth({
                provider: "custom", demo: false, documents: true,
                documentAccess: {text: true, library: false, images: false},
                librarySearch: true
            })
            verify(chat.librarySearchSupported)
            tap("toolsButton")
            verify(control("librarySearchTool").visible && control("librarySearchTool").enabled)
            tap("sheetBack")
        }

        function test_searchInspectAndInsertWithoutAutoSend() {
            takeHealth()
            tap("toolsButton")
            tap("librarySearchTool")
            verify(panel.visible && !chat.composing)
            verify(control("librarySearchDisclosure").text.includes("Local search — nothing sent to AI"))
            verify(!control("librarySearchGo").enabled)

            // Type query on-screen via TextKeyboard; Ctrl+Enter never sends chat.
            const kbd = control("librarySearchKeyboard").item
            verify(!!kbd)
            for (const ch of "carnot") mouseClick(findChild(kbd, "key_" + ch))
            compare(panel.queryText, "carnot")
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(chat.sent.length, 0)

            tap("librarySearchGo")
            const req = takeSearch()
            compare(req.data, {session: sess, query: "carnot", limit: 10})
            req.reply({
                query: "carnot",
                totalMatches: 3,
                truncated: false,
                results: [
                    {docId: docA, title: "<b>Physics/Thermodynamics</b>", page: 2, unit: "page",
                     snippet: "<b>Carnot</b> efficiency depends on absolute temperature.", score: 6.4},
                    {docId: docB, title: "Book Notes", page: 4, unit: "chapter",
                     snippet: "Thermodynamic bounds in chapter 4.", score: 3.1},
                    {docId: docC, title: "Carnot Efficiency", page: 0, unit: "page",
                     snippet: "", score: 2.0}
                ]
            })
            verify(!panel.showKeyboard && control("librarySearchList").count === 3)
            compare(control("libraryResultTitle_0").textFormat, Text.PlainText)
            compare(control("libraryResultTitle_0").text, "<b>Physics/Thermodynamics</b>")
            compare(control("libraryResultPage_0").text, "p. 2")
            compare(control("libraryResultSnippet_0").textFormat, Text.PlainText)
            compare(control("libraryResultPage_1").text, "ch. 4")
            compare(control("libraryResultPage_2").text, "Title match")

            // Inspect result 0 cleanly without any network call.
            tap("libraryResult_0")
            verify(control("librarySearchDetail").visible)
            compare(control("libraryDetailTitle").textFormat, Text.PlainText)
            compare(control("libraryDetailExcerpt").textFormat, Text.PlainText)
            compare(control("libraryDetailLocation").text, "Page 2")
            compare(chat.sent.length, 0)

            // Back to results, then inspect and Insert excerpt into draft -> NEVER auto-sends!
            tap("libraryDetailBack")
            verify(!control("librarySearchDetail").visible && control("librarySearchList").visible)
            tap("libraryResult_0")
            tap("libraryInsertExcerpt")
            verify(!panel.visible && chat.composing)
            compare(chat.draft, "[<b>Physics/Thermodynamics</b>, p. 2]\n> <b>Carnot</b> efficiency depends on absolute temperature.")
            compare(chat.mode, "type")
            verify(chat.reviewDraft)
            verify(chat.actionNote.includes("Excerpt inserted"))
            compare(chat.sent.length, 0, "Insert excerpt must NEVER auto-send")

            // Inserting a second excerpt appends cleanly without erasing existing draft text.
            chat.draft = "Compare this with my notes:"
            tap("toolsButton")
            tap("librarySearchTool")
            // Reopening retains local results for the same document.
            verify(!panel.showKeyboard && control("librarySearchList").count === 3)
            tap("libraryResult_2")
            compare(control("libraryDetailLocation").text, "Matched document title")
            tap("libraryInsertExcerpt")
            compare(chat.draft, "Compare this with my notes:\n\n[Carnot Efficiency]")
            compare(chat.sent.length, 0)

            // Inserting when draft would exceed 4,096 UTF-8 bytes leaves existing draft intact.
            chat.draft = "x".repeat(4090)
            tap("toolsButton")
            tap("librarySearchTool")
            tap("libraryResult_0")
            tap("libraryInsertExcerpt")
            compare(chat.draft.length, 4090)
            verify(chat.actionNote.includes("4,096"))
            compare(chat.sent.length, 0)
        }

        function test_emptyErrorsStale409AndDocSwitch() {
            takeHealth()
            tap("toolsButton")
            tap("librarySearchTool")
            panel.queryText = "unmatched"
            tap("librarySearchGo")
            takeSearch().reply({query: "unmatched", totalMatches: 0, truncated: false, results: []})
            verify(control("librarySearchEmpty").visible)
            verify(control("librarySearchStatus").text.includes("No matches"))

            // Malformed payload rejected safely.
            tap("librarySearchAgain")
            takeSearch().reply({query: "unmatched", totalMatches: 1, truncated: false,
                                results: [{docId: "not-a-uuid", title: "Bad", page: 1, unit: "page", snippet: "x", score: 1}]})
            verify(control("librarySearchStatus").text.includes("Could not search"))

            // In-flight search aborted cleanly on document switch.
            tap("librarySearchAgain")
            const inflight = takeSearch()
            paper.document = {id: docB, visibleName: "Other", pageCount: 1}
            verify(inflight.aborted && !panel.visible && panel.results.length === 0)

            // 409 stale session locks bridge.
            tap("toolsButton")
            tap("librarySearchTool")
            panel.queryText = "entropy"
            tap("librarySearchGo")
            takeSearch().reply({error: "stale"}, 409)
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
            takeHealth()
            host.width = row.w
            host.height = row.h
            chat.bottomDocked = row.bottom
            tap("toolsButton")
            tap("librarySearchTool")
            waitForRendering(chat, 60)
            inside("librarySearchBack")
            inside("librarySearchDisclosure")
            inside("librarySearchClear")
            inside("librarySearchGo")
            inside("librarySearchKeyboard")
            panel.queryText = "entropy"
            tap("librarySearchGo")
            takeSearch().reply({
                query: "entropy", totalMatches: 1, truncated: false,
                results: [{docId: docA, title: "Physics/Thermodynamics", page: 1, unit: "page",
                           snippet: "Introduction to entropy and heat engines.", score: 4.2}]
            })
            waitForRendering(chat, 60)
            inside("librarySearchQueryBox")
            inside("librarySearchToggleKeys")
            inside("librarySearchAgain")
            inside("libraryResult_0")
            tap("libraryResult_0")
            waitForRendering(chat, 60)
            inside("libraryDetailTitle")
            inside("libraryDetailBack")
            inside("libraryInsertExcerpt")
            keyClick(Qt.Key_Escape)
            verify(!control("librarySearchDetail").visible)
            keyClick(Qt.Key_Escape)
            verify(!panel.visible && chat.composing)
        }

        function test_hardwarePhraseInputAndReturnToSearch() {
            takeHealth()
            tap("toolsButton")
            tap("librarySearchTool")
            const phrase = "\"absolute temperature\""
            for (let i = 0; i < phrase.length; ++i)
                keyClick(phrase.charAt(i))
            compare(panel.queryText, "\"absolute temperature\"")
            keyClick(Qt.Key_Return)
            const req = takeSearch()
            compare(req.data.query, "\"absolute temperature\"")
            req.reply({
                query: "\"absolute temperature\"", totalMatches: 1, truncated: false,
                results: [{docId: docA, title: "Physics/Thermodynamics", page: 2, unit: "page",
                           snippet: "Carnot efficiency depends on absolute temperature.", score: 5.5}]
            })
            verify(!panel.showKeyboard && control("librarySearchList").count === 1)
            tap("librarySearchBack")
            verify(!panel.visible)
        }
    }
}
