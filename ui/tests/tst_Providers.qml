// Drive the real panel and wire format without a bridge, accounts or page data.
import QtQuick 2.15
import QtQuick.Window 2.15
import QtTest 1.3
import ".."

Item {
    width: 1620
    height: 2160
    Item {
        id: host
        readonly property bool rmAllowQtGrab: true
        property var rmSceneView: null
        Item {
            id: notebook
            anchors.fill: parent
            property var document
            property int page: 0
            function viewToScene(point) { return point }
        }
    }
    Component {
        id: panel
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.method = method; xhr.url = url },
                    setRequestHeader: function(name, value) { xhr[name] = value },
                    send: function(body) { xhr.body = body; sent.push(xhr) },
                    abort: function() { xhr.aborted = true },
                    chunk: function(text) {
                        xhr.status = 200
                        xhr.responseText = (xhr.responseText || "") + text
                        xhr.readyState = XMLHttpRequest.LOADING
                        xhr.onreadystatechange()
                    },
                    finish: function(result) {
                        xhr.reply(200, (xhr.responseText || "") + JSON.stringify(result) + "\n")
                    },
                    reply: function(status, result) {
                        xhr.status = status
                        xhr.responseText = typeof result === "string" ? result : JSON.stringify(result)
                        xhr.readyState = XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }
    TestCase {
        name: "Providers"
        when: windowShown
        property var chat
        readonly property var requests: chat ? chat.sent : []
        readonly property string first: "0123456789abcdef".repeat(2)
        readonly property string second: "b".repeat(32)
        readonly property string bookId: "9ae8261e-71de-41b7-92cb-e9d11c870d3d"
        readonly property string pageId: "2529b6bc-40ae-4988-aae3-c811a3a66f96"

        function init() {
            host.rmSceneView = null
            notebook.page = 0
            notebook.document = {id: "{" + bookId.toUpperCase() + "}", visibleName: "Synthetic book", pageCount: 2,
                                 idForPage: index => index === 0 ? "{" + pageId + "}" : null}
            host.width = 1404
            host.height = 1872
            chat = createTemporaryObject(panel, host)
            compare(requests.length, 0)
            chat.opened = true
            verify(chat.checking)
            compare(requests.length, 1)
        }
        function cleanup() { compare(requests.length, 0, "Unexpected request") }
        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function take(method) {
            const xhr = requests.shift()
            verify(!!xhr, "Missing " + method)
            compare(xhr.method, method)
            compare(xhr.url, "http://127.0.0.1:47831" + (method === "GET" ? "/health" : "/v1/chat"))
            if (method === "GET") compare(xhr.body, undefined)
            else compare(xhr["Content-Type"], "application/json")
            return xhr
        }
        function health(provider, session = first) {
            return {ok: true, demo: provider === "demo", provider: provider, session: session}
        }
        function ready(provider, session = first) {
            take("GET").reply(200, health(provider, session))
            verify(!chat.checking)
        }
        function draftWithInk(text) {
            chat.draft = text
            chat.mode = "ink"
            control("inkSurface").addPoint(Qt.point(5, 5), true)
            verify(chat.hasInk)
        }

        function tap(name) {
            const item = control(name)
            if (item.sourceSheet && !chat.sheet) tap(item.sourceSheet + "Button")
            waitForRendering(chat, 35)
            verify(item.enabled && item.visible, name)
            mouseClick(item)
        }
        function heading(row) {
            return row.tag === "chatgpt" ? "ChatGPT plan" : row.tag === "anthropic" ? "Claude API" : row.name
        }
        function test_labels_data() {
            return [
                {tag: "chatgpt", name: "ChatGPT", status: "Using ChatGPT plan", placeholder: "Message ChatGPT…"},
                {tag: "anthropic", name: "Claude", status: "Using Claude API", placeholder: "Message Claude…"},
                {tag: "openai", name: "OpenAI API", status: "Using OpenAI API", placeholder: "Message OpenAI API…"},
                {tag: "openrouter", name: "OpenRouter", status: "Using OpenRouter", placeholder: "Message OpenRouter…"},
                {tag: "custom", name: "Custom server", status: "Using custom server", placeholder: "Message Custom server…"},
                {tag: "demo", name: "Offline demo", status: "Offline demo · No live AI", placeholder: "Try the offline demo…"}
            ]
        }
        function test_labels(row) {
            ready(row.tag)
            compare(control("providerStatus").text, heading(row))
            compare(control("draftPlaceholder").text, row.placeholder)
            tap("providerButton")
            compare(control("providerDetail").text, row.status)
            tap("modelBack")
            tap("sharingButton")
            verify(!control("documentAccess").visible)
            tap("sheetBack")
            tap("menuButton")
            compare(control("manageUsage").visible, row.tag === "chatgpt")
            tap("sheetBack")
            chat.draft = "hello"
            mouseClick(control("send"))
            chat.send() // Never queue a second tap while verifying the provider.
            ready(row.tag)
            const post = take("POST")
            compare(JSON.parse(post.body), {session: first, messages: [{role: "user", text: "hello"}]})
            compare(control("chatError").text, "Waiting for " + row.name + "…")
            post.reply(200, {reply: "ok"})
            const label = control("assistantLabel")
            compare(label.text, row.name.toUpperCase())
            verify(label.implicitWidth <= label.parent.width + 1, "Speaker must fit even on a short reply")
        }

        function documentHealth(provider = "custom", capability = true) {
            const state = health(provider)
            state.documents = capability
            take("GET").reply(200, state)
        }

        function editAccess() {
            tap("documentAccess")
            verify(!control("send").visible && !chat.canSend)
            const first = control("savedText"), last = control("savedImages")
            tryVerify(() => last.visible && last.y > first.y)
        }

        function armBoth() {
            editAccess()
            mouseClick(control("searchLibrary"))
            mouseClick(control("savedImages"))
            verify(control("searchLibrary").selected && control("savedImages").selected)
            mouseClick(control("accessDone"))
            verify(control("documentAccess").selected)
        }

        function submit() {
            chat.send()
            documentHealth()
            return take("POST")
        }

        function test_documentDefaults() {
            host.rmSceneView = notebook
            documentHealth()
            chat.draft = "Question 1"
            const question = submit()
            const body = JSON.parse(question.body)
            compare(body.documents, {id: bookId, pageId: pageId, library: false, images: false})
            verify(!JSON.stringify(body.context).includes(bookId))
            const label = "My books / <b>Title</b> · p. 1"
            question.reply(200, {reply: "Answer", sources: [label]})
            const source = control("sourceLabels")
            compare(source.textFormat, Text.PlainText)
            verify(source.visible && source.text.includes(label))
            chat.draft = "Question 2"
            const next = submit()
            verify(!next.body.includes(label) && !next.body.includes("sources"))
            compare(JSON.parse(next.body).messages[1], {role: "assistant", text: "Answer"})
            next.reply(200, {reply: "ok"})
        }

        function test_documentPermissions() {
            host.rmSceneView = notebook
            documentHealth()
            chat.draft = "Question"
            editAccess()
            mouseClick(control("savedImages"))
            verify(control("savedImages").selected)
            mouseClick(control("searchLibrary"))
            verify(!control("savedImages").selected, "Broader scope needs a fresh image grant")
            mouseClick(control("savedImages"))
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(requests.length, 0, "Settings cannot submit the draft")
            mouseClick(control("accessDone"))
            const post = submit()
            compare(JSON.parse(post.body).documents, {id: bookId, pageId: pageId, library: true, images: true})
            post.reply(503, {error: "Failure"})
            verify(!control("documentAccess").selected)
            const retry = submit()
            compare(JSON.parse(retry.body).documents, {id: bookId, pageId: pageId, library: false, images: false})
            retry.reply(200, {reply: "ok"})
            armBoth()
            editAccess()
            mouseClick(control("savedText"))
            for (const key of ["searchLibrary", "savedImages"]) {
                verify(!control(key).selected && !control(key).enabled)
            }
            mouseClick(control("accessDone"))
            chat.draft = "No saved files"
            const off = submit()
            const body = JSON.parse(off.body)
            verify(!body.documents && body.context.page === 1)
            off.reply(200, {reply: "ok"})
            chat.newChat()
            documentHealth()
            verify(!control("savedText").selected, "New chat must not opt a user back in")
        }

        function test_independentGrants_data() {
            return ["searchLibrary", "savedImages"].map(tag => ({tag: tag}))
        }
        function test_independentGrants(row) {
            host.rmSceneView = notebook
            documentHealth()
            chat.draft = "Question"
            editAccess()
            mouseClick(control(row.tag))
            mouseClick(control("accessDone"))
            const post = submit()
            const grant = JSON.parse(post.body).documents
            compare(grant.library, row.tag === "searchLibrary")
            compare(grant.images, row.tag === "savedImages")
            post.reply(200, {reply: "ok"})
            verify(!control("documentAccess").selected)
        }
        function test_documentReset_data() {
            return ["close", "page", "book", "session", "unavailable", "cancel", "capture", "new", "send"]
                .map(tag => ({tag: tag}))
        }
        function test_documentReset(row) {
            host.rmSceneView = notebook
            documentHealth()
            chat.draft = "Private"
            armBoth()
            switch (row.tag) {
            case "close": chat.opened = false; chat.opened = true; documentHealth(); break
            case "page": notebook.page = 1; break
            case "book": {
                chat.send()
                const pending = take("GET")
                notebook.document = {id: pageId, visibleName: "Another book", pageCount: 1}
                pending.reply(200, health("custom"))
                verify(pending.aborted && !chat.busy)
                break
            }
            case "session": chat.send(); ready("openrouter", second); verify(chat.changed); break
            case "unavailable": chat.send(); documentHealth("custom", false); verify(!!chat.errorText); break
            case "cancel": editAccess(); keyClick(Qt.Key_Escape); break
            case "capture": {
                chat.attachView = true
                notebook.visible = false
                chat.send()
                documentHealth()
                notebook.visible = true
                verify(!chat.busy && !!chat.errorText)
                break
            }
            case "new": chat.newChat(); documentHealth(); break
            case "send": submit().reply(200, {reply: "ok"}); break
            }
            verify(!control("savedImages").selected && !control("searchLibrary").selected)
        }

        function test_accessLayout_data() {
            return [{tag: "move", w: 954, h: 1696}, {tag: "landscape", w: 1696, h: 954},
                    {tag: "compact", w: 480, h: 720}, {tag: "wide", w: 800, h: 600}]
        }
        function test_accessLayout(row) {
            host.width = row.w
            host.height = row.h
            host.rmSceneView = notebook
            documentHealth("chatgpt")
            tap("manageUsage")
            tap("sheetBack")
            armBoth()
            chat.mode = "ink"
            chat.errorText = "A long provider error. ".repeat(7)
            const warning = control("chatError")
            const summary = control("documentAccessSummary")
            verify(summary.contentWidth <= summary.width && summary.contentHeight <= summary.height)
            verify(warning.mapToItem(host, 0, 0).y >= summary.mapToItem(host, 0, summary.height).y,
                   "Access summary and provider error must not overlap")
            editAccess()
            const images = control("savedImages")
            verify(images.mapToItem(host, 0, images.height).y <= host.height)
        }

        function test_noActiveBook() {
            documentHealth()
            chat.draft = "Find a document"
            const firstPost = submit()
            verify(!JSON.parse(firstPost.body).documents)
            firstPost.reply(503, {error: "Failure"})
            armBoth()
            const post = submit()
            compare(JSON.parse(post.body).documents, {id: "", library: true, images: true})
            post.reply(200, {reply: "ok"})
        }

        function test_demoCannotReadFiles() {
            host.rmSceneView = notebook
            documentHealth("demo")
            tap("sharingButton")
            verify(!control("documentAccess").visible)
            tap("sheetBack")
            chat.draft = "hello"
            chat.send()
            documentHealth("demo")
            const post = take("POST")
            verify(!JSON.parse(post.body).documents)
            post.reply(200, {reply: "ok"})
        }

        function test_usage_data() { return [{tag: "portrait", w: 1404}, {tag: "paper-pro", w: 1620}] }
        function test_usage(row) {
            host.width = row.w
            host.height = row.w === 1404 ? 1872 : 2160
            ready("chatgpt")
            tryVerify(() => control("send").parent.x > 0 && control("key_w").x > 0)
            const button = control("manageUsage")
            const url = control("usageUrl")
            const controls = ["closeChat", "menuButton", "sharingButton", "send", "inkMode", "key_q"]
            const positions = () => controls.map(key => control(key).mapToItem(host, 0, 0))
            const before = positions()
            tap("menuButton")
            waitForRendering(chat, 40)
            compare(button.text, "Manage usage")
            verify(!url.visible)
            touchEvent(button).press(0).commit().release(0).commit()
            verify(url.visible && url.contentWidth <= url.width)
            compare(url.text, "https://chatgpt.com/settings/usage")
            compare(url.textFormat, Text.PlainText)
            mouseClick(button)
            verify(!url.visible)
            tap("sheetBack")
            compare(positions(), before)
            chat.draft = "hello"
            chat.send()
            ready("chatgpt")
            take("POST").reply(429, {error: "ChatGPT usage limit reached. Manage usage: https://example.invalid"})
            compare(control("chatError").text, "ChatGPT usage limit reached. See Menu › Manage usage.")
            tap("menuButton")
            verify(url.visible && button.visible)
            compare(url.text, "https://chatgpt.com/settings/usage")
            tap("sheetBack")
            compare(positions(), before)
            compare(chat.draft, "hello")
        }

        function test_invalidHealth_data() {
            return [
                {tag: "legacy", info: {ok: true, demo: false}},
                {tag: "malformed", info: "invalid"},
                {tag: "unknown", info: health("<b>ChatGPT</b>")},
                {tag: "not-ready", info: {ok: false, demo: false, provider: "chatgpt", session: first}},
                {tag: "mismatch", info: {ok: true, demo: true, provider: "anthropic", session: first}},
                {tag: "bad-session", info: health("demo", first.toUpperCase())},
                {tag: "bad-request-id", info: Object.assign(health("custom"), {requestId: "bad"})}
            ]
        }
        function test_invalidHealth(row) {
            take("GET").reply(200, row.info)
            compare(control("providerStatus").text, "InkBot bridge unavailable")
            verify(!control("manageUsage").visible)
            chat.draft = "private"
            chat.send()
            take("GET").reply(200, row.info)
            verify(!chat.busy && chat.errorText && !chat.session && !chat.provider)
            compare(chat.draft, "private")
        }

        function test_retry_data() { return test_labels_data() }
        function test_retry(row) {
            take("GET").reply(0, "")
            draftWithInk("private")
            chat.send()
            take("GET").reply(0, "")
            compare(control("send").text, "Retry")
            mouseClick(control("send"))
            ready(row.tag)
            compare(control("providerStatus").text, heading(row))
            if (row.tag !== "demo") {
                compare(requests.length, 0, "Retry must not silently send to a live service")
                verify(!chat.busy && chat.hasInk && control("chatError").text.includes(row.name))
                compare(control("send").text, "Send")
                keyClick(Qt.Key_Return, Qt.ControlModifier)
                ready(row.tag)
            }
            const post = take("POST")
            const body = JSON.parse(post.body)
            compare(body.session, first)
            compare(body.messages[0].text, "private")
            compare(body.messages[0].ink.strokes.length, 1)
            post.reply(200, {reply: "ok"})
        }

        function test_reopenOfflineDraft() {
            take("GET").reply(0, "")
            draftWithInk("private")
            chat.opened = false
            chat.opened = true
            ready("chatgpt")
            verify(chat.hasInk && chat.canSend)
            compare(control("providerStatus").text, "ChatGPT plan")
            verify(control("chatError").text.includes("Review your draft"))
        }

        function test_changed_data() {
            return [
                {tag: "reopen", old: "demo", next: "chatgpt", session: second},
                {tag: "outage", old: "anthropic", next: "demo", session: second},
                {tag: "provider-only", old: "anthropic", next: "chatgpt", session: first},
                {tag: "restart", old: "chatgpt", next: "chatgpt", session: second},
                {tag: "409", old: "chatgpt", next: "demo", session: second}
            ]
        }
        function test_changed(row) {
            ready(row.old)
            draftWithInk("old message")
            chat.send()
            ready(row.old)
            take("POST").reply(200, {reply: "old answer"})
            draftWithInk("old draft")
            if (row.tag === "outage") {
                chat.send()
                take("GET").reply(0, "")
                compare(control("send").text, "Retry")
            }
            if (row.tag === "reopen") {
                chat.opened = false
                chat.opened = true
            } else {
                chat.attachView = row.tag !== "409"
                chat.send()
            }
            if (row.tag === "409") {
                ready(row.old)
                take("POST").reply(409, {error: "InkBot changed. Reopen the panel and start a new chat."})
            } else ready(row.next, row.session)
            verify(!chat.canSend && !chat.busy && !chat.attachView)
            verify(control("chatError").text.includes("new chat"))
            compare(chat.provider, row.old, "Never relabel an earlier conversation")
            chat.opened = false
            chat.opened = true
            ready(row.next, row.session)
            chat.send()
            tap("newChat")
            compare(requests.length, 0)
            verify(chat.hasInk && chat.draft && chat.messages.length === 2)
            tap("newChat")
            ready(row.next, row.session)
            verify(!chat.hasInk && !chat.draft && !chat.messages.length && !chat.attachView)
            chat.draft = "fresh"
            chat.send()
            ready(row.next, row.session)
            const post = take("POST")
            compare(JSON.parse(post.body), {session: row.session, messages: [{role: "user", text: "fresh"}]})
            post.reply(200, {reply: "ok"})
        }

        function streamHealth(provider = "custom") {
            const info = health(provider)
            info.streaming = true
            info.documents = true
            take("GET").reply(200, info)
        }

        function stream() {
            chat.send()
            streamHealth(chat.provider)
            const post = take("POST")
            verify(JSON.parse(post.body).stream === true)
            verify(chat.busy && !chat.canSend && !control("send").visible && control("stop").visible)
            compare(chat.mode, "read")
            compare(chat.draft, "")
            waitForRendering(chat, 250) // Allow action targets to polish before the next click.
            return post
        }

        function test_stream() {
            host.rmSceneView = notebook
            streamHealth()
            chat.draft = "Question"
            armBoth()
            const post = stream()
            verify(JSON.parse(post.body).documents.library && !control("documentAccess").selected)
            compare(control("userMessage").text, "Question")
            compare(chat.messages.length, 0)
            const bubble = control("liveReply")
            compare(bubble.textFormat, Text.PlainText)
            post.chunk('{"delta":"<b>🌿"}\n{"delta":"part')
            tryCompare(bubble, "text", "<b>🌿")
            // No second readyStateChanged notification: the timer must drain it.
            post.responseText += 'ial</b>"}\n'
            tryCompare(bubble, "text", "<b>🌿partial</b>")
            compare(control("liveReply"), bubble, "Do not rebuild delegates on each chunk")
            mouseClick(control("closeChat"))
            post.chunk('{"reset":true}\n')
            tryVerify(() => chat.readingDocuments && !chat.partial)
            verify(!chat.opened && !post.aborted)
            mouseClick(control("chatTab"))
            streamHealth()
            compare(control("chatError").text, "Reading documents…")
            post.chunk('{"delta":"Actual"}\n')
            tryCompare(bubble, "text", "Actual")
            post.finish({reply: "Actual reply", sources: ["Credit", "", 9]})
            compare(chat.messages.length, 2)
            compare(chat.messages[1].text, "Actual reply")
            compare(control("sourceLabels").text, "Sources\nCredit")
            chat.draft = "Again"
            const next = stream()
            compare(JSON.parse(next.body).messages[1], {role: "assistant", text: "Actual reply"})
            verify(!next.body.includes("Credit") && !next.body.includes("partial"))
            verify(!JSON.parse(next.body).documents.library)
            next.finish({reply: "Done"})
        }

        function test_firstDeltaAfterDocumentRead() {
            host.rmSceneView = notebook
            streamHealth("chatgpt")
            draftWithInk("")
            const post = stream()
            const bubble = control("liveReply")
            post.chunk('{"reset":true}\n')
            tryVerify(() => chat.readingDocuments)
            // The last tool round may finish before the next polling tick.
            post.chunk('{"delta":"First words"}\n{"delta":" from th')
            compare(bubble.text, "First words")
            verify(!chat.readingDocuments && chat.busy && !chat.messages.length)
            post.responseText += 'e page"}\n'
            post.finish({reply: "First words from the page", sources: ["Book · page 1"]})
            compare(chat.messages.length, 2)
            compare(chat.messages[1].text, "First words from the page")
            compare(chat.messages[1].sources[0], "Book · page 1")
        }

        // All provider deltas and DONE can arrive before the first 100 ms tick.
        function finishBurst(post, reply, mode) {
            const wire = '{"delta":"Discard tool-round text"}\n{"reset":true}\n' +
                         reply.split(" ").map(word => JSON.stringify({delta: word + " "}) + "\n").join("")
            if (mode === "loading")
                post.chunk(wire)
            else
                post.responseText = wire
            post.finish({reply: reply, sources: ["Book · page 1"]})
        }

        function test_fastStream_data() {
            return [{tag: "loading"}, {tag: "done"}]
        }
        function test_fastStream(row) {
            host.rmSceneView = notebook
            streamHealth("chatgpt")
            draftWithInk("")
            const post = stream()
            const text = "The trail starts by the lake. ".repeat(8).trim()
            finishBurst(post, text, row.tag)
            verify(!chat.busy && !chat.request && !chat.turn && !chat.partial)
            compare(chat.messages[1].text, text)
            const bubble = control("liveReply")
            const firstWords = bubble.text
            verify(text.startsWith(firstWords) && firstWords.length > 0 && firstWords.length < text.length)
            tryVerify(() => bubble.text.length > firstWords.length, 600)
            verify(text.startsWith(bubble.text) && bubble.text.endsWith(" "))
            tryVerify(() => !chat.tail, 1500)
            compare(control("assistantMessage").text, text)
            compare(control("sourceLabels").text, "Sources\nBook · page 1")
        }

        function test_shortBurst_data() {
            return [{tag: "loading"}, {tag: "done"}, {tag: "one-left"}, {tag: "poll"}]
        }
        function test_shortBurst(row) {
            streamHealth("chatgpt")
            chat.draft = "Weather?"
            const post = stream()
            const prefix = "Rain is likely early on Friday. "
            const text = prefix + "Take an umbrella."
            const parts = row.tag === "one-left" ? [prefix, text.slice(prefix.length)] : text.match(/\S+\s*/g)
            const wire = parts.map(delta => JSON.stringify({delta: delta}) + "\n").join("")
            // A change to partial alone does not prove it survived until paint.
            const frames = []
            function observe() {
                const bubble = findChild(chat, "liveReply")
                if (bubble && bubble.visible && bubble.text !== "…")
                    frames.push(bubble.text)
            }
            host.Window.window.frameSwapped.connect(observe)
            try {
                if (row.tag === "done")
                    post.responseText = wire
                else
                    post.chunk(wire)
                if (row.tag === "poll")
                    chat.previewStream(post) // Poll tick between LOADING and the first paint.
                post.finish({reply: text}) // no event loop turn between LOADING and DONE
                verify(!chat.busy && !chat.turn)
                compare(chat.messages[1].text, text)
                tryVerify(() => frames.length > 0, 500, "No prefix frame")
                compare(frames[0], prefix)
                tryVerify(() => !chat.tail, 1000)
                compare(control("assistantMessage").text, text)
            } finally {
                host.Window.window.frameSwapped.disconnect(observe)
            }
        }

        function test_pollBeforePaintStillHandlesResetAndError() {
            streamHealth("chatgpt")
            chat.draft = "Question"
            const post = stream()
            post.chunk('{"delta":"Discard this"}\n')
            post.responseText += '{"reset":true}\n{"delta":"New round"}\n'
            chat.previewStream(post)
            compare(chat.partial, "New round")
            post.responseText += '{"error":"failed","status":502}\n'
            chat.previewStream(post)
            compare(chat.partial, "")
            post.reply(200, post.responseText)
            verify(!chat.tail && !chat.messages.length && chat.draft === "Question")
        }

        function test_paintedPrefixDoesNotDelayLastDelta() {
            streamHealth("chatgpt")
            chat.draft = "Question"
            const post = stream()
            post.chunk('{"delta":"Already visible"}\n')
            verify(waitForRendering(chat, 500))
            post.responseText += '{"delta":" and done"}\n'
            post.finish({reply: "Already visible and done"})
            verify(!chat.tail)
            compare(control("assistantMessage").text, "Already visible and done")
        }

        function test_closeDuringBurst() {
            streamHealth("chatgpt")
            chat.draft = "Question"
            const text = "One more word. ".repeat(16).trim()
            finishBurst(stream(), text, "done")
            verify(!!chat.tail)
            chat.opened = false
            verify(!chat.tail)
            compare(chat.messages[1].text, text)
        }

        function test_snapshotIsImmediate_data() {
            return ["one", "loading", "snapshot", "different", "after-reset"].map(tag => ({tag: tag}))
        }
        function test_snapshotIsImmediate(row) {
            streamHealth("chatgpt")
            chat.draft = "Question"
            const post = stream()
            const text = "One block.\n".repeat(121) + "End."
            const delta = JSON.stringify({delta: text}) + "\n"
            if (row.tag === "one")
                post.responseText = delta
            if (row.tag === "loading")
                post.chunk(delta)
            if (row.tag === "different")
                post.responseText = '{"delta":"Different words "}\n'.repeat(15)
            if (row.tag === "after-reset") {
                post.chunk('{"delta":"Looking that up"}\n')
                verify(waitForRendering(chat, 500))
                post.responseText += '{"reset":true}\n' + delta
            }
            post.finish({reply: text})
            verify(!chat.tail)
            const answer = control("assistantMessage")
            compare(answer.text, text)
            const list = control("transcript")
            tryVerify(() => list.contentHeight > list.height * 2)
            waitForRendering(chat, 250)
            const top = answer.mapToItem(list, 0, 0).y
            verify(!list.atYEnd && top >= 0 && top < list.height, "First line off screen: " + list.contentY)
        }

        function test_terminalErrorWhileLoading() {
            streamHealth("chatgpt")
            draftWithInk("Keep this draft")
            const post = stream()
            post.chunk('{"delta":"temporary. "}\n'.repeat(80) + '{"error":"failed","status":502}\n')
            compare(chat.partial, "")
            wait(250) // Hold DONE across two preview ticks.
            compare(control("liveReply").text, "…")
            verify(chat.busy && !chat.messages.length)
            post.reply(200, post.responseText)
            compare(chat.errorText, "failed")
            compare(chat.draft, "Keep this draft")
            verify(chat.hasInk && chat.canSend && !chat.messages.length && !chat.tail)
        }

        function test_failedStream_data() {
            return [
                {tag: "early-eof", tail: ""},
                {tag: "partial-record", tail: '{"reply":"Unfinished"}'},
                {tag: "bad-json", tail: '{not a record}\n'},
                {tag: "private-field", tail: '{"reasoning":"Do not show"}\n'},
                {tag: "duplicate", tail: '{"reply":"First"}\n{"reply":"Second"}\n'},
                {tag: "ambiguous", tail: '{"reply":"First","status":502}\n'},
                {tag: "long", tail: JSON.stringify({delta: "x".repeat(32769)}) + "\n"},
                {tag: "usage", tail: '{"error":"ChatGPT usage limit reached. More", "status":429}\n'}
            ]
        }
        function test_failedStream(row) {
            streamHealth("chatgpt")
            draftWithInk("Keep")
            const post = stream()
            post.chunk('{"delta":"draft answer"}\n')
            tryCompare(chat, "partial", "draft answer")
            post.reply(200, post.responseText + row.tail)
            verify(!chat.busy && !chat.turn && !chat.partial && !chat.tail && chat.hasInk && chat.canSend)
            compare(chat.draft, "Keep")
            compare(chat.messages.length, 0)
            compare(chat.showUsage, row.tag === "usage")
            compare(chat.errorText, chat.showUsage ? "ChatGPT usage limit reached." : chat.invalidReply)
        }

        function test_twoDrafts() {
            streamHealth()
            draftWithInk("Original")
            const pad = control("inkSurface")
            pad.addPoint(Qt.point(35, 46), false)
            const saved = JSON.stringify(pad.saveDraft())
            const post = stream()
            verify(!chat.hasInk)
            mouseClick(control("typeMode"))
            keyClick(Qt.Key_A)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(requests.length, 0)
            mouseClick(control("inkMode"))
            const paper = pad.children.find(child => child instanceof Canvas)
            waitForRendering(chat)
            mousePress(pad, 30, 30)
            mouseMove(pad, 45, 60)
            const checkpoint = paper.archived
            post.chunk('{"delta":"ink in progress"}\n')
            tryCompare(chat, "partial", "ink in progress")
            compare(paper.archived, checkpoint, "A partial answer must not repaint the ink pad")
            verify(pad.writing)
            mouseRelease(pad, 45, 60)
            const secondInk = JSON.stringify(pad.saveDraft())
            mouseClick(control("stop"))
            verify(post.aborted && chat.canSend && !chat.partial && !chat.messages.length)
            compare(chat.draft, "a")
            compare(JSON.stringify(pad.saveDraft()), secondInk)
            compare(control("send").text, "Send")
            mouseClick(control("swapDraft"))
            compare(chat.draft, "Original")
            compare(JSON.stringify(pad.saveDraft()), saved)
            const next = stream()
            post.finish({reply: "Late old response"})
            verify(chat.busy && chat.messages.length === 0 && !chat.canEdit)
            next.finish({error: "Interrupted", status: 502})
            compare(chat.draft, "Original")
            compare(JSON.stringify(pad.saveDraft()), saved)
            mouseClick(control("undoInk"))
            verify(!chat.hasInk && !pad.lineSteps)
            mouseClick(control("swapDraft"))
            compare(chat.draft, "a")
            compare(JSON.stringify(pad.saveDraft()), secondInk)
            stream().finish({reply: "ok"})
            mouseClick(control("swapDraft"))
            compare(chat.draft, "Original")
            verify(!chat.hasInk && !chat.otherDraft)
        }

        function test_cancel_data() {
            return ["stream", "nonstream", "timeout", "changed"].map(tag => ({tag: tag}))
        }
        function test_cancel(row) {
            ready("custom")
            chat.draft = "Question"
            chat.send()
            const check = take("GET")
            compare(check["X-InkBot-Cancel"], "1")
            const info = health("custom")
            info.requestId = "c".repeat(32)
            info.streaming = row.tag !== "nonstream"
            check.reply(200, info)
            const pending = take("POST")
            const body = JSON.parse(pending.body)
            compare(body.requestId, info.requestId)
            compare(!!body.stream, info.streaming)
            chat.opened = false
            chat.opened = true
            const reopen = take("GET")
            compare(reopen["X-InkBot-Cancel"], undefined)
            reopen.reply(200, health("custom"))
            chat.stop()
            verify(pending.aborted && chat.busy && !chat.canSend && chat.canEdit)
            compare(chat.draft, "Question")
            chat.send()
            compare(requests.length, 1)
            const cancel = requests.shift()
            compare(cancel.method, "POST")
            compare(cancel.url, "http://127.0.0.1:47831/v1/chat/cancel")
            compare(cancel["Content-Type"], "application/json")
            compare(JSON.parse(cancel.body), {session: first, requestId: info.requestId})
            if (row.tag === "timeout") {
                chat.finishCancel(false)
                verify(cancel.aborted && chat.errorText.includes("may still"))
                cancel.reply(409, {}) // Late cancellation completion must be ignored.
            } else if (row.tag === "changed") {
                cancel.reply(409, {})
                verify(chat.changed && !chat.canSend)
                return
            } else {
                cancel.reply(200, {ok: true})
                compare(chat.errorText, "Reply stopped.")
            }
            verify(chat.canSend && !chat.busy)
            chat.send()
            ready("custom")
            const next = take("POST")
            verify(!next.body.includes(info.requestId), "Do not reuse cancellation handles")
            pending.finish({reply: "Late answer"})
            verify(!chat.messages.length && chat.busy)
            next.reply(200, {reply: "New answer"})
            compare(chat.messages[1].text, "New answer")
        }

        function test_stopConsumesGrants() {
            host.rmSceneView = notebook
            streamHealth()
            chat.draft = "View"
            armBoth()
            chat.attachView = true
            chat.send()
            streamHealth()
            tryVerify(() => requests.length === 1)
            const first = JSON.parse(take("POST").body)
            verify(first.pageImage && first.documents.images && first.documents.library)
            verify(!first.messages[0].includedView)
            verify(!chat.attachView && !control("documentAccess").selected)
            verify(!JSON.stringify(chat.turn).includes("data:image/"))
            chat.stop()
            compare(chat.draft, "View")
            const retry = stream()
            const again = JSON.parse(retry.body)
            verify(!again.pageImage && !again.documents.images && !again.documents.library)
            retry.finish({reply: "Done"})
        }

        function test_stopRace() {
            streamHealth()
            chat.draft = "Question"
            const post = stream()
            mouseClick(control("typeMode"))
            mouseClick(control("key_q"))
            const stop = control("stop")
            mousePress(stop)
            post.finish({reply: "Done"})
            mouseRelease(control("send"))
            verify(!chat.busy && chat.canSend && !requests.length)
            compare(chat.draft, "q")
        }

        function test_scrollWhileStreaming() {
            streamHealth()
            chat.draft = "Long answer"
            const post = stream()
            const list = control("transcript")
            const lines = "One line\n".repeat(110)
            post.chunk(JSON.stringify({delta: lines}) + "\n")
            tryVerify(() => list.contentY > list.height && list.atYEnd)
            mouseDrag(list, 100, 150, 0, 240)
            tryVerify(() => !list.moving && !list.atYEnd)
            const reading = list.contentY
            post.chunk(JSON.stringify({delta: lines}) + "\n")
            tryVerify(() => chat.partial === lines + lines)
            waitForRendering(chat, 250)
            compare(list.contentY, reading, "Do not move the reader on each chunk")
            post.finish({reply: lines + lines})
            waitForRendering(chat, 250)
            compare(list.contentY, reading, "Do not move the reader on completion")
        }

        function test_latePost() {
            ready("chatgpt")
            chat.draft = "old question"
            chat.send()
            ready("chatgpt")
            const pending = take("POST")
            chat.opened = false
            chat.opened = true
            ready("demo", second)
            verify(!chat.canSend && pending.aborted)
            chat.newChat()
            ready("demo", second)
            chat.draft = "new question"
            pending.reply(200, {reply: "old answer"})
            verify(chat.canSend && !chat.messages.length)
            compare(chat.draft, "new question")
        }

        function test_lateHealth() {
            const firstOpen = take("GET")
            chat.opened = false
            chat.opened = true
            ready("demo")
            firstOpen.reply(200, health("chatgpt"))
            compare(chat.provider, "demo")
            chat.draft = "private"
            chat.send()
            const pending = take("GET")
            chat.opened = false
            pending.reply(200, health("demo"))
            verify(firstOpen.aborted && pending.aborted && !chat.busy)
            compare(chat.draft, "private")
        }
    }
}
