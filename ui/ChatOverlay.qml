import QtQuick 2.15

Item {
    id: chat
    objectName: "chatOverlay"
    anchors.fill: parent

    property bool opened: false
    property bool bottomDocked: false
    readonly property bool layoutAvailable: !!placement.owner && placement.owner === session && bridgeState === "ready"
    readonly property bool layoutSaving: placement.queued || !!placement.request
    readonly property string layoutError: placement.error
    property string mode: "type"
    property alias draft: keyboard.text
    property var messages: []
    property string errorText: ""
    property bool attachView: false
    property int draftRevision: 0
    onAttachViewChanged: ++draftRevision
    onModeChanged: ++draftRevision
    property bool confirmClear: false
    property bool preparing: false
    property var request: null
    property var cancelRequest: null
    property int attempt: 0
    // Only completed pairs go into messages. The submitted draft, one live
    // bubble and its parser cursor are private to the in-flight request.
    property var turn: null
    // Presentation only. A fast stream can finish in less than one display
    // refresh. The validated reply is already in history while these last
    // batches paint. Never carry them into a different conversation.
    property var tail: null
    onMessagesChanged: tail = null
    property string partial: ""
    property bool readingDocuments: false
    property bool streamingAvailable: false
    property var otherDraft: null
    // A conversation, including its unsent draft, belongs to one bridge instance.
    property string provider: ""
    property string openRouterModel: ""
    property bool showModel: false
    onOpenRouterModelChanged: {
        showModel = false
        ++draftRevision
    }
    property string session: ""
    property string bridgeState: "offline"
    property var healthRequest: null
    property bool reviewDraft: false
    property bool showUsage: false
    property bool documentsAvailable: false
    property bool documentActions: false
    // This lock belongs to the draft, not the page. A stale box or a failed
    // turn must never turn Retry into a wider, ordinary document request.
    property bool needsSelection: false
    property string actionNote: ""
    property var submission: null
    onPreparingChanged: if (!preparing) submission = null
    property bool historySupported: false
    property bool historyThreads: false
    property string conversationKey: ""
    property bool staleDocument: false
    property bool initialized: false
    readonly property var history: access.history
    readonly property var web: access.web
    readonly property bool checking: healthRequest !== null
    readonly property bool changed: bridgeState === "changed"
    readonly property var providers: ({
        chatgpt: {name: "ChatGPT", status: "Using ChatGPT plan"},
        anthropic: {name: "Claude", status: "Using Claude API"},
        openai: {name: "OpenAI API", status: "Using OpenAI API"},
        openrouter: {name: "OpenRouter", status: "Using OpenRouter"},
        custom: {name: "Custom server", status: "Using custom server"},
        demo: {name: "Offline demo", status: "Offline demo · No live AI"}
    })
    readonly property string assistant: provider ? providers[provider].name : "InkBot"
    readonly property bool busy: preparing || request !== null || cancelRequest !== null || updates.installing
                                 || history.pending || web.pending || access.saving
    readonly property bool reviewingView: opened && preparing && !!pageContext.viewPreview
    readonly property bool composing: !reviewingView && !access.editing && !access.choosing && !updates.editing
                                      && !history.editing && !web.editing && !showModel
    // Reserve at most two drafts. If a failed turn is already parked, the
    // next submission can still be stopped without overwriting either draft.
    // New/Continue can replace the editor on acknowledgement. Do not let a
    // draft typed after that confirmation disappear behind a late response.
    readonly property bool switchingThread: historyThreads && history.pending
                                           && (history.action === "new" || history.action === "resume")
    readonly property bool canEdit: !preparing && !changed && !staleDocument && !switchingThread && !(request && otherDraft)
    readonly property bool hasText: draft.trim().length > 0
    readonly property bool hasInk: ink.pointCount > 0
    readonly property bool tooLong: overDraftLimit(draft)
    readonly property bool actionsAvailable: opened && !busy && !checking && !changed && !staleDocument && !chatPanel.resizing
    readonly property bool selectionReady: !pageContext.selecting && (!needsSelection ||
        (pageContext.hasSelection && documentActions && access.useText && !attachView
         && (access.persistent || (!access.library && !access.images))))
    readonly property bool sendAvailable: actionsAvailable && composing && selectionReady && !tooLong && (hasText || hasInk)
    readonly property bool penDown: ink.writing || pageContext.selectionContact
    readonly property bool canSend: sendAvailable && !penDown

    // Pen contact locks input, not appearance. Keep real disabled states
    // (including a disabled parent) visible without repainting every stroke.
    component InkAction: KeyButton {
        required property bool available
        signal activated()
        enabled: available && !chat.penDown
        visuallyEnabled: available && !!parent && parent.enabled
        pressScope: () => chat.inputScope()
        onClicked: if (visible && enabled) activated()
    }

    // Reserve room for provider, permissions and a multi-line error in landscape.
    readonly property int em: bottomDocked ? chatPanel.bottomEm :
        Math.max(11, Math.round(Math.min(chatPanel.width / 25.5, height / 36)))
    readonly property int gap: Math.round(em * 0.55)
    readonly property int buttonHeight: Math.round(em * 2.25)

    // A UTF-16 code unit needs at most three UTF-8 bytes (a pair needs
    // four). Short drafts and ASCII don't need a JS code-point walk per key.
    function overDraftLimit(text) {
        return text.length > 4096 || (text.length * 3 > 4096 && /[^\x00-\x7f]/.test(text)
                                      && utf8Length(text) > 4096)
    }

    function utf8Length(text) {
        let bytes = 0
        for (let i = 0; i < text.length; i++) {
            const c = text.codePointAt(i)
            bytes += c < 128 ? 1 : c < 2048 ? 2 : c < 65536 ? 3 : 4
            if (c >= 65536)
                ++i
        }
        return bytes
    }

    function resetAccess() {
        if (needsSelection)
            attachView = false
        access.resetGrants()
        pageContext.clearSelection()
    }

    function circle() {
        if (!composing || !actionsAvailable || penDown)
            return
        confirmClear = false
        if (pageContext.selecting) {
            pageContext.clearSelection()
            return
        }
        if (!documentActions) {
            actionNote = "Circle needs saved document tools and a compatible bridge. Quick actions also work with typed text."
            return
        }
        if (!access.useText) {
            actionNote = access.persistent && !access.hasDocument ? "Open a saved document to use Circle." :
                         "To circle a passage, check Saved text in Document access."
            return
        }
        if (!pageContext.canSelect && !pageContext.hasSelection) {
            actionNote = "Circle needs a saved document and a supported, unrotated page view."
            return
        }
        resetAccess()
        attachView = false
        actionNote = ""
        errorText = ""
        if (!pageContext.startSelection())
            actionNote = "Cannot select this page. Check the view and try again."
    }

    function clearSelection() {
        if (!actionsAvailable || penDown)
            return
        resetAccess()
        needsSelection = false
        actionNote = "Selection cleared. Normal document settings apply."
    }

    readonly property string actionSubject: needsSelection ? "the selection" : hasText ? "this text" :
        hasInk ? "my sketch" : attachView ? "the attached view" :
        documentsAvailable && access.textEnabled && documentId() ? "this document" : "the text below"

    function addPrompt(action, language) {
        if (!access.choosing || !actionsAvailable || penDown || !selectionReady)
            return
        const subject = actionSubject
        const atEnd = !draft.length
        const suffix = action === "Translate" ? " into " + language :
                       action === "Summarize" ? " in a few bullet points" :
                       action === "Explain" ? " in plain language" : " and suggest corrections"
        const text = action + " " + subject + suffix + "." +
                     (draft.length || subject === "the text below" ? "\n\n" + draft : "")
        access.choosing = false
        if (overDraftLimit(text)) {
            actionNote = "Not added. Shorten your draft to fit the prompt in 4,096 UTF-8 bytes."
            return
        }
        draft = text
        mode = "type"
        keyboard.hardwareKey({key: atEnd ? Qt.Key_End : Qt.Key_Home})
        forceActiveFocus()
    }

    function clearConversation() {
        confirmClear = false
        pageContext.cancel()
        messages = []
        otherDraft = null
        if (!changed)
            errorText = ""
        attachView = false
        keyboard.reset()
        ink.clear()
        mode = "type"
        resetAccess()
        needsSelection = false
        actionNote = ""
        reviewDraft = false
        showUsage = false
    }

    function ownsHistory() {
        return !changed && !staleDocument && history.available && history.session === session && history.document === documentId()
    }

    function showHistory(startNew) {
        if (busy || checking || !composing || penDown || !verifyDocument() || !ownsHistory())
            return
        confirmClear = false
        // Looking at another chat is not a thread change. Keep the draft
        // and its grants until the user actually confirms a switch.
        if (!historyThreads)
            disarmView()
        else if (pageContext.selecting)
            pageContext.clearSelection()
        history.show(startNew)
    }

    function newChat() {
        if (busy || checking || penDown || !composing || !verifyDocument())
            return
        if (history.available && !changed) {
            showHistory(true)
            return
        }
        // Reconnecting a stale conversation never deletes another account's
        // history. The fresh bridge must first authenticate its own scope.
        updates.reset()
        history.reset()
        web.identify(null)
        historySupported = historyThreads = false
        streamingAvailable = false
        documentActions = false
        provider = ""
        openRouterModel = ""
        session = ""
        documentsAvailable = false
        bridgeState = "offline"
        clearConversation()
        if (opened)
            checkHealth()
    }

    function liveView() {
        return chat.parent && chat.parent.rmSceneView ? chat.parent.rmSceneView : null
    }

    function documentId() {
        const view = liveView(), doc = view && view.document
        return doc ? pageContext.uuid(doc.id) : ""
    }

    function currentKey() {
        // Do not trust a cached binding here. A scene may replace an ID
        // in place without notifying QML, even on a similarly titled book.
        const view = liveView(), doc = view && view.document
        return (doc && pageContext.uuid(doc.id)) || (pageContext.documentSerial + ":" + (doc && doc.id || ""))
    }

    function verifyDocument() {
        if (!initialized || staleDocument)
            return false
        const view = liveView()
        if (currentKey() === conversationKey && view === pageContext.sceneView
                && (!view || (view.document || null) === pageContext.document))
            return true
        // Unbind the stale scene until a deliberate reopen. Do not let the
        // triggering tap or late response issue a load against either book.
        staleDocument = true
        documentChanged(false)
        return false
    }

    Component.onCompleted: {
        conversationKey = currentKey()
        initialized = true
    }

    function documentChanged(reload = true) {
        const key = currentKey()
        if (!initialized)
            return
        ++access.grantRevision // Even a replacement view of the same book ends a held tap.
        if (reload && key === conversationKey)
            return
        conversationKey = key
        showModel = false
        // Do this synchronously even when the tab is hidden. Neither a late
        // model answer nor a previous visit's local write may reach this view.
        history.reset()
        web.hide()
        disarmView()
        if (request) {
            const xhr = request
            const handle = xhr.readyState === XMLHttpRequest.DONE ? null : turn.cancel
            ++attempt
            clearTurn()
            xhr.abort()
            if (handle)
                cancelGeneration(handle, true)
        }
        if (cancelRequest) {
            cancelTimeout.stop()
            cancelRequest.onreadystatechange = function() {}
            cancelRequest = null
        }
        clearConversation()
        if (reload && opened && historySupported && !checking && bridgeState === "ready" && !updates.installing)
            history.activate(session, documentId(), true)
    }

    function createRequest() {
        return new XMLHttpRequest()
    }

    // Only a deliberate dock change, drag-end or reset queues a write. Keep
    // this separate from chat so a resize cannot delay Stop or Send. A later
    // gesture supersedes an in-flight save, never the other way around.
    Item {
        id: placement
        visible: false
        property string owner: ""
        property string error: ""
        property int revision: 0
        property bool dirty: false
        property bool queued: false
        property var request: null
        readonly property bool idle: !chat.busy && !chat.checking && !chat.penDown && !chatPanel.resizing
        onIdleChanged: if (idle && queued) settle.restart()

        function valid(value) {
            return !!value && Object.keys(value).length === 3 && (value.dock === "side" || value.dock === "bottom")
                && [value.side, value.bottom].every(n => Number.isInteger(n) && n >= 0 && n < 10000)
        }

        function identify(info, token) {
            if (owner && owner !== info.session)
                disconnect()
            if (!valid(info.layout)) {
                disconnect()
                return
            }
            owner = info.session
            if (dirty || token !== revision || chat.request || chat.penDown || chatPanel.resizing)
                return
            chatPanel.widthRatio = info.layout.side / 10000
            chatPanel.heightRatio = info.layout.bottom / 10000
            chat.bottomDocked = info.layout.dock === "bottom"
        }

        function remember() {
            ++revision
            dirty = true
            if (!chat.layoutAvailable) {
                error = "Layout kept in this panel only. The bridge cannot save it."
                return
            }
            error = ""
            queued = true
            flush()
        }

        function flush() {
            if (!queued || request || !idle || !chat.layoutAvailable)
                return
            queued = false
            const current = revision
            const value = {session: owner, dock: chat.bottomDocked ? "bottom" : "side",
                           side: Math.round(chatPanel.widthRatio * 10000), bottom: Math.round(chatPanel.heightRatio * 10000)}
            const xhr = chat.createRequest()
            request = xhr
            deadline.restart()
            xhr.onreadystatechange = function() {
                if (xhr !== request || xhr.readyState !== XMLHttpRequest.DONE)
                    return
                if (xhr.status === 409) {
                    disconnect()
                    if (!chat.busy && !chat.checking && chat.session === value.session)
                        chat.bridgeChanged()
                    return
                }
                let saved = null
                if (xhr.status === 200) {
                    try { saved = JSON.parse(xhr.responseText) } catch (e) { /* unconfirmed */ }
                }
                finish(current === revision && valid(saved) && saved.dock === value.dock
                       && saved.side === value.side && saved.bottom === value.bottom)
            }
            try {
                xhr.open("POST", "http://127.0.0.1:47831/v1/layout")
                xhr.setRequestHeader("Content-Type", "application/json")
                xhr.send(JSON.stringify(value))
            } catch (e) { finish(false) }
        }

        function detach() {
            deadline.stop()
            const xhr = request
            request = null
            if (xhr && xhr.readyState !== XMLHttpRequest.DONE) xhr.abort()
        }

        function disconnect() {
            detach()
            settle.stop()
            queued = false
            owner = ""
            if (dirty) error = "Layout kept in this panel only. Resize or switch to save again."
        }

        function finish(ok) {
            detach()
            if (queued) {
                flush()
                return
            }
            dirty = !ok
            error = ok ? "" : "Could not save the layout. Resize or switch to try again."
        }

        Component.onDestruction: detach()
        Timer { id: deadline; interval: 5000; onTriggered: placement.finish(false) }
        Timer { id: settle; interval: 100; onTriggered: placement.flush() }
    }

    function cancelHealth() {
        healthTimeout.stop()
        const xhr = healthRequest
        healthRequest = null
        if (xhr && xhr.readyState !== XMLHttpRequest.DONE)
            xhr.abort()
    }

    // Health checks are local. Only an actual panel opening can request a
    // daily release check; a submission never checks for updates.
    function checkHealth(opening = false) {
        cancelHealth()
        const xhr = createRequest()
        const layoutToken = preparing || placement.dirty ? -1 : placement.revision
        healthRequest = xhr
        healthTimeout.start()
        xhr.onreadystatechange = function() {
            if (xhr !== healthRequest || xhr.readyState !== XMLHttpRequest.DONE)
                return
            let info = null
            if (xhr.status === 200) {
                try { info = JSON.parse(xhr.responseText) } catch (error) { /* unavailable */ }
            }
            finishHealth(info, opening, layoutToken)
        }
        try {
            xhr.open("GET", "http://127.0.0.1:47831/health")
            xhr.setRequestHeader("X-InkBot-History", "1")
            xhr.setRequestHeader("X-InkBot-Threads", "1")
            xhr.setRequestHeader("X-InkBot-Actions", "1")
            xhr.setRequestHeader("X-InkBot-Access", "1")
            xhr.setRequestHeader("X-InkBot-Layout", "1")
            xhr.setRequestHeader("X-InkBot-Web", "1")
            if (preparing)
                xhr.setRequestHeader("X-InkBot-Cancel", "1")
            else
                xhr.setRequestHeader("X-InkBot-Updates", "1")
            xhr.send()
        } catch (error) {
            finishHealth(null)
        }
    }

    // Only the active bridge knows which OpenRouter model was started. No
    // catalog fetch, saved profile read or interpretation of provider text.
    function runningModel(info) {
        const id = info.openRouterModel
        if (info.provider !== "openrouter" || typeof id !== "string" || id.length > 256
                || !/^[A-Za-z0-9_@./:+~-]+$/.test(id) || id.startsWith("~/")
                || id.split("/").some(part => !/[A-Za-z0-9]/.test(part) || part.endsWith(":")
                    || /^([.:]|sk[-_]|gh[pousr]_|github_pat_|https?:|file:|data:)/i.test(part)))
            return ""
        return id
    }

    function finishHealth(info, opening = false, layoutToken = placement.revision) {
        cancelHealth()
        if (changed || !verifyDocument())
            return // Never use a check from the previous conversation.
        if (!info || info.ok !== true
                || typeof info.provider !== "string" || !Object.keys(providers).includes(info.provider)
                || info.demo !== (info.provider === "demo")
                || (info.historyThreads !== undefined && typeof info.historyThreads !== "boolean")
                || (info.historyThreads === true && info.history !== true)
                || (info.requestId !== undefined && (typeof info.requestId !== "string" || !/^[0-9a-f]{32}$/.test(info.requestId)))
                || typeof info.session !== "string" || !/^[0-9a-f]{32}$/.test(info.session)) {
            bridgeState = "offline"
            placement.disconnect()
            openRouterModel = ""
            documentsAvailable = false
            documentActions = false
            web.identify(null)
            resetAccess()
            reviewDraft = false
            if (updates.installing)
                updates.unreachable()
            else
                updates.reset()
            if (preparing)
                fail("Cannot verify the InkBot bridge. Check that it is running, then retry.")
            return
        }
        // Never reinterpret an active revision with another history protocol.
        // In particular a missing opt-in flag must not turn New into Clear.
        const threaded = info.historyThreads === true
        if (session && (provider !== info.provider || session !== info.session
                || (historyThreads !== threaded && (historyThreads || history.available)))) {
            const recovering = updates.installing
            bridgeChanged()
            // Reading the new bridge's local receipt is safe; never assign
            // the new session or provider to the previous conversation.
            if (recovering)
                updates.identify(info, false, true)
            return
        }
        const wasOffline = bridgeState === "offline"
        const duringSubmit = preparing
        const hadDocuments = documentsAvailable
        provider = info.provider
        openRouterModel = runningModel(info)
        session = info.session
        bridgeState = "ready"
        streamingAvailable = !info.demo && info.streaming === true
        documentsAvailable = !info.demo && info.documents === true
        documentActions = documentsAvailable && info.documentActions === true
        access.identify(info)
        web.identify(info)
        // A preflight response must never rearrange the editor or override
        // a just-saved layout with the state from a previous health request.
        if (!duringSubmit) {
            placement.identify(info, layoutToken)
            updates.identify(info, opening)
        }
        if (!request && !cancelRequest && !updates.installing) {
            historySupported = info.history === true
            historyThreads = threaded
            if (!historySupported)
                history.reset()
            else if (!preparing || wasOffline || !history.available || (!history.revision && !history.error)) {
                const id = documentId()
                if (id && preparing) {
                    // A recovered bridge may restore context the author of
                    // an offline draft has not seen. Require a fresh Send.
                    preparing = false
                    reviewDraft = true
                }
                history.activate(session, id, true)
            }
        }
        if (preparing && !wasOffline && submission && submission.model !== openRouterModel) {
            fail("OpenRouter model changed. Nothing sent. Check the model and retry.")
            return
        }
        if (preparing && !wasOffline && submission && submission.web !== web.allowed) {
            fail("Web access changed. Nothing sent. Review Web before retrying.")
            return
        }
        if (preparing && !wasOffline && hadDocuments !== documentsAvailable && access.textEnabled) {
            fail("Document access changed. Review the settings before retrying.")
            return
        }
        if (wasOffline && !request && provider !== "demo" && (hasText || hasInk)) {
            // An offline draft (including Retry) needs a new, informed submit.
            preparing = false
            errorText = ""
            reviewDraft = true
            return
        }
        if (preparing)
            prepareMessage(info.demo ? "" : info.requestId)
    }

    function bridgeChanged() {
        updates.reset()
        history.reset()
        web.identify(null)
        historySupported = historyThreads = false
        bridgeState = "changed"
        placement.disconnect()
        openRouterModel = ""
        documentsAvailable = false
        documentActions = false
        confirmClear = false
        attachView = false
        showUsage = false
        reviewDraft = false
        fail("InkBot changed. Reopen the panel and start a new chat.")
    }

    function saveDraft() {
        return {mode: mode, text: draft, ink: ink.saveDraft(), needsSelection: needsSelection}
    }

    function loadDraft(saved) {
        needsSelection = !!(saved && saved.needsSelection)
        keyboard.reset()
        ink.restoreDraft(saved ? saved.ink : null)
        if (saved) {
            draft = saved.text
            keyboard.hardwareKey({key: Qt.Key_End})
        }
        mode = saved ? saved.mode : "read"
    }

    function swapDrafts() {
        if (!otherDraft || busy || checking || changed || ink.writing)
            return
        const saved = otherDraft
        otherDraft = draft.length || hasInk ? saveDraft() : null
        attachView = false
        resetAccess()
        errorText = ""
        loadDraft(saved)
    }

    function clearTurn() {
        timeout.stop()
        request = null
        turn = null
        partial = ""
        readingDocuments = false
    }

    function fail(message, disconnected = false) {
        resetAccess()
        timeout.stop()
        if (preparing || changed)
            cancelHealth()
        attempt++
        pageContext.cancel()
        preparing = false
        if (request) {
            const xhr = request
            const saved = turn.draft
            const handle = turn.cancel
            clearTurn() // Invalidate both the timer and any synchronous abort callback.
            if (xhr.readyState !== XMLHttpRequest.DONE) {
                xhr.abort()
                if (handle && !changed)
                    cancelGeneration(handle)
            }
            if (disconnected && !changed) {
                updates.reset()
                bridgeState = "offline"
                placement.disconnect()
                openRouterModel = ""
                documentsAvailable = false
                documentActions = false
                web.identify(null)
            }
            if (draft.length || hasInk || ink.writing)
                otherDraft = saved
            else
                loadDraft(saved)
        }
        errorText = message
    }

    function stop() {
        if (request)
            fail(turn.cancel ? "Reply stopped." : "Stopped here. The provider may still be replying.")
    }

    // QML's xhr.abort() suppresses delivery but Qt can keep draining the
    // connection. Stop the exact upstream turn, never the next question.
    function cancelGeneration(handle, detached = false) {
        const xhr = createRequest()
        if (!detached) {
            cancelRequest = xhr
            cancelTimeout.restart()
            xhr.onreadystatechange = function() {
                if (xhr !== cancelRequest || xhr.readyState !== XMLHttpRequest.DONE)
                    return
                let ok = false
                try { ok = xhr.status === 200 && JSON.parse(xhr.responseText).ok === true } catch (error) { /* disconnected */ }
                finishCancel(ok)
            }
        }
        try {
            xhr.open("POST", "http://127.0.0.1:47831/v1/chat/cancel")
            xhr.setRequestHeader("Content-Type", "application/json")
            xhr.send(JSON.stringify(handle))
        } catch (error) {
            if (!detached)
                finishCancel(false)
        }
    }

    function finishCancel(ok) {
        cancelTimeout.stop()
        const xhr = cancelRequest
        cancelRequest = null
        if (!xhr)
            return
        if (xhr.readyState !== XMLHttpRequest.DONE)
            xhr.abort()
        if (xhr.readyState === XMLHttpRequest.DONE && xhr.status === 409)
            bridgeChanged()
        else if (!ok && !changed)
            errorText = "Stopped here. The provider may still be replying."
    }

    function disarmView() {
        const hadView = attachView
        resetAccess()
        attachView = false
        if (preparing)
            fail(hadView ? "View changed. Nothing sent. Select Attach view again to include it." :
                           "Message canceled. Nothing sent.")
        else
            pageContext.cancel()
    }

    // A reorder can change the native page without changing the displayed
    // number. Resample at press, release and after async health/capture;
    // keep the local identity out of the payload and completed history.
    function pageIdentity() {
        const view = pageContext.sceneView
        const page = view && Number.isInteger(view.page) ? view.page + 1 : 0
        return [currentKey(), pageContext.documentSerial, page, pageContext.pageKey(page),
                pageContext.document ? pageContext.document.pageCount : 0].join(":")
    }

    function threadScope() {
        return historyThreads && history.available ?
            [history.session, history.document, history.revision, history.thread].join(":") : ""
    }

    function inputScope() {
        return [session, pageIdentity(), threadScope(), access.grantRevision, draftRevision].join(":")
    }

    function permissions() {
        // The ordinary stored grants never widen a selected box, even when
        // library and page images are both on. Unidentified files get none.
        return {target: pageIdentity(), conversation: threadScope(), revision: access.grantRevision, model: openRouterModel,
                exposure: attachView || needsSelection ? pageContext.snapshot().rect : null,
                web: web.allowed, view: attachView, text: access.useText, selection: needsSelection,
                library: !needsSelection && access.library, images: !needsSelection && access.images,
                crop: access.selectionImages, requireCurrent: access.persistent}
    }

    function consentCurrent() {
        return selectionReady && JSON.stringify(submission) === JSON.stringify(permissions())
    }

    function send() {
        if (!canSend || !verifyDocument())
            return
        confirmClear = false
        errorText = actionNote = ""
        reviewDraft = false
        submission = permissions()
        preparing = true
        checkHealth()
    }

    function prepareMessage(requestId) {
        if (!verifyDocument()) return
        if (!consentCurrent()) {
            fail("Page or document access changed. Nothing sent. Review your settings.")
            return
        }
        const current = ++attempt
        const includeView = submission.view
        const selected = submission.selection
        const grants = documentsAvailable && submission.text ?
                       {library: submission.library, images: selected ? submission.crop : submission.images, selection: selected} : null
        const user = {role: "user", text: draft}
        if (hasInk)
            user.ink = ink.snapshot()
        timeout.restart()
        try {
            pageContext.prepare(includeView, function(fields, error) {
                if (current !== attempt || !preparing || !verifyDocument())
                    return
                if (error || (includeView && (!fields || !fields.pageImage))) {
                    fail(error || "Could not attach this view. Try again or deselect Attach view.")
                    return
                }
                if (!consentCurrent() || (selected && (!fields || !fields.documents || !fields.context
                        || !fields.context.page || !fields.context.viewport || !fields.documents.region
                        || fields.documents.selection !== true || fields.documents.id !== documentId()
                        || fields.documents.library !== false || fields.documents.images !== submission.crop
                        || fields.pageImage))) {
                    fail("Selection or document access changed. Nothing sent.")
                    return
                }
                // Strip UI-only markers. Previous views and document metadata
                // are not kept or reattached, even when retrying a request.
                const history = messages.slice(-10).map(function(message) {
                    const entry = {role: message.role, text: message.text}
                    if (message.ink)
                        entry.ink = message.ink
                    return entry
                })
                const body = {session: session, messages: history.concat([user])}
                if (requestId)
                    body.requestId = requestId
                if (submission.web)
                    body.webSearch = true
                if (fields && fields.context)
                    body.context = fields.context
                if (fields && fields.documents) {
                    body.documents = fields.documents
                    if (submission.requireCurrent) {
                        if (!body.documents.id || body.documents.id !== documentId()) {
                            fail("Saved document changed. Nothing sent.")
                            return
                        }
                        body.documents.requireCurrent = true
                    }
                    if (documentActions)
                        body.documents.sourcePages = true
                } else if (access.expanded) {
                    fail("Saved document unavailable. Check document access and retry.")
                    return
                }
                if (includeView)
                    body.pageImage = fields.pageImage
                post(current, body, user, includeView)
            }, grants)
        } catch (error) {
            fail("Could not prepare the message. Check the current page and retry.")
        }
    }

    function post(current, body, user, includeView) {
        // Consume only the one-shot grants (legacy permissions, view and crop).
        resetAccess()
        attachView = false
        if (streamingAvailable)
            body.stream = true
        const payload = JSON.stringify(body)
        if (includeView)
            user.includedView = true // UI only; never part of the wire payload.
        if (body.documents && body.documents.selection)
            user.includedSelection = true
        // Pin the question's submitted page (already rechecked after health),
        // not whichever page is visible when the answer finishes. With saved
        // tools off the native page key is still available for local history.
        const page = (body.context && body.context.page) || 0
        const pageKey = (body.documents && body.documents.pageId)
                     || (historyThreads && history.remember && page ? pageContext.pageKey(page) : "")
        const xhr = createRequest()
        const webTurn = body.webSearch === true
        tail = null
        turn = {
            draft: saveDraft(), user: user, conversation: submission.conversation,
            usingDocuments: !!body.documents, webSearch: webTurn,
            sourceDocumentKey: body.documents && body.documents.sourcePages ? body.documents.id : null,
            sourcePage: page, sourcePageKey: pageKey,
            sourceCount: body.context && body.context.pages,
            cancel: body.requestId ? {session: body.session, requestId: body.requestId} : null,
            display: messages.slice(2 - history.limit).concat([user, {role: "assistant", pending: true}]),
            streaming: streamingAvailable, cursor: 0, result: null,
            preview: {text: "", ends: [], shown: 0}
        }
        request = xhr
        loadDraft(null)
        preparing = false
        timeout.restart()
        xhr.onreadystatechange = function() {
            if (xhr !== request || current !== attempt || !verifyDocument())
                return
            if (xhr.readyState === XMLHttpRequest.DONE)
                finishPost(xhr)
            else if (turn.streaming && !partial)
                previewStream(xhr) // First words, including after a document reset.
        }
        try {
            xhr.open("POST", "http://127.0.0.1:47831/v1/chat")
            xhr.setRequestHeader("Content-Type", "application/json")
            if (webTurn)
                xhr.setRequestHeader("X-InkBot-Web-Status", "1")
            xhr.send(payload)
        } catch (error) {
            fail("Could not send to the local bridge. Please retry.", true)
        }
    }

    function previewStream(xhr) {
        if (xhr && verifyDocument() && xhr.readyState === XMLHttpRequest.LOADING && xhr.status === 200
                && !readStream(xhr.responseText, false))
            fail(invalidReply)
    }

    // Keep actual delta boundaries, never invent a typing effect for a single
    // block. Catch up in at most eight refreshes even for a 32 KiB burst.
    function nextBatch(preview) {
        const target = preview.shown + Math.max(28, Math.ceil(preview.text.length / 8))
        const ends = preview.ends
        let count = 0
        while (count < ends.length && preview.shown < target)
            preview.shown = ends[count++]
        if (count)
            ends.splice(0, count)
        return preview.text.slice(0, preview.shown)
    }

    function paintTail(display, preview, prefix = "") {
        const text = prefix || nextBatch(preview)
        tail = preview.ends.length ? {display: display, preview: preview, text: text} : null
    }

    function discardPreview(preview) {
        preview.text = ""
        preview.ends.length = 0
        preview.shown = 0
        transcript.sawPartial = false
    }

    function knownWebStatus(value) {
        return value === "empty" || value === "unavailable" || value === "unused" || value === "rejected"
    }

    function terminalReply(event, fields) {
        if (typeof event.reply !== "string")
            return false
        let count = 1
        if (Array.isArray(event.sources)) {
            ++count
            if (turn.sourceDocumentKey !== null && Array.isArray(event.sourcePages))
                ++count
        }
        if (turn.webSearch && knownWebStatus(event.webStatus))
            ++count
        return fields === count // Keep the stream strict, including against mixed error/reply events.
    }

    // Qt exposes the cumulative response while LOADING. Consume only complete
    // lines: even a UTF-8 character may straddle network reads. Update one
    // Text item per batch, not the entire transcript for every provider token.
    function readStream(text, done) {
        const state = turn
        if (typeof text !== "string" || text.length < state.cursor || text.length > 1024 * 1024)
            return false
        const preview = state.preview
        let next = preview.text
        let reading = readingDocuments
        try {
            while (state.cursor < text.length) {
                const end = text.indexOf("\n", state.cursor)
                if (end < 0)
                    break
                if (state.result)
                    return false
                const event = JSON.parse(text.slice(state.cursor, end))
                const fields = Object.keys(event).length
                state.cursor = end + 1
                if (fields === 1 && typeof event.delta === "string") {
                    next += event.delta
                    if (next.length > 32768)
                        return false
                    if (event.delta.length)
                        preview.ends.push(next.length)
                    reading = false
                } else if (fields === 1 && event.reset === true) {
                    next = ""
                    discardPreview(preview)
                    reading = true
                } else if (terminalReply(event, fields)) {
                    state.result = event
                } else if (fields === 2 && typeof event.error === "string" && Number.isInteger(event.status)
                           && event.status >= 400 && event.status < 600) {
                    state.result = event
                } else {
                    return false
                }
            }
        } catch (error) {
            return false
        }
        if (state.result && state.result.error !== undefined) {
            // DONE still handles the status and restores the draft. Do not
            // reveal any more of a failed answer while waiting for it.
            discardPreview(preview)
            partial = ""
            readingDocuments = false
        } else {
            preview.text = next
            if (!done) {
                // A poll can follow LOADING before the first prefix paints.
                if (preview.shown === 0 || transcript.sawPartial)
                    partial = nextBatch(preview)
                readingDocuments = reading
            }
        }
        return !done || (state.cursor === text.length && !!state.result)
    }

    // Keep malformed or unnegotiated labels passive. Never parse a path,
    // page number or URL from a source string or from the assistant's prose.
    function addSources(reply, result) {
        if ((!turn.usingDocuments && !turn.webSearch) || !Array.isArray(result.sources))
            return
        reply.sources = result.sources.slice(0, 6)
            .filter(label => typeof label === "string" && label.trim())
            .map(label => Array.from(label).slice(0, 180).join("").replace(/\s+/g, " "))
        const id = turn.sourceDocumentKey
        const pages = result.sourcePages
        if (!id || id !== documentId() || !Array.isArray(pages) || pages.length !== result.sources.length
                || pages.length !== reply.sources.length || !pages.every(n => Number.isInteger(n) && n >= 0 && n <= 32768)
                || turn.sourceCount !== pageContext.document.pageCount
                || (turn.sourcePageKey && turn.sourcePageKey !== pageContext.pageKey(turn.sourcePage)))
            return
        const keys = pages.map(n => n && (!turn.user.includedSelection || n === turn.sourcePage) ? pageContext.pageKey(n) : "")
        if (keys.some(Boolean)) {
            reply.sourceDocumentKey = id
            reply.sourcePageKeys = keys
            reply.sourcePages = pages.map((n, i) => keys[i] ? n : 0)
        }
    }

    function openSource(message, index) {
        if (penDown || !verifyDocument() || !transcript.canJump || !messages.includes(message) || !Number.isInteger(index) || index < 0
                || !message.sourcePages || index >= message.sourcePages.length || !message.sourcePageKeys
                || !message.sourcePageKeys[index] || message.sourceDocumentKey !== documentId())
            return
        const page = message.sourcePages[index]
        if (!Number.isInteger(page) || page < 1 || page > transcript.pageCount)
            return
        disarmView()
        actionNote = pageContext.jumpToPage(page, message.sourceDocumentKey, message.sourcePageKeys[index]) ? "" :
                     "Cannot open that source. The page may have changed."
    }

    readonly property string invalidReply: "Invalid response from the InkBot bridge. Please retry."
    function finishPost(xhr) {
        let status = xhr.status
        let result = null
        if (status === 200 && turn.streaming) {
            if (readStream(xhr.responseText, true)) {
                result = turn.result
                if (result.error !== undefined)
                    status = result.status
            }
        } else {
            try { result = JSON.parse(xhr.responseText) } catch (error) { /* stopped bridge */ }
        }
        if (status === 409) {
            bridgeChanged()
            return
        }
        if (turn.conversation !== threadScope()) {
            fail("Active chat changed. Reply not added. Review this chat before retrying.")
            return
        }
        if (status === 429 && provider === "chatgpt") {
            showUsage = true
            if (result && typeof result.error === "string" && result.error.startsWith("ChatGPT usage limit reached.")) {
                fail("ChatGPT usage limit reached.")
                return
            }
        }
        if (status !== 200 || !result || typeof result.reply !== "string"
                || !result.reply.trim() || utf8Length(result.reply) > 32768) {
            fail(status === 0 ? "Cannot reach the InkBot bridge. Start it, then retry." :
                 result && typeof result.error === "string" && result.error ? result.error : invalidReply, status === 0)
            return
        }
        const reply = {role: "assistant", text: result.reply}
        if (turn.webSearch && knownWebStatus(result.webStatus))
            reply.webStatus = result.webStatus
        addSources(reply, result)
        const user = turn.user
        messages = messages.concat([user, reply]).slice(-history.limit)
        const preview = turn.preview
        // LOADING and DONE can run before a single frame is drawn. Keep an
        // unpainted first prefix even with just one delta left. If the reader
        // already saw a batch, advance normally instead of holding it again.
        if (opened && transcript.following && preview.ends.length && preview.text.trim() === reply.text) {
            const prefix = transcript.sawPartial ? "" : preview.text.slice(0, preview.shown)
            paintTail(turn.display, preview, prefix)
        }
        const page = turn.sourcePage, pageKey = turn.sourcePageKey
        clearTurn()
        if (ownsHistory())
            history.append(user, reply, page, pageKey)
    }

    onOpenedChanged: {
        confirmClear = false
        if (opened) {
            if (staleDocument) {
                conversationKey = currentKey()
                staleDocument = false
            }
            forceActiveFocus()
            if (verifyDocument()) checkHealth(true)
        } else {
            tail = null
            openRouterModel = ""
            showModel = false
            focus = false
            cancelHealth()
            history.hide()
            web.hide()
            disarmView()
        }
    }
    onVisibleChanged: if (!visible) opened = false
    onDraftChanged: {
        ++draftRevision
        if (!busy && !changed) errorText = actionNote = ""
    }
    Keys.onPressed: function(event) {
        if (!opened)
            return
        event.accepted = true
        if (penDown)
            return
        if (pageContext.selecting) {
            if (event.key === Qt.Key_Escape)
                pageContext.clearSelection()
            return
        }
        if (showModel) {
            if (event.key === Qt.Key_Escape && !event.isAutoRepeat)
                showModel = false
            return
        }
        if (web.editing) {
            if (event.key === Qt.Key_Escape && !event.isAutoRepeat && !web.pending)
                web.hide()
            return
        }
        if (access.choosing) {
            access.quickKey(event)
            return
        }
        if (history.editing) {
            if (event.key === Qt.Key_Escape && !event.isAutoRepeat)
                history.back()
            return
        }
        if (updates.editing) {
            if (event.key === Qt.Key_Escape && !event.isAutoRepeat)
                updates.back()
            return
        }
        if (access.editing) {
            if (event.key === Qt.Key_Escape && !access.saving)
                access.resetGrants()
            return
        }
        if (reviewingView) {
            if (event.key === Qt.Key_Escape)
                pageContext.cancelView()
            return
        }
        if (event.key === Qt.Key_Escape)
            opened = false
        else if ((event.modifiers & Qt.ControlModifier)
                 && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
            if (!event.isAutoRepeat)
                send()
        } else if (canEdit && mode === "type")
            keyboard.hardwareKey(event)
    }
    Component.onDestruction: {
        attempt++
        cancelHealth()
        if (cancelRequest)
            cancelRequest.onreadystatechange = function() {}
        if (request) {
            request.abort()
            if (turn.cancel)
                cancelGeneration(turn.cancel, true)
        }
    }
    Timer {
        id: cancelTimeout
        interval: 3000
        onTriggered: chat.finishCancel(false)
    }
    Timer {
        // Some Qt versions only notify LOADING once.
        interval: 100
        repeat: true
        running: !!chat.request && chat.turn.streaming
        onTriggered: chat.previewStream(chat.request)
    }
    Timer {
        // Give the first prefix a full interval, independent of the poll clock.
        interval: 100
        repeat: true
        running: !!chat.tail
        onTriggered: if (chat.tail && chat.verifyDocument()) chat.paintTail(chat.tail.display, chat.tail.preview)
    }
    Timer {
        id: healthTimeout
        interval: 4000
        onTriggered: chat.finishHealth(null)
    }
    Timer {
        id: timeout
        interval: 120000
        onTriggered: chat.fail("Request timed out. Check the connection before retrying.")
    }
    Timer {
        running: chat.confirmClear
        interval: 4000
        onTriggered: chat.confirmClear = false
    }
    PageContext {
        id: pageContext
        sceneView: chat.staleDocument ? null : chat.liveView()
        // Only the desktop preview and tests opt into native Qt captures.
        allowQtGrab: !!chat.parent && chat.parent.rmAllowQtGrab === true
        panel: chatPanel
        bottomDocked: chat.bottomDocked
        active: chat.opened
        readonly property string observedPageKey: pageKey(info.page)
        onObservedPageKeyChanged: if (chat.initialized) access.resetGrants()
        onDocumentKeyChanged: if (!chat.staleDocument) chat.documentChanged()
        onDocumentSerialChanged: if (!chat.staleDocument) chat.documentChanged()
        onTickChanged: if (active) chat.verifyDocument()
        onViewportTextChanged: ++chat.draftRevision
        onViewPreviewChanged: ++chat.draftRevision
        // Even a close or resize during the first stroke must not silently
        // restore ordinary (wider) grants when the panel comes back.
        onSelectionContactChanged: if (selectionContact && selecting) chat.needsSelection = true
        onHasSelectionChanged: if (hasSelection) chat.needsSelection = true
        onSelectionError: function(message) {
            if (chat.preparing)
                chat.fail(message)
            else {
                access.resetGrants()
                chat.needsSelection = true
                chat.actionNote = message
            }
        }
        onPageTextChanged: {
            if ((access.expanded || chat.needsSelection) && chat.preparing)
                chat.fail("Page changed. Check document access before retrying.")
            else
                access.resetGrants()
        }
    }

    KeyButton {
        objectName: "chatTab"
        inkChat: true
        inkChatBusy: chat.busy
        inkChatView: pageContext.sceneView
        visible: !chat.opened
        text: "InkBot"
        selected: true
        onClicked: chat.opened = true
    }

    Rectangle {
        id: chatPanel
        objectName: "chatPanel"
        visible: chat.opened
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        // Each dock remembers its own fraction. Rotation changes only the
        // presented dimensions; never overwrite the user's requested size.
        property real widthRatio: 0
        property real heightRatio: 0
        readonly property int maximumHeight: Math.round(chat.height * 0.77)
        readonly property int minimumHeight: Math.min(maximumHeight,
            Math.max(Math.round(chat.height * 0.24), chat.width >= 576 ? 242 : 396))
        readonly property int defaultHeight: Math.max(minimumHeight, Math.round(chat.height / 3))
        height: !chat.bottomDocked ? chat.height : heightRatio ? boundedHeight(chat.height * heightRatio) : defaultHeight
        readonly property int maximumWidth: Math.round(Math.min(chat.width * 0.77, chat.height * 1.04))
        readonly property int defaultWidth: Math.min(maximumWidth, Math.round(Math.max(352,
            chat.width * (chat.width > chat.height ? 0.46 : chat.width < 1050 ? 0.66 : 0.56))))
        readonly property int minimumWidth: Math.min(defaultWidth, Math.max(320,
            Math.round(Math.min(chat.width, chat.height) * 0.4)))
        readonly property bool resizing: resizeHandle.pressed
        width: chat.bottomDocked ? chat.width : widthRatio ? boundedWidth(chat.width * widthRatio) : defaultWidth
        color: "white"
        // A short dock puts the editor beside the controls and conversation.
        // Very wide landscapes have room for an independent transcript lane.
        readonly property bool split: chat.bottomDocked && width >= 576 && height < width * 0.81
        readonly property bool panoramic: split && width >= 79 * Math.max(11, Math.floor(height / 18.5))
        readonly property int bottomEm: !split ? Math.max(10, Math.floor(Math.min(width / 25.5, height / 36))) :
            panoramic ? Math.max(11, Math.floor(height / 18.5)) : Math.max(11, Math.floor(Math.min(width / 52, height / 22)))
        // Keep the compact vertical padding on height-limited layouts.
        readonly property int margin: height < chat.em * 38 ? Math.round(chat.em * 0.7) : chat.em
        readonly property real innerWidth: width - margin * 2
        readonly property int columnWidth: !split ? innerWidth : panoramic ? Math.round(chat.em * 26) :
            Math.round((innerWidth - margin * 2) / 2)
        readonly property real inputWidth: !split ? innerWidth : panoramic ? Math.round(chat.em * 27) : columnWidth
        readonly property real inputX: width - margin - inputWidth
        readonly property bool spread: split && chat.mode === "read" && !panoramic
        readonly property int menuEm: split ? Math.max(10, Math.min(chat.em, Math.floor((height - 2 * margin) / 20))) : chat.em
        readonly property int rowGap: split || (chat.web.available && height < chat.em * 41) ?
                                      Math.max(2, Math.round(chat.gap / 3)) : chat.gap

        function boundedWidth(value) {
            return Math.max(minimumWidth, Math.min(maximumWidth, Math.round(value)))
        }

        function boundedHeight(value) {
            return Math.max(minimumHeight, Math.min(maximumHeight, Math.round(value)))
        }

        function geometryChanged() {
            if (!chat.opened || !chat.initialized)
                return
            resizeHandle.cancelGesture()
            ++access.grantRevision
            if (chat.attachView || chat.preparing || (access.expanded && !access.persistent)
                    || pageContext.selecting || chat.needsSelection)
                chat.disarmView()
            pageContext.refresh()
            Qt.callLater(transcript.reflow)
        }
        onWidthChanged: geometryChanged()
        onHeightChanged: geometryChanged()
        onXChanged: geometryChanged()
        onYChanged: geometryChanged()

        // Only the panel consumes events. The exposed notebook remains live.
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            preventStealing: true
            onWheel: function(wheel) { wheel.accepted = true }
        }
        MultiPointTouchArea {
            anchors.fill: parent
            mouseEnabled: false
        }
        TapHandler {
            acceptedDevices: PointerDevice.Stylus
            gesturePolicy: TapHandler.ReleaseWithinBounds
            grabPermissions: PointerHandler.TakeOverForbidden
        }
        Rectangle {
            readonly property int thickness: Math.max(1, Math.round(chat.em * 0.09))
            width: chat.bottomDocked ? parent.width : thickness
            height: chat.bottomDocked ? thickness : parent.height
            color: "black"
        }

        // Stay entirely inside the panel; MouseArea also receives Marker
        // events on xochitl. Keep the grab across the notebook until lift.
        MouseArea {
            id: resizeHandle
            objectName: "resizeHandle"
            width: chat.bottomDocked ? chatPanel.width : chatPanel.margin
            height: chat.bottomDocked ? chatPanel.margin : chatPanel.height
            visible: chat.composing && (chat.bottomDocked ? chatPanel.maximumHeight > chatPanel.minimumHeight :
                                                          chatPanel.maximumWidth > chatPanel.minimumWidth)
            enabled: visible && !chat.preparing && !chat.checking && !chat.penDown
            preventStealing: true
            cursorShape: chat.bottomDocked ? Qt.SplitVCursor : Qt.SplitHCursor
            property real origin: 0
            property bool tracking: false
            property bool moving: false
            property int targetSize: 0

            function cancelGesture() {
                moving = false
                tracking = false
            }
            function measure(mouse) {
                const delta = origin - (chat.bottomDocked ? mouse.y : mouse.x)
                if (!tracking || (!moving && Math.abs(delta) < Math.max(4, chat.em / 5)))
                    return
                targetSize = chat.bottomDocked ? chatPanel.boundedHeight(chatPanel.height + delta) :
                                                 chatPanel.boundedWidth(chatPanel.width + delta)
                moving = true
            }
            onPressed: function(mouse) {
                origin = chat.bottomDocked ? mouse.y : mouse.x
                tracking = true
            }
            onPositionChanged: function(mouse) { measure(mouse) }
            onReleased: function(mouse) {
                measure(mouse)
                if (moving && targetSize !== (chat.bottomDocked ? chatPanel.height : chatPanel.width)) {
                    if (chat.bottomDocked) chatPanel.heightRatio = targetSize / chat.height
                    else chatPanel.widthRatio = targetSize / chat.width
                    placement.remember()
                }
                cancelGesture()
            }
            onCanceled: cancelGesture()
            onEnabledChanged: if (!enabled) cancelGesture()
            onDoubleClicked: {
                cancelGesture()
                if (!(chat.bottomDocked ? chatPanel.heightRatio : chatPanel.widthRatio) && !chat.layoutError)
                    return
                if (chat.bottomDocked) chatPanel.heightRatio = 0
                else chatPanel.widthRatio = 0
                placement.remember()
            }

            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                x: chat.bottomDocked ? (parent.width - width) / 2 : 0
                rotation: chat.bottomDocked ? 90 : 0
                width: Math.round(chatPanel.margin * 0.75)
                height: 4 * chat.em
                radius: Math.round(width / 3)
                color: "black"
                Row {
                    anchors.centerIn: parent
                    spacing: Math.max(2, Math.round(chat.em * 0.12))
                    Repeater {
                        model: 2
                        Rectangle {
                            width: Math.max(1, Math.round(chat.em * 0.07))
                            height: 2 * chat.em
                            color: "white"
                        }
                    }
                }
            }
        }
        // A slim, batched guide avoids reflowing the transcript, keyboard
        // and ink canvases at pen sample rate. Commit the size only on lift.
        Rectangle {
            id: resizeGuide
            objectName: "resizeGuide"
            z: 1
            visible: resizeHandle.moving
            readonly property int thickness: Math.max(4, Math.round(chat.em * 0.2))
            property int position: 0
            width: chat.bottomDocked ? chatPanel.width : thickness
            height: chat.bottomDocked ? thickness : chatPanel.height
            x: chat.bottomDocked ? 0 : position
            y: chat.bottomDocked ? position : 0
            color: "black"
            border.color: "white"
            Timer {
                running: resizeHandle.moving
                interval: 65
                triggeredOnStart: true
                repeat: true
                onTriggered: resizeGuide.position = (chat.bottomDocked ? chatPanel.height : chatPanel.width) - resizeHandle.targetSize
            }
        }

        Updates {
            id: updates
            anchors.fill: parent
            anchors.margins: chatPanel.margin
            em: chatPanel.menuEm
            active: chat.opened
            makeRequest: () => chat.createRequest()
            onStaleSession: chat.bridgeChanged()
            onRecheck: chat.checkHealth()
            onInstallingChanged: if (installing) chat.disarmView()
        }

        DocumentAccess {
            id: access
            anchors.fill: parent
            anchors.margins: chatPanel.margin
            visible: editing || choosing || history.editing || web.editing
            canChangeSettings: chat.actionsAvailable && !chat.penDown
            readScope: () => chat.inputScope()
            checkOwner: () => chat.verifyDocument()
            em: chatPanel.menuEm
            wide: chatPanel.split
            assistant: chat.assistant
            selectionOnly: chat.needsSelection
            hasSelection: pageContext.hasSelection
            subject: chat.actionSubject
            onAddPrompt: function(action, language) { chat.addPrompt(action, language) }
            onTextEnabledChanged: {
                if (!textEnabled)
                    pageContext.clearSelection()
                if (chat.preparing)
                    chat.fail("Document access changed. Nothing sent.")
            }
            hasDocument: !!pageContext.documentId
            hasMessages: chat.messages.length > 0
            hasDraft: !!chat.draft.length || chat.hasInk || !!chat.otherDraft || chat.attachView || chat.needsSelection
            historyThreads: chat.historyThreads
            pageNumber: pageContext.info.page || 0
            pageId: pageContext.observedPageKey
            pageTitle: pageContext.titleText
            makeRequest: () => chat.createRequest()
            onStaleSession: chat.bridgeChanged()
            onHistoryLoaded: function(rows) {
                if (!chat.ownsHistory()) return
                if (chat.historyThreads && hasDraft) {
                    // Another visit may have changed the active chat. Don't
                    // discard a draft or carry image consent to new context.
                    chat.disarmView()
                    chat.reviewDraft = true
                }
                chat.messages = rows
                if (rows.length && !hasDraft && !ink.writing)
                    chat.mode = "read"
            }
            onHistoryResumed: function(rows) {
                if (!chat.historyThreads || !chat.ownsHistory()) return
                chat.clearConversation()
                chat.messages = rows
                chat.mode = "read"
            }
            onHistoryErased: function(clearDraft) {
                if (!chat.ownsHistory()) return
                if (clearDraft) {
                    chat.clearConversation()
                } else {
                    if (chat.historyThreads) chat.disarmView()
                    chat.messages = []
                }
            }
        }

        Item {
            visible: chat.showModel
            anchors.fill: parent
            anchors.margins: chatPanel.margin
            Text {
                height: chat.buttonHeight
                verticalAlignment: Text.AlignVCenter
                text: "OpenRouter"
                font.pixelSize: Math.round(chat.em * 1.27)
                font.weight: Font.DemiBold
            }
            KeyButton {
                objectName: "modelBack"
                anchors.right: parent.right
                width: Math.round(chat.em * 4.4)
                height: chat.buttonHeight
                text: "Back"
                onClicked: chat.showModel = false
            }
            Column {
                width: parent.width
                y: chat.buttonHeight + chat.gap * 3
                spacing: chat.gap
                Text {
                    text: "Active model ID or alias"
                    font.pixelSize: chat.em
                    font.weight: Font.DemiBold
                }
                Text {
                    objectName: "modelId"
                    width: parent.width
                    text: chat.openRouterModel
                    textFormat: Text.PlainText
                    wrapMode: Text.WrapAnywhere
                    font.pixelSize: Math.round(chat.em * 1.1)
                }
            }
        }

        // Keep the notebook live, but replace the entire composer while the
        // one-use page image awaits inspection. No keyboard shortcut sends it.
        Item {
            id: review
            visible: chat.reviewingView
            anchors.fill: parent
            anchors.margins: chatPanel.margin
            Text {
                id: reviewTitle
                text: "Review page image"
                font.pixelSize: Math.round(chat.em * 1.35)
                font.weight: Font.DemiBold
            }
            Text {
                id: reviewHint
                width: parent.width
                anchors.top: reviewTitle.bottom
                anchors.topMargin: chat.gap
                text: preview.status === Image.Error ? "Cannot display this image. Cancel and try again." :
                      "Check for private information. Send this image and message to " + chat.assistant + "?" +
                      (chat.documentsAvailable ? "\nDocument access: " + access.summary : "")
                wrapMode: Text.WordWrap
                font.pixelSize: chat.em
            }
            Rectangle {
                width: parent.width
                anchors.top: reviewHint.bottom
                anchors.bottom: cancelButton.top
                anchors.topMargin: chat.gap
                anchors.bottomMargin: chat.gap
                color: "#eeeeee"
                border.color: "#888888"
                Image {
                    id: preview
                    objectName: "viewPreview"
                    anchors.fill: parent
                    anchors.margins: chat.gap
                    source: review.visible ? pageContext.viewPreview : ""
                    cache: false
                    fillMode: Image.PreserveAspectFit
                }
            }
            KeyButton {
                id: cancelButton
                objectName: "cancelView"
                text: "Cancel"
                width: (parent.width - chat.gap) / 2
                height: chat.buttonHeight
                anchors.bottom: parent.bottom
                onClicked: pageContext.cancelView()
            }
            KeyButton {
                objectName: "confirmView"
                pressScope: () => chat.inputScope()
                text: "Send once"
                selected: true
                enabled: chat.reviewingView && preview.status === Image.Ready
                width: cancelButton.width
                height: cancelButton.height
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                onClicked: pageContext.confirmView()
            }
        }

        Item {
            id: header
            visible: chat.composing
            x: chatPanel.margin
            y: chatPanel.margin
            width: chatPanel.columnWidth
            height: chat.buttonHeight * 2 + chat.gap
            readonly property int spacing: Math.round(chat.gap * 0.6)
            Text {
                objectName: "chatTitle"
                anchors.left: parent.left
                anchors.right: dockButton.left
                anchors.rightMargin: header.spacing
                height: chat.buttonHeight
                verticalAlignment: Text.AlignVCenter
                text: "InkBot"
                font.pixelSize: Math.round(chat.em * 1.45)
                font.weight: Font.DemiBold
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: Math.max(9, Math.round(chat.em * 0.85))
            }
            InkAction {
                id: dockButton
                objectName: "dockToggle"
                anchors.right: updateButton.visible ? updateButton.left : newButton.left
                anchors.rightMargin: header.spacing
                width: Math.round(chat.em * 4.3)
                height: chat.buttonHeight
                text: chat.bottomDocked ? "Side" : "Bottom"
                available: !chat.preparing && !chat.checking && !chat.changed && !chatPanel.resizing
                           && !pageContext.selecting && !chat.history.pending && !updates.installing
                onActivated: {
                    chat.confirmClear = false
                    chat.actionNote = ""
                    chat.bottomDocked = !chat.bottomDocked
                    placement.remember()
                }
            }
            InkAction {
                id: updateButton
                objectName: "updates"
                anchors.right: newButton.left
                anchors.rightMargin: header.spacing
                width: Math.round(chat.em * 4.4)
                height: chat.buttonHeight
                visible: !!updates.version
                available: !chat.busy && !chat.checking && !chat.changed
                selected: updates.notice
                text: updates.notice ? "Update\nv" + updates.info.latest : "Updates"
                onActivated: {
                    chat.confirmClear = false
                    chat.disarmView()
                    updates.editing = true
                }
            }
            InkAction {
                id: newButton
                objectName: "newChat"
                anchors.right: closeButton.left
                anchors.rightMargin: chat.gap
                width: Math.round(chat.em * 5)
                height: chat.buttonHeight
                available: !chat.busy && !chat.checking && !chat.staleDocument
                selected: chat.confirmClear
                text: chat.confirmClear ? "Clear?" : "New chat"
                onActivated: {
                    if (chat.confirmClear || (chat.history.available && !chat.changed))
                        chat.newChat()
                    else
                        chat.confirmClear = true
                }
            }
            KeyButton {
                id: closeButton
                objectName: "closeChat"
                anchors.right: parent.right
                width: Math.round(chat.em * 4.3)
                height: chat.buttonHeight
                text: "Close"
                onClicked: chat.opened = false
            }
            Item {
                id: indicator
                objectName: "contextIndicator"
                readonly property string text: pageContext.label
                readonly property int size: Math.round(chat.em * 0.8)
                anchors.bottom: parent.bottom
                anchors.left: circleButton.right
                anchors.leftMargin: chat.gap
                anchors.right: viewButton.left
                anchors.rightMargin: chat.gap
                height: chat.buttonHeight
                Text {
                    id: pageName
                    anchors.left: parent.left
                    anchors.right: pageNumber.left
                    anchors.rightMargin: chat.gap
                    height: pageLocation.visible ? parent.height / 2 : parent.height
                    verticalAlignment: Text.AlignVCenter
                    text: pageContext.titleText.replace(/\s+/g, " ") ||
                          (pageNumber.text || pageLocation.text ? "" : indicator.text)
                    textFormat: Text.PlainText
                    font.pixelSize: indicator.size
                    elide: Text.ElideMiddle
                }
                Text {
                    id: pageNumber
                    anchors.right: parent.right
                    height: pageName.height
                    verticalAlignment: Text.AlignVCenter
                    text: pageContext.pageText
                    font.pixelSize: indicator.size
                    font.weight: Font.DemiBold
                }
                Text {
                    id: pageLocation
                    visible: !!text
                    width: parent.width
                    anchors.bottom: parent.bottom
                    height: parent.height / 2
                    verticalAlignment: Text.AlignVCenter
                    text: pageContext.viewportText
                    font.pixelSize: indicator.size
                    fontSizeMode: Text.HorizontalFit
                    minimumPixelSize: Math.round(indicator.size * 0.75)
                    elide: Text.ElideRight
                    color: "#555555"
                }
            }
            InkAction {
                id: circleButton
                objectName: "circle"
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                width: Math.round(chat.em * 4.5)
                height: chat.buttonHeight
                text: pageContext.selecting ? "Cancel" : pageContext.hasSelection ? "Redraw" : "Circle"
                selected: pageContext.selecting
                available: chat.actionsAvailable
                onActivated: chat.circle()
            }
            InkAction {
                objectName: "clearSelection"
                anchors.fill: viewButton
                text: "Clear selection"
                visible: chat.needsSelection
                available: chat.actionsAvailable && !pageContext.selecting
                onActivated: chat.clearSelection()
            }
            InkAction {
                id: viewButton
                objectName: "attachView"
                visible: !chat.needsSelection
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                width: Math.round(chat.em * 7)
                height: chat.buttonHeight
                text: chat.attachView ? "Remove view" :
                      pageContext.rendererSupported ? "Attach view" : "View\nunavailable"
                selected: chat.attachView
                available: !chat.busy && !chat.changed && !chat.needsSelection && !pageContext.selecting
                           && (pageContext.canCapture || chat.attachView)
                onActivated: chat.attachView = !chat.attachView
            }
        }
        Rectangle {
            id: divider
            visible: chat.composing
            x: chatPanel.margin
            y: chatPanel.spread ? chatPanel.controlsBottom : header.y + header.height + chatPanel.rowGap
            width: chatPanel.spread ? chatPanel.innerWidth : chatPanel.columnWidth
            height: Math.max(1, Math.round(chat.em * 0.05))
            color: "#888888"
        }
        Item {
            id: providerRow
            visible: chat.composing
            x: chatPanel.spread ? chatPanel.inputX : chatPanel.margin
            y: chatPanel.spread ? chatPanel.margin : header.y + header.height + divider.height + 2 * chatPanel.rowGap
            width: chatPanel.columnWidth
            height: usageButton.height + (usageUrl.visible ? chat.gap + usageUrl.height : 0)
            FontMetrics {
                id: modelMetrics
                font.pixelSize: providerLabel.minimumPixelSize
                font.weight: Font.DemiBold
            }
            InkAction {
                anchors.fill: providerLabel
                visible: modelButton.visible
                available: modelButton.available
                color: pressed ? "#eeeeee" : "white"
                border.width: 0
                onActivated: modelButton.activated()
            }
            Text {
                id: providerLabel
                objectName: "providerStatus"
                readonly property string modelLabel: {
                    const prefix = "OpenRouter · "
                    const id = chat.openRouterModel
                    if (id.includes("/") && modelMetrics.advanceWidth(prefix + id) > width)
                        return prefix + "…/" + id.slice(id.lastIndexOf("/") + 1)
                    return prefix + id
                }
                width: parent.width - (usageButton.visible ? usageButton.width + chat.gap : 0)
                       - (modelButton.visible ? modelButton.width + chat.gap : 0)
                       - (historyButton.visible ? historyButton.width + chat.gap : 0)
                height: usageButton.height
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: Math.round(chat.em * 0.92)
                font.weight: Font.DemiBold
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: Math.round(chat.em * 0.7)
                elide: Text.ElideRight
                textFormat: Text.PlainText
                text: chat.changed ? "Previous chat: " + chat.assistant :
                      chat.checking && !chat.preparing ? "Checking InkBot…" :
                      chat.bridgeState === "offline" || !chat.provider ? "InkBot bridge unavailable" :
                      chat.openRouterModel ? modelLabel : chat.providers[chat.provider].status
            }
            InkAction {
                id: modelButton
                objectName: "modelButton"
                visible: !!chat.openRouterModel
                anchors.right: historyButton.visible ? historyButton.left : parent.right
                anchors.rightMargin: historyButton.visible ? chat.gap : 0
                width: Math.round(chat.em * 4.3)
                height: usageButton.height
                text: "Model"
                available: chat.actionsAvailable && !pageContext.selecting
                onActivated: {
                    chat.confirmClear = false
                    chat.showModel = true
                }
            }
            InkAction {
                id: historyButton
                objectName: "historyButton"
                visible: chat.historySupported && !chat.changed
                anchors.right: usageButton.visible ? usageButton.left : parent.right
                anchors.rightMargin: usageButton.visible ? chat.gap : 0
                width: Math.round(chat.em * (usageButton.visible ? 6 : 6.8))
                height: usageButton.height
                available: chat.history.available && !chat.busy && !chat.checking
                selected: !!chat.history.error
                text: !chat.history.available ? "Not saved" : chat.history.pending ? "History…" :
                      chat.history.error ? "History !" : chat.history.remember ? "History: On" : "History: Off"
                onActivated: chat.showHistory(false)
            }
            KeyButton {
                id: usageButton
                objectName: "manageUsage"
                visible: chat.provider === "chatgpt" && !chat.changed
                anchors.right: parent.right
                width: Math.round(chat.em * (historyButton.visible ? 6.8 : 7.5))
                height: Math.round(chat.em * 1.8)
                text: "Manage usage"
                selected: chat.showUsage
                onClicked: chat.showUsage = !chat.showUsage
            }
            Text {
                id: usageUrl
                objectName: "usageUrl"
                anchors.top: usageButton.bottom
                anchors.topMargin: chat.gap
                width: parent.width
                visible: usageButton.visible && chat.showUsage
                text: "https://chatgpt.com/settings/usage"
                textFormat: Text.PlainText
                font.pixelSize: Math.round(chat.em * 0.9)
                fontSizeMode: Text.HorizontalFit
                horizontalAlignment: Text.AlignHCenter
            }
        }
        Item {
            id: accessBar
            visible: chat.composing
            x: providerRow.x
            y: providerRow.y + providerRow.height + chatPanel.rowGap
            width: providerRow.width
            height: chat.buttonHeight
            InkAction {
                id: accessButton
                objectName: "documentAccess"
                visible: chat.documentsAvailable && !pageContext.selecting
                text: chat.needsSelection ? "Selection access" : "Document access"
                width: Math.round(chat.em * 8.8)
                height: parent.height
                available: chat.actionsAvailable
                selected: access.expanded
                onActivated: {
                    chat.actionNote = ""
                    access.editing = true
                }
            }
            InkAction {
                id: quickButton
                objectName: "quickActions"
                text: "Quick actions"
                visible: !pageContext.selecting
                anchors.right: parent.right
                width: Math.round(chat.em * 7.1)
                height: parent.height
                available: chat.actionsAvailable && chat.selectionReady
                onActivated: {
                    chat.confirmClear = false
                    chat.actionNote = ""
                    access.choosing = true
                }
            }
            Text {
                objectName: "documentAccessSummary"
                anchors.left: accessButton.visible ? accessButton.right : parent.left
                anchors.leftMargin: accessButton.visible ? chat.gap : 0
                anchors.right: quickButton.visible ? quickButton.left : parent.right
                anchors.rightMargin: quickButton.visible ? chat.gap : 0
                height: parent.height
                text: pageContext.selecting ? (chat.bottomDocked ? "Circle above. " : "Circle on the left. ") +
                      "The whole bounding box will be selected, including the corners." :
                      chat.documentsAvailable ? access.summary : "Start with a prompt for text or ink."
                textFormat: Text.PlainText
                verticalAlignment: Text.AlignVCenter
                wrapMode: Text.WordWrap
                font.pixelSize: Math.round(chat.em * 0.8)
                font.weight: access.expanded || pageContext.selecting ? Font.DemiBold : Font.Normal
                fontSizeMode: Text.Fit
                minimumPixelSize: Math.round(chat.em * 0.6)
            }
        }
        Item {
            id: webRow
            visible: chat.composing && chat.web.available
            x: providerRow.x
            y: accessBar.y + accessBar.height + chatPanel.rowGap
            width: providerRow.width
            height: chat.buttonHeight
            InkAction {
                id: webButton
                objectName: "webButton"
                width: Math.round(chat.em * 5.4)
                height: parent.height
                available: chat.actionsAvailable && !pageContext.selecting
                selected: chat.web.allowed
                text: chat.web.allowed ? "Web: On" : "Web: Off"
                onActivated: {
                    chat.confirmClear = false
                    chat.web.editing = true
                }
            }
            Text {
                objectName: "webDisclosure"
                anchors.left: webButton.right
                anchors.leftMargin: chat.gap
                anchors.right: parent.right
                height: parent.height
                text: chat.web.unconfirmed ? chat.web.warning : chat.web.allowed ? chat.web.disclosure :
                      "No DuckDuckGo searches. Tap Web to change this setting."
                textFormat: Text.PlainText
                verticalAlignment: Text.AlignVCenter
                wrapMode: Text.WordWrap
                font.pixelSize: Math.round(chat.em * 0.82)
                fontSizeMode: Text.Fit
                minimumPixelSize: Math.round(chat.em * 0.63)
            }
        }
        readonly property real controlsBottom: Math.max(header.y + header.height + rowGap,
            webRow.y + (webRow.visible ? webRow.height + rowGap : 0))
        // Keep separate columns in typing and handwriting modes. Read uses
        // the freed space for the answer rather than leaving a blank editor.
        readonly property bool separateEditor: split && chat.mode !== "read"
        readonly property real centerX: margin * 3 + columnWidth
        readonly property real centerWidth: inputX - 2 * margin - centerX
        Rectangle {
            visible: chat.composing && chatPanel.separateEditor
            x: chatPanel.inputX - chatPanel.margin
            y: chatPanel.margin
            height: chatPanel.height - 2 * chatPanel.margin
            width: divider.height
            color: "#cccccc"
        }
        Rectangle {
            visible: chat.composing && chatPanel.panoramic
            x: chatPanel.centerX - chatPanel.margin
            y: chatPanel.margin
            height: chatPanel.height - 2 * chatPanel.margin
            width: divider.height
            color: "#cccccc"
        }
        Transcript {
            id: transcript
            visible: chat.composing
            canJump: chat.actionsAvailable && chat.composing && !chat.needsSelection
                     && !pageContext.selecting && pageContext.canJump
            documentKey: pageContext.documentId
            pageCount: pageContext.info.pages || 0
            onSourceTapped: function(row, index) { chat.openSource(transcript.messages[row], index) }
            // On tablet Qt, even null → null can rebind messages and
            // re-enable following as the reader releases a scroll.
            onFollowingChanged: if (!following && chat.tail) chat.tail = null
            x: chatPanel.panoramic ? chatPanel.centerX : chatPanel.margin
            y: chatPanel.panoramic ? chatPanel.margin : chatPanel.controlsBottom
            width: chatPanel.separateEditor ? (chatPanel.panoramic ? chatPanel.centerWidth : chatPanel.columnWidth) :
                                              chatPanel.width - x - chatPanel.margin
            readonly property real limit: !chatPanel.split ? feedback.y - chat.gap :
                !chatPanel.separateEditor ? Math.min(feedback.y, actions.y) - chat.gap :
                chatPanel.panoramic && feedback.height ? feedback.y - chat.gap : chatPanel.height - chatPanel.margin
            height: Math.max(0, limit - y)
            em: chat.em
            messages: chat.turn ? chat.turn.display : chat.tail ? chat.tail.display : chat.messages
            partial: chat.tail ? chat.tail.text : chat.partial
            tailWebStatus: chat.tail && chat.messages.length ? (chat.messages[chat.messages.length - 1].webStatus || "") : ""
            assistant: chat.assistant
            heading: chat.provider === "demo" ? "Try the offline demo" :
                     chat.provider ? "Chat with " + chat.assistant : "Start a conversation"
            hint: pageContext.selecting ? "Draw one loop around the passage or diagram. This won’t mark your page." :
                  chat.needsSelection ? "Only the outlined area of the saved page is available for this question." :
                  chat.documentsAvailable && access.persistent && !access.hasDocument ?
                      "Saved tools are paused. Open a saved document to use them." :
                  chat.documentsAvailable && access.persistent && access.expanded ?
                      "The AI can request " + (access.library ? "text from other saved files" : "this file’s text") +
                      (access.images ? " and images of one page per question without preview" : "") +
                      ". Change Document access before sending." :
                  chat.documentsAvailable ?
                      "Choose Document access to control saved text, library search and scanned or handwritten pages." :
                      "The title, page and position are sent when available. " +
                      (pageContext.rendererSupported ? "Attach view includes a picture of the exposed page for one message." :
                                                       "Page images are unavailable here. Use Ink to share a sketch.")
        }
        // Some tablet renderers can leave offscreen replies visible through
        // the gaps around the composer. Mask only the lane below the transcript.
        Rectangle {
            visible: chat.composing
            x: transcript.x
            y: transcript.y + transcript.height
            width: transcript.width
            height: Math.max(0, chatPanel.height - y)
            color: "white"
        }
        Item {
            id: feedback
            visible: chat.composing
            readonly property bool footer: chatPanel.panoramic || chatPanel.spread
            x: chatPanel.panoramic ? chatPanel.centerX : chatPanel.spread ? chatPanel.margin : chatPanel.inputX
            width: chatPanel.panoramic ? chatPanel.centerWidth : chatPanel.inputWidth
            height: Math.max(status.visible ? status.height : 0, swap.visible ? swap.height : 0)
            y: footer ? chatPanel.height - chatPanel.margin - height : actions.y - (height ? height + chat.gap : 0)
            Text {
                id: status
                objectName: "chatError"
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - (swap.visible ? swap.width + chat.gap : 0)
                font.pixelSize: Math.round(chat.em * 0.84)
                font.weight: Font.DemiBold
                wrapMode: Text.Wrap
                // In a short landscape with the usage URL and ink pad open,
                // keep errors below the grants, never over the Web control.
                readonly property real availableHeight: actions.y - (chatPanel.split ? chatPanel.margin : transcript.y) - chat.gap
                maximumLineCount: feedback.footer ? 3 : Math.max(1, Math.min(3, Math.floor(availableHeight / (1.15 * font.pixelSize))))
                elide: Text.ElideRight
                visible: text.length > 0
                textFormat: Text.PlainText
                text: chat.staleDocument ? "Document changed. Close and reopen InkBot." :
                      chat.changed ? chat.errorText :
                      chat.tooLong ? "Shorten your message to 4,096 UTF-8 bytes." :
                      chat.preparing ? (chat.checking ? "Checking InkBot…" : "Preparing message…") :
                      chat.history.pending ? (chat.history.action === "load" ? "Loading local history…" : "Saving local history…") :
                      chat.cancelRequest ? "Stopping…" :
                      chat.readingDocuments ? (chat.turn && chat.turn.webSearch ? "Checking sources…" : "Reading documents…") :
                      chat.partial ? chat.assistant + " is replying…" :
                      chat.busy ? "Waiting for " + chat.assistant + "…" :
                      chat.reviewDraft && (chat.hasText || chat.hasInk) ?
                          (chat.attachView ? "Review your draft and attachment" : "Review your draft") +
                          " before sending to " + chat.assistant + "." :
                      chat.actionNote ? chat.actionNote :
                      chat.errorText ? chat.errorText + (chat.attachView ? "\nRetry captures the current view once." : "") :
                      chat.needsSelection && !pageContext.selecting ?
                          (!pageContext.hasSelection ? "Circle again or clear the selection to use normal access." :
                           access.selectionImages ? "Box only · one saved image allowed, without preview." :
                           "Box only · for scans or ink, allow a crop in Selection access.") :
                      chat.history.error ? "History unavailable. Chat stays in memory. Tap History for options." :
                      ink.full ? "Ink pad full. Undo a stroke or send what’s here." :
                      chat.layoutError ? chat.layoutError :
                      chat.otherDraft ? "Another draft saved." : ""
            }
            InkAction {
                id: swap
                objectName: "swapDraft"
                anchors.right: parent.right
                visible: !!chat.otherDraft && !chat.changed
                available: !chat.busy && !chat.checking
                width: Math.round(chat.em * 7.5)
                height: chat.buttonHeight
                text: "Other draft"
                onActivated: chat.swapDrafts()
            }
        }
        Row {
            id: actions
            visible: chat.composing
            x: chatPanel.inputX
            y: editorArea.y - height - (editorArea.height ? chat.gap : 0)
            height: chat.buttonHeight
            spacing: Math.round(chat.gap * 0.6)
            readonly property real unit: (chatPanel.inputWidth - spacing * 3) / 4
            InkAction {
                objectName: "typeMode"
                available: true
                width: actions.unit
                height: actions.height
                text: chat.hasText && chat.mode !== "type" ? "Type +" : "Type"
                selected: chat.mode === "type"
                onActivated: { chat.mode = "type"; chat.forceActiveFocus() }
            }
            InkAction {
                objectName: "inkMode"
                available: true
                width: actions.unit
                height: actions.height
                text: chat.hasInk && chat.mode !== "ink" ? "Ink +" : "Ink"
                selected: chat.mode === "ink"
                onActivated: chat.mode = "ink"
            }
            InkAction {
                objectName: "readMode"
                available: true
                width: actions.unit
                height: actions.height
                text: "Read"
                selected: chat.mode === "read"
                onActivated: chat.mode = "read"
            }
            Item {
                width: actions.unit
                height: actions.height
                // A press on Stop must never become a paid Send if the reply
                // finishes before the finger or Marker is lifted.
                InkAction {
                    objectName: "send"
                    anchors.fill: parent
                    visible: !chat.request
                    text: chat.cancelRequest ? "Stopping" : chat.preparing ? "Sending" :
                          chat.errorText && !chat.changed && !chat.otherDraft ? "Retry" :
                          chat.attachView && !pageContext.allowQtGrab ? "Review" : "Send"
                    available: chat.sendAvailable
                    selected: true
                    onActivated: chat.send()
                }
                KeyButton {
                    objectName: "stop"
                    anchors.fill: parent
                    pressScope: () => chat.inputScope()
                    visible: !!chat.request
                    selected: true
                    text: "Stop"
                    onClicked: chat.stop()
                }
            }
        }
        Item {
            id: editorArea
            visible: chat.composing
            x: chatPanel.inputX
            y: parent.height - chatPanel.margin - height
            width: chatPanel.inputWidth
            height: chat.mode === "type" ? keyboard.height : chat.mode === "ink" ? ink.height + chat.buttonHeight + chat.gap : 0
            enabled: chat.canEdit
            TextKeyboard {
                id: keyboard
                visible: chat.mode === "type"
                width: parent.width
                em: chat.em
                placeholder: chat.provider === "demo" ? "Try the offline demo…" :
                             chat.provider ? "Message " + chat.assistant + "…" : "Write a message…"
            }
            Item {
                visible: chat.mode === "ink"
                anchors.fill: parent
                Text {
                    height: chat.buttonHeight
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: Math.round(chat.em * 0.88)
                    text: chat.hasText ? "Text included" : "Pen or touch"
                    color: "#444444"
                }
                InkAction {
                    objectName: "undoInk"
                    anchors.right: clearButton.left
                    anchors.rightMargin: chat.gap
                    width: Math.round(chat.em * 4.5)
                    height: chat.buttonHeight
                    text: "Undo"
                    available: chat.hasInk
                    onActivated: ink.undo()
                }
                InkAction {
                    id: clearButton
                    objectName: "clearInk"
                    anchors.right: parent.right
                    width: Math.round(chat.em * 4.5)
                    height: chat.buttonHeight
                    text: "Clear"
                    available: chat.hasInk
                    onActivated: ink.clear()
                }
                InkPad {
                    id: ink
                    objectName: "inkSurface"
                    anchors.bottom: parent.bottom
                    anchors.horizontalCenter: parent.horizontalCenter
                    readonly property int maxPadHeight: chatPanel.height - 2 * (chatPanel.margin + chat.buttonHeight + chat.gap)
                    width: Math.min(parent.width, chat.em * 24, chatPanel.panoramic ? Math.max(0, maxPadHeight * 2) : parent.width)
                    onPointCountChanged: if (!chat.busy && !chat.changed) chat.errorText = ""
                }
            }
        }
    }
}
