// Synthetic offline draft queue checks. Never auto-sends or contacts external networks.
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
        name: "Drafts"
        when: windowShown
        property var chat
        property var panel
        readonly property string docA: "11111111-1111-4111-8111-111111111111"
        readonly property string docB: "22222222-2222-4222-8222-222222222222"
        readonly property string sess: "a".repeat(32)
        readonly property string id1: "1".repeat(32)
        readonly property string id2: "2".repeat(32)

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
            compare(r["X-InkBot-Drafts"], "1")
            r.reply(Object.assign({ok: true, provider: "custom", demo: false, session: sess,
                                   version: "0.16.0", updates: false, drafts: true}, extra))
        }
        function takeDraft(action) {
            const r = chat.sent.shift()
            verify(!!r, "Missing draft request: " + action)
            compare(r.method, "POST")
            compare(r.path, "http://127.0.0.1:47831/v1/drafts")
            compare(r["Content-Type"], "application/json")
            compare(r["X-InkBot-Drafts"], "1")
            compare(r.data.session, sess)
            compare(r.data.action, action)
            return r
        }
        function init() {
            host.width = 1404
            host.height = 1872
            paper.document = {id: docA, visibleName: "Field notes", pageCount: 5}
            paper.page = 2
            chat = createTemporaryObject(overlay, host)
            panel = control("draftsPanel")
            chat.opened = true
            takeHealth()
        }
        function cleanup() {
            chat.opened = false
            compare(chat.sent.length, 0, "Unexpected request")
        }

        function test_failedSendSaveAndExplicitLoad() {
            // Compose text + ink draft; simulate offline upstream failure on Send.
            chat.draft = "Explain theorem 4 on page 3"
            tap("inkMode")
            const pad = control("inkSurface")
            mouseDrag(pad, 20, 20, 90, 50)
            verify(chat.hasText && chat.hasInk)
            const expectedInk = pad.snapshot()

            tap("send")
            takeHealth()
            const chatReq = chat.sent.shift()
            compare(chatReq.path, "http://127.0.0.1:47831/v1/chat")
            chatReq.reply({error: "Offline: cannot reach provider."}, 502)

            // Save draft button appears right beside the error text.
            verify(chat.errorText.includes("Offline"))
            inside("saveDraftLater")
            tap("saveDraftLater")
            const saveReq = takeDraft("save")
            compare(saveReq.data.id, docA)
            compare(saveReq.data.text, "Explain theorem 4 on page 3")
            compare(saveReq.data.mode, "ink")
            compare(saveReq.data.page, 3)
            compare(saveReq.data.ink, expectedInk)
            saveReq.reply({
                draft: {draftId: id1, preview: "Explain theorem 4 on page 3", mode: "ink",
                        hasText: true, hasInk: true, page: 3, savedAt: 1700000000000},
                count: 1, limit: 8
            })
            // Composer cleared with calm note; zero auto-send.
            verify(!chat.draft && !chat.hasInk && !chat.errorText)
            verify(chat.actionNote.includes("Draft saved locally (1/8)"))
            compare(chat.sent.length, 0)

            // Badge appears cleanly inside Tools.
            tap("toolsButton")
            compare(inside("savedDrafts").text, "Saved drafts (1)")
            tap("savedDrafts")
            takeDraft("list").reply({
                count: 1, limit: 8,
                items: [{draftId: id1, preview: "Explain theorem 4 on page 3", mode: "ink",
                         hasText: true, hasInk: true, page: 3, savedAt: 1700000000000}]
            })
            verify(panel.visible && !chat.composing)
            // Ctrl+Enter inside DraftsPanel must never send.
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(chat.sent.length, 0)

            // Load queued draft back into composer — must NEVER auto-send!
            tap("draftLoad_0")
            const loadReq = takeDraft("load")
            compare(loadReq.data.draftId, id1)
            loadReq.reply({
                draft: {draftId: id1, text: "Explain theorem 4 on page 3", ink: expectedInk,
                        mode: "ink", hasText: true, hasInk: true, page: 3, savedAt: 1700000000000}
            })
            verify(!panel.visible && chat.composing)
            compare(chat.draft, "Explain theorem 4 on page 3")
            compare(chat.mode, "ink")
            verify(chat.hasInk && pad.pointCount > 1)
            verify(chat.reviewDraft)
            verify(chat.actionNote.includes("Review Sharing") && chat.actionNote.includes("Send"))
            compare(chat.sent.length, 0, "Loading a draft must NEVER auto-send")

            // Restored ink supports Undo cleanly.
            pad.undo()
            verify(!chat.hasInk)
        }

        function test_replaceConfirmDeleteAndClearAll() {
            chat.draft = "Unsent current text"
            tap("toolsButton")
            takeDraft("list").reply({
                count: 2, limit: 8,
                items: [
                    {draftId: id1, preview: "<b>First queued</b>", mode: "type", hasText: true, hasInk: false, page: 3, savedAt: 1700000002000},
                    {draftId: id2, preview: "Second queued", mode: "type", hasText: true, hasInk: false, page: 1, savedAt: 1700000001000}
                ]
            })
            compare(control("savedDrafts").text, "Saved drafts (2)")
            tap("savedDrafts")
            takeDraft("list").reply({
                count: 2, limit: 8,
                items: [
                    {draftId: id1, preview: "<b>First queued</b>", mode: "type", hasText: true, hasInk: false, page: 3, savedAt: 1700000002000},
                    {draftId: id2, preview: "Second queued", mode: "type", hasText: true, hasInk: false, page: 1, savedAt: 1700000001000}
                ]
            })
            compare(control("draftPreview_0").textFormat, Text.PlainText)
            compare(control("draftPreview_0").text, "<b>First queued</b>")

            // Loading when composer is non-empty requires explicit replace confirmation.
            tap("draftLoad_0")
            compare(chat.sent.length, 0)
            tap("draftsReplaceCancel")
            compare(chat.draft, "Unsent current text")
            tap("draftLoad_0")
            tap("draftsReplaceConfirm")
            takeDraft("load").reply({
                draft: {draftId: id1, text: "Loaded queued text", mode: "type", hasText: true, hasInk: false, page: 3, savedAt: 1700000002000}
            })
            compare(chat.draft, "Loaded queued text")
            compare(chat.sent.length, 0)

            // Reopen and delete one, then clear remaining with confirmation.
            tap("toolsButton")
            tap("savedDrafts")
            takeDraft("list").reply({
                count: 2, limit: 8,
                items: [
                    {draftId: id1, preview: "First queued", mode: "type", hasText: true, hasInk: false, page: 3, savedAt: 1700000002000},
                    {draftId: id2, preview: "Second queued", mode: "type", hasText: true, hasInk: false, page: 1, savedAt: 1700000001000}
                ]
            })
            tap("draftDelete_0")
            const delReq = takeDraft("delete")
            compare(delReq.data.draftId, id1)
            delReq.reply({ok: true, count: 1, limit: 8})
            compare(panel.count, 1)

            tap("draftsClearAll")
            tap("draftsClearCancel")
            compare(panel.count, 1)
            tap("draftsClearAll")
            tap("draftsClearConfirm")
            takeDraft("clear").reply({ok: true, count: 0, limit: 8})
            compare(panel.count, 0)
            verify(control("draftsEmpty").visible)
            keyClick(Qt.Key_Escape)
            verify(!panel.visible && chat.composing)
        }

        function test_queueFull507Stale409AndDocSwitch() {
            chat.draft = "Ninth draft"
            tap("toolsButton")
            takeDraft("list").reply({count: 0, limit: 8, items: []})
            tap("savedDrafts")
            takeDraft("list").reply({count: 0, limit: 8, items: []})
            tap("draftsSaveCurrent")
            takeDraft("save").reply({error: "full"}, 507)
            verify(control("draftsStatus").text.includes("full"))
            compare(chat.draft, "Ninth draft", "Failed save must preserve composer draft")

            // Switching document resets DraftsPanel and aborts in-flight list/save.
            tap("draftsSaveCurrent")
            const inFlight = takeDraft("save")
            paper.document = {id: docB, visibleName: "Other book", pageCount: 2}
            verify(inFlight.aborted && !panel.visible && panel.count === 0 && !chat.draft)

            // 409 stale session locks bridge.
            chat.draft = "New doc draft"
            tap("toolsButton")
            takeDraft("list").reply({error: "stale"}, 409)
            compare(chat.bridgeState, "changed")
            verify(!chat.canSend)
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
            host.width = row.w
            host.height = row.h
            chat.bottomDocked = row.bottom
            chat.draft = "Draft for layout check"
            tap("toolsButton")
            takeDraft("list").reply({
                count: 1, limit: 8,
                items: [{draftId: id1, preview: "Saved layout check draft with long title", mode: "type",
                         hasText: true, hasInk: false, page: 1, savedAt: 1700000000000}]
            })
            tap("savedDrafts")
            takeDraft("list").reply({
                count: 1, limit: 8,
                items: [{draftId: id1, preview: "Saved layout check draft with long title", mode: "type",
                         hasText: true, hasInk: false, page: 1, savedAt: 1700000000000}]
            })
            waitForRendering(chat, 60)
            inside("draftsBack")
            inside("draftsSaveCurrent")
            inside("draftLoad_0")
            inside("draftDelete_0")
            tap("draftsBack")
        }
    }
}
