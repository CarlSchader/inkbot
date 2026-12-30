import QtQuick 2.15

// All release work belongs to the local bridge. This panel never gets page,
// conversation or account data, or follows links from the release notes.
Item {
    id: panel
    objectName: "updatePanel"
    required property int em
    required property var makeRequest
    required property bool active
    signal staleSession()
    signal recheck()
    property bool editing: false
    visible: editing

    property string version: ""
    property bool supported: false
    property bool demo: false
    property string session: ""
    property var info: null
    property var request: null
    property string action: ""
    property string failure: ""
    property bool saved: false
    property bool installing: false
    property bool recovery: false
    property bool resultOnly: false
    readonly property bool pending: request !== null
    readonly property string stateName: installing ? "installing" : failure ? "error" : info ? info.state : "idle"
    readonly property bool offered: stateName === "available"
    readonly property bool preparing: stateName === "downloading" || action === "download"
    readonly property bool ready: stateName === "ready"
    readonly property bool automatic: !!info && info.automatic === true && !demo
    readonly property bool notify: !!info && info.notify === true && automatic
    readonly property bool notice: ready || (offered && notify)
    readonly property bool settings: supported && !resultOnly && !preparing && !ready && !installing
    readonly property int gap: Math.round(em * 0.55)
    readonly property int buttonHeight: Math.round(em * 2.25)
    readonly property real half: (width - gap) / 2

    function validVersion(text) {
        return typeof text === "string" && /^(0|[1-9][0-9]{0,9})(\.(0|[1-9][0-9]{0,9})){2}$/.test(text)
                && text.split(".").every(part => Number(part) <= 4294967295)
    }

    function newer(latest) {
        if (!validVersion(latest))
            return false
        const a = latest.split("."), b = version.split(".")
        for (let i = 0; i < 3; i++) {
            if (a[i] !== b[i])
                return Number(a[i]) > Number(b[i])
        }
        return false
    }

    function plain(text, limit = 360) {
        return typeof text === "string" ? text.slice(0, limit)
            .replace(/[\x00-\x09\x0b-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g, " ").trim() : ""
    }

    function detach() {
        deadline.stop()
        const xhr = request
        request = null
        action = ""
        if (xhr && xhr.readyState !== XMLHttpRequest.DONE)
            xhr.abort()
    }

    function reset() {
        detach()
        recoveryDelay.stop()
        editing = saved = installing = recovery = supported = resultOnly = false
        info = null
        session = version = failure = ""
    }

    // Only called after a non-submit health check has validated the provider
    // and session. A legacy bridge has no version/capability, not an error.
    function identify(health, opening, receipt = false) {
        if (installing) {
            if (health.updates === true && session === health.session && version === health.version)
                post("status")
            else
                unreachable()
            return
        }
        reset()
        if (!validVersion(health.version) || typeof health.updates !== "boolean")
            return
        resultOnly = editing = receipt
        version = health.version
        session = health.session
        supported = health.updates
        demo = health.demo
        if (supported)
            post(opening && !demo ? "open" : "status")
    }

    function back() {
        if (installing)
            return
        if (ready || preparing) {
            post("cancel")
            return
        }
        saved = editing = false
    }

    function waitForRestart() {
        info = null
        saved = recovery = false
        installing = editing = true
        recoveryDelay.restart()
    }

    function unreachable() {
        installing = supported = false
        info = null
        failure = "Could not confirm the restart. Check the InkBot bridge from your computer, then reopen InkBot."
    }

    function accept(result, operation) {
        const states = ["idle", "checking", "current", "available", "downloading", "ready", "installing", "error"]
        if (!result || result.current !== version || !states.includes(result.state)
                || typeof result.automatic !== "boolean" || typeof result.notify !== "boolean"
                || (["available", "downloading", "ready"].includes(result.state) && !newer(result.latest))
                || (result.state === "ready" && (typeof result.ticket !== "string" || !/^[0-9a-f]{32}$/.test(result.ticket))))
            return false
        if (resultOnly) {
            // After a bridge switch the previous conversation is locked. Keep
            // only the local outcome, never a ticket, offer or preference.
            failure = ""
            info = {state: "idle", lastResult: plain(result.lastResult)}
            return true
        }
        if (result.state === "installing") {
            waitForRestart()
            return true
        }
        // A check never approves installation; every new receipt starts with
        // the separate save-work confirmation unselected.
        saved = installing = false
        failure = ""
        info = result
        if (operation === "later" && result.state !== "error")
            editing = false
        return true
    }

    function finish(operation, status, text) {
        detach()
        if (status === 409) {
            reset()
            staleSession()
            return
        }
        let result = null
        try { result = JSON.parse(text) } catch (error) { /* no valid status */ }
        // The bridge may exit before its HTTP response arrives. Even an
        // acknowledged handoff is not proof of a successful installation.
        if (operation === "install" && (status === 200 || !status || status >= 500 || !result)) {
            waitForRestart()
            return
        }
        if (status === 200 && accept(result, operation))
            return
        if (operation === "status" && installing) {
            unreachable()
            return
        }
        saved = installing = false
        info = null
        failure = plain(result && result.error) || "Could not check update status. Close and reopen InkBot to try again."
    }

    function post(operation) {
        if (!active || !supported || !session || pending || ((installing || resultOnly) && operation !== "status"))
            return
        if (!editing && operation !== "open" && operation !== "status")
            return
        const body = {session: session, action: operation}
        if (operation === "download" || operation === "install") {
            if (operation === "download" ? !offered : !ready || !saved)
                return
            body.version = info.latest
            if (operation === "install") {
                body.ticket = info.ticket
                info = null
                saved = false
                installing = true
            }
        }
        const xhr = makeRequest()
        request = xhr
        action = operation
        deadline.restart()
        xhr.onreadystatechange = function() {
            if (xhr === request && xhr.readyState === XMLHttpRequest.DONE)
                finish(operation, xhr.status, xhr.responseText)
        }
        try {
            xhr.open("POST", "http://127.0.0.1:47831/v1/update")
            xhr.setRequestHeader("Content-Type", "application/json")
            xhr.send(JSON.stringify(body))
        } catch (error) {
            finish(operation, 0, "")
        }
    }

    function syncLayout() {
        top.forceLayout()
        description.forceLayout()
        footer.forceLayout()
    }

    onActiveChanged: if (!active) reset()
    Component.onDestruction: detach()
    Timer {
        id: deadline
        interval: panel.action === "install" ? 30000 : 5000
        onTriggered: if (panel.pending) panel.finish(panel.action, 0, "")
    }
    Timer {
        interval: 800
        repeat: true
        running: panel.active && (panel.stateName === "checking" || panel.stateName === "downloading")
        onTriggered: panel.post("status")
    }
    Timer {
        id: recoveryDelay
        interval: 30000
        onTriggered: panel.recovery = true
    }

    Column {
        id: top
        width: parent.width
        spacing: panel.gap
        Item {
            width: parent.width
            height: panel.buttonHeight
            Text {
                height: parent.height
                text: "Updates"
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: Math.round(panel.em * 1.4)
                font.weight: Font.DemiBold
            }
            KeyButton {
                objectName: "updateBack"
                visible: !panel.installing && !panel.preparing && !panel.ready
                anchors.right: parent.right
                width: Math.round(panel.em * 4.5)
                height: parent.height
                text: "Back"
                onClicked: panel.back()
            }
        }
        Text {
            objectName: "updateVersion"
            width: parent.width
            text: "Installed: InkBot " + panel.version
            textFormat: Text.PlainText
            font.pixelSize: panel.em
            wrapMode: Text.Wrap
        }
        Row {
            visible: panel.settings
            spacing: panel.gap
            KeyButton {
                objectName: "updateAutomatic"
                width: panel.half
                height: panel.buttonHeight
                visible: !panel.demo
                enabled: !!panel.info && !panel.pending
                selected: panel.automatic
                text: !panel.info ? "Daily checks" : selected ? "Daily checks: On" : "Daily checks: Off"
                onClicked: panel.post(selected ? "disable" : "enable")
            }
            KeyButton {
                objectName: "updateCheck"
                width: panel.demo ? panel.width : panel.half
                height: panel.buttonHeight
                enabled: !panel.pending && panel.stateName !== "checking"
                text: "Check for updates"
                onClicked: panel.post("check")
            }
        }
        Text {
            visible: panel.settings
            width: parent.width
            text: panel.demo ? "The demo stays offline unless you ask to check GitHub or download an update." :
                  "Daily checks contact GitHub when you open InkBot, at most once every 24 hours. No automatic downloads."
            wrapMode: Text.WordWrap
            font.pixelSize: Math.round(panel.em * 0.87)
        }
        Rectangle {
            width: parent.width
            height: Math.max(1, Math.round(panel.em * 0.05))
            color: "#888888"
        }
    }

    Flickable {
        id: details
        objectName: "updateDetails"
        anchors.top: top.bottom
        anchors.bottom: footer.top
        anchors.topMargin: panel.gap
        anchors.bottomMargin: panel.gap
        width: parent.width
        clip: true
        contentHeight: description.height
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        Column {
            id: description
            width: details.width - panel.gap
            spacing: panel.gap
            Text {
                objectName: "updateStatus"
                width: parent.width
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                font.pixelSize: Math.round(panel.em * 1.14)
                font.weight: Font.DemiBold
                text: panel.installing ? "Restarting the notebook interface…" :
                      !panel.supported ? "In-app updates unavailable" :
                      panel.resultOnly ? "Update result" :
                      panel.preparing ? "Downloading and verifying…" :
                      panel.ready ? "InkBot " + panel.info.latest + " verified" :
                      panel.offered ? "InkBot " + panel.info.latest + " available" :
                      panel.stateName === "checking" ? "Checking GitHub…" :
                      panel.stateName === "current" ? "You’re up to date" :
                      panel.stateName === "error" ? "Update unavailable" : "Check when you’re ready"
            }
            Text {
                objectName: "updateMessage"
                width: parent.width
                visible: !!text
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                font.pixelSize: panel.em
                text: panel.installing ? "Please wait. Do not power off the tablet. If the interface doesn’t restart, use Check status when it appears." :
                      panel.failure ? panel.failure :
                      !panel.supported ? "In-app updates require a supported tablet set up with the official InkBot installer. For a managed installation, use your package manager." :
                      panel.resultOnly ? "The bridge changed. Start a new chat before sending another message." :
                      panel.ready ? "Save your work first. Installing restarts the notebook interface. Unsaved chats and drafts will be lost. Your provider settings stay on the tablet." :
                      panel.info && panel.info.message ? panel.plain(panel.info.message) :
                      panel.preparing ? "Checking the downloaded package against the release on GitHub." :
                      panel.stateName === "idle" ? "Use Check for updates to ask GitHub for the latest stable version of InkBot." : ""
            }
            Text {
                objectName: "updateLastResult"
                visible: !!text && !panel.ready
                width: parent.width
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: panel.info ? panel.plain(panel.info.lastResult) : ""
                font.pixelSize: Math.round(panel.em * 0.92)
                font.weight: Font.DemiBold
            }
            Text {
                objectName: "updateNotes"
                visible: !!text
                width: parent.width
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: panel.offered ? panel.plain(panel.info.notes, 2400) : ""
                font.pixelSize: panel.em
            }
        }
    }
    Rectangle {
        anchors.right: parent.right
        width: Math.max(2, Math.round(panel.em * 0.16))
        height: Math.max(panel.em, details.visibleArea.heightRatio * details.height)
        y: details.y + details.visibleArea.yPosition * details.height
        visible: details.contentHeight > details.height
        color: "#444444"
    }
    onStateNameChanged: {
        details.cancelFlick()
        details.contentY = 0
    }

    Column {
        id: footer
        anchors.bottom: parent.bottom
        width: parent.width
        spacing: panel.gap
        Text {
            visible: panel.offered && !panel.preparing
            width: parent.width
            wrapMode: Text.WordWrap
            font.pixelSize: Math.round(panel.em * 0.9)
            text: "Update now downloads and verifies the package" +
                  (panel.info && panel.info.bytes > 0 ? " (" + (panel.info.bytes / 1048576).toFixed(1) + " MiB)" : "") +
                  ". You’ll confirm before restarting."
        }
        Row {
            visible: panel.offered && !panel.preparing
            spacing: panel.gap
            KeyButton {
                objectName: "updateLater"
                width: panel.half
                height: panel.buttonHeight
                enabled: !panel.pending
                text: "Later"
                onClicked: panel.post("later")
            }
            KeyButton {
                objectName: "updateDownload"
                width: panel.half
                height: panel.buttonHeight
                enabled: !panel.pending
                selected: true
                text: "Update now"
                onClicked: panel.post("download")
            }
        }
        KeyButton {
            objectName: "updateSaved"
            visible: panel.ready
            width: parent.width
            height: panel.buttonHeight
            enabled: !panel.pending
            selected: panel.saved
            text: "I’ve saved my work"
            onClicked: panel.saved = !panel.saved
        }
        Row {
            visible: panel.ready || panel.preparing
            spacing: panel.gap
            KeyButton {
                objectName: "updateCancel"
                width: panel.ready ? panel.half : panel.width
                height: panel.buttonHeight
                enabled: !panel.pending
                text: "Cancel"
                onClicked: panel.post("cancel")
            }
            KeyButton {
                objectName: "updateInstall"
                visible: panel.ready
                width: panel.half
                height: panel.buttonHeight
                enabled: panel.saved && !panel.pending
                selected: true
                text: "Install & restart"
                onClicked: panel.post("install")
            }
        }
        KeyButton {
            objectName: "updateRecover"
            visible: (panel.installing && panel.recovery) || (panel.resultOnly && panel.supported)
            enabled: !panel.pending
            width: parent.width
            height: panel.buttonHeight
            text: "Check status"
            onClicked: {
                panel.recovery = false
                if (panel.resultOnly)
                    panel.post("status")
                else
                    panel.recheck()
            }
        }
    }

    // Separate from the updater: a Vellum tablet can switch without OTA.
    component ProviderPanel: Item {
        id: chooser
        objectName: "providerPanel"
        required property int em
        required property bool active
        required property string session
        required property string provider
        required property string currentModel
        required property var makeRequest
        required property var checkOwner
        required property var readScope
        required property bool unsaved
        property bool customProfilesSupported: false
        property string activeCustomName: ""
        property string activeCustomModel: ""
        signal switched(string provider, string session)
        signal uncertain()
        visible: step !== ""
        property bool opening: false
        property string step: ""
        property string owner: ""
        property string scope: ""
        property string target: ""
        property string notice: ""
        property string ticket: ""
        property string operation: ""
        property var request: null
        property var review: null
        property int revision: 0
        property string model: ""
        property string address: ""
        property string customSlug: ""
        property string numberDraft: ""
        property int timeoutSeconds: 0
        property int maxTokens: 0
        property bool tools: false
        property bool allowHTTP: false
        property bool streaming: true
        property var customPresets: []
        property bool defaultCustomSaved: false
        property string activeConnection: ""
        property int customLimit: 8
        property string testStatus: ""
        property bool testOk: false
        property bool confirmDelete: false
        property int page: 0
        property bool shifted: false
        property int length: 0
        property var typeSecret: null
        // Keep any trailing hardware input out of chat after exiting a form,
        // including delayed key repeats after Escape or an automatic timeout.
        property bool guardKeyboard: false
        readonly property bool pending: !!request
        readonly property string observedScope: step && active ? readScope() : ""
        readonly property bool typing: step === "name" || step === "model" || step === "address" || step === "key"
                                       || step === "timeout" || step === "max_tokens"
        readonly property bool custom: target === "custom" || target.startsWith("custom:")
        readonly property bool namedCustom: target.startsWith("custom:")
        readonly property bool plainHTTP: custom && address.startsWith("http://")
        readonly property string currentConn: provider === "custom" && activeCustomName ? "custom:" + activeCustomName : provider
        readonly property bool targetIsActive: !!target && target === currentConn
        readonly property var timeoutPresets: [0, 30, 60, 120, 180, 300, 600]
        readonly property var maxTokenPresets: [0, 256, 512, 1024, 2048, 4096, 8192, 16384]
        readonly property int gap: Math.max(3, Math.round(em * 0.45))
        readonly property int button: Math.round(em * 2.45)
        readonly property int lineWidth: Math.min(width, em * 42)
        readonly property var names: ({demo: "Offline demo", chatgpt: "ChatGPT plan", anthropic: "Claude API",
                                       openai: "OpenAI API", openrouter: "OpenRouter", custom: "Custom server"})
        function displayName(id) {
            if (typeof id === "string" && id.startsWith("custom:"))
                return "Custom · " + id.slice(7)
            return names[id] || "Connections"
        }
        readonly property string billing: target === "demo" ? "No model requests." :
            target === "chatgpt" ? "Uses your saved ChatGPT plan, not API billing." :
            target === "openai" ? "OpenAI API charges are separate from a ChatGPT plan." :
            custom ? "This server may charge, log or forward your messages." :
            target === "openrouter" ? "OpenRouter bills separately and can route data to other providers." : "Claude API usage is billed separately."
        readonly property string warning: "Unencrypted HTTP: others on the network could read or change messages and the key. Only use a protected route."

        function syncLayout() {
            heading.forceLayout()
            form.forceLayout()
        }
        function open() {
            if (!active || !checkOwner() || step) return
            owner = session
            scope = readScope()
            testStatus = ""
            testOk = false
            confirmDelete = false
            opening = true
            try {
                step = "pick"
            } finally {
                opening = false
            }
        }
        function valid() {
            if (visible && active && owner === session && checkOwner() && scope === readScope()) return true
            invalidate()
            return false
        }
        function invalidate() {
            ++revision
            if (typing || step === "options") {
                // Keep swallowing hardware keys after an interrupted entry;
                // don't let the rest of an API key land in the chat draft.
                failed("The view changed. Entry canceled and the key discarded. Go back to try again.")
            } else if (step && step !== "error" && operation !== "save" && operation !== "confirm") dismiss()
        }
        function pressScope() {
            return [owner, readScope(), revision, step, target, page, shifted, tools, allowHTTP, streaming,
                    customSlug, timeoutSeconds, maxTokens, confirmDelete, testStatus].join(":")
        }
        function wipe() {
            if (typeSecret) typeSecret("Clear")
            typeSecret = null
            model = address = customSlug = numberDraft = ""
            timeoutSeconds = 0
            maxTokens = 0
            tools = allowHTTP = false
            streaming = true
            shifted = false
            page = length = 0
            testStatus = ""
            testOk = false
            confirmDelete = false
            ++revision
        }
        function detach() {
            timeout.stop()
            const xhr = request
            request = null
            operation = ""
            if (xhr && xhr.readyState !== XMLHttpRequest.DONE) xhr.abort()
        }
        function forget() {
            expiry.stop()
            const id = ticket
            ticket = ""
            if (!id || !owner) return
            try {
                const xhr = makeRequest()
                start(xhr)
                xhr.send(JSON.stringify({session: owner, action: "cancel", ticket: id}))
            } catch (e) { /* A lost cancellation never confirms a choice. */ }
        }
        function dismiss() {
            if (!step) return
            const interrupted = operation === "confirm"
            step = ""
            detach()
            forget()
            wipe()
            review = null
            customPresets = []
            defaultCustomSaved = false
            activeConnection = ""
            owner = scope = notice = target = ""
            if (interrupted) uncertain()
        }
        function failed(message) {
            forget()
            wipe()
            notice = message
            step = "error"
        }
        function start(xhr) {
            xhr.open("POST", "http://127.0.0.1:47831/v1/connections")
            xhr.setRequestHeader("Content-Type", "application/json")
            xhr.setRequestHeader("X-InkBot-Connections", "1")
        }
        function watch(xhr) {
            xhr.onreadystatechange = function() {
                if (xhr === request && xhr.readyState === XMLHttpRequest.DONE)
                    finish(xhr.status, xhr.responseText)
            }
        }
        function post(action, settings) {
            if (pending || !valid()) { dismiss(); return }
            const data = {session: owner, action: action}
            if (action === "list_custom") {
                testStatus = ""
                confirmDelete = false
            } else if (action === "test") {
                data.provider = typeof settings === "string" && settings ? settings : (target || currentConn)
                testStatus = ""
                testOk = false
            } else if (action === "review" || action === "create" || action === "delete_custom") {
                data.provider = target
                if (action === "review" || action === "delete_custom") {
                    testStatus = ""
                    confirmDelete = false
                }
            } else {
                data.ticket = ticket
                ticket = ""
                expiry.stop()
            }
            if (action === "save") data.settings = settings
            notice = ""
            operation = action
            const xhr = makeRequest()
            request = xhr
            timeout.restart()
            watch(xhr)
            try {
                start(xhr)
                xhr.send(JSON.stringify(data))
            } catch (e) { finish(0, "") }
        }
        function token(value) { return typeof value === "string" && /^[0-9a-f]{32}$/.test(value) }
        function validSlug(value) { return typeof value === "string" && /^[a-z0-9][a-z0-9_-]{0,31}$/.test(value) }
        function validTimeoutDraft() {
            return numberDraft === "" || (/^[1-9][0-9]{0,2}$/.test(numberDraft) && Number(numberDraft) >= 30 && Number(numberDraft) <= 600)
        }
        function validMaxTokensDraft() {
            return numberDraft === "" || (/^[1-9][0-9]{0,4}$/.test(numberDraft) && Number(numberDraft) >= 256 && Number(numberDraft) <= 16384)
        }
        function stepOption(presets, current, delta) {
            let idx = presets.indexOf(current)
            if (idx < 0) {
                idx = 0
                for (let i = 0; i < presets.length; i++) {
                    if (presets[i] <= current) idx = i
                }
            }
            const next = Math.max(0, Math.min(presets.length - 1, idx + delta))
            return presets[next]
        }
        function sanitizeText(text, maxLen = 180) {
            return typeof text === "string" ? text.slice(0, maxLen)
                .replace(/[\x00-\x09\x0b-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g, " ").trim() : ""
        }
        function finish(status, text) {
            const action = operation
            if (!valid()) { dismiss(); return }
            detach()
            let result = null
            if (status === 200) {
                try { result = JSON.parse(text) } catch (e) { /* Never echo remote messages. */ }
            }
            if (action === "confirm" && (status === 200 || !status || status >= 500 || status === 409)) {
                const selected = target.startsWith("custom:") ? "custom" : target, previous = owner
                dismiss()
                if (result && Object.keys(result).length === 1 && token(result.session) && result.session !== previous)
                    switched(selected, result.session)
                else uncertain()
                return
            }
            if (action === "test") {
                if (status === 409) {
                    failed("Connection changed. Open Connections again.")
                    return
                }
                if (result && typeof result.ok === "boolean" && typeof result.reachable === "boolean"
                        && typeof result.status === "string"
                        && (result.modelCount === undefined || (Number.isInteger(result.modelCount) && result.modelCount >= 0))
                        && (result.modelFound === undefined || typeof result.modelFound === "boolean")
                        && (result.httpStatus === undefined || (Number.isInteger(result.httpStatus) && result.httpStatus >= 100 && result.httpStatus <= 599))
                        && (result.latencyMs === undefined || (Number.isInteger(result.latencyMs) && result.latencyMs >= 0))) {
                    testOk = result.ok
                    const rawStatus = sanitizeText(result.status)
                    const parts = []
                    if (rawStatus) {
                        parts.push(rawStatus)
                    } else {
                        parts.push(result.ok ? "Connection ready." : "Connection failed.")
                        if (result.modelCount !== undefined)
                            parts.push(result.modelCount + (result.modelCount === 1 ? " model" : " models"))
                        if (result.modelFound === true)
                            parts.push("model found")
                        else if (result.modelFound === false)
                            parts.push("configured model not listed")
                    }
                    if (result.latencyMs !== undefined)
                        parts.push(result.latencyMs + " ms")
                    testStatus = parts.join(" · ")
                } else {
                    testOk = false
                    testStatus = status === 404 ? "Profile not saved yet." :
                                 status === 423 ? "Finish the current request before testing." :
                                 "Could not run connection test."
                }
                return
            }
            if (action === "list_custom") {
                if (result && typeof result.active === "string" && typeof result.defaultSaved === "boolean"
                        && Number.isInteger(result.limit) && result.limit >= 1 && result.limit <= 32
                        && Array.isArray(result.presets) && result.presets.length <= result.limit
                        && result.presets.every(p => p && typeof p.provider === "string" && p.provider.startsWith("custom:")
                            && validSlug(p.name) && p.provider === "custom:" + p.name
                            && typeof p.authority === "string" && /^[a-zA-Z0-9.[\]:-]{1,128}$/.test(p.authority)
                            && typeof p.tools === "boolean" && typeof p.streaming === "boolean"
                            && (p.model === undefined || safeModel(p.model))
                            && (p.insecureHTTP === undefined || p.insecureHTTP === true)
                            && (p.timeoutSeconds === undefined || (Number.isInteger(p.timeoutSeconds) && p.timeoutSeconds >= 30 && p.timeoutSeconds <= 600))
                            && (p.maxTokens === undefined || (Number.isInteger(p.maxTokens) && p.maxTokens >= 256 && p.maxTokens <= 16384)))) {
                    activeConnection = result.active
                    defaultCustomSaved = result.defaultSaved
                    customLimit = result.limit
                    customPresets = result.presets
                    target = ""
                    testStatus = ""
                    confirmDelete = false
                    step = "customs"
                    return
                }
            }
            if (action === "delete_custom") {
                if (result && result.ok === true) {
                    confirmDelete = false
                    review = null
                    target = ""
                    post("list_custom")
                    return
                }
                failed(status === 409 ? "Cannot delete the active connection. Switch to another profile first." :
                       status === 404 ? "Profile already removed." :
                       status === 423 ? "Finish the current request or update before trying again." :
                       "Could not delete this profile.")
                return
            }
            if (action === "review" && status === 404) {
                if (target === "chatgpt") failed("Sign in with the computer wizard first. Use bash inkbot-setup --login for standalone or setup over SSH for Vellum. Sign in only on OpenAI’s site.")
                else if (target !== "demo") step = "missing"
                else failed("Demo unavailable. Check the bridge.")
                return
            }
            if (action === "save" && result && result.saved === true && Object.keys(result).length === 1) {
                step = "saved"
                return
            }
            if (result && token(result.ticket) && (action === "review" || action === "create")) {
                ticket = result.ticket
                if (action === "create" && Object.keys(result).length === 1) {
                    guardKeyboard = true
                    step = custom ? "address" : "model"
                    expiry.start()
                    return
                }
                if (action === "review" && result.provider === target && typeof result.tools === "boolean"
                    && Object.keys(result).every(k => ["provider", "model", "authority", "tools", "insecureHTTP", "ticket", "timeoutSeconds", "maxTokens"].includes(k))
                    && (result.model === undefined || safeModel(result.model))
                    && (result.timeoutSeconds === undefined || (custom && Number.isInteger(result.timeoutSeconds) && result.timeoutSeconds >= 30 && result.timeoutSeconds <= 600))
                    && (result.maxTokens === undefined || (custom && Number.isInteger(result.maxTokens) && result.maxTokens >= 256 && result.maxTokens <= 16384))
                    && (!custom ? !result.authority && !result.insecureHTTP : typeof result.authority === "string"
                        && /^[a-zA-Z0-9.[\]:-]{1,128}$/.test(result.authority) && (result.insecureHTTP === undefined || result.insecureHTTP === true))) {
                    review = result
                    step = "review"
                    expiry.start()
                    return
                }
            }
            failed(status === 423 ? "Finish the current request or update before trying again." :
                   status === 410 ? "This choice expired. Open Connections again." :
                   status === 400 ? "Check the model, key and server options. Nothing was saved." :
                   action === "save" ? "Could not confirm saving. Check the saved connection before trying again." :
                   "Connection unavailable or changed. Check InkBot setup on your computer.")
        }
        function safeModel(value) {
            return typeof value === "string" && /^[A-Za-z0-9_@./:+~-]{1,128}$/.test(value)
                && !value.split("/").some(part => !part || /^([.:]|sk[-_]|gh[pousr]_|github_pat_|https?:|file:|data:)/i.test(part))
        }
        function validAddress() {
            // This editor permits only private IPv4 literals for HTTP. Use
            // computer setup for IPv6. Reject credentials and ambiguous names.
            const m = /^(https?):\/\/([a-zA-Z0-9.-]+)(?::([1-9][0-9]{0,4}))?((?:\/[a-zA-Z0-9_.~-]+)*)\/?$/.exec(address)
            if (!m || m[2].length > 120 || Number(m[3]) > 65535 || m[4].endsWith("/chat/completions")
                || m[4].split("/").some(s => s === "." || s === "..") || /(^|[./:-])(sk[-_]|gh[pousr]_|github_pat_|xn--)/i.test(address)) return false
            const labels = m[2].split(".")
            if (labels.length === 4 && labels.every(s => /^(0|[1-9][0-9]{0,2})$/.test(s) && Number(s) < 256)) {
                const a = Number(labels[0]), b = Number(labels[1])
                return !plainHTTP || a === 127 || a === 10 || (a === 192 && b === 168)
                    || (a === 172 && b >= 16 && b <= 31) || (a === 100 && b >= 64 && b <= 127)
            }
            return !plainHTTP && !/^[0-9]/.test(labels[labels.length - 1])
                && labels.every(s => /^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/.test(s))
        }

        // Never put a key in chat, Qt's text/undo state, accessibility or
        // the clipboard. The only displayed value is a run of mask characters.
        function beginKey() {
            let value = ""
            typeSecret = function(key) {
                if (key === "Save") {
                    const settings = {model: model, api_key: value}
                    if (target !== "anthropic") settings.tools = tools
                    if (custom) {
                        settings.base_url = address
                        settings.allow_http = allowHTTP
                        settings.disable_streaming = !streaming
                        if (timeoutSeconds > 0) settings.timeout_seconds = timeoutSeconds
                        if (maxTokens > 0) settings.max_tokens = maxTokens
                    }
                    value = ""
                    wipe()
                    step = "saving"
                    post("save", settings)
                    settings.api_key = ""
                    return
                }
                value = edit(value, key, 4096)
                length = value.length
            }
            step = "key"
        }
        function edit(value, key, max) {
            if (key === "Clear") return ""
            if (key === "Back") return value.slice(0, -1)
            return value.length < max && /^[!-~]$/.test(key) ? value + key : value
        }
        function press(key) {
            if (!typing || pending || !valid()) return
            ++revision
            if (key === "Shift") { shifted = !shifted; return }
            if (key === "123" || key === "ABC" || key === "#+=") {
                page = key === "123" ? 1 : key === "#+=" ? 2 : 0
                shifted = false
                return
            }
            if (step === "key") typeSecret(key)
            else if (step === "address") address = edit(address, key, 2048)
            else if (step === "name") {
                if (key === "Clear" || key === "Back") customSlug = edit(customSlug, key, 32)
                else {
                    const ch = key.toLowerCase()
                    if (customSlug.length < 32 && /^[a-z0-9_-]$/.test(ch)) customSlug += ch
                }
            } else if (step === "timeout" || step === "max_tokens") {
                if (key === "Clear" || key === "Back") numberDraft = edit(numberDraft, key, 5)
                else if (numberDraft.length < (step === "timeout" ? 3 : 5) && /^[0-9]$/.test(key)) numberDraft += key
            } else model = edit(model, key, 128)
            shifted = false
        }
        function hardwareKey(event) {
            if (event.key === Qt.Key_Escape && !event.isAutoRepeat) {
                if (operation !== "save" && operation !== "confirm") dismiss()
                return
            }
            if (event.modifiers & (Qt.ControlModifier | Qt.MetaModifier | Qt.AltModifier)) return
            if (event.key === Qt.Key_Backspace) press("Back")
            else if (/^[!-~]$/.test(event.text)) press(event.text)
        }
        function advance() {
            if (pending || !proceed.enabled || !valid()) return
            ++revision
            if (step === "name" && validSlug(customSlug) && !customPresets.some(p => p.name === customSlug)) {
                target = "custom:" + customSlug
                post("create")
            } else if (step === "missing") post("create")
            else if (step === "saved") post("review")
            else if (step === "address" && validAddress()) step = "model"
            else if (step === "model" && (safeModel(model) || (target === "anthropic" && !model))) step = "options"
            else if (step === "timeout" && validTimeoutDraft()) {
                timeoutSeconds = numberDraft ? Number(numberDraft) : 0
                numberDraft = ""
                step = "options"
            } else if (step === "max_tokens" && validMaxTokensDraft()) {
                maxTokens = numberDraft ? Number(numberDraft) : 0
                numberDraft = ""
                step = "options"
            } else if (step === "options" && (!plainHTTP || allowHTTP)) beginKey()
            else if (step === "key" && (length || custom)) typeSecret("Save")
            else if (step === "review" && review && ticket && !targetIsActive) post("confirm")
        }
        onActiveChanged: if (!active) dismiss()
        onSessionChanged: if (step && session !== owner) dismiss()
        onHeightChanged: if (step && !opening) invalidate()
        onWidthChanged: if (step && !opening) invalidate()
        onObservedScopeChanged: {
            if (!step || observedScope === scope) return
            // Revoke synchronously even for an away-and-back change. Do not
            // change step from inside its own observation binding.
            scope = ""
            Qt.callLater(() => { if (step && !scope) invalidate() })
        }
        onAllowHTTPChanged: ++revision
        onUnsavedChanged: ++revision
        onStreamingChanged: ++revision
        onToolsChanged: ++revision
        onTimeoutSecondsChanged: ++revision
        onMaxTokensChanged: ++revision
        onStepChanged: {
            ++revision
            page = (step === "timeout" || step === "max_tokens") ? 1 : 0
            shifted = false
            confirmDelete = false
            if (step !== "review" && step !== "pick") testStatus = ""
            if (body) body.contentY = 0
        }
        Component.onDestruction: { detach(); wipe() }
        Timer { id: timeout; interval: chooser.operation === "test" ? 11000 : 8000; onTriggered: chooser.finish(0, "") }
        Timer {
            id: expiry
            objectName: "connectionExpiry"
            interval: chooser.step === "review" ? 85000 : 295000
            onTriggered: chooser.failed("This choice expired. Open Connections again.")
        }
        Item {
            width: chooser.lineWidth
            // Keep controls together instead of separating the action from
            // its explanation by an entire tall, otherwise empty sidebar.
            height: Math.min(parent.height, chooser.typing ? chooser.em * 24 :
                             Math.max(chooser.em * 16, form.height + (testBanner.visible ? testBanner.height + chooser.gap : 0)
                                      + 2 * chooser.button + 5 * chooser.gap))
            anchors.horizontalCenter: parent.horizontalCenter
            Row {
                id: heading
                spacing: chooser.gap
                Text {
                    width: chooser.lineWidth - done.width - chooser.gap
                    height: chooser.button
                    text: chooser.step === "customs" ? "Custom servers" :
                          chooser.step === "name" ? "New custom profile" :
                          chooser.target ? chooser.displayName(chooser.target) : "Connections"
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    font.pixelSize: Math.round(chooser.em * 1.25)
                    font.weight: Font.DemiBold
                    verticalAlignment: Text.AlignVCenter
                }
                KeyButton {
                    id: done
                    objectName: "connectionBack"
                    width: chooser.em * 6
                    height: chooser.button
                    text: ["pick", "customs", "saved", "error"].includes(chooser.step)
                          || (chooser.step === "review" && chooser.targetIsActive) ? "Back" : "Cancel"
                    enabled: chooser.operation !== "save" && chooser.operation !== "confirm"
                    pressScope: () => chooser.pressScope()
                    onClicked: {
                        if (chooser.step === "timeout" || chooser.step === "max_tokens") {
                            chooser.numberDraft = ""
                            chooser.step = "options"
                        } else if (chooser.step === "name") {
                            chooser.customSlug = ""
                            chooser.step = "customs"
                        } else if (chooser.step === "review" && chooser.targetIsActive && !chooser.ticket) {
                            chooser.target = ""
                            chooser.review = null
                            chooser.testStatus = ""
                            chooser.step = "customs"
                        } else if (chooser.step === "customs") {
                            chooser.target = ""
                            chooser.step = "pick"
                        } else {
                            chooser.dismiss()
                        }
                    }
                }
            }
            Rectangle {
                id: testBanner
                visible: !!chooser.testStatus && !chooser.pending && (chooser.step === "pick" || chooser.step === "review")
                anchors.top: heading.bottom
                anchors.topMargin: chooser.gap
                width: parent.width
                height: visible ? testBannerText.implicitHeight + 2 * chooser.gap : 0
                color: chooser.testOk ? "#f5f5f5" : "white"
                border.width: Math.max(1, Math.round(chooser.em * 0.08))
                border.color: "black"
                radius: Math.round(chooser.em * 0.25)
                Text {
                    id: testBannerText
                    objectName: "connectionTestStatus"
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.margins: chooser.gap
                    font.pixelSize: Math.round(chooser.em * 0.92)
                    font.weight: Font.DemiBold
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    text: (chooser.testOk ? "OK · " : "Test · ") + chooser.testStatus
                }
            }
            Flickable {
                id: body
                objectName: "connectionBody"
                anchors.top: testBanner.visible ? testBanner.bottom : heading.bottom
                anchors.topMargin: chooser.gap
                anchors.bottom: chooser.typing ? field.top : proceed.visible ? proceed.top : testBtn.visible ? testBtn.top : parent.bottom
                anchors.bottomMargin: chooser.gap
                width: parent.width
                contentWidth: width
                contentHeight: form.height
                onContentYChanged: ++chooser.revision
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                Column {
                    id: form
                    width: body.width
                    spacing: chooser.gap
                    Text {
                        objectName: "connectionInfo"
                        width: parent.width
                        font.pixelSize: chooser.em
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        text: chooser.pending ? (chooser.operation === "save" ? "Saving locally…" :
                                                 chooser.operation === "confirm" ? "Switching…" :
                                                 chooser.operation === "test" ? "Testing server reachability (/models)…" :
                                                 chooser.operation === "delete_custom" ? "Deleting profile…" :
                                                 "Checking saved settings…") :
                              chooser.step === "pick" ? "Active: " + chooser.displayName(chooser.currentConn) +
                                (chooser.currentModel ? " · " + chooser.currentModel : chooser.provider === "custom" && chooser.activeCustomModel ? " · " + chooser.activeCustomModel : "") +
                                "\nChoose a connection to review. No test request is sent." :
                              chooser.step === "customs" ? "Saved custom servers share separate chat histories. Up to " + chooser.customLimit + " named profiles." :
                              chooser.step === "name" ? "Short profile name (a–z, 0–9, - or _), e.g. spark or ollama." +
                                (chooser.customSlug && chooser.customPresets.some(p => p.name === chooser.customSlug) ? "\nName already exists." : "") :
                              chooser.step === "missing" ? "No saved connection. Create a private profile on this tablet. The key is stored locally without encryption.\n\n" + chooser.billing :
                              chooser.step === "address" ? "Trusted API base URL, e.g. https://server.example/v1. No key or /chat/completions." :
                              chooser.step === "model" ? (chooser.target === "anthropic" ? "Claude model ID. Leave blank for the default." : "Model ID" + (chooser.target === "openrouter" ? ", e.g. vendor/model" : "") + ". Do not type a key here.") :
                              chooser.step === "timeout" ? "Request timeout in seconds (30–600). Leave blank for the 95s default." :
                              chooser.step === "max_tokens" ? "Max output tokens (256–16384). Leave blank for the 1024 default." :
                              chooser.step === "options" ? chooser.billing + (chooser.custom ? "\n" + chooser.address : "") + (chooser.plainHTTP ? "\n" + chooser.warning : "") +
                                (chooser.target === "anthropic" ? "\nUses your Document access and Web controls." : "\nTools can share saved content, send searches to Exa and add API costs. Tablet permissions still apply.") :
                              chooser.step === "key" ? "API key · hidden" + (chooser.custom ? " (optional)" : "") + ". This provider only. Saved locally, unencrypted." :
                              chooser.step === "saved" ? "Saved locally. Your active connection has not changed. Review the saved profile before switching." :
                              chooser.step === "review" && chooser.review ? chooser.billing + (chooser.review.model ? "\nModel: " + chooser.review.model : "") +
                                (chooser.custom ? "\nServer: " + (chooser.review.insecureHTTP ? "http://" : "https://") + chooser.review.authority : "") +
                                (chooser.review.timeoutSeconds ? "\nTimeout: " + chooser.review.timeoutSeconds + "s" : "") +
                                (chooser.review.maxTokens ? "\nMax tokens: " + chooser.review.maxTokens : "") +
                                (chooser.review.insecureHTTP ? "\n" + chooser.warning : "") +
                                (chooser.review.tools ? "\nReview Document access and Web before sending. Tools can share saved content and add costs." : "\nDocument tools and Web unavailable.") +
                                (chooser.targetIsActive ? "\n\nThis connection is currently active." :
                                 "\n\nSwitching replaces this conversation with the selected profile’s history. Saving defaults on, unencrypted." +
                                 (chooser.unsaved ? " Drafts and unsaved replies here will be lost." : "")) : chooser.notice
                    }
                    Grid {
                        visible: chooser.step === "pick" && !chooser.pending
                        columns: 2
                        spacing: chooser.gap
                        Repeater {
                            model: ["demo", "chatgpt", "anthropic", "openai", "openrouter", "custom"]
                            delegate: KeyButton {
                                required property string modelData
                                objectName: "connection_" + modelData
                                width: Math.floor((body.width - chooser.gap) / 2)
                                height: chooser.button
                                text: chooser.names[modelData]
                                enabled: modelData === "custom" && chooser.customProfilesSupported ? true : chooser.provider !== modelData
                                pressScope: () => chooser.pressScope()
                                onClicked: {
                                    if (modelData === "custom" && chooser.customProfilesSupported) {
                                        chooser.post("list_custom")
                                    } else {
                                        chooser.target = modelData
                                        chooser.post("review")
                                    }
                                }
                            }
                        }
                    }
                    KeyButton {
                        objectName: "connectionTestActive"
                        visible: chooser.step === "pick" && !chooser.pending && chooser.customProfilesSupported
                        width: parent.width
                        height: chooser.button
                        text: "Test active connection"
                        pressScope: () => chooser.pressScope()
                        onClicked: chooser.post("test", chooser.currentConn)
                    }
                    Column {
                        visible: chooser.step === "customs" && !chooser.pending
                        width: parent.width
                        spacing: chooser.gap
                        KeyButton {
                            objectName: "customDefault"
                            width: parent.width
                            height: chooser.button
                            enabled: chooser.activeConnection !== "custom"
                            selected: chooser.activeConnection === "custom"
                            text: (chooser.activeConnection === "custom" ? "Active · " : "") +
                                  (chooser.defaultCustomSaved ? "Default custom server" : "Default custom server (not set)")
                            pressScope: () => chooser.pressScope()
                            onClicked: {
                                chooser.target = "custom"
                                chooser.post("review")
                            }
                        }
                        Repeater {
                            model: chooser.step === "customs" ? chooser.customPresets : []
                            delegate: KeyButton {
                                required property var modelData
                                objectName: "customPreset_" + modelData.name
                                width: parent.width
                                height: chooser.button
                                selected: chooser.activeConnection === modelData.provider
                                text: (chooser.activeConnection === modelData.provider ? "Active · " : "") +
                                      modelData.name + (modelData.model ? " · " + modelData.model : "")
                                pressScope: () => chooser.pressScope()
                                onClicked: {
                                    chooser.target = modelData.provider
                                    if (chooser.activeConnection === modelData.provider) {
                                        chooser.review = modelData
                                        chooser.testStatus = ""
                                        chooser.testOk = false
                                        chooser.confirmDelete = false
                                        chooser.step = "review"
                                    } else {
                                        chooser.post("review")
                                    }
                                }
                            }
                        }
                        KeyButton {
                            objectName: "customAdd"
                            width: parent.width
                            height: chooser.button
                            enabled: chooser.customPresets.length < chooser.customLimit
                            text: chooser.customPresets.length < chooser.customLimit ? "+ New custom profile" :
                                  "Limit reached (" + chooser.customLimit + " profiles)"
                            pressScope: () => chooser.pressScope()
                            onClicked: {
                                chooser.customSlug = ""
                                chooser.guardKeyboard = true
                                chooser.step = "name"
                            }
                        }
                    }
                    KeyButton {
                        objectName: "connectionHTTP"
                        visible: chooser.step === "options" && chooser.plainHTTP
                        width: parent.width; height: chooser.button
                        text: "Allow unencrypted HTTP: " + (chooser.allowHTTP ? "On" : "Off")
                        selected: chooser.allowHTTP
                        pressScope: () => chooser.pressScope()
                        onClicked: chooser.allowHTTP = !chooser.allowHTTP
                    }
                    Row {
                        visible: chooser.step === "options" && chooser.target !== "anthropic"
                        spacing: chooser.gap
                        KeyButton {
                            objectName: "connectionTools"
                            width: Math.floor((body.width - chooser.gap) / 2); height: chooser.button
                            text: "Tools: " + (chooser.tools ? "On" : "Off")
                            selected: chooser.tools
                            pressScope: () => chooser.pressScope()
                            onClicked: chooser.tools = !chooser.tools
                        }
                        KeyButton {
                            objectName: "connectionStreaming"
                            visible: chooser.custom
                            width: Math.floor((body.width - chooser.gap) / 2); height: chooser.button
                            text: "Streaming: " + (chooser.streaming ? "On" : "Off")
                            selected: chooser.streaming
                            pressScope: () => chooser.pressScope()
                            onClicked: chooser.streaming = !chooser.streaming
                        }
                    }
                    Row {
                        visible: chooser.step === "options" && chooser.custom && chooser.customProfilesSupported
                        width: parent.width
                        spacing: chooser.gap
                        readonly property int stepW: Math.round(chooser.em * 2.8)
                        KeyButton {
                            objectName: "connectionTimeoutDown"
                            width: parent.stepW; height: chooser.button
                            text: "−"
                            enabled: chooser.timeoutSeconds > 0
                            pressScope: () => chooser.pressScope()
                            onClicked: chooser.timeoutSeconds = chooser.stepOption(chooser.timeoutPresets, chooser.timeoutSeconds, -1)
                        }
                        KeyButton {
                            objectName: "connectionTimeout"
                            width: parent.width - 2 * parent.stepW - 2 * chooser.gap; height: chooser.button
                            text: chooser.timeoutSeconds ? "Timeout: " + chooser.timeoutSeconds + "s" : "Timeout: Default (95s)"
                            pressScope: () => chooser.pressScope()
                            onClicked: {
                                chooser.numberDraft = chooser.timeoutSeconds ? String(chooser.timeoutSeconds) : ""
                                chooser.step = "timeout"
                            }
                        }
                        KeyButton {
                            objectName: "connectionTimeoutUp"
                            width: parent.stepW; height: chooser.button
                            text: "+"
                            enabled: chooser.timeoutSeconds < 600
                            pressScope: () => chooser.pressScope()
                            onClicked: chooser.timeoutSeconds = chooser.stepOption(chooser.timeoutPresets, chooser.timeoutSeconds, 1)
                        }
                    }
                    Row {
                        visible: chooser.step === "options" && chooser.custom && chooser.customProfilesSupported
                        width: parent.width
                        spacing: chooser.gap
                        readonly property int stepW: Math.round(chooser.em * 2.8)
                        KeyButton {
                            objectName: "connectionMaxTokensDown"
                            width: parent.stepW; height: chooser.button
                            text: "−"
                            enabled: chooser.maxTokens > 0
                            pressScope: () => chooser.pressScope()
                            onClicked: chooser.maxTokens = chooser.stepOption(chooser.maxTokenPresets, chooser.maxTokens, -1)
                        }
                        KeyButton {
                            objectName: "connectionMaxTokens"
                            width: parent.width - 2 * parent.stepW - 2 * chooser.gap; height: chooser.button
                            text: chooser.maxTokens ? "Max tokens: " + chooser.maxTokens : "Max tokens: Default (1024)"
                            pressScope: () => chooser.pressScope()
                            onClicked: {
                                chooser.numberDraft = chooser.maxTokens ? String(chooser.maxTokens) : ""
                                chooser.step = "max_tokens"
                            }
                        }
                        KeyButton {
                            objectName: "connectionMaxTokensUp"
                            width: parent.stepW; height: chooser.button
                            text: "+"
                            enabled: chooser.maxTokens < 16384
                            pressScope: () => chooser.pressScope()
                            onClicked: chooser.maxTokens = chooser.stepOption(chooser.maxTokenPresets, chooser.maxTokens, 1)
                        }
                    }
                    KeyButton {
                        objectName: "connectionDelete"
                        visible: chooser.step === "review" && !chooser.pending && chooser.namedCustom
                                 && !chooser.targetIsActive && chooser.customProfilesSupported && !chooser.confirmDelete
                        width: parent.width
                        height: chooser.button
                        text: "Delete profile"
                        pressScope: () => chooser.pressScope()
                        onClicked: chooser.confirmDelete = true
                    }
                    Row {
                        visible: chooser.step === "review" && !chooser.pending && chooser.confirmDelete
                        width: parent.width
                        spacing: chooser.gap
                        KeyButton {
                            objectName: "connectionDeleteCancel"
                            width: Math.floor((parent.width - chooser.gap) / 2)
                            height: chooser.button
                            text: "Keep profile"
                            pressScope: () => chooser.pressScope()
                            onClicked: chooser.confirmDelete = false
                        }
                        KeyButton {
                            objectName: "connectionDeleteConfirm"
                            width: parent.width - Math.floor((parent.width - chooser.gap) / 2) - chooser.gap
                            height: chooser.button
                            selected: true
                            text: "Confirm delete"
                            pressScope: () => chooser.pressScope()
                            onClicked: {
                                chooser.forget()
                                chooser.post("delete_custom")
                            }
                        }
                    }
                }
            }
            Rectangle {
                id: field
                visible: chooser.typing
                width: parent.width
                height: chooser.button
                border.width: 1
                anchors.bottom: keypad.top
                anchors.bottomMargin: keypad.spacing
                TextInput {
                    objectName: "connectionField"
                    anchors.fill: parent
                    anchors.margins: chooser.gap
                    verticalAlignment: TextInput.AlignVCenter
                    horizontalAlignment: contentWidth > width ? TextInput.AlignRight : TextInput.AlignLeft
                    font.pixelSize: chooser.em
                    clip: true
                    readOnly: true
                    activeFocusOnPress: false
                    selectByMouse: false
                    cursorVisible: false
                    // Some embedded Qt builds omit the Accessible type.
                    Component.onCompleted: if (typeof Accessible !== "undefined")
                        Accessible.ignored = true
                    inputMethodHints: Qt.ImhHiddenText | Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                    echoMode: chooser.step === "key" ? TextInput.Password : TextInput.Normal
                    passwordMaskDelay: 0
                    text: chooser.step === "key" ? "•".repeat(chooser.length) :
                          chooser.step === "address" ? chooser.address :
                          chooser.step === "name" ? chooser.customSlug :
                          (chooser.step === "timeout" || chooser.step === "max_tokens") ? chooser.numberDraft : chooser.model
                }
            }
            Column {
                id: keypad
                visible: chooser.typing
                width: parent.width
                anchors.bottom: proceed.top
                anchors.bottomMargin: chooser.gap
                spacing: Math.max(2, Math.round(chooser.em * 0.2))
                readonly property var pages: ["qwertyuiopasdfghjkl-zxcvbnm_./", "1234567890!@#$%^&*()-_+=:/?.~,", "[]{}<>|\\\"';:`!@#$%^&1234567890"]
                Repeater {
                    model: chooser.typing ? 4 : 0
                    delegate: Row {
                        id: keyRow
                        required property int index
                        spacing: keypad.spacing
                        readonly property bool special: index === 3
                        Repeater {
                            model: keyRow.special ? 5 : 10
                            delegate: KeyButton {
                                required property int index
                                readonly property string letter: keyRow.special ? ["Shift", chooser.page ? "ABC" : "123", "#+=", "Back", "Clear"][index] : keypad.pages[chooser.page][keyRow.index * 10 + index]
                                objectName: "privateKey" + (keyRow.index * 10 + index)
                                width: (keypad.width + keypad.spacing) / (keyRow.special ? 5 : 10) - keypad.spacing
                                height: Math.round(chooser.em * 2.1)
                                text: !keyRow.special && chooser.shifted ? letter.toUpperCase() : letter
                                shaded: keyRow.special
                                pressScope: () => chooser.pressScope()
                                onClicked: chooser.press(text)
                            }
                        }
                    }
                }
            }
            KeyButton {
                id: testBtn
                objectName: "connectionTest"
                visible: chooser.step === "review" && !chooser.pending && chooser.customProfilesSupported
                anchors.bottom: parent.bottom
                x: 0
                width: chooser.targetIsActive ? parent.width : (parent.width - chooser.gap) / 2
                height: chooser.button
                text: "Test connection"
                pressScope: () => chooser.pressScope()
                onClicked: chooser.post("test")
            }
            KeyButton {
                id: proceed
                objectName: "connectionNext"
                visible: !!chooser.step && !["pick", "customs", "error"].includes(chooser.step) && !chooser.pending
                         && !(chooser.step === "review" && chooser.targetIsActive)
                // A second tap on Review must not hit the Use confirmation.
                anchors.bottom: parent.bottom
                x: chooser.step === "review" ? parent.width - width : 0
                width: chooser.step === "review" || chooser.step === "saved" ?
                       (parent.width - chooser.gap) / 2 : parent.width
                height: chooser.button
                readonly property bool scrollFirst: body.moving || (body.contentHeight > body.height && !body.atYEnd)
                text: scrollFirst ? "Scroll to review" : chooser.step === "review" ? "Use " + chooser.displayName(chooser.target) :
                      chooser.step === "missing" ? "Create profile" : chooser.step === "saved" ? "Review profile" :
                      chooser.step === "key" ? "Save profile only" : chooser.step === "options" ? "Next · API key" :
                      (chooser.step === "timeout" || chooser.step === "max_tokens") ? "Apply" : "Next"
                enabled: !scrollFirst && (
                    chooser.step === "name" ? chooser.validSlug(chooser.customSlug) && !chooser.customPresets.some(p => p.name === chooser.customSlug) :
                    chooser.step === "address" ? chooser.validAddress() :
                    chooser.step === "model" ? chooser.safeModel(chooser.model) || (chooser.target === "anthropic" && !chooser.model) :
                    chooser.step === "timeout" ? chooser.validTimeoutDraft() :
                    chooser.step === "max_tokens" ? chooser.validMaxTokensDraft() :
                    chooser.step === "key" ? chooser.custom || chooser.length > 0 :
                    chooser.step !== "options" || !chooser.plainHTTP || chooser.allowHTTP)
                pressScope: () => chooser.pressScope()
                onClicked: chooser.advance()
            }
        }
    }
}
