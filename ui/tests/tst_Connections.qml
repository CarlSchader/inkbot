// Synthetic profiles and native Qt gestures. No network, credentials or production service.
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
        name: "Connections"
        when: windowShown
        property var chat
        property var panel
        readonly property string first: "a".repeat(32)
        readonly property string second: "b".repeat(32)
        readonly property string ticket: "c".repeat(32)
        readonly property string draft: "Unsent notebook question"
        function control(name) {
            const button = findChild(chat, name)
            verify(!!button, name)
            return button
        }
        function take(action) {
            const r = chat.sent.shift()
            verify(!!r, "Missing " + action + " at " + panel.step + "/" + panel.target)
            compare(r["X-InkBot-Connections"], "1")
            if (action === "health") {
                compare(r.method, "GET")
                compare(r.path, "http://127.0.0.1:47831/health")
                compare(r["X-InkBot-Web"], "2")
                compare(r["X-InkBot-Context"], "1")
            } else {
                compare(r.path, "http://127.0.0.1:47831/v1/connections")
                compare(r.method, "POST")
                compare(r["Content-Type"], "application/json")
                compare(r.data.action, action)
                compare(r.data.session, first)
            }
            return r
        }
        function health(extra = {}) {
            take("health").reply(Object.assign({ok: true, provider: "demo", demo: true, session: first,
                version: "0.14.1", updates: false, connections: true}, extra))
        }
        function init() {
            host.width = 1404
            host.height = 1872
            paper.document = {id: "11111111-1111-4111-8111-111111111111", visibleName: "Test", pageCount: 3}
            paper.page = 0
            chat = createTemporaryObject(overlay, host)
            panel = control("providerPanel")
            chat.opened = true
            chat.draft = draft
        }
        function cleanup() {
            chat.opened = false
            compare(chat.sent.length, 0, "Unexpected request")
        }
        function inside(name) {
            const button = control(name)
            const container = control("chatPanel")
            const pt = button.mapToItem(container, 0, 0)
            verify(button.visible && button.width > 0 && button.height > 0 && pt.x >= -1 && pt.y >= -1
                   && pt.x + button.width <= container.width + 1 && pt.y + button.height <= container.height + 1,
                   name + " outside panel " + pt + " " + button.width + "x" + button.height)
            return button
        }
        function tap(name) {
            waitForRendering(chat, 42)
            const button = inside(name)
            verify(button.enabled, name + " disabled at " + panel.step)
            mouseClick(button)
        }
        function choose(provider) {
            tap("providerButton")
            verify(chat.showModel && !chat.composing)
            tap("connectionsButton")
            verify(!chat.showModel)
            verify(panel.visible && !chat.composing && !chat.canSend)
            compare(chat.sent.length, 0)
            tap("connection_" + provider)
            const r = take("review")
            compare(r.data.provider, provider)
            return r
        }
        function add(provider) {
            choose(provider).reply({error: "do not echo"}, 404)
            compare(panel.step, "missing")
            tap("connectionNext")
            const req = take("create")
            compare(req.data.provider, provider)
            req.reply({ticket: ticket})
        }
        function type(value) {
            for (const c of value) panel.press(c)
        }
        function toKey() {
            add("openai")
            type("gpt-5")
            tap("connectionNext")
            compare(panel.step, "options")
            verify(control("connectionInfo").text.includes("Exa") && !control("connectionInfo").text.includes("DuckDuckGo"))
            verify(!panel.tools)
            tap("connectionNext")
            compare(panel.step, "key")
        }
        function test_newAPI() {
            health()
            toKey()
            const field = control("connectionField")
            compare(field.echoMode, TextInput.Password)
            verify(field.readOnly && !field.activeFocus && field.Accessible.ignored)
            verify(!field.Accessible.name && !field.Accessible.description)
            verify(!!(field.inputMethodHints & Qt.ImhSensitiveData) && !!(field.inputMethodHints & Qt.ImhNoPredictiveText))
            tap("privateKey0") // q
            tap("privateKey30") // Shift
            tap("privateKey1") // W
            tap("privateKey31") // 123
            tap("privateKey4") // 5
            keyClick(Qt.Key_X)
            keyClick(Qt.Key_Backspace)
            compare(panel.length, 3)
            for (const mod of [Qt.ControlModifier, Qt.MetaModifier]) {
                for (const key of [Qt.Key_A, Qt.Key_C, Qt.Key_X, Qt.Key_V, Qt.Key_Z, Qt.Key_Return]) keyClick(key, mod)
            }
            compare(panel.length, 3)
            compare(field.text, "•••")
            verify(!field.displayText.includes("qW5") && !field.canUndo && !field.canRedo)
            compare(chat.draft, draft)
            compare(chat.sent.length, 0)
            tap("connectionNext")
            const save = take("save")
            compare(save.data, {session: first, action: "save", ticket: ticket, settings: {model: "gpt-5", api_key: "qW5", tools: false}})
            verify(!panel.typeSecret && !panel.length && !field.text && !panel.ticket)
            save.reply({saved: true})
            compare(panel.step, "saved")
            compare(chat.provider, "demo")
            compare(chat.draft, draft)
            compare(chat.sent.length, 0)
            tap("connectionNext")
            take("review").reply({provider: "openai", model: "gpt-5", tools: false, ticket: ticket})
            compare(panel.step, "review")
            const warning = control("connectionInfo").text
            verify(warning.includes("separate") && warning.includes("unencrypted") && warning.includes("lost"))
            tap("connectionNext")
            const confirm = take("confirm")
            compare(confirm.data, {session: first, action: "confirm", ticket: ticket})
            compare(chat.draft, draft)
            confirm.reply({session: second})
            health({provider: "openai", demo: false, session: second})
            compare(chat.provider, "openai")
            compare(chat.session, second)
            verify(!panel.visible && !chat.draft && !chat.messages.length && !chat.attachView)
        }
        function test_customHTTP() {
            health()
            add("custom")
            for (const bad of ["http://example.invalid", "http://8.8.8.8", "https://user@host", "https://a/../b", "https://127.1", "http://127.0.0.1?token=x"]) {
                type(bad)
                verify(!control("connectionNext").enabled, bad)
                panel.press("Clear")
            }
            type("http://127.0.0.1:1234/v1")
            tap("connectionNext")
            type("qwen3")
            tap("connectionNext")
            verify(control("connectionInfo").text.includes("Unencrypted HTTP"))
            verify(!control("connectionNext").enabled && !panel.typeSecret)
            tap("connectionHTTP")
            tap("connectionStreaming")
            tap("connectionNext")
            tap("connectionNext")
            const save = take("save")
            compare(save.data.settings, {model: "qwen3", api_key: "", base_url: "http://127.0.0.1:1234/v1", allow_http: true, disable_streaming: true, tools: false})
            save.reply({error: "private-test"}, 503)
            verify(!control("connectionInfo").text.includes("private-test"))
            tap("connectionBack")
            compare(chat.draft, draft)
            compare(chat.provider, "demo")
        }
        function test_cancel_data() { return ["escape", "back", "close", "rotation", "page", "session", "held", "expired"].map(tag => ({tag})) }
        function test_cancel(row) {
            health()
            toKey()
            type("not-a-real-key")
            if (row.tag === "escape") keyClick(Qt.Key_Escape)
            if (row.tag === "back") tap("connectionBack")
            if (row.tag === "close") chat.opened = false
            if (row.tag === "expired") control("connectionExpiry").triggered()
            if (row.tag === "page") ++paper.page
            if (row.tag === "rotation") { host.width = 1872; host.height = 1404 }
            if (row.tag === "rotation" || row.tag === "page" || row.tag === "expired") {
                tryCompare(panel, "step", "error")
                keyClick(Qt.Key_Q)
                compare(chat.draft, draft, "Keystrokes leaked into the chat after cancellation")
                tap("connectionBack")
            }
            if (row.tag === "session") chat.session = second
            if (row.tag === "held") {
                const next = inside("connectionNext")
                mousePress(next)
                keyClick(Qt.Key_Z)
                mouseRelease(next)
                compare(chat.sent.length, 0)
                keyClick(Qt.Key_Escape)
            }
            tryVerify(() => !panel.visible)
            verify(!panel.typeSecret && !panel.length && !panel.model && !panel.address)
            compare(take("cancel").data, {session: first, action: "cancel", ticket: ticket})
            if (!chat.opened) { chat.opened = true; health() }
            keyClick(Qt.Key_K)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(chat.draft, draft, "Trailing input crossed into chat")
            compare(chat.sent.length, 0)
            tap("typeMode")
            keyClick(Qt.Key_K)
            compare(chat.draft.length, draft.length + 1, "Explicit Type did not restore normal typing")
        }
        function test_disconnected() {
            health()
            choose("chatgpt").reply({}, 404)
            verify(control("connectionInfo").text.includes("computer"))
            verify(!control("connectionNext").visible)
            tap("connectionBack")
            choose("chatgpt").reply({provider:"chatgpt", ticket:ticket, model:"gpt-5", tools:true})
            tap("connectionNext")
            take("confirm").reply({}, 0)
            compare(chat.draft, draft)
            health()
            compare(chat.draft, draft)
            compare(chat.provider, "demo")
            verify(!panel.visible)
        }
        function test_sizes_data() {
            return [{tag: "narrow", w: 480, h: 720, dock: "side"}, {tag: "move", w: 954, h: 1696, dock: "side"},
                    {tag: "flat", w: 576, h: 576, dock: "bottom"}, {tag: "landscape", w: 1872, h: 1404, dock: "bottom"},
                    {tag: "pro", w: 1620, h: 2160, dock: "bottom"}]
        }
        function test_sizes(row) {
            host.width = row.w
            host.height = row.h
            health({layout: {dock: row.dock, side: 1, bottom: 1}})
            compare(chat.bottomDocked, row.dock === "bottom")
            toKey()
            waitForRendering(chat, 50)
            for (let i = 0; i < 35; ++i) inside("privateKey" + i)
            const field = inside("connectionField")
            inside("connectionBack")
            inside("connectionNext")
            const body = control("connectionBody")
            verify(body.height > 0 && field.mapToItem(panel, 0, 0).y >= body.y + body.height)
            tap("privateKey0")
            keyClick(Qt.Key_Escape)
            take("cancel")
            compare(chat.draft, draft)
        }
        function test_heldUseAndLateCallbacks() {
            health()
            const review = choose("openrouter")
            keyClick(Qt.Key_Escape)
            verify(review.aborted)
            review.reply({provider:"openrouter", model:"example/model", ticket:ticket, tools:true})
            verify(!panel.visible && !panel.ticket)
            choose("openrouter").reply({provider:"openrouter", model:"example/model", ticket:ticket, tools:true})
            const next = inside("connectionNext")
            mousePress(next)
            ++paper.page
            mouseRelease(next)
            tryCompare(panel, "visible", false)
            compare(take("cancel").data.ticket, ticket)
            compare(chat.session, first)
            compare(chat.draft, draft)
        }
        function test_malformedAndBusy() {
            health()
            choose("openai").reply({provider: "openai", model: "sk-private", ticket: ticket, tools: true})
            compare(panel.step, "error")
            verify(!control("connectionInfo").text.includes("private"))
            take("cancel")
            tap("connectionBack")
            choose("openai").reply({error:"private"}, 423)
            compare(panel.step, "error")
            verify(!control("connectionInfo").text.includes("private"))
            tap("connectionBack")
            compare(chat.draft, draft)
        }
        function test_unsavedDisclosure_data() {
            return ["stale", "quota", "retry", "off", "parked", "review", "reviewOnly", "saved"].map(tag => ({tag}))
        }
        function test_unsavedDisclosure(row) {
            chat.draft = ""
            health({history: true, historyThreads: true})
            const load = chat.sent.shift()
            compare(load.data.action, "load")
            const pair = [{role: "user", text: "First"}, {role: "assistant", text: "Answer"}]
            load.reply({remember: row.tag !== "off", revision: "d".repeat(32), thread: row.tag === "saved" ? "e".repeat(32) : "",
                        messages: row.tag === "saved" ? pair : []})
            if (row.tag === "parked") chat.otherDraft = {text: "Parked"}
            else if (row.tag === "review") chat.reviewDraft = true
            else if (row.tag === "reviewOnly") chat.reviewOnly = true
            else if (row.tag !== "saved") {
                chat.messages = pair
                chat.history.append(pair[0], pair[1], 1, "")
                if (row.tag !== "off") {
                    const append = chat.sent.shift()
                    compare(append.data.action, "append")
                    append.reply({}, row.tag === "stale" ? 410 : row.tag === "quota" ? 507 : 503)
                    if (row.tag === "quota") {
                        chat.messages = pair.concat(pair)
                        chat.history.append(pair[0], pair[1], 1, "")
                        verify(chat.history.localOnly && !chat.history.unsaved)
                    }
                }
            }
            if (row.tag === "retry") {
                tap("providerButton")
                tap("connectionsButton")
                verify(!panel.visible && !!chat.history.unsaved && chat.errorText.includes("unsaved"))
                return
            }
            const before = JSON.stringify(chat.messages)
            choose("openai").reply({provider: "openai", ticket: ticket, tools: false})
            const warn = control("connectionInfo").text.includes("unsaved replies here will be lost")
            tap("connectionNext")
            take("confirm").reply({}, 423)
            tap("connectionBack")
            compare(JSON.stringify(chat.messages), before, "A failed switch must not discard a reply")
            if (row.tag === "parked") compare(chat.otherDraft.text, "Parked")
            if (row.tag === "reviewOnly") verify(chat.reviewOnly)
            compare(warn, row.tag !== "saved")
        }
        function test_scrollAndConfirm() {
            host.width = 576
            host.height = 576
            health({layout: {dock: "bottom", side: 0, bottom: 1}})
            const label = "a-".repeat(25) + "host"
            choose("custom").reply({provider: "custom", ticket: ticket, tools: true,
                authority: label + "." + label + ".invalid", model: "llama-" + "large-model-".repeat(10)})
            compare(panel.step, "review")
            // Ensure overflow regardless of the host's fallback font metrics.
            control("connectionInfo").font.pixelSize = 2 * panel.em
            const body = control("connectionBody"), next = control("connectionNext")
            tryVerify(() => body.contentHeight > body.height)
            verify(!next.enabled, "Use requires reading the disclosure")
            body.contentY = body.contentHeight - body.height
            tryVerify(() => next.enabled)
            mousePress(next)
            body.contentY = 0
            body.contentY = body.contentHeight - body.height
            mouseRelease(next)
            compare(chat.sent.length, 0)
            tap("connectionNext")
            take("confirm").reply({}, 423)
            compare(chat.draft, draft)
            tap("connectionBack")
        }
        function test_providerDetails_data() {
            return [{tag: "legacy", capable: false, dock: "side"}, {tag: "narrow", capable: true, dock: "side"},
                    {tag: "short", capable: true, dock: "bottom"}]
        }
        function test_providerDetails(row) {
            host.width = row.dock === "side" ? 480 : 576
            host.height = 576
            const model = "vendor/" + "example-".repeat(30) + "model"
            health({connections: row.capable, provider: "openrouter", demo: false, openRouterModel: model,
                    layout: {dock: row.dock, side: 1, bottom: 1}})
            tap("providerButton")
            waitForRendering(chat, 60)
            compare(inside("modelId").text, model)
            compare(inside("providerDetail").text, "Active model ID or alias")
            compare(control("connectionsButton").visible, row.capable)
            if (row.capable) {
                const button = inside("connectionsButton")
                verify(button.mapToItem(control("modelId"), 0, 0).y >= control("modelId").height)
                tap("connectionsButton")
                verify(panel.visible && !chat.showModel)
                verify(control("connectionInfo").text.includes(model))
                tap("connectionBack")
            } else {
                tap("modelBack")
                chat.openConnections()
                verify(!panel.visible)
            }
            compare(chat.draft, draft)
            tap("menuButton")
            verify(!control("connectionsButton").visible)
            chat.openConnections()
            verify(!panel.visible && chat.sheet === "menu")
            tap("sheetBack")
        }
        function test_expandedInkIsolation() {
            health()
            tap("inkMode")
            const pad = control("inkSurface")
            mouseDrag(pad, 20, 20, 50, 70)
            const ink = JSON.stringify(pad.snapshot())
            tap("fullInk")
            verify(control("inkSheet").visible && !control("providerButton").enabled)
            chat.openConnections()
            verify(!panel.visible)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !control("inkSheet").visible)
            choose("openai").reply({provider: "openai", ticket: ticket, tools: false})
            verify(!control("fullInk").visible && !control("providerButton").visible)
            verify(control("connectionInfo").text.includes("unsaved replies here will be lost"))
            tap("connectionNext")
            take("confirm").reply({}, 423)
            tap("connectionBack")
            compare(chat.mode, "ink")
            compare(JSON.stringify(pad.snapshot()), ink)
            compare(chat.draft, draft)
            compare(chat.session, first)
        }
        function test_heldAcrossFocus_data() { return [{tag: "key"}, {tag: "use"}] }
        function test_heldAcrossFocus(row) {
            health()
            if (row.tag === "key") {
                toKey()
                type("synthetic")
            } else {
                choose("openai").reply({provider: "openai", ticket: ticket, tools: true})
            }
            waitForRendering(chat, 45)
            const target = inside(row.tag === "key" ? "privateKey0" : "connectionNext")
            // A real release still arrives at the old coordinates even if
            // focus loss destroyed the editor and its keyboard delegates.
            const pt = target.mapToItem(host, target.width / 2, target.height / 2)
            mousePress(host, pt.x, pt.y)
            verify(target.pressed)
            paper.forceActiveFocus()
            verify(!chat.activeFocus)
            chat.forceActiveFocus()
            mouseRelease(host, pt.x, pt.y)
            verify(!panel.typeSecret && !panel.length, "Entry survived focus loss")
            compare(take("cancel").data.ticket, ticket)
            if (panel.visible) tap("connectionBack")
            if (row.tag === "key") keyClick(Qt.Key_Q)
            compare(chat.draft, draft)
            compare(chat.session, first)
        }
        function test_lostAckNewProfile() {
            health()
            choose("openai").reply({provider: "openai", ticket: ticket, tools: true})
            tap("connectionNext")
            take("confirm").reply({}, 0)
            health({provider: "openai", demo: false, session: second})
            compare(chat.bridgeState, "changed")
            verify(!chat.canSend && !panel.visible)
            compare(chat.draft, draft)
            compare(chat.provider, "demo")
            compare(chat.session, first)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(chat.sent.length, 0)
        }
        function test_reviewWebAndDeferredLayout() {
            health({provider: "openai", demo: false, documents: true, documentPreview: true,
                    documentAccess: {text: true, library: false, images: false},
                    webEngine: "exa", webSearch: false, webPending: true})
            verify(chat.contextSupported && chat.web.needsChoice)

            // Saved-content review sheet must block Connections.
            verify(chat.openContextReview())
            const contextSheet = control("contextSheet")
            verify(contextSheet.active && !panel.active)
            chat.openConnections()
            verify(!panel.visible)
            chat.dismissContext()
            verify(!contextSheet.active && panel.active)

            // Hidden ProviderPanel stays untouched across dock switches and snaps on open.
            let emChanges = 0, widthChanges = 0
            panel.emChanged.connect(() => ++emChanges)
            panel.widthChanged.connect(() => ++widthChanges)
            chat.bottomDocked = true
            waitForRendering(chat, 50)
            compare(emChanges, 0, "Hidden ProviderPanel em changed on dock switch")
            compare(widthChanges, 0, "Hidden ProviderPanel width changed on dock switch")

            // Switching to demo clears reviewOnly, contextSupported, and Exa Web state.
            chat.reviewOnly = true
            choose("demo").reply({provider: "demo", ticket: ticket, tools: false})
            const container = control("chatPanel")
            compare(panel.width, container.innerWidth)
            compare(panel.em, container.menuEm)
            verify(control("connectionInfo").text.includes("unsaved replies here will be lost"))
            tap("connectionNext")
            take("confirm").reply({session: second})
            verify(!chat.reviewOnly && !chat.contextSupported && !chat.web.available)
            health({provider: "demo", demo: true, session: second})
            compare(chat.provider, "demo")
            compare(chat.session, second)
            verify(!chat.reviewOnly && !chat.contextSupported && !chat.web.available && !chat.draft)
        }
        function test_customProfilesAndTestProbe() {
            health({customProfiles: true})
            verify(chat.customProfilesSupported)
            tap("providerButton")
            tap("connectionsButton")
            verify(panel.visible && panel.step === "pick")
            // Non-sending active connection probe from pick screen.
            tap("connectionTestActive")
            const probeActive = take("test")
            compare(probeActive.data, {session: first, action: "test", provider: "demo"})
            probeActive.reply({ok: true, reachable: true, status: "Offline demo ready"})
            const activeStatus = inside("connectionTestStatus")
            verify(activeStatus.text.includes("OK") && activeStatus.text.includes("Offline demo ready"))

            // Open custom servers list.
            tap("connection_custom")
            take("list_custom").reply({
                active: "demo", defaultSaved: false, limit: 8,
                presets: [{provider: "custom:ollama", name: "ollama", model: "llama3", authority: "127.0.0.1:11434",
                           insecureHTTP: true, tools: false, streaming: true}]
            })
            compare(panel.step, "customs")
            inside("customDefault")
            inside("customPreset_ollama")
            tap("customAdd")
            compare(panel.step, "name")
            // Duplicate name must be rejected.
            type("ollama")
            verify(!control("connectionNext").enabled)
            panel.press("Clear")
            type("spark")
            verify(control("connectionNext").enabled)
            tap("connectionNext")
            const createReq = take("create")
            compare(createReq.data, {session: first, action: "create", provider: "custom:spark"})
            createReq.reply({ticket: ticket})
            compare(panel.step, "address")
            type("http://100.64.0.5:11434/v1")
            tap("connectionNext")
            compare(panel.step, "model")
            type("qwen3-32b")
            tap("connectionNext")
            compare(panel.step, "options")
            tap("connectionHTTP")
            // Stepper + exact bounded entry for timeout_seconds (30..600) and max_tokens (256..16384).
            tap("connectionTimeoutUp")
            compare(panel.timeoutSeconds, 30)
            tap("connectionTimeout")
            compare(panel.step, "timeout")
            panel.press("Clear")
            type("15")
            verify(!control("connectionNext").enabled)
            panel.press("Clear")
            type("601")
            verify(!control("connectionNext").enabled)
            panel.press("Clear")
            type("300")
            tap("connectionNext")
            compare(panel.step, "options")
            compare(panel.timeoutSeconds, 300)
            verify(control("connectionTimeout").text.includes("300s"))

            tap("connectionMaxTokens")
            compare(panel.step, "max_tokens")
            panel.press("Clear")
            type("100")
            verify(!control("connectionNext").enabled)
            panel.press("Clear")
            type("20000")
            verify(!control("connectionNext").enabled)
            panel.press("Clear")
            type("4096")
            tap("connectionNext")
            compare(panel.step, "options")
            compare(panel.maxTokens, 4096)
            verify(control("connectionMaxTokens").text.includes("4096"))

            // Masked API key entry & save.
            tap("connectionNext")
            compare(panel.step, "key")
            const field = control("connectionField")
            compare(field.echoMode, TextInput.Password)
            verify(field.readOnly && field.Accessible.ignored)
            type("k9z")
            compare(field.text, "•••")
            tap("connectionNext")
            const save = take("save")
            compare(save.data, {
                session: first, action: "save", ticket: ticket,
                settings: {model: "qwen3-32b", api_key: "k9z", tools: false, base_url: "http://100.64.0.5:11434/v1",
                           allow_http: true, disable_streaming: false, timeout_seconds: 300, max_tokens: 4096}
            })
            verify(!panel.typeSecret && !panel.length && !field.text && panel.timeoutSeconds === 0 && panel.maxTokens === 0)
            save.reply({saved: true})
            compare(panel.step, "saved")

            // Review saved profile, run non-sending Test connection, then Confirm switch with same ticket!
            tap("connectionNext")
            const rev = take("review")
            compare(rev.data, {session: first, action: "review", provider: "custom:spark"})
            rev.reply({
                provider: "custom:spark", model: "qwen3-32b", authority: "100.64.0.5:11434",
                insecureHTTP: true, tools: false, timeoutSeconds: 300, maxTokens: 4096, ticket: ticket
            })
            compare(panel.step, "review")
            const info = control("connectionInfo").text
            verify(info.includes("Timeout: 300s") && info.includes("Max tokens: 4096") && info.includes("http://100.64.0.5:11434"))
            tap("connectionTest")
            const probe = take("test")
            compare(probe.data, {session: first, action: "test", provider: "custom:spark"})
            probe.reply({ok: true, reachable: true, modelCount: 2, modelFound: true, latencyMs: 38,
                         status: "Connected · 2 models available (configured model found)."})
            const statusText = inside("connectionTestStatus").text
            compare(statusText, "OK · Connected · 2 models available (configured model found). · 38 ms")
            // Also check empty-status synthesis fallback without consuming ticket.
            tap("connectionTest")
            take("test").reply({ok: true, reachable: true, modelCount: 2, modelFound: true, latencyMs: 12, status: ""})
            compare(inside("connectionTestStatus").text, "OK · Connection ready. · 2 models · model found · 12 ms")
            compare(panel.ticket, ticket, "Test connection must preserve the pending review ticket")
            tap("connectionNext")
            const conf = take("confirm")
            compare(conf.data, {session: first, action: "confirm", ticket: ticket})
            conf.reply({session: second})

            // Verify /health restores customName, customModel, and scaled chatTimeoutMs.
            const h2 = chat.sent.shift()
            compare(h2["X-InkBot-Custom"], "1")
            h2.reply({ok: true, provider: "custom", demo: false, session: second, version: "0.16.0",
                      updates: false, connections: true, customProfiles: true, customName: "spark",
                      customModel: "qwen3-32b", chatTimeoutSeconds: 300})
            compare(chat.provider, "custom")
            compare(chat.customName, "spark")
            compare(chat.customModel, "qwen3-32b")
            compare(chat.chatTimeoutMs, 315000)
            compare(control("modelLabel").text, "spark · qwen3-32b")

            // While active on custom:spark, connection_custom remains enabled and tapping active
            // customPreset_spark opens local review (no HTTP review/409) with full-width Test connection.
            tap("providerButton")
            compare(control("providerDetail").text, "Custom profile: spark")
            compare(control("modelId").text, "qwen3-32b")
            tap("connectionsButton")
            verify(control("connection_custom").enabled)
            tap("connection_custom")
            const list2 = chat.sent.shift()
            compare(list2.data, {session: second, action: "list_custom"})
            list2.reply({
                active: "custom:spark", defaultSaved: false, limit: 8,
                presets: [
                    {provider: "custom:spark", name: "spark", model: "qwen3-32b", authority: "100.64.0.5:11434",
                     insecureHTTP: true, tools: false, streaming: true, timeoutSeconds: 300, maxTokens: 4096},
                    {provider: "custom:ollama", name: "ollama", model: "llama3", authority: "127.0.0.1:11434",
                     insecureHTTP: true, tools: false, streaming: true}
                ]
            })
            verify(control("customDefault").enabled)
            tap("customPreset_spark")
            compare(chat.sent.length, 0, "Active custom preset must open locally without triggering 409 review")
            compare(panel.step, "review")
            compare(control("connectionBack").text, "Back")
            verify(!control("connectionNext").visible, "Active profile must not offer redundant switch")
            verify(!control("connectionDelete").visible, "Active profile must not offer delete")
            verify(inside("connectionTest").enabled)
            tap("connectionTest")
            const activeProbe = chat.sent.shift()
            compare(activeProbe.data, {session: second, action: "test", provider: "custom:spark"})
            activeProbe.reply({ok: true, reachable: true, modelCount: 2, modelFound: true, latencyMs: 19,
                               status: "Connected · 2 models available (configured model found)."})
            compare(inside("connectionTestStatus").text, "OK · Connected · 2 models available (configured model found). · 19 ms")
            tap("connectionBack")
            compare(panel.step, "customs")
            compare(chat.sent.length, 0)

            // Delete inactive preset with 2-tap confirmation.
            tap("customPreset_ollama")
            chat.sent.shift().reply({provider: "custom:ollama", model: "llama3", authority: "127.0.0.1:11434",
                                     insecureHTTP: true, tools: false, ticket: ticket})
            tap("connectionDelete")
            tap("connectionDeleteConfirm")
            compare(chat.sent.shift().data, {session: second, action: "cancel", ticket: ticket})
            const delReq = chat.sent.shift()
            compare(delReq.data, {session: second, action: "delete_custom", provider: "custom:ollama"})
            delReq.reply({ok: true})
            chat.sent.shift().reply({active: "custom", defaultSaved: true, limit: 8, presets: []})
            compare(panel.step, "customs")
            verify(!control("customDefault").enabled, "Active default custom server must be disabled in customs list")
            tap("connectionBack")
            tap("connectionBack")
            verify(!panel.visible)
        }
        function test_customResizeSecretWipe() {
            health({customProfiles: true})
            tap("providerButton")
            tap("connectionsButton")
            tap("connection_custom")
            take("list_custom").reply({active: "demo", defaultSaved: false, limit: 8, presets: []})
            tap("customAdd")
            type("spark")
            tap("connectionNext")
            take("create").reply({ticket: ticket})
            type("https://spark.local/v1")
            tap("connectionNext")
            type("qwen3")
            tap("connectionNext")
            tap("connectionTimeoutUp")
            tap("connectionNext")
            compare(panel.step, "key")
            type("topsecret-key")
            compare(panel.length, 13)
            // Live resize during key entry must wipe secret and block trailing keys.
            host.width = 1872
            host.height = 1404
            tryCompare(panel, "step", "error")
            verify(!panel.typeSecret && panel.length === 0 && panel.timeoutSeconds === 0 && panel.customSlug === "")
            keyClick(Qt.Key_X)
            compare(chat.draft, draft, "Keystroke leaked after live-resize wipe")
            take("cancel")
            tap("connectionBack")
            verify(!panel.visible)
        }
    }
}
