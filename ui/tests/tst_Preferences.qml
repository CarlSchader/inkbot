// Exercise the real overlay against scripted local replies. No profile,
// document files, catalog requests or provider calls are involved.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 1800
    height: 1900
    Item {
        id: host
        readonly property bool rmAllowQtGrab: true
        readonly property var rmSceneView: scene
        Item {
            id: scene
            anchors.fill: parent
            property var document
            property int page: 0
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function viewToScene(p) { return p }
        }
    }
    Component {
        id: component
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.method = method; xhr.url = url },
                    setRequestHeader: function(k, v) { xhr[k] = v },
                    send: function(body) { xhr.body = body; sent.push(xhr) },
                    abort: function() { xhr.aborted = true },
                    reply: function(result, status = 200) {
                        xhr.status = status
                        xhr.responseText = JSON.stringify(result)
                        xhr.readyState = XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }
    TestCase {
        name: "Preferences"
        when: windowShown
        property var chat
        property var choices
        readonly property string book: "11111111-1111-4111-8111-111111111111"
        readonly property string session: "a".repeat(32)
        readonly property string model: "maker/model:free"
        readonly property var all: ({text: true, library: true, images: true})
        readonly property var none: ({text: false, library: false, images: false})

        function init() {
            host.width = 1404
            host.height = 1872
            scene.page = 0
            scene.document = {id: book, visibleName: "Study", pageCount: 2}
            choices = all
            chat = createTemporaryObject(component, host)
            chat.opened = true
        }
        function cleanup() {
            chat.opened = false
            compare(chat.sent.length, 0, "Unexpected request")
        }
        function control(name) {
            const button = findChild(chat, name)
            verify(!!button, name)
            return button
        }
        function tap(name) {
            const button = control(name)
            if (button.sourceSheet && !chat.sheet) tap(button.sourceSheet + "Button")
            verify(button.enabled && button.visible, name)
            waitForRendering(chat, 35)
            mouseClick(button)
        }
        function request(path) {
            const xhr = chat.sent.shift()
            verify(!!xhr, "Missing " + path)
            compare(xhr.url, "http://127.0.0.1:47831" + path)
            compare(xhr.method, path === "/health" ? "GET" : "POST")
            if (xhr.method === "POST") compare(xhr["Content-Type"], "application/json")
            return xhr
        }
        function health(extra = {}) {
            const xhr = request("/health")
            compare(xhr["X-InkBot-Access"], "1")
            compare(xhr["X-InkBot-Web"], "2")
            xhr.reply(Object.assign({ok: true, provider: "openrouter", demo: false, session: session,
                documents: true, documentActions: true, documentAccess: choices,
                openRouterModel: model, webEngine: "exa", webSearch: true, webPending: false}, extra))
        }
        function active() {
            return {text: control("savedText").selected, library: control("searchLibrary").selected,
                    images: control("savedImages").selected}
        }
        function saving(name, next) {
            tap(name)
            const xhr = request("/v1/document-access")
            const fields = {savedText: "text", searchLibrary: "library", savedImages: "images", accessRetry: "off"}
            compare(JSON.parse(xhr.body), Object.assign({session: session, field: fields[name]}, next))
            verify(chat.busy && !control("accessDone").enabled && !chat.canSend)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            return xhr
        }
        function change(name, fields) {
            const next = Object.assign({}, choices, fields)
            saving(name, next).reply(next)
            choices = next
            compare(active(), choices)
            verify(!chat.busy && control("accessDone").enabled)
        }
        function ask(extra = {}) {
            chat.draft = "Question"
            verify(chat.canSend)
            chat.send()
            health(extra)
            const xhr = request("/v1/chat")
            verify(!xhr.body.includes("documentAccess") && !xhr.body.includes("openRouterModel") && !xhr.body.includes(model))
            const body = JSON.parse(xhr.body)
            xhr.reply({reply: "Answer"})
            return body
        }
        function checkGrant(library, images) {
            const body = ask()
            verify(body.webSearch && body.webEngine === "exa" && body.documents.requireCurrent && body.documents.sourcePages)
            compare(body.documents.id, book)
            compare(body.documents.library, library)
            compare(body.documents.images, images)
            verify(!body.documents.selection && !body.pageImage)
        }

        function test_defaultsAndOverrides() {
            health()
            compare(active(), all)
            const disclosure = control("documentAccessSummary")
            verify(disclosure.visible && disclosure.text.includes("Library on") && disclosure.text.includes("Images on"))
            compare(control("documentAccess").detail, "Library text + images of 1 page")
            checkGrant(true, true)
            tap("documentAccess")
            change("savedImages", {images: false})
            tap("accessDone")
            scene.page = 1
            checkGrant(true, false)
            chat.newChat()
            health()
            compare(active(), choices)
            tap("documentAccess")
            change("searchLibrary", {library: false})
            change("savedImages", {images: true})
            tap("accessDone")
            compare(control("documentAccess").detail, "File text + images of 1 page")
            checkGrant(false, true)
            tap("documentAccess")
            change("savedText", {text: false})
            tap("accessDone")
            verify(disclosure.text.includes("Saved text off") && disclosure.text.includes("Library and images paused"))
            const paused = ask()
            verify(!paused.documents && paused.webSearch && paused.webEngine === "exa")
            chat.opened = false
            chat.opened = true
            health()
            compare(active(), choices)
            tap("documentAccess")
            change("savedText", {text: true})
            tap("accessDone")
            checkGrant(false, true)
        }

        function test_heldGrant_data() {
            return ["page", "reopen", "simultaneous"].map(tag => ({tag: tag}))
        }
        function test_heldGrant(row) {
            choices = {text: true, library: true, images: false}
            health()
            tap("documentAccess")
            const images = control("savedImages")
            waitForRendering(chat, 50)
            const finger = touchEvent(images)
            finger.press(0).commit()
            verify(images.pressed)
            if (row.tag === "simultaneous") {
                change("searchLibrary", {library: false})
            } else {
                if (row.tag === "page") scene.page = 1
                else tap("accessDone")
                tap("documentAccess")
            }
            finger.release(0).commit()
            verify(!chat.busy && !chat.sent.length && !images.selected)
        }

        function test_stalePreference() {
            health()
            tap("documentAccess")
            change("searchLibrary", {library: false})
            tap("accessDone")
            choices = all // Old response or a different provider's stale view.
            checkGrant(false, true)
            chat.opened = false
            chat.opened = true
            health({session: "b".repeat(32), provider: "custom"})
            verify(chat.changed)
            chat.newChat()
            const other = {session: "b".repeat(32), provider: "custom"}
            health(other)
            const docs = ask(other).documents
            verify(!docs.library && docs.images && docs.requireCurrent)
        }

        function test_legacyRoundTrip() {
            health()
            chat.opened = false
            chat.opened = true
            const legacy = {session: "b".repeat(32), documentAccess: undefined}
            health(legacy)
            chat.newChat()
            health(legacy)
            const old = ask(legacy).documents
            verify(!old.library && !old.images && old.requireCurrent === undefined)
            tap("documentAccess")
            tap("savedText")
            tap("accessDone")
            verify(!chat.sent.length)
            chat.opened = false
            chat.opened = true
            health()
            chat.newChat()
            health()
            verify(!ask().documents, "A legacy local opt-out must not silently become library access")
        }

        function test_viewRemainsSeparate() {
            choices = {text: false, images: true, library: true}
            health()
            tap("attachView")
            chat.draft = "Review"
            chat.send()
            health()
            tryVerify(() => chat.sent.length > 0)
            const xhr = request("/v1/chat")
            const body = JSON.parse(xhr.body)
            verify(body.pageImage && !body.documents && body.webSearch && body.webEngine === "exa")
            xhr.reply({reply: "OK"})
            compare(active(), choices)
            verify(!chat.attachView)
        }

        function test_selection_data() { return [{tag: "default"}, {tag: "independent"}] }
        function test_selection(row) {
            const crop = row.tag === "independent"
            choices = {text: true, library: true, images: !crop}
            health()
            tap("circle")
            const surface = control("selectionSurface")
            mouseDrag(surface, 40, 50, 120, 160)
            verify(chat.needsSelection && !control("attachView").enabled)
            tap("documentAccess")
            verify(!control("selectionImages").selected && !control("searchLibrary").enabled)
            if (crop) tap("selectionImages")
            tap("accessDone")
            compare(chat.sent.length, 0)
            const docs = ask().documents
            verify(docs.selection && docs.requireCurrent && docs.region && !docs.library)
            compare(docs.images, crop)
            verify(!control("selectionImages").selected)
            compare(active(), choices)
            checkGrant(true, !crop)
        }

        function test_unidentified() {
            scene.document = {id: "preview", visibleName: "Study", pageCount: 2}
            health()
            compare(control("documentAccessSummary").text, "No saved file")
            verify(!ask().documents)
            scene.document = {id: book, visibleName: "Study", pageCount: 2}
            checkGrant(true, true)
        }

        function test_invalidHealth_data() {
            return [{tag: "null", bad: null}, {tag: "missing", bad: {text: true, images: true}},
                    {tag: "type", bad: {text: true, library: true, images: "true"}},
                    {tag: "extra", bad: Object.assign({}, all, {unknown: true})}]
        }
        function test_invalidHealth(row) {
            const info = {documentAccess: row.bad}
            health(info)
            compare(active(), none)
            tap("documentAccess")
            verify(!control("savedText").enabled && control("accessNotice").visible)
            tap("accessDone")
            verify(!ask(info).documents)
        }

        function test_saveFailure_data() {
            return ["restart", "mismatch", "stale", "disk", "interrupted", "malformed", "conflict"].map(tag => ({tag: tag}))
        }
        function test_saveFailure(row) {
            health()
            chat.draft = "Draft"
            tap("documentAccess")
            const off = {text: true, images: false, library: true}
            const xhr = saving("savedImages", off)
            switch (row.tag) {
            case "stale": xhr.reply({}, 409); verify(chat.changed && !chat.canSend); return
            case "restart": chat.opened = false; chat.opened = true; health(); xhr.reply(off); break
            case "interrupted": scene.page = 1; xhr.reply(off); break
            case "mismatch": xhr.reply(all); break
            case "disk": xhr.reply({error: "PRIVATE"}, 503); break
            case "conflict": // A different panel turned off library after this editor opened.
                choices = {text: true, library: false, images: true}
                xhr.reply({}, 412)
                break
            case "malformed": xhr.reply({text: true, images: false}); break
            }
            if (control("accessDone").visible) tap("accessDone")
            else verify(xhr.aborted)
            compare(chat.draft, "Draft")
            compare(active(), none)
            verify(!ask().documents, "A late or ambiguous save must not re-enable access")
            tap("documentAccess")
            verify(control("accessNotice").visible && !control("accessNotice").text.includes("PRIVATE"))
            change("accessRetry", none)
            change("savedText", {text: true})
            tap("accessDone")
            checkGrant(false, false)
        }

        function test_changedAtSubmit_data() {
            return [{tag: "master", change: {documentAccess: none}},
                    {tag: "library", change: {documentAccess: {text: true, images: true, library: false}}},
                    {tag: "legacy", change: {documentAccess: undefined}},
                    {tag: "model", change: {openRouterModel: "openrouter/auto"}}]
        }
        function test_changedAtSubmit(row) {
            health()
            chat.draft = "Private"
            chat.send()
            health(row.change)
            verify(!chat.busy && !chat.sent.length && !!chat.errorText)
            compare(chat.draft, "Private")
        }

        function test_model_data() {
            return [{tag: "compact", w: 480, h: 720}, {tag: "move", w: 954, h: 1696},
                    {tag: "landscape", w: 1696, h: 954}, {tag: "wide", w: 800, h: 600}]
        }
        function test_model(row) {
            host.width = row.w
            host.height = row.h
            const id = "vendor/" + "family-" + "w".repeat(236) + ":nitro"
            compare(id.length, 256)
            health({openRouterModel: id})
            chat.historySupported = true
            chat.draft = "No submit"
            const label = control("providerStatus")
            const summary = control("documentAccessSummary")
            waitForRendering(chat, 60)
            const modelLabel = control("modelLabel")
            verify(label.text.includes("OpenRouter") && modelLabel.text.includes("family-") && modelLabel.truncated)
            verify(label.contentWidth <= label.width + 1 && label.height >= label.contentHeight)
            verify(summary.contentWidth <= summary.width + 1 && summary.height + 1 >= summary.contentHeight)
            const before = control("send").mapToItem(host, 0, 0)
            tap("providerStatus")
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            const full = control("modelId")
            compare(full.text, id)
            verify(full.visible && !full.truncated && !chat.canSend && full.textFormat === Text.PlainText)
            verify(full.contentWidth <= full.width + 1 && full.mapToItem(host, 0, full.height).y <= host.height)
            tap("modelBack")
            compare(control("send").mapToItem(host, 0, 0), before)
            compare(chat.draft, "No submit")
        }

        function test_heldModel() {
            health()
            waitForRendering(chat, 50)
            const modelButton = control("providerButton")
            const finger = touchEvent(modelButton)
            finger.press(0).commit()
            verify(modelButton.pressed)
            chat.checkHealth()
            health({openRouterModel: "other/alias:free"})
            finger.release(0).commit()
            verify(!chat.showModel && !chat.sent.length)
            tap("providerButton")
            compare(control("modelId").text, "other/alias:free")
        }

        function test_modelRefresh() {
            health({documents: false})
            verify(control("providerButton").visible && control("modelLabel").visible)
            tap("sharingButton")
            verify(!control("documentAccess").visible)
            tap("sheetBack")
            tap("modelLabel")
            compare(control("modelId").text, model)
            keyClick(Qt.Key_Escape)
            verify(chat.opened && chat.composing)
            chat.opened = false
            chat.opened = true
            health({openRouterModel: "openrouter/auto"})
            verify(control("modelLabel").text.includes("openrouter/auto"))
            chat.opened = false
            chat.opened = true
            health({session: "b".repeat(32)})
            verify(chat.changed && !control("modelId").text && !control("providerButton").enabled)
        }

        function test_modelFallback_data() {
            return [{tag: "absent", info: {openRouterModel: undefined}},
                    {tag: "custom", info: {provider: "custom"}},
                    {tag: "demo", info: {provider: "demo", demo: true}},
                    {tag: "URL", info: {openRouterModel: "https://local.invalid/model"}},
                    {tag: "path", info: {openRouterModel: "team/.private/model"}},
                    {tag: "secret", info: {openRouterModel: "sk-or-placeholder"}},
                    {tag: "markup", info: {openRouterModel: "<b>test</b>"}},
                    {tag: "size", info: {openRouterModel: "m".repeat(257)}}]
        }
        function test_modelFallback(row) {
            health(row.info)
            verify(!control("modelLabel").visible && !control("modelId").text)
        }
    }
}
