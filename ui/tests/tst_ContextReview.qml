// A real panel with scripted, in-memory local replies. Never open a socket.
import QtQuick 2.15
import QtQuick.Window 2.15
import QtTest 1.3
import ".."

Item {
    width: 2160; height: 2160
    Item {
        id: host
        readonly property bool rmAllowQtGrab: true
        readonly property var rmSceneView: paper
        Item {
            id: paper
            anchors.fill: parent
            property int page: 0
            property var document
            property var scroll: ({pan: 0})
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function viewToScene(p) { return Qt.point(p.x - width / 2, p.y + scroll.pan) }
            TextInput { id: paperField; x: 20; y: 250; width: 260; height: 60; text: "Notebook" }
        }
    }
    Window { id: peer; transientParent: null; visible: false; width: 120; height: 100 }
    Component {
        id: component
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const x = {
                    open: (method, url) => { x.method = method; x.url = url },
                    setRequestHeader: (k, v) => { x[k] = v },
                    send: data => { x.body = data ? JSON.parse(data) : {}; sent.push(x) },
                    abort: () => { x.aborted = true },
                    reply: (data, code = 200) => {
                        x.status = code
                        x.responseText = JSON.stringify(data)
                        x.readyState = XMLHttpRequest.DONE
                        if (x.onreadystatechange) x.onreadystatechange()
                    }
                }
                return x
            }
        }
    }
    TestCase {
        name: "ContextReview"
        when: windowShown
        property var chat
        property var page
        readonly property string idA: "11111111-1111-4111-8111-111111111111"
        readonly property string idB: "22222222-2222-4222-8222-222222222222"
        readonly property string session: "a".repeat(32)
        readonly property string ticket: "c".repeat(64)
        readonly property string png: "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        readonly property string text: "Page 1\n**plain** <img src='NEVER'>\n東京\n" + "Sample line. ".repeat(1400) + "last"
        readonly property var user: ({role: "user", text: "Review this."})
        readonly property var prior: [{role: "user", text: "Prior"}, {role: "assistant", text: "Private"}]
        readonly property var shown: ({ticket, unit: "page", units: 1, text})
        readonly property var on: ({text: true, library: true, images: true})

        function init() {
            host.width = 1404
            host.height = 1872
            paper.page = paper.scroll.pan = 0
            paper.document = {id: idA, visibleName: "Private document name", pageCount: 1}
            chat = createTemporaryObject(component, host)
            page = chat.children.find(item => item instanceof PageContext)
            chat.opened = true
        }
        function cleanup() {
            chat.opened = false
            compare(chat.sent.length, 0, "Unexpected request: " + chat.sent.map(x => x.url).join(","))
        }
        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function tap(name) {
            waitForRendering(chat, 35)
            const item = control(name)
            if (name === "contextSendOnce") tryCompare(item, "enabled", true, 1500)
            verify(item.visible && item.enabled, name)
            const panel = name === "chatTab" ? host : control("chatPanel")
            const p = item.mapToItem(panel, 0, 0)
            verify(p.x >= 0 && p.y >= 0 && p.x + item.width <= panel.width + 1 && p.y + item.height <= panel.height + 1, name)
            mouseClick(item)
        }
        function take(path) {
            const x = chat.sent.shift()
            verify(!!x, "Missing " + path)
            compare(x.url, "http://127.0.0.1:47831" + path)
            compare(x.method, path === "/health" ? "GET" : "POST")
            return x
        }
        function health(extra = {}) {
            const x = take("/health")
            compare(x["X-InkBot-Context"], "1")
            compare(x["X-InkBot-Web"], "2")
            x.reply(Object.assign({ok: true, demo: false, session, provider: "custom", documents: true,
                documentAccess: on, documentActions: true, webEngine: "exa", webSearch: true, webPending: false,
                documentPreview: true, requestId: "d".repeat(32)}, extra))
        }
        function chooseReview() {
            tap("toolsButton")
            tap("contextReview")
            verify(!chat.sheet && control("contextSheet").active)
            verify(!chat.canSend && !control("send").visible && !chat.sent.length)
        }
        function begin(extra = {}) {
            health(extra)
            chat.draft = user.text
            chat.messages = prior
            chooseReview()
        }
        function prepare(scope, image = false, question = user) {
            tap("contextPreview")
            const x = take("/v1/document-preview")
            compare(x.body.session, session)
            compare(x.body.message, chat.hasInk ? Object.assign({ink: control("inkSurface").snapshot()}, question) : question)
            compare(x.body.source.scope, scope)
            compare(x.body.source.image, image)
            compare(x.body.source.id, idA)
            verify(!JSON.stringify(x.body).includes("Private"))
            return x
        }
        function discarded() {
            const x = take("/v1/document-discard")
            compare(x.body, {session, ticket})
            x.reply({ok: true})
        }
        function test_whole_data() {
            return [{tag: "side"}, {tag: "bottom"}, {tag: "short"}]
        }
        function test_whole(row) {
            if (row.tag === "short") { host.width = 576; host.height = 720 }
            begin({layout: {dock: row.tag === "side" ? "side" : "bottom", side: 0, bottom: 0}})
            const x = prepare("whole")
            verify(!x.body.source.viewport && !x.body.source.region)
            x.reply(shown)
            const plain = control("contextText"), scroll = control("contextScroll")
            compare(plain.text, text)
            compare(plain.textFormat, Text.PlainText)
            tryVerify(() => scroll.contentHeight > scroll.height && !plain.truncated)
            verify(control("contextDisclosure").text.includes("No earlier messages, Web or other document tools"))
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            mouseClick(control("contextSendOnce")) // second half of a fast double tap
            verify(!chat.sent.length)
            tap("contextSendOnce")
            health()
            const paid = take("/v1/chat")
            compare(paid["X-InkBot-Web-Status"], undefined)
            compare(paid.body, {session, requestId: "d".repeat(32), messages: [user], review: {ticket, source: x.body.source}})
            paid.reply({reply: "Done."})
            compare(chat.messages, prior.concat([user, {role: "assistant", text: "Done."}]))
            verify(!chat.reviewOnly && !control("contextSheet").active && !chat.draft)
        }
        function test_notices_data() {
            const cases = []
            for (const dock of ["narrow", "bottom"]) {
                for (const kind of ["Saved text", "Crop only", "Crop + text below"])
                    cases.push({tag: dock + "-" + kind, dock, kind})
            }
            return cases
        }
        function test_notices(row) {
            const bottom = row.dock === "bottom"
            host.width = bottom ? 576 : 480
            host.height = 720
            health({layout: {dock: bottom ? "bottom" : "side", side: 1, bottom: 1}})
            chat.history.remember = true // include the storage warning at minimum size
            if (bottom) compare(control("chatPanel").height, 242)
            else compare(control("chatPanel").width, 320)
            chat.draft = user.text
            tap("inkMode")
            const pad = control("inkSurface")
            mouseDrag(pad, pad.width / 4, pad.height / 4, 35, 20)
            verify(chat.hasInk)
            chooseReview()
            const heading = control("contextHeading"), notice = control("contextDisclosure"), scroll = control("contextScroll")
            verify(notice.text.includes("locally, unencrypted") && !notice.truncated)
            verify(notice.y + notice.height <= scroll.y && scroll.height > chat.em * 3)
            if (row.kind === "Saved text") prepare("whole").reply(shown)
            else {
                tap("contextArea")
                tap("contextCropImage")
                prepare("area", true).reply(Object.assign({}, shown, {image: png, text: row.kind === "Crop only" ? "" : text}))
            }
            if (row.kind !== "Saved text") tryCompare(control("contextImage"), "status", Image.Ready)
            if (bottom || row.kind !== "Crop only") tryVerify(() => scroll.contentHeight > scroll.height)
            verify(heading.text.includes("Custom server") && heading.text.includes("Text + ink draft") && heading.text.includes(row.kind))
            verify(!heading.truncated && heading.y + heading.height <= notice.y)
            verify(notice.text.includes("No earlier messages, Web") && notice.text.includes("locally, unencrypted") && !notice.truncated)
            verify(notice.y + notice.height <= scroll.y && scroll.height > chat.em * 3)
            verify(scroll.y + scroll.height <= control("contextCancel").parent.y)
            const top = heading.mapToItem(host, 0, 0)
            scroll.contentY = Math.max(0, scroll.contentHeight - scroll.height)
            tryVerify(() => scroll.atYEnd)
            compare(heading.mapToItem(host, 0, 0), top)
            tap("contextCancel")
            discarded()
        }
        function test_boundAndScroll() {
            begin()
            const full = "Page 1\n" + "line <tag>\n".repeat(2977) + "LAST"
            compare(chat.utf8Length(full), 32758)
            const exact = full + "0123456789"
            prepare("whole").reply({ticket, unit: "page", units: 1, text: exact})
            const scroll = control("contextScroll"), plain = control("contextText")
            tryCompare(control("contextSendOnce"), "enabled", true, 1500)
            compare(plain.text, exact)
            verify(!plain.truncated && plain.contentHeight > scroll.height * 20)
            scroll.contentY = scroll.contentHeight - scroll.height
            tryVerify(() => scroll.atYEnd && plain.y + plain.contentHeight <= scroll.contentY + scroll.height + 1)
            tap("contextCancel")
            discarded()
            tap("send")
            prepare("whole").reply({ticket, unit: "page", units: 1, text: exact + "x"})
            discarded()
            verify(!control("contextSendOnce").enabled && !control("contextText").text)
            tap("contextCancel")
        }
        function test_shortErrorAfterScroll() {
            host.width = 576; host.height = 720
            begin({layout: {dock: "bottom", side: 1, bottom: 1}})
            chat.history.remember = true
            prepare("whole").reply(shown)
            const prior = control("contextScroll")
            tryVerify(() => prior.contentHeight > 2 * prior.height)
            prior.contentY = prior.contentHeight - prior.height
            tap("contextCancel")
            discarded()
            tap("send")
            tap("contextArea")
            tap("contextCropImage")
            const notice = control("contextDisclosure"), scroll = control("contextScroll"), issue = control("contextIssue")
            for (const error of ["Cannot verify the saved content", "No readable saved text"]) {
                scroll.contentY = Math.max(0, scroll.contentHeight - scroll.height)
                prepare("area", true).reply({error}, 422)
                tryVerify(() => issue.visible && issue.height > 0 && !issue.truncated)
                verify(!notice.truncated && notice.y + notice.height <= issue.y)
                verify(issue.y + issue.height <= scroll.y && scroll.height > chat.em * 3)
                verify(scroll.y + scroll.height <= control("contextCancel").parent.y)
            }
            tap("contextCancel")
            verify(chat.reviewOnly && !chat.sent.length)
        }
        function test_requiresApproval() {
            begin()
            tap("contextArea")
            verify(!control("contextCropImage").selected)
            const first = prepare("area")
            first.reply({error: "No readable saved text in this area."}, 422)
            verify(control("contextIssue").text.includes("Crop image"))
            tap("contextCropImage")
            const second = prepare("area", true)
            second.reply({ticket, image: png, text: "", units: 1, unit: "page"})
            tryCompare(control("contextImage"), "status", Image.Ready)
            tryCompare(control("contextSendOnce"), "enabled", true, 1500)
            tap("contextCancel")
            discarded()
            verify(chat.reviewOnly && chat.web.allowed && chat.contextReady)
            compare(chat.draft, user.text)
        }
        function test_drawBox_data() { return [{tag: "footer"}, {tag: "shortcut"}] }
        function test_drawBox(row) {
            begin()
            tap("contextBox")
            verify(page.selecting && chat.reviewOnly && chat.needsSelection)
            mouseDrag(control("selectionSurface"), 80, 80, 160, 110)
            verify(page.hasSelection && chat.needsSelection)
            compare(control("send").text, "Review")
            if (row.tag === "footer") tap("send")
            else keyClick(Qt.Key_Return, Qt.ControlModifier)
            verify(control("contextSheet").active && !chat.sent.length)
            verify(!control("contextWhole").visible && !control("contextArea").visible)
            const x = prepare("box")
            compare(x.body.source.viewport, {x: -622, y: 80, width: 160, height: 110})
            x.reply(shown)
            if (row.tag === "shortcut") {
                keyClick(Qt.Key_Escape)
                discarded()
                verify(chat.needsSelection && page.hasSelection && chat.reviewOnly)
                compare(chat.draft, user.text)
                return
            }
            tap("contextSendOnce")
            health()
            const paid = take("/v1/chat")
            compare(paid.body, {session, requestId: "d".repeat(32), messages: [user], review: {ticket, source: x.body.source}})
            paid.reply({reply: "Done."})
            verify(!chat.reviewOnly && !chat.needsSelection)
        }
        function test_drawAborted_data() { return ["cancel", "tiny", "resize"].map(tag => ({tag})) }
        function test_drawAborted(row) {
            begin()
            tap("contextBox")
            if (row.tag === "cancel") keyClick(Qt.Key_Escape)
            if (row.tag === "tiny") mouseClick(control("selectionSurface"), 90, 90)
            if (row.tag === "resize") host.width -= 80
            verify(chat.reviewOnly && !chat.canSend && !page.hasSelection)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            verify(!chat.sent.length)
            tap("toolsButton")
            tap("clearSelection")
            tap("send")
            verify(chat.reviewOnly && control("contextSheet").active && !chat.sent.length)
            tap("contextOrdinary")
            verify(!chat.reviewOnly && chat.canSend)
        }
        function test_ordinaryCircle() {
            health()
            chat.draft = user.text
            chat.messages = prior
            tap("toolsButton")
            tap("circle")
            mouseDrag(control("selectionSurface"), 80, 80, 160, 110)
            verify(!chat.reviewOnly && chat.canSend)
            tap("send")
            health()
            const x = take("/v1/chat")
            verify(!x.body.review && x.body.documents.selection && x.body.webSearch && x.body.webEngine === "exa")
            compare(x["X-InkBot-Web-Status"], "1")
            compare(x.body.messages, prior.concat([user]))
            x.reply({reply: "ordinary"})
        }
        function test_preparedRequiresVisibleFrame() {
            begin()
            const x = prepare("whole")
            const sheet = control("contextSheet").item
            let swaps = 0
            function painted() { if (sheet.awaitingFrame || sheet.painted) ++swaps }
            host.Window.window.frameSwapped.connect(painted)
            try {
                x.reply(shown)
                verify(!sheet.ready && !sheet.painted)
                chat.confirmContext()
                verify(!chat.sent.length)
                tryCompare(sheet, "ready", true, 2000)
                verify(swaps > 0, "No visible post-load frame")
            } finally {
                host.Window.window.frameSwapped.disconnect(painted)
            }
            chat.opacity = 0
            discarded()
            verify(!chat.preparing && !control("contextSheet").active && chat.reviewOnly)
        }
        function test_reviewTapScope_data() {
            return ["Whole", "Area", "Box", "CropImage", "Preview", "SendOnce", "Ordinary", "Cancel"].map(tag => ({tag}))
        }
        function test_reviewTapScope(row) {
            begin()
            if (row.tag === "Whole" || row.tag === "CropImage") tap("contextArea")
            if (row.tag === "Ordinary") prepare("whole").reply({}, 422)
            let prepared
            if (row.tag === "SendOnce") {
                prepared = prepare("whole")
                prepared.reply(shown)
            }
            const action = control("context" + row.tag)
            tryVerify(() => action.visible && action.enabled, 1500)
            waitForRendering(chat, 60)
            const held = touchEvent(action), owner = chat.inputScope()
            let clicks = 0
            action.clicked.connect(() => ++clicks)
            held.press(0).commit()
            verify(action.pressed)
            // Isolate the lightweight contact epoch from losing focus on
            // the whole sheet, which must also discard a pending approval.
            ++chat.focusRevision
            held.release(0).commit()
            compare(clicks, 0)
            compare(chat.inputScope(), owner)
            verify(!chat.sent.length && control("contextSheet").active)
            if (prepared) {
                tap("contextSendOnce")
                ++chat.focusRevision // not part of the ticket or the preflight
                health()
                const send = take("/v1/chat")
                compare(send.body.review, {ticket, source: prepared.body.source})
                compare(send.body.messages, [user])
                send.reply({reply: "Done."})
            } else tap("contextCancel")
        }
        function test_focusChange_data() {
            return ["choosing", "held", "health", "window-held", "window-health"].map(tag => ({tag}))
        }
        function test_focusChange(row) {
            begin()
            let finger, p, check
            if (row.tag !== "choosing") {
                prepare("whole").reply(shown)
                const send = control("contextSendOnce")
                tryCompare(send, "enabled", true, 1500)
                if (row.tag.endsWith("held")) {
                    p = send.mapToItem(host, send.width / 2, send.height / 2)
                    finger = touchEvent(host)
                    finger.press(0, host, p.x, p.y).commit()
                    verify(send.pressed)
                } else {
                    tap("contextSendOnce")
                    check = take("/health")
                }
            }
            if (row.tag.startsWith("window-")) {
                const main = host.Window.window
                try {
                    peer.show()
                    peer.requestActivate()
                    tryVerify(() => peer.active && !main.active)
                } finally {
                    peer.hide()
                    main.requestActivate()
                }
                tryVerify(() => main.active)
            } else {
                mouseClick(paperField)
                verify(paperField.activeFocus && !chat.activeFocus)
                chat.forceActiveFocus()
            }
            if (finger) finger.release(0, host, p.x, p.y).commit()
            if (check) {
                verify(check.aborted)
                check.reply({ok: true, provider: "custom", session, requestId: "d".repeat(32)})
            }
            verify(!control("contextSheet").active && !chat.request && !chat.preparing)
            if (row.tag !== "choosing") {
                discarded()
                verify(chat.reviewOnly)
                mouseClick(paperField)
                verify(paperField.activeFocus)
                tap("send")
                verify(chat.activeFocus && control("contextSheet").active && !chat.sent.length)
                tap("contextCancel")
            }
            compare(chat.draft, user.text)
        }
        function test_hideBeforeFrame() {
            begin()
            prepare("whole").reply(shown)
            chat.opacity = 0
            chat.confirmContext()
            discarded()
            verify(!chat.sent.length && !chat.preparing && chat.reviewOnly)
        }
        function test_hideDuringSendCheck() {
            begin()
            prepare("whole").reply(shown)
            tap("contextSendOnce")
            const check = take("/health")
            control("contextSheet").opacity = 0
            verify(check.aborted && !chat.preparing && !chat.request)
            discarded()
            check.reply({ok: true, demo: false, session, provider: "custom", documents: true,
                         documentAccess: on, documentPreview: true, requestId: "d".repeat(32)})
            verify(!chat.sent.length && !chat.request && chat.reviewOnly)
        }
        function test_cropGrantBeforePan() {
            begin()
            tap("contextArea")
            tap("contextCropImage")
            verify(control("contextCropImage").selected)
            paper.scroll.pan += 0.25
            page.refresh()
            verify(!control("contextCropImage").selected)
            tap("contextCancel")
        }
        function test_stale_data() {
            return ["close", "grant", "geometry", "pan", "provider", "document", "draft", "protocol", "held"].map(tag => ({tag}))
        }
        function test_stale(row) {
            begin()
            const x = prepare("whole")
            x.reply(shown)
            tryCompare(control("contextSendOnce"), "enabled", true, 1500)
            if (row.tag === "close") chat.opened = false
            if (row.tag === "geometry") host.width -= 40
            if (row.tag === "held") {
                const button = control("contextSendOnce")
                const finger = touchEvent(button)
                finger.press(0).commit()
                verify(button.pressed)
                chat.draft += "!"
                finger.release(0).commit()
                // Either the scope check suppressed the tap, or the periodic
                // page sample already dismissed the dialog. Only discard is OK.
                if (control("contextSheet").active) mouseClick(control("contextCancel"))
            }
            if (row.tag === "pan" || row.tag === "document" || row.tag === "draft") {
                if (row.tag === "pan") paper.scroll.pan = 0.25
                if (row.tag === "document") paper.document.id = idB
                if (row.tag === "draft") chat.draft = "New prompt"
                const button = control("contextSendOnce")
                mouseClick(button)
            }
            if (["grant", "provider", "protocol"].includes(row.tag)) {
                tap("contextSendOnce")
                if (row.tag === "grant") health({documentAccess: {text: false, images: false, library: false}})
                if (row.tag === "provider") health({session: "e".repeat(32)})
                if (row.tag === "protocol") health({documentPreview: false})
            }
            discarded()
            verify(!chat.request && !chat.preparing && !control("contextSheet").active)
            if (row.tag !== "document") verify(!!chat.draft)
        }
        function test_statusError_data() {
            return [0, 403, 409, 410, 413, 422, 423, 504].map(status => ({tag: String(status), status}))
        }
        function test_statusError(row) {
            begin()
            prepare("whole").reply({error: "Private bridge detail"}, row.status)
            compare(chat.draft, user.text)
            verify(chat.reviewOnly && !chat.sent.length && !chat.request)
            if (row.status === 409) {
                verify(chat.changed && !chat.canSend && !control("contextSheet").active)
                keyClick(Qt.Key_Return, Qt.ControlModifier)
                verify(!chat.sent.length)
                return
            }
            const issue = control("contextIssue")
            verify(issue.visible && !issue.text.includes("Private") && !control("contextSendOnce").enabled)
            tap("contextCancel")
            tap("send")
            verify(control("contextSheet").active && !chat.sent.length)
            tap("contextOrdinary")
            verify(!chat.reviewOnly && chat.canSend && !chat.sent.length)
        }
        function test_reviewHealth_data() {
            return ["unavailable", "malformed", "timeout"].map(tag => ({tag}))
        }
        function test_reviewHealth(row) {
            const model = {provider: "openrouter", openRouterModel: "example/reader"}
            const profile = row.tag === "unavailable" ? {} : model
            if (row.tag === "timeout") { host.width = 576; host.height = 720 }
            health(Object.assign({layout: {dock: row.tag === "timeout" ? "bottom" : "side", side: 1, bottom: 1}}, profile))
            chat.draft = user.text
            chat.messages = prior
            tap("inkMode")
            const pad = control("inkSurface")
            mouseDrag(pad, pad.width / 4, pad.height / 4, 35, 20)
            verify(chat.hasInk)
            const draft = chat.contextQuestion()
            chooseReview()
            prepare("whole").reply(shown)
            tap("contextSendOnce")
            const check = take("/health")
            verify(chat.preparing && chat.checking)
            if (row.tag === "unavailable") check.reply({}, 503)
            else if (row.tag === "malformed") {
                check.status = 200
                check.responseText = "{"
                check.readyState = XMLHttpRequest.DONE
                check.onreadystatechange()
            } else {
                const timer = chat.data.find(item => item instanceof Timer && item.interval === 4000 && item.running)
                verify(!!timer)
                timer.triggered()
                verify(check.aborted)
            }
            discarded()
            verify(chat.reviewOnly && !chat.busy && !chat.checking && !chat.sent.length && !chat.openRouterModel)
            compare(chat.contextQuestion(), draft)
            compare(chat.messages, prior)
            const notice = control("chatError")
            waitForRendering(chat, 60)
            verify(notice.visible && !notice.truncated && notice.text.includes("Nothing sent") && notice.text.includes("Reopen InkBot"), notice.text)
            tap("send")
            verify(!control("contextPreview").enabled && control("contextHint").text.includes("Reopen InkBot"))
            tap("contextCancel")
            verify(chat.reviewOnly && !chat.sent.length)
            tap("closeChat")
            tap("chatTab")
            if (row.tag === "timeout") {
                check.reply(Object.assign({ok: true, demo: false, session, requestId: "e".repeat(32)}, model))
                verify(chat.checking && !chat.openRouterModel)
            }
            health(profile)
            verify(chat.reviewOnly && chat.contextReady && !chat.sent.length)
            compare(chat.openRouterModel, profile.openRouterModel || "")
            compare(chat.contextQuestion(), draft)
            tap("send")
            const next = prepare("whole"), fresh = "f".repeat(64)
            next.reply(Object.assign({}, shown, {ticket: fresh}))
            tap("contextSendOnce")
            health(profile)
            const paid = take("/v1/chat")
            compare(paid.body, {session, requestId: "d".repeat(32), messages: [draft], review: {ticket: fresh, source: next.body.source}})
            paid.reply({reply: "Done."})
            verify(!chat.reviewOnly && !chat.request && !chat.sent.length)
        }
        function test_timeout_data() { return ["loading", "ready", "checking"].map(tag => ({tag})) }
        function test_timeout(row) {
            begin()
            const pending = prepare("whole")
            let check
            if (row.tag !== "loading") pending.reply(shown)
            if (row.tag === "checking") {
                tap("contextSendOnce")
                check = take("/health")
            }
            const interval = row.tag === "loading" ? 12000 : 120000
            const timer = control("contextSheet").item.data.find(item => item instanceof Timer && item.interval === interval)
            verify(!!timer && timer.running)
            timer.triggered()
            if (row.tag === "loading") {
                verify(pending.aborted)
                pending.reply(shown)
            } else discarded()
            if (check) {
                verify(check.aborted)
                check.reply({ok: true, provider: "custom", session, requestId: "d".repeat(32)})
            }
            verify(!control("contextSheet").active && !chat.preparing && !chat.request && !chat.sent.length)
            verify(chat.reviewOnly && chat.errorText.includes("timed out"))
            compare(chat.draft, user.text)
        }
        function test_heldAcrossHiddenRotation() {
            begin()
            prepare("whole").reply(shown)
            const button = control("contextSendOnce")
            tryCompare(button, "enabled", true, 1500)
            const p = button.mapToItem(host, button.width / 2, button.height / 2)
            const held = touchEvent(host)
            held.press(0, host, p.x, p.y).commit()
            verify(button.pressed)
            chat.opened = false
            discarded()
            host.width = 1872
            host.height = 1404
            host.width = 1404
            host.height = 1872
            chat.opened = true
            health()
            tap("send")
            prepare("whole").reply(Object.assign({}, shown, {ticket: "b".repeat(64)}))
            tryCompare(control("contextSendOnce"), "enabled", true, 1500)
            held.release(0, host, p.x, p.y).commit()
            verify(!chat.preparing && !chat.sent.length && chat.reviewOnly)
            tap("contextCancel")
            compare(take("/v1/document-discard").body.ticket, "b".repeat(64))
        }
        function test_cancelDuringRead() {
            begin()
            const pending = prepare("whole")
            tap("contextCancel")
            verify(pending.aborted && chat.reviewOnly)
            pending.reply(shown)
            verify(!control("contextSheet").active && !chat.sent.length)
            tap("send")
            verify(control("contextSheet").active && !chat.sent.length)
            tap("contextOrdinary")
            verify(!chat.reviewOnly && !chat.sent.length)
        }
        function test_rejectedDraftStaysIsolated() {
            begin()
            prepare("whole").reply(shown)
            tap("contextSendOnce")
            health()
            take("/v1/chat").reply({error: "No response"}, 502)
            verify(chat.reviewOnly && chat.canSend)
            tap("send")
            verify(control("contextSheet").active && !chat.sent.length)
            tap("contextOrdinary")
            verify(!chat.reviewOnly && !chat.sent.length && chat.canSend)
        }
        function test_exitOnly_data() {
            return ["erased", "undo", "limit", "saved-off", "no-protocol", "offline", "stale-box", "spent"].map(tag => ({tag}))
        }
        function test_exitOnly(row) {
            if (row.tag === "erased") { host.width = 576; host.height = 720 }
            health({layout: {dock: "bottom", side: 1, bottom: 1}})
            if (row.tag !== "undo") { tap("typeMode"); tap("key_q") }
            if (["undo", "saved-off", "spent"].includes(row.tag)) {
                tap("inkMode")
                mouseDrag(control("inkSurface"), 60, 50, 35, 20)
                verify(chat.hasInk)
            }
            chooseReview()
            const box = row.tag === "stale-box"
            if (box) {
                tap("contextBox")
                mouseDrag(control("selectionSurface"), 80, 80, 160, 110)
                tap("send")
            }
            prepare(box ? "box" : "whole", false, {role: "user", text: row.tag === "undo" ? "" : "q"}).reply(shown)
            if (row.tag === "spent") {
                tap("contextSendOnce")
                health()
                take("/v1/chat").reply({error: "No response"}, 502)
                verify(chat.hasInk && chat.hasText)
            } else {
                tap("contextCancel")
                discarded()
            }
            switch (row.tag) {
            case "erased": tap("key_Back"); break
            case "undo": tap("undoInk"); break
            case "limit": chat.draft = "é".repeat(2049); break
            case "saved-off":
                tap("sharingButton")
                tap("documentAccess")
                tap("savedText")
                take("/v1/document-access").reply({text: false, images: true, library: true})
                tap("accessDone")
                verify(!chat.permissions().text)
                break
            case "stale-box": host.width -= 40; break
            default:
                tap("closeChat")
                tap("chatTab")
                if (row.tag === "offline") take("/health").reply({}, 503)
                else health(row.tag === "spent" ? {documents: false} : {documentPreview: false})
            }
            const draft = chat.contextQuestion(), grants = chat.permissions()
            verify(chat.reviewOnly && !chat.contextReady && !chat.sent.length)
            compare(control("send").text, "Review")
            tap("send")
            verify(control("contextSheet").active && !control("contextPreview").enabled && !control("contextSendOnce").enabled)
            verify(!control("contextBox").visible && !control("contextCropImage").visible && !!control("contextHint").text)
            mouseClick(control("contextPreview"))
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            chat.confirmContext()
            tap("contextCancel")
            verify(chat.reviewOnly && !chat.sent.length)
            chooseReview()
            const exit = control("contextOrdinary"), scroll = control("contextScroll")
            verify(exit.y >= 0 && exit.y + exit.height <= scroll.height)
            tap("contextOrdinary")
            verify(!chat.reviewOnly && !chat.sent.length && !chat.busy)
            compare(chat.contextQuestion(), draft)
            compare(chat.permissions(), grants)
            if (box) verify(chat.needsSelection && !chat.canSend && !page.hasSelection)
        }
        function test_heldExit_data() {
            return ["footer", "tools", "leave", "closed", "document", "bridge"].map(tag => ({tag}))
        }
        function test_heldExit(row) {
            begin()
            prepare("whole").reply({}, 422)
            tap("contextCancel")
            chat.draft = ""
            if (row.tag === "tools") tap("toolsButton")
            else if (row.tag !== "footer") tap("send")
            const button = control(row.tag === "footer" ? "send" : row.tag === "tools" ? "contextReview" : "contextOrdinary")
            waitForRendering(chat, 60)
            const finger = touchEvent(host), p = button.mapToItem(host, button.width / 2, button.height / 2)
            finger.press(0, host, p.x, p.y).commit()
            verify(button.pressed)
            if (row.tag === "closed") chat.opened = false
            else if (row.tag === "document") paper.document.id = idB
            else if (row.tag === "bridge") chat.bridgeChanged()
            else { chat.draft = user.text; chat.draft = "" }
            finger.release(0, host, p.x, p.y).commit()
            if (row.tag === "document") verify(!chat.verifyDocument() && chat.staleDocument)
            else verify(chat.reviewOnly)
            compare(!!control("contextSheet").active, row.tag === "leave")
            verify(!chat.sent.length && !chat.busy)
        }
        function test_heldReviewAcrossTools() {
            health()
            tap("toolsButton")
            const action = control("contextReview")
            verify(action.visible && !action.enabled, "No question yet")
            tap("sheetBack")
            chat.draft = user.text
            tap("toolsButton")
            waitForRendering(chat, 75)
            verify(action.visible && action.enabled)
            const held = touchEvent(action)
            held.press(0).commit()
            verify(action.pressed)
            tap("sheetBack")
            tap("toolsButton")
            held.release(0).commit()
            compare(chat.sheet, "tools")
            verify(!control("contextSheet").active && !chat.sent.length)
            tap("attachView")
            tap("toolsButton")
            verify(!action.enabled, "No combined screenshot/review grant")
            tap("attachView")
            chooseReview()
            tap("contextCancel")
        }
        function test_reviewCircleGrantIsSeparate() {
            health()
            chat.draft = user.text
            tap("toolsButton")
            tap("circle")
            mouseDrag(control("selectionSurface"), 80, 80, 160, 110)
            tap("sharingButton")
            tap("documentAccess")
            tap("selectionImages")
            tap("accessDone")
            verify(chat.permissions().crop)
            chooseReview()
            verify(!control("contextCropImage").selected)
            prepare("box").reply(shown)
            tap("contextCancel")
            discarded()
            verify(chat.reviewOnly && chat.needsSelection && chat.web.allowed)
            verify(control("webDisclosure").text.includes("No earlier messages"))
            verify(!control("webDisclosure").text.includes("Exa") && !control("webDisclosure").text.includes("DuckDuckGo"))
            tap("toolsButton")
            tap("clearSelection")
            verify(chat.reviewOnly && !chat.needsSelection && !chat.permissions().crop)
            tap("send")
            verify(control("contextSheet").active && !chat.sent.length)
            tap("contextOrdinary")
            verify(!chat.reviewOnly && chat.web.allowed && chat.permissions().library)
        }
        function test_fullInkParkedDraft_data() { return [{tag: "side"}, {tag: "bottom"}] }
        function test_fullInkParkedDraft(row) {
            health({layout: {dock: row.tag, side: 0, bottom: 0}})
            chat.draft = user.text
            chat.messages = prior
            tap("inkMode")
            tap("fullInk")
            verify(!chat.contextReady && !control("chatPanel").enabled)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            verify(!chat.sent.length)
            const pad = control("inkSurface")
            mouseDrag(pad, 100, 100, 100, 50)
            verify(pad.pointCount > 1)
            const sketch = JSON.stringify(pad.snapshot())
            mouseClick(control("doneInk"))
            compare(JSON.stringify(pad.snapshot()), sketch)
            chooseReview()
            prepare("whole").reply(shown)
            tap("contextSendOnce")
            health()
            const paid = take("/v1/chat")
            compare(paid.body.messages.length, 1)
            compare(JSON.stringify(paid.body.messages[0].ink), sketch)
            verify(paid.body.review && paid.body.webSearch === undefined && paid.body.webEngine === undefined && !paid.body.documents)
            tap("typeMode")
            tap("key_q")
            paid.reply({error: "No response"}, 502)
            verify(chat.otherDraft && chat.otherDraft.reviewOnly && !chat.reviewOnly)
            tap("swapDraft")
            compare(chat.draft, user.text)
            compare(JSON.stringify(pad.snapshot()), sketch)
            compare(chat.otherDraft.text, "q")
            verify(chat.reviewOnly && !chat.otherDraft.reviewOnly)
            tap("closeChat")
            tap("chatTab")
            health()
            compare(control("send").text, "Review")
            tap("send")
            verify(control("contextSheet").active && !chat.sent.length)
            tap("contextOrdinary")
            verify(chat.canSend && !chat.reviewOnly && !chat.sent.length)
            compare(JSON.stringify(pad.snapshot()), sketch)
        }
        function test_reviewKeepsDetachedReader_data() { return [{tag: "side"}, {tag: "bottom"}] }
        function test_reviewKeepsDetachedReader(row) {
            health({layout: {dock: row.tag, side: 0, bottom: 0}})
            chat.draft = user.text
            const rows = []
            for (let i = 0; i < 12; ++i)
                rows.push({role: "user", text: "Old " + i}, {role: "assistant", text: "Long answer.\n".repeat(4)})
            chat.messages = rows
            tap("readMode")
            const list = control("transcript")
            tryVerify(() => list.atYEnd && list.contentHeight > 2 * list.height)
            const finger = touchEvent(list), y = Math.round(list.height / 2)
            finger.press(0, list, 80, y).commit()
            for (const dy of [15, 30, 45, 60, 75, 90]) {
                wait(20)
                finger.move(0, list, 80, y + dy).commit()
            }
            finger.release(0, list, 80, y + 90).commit()
            tryVerify(() => !list.moving && !list.parent.following && !list.atYEnd)
            const anchor = list.contentY
            chooseReview()
            prepare("whole").reply(shown)
            tap("contextCancel")
            discarded()
            waitForRendering(chat, 100)
            verify(!list.parent.following && Math.abs(list.contentY - anchor) < 2, "Review moved a detached reader")
            compare(chat.messages.length, 24)
        }
        function test_unavailable_data() {
            return [{tag: "old", extra: {documentPreview: false}}, {tag: "no-tools", extra: {documents: false}},
                    {tag: "off", extra: {documentAccess: {text: false, library: true, images: true}}}]
        }
        function test_unavailable(row) {
            health(row.extra)
            chat.draft = user.text
            tap("toolsButton")
            const button = control("contextReview")
            compare(button.visible, row.tag === "off")
            verify(!chat.contextReady && !button.enabled)
            tap("sheetBack")
        }
        function test_reviewNeverPromptsPendingWeb() {
            const pending = {webEngine: "exa", webSearch: false, webPending: true}
            health(pending)
            chat.draft = user.text
            chat.messages = prior
            compare(control("webSummary").text, "Web: Choose")
            verify(control("webDisclosure").text.includes("choose Exa"))
            verify(chat.web.needsChoice && !chat.web.allowed)
            // Reviewing saved content never opens the Exa choice sheet and
            // never sends Web fields, even while ordinary Web is pending.
            chooseReview()
            const x = prepare("whole")
            x.reply(shown)
            tap("contextSendOnce")
            health(pending)
            const paid = take("/v1/chat")
            compare(paid["X-InkBot-Web-Status"], undefined)
            compare(paid.body, {session, requestId: "d".repeat(32), messages: [user], review: {ticket, source: x.body.source}})
            verify(!chat.web.editing && chat.web.needsChoice && !chat.web.allowed)
            paid.reply({reply: "Reviewed without web."})
            verify(!chat.reviewOnly && chat.web.needsChoice && !chat.web.allowed)
            // A locked draft returns to the saved-content review sheet, never
            // the Exa prompt; changing Web state mid-health still fails closed.
            chat.draft = user.text
            chooseReview()
            prepare("whole").reply(shown)
            tap("contextCancel")
            discarded()
            verify(chat.reviewOnly && chat.web.needsChoice)
            compare(control("webSummary").text, "Web: not used")
            tap("send")
            verify(control("contextSheet").active && !chat.web.editing && !chat.sent.length)
            prepare("whole").reply(shown)
            tap("contextSendOnce")
            health({webEngine: "exa", webSearch: false, webPending: false})
            discarded()
            verify(!chat.request && !chat.preparing && !control("contextSheet").active && chat.reviewOnly)
            verify(control("chatError").text.includes("Web access changed"))
        }
    }
}
