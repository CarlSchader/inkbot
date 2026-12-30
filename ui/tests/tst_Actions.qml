// Real panel, synthetic paper and scripted local replies. Never open a socket.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 1720
    height: 1900
    Item {
        id: host
        readonly property bool rmAllowQtGrab: true
        readonly property var rmSceneView: paper
        Item {
            id: paper
            anchors.fill: parent
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            property int page: 0
            property var document
            property var ids
            property int jumps: 0
            function viewToScene(p) { return Qt.point(p.x - 702, p.y) }
            function goToPageId(key) { ++jumps; page = ids.indexOf(key) }
        }
    }
    Component {
        id: panel
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.url = url },
                    setRequestHeader: function(name, value) {
                        xhr[name] = xhr[name] === undefined ? value : xhr[name] + ", " + value
                    },
                    send: function(body) { xhr.body = body; sent.push(xhr) },
                    abort: function() { xhr.aborted = true },
                    reply: function(result, status = 200) {
                        xhr.status = status
                        xhr.responseText = (xhr.responseText || "") + JSON.stringify(result) + "\n"
                        xhr.readyState = XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }
    TestCase {
        name: "Actions"
        when: windowShown
        property var chat
        property var page
        property var access
        readonly property string book: "11111111-1111-4111-8111-111111111111"
        readonly property string first: "22222222-2222-4222-8222-222222222222"
        readonly property string second: "33333333-3333-4333-8333-333333333333"
        readonly property string session: "a".repeat(32)
        readonly property var citation: ({reply: "p. 2", sources: ["Book · p. 2", "Other"], sourcePages: [1, 0]})

        function init() {
            host.width = 1404
            host.height = 1872
            paper.page = paper.jumps = 0
            paper.ids = [first, second]
            paper.document = {visibleName: "Notes", id: book, pageCount: 2, idForPage: i => paper.ids[i]}
            chat = createTemporaryObject(panel, host)
            page = chat.children.find(c => c instanceof PageContext)
            access = control("historyPanel").parent
            chat.opened = true
        }
        function cleanup() {
            chat.opened = false
            compare(chat.sent.length, 0, "Unexpected request")
        }
        function take(path) {
            const xhr = chat.sent.shift()
            verify(!!xhr, "Missing " + path)
            compare(xhr.url, "http://127.0.0.1:47831" + path)
            if (path === "/v1/chat") {
                const body = JSON.parse(xhr.body)
                const webTurn = body.webSearch === true
                compare(xhr["X-InkBot-Web-Status"], webTurn ? "1" : undefined)
                compare(body.webEngine, webTurn ? "exa" : undefined)
            } else {
                compare(xhr["X-InkBot-Web-Status"], undefined)
            }
            return xhr
        }
        function webFlags(mode) {
            if (mode === true || mode === "on") return {webEngine: "exa", webSearch: true, webPending: false}
            if (mode === false || mode === "off") return {webEngine: "exa", webSearch: false, webPending: false}
            if (mode === "pending") return {webEngine: "exa", webSearch: false, webPending: true}
            return {}
        }
        function health(extra = {}) {
            const xhr = take("/health")
            compare(xhr["X-InkBot-Actions"], "1")
            compare(xhr["X-InkBot-Web"], "2")
            xhr.reply(Object.assign({ok: true, session: session, demo: false, provider: "custom",
                                     documents: true, documentActions: true}, extra))
        }
        function post(extra = {}) {
            verify(chat.canSend)
            chat.send()
            health(extra)
            return take("/v1/chat")
        }
        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function tap(name) {
            const item = control(name)
            if (item.sourceSheet && !chat.sheet) tap(item.sourceSheet + "Button")
            verify(item.visible && item.enabled, name)
            waitForRendering(chat, 30)
            const p = item.mapToItem(host, 0, 0)
            verify(p.x >= 0 && p.x + item.width <= host.width + 1 && p.y >= 0
                   && p.y + item.height <= host.height + 1, name + " off screen")
            mouseClick(item)
        }
        function hold(name) {
            const button = control(name)
            waitForRendering(chat, 50)
            const finger = touchEvent(button)
            finger.press(0).commit()
            verify(button.pressed, name)
            return finger
        }
        function selectBox() {
            tap("circle")
            verify(page.selecting && !chat.canSend && !control("attachView").enabled)
            const surface = control("selectionSurface")
            mousePress(surface, 30, 60)
            mouseMove(surface, 80, 120)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            mouseRelease(surface, 30, 60)
            compare(chat.sent.length, 0)
            verify(page.hasSelection && chat.needsSelection && !access.selectionImages && !chat.attachView)
        }
        function allowCrop() {
            tap("documentAccess")
            verify(!control("searchLibrary").enabled && !control("savedImages").enabled)
            tap("selectionImages")
            tap("accessDone")
            verify(access.selectionImages)
        }

        function test_contactAcrossBooks_data() {
            return ["savedText", "savedImages", "searchLibrary", "selectionImages", "webOn", "webOff"]
                .map(tag => ({tag: tag}))
        }
        function test_contactAcrossBooks(row) {
            const web = row.tag.startsWith("web")
            const allowed = row.tag === "webOff"
            health(webFlags(allowed))
            if (row.tag === "selectionImages") selectBox()
            tap(web ? "webButton" : "documentAccess")
            if (row.tag === "savedText") tap("savedText") // Begin with access off.
            const finger = hold(web ? "webToggle" : row.tag)
            paper.document = {id: second, visibleName: "Notes", pageCount: 2, idForPage: i => paper.ids[i]}
            verify(!chat.web.editing && !access.editing)
            if (row.tag === "selectionImages") selectBox()
            tap(web ? "webButton" : "documentAccess") // Reopen the same control under the finger.
            finger.release(0).commit()
            verify(!chat.sent.length && !access.expanded && chat.web.allowed === allowed)
            compare(access.textEnabled, row.tag !== "savedText")
            if (!access.textEnabled) compare(access.summary, "Saved text off")
            tap(web ? "webBack" : "accessDone")
            chat.draft = "Fresh question"
            const request = post(webFlags(allowed))
            const docs = JSON.parse(request.body).documents
            if (access.textEnabled) verify(!docs.images && !docs.library)
            else verify(!docs)
            request.reply({reply: "Done"})
        }

        function test_heldPermission_data() {
            return ["done", "page", "library", "reverted", "disabled", "provider"].map(tag => ({tag: tag}))
        }
        function test_heldPermission(row) {
            health()
            tap("documentAccess")
            const finger = hold("savedImages")
            switch (row.tag) {
            case "done": tap("accessDone"); break
            case "page": paper.page = 1; break
            case "library": tap("searchLibrary"); break
            case "reverted": tap("searchLibrary"); tap("searchLibrary"); break
            case "disabled": tap("savedText"); tap("savedText"); break
            case "provider": chat.checkHealth(); health({session: "b".repeat(32)}); break
            }
            finger.release(0).commit()
            compare(access.library, row.tag === "library")
            verify(!access.images && !chat.sent.length)
        }

        function test_heldSend_data() {
            return ["stable", "page", "pageId", "edit", "view", "pageBack", "editBack", "close"].map(tag => ({tag: tag}))
        }
        function test_heldSend(row) {
            health()
            chat.draft = "Original"
            const finger = hold("send")
            switch (row.tag) {
            case "page": paper.page = 1; break
            case "pageId": paper.ids = [second, first]; break
            case "edit": keyClick(Qt.Key_Q); break
            case "view": tap("attachView"); break
            case "pageBack": paper.page = 1; paper.page = 0; break
            case "editBack": chat.draft = "Changed"; chat.draft = "Original"; break
            case "close": chat.opened = false; chat.opened = true; health(); break
            }
            finger.release(0).commit()
            if (row.tag === "stable") {
                health()
                take("/v1/chat").reply({reply: "OK"})
            } else {
                verify(chat.canSend && !chat.sent.length && !chat.preparing)
            }
        }

        function test_healthTarget_data() {
            return ["page", "pageId", "image"].map(tag => ({tag: tag}))
        }
        function test_healthTarget(row) {
            health()
            chat.draft = "Keep"
            if (row.tag === "image") {
                tap("documentAccess")
                tap("savedImages")
                tap("accessDone")
            }
            chat.send()
            if (row.tag === "page") paper.page = 1
            else paper.ids = [second, first]
            health()
            verify(!chat.sent.length && !access.expanded && !chat.busy)
            compare(chat.draft, "Keep")
        }

        function test_heldStop() {
            health()
            chat.draft = "One"
            const firstRequest = post()
            const finger = hold("stop")
            firstRequest.reply({reply: "Done"})
            chat.draft = "Two"
            const next = post()
            finger.release(0).commit()
            verify(!next.aborted && chat.request === next)
            next.reply({reply: "Done"})
        }

        function test_askOnce_data() { return [{tag: "text"}, {tag: "image"}] }
        function test_askOnce(row) {
            health()
            chat.draft = "Keep this"
            tap("attachView")
            tap("documentAccess")
            tap("searchLibrary")
            tap("savedImages")
            tap("accessDone")
            verify(access.images && access.library && chat.attachView)
            selectBox()
            verify(!access.expanded && !control("attachView").enabled)
            if (row.tag === "image") allowCrop()
            tap("quickActions")
            tap("quickExplain")
            verify(chat.draft.startsWith("Explain the selection") && chat.draft.endsWith("\n\nKeep this"))
            compare(chat.sent.length, 0)
            const xhr = post()
            const body = JSON.parse(xhr.body)
            compare(body.context.viewport, {x: -672, y: 60, width: 50, height: 60})
            compare(body.documents, {id: book, pageId: first, selection: true, sourcePages: true,
                                     library: false, images: row.tag === "image",
                                     region: {left: 30 / 1404, top: 60 / 1872, right: 80 / 1404, bottom: 120 / 1872},
                                     pageAspect: 1872 / 1404})
            verify(!body.pageImage && !body.messages[0].includedSelection && !access.expanded)
            verify(!chat.needsSelection && !page.hasSelection && chat.turn.user.includedSelection)
            xhr.reply(citation)
            chat.draft = "Next"
            const next = post()
            compare(JSON.parse(next.body).messages[0], body.messages[0])
            compare(JSON.parse(next.body).messages[1], {role: "assistant", text: citation.reply})
            verify(!JSON.parse(next.body).documents.selection && !JSON.parse(next.body).documents.images)
            next.reply({reply: "Done"})
        }

        function test_preflight_data() {
            return ["close", "book", "page", "resize", "text", "crop", "library", "view", "capability", "session"]
                .map(tag => ({tag: tag}))
        }
        function test_preflight(row) {
            health()
            chat.draft = "Private"
            selectBox()
            allowCrop()
            chat.send()
            const check = chat.sent[0]
            switch (row.tag) {
            case "close": chat.opened = false; break
            case "book": paper.document = {id: second, visibleName: "Notes", pageCount: 2}; break
            case "page": paper.page = 1; break
            case "resize": host.width -= 50; break
            case "text": access.textEnabled = false; break
            case "crop": access.selectionImages = false; break
            case "library": access.library = true; break
            case "view": chat.attachView = true; break
            }
            health({documentActions: row.tag !== "capability", session: row.tag === "session" ? "b".repeat(32) : session})
            verify(!chat.busy && !chat.canSend && !access.expanded && !page.hasSelection)
            if (row.tag === "close" || row.tag === "book") verify(check.aborted)
            if (row.tag === "close") { chat.opened = true; health() }
            compare(chat.draft, row.tag === "book" ? "" : "Private")
            chat.send()
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(chat.sent.length, 0, "No fallback or accidental Retry")
        }

        function test_cancelAndRetry() {
            health()
            chat.draft = "Read here"
            tap("circle")
            keyClick(Qt.Key_Escape)
            verify(!page.selecting && chat.canSend)
            selectBox()
            allowCrop()
            tap("documentAccess")
            keyClick(Qt.Key_Escape)
            verify(!access.selectionImages && page.hasSelection)
            allowCrop()
            post().reply({error: "Cannot read box"}, 400)
            verify(!chat.canSend && !page.hasSelection && !access.expanded && chat.needsSelection)
            compare(chat.draft, "Read here")
            selectBox()
            const retry = post()
            verify(JSON.parse(retry.body).documents.selection && !JSON.parse(retry.body).documents.images)
            chat.draft = "Later"
            chat.stop()
            verify(retry.aborted && !chat.needsSelection && chat.canSend)
            tap("swapDraft")
            verify(chat.needsSelection && !chat.canSend && !page.hasSelection)
            tap("clearSelection")
            verify(chat.canSend && !chat.needsSelection)
            const normal = post()
            verify(!JSON.parse(normal.body).documents.selection && !JSON.parse(normal.body).documents.images)
            normal.reply({reply: "Done"})
        }

        function test_draftAndPermissions() {
            health()
            tap("quickActions")
            tap("quickSummarize")
            verify(chat.draft.startsWith("Summarize this document"))
            tap("documentAccess")
            tap("savedText")
            tap("accessDone")
            tap("circle")
            verify(!page.selecting && !access.textEnabled && chat.actionNote.includes("Saved text"))
            chat.mode = "ink"
            const ink = control("inkSurface")
            mousePress(ink, 45, 30)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            verify(!control("toolsButton").enabled && !control("quickActions").enabled && !control("circle").enabled && !chat.canSend)
            mouseRelease(ink, 90, 30)
            const sketch = ink.snapshot()
            chat.draft = "Existing text"
            tap("quickActions")
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            tap("quickProofread")
            verify(chat.mode === "type" && chat.draft.startsWith("Proofread this text") && chat.draft.endsWith("Existing text"))
            compare(ink.snapshot(), sketch)
            compare(chat.sent.length, 0)
            const xhr = post()
            verify(!JSON.parse(xhr.body).documents && !!JSON.parse(xhr.body).messages[0].ink)
            xhr.reply({reply: "Done"})
        }

        function test_markerLocksWithoutFlashing() {
            health()
            chat.draft = "Question"
            post().reply(citation)
            paper.page = 1
            chat.mode = "ink"
            const pad = control("inkSurface")
            mouseClick(pad, 15, 15)
            tryVerify(() => !!findChild(chat, "sourcePage0"))
            const source = control("sourcePage0")
            const buttons = ["toolsButton", "sharingButton", "menuButton", "providerButton", "send", "typeMode"].map(control)
            const colors = buttons.map(b => b.color)
            for (let i = 0; i < 3; ++i) {
                mousePress(pad, 20, 30 + i)
                try {
                    verify(chat.penDown && buttons.every(b => !b.enabled))
                    compare(buttons.map(b => b.color), colors)
                    compare(control("sourcePage0"), source, "Do not reload navigation on each stroke")
                    source.activate(chat.messages[1])
                    for (const b of buttons) b.clicked() // Stale tap while disabled.
                    keyClick(Qt.Key_Return, Qt.ControlModifier)
                    verify(!paper.jumps && !chat.attachView && !access.choosing && !page.selecting)
                    verify(chat.mode === "ink" && !chat.sent.length)
                } finally {
                    mouseRelease(pad, 30, 30 + i)
                }
                verify(buttons.every(b => b.enabled))
                compare(control("sourcePage0"), source)
            }
        }

        function test_heldButton_data() {
            return ["send", "toolsButton", "sharingButton", "menuButton", "providerButton"].map(tag => ({tag: tag}))
        }
        function test_heldButton(row) {
            health(webFlags("on"))
            chat.mode = "ink"
            const pad = control("inkSurface")
            mouseClick(pad, 15, 15)
            waitForRendering(chat, 50)
            const button = control(row.tag)
            const finger = touchEvent(button)
            finger.press(0).commit()
            verify(button.pressed)
            mousePress(pad, 20, 20)
            verify(!button.enabled)
            mouseRelease(pad, 30, 30)
            verify(button.enabled)
            finger.release(0).commit()
            verify(chat.canSend && !chat.attachView && !chat.sent.length, "Stale tap must not fire after a stroke")
        }

        function test_interruptedCircle_data() {
            return ["page", "outside", "tiny", "resize"].map(tag => ({tag: tag}))
        }
        function test_interruptedCircle(row) {
            health()
            chat.draft = "Read here"
            tap("circle")
            const surface = control("selectionSurface")
            mousePress(surface, 30, 30)
            if (row.tag === "page") paper.page = 1
            if (row.tag === "resize") host.width -= 50
            if (row.tag === "outside") mouseMove(surface, surface.width + 40, 150)
            try {
                verify(chat.penDown && !chat.canSend && !control("send").enabled)
                keyClick(Qt.Key_Return, Qt.ControlModifier)
            } finally {
                mouseRelease(surface, 30, 30)
            }
            keyClick(Qt.Key_X) // Editing may clear a warning, but not the interlock.
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            verify(!chat.penDown && chat.needsSelection && !chat.canSend && !chat.sent.length)
            tap("clearSelection")
            verify(chat.canSend)
        }

        function test_promptCaret() {
            health({demo: true, provider: "demo"})
            tap("quickActions")
            tap("quickSummarize")
            keyClick(Qt.Key_Z)
            verify(chat.draft.startsWith("Summarize the text below") && chat.draft.endsWith("\n\nz"))
            verify(!chat.sent.length)
        }

        function test_sizeLimit() {
            health()
            const original = "🌿".repeat(1024)
            chat.draft = original
            tap("quickActions")
            tap("quickExplain")
            compare(chat.draft, original)
            verify(chat.canSend && chat.actionNote.includes("4,096"))
        }

        function test_translate_data() {
            return [{tag: "narrow", w: 480, h: 720}, {tag: "landscape", w: 1696, h: 954}]
        }
        function test_translate(row) {
            host.width = row.w
            host.height = row.h
            health({demo: true, provider: "demo"})
            tap("circle")
            verify(!page.selecting && !chat.documentsAvailable && !chat.documentActions)
            chat.draft = "Good morning"
            tap("quickActions")
            tap("quickTranslate")
            keyClick(Qt.Key_F)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            keyClick(Qt.Key_Escape)
            tap("quickBack")
            compare(chat.draft, "Good morning")
            tap("quickActions")
            tap("quickTranslate")
            const editor = control("languageEditor").item
            verify(!!editor)
            for (const letter of "french") mouseClick(findChild(editor, "key_" + letter))
            compare(editor.text, "french")
            tap("addTranslation")
            compare(chat.draft, "Translate this text into french.\n\nGood morning")
            verify(chat.canSend && !chat.documentsAvailable && !chat.sent.length)
        }

        function toggleWeb(enabled, expected = "off") {
            tap("webButton")
            verify(!chat.canSend && !control("send").visible)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            tap("webToggle")
            const xhr = take("/v1/web")
            compare(xhr["Content-Type"], "application/json")
            compare(JSON.parse(xhr.body), enabled
                ? {session: session, enabled: true, webEngine: "exa", expected: expected}
                : {session: session, enabled: false})
            verify(chat.busy && !chat.web.allowed && !control("webToggle").enabled)
            return xhr
        }

        function test_webOnly() {
            const opts = Object.assign({documents: false, streaming: true}, webFlags("on"))
            health(opts)
            tap("sharingButton")
            verify(!control("documentAccess").visible && control("webButton").visible)
            compare(control("webButton").text, "Web: On")
            tap("sheetBack")
            compare(control("webSummary").text, "Web: On")
            verify(control("webDisclosure").text.includes("Exa") && !control("webDisclosure").text.includes("DuckDuckGo"))
            chat.draft = "Question"
            const xhr = post(opts)
            const body = JSON.parse(xhr.body)
            verify(body.webSearch === true && body.webEngine === "exa" && !body.documents && !control("webButton").enabled)
            xhr.readyState = XMLHttpRequest.LOADING
            xhr.status = 200
            xhr.responseText = '{"reset":true}\n'
            xhr.onreadystatechange()
            compare(control("chatError").text, "Checking sources…")
            const label = "Web · 2026-01-02 · A result · test.invalid"
            xhr.reply({reply: "Answer", sources: [label]})
            compare(control("sourceLabels").text, "Sources\n" + label)
            verify(!findChild(chat, "sourcePage0"))
            chat.draft = "Next"
            toggleWeb(false).reply({enabled: false})
            compare(control("webButton").text, "Web: Off")
            const next = post(Object.assign({documents: false}, webFlags("off")))
            verify(!next.body.includes("webSearch") && !next.body.includes("webEngine") && !next.body.includes("test.invalid"))
            next.reply({reply: "Done", sources: ["Not negotiated"]})
            verify(!chat.messages[3].sources)
        }

        function test_webIndependent() {
            health(webFlags("on"))
            selectBox()
            allowCrop()
            chat.draft = "Keep this"
            toggleWeb(false).reply({enabled: false})
            verify(page.hasSelection && access.selectionImages && !chat.web.allowed)
            const xhr = post(webFlags("off"))
            const body = JSON.parse(xhr.body)
            verify(body.documents.selection && body.documents.images && !body.webSearch)
            xhr.reply({reply: "Done"})
            tap("documentAccess")
            tap("savedText")
            tap("accessDone")
            toggleWeb(true, "off").reply({enabled: true, webEngine: "exa"})
            chat.draft = "Again"
            const web = post(webFlags("on"))
            verify(JSON.parse(web.body).webSearch && JSON.parse(web.body).webEngine === "exa" && !JSON.parse(web.body).documents)
            web.reply({reply: "Done"})
        }

        function test_localMetadata() {
            const flags = Object.assign({history: true}, webFlags("on"))
            health(flags)
            take("/v1/history").reply({remember: true, revision: session, messages: []})
            selectBox()
            chat.draft = "Question"
            post(flags).reply(Object.assign({}, citation, {webStatus: "unavailable"}))
            const saved = take("/v1/history")
            const plain = [{role: "user", text: "Question"}, {role: "assistant", text: citation.reply}]
            compare(JSON.parse(saved.body).messages, plain)
            compare(chat.history.rows(chat.messages), plain, "Even untrusted saved rows cannot restore targets or web status")
            saved.reply({remember: true, revision: "b".repeat(32)})
        }

        function test_webUsageNotice_data() {
            const rows = []
            for (const status of ["unused", "rejected"]) {
                rows.push({tag: status, status: status, streaming: false})
                rows.push({tag: status + "-stream", status: status, streaming: true})
            }
            return rows
        }
        function test_webUsageNotice(row) {
            const flags = Object.assign({history: true, streaming: row.streaming}, webFlags("on"))
            health(flags)
            take("/v1/history").reply({remember: true, revision: session, messages: []})
            chat.draft = "Question"
            post(flags).reply({reply: "Plain reply", webStatus: row.status})
            compare(chat.messages[1].webStatus, row.status)
            const saved = take("/v1/history")
            const plain = [{role: "user", text: "Question"}, {role: "assistant", text: "Plain reply"}]
            compare(JSON.parse(saved.body).messages, plain)
            saved.reply({remember: true, revision: "b".repeat(32)})
            toggleWeb(false).reply({enabled: false})
            chat.draft = "Follow-up"
            const next = post(Object.assign({history: true, streaming: row.streaming}, webFlags("off")))
            compare(JSON.parse(next.body).messages.slice(0, 2), plain)
            next.reply({reply: "Not negotiated", webStatus: row.status})
            if (row.streaming) {
                compare(chat.errorText, chat.invalidReply)
                compare(chat.messages.length, 2)
            } else {
                // Legacy buffered replies ignore extra fields; never display them.
                compare(chat.messages[3], {role: "assistant", text: "Not negotiated"})
                take("/v1/history").reply({remember: true, revision: "c".repeat(32)})
            }
        }

        function test_webFailure_data() {
            return ["closed", "stale", "disk", "mismatch", "malformed", "extraOff"].map(tag => ({tag: tag}))
        }
        function test_webFailure(row) {
            health(webFlags("on"))
            chat.draft = "Private"
            const pending = toggleWeb(false)
            if (row.tag === "stale") {
                pending.reply({}, 409)
                verify(chat.changed && !chat.canSend && !chat.web.allowed && !chat.web.editing)
                return
            }
            if (row.tag === "closed") {
                chat.opened = false
                verify(pending.aborted)
                chat.opened = true
                health(webFlags("on"))
                pending.reply({enabled: true, webEngine: "exa"})
            } else {
                if (row.tag === "disk") pending.reply({error: "PRIVATE"}, 503)
                if (row.tag === "mismatch") pending.reply({enabled: true})
                if (row.tag === "malformed") pending.reply({enabled: "false"})
                if (row.tag === "extraOff") pending.reply({enabled: false, webEngine: "exa"})
                verify(control("webError").visible && !control("webError").text.includes("PRIVATE"))
                tap("webBack")
            }
            verify(chat.canSend && !chat.web.allowed && chat.web.unconfirmed)
            const nextFlags = webFlags(row.tag !== "disk")
            if (row.tag === "disk") {
                // Bridge latched Off on disk error; choiceState change blocks the first preflight.
                chat.send()
                health(nextFlags)
                verify(!chat.busy && !chat.sent.length && chat.errorText.includes("Web") && chat.web.choiceState === "off")
                compare(chat.draft, "Private")
            }
            const xhr = post(nextFlags)
            verify(!xhr.body.includes("webSearch") && !xhr.body.includes("webEngine"), "Old or failed preference cannot enable a search")
            xhr.reply({reply: "Done"})
            verify(chat.web.unconfirmed, "Session-only Off is not proof of persistence")
            toggleWeb(false).reply({enabled: false})
            verify(!chat.web.allowed && !chat.web.unconfirmed && chat.web.choiceState === "off")
        }

        function test_webFailedOn() {
            health(webFlags("off"))
            toggleWeb(true, "off").reply({enabled: true, webEngine: "exa", extra: "invalid"})
            verify(!chat.web.allowed && control("webError").text.includes("turning it on"))
            tap("webKeepOff")
            const save = take("/v1/web")
            compare(JSON.parse(save.body), {session: session, enabled: false})
            save.reply({enabled: false})
            verify(!chat.web.unconfirmed && !chat.web.allowed && chat.web.choiceState === "off")
            chat.opened = false
            chat.opened = true
            health(webFlags("on")) // A reset preference must not widen an existing panel.
            compare(control("webButton").text, "Web: Off")
            verify(!chat.web.allowed && chat.web.choiceState === "on")
            tap("webButton")
            verify(!control("webToggle").visible && control("webKeepOff").visible && control("webError").visible)
            compare(control("webKeepOff").text, "Save Off")
            tap("webKeepOff")
            const syncOff = take("/v1/web")
            compare(JSON.parse(syncOff.body), {session: session, enabled: false})
            syncOff.reply({enabled: false})
            verify(!chat.web.allowed && !chat.web.unconfirmed && chat.web.choiceState === "off")
            toggleWeb(true, "off").reply({enabled: true, webEngine: "exa"})
            verify(chat.web.allowed && chat.web.choiceState === "on")
        }

        function test_webStatus_data() {
            return [
                {tag: "json", web: true, streaming: false, status: "empty", expected: "No web results"},
                {tag: "stream", web: true, streaming: true, status: "unavailable", expected: "Web search unavailable"},
                {tag: "limited-json", web: true, streaming: false, status: "limited", expected: "Exa rate limit reached"},
                {tag: "limited-stream", web: true, streaming: true, status: "limited", expected: "Exa rate limit reached"},
                {tag: "denied-json", web: true, streaming: false, status: "denied", expected: "Exa access denied"},
                {tag: "denied-stream", web: true, streaming: true, status: "denied", expected: "Exa access denied"},
                {tag: "burst", web: true, streaming: true, status: "unavailable", expected: "Web search unavailable"},
                {tag: "mixed", web: true, streaming: true, status: "unavailable", expected: "Web search unavailable"},
                {tag: "off", web: false, streaming: true, status: "unavailable", reject: true},
                {tag: "limited-off-stream", web: false, streaming: true, status: "limited", reject: true},
                {tag: "denied-off-stream", web: false, streaming: true, status: "denied", reject: true},
                {tag: "limited-off-json", web: false, streaming: false, status: "limited", ignore: true},
                {tag: "denied-off-json", web: false, streaming: false, status: "denied", ignore: true},
                {tag: "extra", web: true, streaming: true, status: "unavailable", reject: true},
                {tag: "unknown", web: true, streaming: true, status: "<b>never</b>", reject: true}
            ]
        }
        function test_webStatus(row) {
            const opts = Object.assign({streaming: row.streaming}, webFlags(row.web))
            health(opts)
            chat.draft = "Search"
            const xhr = post(opts)
            const result = {reply: "An answer", webStatus: row.status}
            if (row.tag === "extra") result.private = "never"
            if (row.tag === "mixed") Object.assign(result, citation)
            if (row.tag === "burst") {
                xhr.responseText = '{"delta":"Chunk of this answer. "}\n'.repeat(12)
                result.reply = "Chunk of this answer. ".repeat(12).trim()
            }
            xhr.reply(result)
            if (row.reject) {
                compare(chat.errorText, chat.invalidReply)
                verify(!chat.messages.length && !chat.tail && chat.draft === "Search")
                return
            }
            if (row.ignore) {
                compare(chat.messages[1], {role: "assistant", text: "An answer"})
                verify(!findChild(chat, "webStatus"))
                return
            }
            compare(chat.messages[1].webStatus, result.webStatus)
            if (row.tag === "burst") {
                verify(!!chat.tail)
                compare(control("webStatus").text, row.expected)
                tryVerify(() => !chat.tail)
            }
            compare(control("webStatus").text, row.expected)
            toggleWeb(false).reply({enabled: false})
            compare(control("webStatus").text, row.expected)
            chat.draft = "Next"
            const next = post(webFlags("off"))
            verify(!next.body.includes("webStatus") && !next.body.includes("webSearch") && !next.body.includes("webEngine"))
            next.reply({reply: "OK"})
        }

        function test_webNegotiation_data() {
            return ["demo", "v1", "engine", "both", "plain", "type", "pendingType", "lost", "gained", "gainedPending"]
                .map(tag => ({tag: tag}))
        }
        function test_webNegotiation(row) {
            const flags = row.tag === "demo" ? Object.assign({demo: true, provider: "demo"}, webFlags("on")) :
                          row.tag === "v1" ? {webSearch: true} :
                          row.tag === "engine" ? {webEngine: "duckduckgo", webSearch: true, webPending: false} :
                          row.tag === "both" ? {webEngine: "exa", webSearch: true, webPending: true} :
                          row.tag === "plain" ? {documents: false} :
                          row.tag === "type" ? {webEngine: "exa", webSearch: "true", webPending: false} :
                          row.tag === "pendingType" ? {webEngine: "exa", webSearch: false, webPending: "true"} :
                          row.tag === "lost" ? webFlags("on") : {}
            health(flags)
            tap("sharingButton")
            compare(control("webButton").visible, row.tag === "lost")
            tap("sheetBack")
            chat.draft = "Question"
            if (row.tag === "lost" || row.tag === "gained" || row.tag === "gainedPending") {
                chat.send()
                health(row.tag === "gained" ? webFlags("on") : row.tag === "gainedPending" ? webFlags("pending") : {})
                verify(!chat.busy && !chat.sent.length && chat.errorText.includes("Web"))
                compare(chat.draft, "Question")
                return
            }
            const xhr = post(flags)
            verify(!xhr.body.includes("webSearch") && !xhr.body.includes("webEngine"))
            xhr.reply({reply: "Done"})
        }

        function test_webLayout_data() {
            return [{tag: "portrait", w: 1404, h: 1872}, {tag: "landscape", w: 1696, h: 954},
                    {tag: "small", w: 480, h: 720}, {tag: "wide", w: 800, h: 600}]
        }
        function test_webLayout(row) {
            host.width = row.w
            host.height = row.h
            health(Object.assign({provider: "chatgpt"}, webFlags("on")))
            chat.historySupported = true
            chat.showUsage = true
            chat.mode = "ink"
            chat.errorText = "A long error. ".repeat(16)
            const text = control("webDisclosure")
            const error = control("chatError")
            waitForRendering(chat, 50)
            verify(text.visible && text.contentWidth <= text.width + 1 && text.contentHeight <= text.height + 1,
                   "Disclosure must fit: " + text.contentWidth + "×" + text.contentHeight + " in " + text.width + "×" + text.height)
            verify(error.mapToItem(chat, 0, 0).y >= text.mapToItem(chat, 0, text.height).y)
            tap("webButton")
            tap("webBack")
        }

        function test_sources_data() {
            return ["stream", "json", "legacy", "length", "type", "labels", "delayed", "count", "reordered", "switch"]
                    .map(tag => ({tag: tag}))
        }
        function test_sources(row) {
            const flags = {streaming: row.tag === "stream", documentActions: row.tag === "legacy" ? undefined : true}
            health(flags)
            if (row.tag === "legacy") {
                tap("circle")
                verify(!page.selecting && !!chat.actionNote)
            }
            chat.draft = "Question"
            const xhr = post(flags)
            compare(JSON.parse(xhr.body).documents.sourcePages, flags.documentActions)
            const result = Object.assign({}, citation)
            if (row.tag === "length") result.sourcePages = [1]
            if (row.tag === "type") result.sourcePages = ["1", 0]
            if (row.tag === "labels") result.sources = ["", "Other"]
            paper.page = 1
            if (row.tag === "delayed") paper.ids = [second, first]
            if (row.tag === "count") paper.document = Object.assign({}, paper.document, {pageCount: 3})
            xhr.reply(result)
            const answer = chat.messages[1]
            compare(answer.text, citation.reply)
            if (["legacy", "length", "type", "labels", "delayed", "count"].includes(row.tag)) {
                verify(!answer.sourcePages && !findChild(chat, "sourcePage0"))
                return
            }
            verify(!findChild(chat, "sourcePage1"))
            if (row.tag === "switch") {
                paper.document = {id: second, visibleName: "Notes", pageCount: 2}
                chat.openSource(answer, 0)
                verify(!chat.messages.length && !paper.jumps)
                return
            }
            if (row.tag === "reordered") paper.ids = [second, first]
            tryVerify(() => !!findChild(chat, "sourcePage0"))
            tap("sourcePage0")
            compare(paper.jumps, row.tag === "reordered" ? 0 : 1)
            compare(paper.page, row.tag === "reordered" ? 1 : 0)
        }
    }
}
