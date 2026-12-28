// Only scripted loopback requests. No disk, network or real documents.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 2160
    height: 2160
    Item {
        id: host
        readonly property bool rmAllowQtGrab: true
        readonly property var rmSceneView: notebook
        Item {
            id: notebook
            anchors.fill: parent
            property var document
            property int page: 0
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function viewToScene(p) { return p }
        }
    }
    Component {
        id: overlay
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.method = method; xhr.url = url },
                    setRequestHeader: function(k, v) { xhr[k] = v },
                    send: function(body) { xhr.body = body; sent.push(xhr) },
                    abort: function() { xhr.aborted = true },
                    reply: function(status, result) {
                        xhr.status = status
                        xhr.responseText = typeof result === "string" ? result : JSON.stringify(result)
                        xhr.readyState = XMLHttpRequest.DONE
                        if (xhr.onreadystatechange) xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }
    TestCase {
        name: "History"
        when: windowShown
        property var chat
        property var saved
        readonly property string alpha: "11111111-1111-4111-8111-111111111111"
        readonly property string beta: "22222222-2222-4222-8222-222222222222"
        readonly property string session: "a".repeat(32)
        readonly property string revision: "1".repeat(32)
        readonly property string newer: "2".repeat(32)
        readonly property string threadId: "c".repeat(32)
        readonly property var threads: ({historyThreads: true, documents: false})
        readonly property var pair: [{role: "user", text: "Question"}, {role: "assistant", text: "**Answer**"}]

        function book(id) { notebook.document = {id: id, visibleName: "Same title", pageCount: 3} }
        function init() {
            host.width = 1404
            host.height = 1872
            notebook.page = 0
            book(alpha)
            chat = createTemporaryObject(overlay, host)
            saved = control("historyPanel")
            chat.opened = true
        }
        function cleanup() {
            chat.opened = false
            compare(chat.sent.length, 0, "Unexpected request")
        }
        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function tap(name) {
            const item = control(name)
            if (item.sourceSheet && !chat.sheet) tap(item.sourceSheet + "Button")
            waitForRendering(chat, 75)
            verify(item.enabled && item.visible, name)
            const p = item.mapToItem(host, 0, 0)
            verify(p.x >= 0 && p.x + item.width <= host.width + 1 && p.y >= 0
                   && p.y + item.height <= host.height + 1, name + " outside panel")
            mouseClick(item)
        }
        function take(path) {
            const xhr = chat.sent.shift()
            verify(!!xhr, "Missing " + path)
            compare(xhr.url, "http://127.0.0.1:47831" + path)
            compare(xhr.method, path === "/health" ? "GET" : "POST")
            if (path !== "/health") compare(xhr["Content-Type"], "application/json")
            return xhr
        }
        function health(extra = {}) {
            const xhr = take("/health")
            compare(xhr["X-InkBot-History"], "1")
            compare(xhr["X-InkBot-Threads"], "1")
            xhr.reply(200, Object.assign({ok: true, provider: "custom", demo: false, documents: true,
                                         history: true, session: session}, extra))
        }
        function history(operation, extra = {}, id = alpha, owner = session) {
            const xhr = take("/v1/history")
            const expected = {action: operation, session: owner, id: id}
            if (operation !== "load") expected.revision = saved.revision
            compare(JSON.parse(xhr.body), Object.assign(expected, extra))
            return xhr
        }
        function load(rows = [], id = alpha, rev = revision, enabled = true) {
            history("load", {}, id).reply(200, {remember: enabled, revision: rev, messages: rows})
            verify(saved.available && !saved.pending && !saved.error && !chat.busy)
            compare(saved.remember, enabled)
        }
        function send(text, extra = {}) {
            chat.draft = text
            verify(chat.canSend)
            chat.send()
            health(extra)
            return take("/v1/chat")
        }

        function threaded(operation, fields = {}, id = alpha) {
            const extra = {threads: true}
            if (operation !== "load") extra.thread = saved.thread
            return history(operation, Object.assign(extra, fields), id)
        }
        function loadThread(rows = [], id = alpha, remember = true) {
            threaded("load", {}, id).reply(200, {remember: remember, revision: revision,
                                               thread: rows.length ? threadId : "", messages: rows})
            verify(chat.historyThreads && saved.available && !saved.error && !saved.pending)
        }

        function test_submitPage() {
            const third = "44444444-aaaa-4444-8444-444444444444"
            const fifth = "55555555-5555-4555-8555-555555555555"
            notebook.document = {id: alpha, visibleName: "Same title", pageCount: 5,
                                 idForPage: i => i === 2 ? "{" + third.toUpperCase() + "}" : i === 4 ? fifth : null}
            notebook.page = 2
            health(threads)
            loadThread()
            const post = send("Question", threads)
            verify(!JSON.parse(post.body).documents && !post.body.includes(third))
            compare(JSON.parse(post.body).context.page, 3)
            notebook.page = 4
            post.reply(200, {reply: pair[1].text})
            const first = threaded("append", {page: 3, pageId: third, messages: pair})
            first.reply(200, {remember: true, revision: newer, thread: threadId})
            const next = send("Question", threads)
            verify(!next.body.includes(threadId) && !next.body.includes(third) && !next.body.includes(fifth))
            compare(JSON.parse(next.body).messages, pair.concat([pair[0]]))
            chat.opened = false
            notebook.page = 0
            next.reply(200, {reply: pair[1].text})
            const second = threaded("append", {page: 5, pageId: fifth, messages: pair})
            second.reply(200, {remember: true, revision: revision, thread: threadId})
            compare(chat.messages, pair.concat(pair))
        }

        function test_retryPage_data() { return [{tag: "number"}, {tag: "unknown"}] }
        function test_retryPage(row) {
            notebook.page = row.tag === "number" ? 1 : -1
            health(threads)
            loadThread(pair)
            const fields = {messages: pair}
            if (row.tag === "number") fields.page = 2
            send("Question", threads).reply(200, {reply: pair[1].text})
            const first = threaded("append", fields)
            first.reply(507, {error: "PRIVATE"})
            notebook.page = 2
            tap("historyButton")
            tap("historyRetry")
            const retry = threaded("append", fields)
            compare(retry.body, first.body, "A storage retry keeps the original page, not the visible page")
            retry.reply(200, {remember: true, revision: newer, thread: threadId})
            verify(!saved.error && !saved.pending && chat.messages.length === 4)
        }

        function test_threadWindow() {
            health(threads)
            const rows = []
            for (let i = 0; i < 20; ++i) {
                rows.push({role: "user", text: "Q" + i, page: 99, thread: threadId, includedSelection: true})
                rows.push({role: "assistant", text: "A" + i, title: "PRIVATE", sources: ["PRIVATE"], sourcePages: [3]})
            }
            loadThread(rows)
            compare(chat.messages.length, 40)
            const post = send("Question", threads)
            const sent = JSON.parse(post.body).messages
            compare(sent.length, 11)
            compare(sent[0], {role: "user", text: "Q15"})
            verify(!post.body.includes(threadId) && !post.body.includes("PRIVATE") && !post.body.includes("includedSelection"))
            post.reply(200, {reply: pair[1].text})
            threaded("append", {page: 1, messages: pair}).reply(200, {remember: true, revision: newer, thread: threadId})
            compare(chat.messages.length, 40)
            compare(chat.messages[0].text, "Q1")
        }

        function test_newThread_data() { return [{tag: "side"}, {tag: "bottom"}, {tag: "interrupted"}] }
        function test_newThread(row) {
            const options = Object.assign({}, threads, {layout: {dock: row.tag === "bottom" ? "bottom" : "side", side: 0, bottom: 0}})
            health(options)
            loadThread(pair)
            chat.draft = "Draft"
            const pad = control("inkSurface")
            pad.addPoint(Qt.point(40, 20), true)
            const ink = pad.snapshot()
            chat.attachView = true
            tap("newChat")
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            tap("historyCancel")
            verify(chat.attachView && chat.hasInk && chat.messages.length === 2)
            compare(chat.draft, "Draft")
            compare(pad.snapshot(), ink)
            tap("newChat")
            tap("historyConfirm")
            const fresh = threaded("new")
            verify(!chat.canEdit && chat.draft && chat.hasInk && chat.messages.length === 2)
            if (row.tag === "interrupted") {
                chat.opened = false
                chat.opened = true
                health(options)
                verify(fresh.aborted)
            }
            fresh.reply(200, {remember: true, revision: newer, thread: ""})
            if (row.tag === "interrupted") {
                verify(chat.draft && chat.hasInk && chat.messages.length === 2 && saved.error)
                return
            }
            verify(!chat.messages.length && !chat.draft && !chat.hasInk && !chat.attachView && !saved.thread)
            const post = send("Fresh", options)
            compare(JSON.parse(post.body).messages, [{role: "user", text: "Fresh"}])
            post.reply(502, {error: "Failed"}) // No failed question is recorded.
            compare(chat.draft, "Fresh")
        }

        function test_switchDuringThreadReply() {
            health(threads)
            loadThread(pair)
            const first = send("Old question", threads)
            book(beta)
            verify(first.aborted && !chat.messages.length)
            loadThread([], beta)
            first.reply(200, {reply: "Stale"})
            const next = send("Question", threads)
            verify(!next.body.includes("Stale") && !next.body.includes(threadId))
            next.reply(200, {reply: pair[1].text})
            threaded("append", {page: 1, messages: pair}, beta).reply(200, {remember: true, revision: newer, thread: "d".repeat(32)})
        }

        // An in-place key change on a JS document has no notify signal. The
        // model, active transcript and storage must all honor the live key.
        function test_silentOwnerChange_data() {
            return ["submit", "health", "reply", "hidden", "delta", "poll", "tail", "idle"].map(tag => ({tag: tag}))
        }
        function test_silentOwnerChange(row) {
            const stream = ["delta", "poll", "tail"].includes(row.tag)
            const flags = Object.assign({}, threads, {streaming: stream})
            health(flags)
            loadThread(pair)
            chat.draft = "Old question"
            let post = null
            if (row.tag === "health") chat.send()
            else if (row.tag !== "submit" && row.tag !== "idle") post = send(chat.draft, flags)
            if (row.tag === "hidden") chat.opened = false
            if (row.tag === "poll") {
                post.status = 200
                post.readyState = XMLHttpRequest.LOADING
                post.responseText = '{"delta":"Visible"}\n'
                post.onreadystatechange()
                compare(chat.partial, "Visible")
            }
            if (row.tag === "tail") {
                const delta = "A burst of words. "
                post.reply(200, (JSON.stringify({delta: delta}) + "\n").repeat(12) +
                           JSON.stringify({reply: delta.repeat(12).trim()}) + "\n")
                take("/v1/history").reply(200, {remember: true, thread: threadId, revision: newer})
                verify(!!chat.tail)
            }
            notebook.document.id = beta
            compare(chat.documentId(), beta)
            switch (row.tag) {
            case "submit": chat.send(); break
            case "health": health(flags); break
            case "reply": case "hidden": post.reply(200, {reply: "Stale"}); break
            case "poll": post.responseText += '{"delta":"Stale"}\n'; break
            case "delta":
                post.status = 200
                post.readyState = XMLHttpRequest.LOADING
                post.responseText = '{"delta":"Stale"}\n'
                post.onreadystatechange()
                break
            }
            tryVerify(() => chat.staleDocument, 1200)
            verify(!chat.busy && !chat.tail && !chat.partial && !chat.messages.length && !chat.draft && !saved.available)
            verify(!chat.sent.length, "Do not submit or load a different book on the old action")
            chat.opened = false
            chat.opened = true
            health(threads)
            loadThread([], beta)
            const next = send("Fresh", threads)
            compare(JSON.parse(next.body).messages, [{role: "user", text: "Fresh"}])
            next.reply(502, {error: "Done"})
        }

        function test_sameNormalizedOwner() {
            health(threads)
            loadThread(pair)
            notebook.document.id = "{" + alpha + "}"
            const next = send("Fresh", threads)
            compare(JSON.parse(next.body).messages, pair.concat([{role: "user", text: "Fresh"}]))
            next.reply(502, {error: "Done"})
        }

        function test_replacedOwner() {
            health(threads)
            loadThread(pair)
            const old = send("Pending", threads)
            // Model an independently completed refresh of this same document.
            saved.activate(session, alpha, true)
            threaded("load").reply(200, {remember: true, revision: newer, thread: "", messages: []})
            old.reply(200, {reply: "Stale reply"})
            verify(!chat.messages.length && !chat.sent.length && !saved.thread)
            compare(chat.draft, "Pending")
            verify(!!chat.errorText)
        }

        function test_browseKeepsSelection() {
            health({historyThreads: true, documentActions: true, layout: {dock: "bottom", side: 0, bottom: 0}})
            loadThread(pair)
            tap("circle")
            mouseDrag(control("selectionSurface"), 120, 100, 110, 80)
            tap("documentAccess")
            tap("selectionImages")
            tap("accessDone")
            tap("historyButton")
            const pending = take("/v1/history")
            tap("historyBack")
            verify(pending.aborted && chat.needsSelection && control("selectionImages").selected)
            saved.activate(session, alpha, true)
            loadThread(pair) // No-op refresh, same thread and revision.
            tap("newChat") // No text, but the pending selection counts as a draft.
            tap("historyCancel")
            verify(control("selectionBox").visible && control("selectionImages").selected)
            tap("newChat")
            tap("historyConfirm")
            threaded("new").reply(200, {remember: true, revision: newer, thread: ""})
            verify(!chat.needsSelection && !control("selectionImages").selected && !chat.messages.length)
        }

        function test_refreshWithDraft() {
            health(threads)
            loadThread(pair)
            chat.draft = "Review me"
            chat.opened = false
            chat.opened = true
            health(threads)
            threaded("load").reply(200, {remember: true, revision: newer, thread: "", messages: []})
            verify(!chat.messages.length && chat.reviewDraft && !saved.thread && !chat.sent.length)
            compare(chat.draft, "Review me")
        }

        function test_continueRequiresConfirmation() {
            health(threads)
            loadThread(pair)
            const post = send("First draft", threads)
            chat.draft = "Second draft"
            post.reply(502, {error: "Try again"})
            compare(chat.otherDraft.text, "First draft")
            chat.attachView = true
            tap("historyButton")
            const selected = "d".repeat(32), ref = "e".repeat(32)
            take("/v1/history").reply(200, {items: [{document: ref, title: "Same title", current: true,
                thread: selected, revision: revision, preview: "Local title", updated: 1, page: 2, active: false}],
                more: false, partial: false})
            tryVerify(() => !!control("historyList").itemAtIndex(0))
            mouseClick(control("historyList").itemAtIndex(0))
            const rows = [{role: "user", text: "Another question"}, {role: "assistant", text: "Answer"}]
            take("/v1/history").reply(200, {document: ref, current: true, thread: selected, revision: revision, messages: rows})
            tap("historyContinue")
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            tap("historyCancel")
            verify(chat.attachView && !chat.sent.length && !chat.canSend)
            compare(chat.draft, "Second draft")
            compare(chat.otherDraft.text, "First draft")
            compare(chat.messages, pair)
            tap("historyContinue")
            tap("historyConfirm")
            const resume = threaded("resume", {thread: selected})
            verify(!chat.canEdit && !!chat.otherDraft)
            resume.reply(200, {remember: true, thread: selected, revision: newer, messages: rows})
            verify(!chat.otherDraft && !chat.attachView && !chat.draft && !chat.sent.length)
            compare(chat.messages, rows)
            const next = send("Follow-up", threads)
            compare(JSON.parse(next.body).messages, rows.concat([{role: "user", text: "Follow-up"}]))
            verify(!next.body.includes(selected) && !next.body.includes(ref) && !next.body.includes("Local title"))
            next.reply(502, {error: "Done"})
        }

        function test_threadOff() {
            health(threads)
            loadThread(pair)
            chat.draft = "Unsent"
            tap("historyButton")
            take("/v1/history").reply(200, {items: [], more: false, partial: false})
            tap("historySettings")
            tap("historyToggle")
            tap("historyConfirm")
            const off = threaded("disable")
            verify(!chat.messages.length && !chat.canSend)
            off.reply(200, {remember: false, revision: newer, thread: ""})
            compare(chat.draft, "Unsent")
            const post = send("Local", threads)
            compare(JSON.parse(post.body).messages, [{role: "user", text: "Local"}])
            post.reply(200, {reply: "Unsaved"})
            verify(!saved.remember && !chat.sent.length)
            tap("newChat")
            tap("historyConfirm")
            verify(!chat.sent.length && !chat.messages.length && !saved.remember)
        }

        function test_noProtocolFallback() {
            health(threads)
            loadThread(pair)
            chat.draft = "Keep"
            chat.send()
            health() // The same session must not reinterpret an active thread as a v1 chat.
            verify(chat.changed && !chat.canSend && !chat.sent.length)
            compare(chat.draft, "Keep")
            compare(chat.messages, pair)
            tap("newChat")
            verify(!chat.sent.length, "A stale thread must never issue a legacy clear")
        }

        function test_payloadAndWindow() {
            health()
            const rows = []
            for (let i = 0; i < 20; i++) {
                rows.push({role: "user", text: "Q" + i, includedView: true, documents: {id: alpha}})
                rows.push({role: "assistant", text: "A" + i, sources: ["LOCAL_ONLY"]})
            }
            rows[38].ink = {width: 1440, height: 720, strokes: [[[12, 14], [51, 62]]], hidden: "LOCAL_ONLY"}
            load(rows)
            compare(chat.messages.length, 40)
            verify(!JSON.stringify(chat.messages).includes("LOCAL_ONLY"))
            compare(chat.messages[38].ink.strokes[0][1], [51, 62])
            compare(control("historyButton").text, "Chats")
            compare(control("historyStatusLabel").text, "History on (unencrypted)")
            chat.mode = "ink"
            const pad = control("inkSurface")
            pad.addPoint(Qt.point(4, 8), true)
            const question = {role: "user", text: "", ink: pad.snapshot()}
            const post = send("")
            const body = JSON.parse(post.body)
            compare(body.messages.length, 11)
            compare(body.messages[0].text, "Q15")
            compare(body.messages[10], question)
            verify(!post.body.includes("LOCAL_ONLY") && !post.body.includes("includedView"))
            const answer = {role: "assistant", text: "## Answer\n**Stored**"}
            post.reply(200, {reply: answer.text, sources: ["LOCAL_ONLY"]})
            const save = history("append", {messages: [question, answer]})
            verify(!save.body.includes("LOCAL_ONLY") && !save.body.includes("Same title"))
            compare(chat.messages.length, 40)
            compare(chat.messages[0].text, "Q1")
            save.reply(200, {revision: newer, remember: true})
            const next = send("Again")
            compare(JSON.parse(next.body).messages[9], answer)
            verify(!next.body.includes("LOCAL_ONLY"))
            next.reply(502, {error: "Failure"}) // Never persist a failed turn.
        }

        function test_hideAndSwitch() {
            health()
            load(pair)
            chat.draft = "Do not persist"
            control("inkSurface").addPoint(Qt.point(5, 5), true)
            notebook.page = 1
            book("{" + alpha + "}")
            verify(chat.hasInk && chat.draft && !chat.sent.length)
            chat.opened = false
            chat.opened = true
            health()
            load(pair)
            verify(chat.hasInk && chat.draft && chat.messages.length === 2)
            chat.opened = false
            book(beta)
            verify(!chat.draft && !chat.hasInk && !chat.messages.length && !chat.sent.length)
            chat.opened = true
            health()
            load([], beta)
            chat.draft = "Beta draft"
            book(alpha)
            verify(!chat.draft && !chat.canSend)
            load(pair)
            compare(chat.messages, pair)
        }

        function test_streamSwitch() {
            health()
            load(pair)
            const post = send("Pending", {streaming: true, requestId: newer})
            post.status = 200
            post.readyState = XMLHttpRequest.LOADING
            post.responseText = '{"delta":"Private"}\n'
            tryCompare(chat, "partial", "Private")
            chat.draft = "Next draft"
            chat.opened = false
            chat.opened = true
            health()
            verify(!chat.sent.length && chat.request === post && chat.draft === "Next draft")
            book(beta)
            verify(post.aborted && !chat.turn && !chat.partial && !chat.draft && !chat.messages.length)
            compare(JSON.parse(take("/v1/chat/cancel").body), {session: session, requestId: newer})
            load([], beta)
            post.reply(200, '{"reply":"Stale"}\n')
            verify(!chat.messages.length && !chat.sent.length)
            send("Another").reply(200, {reply: "Reply"})
            const betaSave = take("/v1/history")
            verify(!betaSave.body.includes("Private") && !betaSave.body.includes("Pending"))
            betaSave.reply(200, {remember: true, revision: newer})
        }

        function test_staleAck_data() { return ["load", "append", "clear", "disable"].map(tag => ({tag: tag})) }
        function test_staleAck(row) {
            health()
            if (row.tag !== "load") load(pair)
            if (row.tag === "append") send("Question").reply(200, {reply: "**Answer**"})
            if (row.tag === "clear") { tap("newChat"); tap("historyConfirm") }
            if (row.tag === "disable") { tap("historyButton"); tap("historyToggle"); tap("historyConfirm") }
            const old = history(row.tag, row.tag === "append" ? {messages: pair} : {})
            book(beta)
            load([], beta)
            book(alpha)
            load([], alpha, newer)
            chat.draft = "Current"
            old.reply(200, {revision: revision, remember: row.tag !== "disable", messages: pair})
            verify(old.aborted && !chat.messages.length && !saved.error)
            compare(saved.revision, newer)
            verify(saved.remember && chat.draft === "Current")
        }

        function test_staleContact_data() { return [{tag: "enable"}, {tag: "clear"}, {tag: "reopen"}] }
        function test_staleContact(row) {
            const enable = row.tag === "enable"
            health()
            load(enable ? [] : pair, alpha, revision, !enable)
            tap(enable ? "historyButton" : "newChat")
            const button = control(enable ? "historyToggle" : "historyConfirm")
            waitForRendering(chat, 70)
            const finger = touchEvent(button)
            finger.press(0).commit()
            verify(button.pressed)
            if (row.tag === "reopen") tap("historyCancel")
            else {
                book(beta)
                load(enable ? [] : pair, beta, newer, !enable)
            }
            tap(enable ? "historyButton" : "newChat")
            finger.release(0).commit()
            verify(saved.editing && !saved.pending && !chat.sent.length)
            compare(chat.messages, enable ? [] : pair)
        }

        function test_newChatAndProfileLock() {
            health()
            load(pair)
            chat.draft = "Draft"
            tap("newChat")
            verify(saved.editing && !control("newChat").visible && !chat.canSend)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            tap("historyCancel")
            verify(chat.draft && !chat.sent.length && chat.messages.length === 2)
            tap("newChat")
            tap("historyConfirm")
            const clear = history("clear")
            verify(!chat.messages.length && !chat.draft, "Remove local context immediately on explicit confirmation")
            clear.reply(200, {remember: true, revision: newer})
            verify(!chat.messages.length && !chat.draft && !saved.editing && saved.remember)
            chat.draft = "Old account"
            chat.opened = false
            chat.opened = true
            const change = {session: "b".repeat(32), provider: "chatgpt"}
            health(change)
            verify(chat.changed && !saved.available && !chat.canSend)
            tap("newChat")
            tap("newChat")
            health(change)
            history("load", {}, alpha, change.session).reply(200, {remember: true, revision: revision, messages: pair})
            verify(!chat.changed && !chat.draft && chat.messages.length === 2)
        }

        function test_independentOff() {
            health()
            load(pair)
            chat.draft = "Keep draft"
            tap("documentAccess")
            tap("savedText")
            tap("accessDone")
            verify(saved.remember && !control("savedText").selected)
            tap("historyButton")
            tap("historyToggle")
            verify(!chat.sent.length && control("historyConfirm").visible)
            tap("historyConfirm")
            history("disable").reply(200, {remember: false, revision: newer})
            verify(!chat.messages.length && chat.draft && !saved.remember && !saved.editing)
            const off = send("Unsaved")
            verify(!JSON.parse(off.body).documents)
            off.reply(200, {reply: "Temporary"})
            verify(!chat.sent.length && chat.messages.length === 2)
            tap("historyButton")
            tap("historyToggle")
            history("enable").reply(200, {remember: true, revision: revision})
            send("Question").reply(200, {reply: "**Answer**"})
            history("append", {messages: pair}).reply(200, {remember: true, revision: newer})
        }

        function test_ambiguousDelete_data() { return ["disable", "clear"].map(tag => ({tag: tag})) }
        function test_ambiguousDelete(row) {
            health()
            load(pair)
            chat.draft = "Unsent"
            if (row.tag === "disable") {
                tap("historyButton")
                tap("historyToggle")
            } else tap("newChat")
            tap("historyConfirm")
            const deletion = history(row.tag)
            verify(!chat.messages.length && !chat.canSend)
            compare(chat.draft, row.tag === "disable" ? "Unsent" : "")
            deletion.reply(0, null)
            verify(!!saved.error && !saved.unsaved)
            tap("historyBack")
            const next = send("Fresh")
            compare(JSON.parse(next.body).messages, [{role: "user", text: "Fresh"}])
            next.reply(200, {reply: "Unsaved"})
            verify(!chat.sent.length && !!saved.error)
        }

        function test_interruptedInitialLoad() {
            health()
            const stale = history("load")
            chat.opened = false
            chat.opened = true
            take("/health").reply(0, null)
            verify(stale.aborted && !saved.available)
            chat.draft = "Offline draft"
            chat.send()
            health()
            stale.reply(200, {revision: revision, remember: true, messages: pair})
            verify(saved.pending && !chat.messages.length && !chat.request)
            load([], alpha, newer)
            verify(chat.reviewDraft && chat.canSend && chat.draft === "Offline draft" && !chat.sent.length)
            send("Question").reply(200, {reply: "**Answer**"})
            history("append", {messages: pair}).reply(200, {revision: revision, remember: true})
        }

        function test_storageFailure() {
            health()
            load()
            send("Question").reply(200, {reply: "**Answer**"})
            history("append", {messages: pair}).reply(507, {error: "PRIVATE"})
            verify(saved.error && !saved.error.includes("PRIVATE") && chat.messages.length === 2)
            chat.draft = "Next"
            verify(chat.canSend)
            tap("historyButton")
            tap("historyRetry")
            history("append", {messages: pair}).reply(410, {})
            verify(!saved.unsaved && !saved.revision && !!saved.error)
            tap("historyRetry")
            tap("historyConfirm")
            load([], alpha, newer)
            verify(!chat.messages.length && !saved.editing && chat.draft === "Next")
            chat.opened = false
            chat.opened = true
            health()
            history("load").reply(503, {})
            verify(chat.canSend && !!saved.error)
            send("Temporary").reply(200, {reply: "Unsaved"})
            verify(!chat.sent.length && chat.messages.length === 2)
            tap("newChat")
            compare(control("historyConfirm").text, "Clear panel only")
            tap("historyConfirm")
            verify(!chat.messages.length && !chat.draft && !!saved.error)
        }

        function test_unsupportedAndUnsaved() {
            health({history: false})
            verify(!control("historyButton").visible && !chat.sent.length)
            chat.messages = pair
            chat.draft = "Private"
            book("unsaved")
            verify(!chat.messages.length && !chat.draft)
            chat.draft = "First unsaved"
            book("unsaved")
            verify(!chat.draft && !chat.sent.length)
            chat.opened = false
            chat.opened = true
            health()
            verify(!saved.available && !chat.sent.length && !control("historyButton").enabled)
            book(beta)
            load([], beta)
        }

        function test_minimumLayout_data() {
            return [{tag:"wide", w:1872, h:1404}, {tag:"pro", w:1620, h:2160},
                    {tag:"move", w:954, h:1696}, {tag:"compact", w:480, h:720}]
        }
        function test_minimumLayout(row) {
            host.width = row.w
            host.height = row.h
            control("chatPanel").widthRatio = 0.1
            health({provider: "chatgpt"})
            load(pair)
            const label = control("providerStatus"), button = control("historyButton")
            waitForRendering(chat, 75)
            verify(label.mapToItem(button, label.width, 0).x < 0 && label.contentWidth <= label.width + 1,
                   "Provider and Chats must not overlap")
            verify(button.mapToItem(control("menuButton"), button.width, 0).x <= 0)
            tap("menuButton")
            verify(control("manageUsage").visible)
            tap("sheetBack")
            tap("historyButton")
            tap("historyToggle")
            tap("historyCancel")
            tap("historyBack")
        }
    }
}
