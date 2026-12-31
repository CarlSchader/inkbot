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
    property bool hideLauncherWithToolbar: false
    property string launcherPlacement: "corner" // "corner" | "rail"
    readonly property bool launcherAvailable: !!launcherPref.owner && launcherPref.owner === session && bridgeState === "ready"
    readonly property bool launcherSaving: launcherPref.queued || !!launcherPref.request
    readonly property string launcherError: launcherPref.error
    readonly property bool nativeToolbarDetected: toolbarSync.detected
    readonly property bool nativeToolbarExpanded: toolbarSync.launcherAllowed
    readonly property bool nativeToolbarRailAvailable: toolbarSync.railEligible
    readonly property bool nativeToolbarRailActive: launcherPlacement === "rail" && toolbarSync.railSlotValid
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
    property bool connectionsSupported: false
    property bool draftsSupported: false
    property bool customProfilesSupported: false
    property string customName: ""
    property string customModel: ""
    property int chatTimeoutMs: 120000
    property bool studySupported: false
    property bool exportPdfSupported: false
    property bool librarySearchSupported: false
    property bool semanticSupported: false
    property bool semanticEnabled: false
    property int semanticIndexedDocs: 0
    property string sheet: ""
    onSheetChanged: {
        ++draftRevision
        confirmClear = false
        optionsScroll.contentY = 0
        if (sheet === "tools" && draftsAvailable && !draftsPanel.loaded && !draftsPanel.pending)
            draftsPanel.refreshCount()
    }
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
    property bool contextSupported: false
    readonly property bool contextAvailable: documentsAvailable && contextSupported
    // Failed reviewed turns must never retry as ordinary, wider questions.
    property bool reviewOnly: false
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
                                 || studyPanel.pending || (draftsPanel.pending && draftsPanel.action !== "list")
                                 || exportPdfPanel.pending || librarySearchPanel.pending
    readonly property bool reviewingView: opened && preparing && !!pageContext.viewPreview
    readonly property bool composing: !reviewingView && !reviewSheet.active && !access.editing && !access.choosing && !updates.editing
                                      && !history.editing && !web.editing && !showModel && !sheet && !providerPanel.visible
                                      && !draftsPanel.visible && !studyPanel.visible
                                      && !exportPdfPanel.visible && !librarySearchPanel.visible
    readonly property bool draftsAvailable: opened && draftsSupported && bridgeState === "ready" && !changed && !staleDocument && !!documentId()
    readonly property bool canSaveDraft: draftsAvailable && actionsAvailable && !tooLong && (hasText || hasInk) && !draftsPanel.pending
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
    readonly property bool actionsAvailable: opened && !busy && !checking && !changed && !staleDocument
                                             && !chatPanel.resizing && !inkSheet.visible
    readonly property bool selectionReady: !pageContext.selecting && (!needsSelection ||
        (pageContext.hasSelection && documentActions && access.useText && !attachView
         && (access.persistent || (!access.library && !access.images))))
    readonly property bool sendAvailable: actionsAvailable && composing && selectionReady && !tooLong && (hasText || hasInk)
    readonly property bool penDown: ink.writing || pageContext.selectionContact
    readonly property bool canSend: sendAvailable && !penDown
    readonly property bool contextEligible: opened && !changed && !staleDocument && !inkSheet.visible && contextAvailable
        && access.persistent && access.useText && !attachView && selectionReady && !penDown && !tooLong && (hasText || hasInk)
    readonly property bool contextReady: actionsAvailable && contextEligible
    // A locked draft can always return to Leave review while idle, even if
    // it no longer qualifies for Preview. This does not grant a send.
    readonly property bool contextAccessible: actionsAvailable && !pageContext.selecting && (reviewOnly || contextEligible)
    readonly property string contextHint: reviewOnly && bridgeState === "offline" ? "Reopen InkBot to review again" :
        !contextAvailable || !access.persistent ? "Review unavailable for this chat" :
        !access.useText ? "Check Saved text in Sharing" :
        attachView ? "Remove the attached view first" :
        !selectionReady ? "Redraw or clear the selection in Tools" :
        tooLong ? "Shorten your message to 4,096 UTF-8 bytes" :
        !hasText && !hasInk ? "Write a question first" : ""

    // Pen contact locks input, not appearance. Keep real disabled states
    // (including a disabled parent) visible without repainting every stroke.
    component InkAction: KeyButton {
        required property bool available
        signal activated()
        enabled: available && !chat.penDown
        visuallyEnabled: available && !!parent && parent.enabled
        pressScope: () => chat.tapScope()
        onClicked: if (visible && enabled && chat.verifyDocument()) activated()
    }

    component FlatAction: InkAction {
        height: chat.navHeight
        border.width: 0
        color: pressed ? "black" : "white"
        pixelSize: Math.round(chat.em * 0.94)
    }
    component ModeAction: FlatAction {
        required property bool current
        width: actions.unit
        available: true
        Rectangle {
            anchors.bottom: parent.bottom
            anchors.horizontalCenter: parent.horizontalCenter
            visible: parent.current
            height: Math.max(2, Math.round(chat.em * 0.14))
            width: parent.width * 0.68
            color: "black"
        }
    }
    component SheetAction: InkAction {
        id: entry
        required property string sourceSheet
        property bool offered: true
        visible: chat.sheet === sourceSheet && offered
        property string detail
        property string detailName
        readonly property int fontSize: options.em
        readonly property color inkColor: pressed ? "white" : visuallyEnabled ? "black" : "#666666"
        width: parent.width
        height: Math.round(fontSize * 3.7)
        border.width: 0
        color: pressed ? "black" : "white"
        customLabel: true
        Rectangle { width: parent.width; height: divider.height; color: "#aaaaaa" }
        Column {
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - 2 * entry.fontSize
            spacing: Math.round(entry.fontSize * 0.18)
            Text {
                width: parent.width
                text: entry.text
                textFormat: Text.PlainText
                color: entry.inkColor
                font.pixelSize: entry.fontSize
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            Text {
                objectName: entry.detailName
                visible: !!text
                width: parent.width
                text: entry.detail
                textFormat: Text.PlainText
                color: entry.pressed ? "white" : "#444444"
                wrapMode: Text.Wrap
                font.pixelSize: Math.round(entry.fontSize * 0.8)
                maximumLineCount: 2
                elide: Text.ElideRight
            }
        }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            anchors.right: parent.right
            anchors.rightMargin: entry.fontSize * 0.35
            visible: entry.available
            text: "›"
            font.pixelSize: Math.round(entry.fontSize * 1.4)
            color: entry.inkColor
        }
    }

    // Reserve room for provider, permissions and a multi-line error in landscape.
    readonly property int em: chatPanel.metrics.em
    readonly property int gap: Math.round(em * 0.55)
    readonly property int buttonHeight: Math.round(em * 2.25)
    readonly property int navHeight: Math.round(em * 2.4)
    readonly property bool viewReview: attachView && pageContext.canCapture && !pageContext.allowQtGrab

    // Keep one-turn permissions and the consequences of enabled defaults in
    // sight before Send, even with the keyboard hidden or a second draft.
    readonly property string disclosure: {
        if (pageContext.selecting)
            return (bottomDocked ? "Circle above. " : "Circle on the left. ") +
                   "The entire box counts, including the corners. Tap Cancel to stop."
        if (reviewOnly)
            return "Review only. No earlier messages, Web or other document tools."
        const notes = []
        const composingDraft = mode !== "read" || hasText || hasInk || attachView || needsSelection
        if (attachView)
            notes.push(!pageContext.canCapture ? "View unavailable. Check the page or remove it in Tools." :
                       viewReview ? "Review the exposed view before sending once." :
                       "Exposed view: sent once without preview.")
        if (needsSelection) {
            if (pageContext.hasSelection)
                notes.push(access.selectionImages ? "The AI may request one image of the entire saved box, including corners. No preview." :
                           "Only text in the box. Use Sharing to allow scans or ink.")
        } else if (documentsAvailable && access.useText && composingDraft) {
            if (access.images)
                notes.push(access.library ? "AI may request one saved page’s images from your library, without preview." :
                           "AI may request images of one saved page without preview.")
            else if (access.library)
                notes.push("The AI can request excerpts from other saved files.")
        }
        if (web.available && web.warning) notes.push(web.warning)
        else if (composingDraft && web.allowed) notes.push(web.disclosure)
        else if (composingDraft && web.needsChoice) notes.push("Web is off until you choose Exa.")
        return notes.join(" ")
    }

    function leaveSheet() {
        sheet = ""
        forceActiveFocus()
    }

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
        dismissContext()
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
                         "To circle a passage, check Saved text in Sharing › Document access."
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
        actionNote = reviewOnly ? "Box cleared. Review is still required." : "Selection cleared. Normal document settings apply."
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

    function latestReplyPair() {
        if (!Array.isArray(messages) || !messages.length)
            return null
        for (let i = messages.length - 1; i >= 0; --i) {
            const m = messages[i]
            if (m && m.role === "assistant" && !m.pending && typeof m.text === "string" && m.text.trim().length > 0) {
                let question = ""
                for (let j = i - 1; j >= 0; --j) {
                    const prev = messages[j]
                    if (prev && prev.role === "user") {
                        question = typeof prev.text === "string" ? prev.text.trim() : ""
                        break
                    }
                    if (prev && prev.role === "assistant")
                        break
                }
                return {reply: m.text.trim(), question: question}
            }
        }
        return null
    }
    readonly property bool hasCompletedReply: {
        if (!Array.isArray(messages) || !messages.length)
            return false
        for (let i = messages.length - 1; i >= 0; --i) {
            const m = messages[i]
            if (m && m.role === "assistant" && !m.pending && typeof m.text === "string" && m.text.trim().length > 0)
                return true
        }
        return false
    }

    function insertSearchExcerpt(excerpt) {
        if (!excerpt || typeof excerpt !== "string")
            return
        const next = draft.trim().length ? draft + "\n\n" + excerpt : excerpt
        if (overDraftLimit(next)) {
            actionNote = "Not inserted. Shorten your draft to fit within 4,096 UTF-8 bytes."
            return
        }
        errorText = ""
        draft = next
        mode = "type"
        keyboard.hardwareKey({key: Qt.Key_End})
        reviewDraft = true
        actionNote = "Excerpt inserted into draft. Review and tap Send when ready."
        forceActiveFocus()
    }

    function clearConversation() {
        sheet = ""
        confirmClear = false
        pageContext.cancel()
        messages = []
        reviewOnly = false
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

    function showHistory(startNew, settingsOnly = false) {
        if (busy || checking || !composing || penDown || !verifyDocument() || !ownsHistory())
            return
        confirmClear = false
        // Looking at another chat is not a thread change. Keep the draft
        // and its grants until the user actually confirms a switch.
        if (!historyThreads)
            disarmView()
        else if (pageContext.selecting)
            pageContext.clearSelection()
        history.show(startNew, settingsOnly)
    }

    function newChat() {
        if (busy || checking || penDown || !composing || !verifyDocument())
            return
        if (history.available && !changed) {
            showHistory(true)
            return
        }
        resetBridge("", "")
    }

    function openConnections() {
        if (!connectionsSupported || !composing || !actionsAvailable || penDown || pageContext.selecting || !verifyDocument())
            return
        if (history.unsaved || updates.ready || updates.preparing || updates.pending || layoutSaving || launcherSaving
                || draftsPanel.pending || studyPanel.pending || exportPdfPanel.pending || librarySearchPanel.pending) {
            errorText = history.unsaved ? "Resolve the unsaved reply in Chats before switching." : "Finish saving or cancel the update first."
            return
        }
        confirmClear = false
        forceActiveFocus()
        if (activeFocus) providerPanel.open()
    }

    // Reconnecting never deletes another account's history. A switch ack
    // pins the expected session before health can restore its own scope.
    function resetBridge(nextProvider, nextSession) {
        launcherPref.cancelProbe()
        updates.reset()
        history.reset()
        draftsPanel.reset()
        studyPanel.reset()
        exportPdfPanel.reset()
        librarySearchPanel.reset()
        web.identify(null)
        historySupported = historyThreads = false
        streamingAvailable = false
        documentActions = false
        contextSupported = false
        connectionsSupported = false
        draftsSupported = false
        customProfilesSupported = false
        customName = ""
        customModel = ""
        chatTimeoutMs = 120000
        studySupported = false
        exportPdfSupported = false
        librarySearchSupported = false
        semanticSupported = false
        semanticEnabled = false
        semanticIndexedDocs = 0
        provider = nextProvider
        openRouterModel = ""
        session = nextSession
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
        providerPanel.dismiss()
        draftsPanel.reset()
        studyPanel.reset()
        exportPdfPanel.reset()
        librarySearchPanel.reset()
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

    // Opt-in launcher preference stored separately from layout so older
    // builds keep reading the strict 3-field layout schema on rollback.
    Item {
        id: launcherPref
        visible: false
        property bool alive: true
        property string owner: ""
        property string error: ""
        property int revision: 0
        property bool dirty: false
        property bool queued: false
        property bool synced: false
        property bool probed: false
        property var request: null
        property var probeRequest: null
        readonly property bool idle: !chat.busy && !chat.checking && !chat.penDown && !chatPanel.resizing
        onIdleChanged: if (idle && queued) launcherSettle.restart()

        function valid(value) {
            if (!value || typeof value !== "object" || Array.isArray(value))
                return false
            const keys = Object.keys(value)
            return keys.length === 2
                && typeof value.hideWithToolbar === "boolean"
                && (value.placement === "corner" || value.placement === "rail")
                && (value.placement !== "rail" || value.hideWithToolbar === true)
        }

        function apply(value) {
            chat.hideLauncherWithToolbar = value.hideWithToolbar
            chat.launcherPlacement = value.placement
            toolbarSync.scheduleRailRecompute()
        }

        function identify(info, token) {
            cancelProbe()
            if (owner && owner !== info.session)
                disconnect()
            if (!valid(info.launcher)) {
                disconnect()
                return
            }
            owner = info.session
            synced = true
            if (dirty || token !== revision || chat.request || chat.penDown || chatPanel.resizing)
                return
            apply(info.launcher)
        }

        // On a tablet document view with a verified native toolbar, perform at
        // most one lightweight local preference check before the panel opens so
        // an opted-in user gets toolbar-synced hiding or rail placement immediately.
        function maybeProbe() {
            if (!alive || !toolbarSync.detected || probed || synced || dirty
                    || probeRequest || request || chat.opened || chat.changed || chat.checking)
                return
            probed = true
            const token = revision
            const xhr = chat.createRequest()
            probeRequest = xhr
            probeDeadline.restart()
            xhr.onreadystatechange = function() {
                if (xhr !== probeRequest || xhr.readyState !== XMLHttpRequest.DONE)
                    return
                cancelProbe()
                if (!alive || chat.opened || chat.changed || dirty || token !== revision || xhr.status !== 200)
                    return
                let info = null
                try { info = JSON.parse(xhr.responseText) } catch (e) { return }
                if (!info || info.ok !== true
                        || typeof info.session !== "string" || !/^[0-9a-f]{32}$/.test(info.session)
                        || !valid(info.launcher))
                    return
                synced = true
                apply(info.launcher)
            }
            try {
                xhr.open("GET", "http://127.0.0.1:47831/health")
                xhr.setRequestHeader("X-InkBot-Launcher", "2")
                xhr.send()
            } catch (e) {
                cancelProbe()
            }
        }

        function remember() {
            ++revision
            dirty = true
            cancelProbe()
            if (!chat.launcherAvailable) {
                error = "Launcher setting kept in this panel only. The bridge cannot save it."
                return
            }
            error = ""
            queued = true
            flush()
        }

        function flush() {
            if (!queued || request || !idle || !chat.launcherAvailable)
                return
            queued = false
            const current = revision
            const placement = chat.launcherPlacement === "rail" && chat.hideLauncherWithToolbar ? "rail" : "corner"
            const value = {session: owner, hideWithToolbar: chat.hideLauncherWithToolbar, placement: placement}
            const xhr = chat.createRequest()
            request = xhr
            launcherDeadline.restart()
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
                finish(current === revision && valid(saved)
                       && saved.hideWithToolbar === value.hideWithToolbar
                       && saved.placement === value.placement)
            }
            try {
                xhr.open("POST", "http://127.0.0.1:47831/v1/launcher")
                xhr.setRequestHeader("Content-Type", "application/json")
                xhr.send(JSON.stringify(value))
            } catch (e) { finish(false) }
        }

        function cancelProbe() {
            probeDeadline.stop()
            const xhr = probeRequest
            probeRequest = null
            if (xhr && xhr.readyState !== XMLHttpRequest.DONE) xhr.abort()
        }

        function detach() {
            launcherDeadline.stop()
            const xhr = request
            request = null
            if (xhr && xhr.readyState !== XMLHttpRequest.DONE) xhr.abort()
        }

        function disconnect() {
            cancelProbe()
            detach()
            launcherSettle.stop()
            queued = false
            owner = ""
            if (dirty) error = "Launcher setting kept in this panel only. Toggle again to save."
        }

        function finish(ok) {
            detach()
            if (queued) {
                flush()
                return
            }
            dirty = !ok
            error = ok ? "" : "Could not save the launcher setting. Toggle again to retry."
        }

        Component.onDestruction: {
            alive = false
            cancelProbe()
            detach()
        }
        Timer { id: launcherDeadline; interval: 5000; onTriggered: launcherPref.finish(false) }
        Timer { id: probeDeadline; interval: 4000; onTriggered: launcherPref.cancelProbe() }
        Timer { id: launcherSettle; interval: 100; onTriggered: launcherPref.flush() }
    }

    // Strict fail-open native toolbar discovery and read-only in-rail slot
    // measurement (Paper Pro OS 3.27.1.0+). Walk only chat.parent (Loader) ->
    // chat.parent.parent (DocumentView) -> docRoot.uiContainer.children and
    // match a unique Toolbar + toolbarLayout + empty flex spacer by structural
    // duck-typing. Never mutate xochitl's QML tree or poll with timers.
    Item {
        id: toolbarSync
        visible: false
        property bool alive: true
        property QtObject docRootWatched: null
        property QtObject container: null
        property QtObject toolbar: null
        property Item railContainer: null
        property Item toolbarLayout: null
        property Item spacerItem: null
        property bool nativeExpanded: true
        property bool railVerticalMode: false
        property bool railSlotValid: false
        property real railSlotX: 0
        property real railSlotY: 0
        property real railSlotSize: 0
        property bool railRecomputeQueued: false
        readonly property bool detected: toolbar !== null
        readonly property bool launcherAllowed: !toolbar || nativeExpanded
        readonly property bool railEligible: railSlotValid || railVerticalMode
        readonly property bool railVerticalHidden: !railSlotValid && railVerticalMode

        function hasSignal(obj, name) {
            try { return !!obj && typeof obj[name] === "function" } catch (e) { return false }
        }

        function isNativeToolbar(candidate) {
            if (!candidate || !(candidate instanceof QtObject))
                return false
            try {
                return typeof candidate.expanded === "boolean"
                    && typeof candidate.expandedChanged === "function"
                    && (candidate.toolbarConfiguration !== undefined || candidate.toolbarProvider !== undefined)
            } catch (e) {
                return false
            }
        }

        function findUniqueToolbar(hostContainer) {
            if (!hostContainer)
                return null
            let kids
            try { kids = hostContainer.children } catch (e) { return null }
            if (!kids || typeof kids.length !== "number")
                return null
            let match = null
            for (let i = 0; i < kids.length; ++i) {
                const candidate = kids[i]
                if (isNativeToolbar(candidate)) {
                    if (match !== null)
                        return null // Ambiguous (>1 matching children): strict fail-open.
                    match = candidate
                }
            }
            return match
        }

        function findToolbarLayout(root) {
            if (!root || !(root instanceof Item))
                return null
            const queue = [{node: root, depth: 0}]
            let byName = null, byNameCount = 0
            let byDuck = null, byDuckCount = 0
            while (queue.length > 0) {
                const cur = queue.shift()
                if (cur.depth > 0) {
                    const n = cur.node
                    if (n instanceof Item) {
                        let isName = false
                        try { isName = n.objectName === "toolbarLayout" } catch (e) {}
                        if (isName) { byName = n; byNameCount++ }
                        let isDuck = false
                        try {
                            isDuck = typeof n.flow === "number"
                                && typeof n.rowSpacing === "number"
                                && n.children && n.children.length >= 4
                        } catch (e) {}
                        if (isDuck) { byDuck = n; byDuckCount++ }
                    }
                }
                if (cur.depth < 3) {
                    let kids = null
                    try { kids = cur.node.children } catch (e) {}
                    if (kids && typeof kids.length === "number") {
                        for (let i = 0; i < kids.length; ++i) {
                            if (kids[i]) queue.push({node: kids[i], depth: cur.depth + 1})
                        }
                    }
                }
            }
            if (byNameCount === 1) return byName
            if (byNameCount === 0 && byDuckCount === 1) return byDuck
            return null
        }

        function itemHasHandlers(item) {
            try {
                const d = item.data
                if (!d || typeof d.length !== "number")
                    return false
                for (let i = 0; i < d.length; ++i) {
                    const s = String(d[i])
                    if (s.indexOf("Handler") !== -1 || s.indexOf("MouseArea") !== -1
                            || s.indexOf("TouchArea") !== -1 || s.indexOf("Blocker") !== -1)
                        return true
                }
            } catch (e) {
                return true
            }
            return false
        }

        // Keep attached to the unique structural empty spacer inside toolbarLayout
        // across horizontal <-> vertical edge transitions so QQuickGridLayout::updatePolish()
        // wakes recomputeRail() reactively without polling timers.
        function findStructuralSpacer(tl) {
            if (!tl)
                return null
            let kids
            try { kids = tl.children } catch (e) { return null }
            if (!kids || typeof kids.length !== "number")
                return null
            let match = null, count = 0
            for (let i = 0; i < kids.length; ++i) {
                const c = kids[i]
                if (!c || !(c instanceof Item))
                    continue
                try {
                    if (c.model !== undefined)
                        continue // Skip QQuickRepeater delegates metadata.
                    const chCount = c.children ? c.children.length : 0
                    const iw = c.implicitWidth || 0
                    const ih = c.implicitHeight || 0
                    if (chCount === 0 && iw === 0 && ih === 0 && !itemHasHandlers(c)) {
                        match = c
                        count++
                    }
                } catch (e) {}
            }
            return count === 1 ? match : null
        }

        function rectsOverlap(ax, ay, aw, ah, bx, by, bw, bh) {
            return ax < bx + bw - 0.5 && ax + aw > bx + 0.5 && ay < by + bh - 0.5 && ay + ah > by + 0.5
        }

        function clearRail(keepVerticalMode) {
            railSlotValid = false
            if (!keepVerticalMode)
                railVerticalMode = false
        }

        function scheduleRailRecompute() {
            if (!alive || railRecomputeQueued)
                return
            railRecomputeQueued = true
            Qt.callLater(function() {
                railRecomputeQueued = false
                if (alive)
                    recomputeRail()
            })
        }

        function recomputeRail() {
            if (!alive)
                return
            const tb = toolbar
            if (!tb || !(tb instanceof Item)) {
                toolbarLayout = null
                railContainer = null
                spacerItem = null
                clearRail(false)
                return
            }
            const tl = findToolbarLayout(tb)
            if (toolbarLayout !== tl)
                toolbarLayout = tl
            const rc = (tl && tl.parent && tl.parent instanceof Item && tl.parent !== tb) ? tl.parent : null
            if (railContainer !== rc)
                railContainer = rc
            if (!tl) {
                spacerItem = null
                clearRail(false)
                return
            }
            const spNode = findStructuralSpacer(tl)
            if (spacerItem !== spNode)
                spacerItem = spNode

            let tlRect
            try { tlRect = tl.mapToItem(chat, 0, 0, tl.width, tl.height) } catch (e) { clearRail(false); return }
            const isFlowVertical = (typeof tl.flow !== "number") || tl.flow === 1
            const isGeomVertical = tlRect.width >= 64 && tlRect.width <= 160 && tlRect.height >= tlRect.width * 4
            if (!isFlowVertical || !isGeomVertical) {
                clearRail(false) // Horizontal bar or unknown geometry: strict fail-open.
                return
            }

            let tbVis = false, tbExp = false, tbShown = true, tbDrag = false, rcVis = true, tlVis = true
            try {
                tbVis = !!tb.visible
                tbExp = !!tb.expanded
                tbShown = (typeof tb.shown === "boolean") ? tb.shown : true
                tbDrag = (typeof tb.dragging === "boolean") ? tb.dragging : false
                rcVis = rc ? !!rc.visible : true
                tlVis = !!tl.visible
            } catch (e) {
                clearRail(false)
                return
            }
            if (!tbVis || !tbExp || !tbShown || tbDrag || !rcVis || !tlVis) {
                // Collapsed, dragging, Page Overview, or Typing OSK: hide rail cleanly
                // without flashing the corner launcher if vertical rail was verified.
                clearRail(railVerticalMode)
                return
            }
            if (!spNode || !spNode.visible) {
                clearRail(false)
                return
            }

            let spRect
            try { spRect = spNode.mapToItem(chat, 0, 0, spNode.width, spNode.height) } catch (e) { clearRail(false); return }
            const slot = Math.round(tlRect.width)
            if (!(spRect.width > 1 && spRect.height > 1 && Math.abs(spRect.width - tlRect.width) <= 4)) {
                clearRail(false)
                return
            }

            let kids
            try { kids = tl.children } catch (e) { clearRail(false); return }
            const tools = []
            for (let i = 0; i < kids.length; ++i) {
                const c = kids[i]
                if (!c || c === spNode)
                    continue
                let vis = false
                try { vis = !!c.visible } catch (e) { continue }
                if (!vis)
                    continue
                let r
                try { r = c.mapToItem(chat, 0, 0, c.width, c.height) } catch (e) { continue }
                if (!(r.width > 1 && r.height > 1))
                    continue
                tools.push(r)
            }

            let upperBottom = -1, lowerTop = 1e9, upperCount = 0, lowerCount = 0
            for (let i = 0; i < tools.length; ++i) {
                const tr = tools[i]
                const tTop = tr.y, tBot = tr.y + tr.height
                if (tBot <= spRect.y + 1.5) {
                    upperCount++
                    if (tBot > upperBottom) upperBottom = tBot
                } else if (tTop >= spRect.y + spRect.height - 1.5) {
                    lowerCount++
                    if (tTop < lowerTop) lowerTop = tTop
                } else {
                    clearRail(false) // An interactive tool intersects the spacer: strict fail-open.
                    return
                }
            }
            if (upperCount < 1 || lowerCount < 2 || (lowerTop - upperBottom) < slot + 16) {
                clearRail(false)
                return
            }

            const candX = Math.round(spRect.x)
            const candY = Math.round(lowerTop - slot)
            if (candX < 0 || candY < 0 || candX + slot > chat.width + 1 || candY + slot > chat.height + 1) {
                clearRail(false)
                return
            }
            for (let i = 0; i < tools.length; ++i) {
                const tr = tools[i]
                if (rectsOverlap(candX, candY, slot, slot, tr.x, tr.y, tr.width, tr.height)) {
                    clearRail(false)
                    return
                }
            }
            try {
                const tbKids = tb.children
                for (let i = 0; i < tbKids.length; ++i) {
                    const k = tbKids[i]
                    if (!k || k === rc || k === tl || !k.visible)
                        continue
                    const kr = k.mapToItem(chat, 0, 0, k.width, k.height)
                    if (kr.width >= chat.width - 2 && kr.height >= chat.height - 2)
                        continue // Ignore full-screen drop-zone overlays.
                    if (kr.width > 1 && kr.height > 1
                            && rectsOverlap(candX, candY, slot, slot, kr.x, kr.y, kr.width, kr.height)) {
                        clearRail(false)
                        return
                    }
                }
            } catch (e) {}

            railSlotX = candX
            railSlotY = candY
            railSlotSize = slot
            railVerticalMode = true
            railSlotValid = true
        }

        function syncExpanded() {
            if (!toolbar) {
                nativeExpanded = true
                return
            }
            try {
                nativeExpanded = typeof toolbar.expanded === "boolean" ? toolbar.expanded : true
            } catch (e) {
                nativeExpanded = true
            }
        }

        function resolve() {
            if (!alive)
                return
            let nextDocRoot = null
            let nextContainer = null
            let nextToolbar = null
            try {
                const loader = chat.parent
                const docRoot = loader ? loader.parent : null
                if (docRoot && docRoot instanceof QtObject && typeof docRoot.uiContainerChanged === "function")
                    nextDocRoot = docRoot
                const raw = docRoot ? docRoot.uiContainer : null
                if (raw && raw instanceof Item) {
                    nextContainer = raw
                    nextToolbar = findUniqueToolbar(raw)
                }
            } catch (e) {
                nextDocRoot = null
                nextContainer = null
                nextToolbar = null
            }
            if (docRootWatched !== nextDocRoot)
                docRootWatched = nextDocRoot
            if (container !== nextContainer)
                container = nextContainer
            if (toolbar !== nextToolbar)
                toolbar = nextToolbar
            syncExpanded()
            recomputeRail()
            if (toolbar !== null && !chat.opened && !launcherPref.probed)
                Qt.callLater(launcherPref.maybeProbe)
        }

        onToolbarChanged: {
            syncExpanded()
            recomputeRail()
        }
        Component.onCompleted: {
            resolve()
            Qt.callLater(resolve)
        }
        Component.onDestruction: alive = false
        Connections {
            target: chat
            function onParentChanged() { toolbarSync.resolve() }
            function onWidthChanged() { toolbarSync.scheduleRailRecompute() }
            function onHeightChanged() { toolbarSync.scheduleRailRecompute() }
        }
        Connections {
            target: chat.parent
            function onParentChanged() { toolbarSync.resolve() }
        }
        Connections {
            target: toolbarSync.docRootWatched
            function onUiContainerChanged() { toolbarSync.resolve() }
        }
        Connections {
            target: toolbarSync.container
            function onChildrenChanged() { toolbarSync.resolve() }
        }
        Connections {
            target: toolbarSync.toolbar
            function onExpandedChanged() {
                toolbarSync.syncExpanded()
                toolbarSync.recomputeRail()
                toolbarSync.scheduleRailRecompute()
            }
        }
        Connections {
            target: toolbarSync.toolbar instanceof Item ? toolbarSync.toolbar : null
            function onVisibleChanged() {
                toolbarSync.recomputeRail()
                toolbarSync.scheduleRailRecompute()
            }
            function onStateChanged() { toolbarSync.scheduleRailRecompute() }
            function onWidthChanged() { toolbarSync.scheduleRailRecompute() }
            function onHeightChanged() { toolbarSync.scheduleRailRecompute() }
            function onChildrenChanged() { toolbarSync.scheduleRailRecompute() }
        }
        Connections {
            target: toolbarSync.hasSignal(toolbarSync.toolbar, "shownChanged") ? toolbarSync.toolbar : null
            function onShownChanged() {
                toolbarSync.recomputeRail()
                toolbarSync.scheduleRailRecompute()
            }
        }
        Connections {
            target: toolbarSync.hasSignal(toolbarSync.toolbar, "draggingChanged") ? toolbarSync.toolbar : null
            function onDraggingChanged() {
                toolbarSync.recomputeRail()
                toolbarSync.scheduleRailRecompute()
            }
        }
        Connections {
            target: toolbarSync.railContainer
            function onXChanged() { toolbarSync.scheduleRailRecompute() }
            function onYChanged() { toolbarSync.scheduleRailRecompute() }
            function onWidthChanged() { toolbarSync.scheduleRailRecompute() }
            function onHeightChanged() { toolbarSync.scheduleRailRecompute() }
            function onVisibleChanged() { toolbarSync.scheduleRailRecompute() }
            function onChildrenChanged() { toolbarSync.scheduleRailRecompute() }
        }
        Connections {
            target: toolbarSync.toolbarLayout
            function onXChanged() { toolbarSync.scheduleRailRecompute() }
            function onYChanged() { toolbarSync.scheduleRailRecompute() }
            function onWidthChanged() { toolbarSync.scheduleRailRecompute() }
            function onHeightChanged() { toolbarSync.scheduleRailRecompute() }
            function onVisibleChanged() { toolbarSync.scheduleRailRecompute() }
            function onChildrenChanged() { toolbarSync.scheduleRailRecompute() }
        }
        Connections {
            target: toolbarSync.hasSignal(toolbarSync.toolbarLayout, "flowChanged") ? toolbarSync.toolbarLayout : null
            function onFlowChanged() { toolbarSync.scheduleRailRecompute() }
        }
        Connections {
            target: toolbarSync.spacerItem
            function onXChanged() { toolbarSync.scheduleRailRecompute() }
            function onYChanged() { toolbarSync.scheduleRailRecompute() }
            function onWidthChanged() { toolbarSync.scheduleRailRecompute() }
            function onHeightChanged() { toolbarSync.scheduleRailRecompute() }
            function onVisibleChanged() { toolbarSync.scheduleRailRecompute() }
        }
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
        const launcherToken = preparing || launcherPref.dirty ? -1 : launcherPref.revision
        healthRequest = xhr
        healthTimeout.start()
        xhr.onreadystatechange = function() {
            if (xhr !== healthRequest || xhr.readyState !== XMLHttpRequest.DONE)
                return
            let info = null
            if (xhr.status === 200) {
                try { info = JSON.parse(xhr.responseText) } catch (error) { /* unavailable */ }
            }
            finishHealth(info, opening, layoutToken, launcherToken)
        }
        try {
            xhr.open("GET", "http://127.0.0.1:47831/health")
            xhr.setRequestHeader("X-InkBot-History", "1")
            xhr.setRequestHeader("X-InkBot-Threads", "1")
            xhr.setRequestHeader("X-InkBot-Actions", "1")
            xhr.setRequestHeader("X-InkBot-Context", "1")
            xhr.setRequestHeader("X-InkBot-Access", "1")
            xhr.setRequestHeader("X-InkBot-Layout", "1")
            xhr.setRequestHeader("X-InkBot-Launcher", "2")
            xhr.setRequestHeader("X-InkBot-Connections", "1")
            xhr.setRequestHeader("X-InkBot-Web", "2")
            xhr.setRequestHeader("X-InkBot-Drafts", "1")
            xhr.setRequestHeader("X-InkBot-Custom", "1")
            xhr.setRequestHeader("X-InkBot-Study", "1")
            xhr.setRequestHeader("X-InkBot-Export", "1")
            xhr.setRequestHeader("X-InkBot-LibrarySearch", "1")
            xhr.setRequestHeader("X-InkBot-Semantic", "1")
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

    function finishHealth(info, opening = false, layoutToken = placement.revision, launcherToken = launcherPref.revision) {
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
            // resetAccess dismisses the review, discarding the ticket and
            // clearing preparing. Remember which check failed before teardown.
            const reviewedSubmit = preparing && submission && submission.review
            bridgeState = "offline"
            connectionsSupported = false
            draftsSupported = false
            customProfilesSupported = false
            customName = ""
            customModel = ""
            chatTimeoutMs = 120000
            studySupported = false
            exportPdfSupported = false
            librarySearchSupported = false
            semanticSupported = false
            semanticEnabled = false
            semanticIndexedDocs = 0
            draftsPanel.reset()
            studyPanel.reset()
            exportPdfPanel.reset()
            librarySearchPanel.reset()
            contextSupported = false
            placement.disconnect()
            launcherPref.disconnect()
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
            if (reviewedSubmit)
                errorText = "Nothing sent. Reopen InkBot to review again."
            else if (preparing)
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
        connectionsSupported = info.connections === true
        draftsSupported = info.drafts === true
        customProfilesSupported = info.connections === true && info.customProfiles === true
        customName = info.provider === "custom" && typeof info.customName === "string"
                     && /^[a-z0-9][a-z0-9_-]{0,31}$/.test(info.customName) ? info.customName : ""
        customModel = info.provider === "custom" && providerPanel.safeModel(info.customModel) ? info.customModel : ""
        chatTimeoutMs = Number.isInteger(info.chatTimeoutSeconds) && info.chatTimeoutSeconds >= 30
                        && info.chatTimeoutSeconds <= 600 ? Math.max(45000, (info.chatTimeoutSeconds + 15) * 1000) : 120000
        studySupported = !info.demo && info.study === true
        exportPdfSupported = info.exportPdf === true
        librarySearchSupported = info.librarySearch === true
        semanticSupported = !info.demo && librarySearchSupported && info.semantic === true
        semanticEnabled = semanticSupported && info.semanticEnabled === true
        semanticIndexedDocs = semanticSupported && Number.isInteger(info.semanticIndexedDocs) && info.semanticIndexedDocs >= 0
                              ? info.semanticIndexedDocs : 0
        openRouterModel = runningModel(info)
        session = info.session
        bridgeState = "ready"
        streamingAvailable = !info.demo && info.streaming === true
        documentsAvailable = !info.demo && info.documents === true
        documentActions = documentsAvailable && info.documentActions === true
        contextSupported = info.documentPreview === true
        access.identify(info)
        web.identify(info)
        // A preflight response must never rearrange the editor or override
        // a just-saved layout with the state from a previous health request.
        if (!duringSubmit) {
            placement.identify(info, layoutToken)
            launcherPref.identify(info, launcherToken)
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
        if (preparing && !wasOffline && submission
                && (submission.web !== (web.allowed && web.choiceState === "on" && web.engine === "exa")
                    || submission.webState !== web.choiceState)) {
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
        draftsPanel.reset()
        studyPanel.reset()
        exportPdfPanel.reset()
        librarySearchPanel.reset()
        web.identify(null)
        historySupported = historyThreads = false
        bridgeState = "changed"
        connectionsSupported = false
        draftsSupported = false
        customProfilesSupported = false
        customName = ""
        customModel = ""
        chatTimeoutMs = 120000
        studySupported = false
        exportPdfSupported = false
        librarySearchSupported = false
        semanticSupported = false
        semanticEnabled = false
        semanticIndexedDocs = 0
        contextSupported = false
        placement.disconnect()
        launcherPref.disconnect()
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
        return {mode: mode, text: draft, ink: ink.saveDraft(), needsSelection: needsSelection, reviewOnly: reviewOnly}
    }

    function loadDraft(saved) {
        needsSelection = !!(saved && saved.needsSelection)
        reviewOnly = !!(saved && saved.reviewOnly)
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
        sheet = ""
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
                draftsPanel.reset()
                studyPanel.reset()
                exportPdfPanel.reset()
                librarySearchPanel.reset()
                bridgeState = "offline"
                connectionsSupported = false
                draftsSupported = false
                customProfilesSupported = false
                customName = ""
                customModel = ""
                chatTimeoutMs = 120000
                studySupported = false
                exportPdfSupported = false
                librarySearchSupported = false
                semanticSupported = false
                semanticEnabled = false
                semanticIndexedDocs = 0
                contextSupported = false
                placement.disconnect()
                launcherPref.disconnect()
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

    // The exposed notebook may take focus during a held tap, even between
    // two paper fields while chat is already unfocused. Reject that contact,
    // not a fresh tap, a previously submitted request or a saved permission.
    property int focusRevision: 0
    Window.onWindowChanged: if (opened) ++focusRevision
    Connections {
        target: chat.opened ? chat.Window.window : null
        function onActiveFocusItemChanged() { ++chat.focusRevision }
        function onActiveChanged() { ++chat.focusRevision }
        function onVisibilityChanged() { ++chat.focusRevision }
    }
    function tapScope() {
        return focusRevision + ":" + inputScope()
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
        const webOn = web.allowed && web.choiceState === "on" && web.engine === "exa"
        return {target: pageIdentity(), conversation: threadScope(), revision: access.grantRevision, model: openRouterModel,
                review: reviewSheet.active,
                exposure: attachView || needsSelection ? pageContext.snapshot().rect : null,
                web: webOn, webEngine: webOn ? web.engine : "", webState: web.choiceState,
                view: attachView, text: access.useText, selection: needsSelection,
                library: !needsSelection && access.library, images: !needsSelection && access.images,
                crop: access.selectionImages, requireCurrent: access.persistent}
    }

    function consentCurrent() {
        return selectionReady && JSON.stringify(submission) === JSON.stringify(permissions())
    }

    function contextQuestion() {
        const user = {role: "user", text: draft}
        if (hasInk) user.ink = ink.snapshot()
        return user
    }

    function openContextReview() {
        if (!composing || !contextAccessible || penDown || !verifyDocument())
            return false
        forceActiveFocus()
        if (!activeFocus) return false
        confirmClear = false
        actionNote = errorText = ""
        reviewSheet.active = true
        return !!reviewSheet.item
    }

    function dismissContext(reason = "") {
        if (!reviewSheet.active) return
        if (reviewSheet.item) reviewSheet.item.dispose()
        reviewSheet.active = false
        if (preparing) {
            cancelHealth()
            preparing = false
        }
        if (reason) errorText = reason
    }

    function confirmContext() {
        if (!contextReady || !reviewSheet.item || !reviewSheet.item.ready || !verifyDocument()) return
        beginSend()
    }

    function send() {
        if (!canSend || !verifyDocument())
            return
        if (reviewOnly) {
            openContextReview()
            return
        }
        if (web.needsChoice && !web.unconfirmed) {
            confirmClear = false
            actionNote = errorText = ""
            forceActiveFocus()
            web.editing = true
            return
        }
        beginSend()
    }

    function beginSend() {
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
        if (!submission.review && web.needsChoice && !web.unconfirmed) {
            fail("Choose Web settings before sending.")
            return
        }
        const current = ++attempt
        const user = contextQuestion()
        if (submission.review) {
            const review = requestId && contextEligible && reviewSheet.item && reviewSheet.item.take(user)
            if (!review) {
                fail("Review expired or changed. Nothing sent. Review again.")
                return
            }
            reviewSheet.active = false
            post(current, {session, requestId, messages: [user], review}, user, false)
            return
        }
        const includeView = submission.view
        const selected = submission.selection
        const grants = documentsAvailable && submission.text ?
                       {library: submission.library, images: selected ? submission.crop : submission.images, selection: selected} : null
        timeout.restart()
        try {
            pageContext.prepare(includeView, function(fields, error) {
                if (current !== attempt || !preparing || !verifyDocument())
                    return
                if (error || (includeView && (!fields || !fields.pageImage))) {
                    fail(error || "Could not attach this view. Retry or use Tools + → Remove view.")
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
                if (submission.web) {
                    body.webSearch = true
                    body.webEngine = submission.webEngine
                }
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
        const page = (body.review && body.review.source.page) || (body.context && body.context.page) || 0
        const pageKey = (body.review && body.review.source.pageId) || (body.documents && body.documents.pageId)
                     || (historyThreads && history.remember && page ? pageContext.pageKey(page) : "")
        const xhr = createRequest()
        const webTurn = body.webSearch === true && body.webEngine === "exa"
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
        return value === "empty" || value === "unavailable" || value === "limited"
               || value === "denied" || value === "unused" || value === "rejected"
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
        sheet = ""
        confirmClear = false
        toolbarSync.resolve()
        if (opened) {
            launcherPref.cancelProbe()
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
            draftsPanel.hide()
            studyPanel.hide()
            exportPdfPanel.hide()
            librarySearchPanel.hide()
            disarmView()
        }
    }
    onVisibleChanged: if (!visible) opened = false
    onDraftChanged: {
        ++draftRevision
        if (!busy && !changed) errorText = actionNote = ""
    }
    // Losing focus to the exposed notebook cancels sensitive entry and
    // invalidates a held approval even if focus returns before release.
    onActiveFocusChanged: if (!activeFocus && providerPanel.visible) providerPanel.invalidate()
    readonly property string resumeTyping: "Tap Type to resume hardware typing after setup."
    Keys.onShortcutOverride: function(event) {
        if (providerPanel.visible || providerPanel.guardKeyboard) event.accepted = true
    }
    Keys.onPressed: function(event) {
        if (!opened)
            return
        event.accepted = true
        if (penDown)
            return
        if (providerPanel.visible) {
            providerPanel.hardwareKey(event)
            return
        }
        if (providerPanel.guardKeyboard && event.key !== Qt.Key_Escape) {
            if (composing && !inkSheet.visible) actionNote = resumeTyping
            return
        }
        if (inkSheet.visible) {
            if (event.key === Qt.Key_Escape && !event.isAutoRepeat)
                inkSheet.back()
            return
        }
        if (reviewSheet.active) {
            if (event.key === Qt.Key_Escape && !event.isAutoRepeat)
                dismissContext()
            return
        }
        if (pageContext.selecting) {
            if (event.key === Qt.Key_Escape)
                pageContext.clearSelection()
            return
        }
        if (sheet) {
            if (event.key === Qt.Key_Escape && !event.isAutoRepeat)
                leaveSheet()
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
        if (draftsPanel.visible) {
            if (event.key === Qt.Key_Escape && !event.isAutoRepeat)
                draftsPanel.back()
            return
        }
        if (studyPanel.visible) {
            if (event.key === Qt.Key_Escape && !event.isAutoRepeat)
                studyPanel.back()
            return
        }
        if (exportPdfPanel.visible) {
            exportPdfPanel.hardwareKey(event)
            return
        }
        if (librarySearchPanel.visible) {
            librarySearchPanel.hardwareKey(event)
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
        if (event.key === Qt.Key_Escape && !event.isAutoRepeat)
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
        interval: chat.chatTimeoutMs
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
                 && !(chat.launcherPlacement === "rail" && (toolbarSync.railSlotValid || toolbarSync.railVerticalHidden))
                 && (!chat.hideLauncherWithToolbar || toolbarSync.launcherAllowed)
        text: "InkBot"
        selected: true
        onClicked: chat.opened = true
    }

    // Opt-in in-rail square launcher aligned directly above xochitl's bottom
    // tools inside the verified vertical spacer without mutating Toolbar.
    Rectangle {
        id: chatRailTab
        objectName: "chatRailTab"
        property bool validPress: false
        readonly property bool pressed: railTap.pressed && validPress
        visible: !chat.opened && chat.launcherPlacement === "rail"
                 && toolbarSync.railSlotValid && toolbarSync.railSlotSize >= 48
        onVisibleChanged: if (!visible) validPress = false
        onEnabledChanged: if (!enabled) validPress = false
        x: toolbarSync.railSlotX
        y: toolbarSync.railSlotY
        width: toolbarSync.railSlotSize
        height: toolbarSync.railSlotSize
        color: pressed ? "black" : "transparent"
        border.width: 0
        radius: 0

        Component.onCompleted: {
            if (typeof Accessible !== "undefined") {
                chatRailTab.Accessible.role = Accessible.Button
                chatRailTab.Accessible.name = "InkBot"
                chatRailTab.Accessible.description = Qt.binding(() => chat.busy ? "InkBot is working" : "Open InkBot")
                chatRailTab.Accessible.pressAction.connect(() => {
                    if (chatRailTab.visible && chatRailTab.enabled)
                        chat.opened = true
                })
            }
        }

        Loader {
            active: chatRailTab.visible
            visible: active
            anchors.centerIn: parent
            width: active ? Math.round(parent.width * 0.5) : 0
            height: width
            sourceComponent: Canvas {
                objectName: "inkChatRailMark"
                readonly property bool pressed: chatRailTab.pressed
                readonly property bool busy: chat.busy
                onAvailableChanged: if (available && visible) requestPaint()
                onVisibleChanged: if (visible && available) requestPaint()
                onWidthChanged: if (visible && available) requestPaint()
                onPressedChanged: if (visible && available) requestPaint()
                onBusyChanged: if (visible && available) requestPaint()
                onPaint: {
                    const ctx = getContext("2d")
                    ctx.reset()
                    ctx.clearRect(0, 0, width, height)
                    ctx.setTransform(width / 64, 0, 0, height / 64, 0, 0)
                    ctx.strokeStyle = pressed ? "white" : "black"
                    ctx.fillStyle = pressed ? "white" : "black"
                    ctx.lineJoin = "round"
                    ctx.lineCap = "round"
                    ctx.lineWidth = 4.2
                    ctx.beginPath()
                    ctx.moveTo(21, 9)
                    ctx.lineTo(43, 9)
                    ctx.quadraticCurveTo(59, 9, 59, 25)
                    ctx.lineTo(59, 32)
                    ctx.quadraticCurveTo(59, 48, 43, 48)
                    ctx.lineTo(28, 48)
                    ctx.lineTo(12, 58)
                    ctx.lineTo(15, 47)
                    ctx.quadraticCurveTo(5, 44, 5, 32)
                    ctx.lineTo(5, 25)
                    ctx.quadraticCurveTo(5, 9, 21, 9)
                    ctx.closePath()
                    ctx.stroke()
                    if (busy) {
                        for (let bx = 20; bx <= 44; bx += 12) {
                            ctx.beginPath()
                            ctx.arc(bx, 28.5, 3.6, 0, 2 * Math.PI)
                            ctx.fill()
                        }
                    } else {
                        ctx.lineWidth = 4.5
                        ctx.beginPath()
                        ctx.moveTo(15, 32)
                        ctx.bezierCurveTo(21, 29, 24, 19, 27.5, 21)
                        ctx.bezierCurveTo(31, 23, 22.5, 38, 29.5, 33.5)
                        ctx.bezierCurveTo(36.5, 29, 38.5, 20.5, 40.5, 25)
                        ctx.bezierCurveTo(42.5, 29.5, 37.5, 36, 49, 28.5)
                        ctx.stroke()
                    }
                }
            }
        }

        TapHandler {
            id: railTap
            gesturePolicy: TapHandler.ReleaseWithinBounds
            grabPermissions: PointerHandler.TakeOverForbidden
            onPressedChanged: if (pressed) chatRailTab.validPress = chatRailTab.visible && chatRailTab.enabled
            onCanceled: chatRailTab.validPress = false
            onTapped: {
                const ok = chatRailTab.validPress && chatRailTab.visible && chatRailTab.enabled
                chatRailTab.validPress = false
                if (ok) chat.opened = true
            }
        }
    }

    Rectangle {
        id: chatPanel
        objectName: "chatPanel"
        visible: chat.opened
        // Preserve the exact transcript layout and PageContext mapping under
        // the opaque handwriting sheet, but invalidate any held control.
        enabled: !inkSheet.visible
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        // Each dock remembers its own fraction. Rotation changes only the
        // presented dimensions; never overwrite the user's requested size.
        property real widthRatio: 0
        property real heightRatio: 0
        // Compute panel geometry and scale atomically so dock switches never
        // cascade through intermediate widths, heights or font sizes.
        readonly property var metrics: {
            const cw = chat.width, ch = chat.height, bottom = chat.bottomDocked
            const maxH = Math.round(ch * 0.77)
            const minH = Math.min(maxH, Math.max(Math.round(ch * 0.24), cw >= 576 ? 242 : 396))
            const defH = Math.max(minH, Math.round(ch / 3))
            const maxW = Math.round(Math.min(cw * 0.77, ch * 1.04))
            const defW = Math.min(maxW, Math.round(Math.max(352,
                cw * (cw > ch ? 0.46 : cw < 1050 ? 0.66 : 0.56))))
            const minW = Math.min(defW, Math.max(320, Math.round(Math.min(cw, ch) * 0.4)))
            const w = bottom ? cw : widthRatio ? Math.max(minW, Math.min(maxW, Math.round(cw * widthRatio))) : defW
            const h = !bottom ? ch : heightRatio ? Math.max(minH, Math.min(maxH, Math.round(ch * heightRatio))) : defH
            const isSplit = bottom && w >= 576 && h < w * 0.81
            const isPanoramic = isSplit && w >= 79 * Math.max(11, Math.floor(h / 18.5))
            const bEm = !isSplit ? Math.max(10, Math.floor(Math.min(w / 25.5, h / 36))) :
                isPanoramic ? Math.max(11, Math.floor(h / 18.5)) : Math.max(11, Math.floor(Math.min(w / 52, h / 22)))
            const scale = bottom ? bEm : Math.max(11, Math.round(Math.min(w / 25.5, ch / 36)))
            const pad = h < scale * 38 ? Math.round(scale * 0.7) : scale
            const inner = w - pad * 2
            const colW = !isSplit ? inner : isPanoramic ? Math.round(scale * 26) : Math.round((inner - pad * 2) / 2)
            const inW = !isSplit ? inner : isPanoramic ? Math.round(scale * 27) : colW
            const mEm = isSplit ? Math.max(10, Math.min(scale, Math.floor((h - 2 * pad) / 20))) : scale
            return {maxH, minH, defH, maxW, defW, minW, w, h, split: isSplit, panoramic: isPanoramic,
                    bottomEm: bEm, em: scale, margin: pad, innerWidth: inner, columnWidth: colW,
                    inputWidth: inW, inputX: w - pad - inW, menuEm: mEm}
        }
        readonly property int maximumHeight: metrics.maxH
        readonly property int minimumHeight: metrics.minH
        readonly property int defaultHeight: metrics.defH
        height: metrics.h
        readonly property int maximumWidth: metrics.maxW
        readonly property int defaultWidth: metrics.defW
        readonly property int minimumWidth: metrics.minW
        readonly property bool resizing: resizeHandle.pressed
        width: metrics.w
        color: "white"
        // A short dock puts the editor beside the controls and conversation.
        // Very wide landscapes have room for an independent transcript lane.
        readonly property bool split: metrics.split
        readonly property bool panoramic: metrics.panoramic
        readonly property int bottomEm: metrics.bottomEm
        // Keep the compact vertical padding on height-limited layouts.
        readonly property int margin: metrics.margin
        readonly property real innerWidth: metrics.innerWidth
        readonly property int columnWidth: metrics.columnWidth
        readonly property real inputWidth: metrics.inputWidth
        readonly property real inputX: metrics.inputX
        readonly property bool spread: split && chat.mode === "read" && !panoramic
        readonly property int menuEm: metrics.menuEm

        // Bind a full-panel sheet's geometry and scale only while visible so
        // dock switches and resizes do not relayout hidden subtrees.
        component SheetLayout: Item {
            id: sync
            visible: false
            required property Item target
            property bool bindEm: false
            property bool bindWide: false
            readonly property bool on: target.visible
            function apply() {
                if (!on) return
                const m = chatPanel.metrics
                target.x = m.margin
                target.y = m.margin
                target.width = m.innerWidth
                target.height = m.h - 2 * m.margin
                if (bindEm) target.em = m.menuEm
                if (bindWide) target.wide = m.split
                if (typeof target.syncLayout === "function") target.syncLayout()
            }
            onOnChanged: apply()
            Component.onCompleted: apply()
            Connections {
                target: sync.on ? chatPanel : null
                function onMetricsChanged() { sync.apply() }
            }
        }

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
            if (ink.writing) ink.interrupt() // Never join pre- and post-rotation coordinates.
            ++access.grantRevision
            if (reviewSheet.active || chat.attachView || chat.preparing || (access.expanded && !access.persistent)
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
            enabled: visible && !chat.preparing && !chat.checking && !chat.penDown && !inkSheet.visible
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
                    transcript.batchReflow(() => {
                        if (chat.bottomDocked) chatPanel.heightRatio = targetSize / chat.height
                        else chatPanel.widthRatio = targetSize / chat.width
                    })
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
                transcript.batchReflow(() => {
                    if (chat.bottomDocked) chatPanel.heightRatio = 0
                    else chatPanel.widthRatio = 0
                })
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
            x: 20; y: 20; width: 400; height: 400
            em: 20
            active: chat.opened
            makeRequest: () => chat.createRequest()
            onStaleSession: chat.bridgeChanged()
            onRecheck: chat.checkHealth()
            onInstallingChanged: if (installing) chat.disarmView()
        }
        SheetLayout { target: updates; bindEm: true }

        Updates.ProviderPanel {
            id: providerPanel
            x: 20; y: 20; width: 400; height: 400
            em: 20
            active: chat.opened && chat.connectionsSupported && chat.bridgeState === "ready" && !chat.staleDocument
                    && !inkSheet.visible && !reviewSheet.active && !chat.sheet && !chat.showModel
                    && !draftsPanel.visible && !studyPanel.visible
                    && !exportPdfPanel.visible && !librarySearchPanel.visible
            provider: chat.provider
            session: chat.session
            currentModel: chat.openRouterModel
            customProfilesSupported: chat.customProfilesSupported
            activeCustomName: chat.customName
            activeCustomModel: chat.customModel
            // A stale append, or a later turn after a failed save, can leave
            // local-only replies even when no single retryable pair remains.
            unsaved: !!chat.draft.length || chat.hasInk || !!chat.otherDraft || chat.reviewDraft || chat.reviewOnly || chat.attachView || chat.needsSelection
                     || (chat.messages.length > 0 && (!chat.ownsHistory() || !history.remember || history.localOnly || !!history.error))
            checkOwner: () => chat.activeFocus && chat.verifyDocument() && chat.actionsAvailable && !chat.penDown
            readScope: () => chat.inputScope()
            makeRequest: () => chat.createRequest()
            onSwitched: function(name, id) { chat.resetBridge(name, id) }
            onUncertain: {
                chat.reviewDraft = true
                chat.errorText = "Could not confirm the switch. Check the active connection before sending."
                if (chat.opened && !chat.staleDocument) chat.checkHealth()
            }
        }
        SheetLayout { target: providerPanel; bindEm: true }

        DocumentAccess.DraftsPanel {
            id: draftsPanel
            x: 20; y: 20; width: 400; height: 400
            em: 20
            active: chat.opened && chat.draftsSupported && chat.bridgeState === "ready" && !chat.staleDocument && !chat.changed
            session: chat.session
            documentId: pageContext.documentId
            pageNumber: pageContext.info.page || 0
            hasComposerDraft: chat.hasText || chat.hasInk
            composerTooLong: chat.tooLong
            makeRequest: () => chat.createRequest()
            checkOwner: () => chat.verifyDocument()
            readScope: () => chat.tapScope()
            readComposerDraft: () => ({
                text: chat.draft,
                ink: chat.hasInk ? ink.snapshot() : null,
                mode: chat.mode === "ink" || (!chat.hasText && chat.hasInk) ? "ink" : "type"
            })
            onStaleSession: chat.bridgeChanged()
            onDraftSaved: function(count, limit) {
                chat.resetAccess()
                chat.attachView = false
                chat.needsSelection = false
                chat.reviewOnly = false
                chat.errorText = ""
                keyboard.reset()
                ink.clear()
                chat.actionNote = "Draft saved locally (" + count + "/" + limit + "). Open Tools › Saved drafts to send later."
            }
            onSaveFailed: function(message) {
                chat.actionNote = message
            }
            onDraftLoaded: function(saved) {
                chat.resetAccess()
                chat.attachView = false
                chat.needsSelection = false
                chat.reviewOnly = false
                chat.errorText = ""
                keyboard.reset()
                ink.clear()
                if (saved.text) {
                    chat.draft = saved.text
                    keyboard.hardwareKey({key: Qt.Key_End})
                }
                if (saved.ink)
                    ink.restoreSnapshot(saved.ink)
                chat.mode = saved.mode === "ink" && chat.hasInk ? "ink" : "type"
                chat.reviewDraft = true
                chat.actionNote = "Draft loaded. Review Sharing and tap Send when ready."
                chat.forceActiveFocus()
            }
        }
        SheetLayout { target: draftsPanel; bindEm: true }

        PageContext.StudyPanel {
            id: studyPanel
            x: 20; y: 20; width: 400; height: 400
            em: 20
            active: chat.opened && chat.studySupported && chat.bridgeState === "ready" && !chat.staleDocument && !chat.changed
            session: chat.session
            documentId: pageContext.documentId
            documentTitle: pageContext.titleText
            pageNumber: pageContext.info.page || 0
            pageCount: pageContext.info.pages || 0
            pageId: pageContext.observedPageKey
            savedTextAllowed: access.useText
            selectionLocked: chat.needsSelection
            hasSelection: pageContext.hasSelection
            selectionPayload: function() {
                if (!pageContext.hasSelection || pageContext.selecting || pageContext.selectionContact)
                    return null
                const crop = pageContext.cropSelection(pageContext.snapshot())
                if (!crop || JSON.stringify(crop) !== JSON.stringify(pageContext.selectionCrop))
                    return null
                return crop
            }
            generateTimeoutMs: chat.chatTimeoutMs
            makeRequest: () => chat.createRequest()
            checkOwner: () => chat.verifyDocument()
            readScope: () => chat.tapScope()
            onStaleSession: chat.bridgeChanged()
        }
        SheetLayout { target: studyPanel; bindEm: true }

        PageContext.ExportPdfPanel {
            id: exportPdfPanel
            x: 20; y: 20; width: 400; height: 400
            em: 20
            wide: false
            active: chat.opened && chat.exportPdfSupported && chat.bridgeState === "ready" && !chat.staleDocument && !chat.changed
            canCancel: chat.exportPdfSupported && chat.bridgeState === "ready" && !chat.changed
            session: chat.session
            sourceDocId: pageContext.documentId
            makeRequest: () => chat.createRequest()
            checkOwner: () => chat.verifyDocument()
            readScope: () => chat.tapScope()
            onStaleSession: chat.bridgeChanged()
            onExported: function(title, pages, folderLabel) {
                chat.actionNote = "Saved PDF: " + title + " (" + pages + (pages === 1 ? " page" : " pages") + ")."
            }
        }
        SheetLayout { target: exportPdfPanel; bindEm: true; bindWide: true }

        DocumentAccess.LibrarySearchPanel {
            id: librarySearchPanel
            x: 20; y: 20; width: 400; height: 400
            em: 20
            wide: false
            active: chat.opened && chat.librarySearchSupported && chat.bridgeState === "ready" && !chat.staleDocument && !chat.changed
            session: chat.session
            semanticSupported: chat.semanticSupported
            initialSemanticEnabled: chat.semanticEnabled
            initialSemanticIndexedDocs: chat.semanticIndexedDocs
            makeRequest: () => chat.createRequest()
            checkOwner: () => chat.verifyDocument()
            readScope: () => chat.tapScope()
            onStaleSession: chat.bridgeChanged()
            onInsertExcerpt: function(excerpt, result) { chat.insertSearchExcerpt(excerpt) }
            onSemanticStateChanged: function(enabled, indexedDocs) {
                if (chat.semanticSupported) {
                    chat.semanticEnabled = enabled
                    chat.semanticIndexedDocs = indexedDocs
                }
            }
        }
        SheetLayout { target: librarySearchPanel; bindEm: true; bindWide: true }

        DocumentAccess {
            id: access
            x: 20; y: 20; width: 400; height: 400
            visible: editing || choosing || history.editing || web.editing
            canChangeSettings: chat.actionsAvailable && !chat.penDown
            readScope: () => chat.tapScope()
            checkOwner: () => chat.verifyDocument()
            em: 20
            wide: false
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
        SheetLayout { target: access; bindEm: true; bindWide: true }

        Item {
            id: modelSheet
            visible: chat.showModel
            x: 20; y: 20; width: 400; height: 400
            function syncLayout() { modelColumn.forceLayout() }
            Text {
                height: chat.buttonHeight
                verticalAlignment: Text.AlignVCenter
                text: chat.assistant
                textFormat: Text.PlainText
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
                id: modelColumn
                width: parent.width
                y: chat.buttonHeight + chat.gap * 3
                spacing: chat.gap
                Text {
                    objectName: "providerDetail"
                    text: chat.openRouterModel ? "Active model ID or alias" :
                          chat.provider === "custom" && (chat.customName || chat.customModel) ?
                              (chat.customName ? "Custom profile: " + chat.customName : "Custom server") :
                          chat.provider ? chat.providers[chat.provider].status : "No active provider"
                    font.pixelSize: chat.em
                    font.weight: Font.DemiBold
                }
                Text {
                    objectName: "modelId"
                    visible: !!chat.openRouterModel || (chat.provider === "custom" && !!chat.customModel)
                    width: parent.width
                    text: chat.openRouterModel || chat.customModel
                    textFormat: Text.PlainText
                    wrapMode: Text.WrapAnywhere
                    font.pixelSize: Math.round(chat.em * 1.1)
                }
                InkAction {
                    objectName: "connectionsButton"
                    visible: chat.connectionsSupported
                    available: chat.actionsAvailable && !pageContext.selecting
                    width: Math.min(parent.width, chat.em * 13)
                    height: chat.buttonHeight
                    text: "Connections"
                    onActivated: {
                        chat.showModel = false
                        chat.openConnections()
                    }
                }
            }
        }
        SheetLayout { target: modelSheet }

        Loader {
            id: reviewSheet
            objectName: "contextSheet"
            anchors.fill: parent
            anchors.margins: chatPanel.margin
            active: false
            sourceComponent: PageContext.SavedReview {
                host: chat
                paper: pageContext
                em: chatPanel.menuEm
            }
        }

        // Keep the notebook live, but replace the entire composer while the
        // one-use page image awaits inspection. No keyboard shortcut sends it.
        Item {
            id: review
            visible: chat.reviewingView
            x: 20; y: 20; width: 400; height: 400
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
                pressScope: () => chat.tapScope()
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
        SheetLayout { target: review }

        Item {
            id: header
            visible: chat.composing
            x: chatPanel.margin
            y: chatPanel.margin
            width: chatPanel.columnWidth
            height: chat.navHeight
            FlatAction {
                id: providerButton
                objectName: "providerButton"
                width: parent.width - links.width - chat.gap
                customLabel: true
                available: !!chat.provider && chat.bridgeState === "ready" && chat.actionsAvailable && !pageContext.selecting
                text: chat.changed ? "Previous: " + chat.assistant :
                      chat.checking && !chat.preparing ? "Checking InkBot…" :
                      chat.bridgeState === "offline" || !chat.provider ? "InkBot bridge unavailable" :
                      chat.provider === "chatgpt" ? "ChatGPT plan" : chat.provider === "anthropic" ? "Claude API" : chat.assistant
                onActivated: chat.showModel = true
                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    Text {
                        objectName: "providerStatus"
                        width: parent.width
                        text: providerButton.text
                        textFormat: Text.PlainText
                        color: providerButton.pressed ? "white" : "black"
                        font.pixelSize: Math.round(chat.em * 1.12)
                        font.weight: Font.DemiBold
                        fontSizeMode: Text.HorizontalFit
                        minimumPixelSize: Math.round(chat.em * 0.8)
                        elide: Text.ElideRight
                        rightPadding: arrow.visible ? chat.em : 0
                        Text {
                            id: arrow
                            visible: !!chat.provider && !chat.changed && chat.bridgeState === "ready"
                            text: "›"
                            x: Math.min(parent.width - chat.em, parent.contentWidth + chat.gap)
                            color: parent.color
                            font: parent.font
                        }
                    }
                    Text {
                        id: modelLabel
                        objectName: "modelLabel"
                        visible: !!text
                        width: parent.width
                        font.pixelSize: Math.round(chat.em * 0.77)
                        color: providerButton.pressed ? "white" : "black"
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        FontMetrics { id: modelMetrics; font: modelLabel.font }
                        text: {
                            const id = chat.openRouterModel ? chat.openRouterModel :
                                       chat.provider === "custom" ? [chat.customName, chat.customModel].filter(Boolean).join(" · ") : ""
                            return id.includes("/") && modelMetrics.advanceWidth(id) > width ?
                                   "…/" + id.slice(id.lastIndexOf("/") + 1) : id
                        }
                    }
                }
            }
            Row {
                id: links
                anchors.right: parent.right
                FlatAction {
                    objectName: "historyButton"
                    visible: chat.historySupported && !chat.changed
                    width: Math.round(chat.em * 4.25)
                    available: chat.history.available && chat.actionsAvailable && !pageContext.selecting
                    text: chat.history.error ? "Chats !" : "Chats"
                    onActivated: chat.showHistory(false)
                }
                FlatAction {
                    objectName: "menuButton"
                    width: Math.round(chat.em * 4)
                    available: !chat.preparing && !chat.checking && !chat.staleDocument && !chatPanel.resizing
                               && !pageContext.selecting && !chat.history.pending && !updates.installing
                    text: updates.notice ? "Menu\nUpdate" : "Menu"
                    onActivated: chat.sheet = "menu"
                }
                KeyButton {
                    objectName: "closeChat"
                    width: Math.round(chat.em * 3.9)
                    height: chat.navHeight
                    border.width: 0
                    text: "Close"
                    onClicked: chat.opened = false
                }
            }
        }

        InkAction {
            id: sharing
            objectName: "sharingButton"
            visible: chat.composing
            x: chatPanel.spread ? chatPanel.inputX : header.x
            y: chatPanel.spread ? chatPanel.margin : header.y + header.height + Math.round(chat.gap * 0.45)
            width: chatPanel.columnWidth
            height: Math.round(chat.em * 3.9)
            border.width: 0
            radius: Math.round(chat.em * 0.28)
            color: pressed ? "#cccccc" : "#eeeeee"
            customLabel: true
            text: "Sharing"
            available: chat.actionsAvailable && !pageContext.selecting
            onActivated: chat.sheet = "sharing"
            readonly property int inset: Math.round(chat.em * 0.48)
            readonly property int line: Math.round(chat.em * 1.1)
            Text {
                id: shareLink
                anchors.right: parent.right
                anchors.rightMargin: sharing.inset
                y: indicator.y
                height: sharing.line
                verticalAlignment: Text.AlignVCenter
                text: "Sharing  ›"
                font.pixelSize: Math.round(chat.em * 0.88)
                font.weight: Font.DemiBold
            }
            Item {
                id: indicator
                objectName: "contextIndicator"
                readonly property string text: pageContext.label
                readonly property int size: Math.round(chat.em * 0.86)
                x: sharing.inset
                y: Math.round((sharing.height - 3 * sharing.line) / 2)
                width: shareLink.x - x - chat.gap
                height: sharing.line
                Text {
                    id: pageName
                    anchors.left: parent.left
                    anchors.right: pageNumber.left
                    anchors.rightMargin: chat.gap
                    height: parent.height
                    verticalAlignment: Text.AlignVCenter
                    text: pageContext.titleText.replace(/\s+/g, " ") || (pageNumber.text ? "" : indicator.text)
                    textFormat: Text.PlainText
                    font.pixelSize: indicator.size
                    font.weight: Font.DemiBold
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
            }
            Text {
                id: historyLabel
                objectName: "historyStatusLabel"
                x: sharing.inset
                y: indicator.y + sharing.line
                height: sharing.line
                verticalAlignment: Text.AlignVCenter
                text: !chat.history.available ? "History unavailable" : chat.history.error ? "History ! · in memory" :
                      chat.history.pending && !chat.history.revision ? "Loading history…" :
                      chat.history.remember ? "History on (unencrypted)" : "History off"
                font.pixelSize: Math.round(chat.em * 0.82)
            }
            Text {
                id: webSummary
                objectName: "webSummary"
                x: historyLabel.x + historyLabel.width + chat.em * 1.2
                y: historyLabel.y
                width: Math.max(0, parent.width - x - sharing.inset)
                height: sharing.line
                verticalAlignment: Text.AlignVCenter
                text: chat.reviewOnly ? "Web: not used" : !chat.web.available ? "Web unavailable" :
                      chat.web.needsChoice ? "Web: Choose" : chat.web.allowed ? "Web: On" : "Web: Off"
                font.pixelSize: historyLabel.font.pixelSize
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: Math.round(chat.em * 0.7)
                Text {
                    anchors.right: parent.left
                    anchors.rightMargin: chat.em * 0.45
                    anchors.verticalCenter: parent.verticalCenter
                    font.pixelSize: parent.font.pixelSize
                    text: "·"
                }
            }
            Text {
                objectName: "documentAccessSummary"
                x: sharing.inset
                y: historyLabel.y + sharing.line
                width: parent.width - 2 * x
                height: sharing.line
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: historyLabel.font.pixelSize
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: Math.round(chat.em * 0.7)
                text: !chat.documentsAvailable ? "Saved tools unavailable" :
                      chat.reviewOnly ? (!access.useText ? "Saved text off" : chat.needsSelection ? "Review only · saved box" : "Review only · no other tools") :
                      chat.needsSelection ? (!pageContext.hasSelection ? "Circle again or clear in Tools" :
                          access.selectionImages ? "Box only  ·  Crop allowed once  ·  No library" : "Box only  ·  Text only  ·  No library") :
                      access.persistent && !access.textEnabled && !access.blocked ? "Saved text off  ·  Library and images paused" :
                      !access.useText || (!access.hasDocument && !access.library) ? access.summary :
                      "Saved text on  ·  Library " + (!access.library ? "off" : access.persistent ? "on" : "once") +
                      "  ·  Images " + (!access.images ? "off" : access.persistent ? "on" : "once")
            }
        }
        Text {
            id: disclosure
            objectName: "webDisclosure"
            visible: chat.composing && !!text
            x: header.x
            y: (chatPanel.spread ? header.y + header.height : sharing.y + sharing.height) + chat.gap
            width: header.width
            text: chat.disclosure
            textFormat: Text.PlainText
            color: "#404040"
            wrapMode: Text.WordWrap
            font.pixelSize: Math.round(chat.em * 0.77)
        }
        Rectangle {
            id: divider
            visible: disclosure.visible
            x: chatPanel.margin
            y: Math.max(sharing.y + sharing.height, disclosure.y + disclosure.height) + chat.gap
            width: chatPanel.spread ? chatPanel.innerWidth : chatPanel.columnWidth
            height: Math.max(1, Math.round(chat.em * 0.05))
            color: "#aaaaaa"
        }
        // Hiding a page for a sheet must not resize or clamp a detached reader.
        readonly property real controlsBottom: disclosure.text ? divider.y + divider.height + chat.gap :
                                              sharing.y + sharing.height + chat.gap
        // Only this sheet or the composer is interactive, never both. List
        // entries retain the same grip, session, page and press-time guards.
        Item {
            id: options
            visible: !!chat.sheet
            x: 20; y: 20; width: 400; height: 400
            property int em: 20
            readonly property int gap: Math.round(em * 0.55)
            function syncLayout() { optionsColumn.forceLayout() }
            Text {
                objectName: "sheetTitle"
                height: back.height
                verticalAlignment: Text.AlignVCenter
                text: chat.sheet === "menu" ? "Menu" : chat.sheet === "tools" ? "Tools" : "Sharing"
                font.pixelSize: Math.round(options.em * 1.23)
                font.weight: Font.DemiBold
            }
            FlatAction {
                id: back
                objectName: "sheetBack"
                width: options.em * 4.5
                height: Math.round(options.em * 2.4)
                anchors.right: parent.right
                text: "Back"
                available: true
                onActivated: chat.leaveSheet()
            }
            Flickable {
                id: optionsScroll
                anchors.top: back.bottom
                anchors.topMargin: options.gap
                anchors.bottom: parent.bottom
                width: parent.width
                contentWidth: width
                contentHeight: optionsColumn.height
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                flickableDirection: Flickable.VerticalFlick
                Column {
                    id: optionsColumn
                    width: optionsScroll.width
                SheetAction {
                    objectName: "newChat"
                    sourceSheet: "menu"
                    available: !chat.busy && !chat.checking && !chat.staleDocument
                    text: chat.confirmClear ? "Clear this panel?" : "New chat"
                    detail: chat.confirmClear ? "Tap again to clear this conversation and unsent drafts." :
                            chat.historyThreads && chat.history.remember ? "Keep saved conversations in Chats" :
                            "Start with an empty conversation"
                    onActivated: {
                        if (chat.confirmClear || (chat.history.available && !chat.changed)) {
                            chat.leaveSheet()
                            chat.newChat()
                        } else {
                            chat.confirmClear = true
                        }
                    }
                }
                SheetAction {
                    objectName: "dockToggle"
                    sourceSheet: "menu"
                    available: !chat.preparing && !chat.checking && !chat.changed && !chatPanel.resizing
                               && !pageContext.selecting && !chat.history.pending && !updates.installing
                    text: chat.bottomDocked ? "Side" : "Bottom"
                    detail: chat.bottomDocked ? "Move chat to the right side" : "Move chat below the page"
                    onActivated: {
                        chat.actionNote = ""
                        transcript.batchReflow(() => {
                            chat.leaveSheet()
                            chat.bottomDocked = !chat.bottomDocked
                        })
                        placement.remember()
                    }
                }
                SheetAction {
                    objectName: "launcherToggle"
                    sourceSheet: "menu"
                    offered: chat.launcherAvailable || toolbarSync.detected
                             || chat.hideLauncherWithToolbar || chat.launcherPlacement === "rail"
                    available: !chat.preparing && !chat.checking && !chat.changed && !chatPanel.resizing
                               && !pageContext.selecting && !chat.history.pending && !updates.installing
                    selected: chat.hideLauncherWithToolbar || chat.launcherPlacement === "rail"
                    text: chat.launcherPlacement === "rail" ? "Launcher: In toolbar rail" :
                          chat.hideLauncherWithToolbar ? "Launcher: Top right (hide with toolbar)" :
                          "Launcher: Top right (always)"
                    detail: chat.launcherError ? chat.launcherError :
                            !toolbarSync.detected ? "Native toolbar not detected · InkBot icon stays visible" :
                            chat.launcherPlacement === "rail" ?
                                (toolbarSync.railEligible ? "Square button above the bottom tools · Hides with toolbar" :
                                 "Vertical toolbar slot unavailable here · Using top-right icon") :
                            chat.hideLauncherWithToolbar ? "Top-right icon hides when the toolbar collapses · Tap for rail" :
                            "Tap to hide with the toolbar or dock in its vertical rail"
                    onActivated: {
                        chat.actionNote = ""
                        if (chat.launcherPlacement === "rail") {
                            chat.launcherPlacement = "corner"
                            chat.hideLauncherWithToolbar = false
                        } else if (chat.hideLauncherWithToolbar) {
                            chat.launcherPlacement = "rail"
                            chat.hideLauncherWithToolbar = true
                        } else {
                            chat.launcherPlacement = "corner"
                            chat.hideLauncherWithToolbar = true
                        }
                        toolbarSync.resolve()
                        launcherPref.remember()
                    }
                }
                SheetAction {
                    objectName: "updates"
                    sourceSheet: "menu"
                    offered: !!updates.version
                    available: chat.actionsAvailable
                    selected: updates.notice
                    text: updates.notice ? "Update to v" + updates.info.latest : "Updates"
                    detail: updates.notice ? "Review the release before installing" : "Installed: InkBot " + updates.version
                    onActivated: {
                        chat.leaveSheet()
                        chat.disarmView()
                        updates.editing = true
                    }
                }
                SheetAction {
                    objectName: "manageUsage"
                    sourceSheet: "menu"
                    offered: chat.provider === "chatgpt" && !chat.changed
                    available: true
                    text: "Manage usage"
                    detailName: "usageUrl"
                    detail: chat.showUsage ? "https://chatgpt.com/settings/usage" : ""
                    onActivated: chat.showUsage = !chat.showUsage
                }
                SheetAction {
                    objectName: "circle"
                    sourceSheet: "tools"
                    text: pageContext.hasSelection ? "Redraw selection" : "Circle"
                    detail: "Ask about a box on the saved page"
                    available: chat.actionsAvailable
                    onActivated: { chat.leaveSheet(); chat.circle() }
                }
                SheetAction {
                    objectName: "clearSelection"
                    sourceSheet: "tools"
                    offered: chat.needsSelection
                    text: "Clear selection"
                    detail: chat.reviewOnly ? "Choose another area to review" : "Return to normal document settings"
                    available: chat.actionsAvailable && !pageContext.selecting
                    onActivated: { chat.leaveSheet(); chat.clearSelection() }
                }
                SheetAction {
                    objectName: "attachView"
                    sourceSheet: "tools"
                    offered: !chat.needsSelection && !chat.reviewOnly
                    text: chat.attachView ? "Remove view" : pageContext.rendererSupported ? "Attach view" : "View unavailable"
                    detail: chat.attachView ? "Leave the exposed view out of this message" :
                            !pageContext.canCapture ? "Not available for this page or layout" :
                            pageContext.allowQtGrab ? "Send the exposed view once, without preview" :
                            "Review the exposed view before sending once"
                    selected: chat.attachView
                    available: chat.actionsAvailable && !chat.needsSelection && !pageContext.selecting
                               && (pageContext.canCapture || chat.attachView)
                    onActivated: { chat.leaveSheet(); chat.attachView = !chat.attachView }
                }
                SheetAction {
                    objectName: "contextReview"
                    sourceSheet: "tools"
                    offered: chat.contextAvailable || chat.reviewOnly
                    available: chat.contextAccessible
                    text: "Review saved content"
                    detail: chat.reviewOnly ? "Review again or restore normal sharing" :
                            chat.contextHint ? chat.contextHint :
                            chat.needsSelection ? "Inspect the saved box, including corners" :
                            "Inspect text or a crop before sending once"
                    onActivated: { chat.leaveSheet(); chat.openContextReview() }
                }
                SheetAction {
                    objectName: "quickActions"
                    sourceSheet: "tools"
                    text: "Quick actions"
                    detail: "Summarize, translate, explain or proofread"
                    available: chat.actionsAvailable && chat.selectionReady
                    onActivated: {
                        chat.leaveSheet()
                        chat.actionNote = ""
                        access.choosing = true
                    }
                }
                SheetAction {
                    objectName: "studyTool"
                    sourceSheet: "tools"
                    offered: chat.studySupported
                    text: "Study"
                    detail: !chat.documentId() ? "Open a saved document to study" :
                            !access.useText ? "View or clear saved deck · Check Saved text in Sharing to generate" :
                            "Quiz me & Flashcards from saved text"
                    available: chat.actionsAvailable && !pageContext.selecting && !!chat.documentId()
                    onActivated: {
                        chat.leaveSheet()
                        chat.actionNote = ""
                        studyPanel.open()
                    }
                }
                SheetAction {
                    objectName: "savedDrafts"
                    sourceSheet: "tools"
                    offered: chat.draftsSupported
                    text: draftsPanel.count > 0 ? "Saved drafts (" + draftsPanel.count + ")" : "Saved drafts"
                    detail: !chat.documentId() ? "Open a saved document to queue drafts" :
                            draftsPanel.count > 0 ? draftsPanel.count + " queued · Load to review Sharing and send" :
                            (chat.hasText || chat.hasInk) ? "Save this draft locally to send later" :
                            "Queue typed or ink drafts for later"
                    available: chat.actionsAvailable && !pageContext.selecting && !!chat.documentId()
                    onActivated: {
                        chat.leaveSheet()
                        chat.actionNote = ""
                        draftsPanel.open()
                    }
                }
                SheetAction {
                    objectName: "exportPdfTool"
                    sourceSheet: "tools"
                    offered: chat.exportPdfSupported
                    text: "Save reply as PDF"
                    detail: !chat.hasCompletedReply ? "Ask a question first to save a reply" :
                            "Preview and save the latest reply as a new PDF"
                    available: chat.actionsAvailable && !pageContext.selecting && chat.hasCompletedReply
                    onActivated: {
                        chat.leaveSheet()
                        chat.actionNote = ""
                        const pair = chat.latestReplyPair()
                        if (pair) exportPdfPanel.open(pair.reply, pair.question)
                    }
                }
                SheetAction {
                    objectName: "librarySearchTool"
                    sourceSheet: "tools"
                    offered: chat.librarySearchSupported
                    text: "Search library"
                    detail: chat.semanticSupported && chat.semanticEnabled
                            ? "Hybrid search (local server) · " + chat.semanticIndexedDocs + (chat.semanticIndexedDocs === 1 ? " doc indexed" : " docs indexed")
                            : "Local search across your notebooks — nothing sent to AI"
                    available: chat.actionsAvailable && !pageContext.selecting
                    onActivated: {
                        chat.leaveSheet()
                        chat.actionNote = ""
                        librarySearchPanel.open()
                    }
                }
                SheetAction {
                    objectName: "documentAccess"
                    sourceSheet: "sharing"
                    offered: chat.documentsAvailable
                    text: chat.needsSelection ? "Selection access" : "Document access"
                    detail: access.summary
                    selected: access.expanded
                    available: chat.actionsAvailable
                    onActivated: {
                        chat.leaveSheet()
                        chat.actionNote = ""
                        access.editing = true
                    }
                }
                SheetAction {
                    objectName: "webButton"
                    sourceSheet: "sharing"
                    offered: chat.web.available
                    text: chat.web.needsChoice ? "Web: Choose" : chat.web.allowed ? "Web: On" : "Web: Off"
                    detail: chat.web.unconfirmed ? "Could not save. Tap to review." :
                            chat.web.mismatch ? "Off here, saved On. Tap to review." :
                            chat.web.needsChoice ? "Choose Exa or keep Web off" :
                            "AI searches via Exa"
                    selected: chat.web.allowed
                    available: chat.actionsAvailable
                    onActivated: { chat.leaveSheet(); chat.web.editing = true }
                }
                SheetAction {
                    objectName: "historySettingsLink"
                    sourceSheet: "sharing"
                    offered: chat.history.available
                    text: "Chat history"
                    detail: historyLabel.text
                    available: chat.actionsAvailable
                    onActivated: { chat.leaveSheet(); chat.showHistory(false, true) }
                }
                Text {
                    visible: chat.sheet === "sharing"
                    width: parent.width
                    topPadding: options.gap
                    text: (chat.reviewOnly ? "This review omits location data and earlier messages.\n" :
                           "Normal chat includes title, page and position when available.\n") + pageContext.label
                    textFormat: Text.PlainText
                    font.pixelSize: Math.round(options.em * 0.82)
                    wrapMode: Text.Wrap
                    elide: Text.ElideRight
                    maximumLineCount: 4
                }
                }
            }
            Rectangle {
                anchors.right: parent.right
                width: Math.max(2, Math.round(options.em * 0.14))
                height: Math.max(options.em, optionsScroll.visibleArea.heightRatio * optionsScroll.height)
                y: optionsScroll.y + optionsScroll.visibleArea.yPosition * optionsScroll.height
                visible: optionsScroll.contentHeight > optionsScroll.height
                color: "#444444"
            }
        }
        SheetLayout { target: options; bindEm: true }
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
                  chat.documentsAvailable ? "Choose Tools for Circle or Quick actions, or Sharing to review access." :
                      "Normal chat includes title, page and position when available. Find Quick actions in Tools."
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
            readonly property bool hasSwap: !!chat.otherDraft && !chat.changed
            readonly property bool hasSaveDraft: !hasSwap && chat.canSaveDraft && !!chat.errorText && !chat.changed
            FontMetrics { id: noticeMetrics; font: status.font }
            readonly property int lineHeight: Math.ceil(noticeMetrics.height)
            height: Math.max(status.text ? status.height : 0, hasSwap ? swap.height : 0, hasSaveDraft ? saveDraftBtn.height : 0)
            y: footer ? chatPanel.height - chatPanel.margin - height : editorArea.y - (height ? height + chat.gap : 0)
            Text {
                id: status
                objectName: "chatError"
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - (feedback.hasSwap ? swap.width + chat.gap : feedback.hasSaveDraft ? saveDraftBtn.width + chat.gap : 0)
                font.pixelSize: Math.round(chat.em * 0.84)
                font.weight: Font.DemiBold
                wrapMode: Text.Wrap
                // Keep errors below the disclosure, never over the editor.
                readonly property real availableHeight: editorArea.compactTop - (chatPanel.split ? chatPanel.margin : transcript.y) - chat.gap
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
                      chat.errorText ? chat.errorText + (chat.attachView ? "\nRetry captures the current view once." : "") +
                          (chat.showUsage && chat.errorText === "ChatGPT usage limit reached." ? " See Menu › Manage usage." : "") :
                      chat.reviewOnly && chat.bridgeState === "offline" ? chat.contextHint + "." :
                      chat.reviewOnly && chat.needsSelection && !pageContext.selecting ?
                          (pageContext.hasSelection ? "Box ready. Tap Review to inspect it before sending." :
                           "Draw again or clear the selection in Tools to review another area.") :
                      chat.needsSelection && !pageContext.selecting && !pageContext.hasSelection ?
                          "Circle again or clear the selection in Tools." :
                      chat.reviewOnly ? "Review again, or restore normal sharing in Review." :
                      chat.history.error ? "History unavailable. Chat stays in memory. Tap Chats for options." :
                      ink.full ? "Ink pad full. Undo a stroke or send what’s here." :
                      chat.layoutError ? chat.layoutError :
                      chat.launcherError ? chat.launcherError :
                      chat.otherDraft ? "Another draft saved." : ""
            }
            InkAction {
                id: swap
                objectName: "swapDraft"
                anchors.right: parent.right
                visible: feedback.hasSwap
                available: !chat.busy && !chat.checking
                width: Math.round(chat.em * 7.5)
                height: chat.buttonHeight
                text: "Other draft"
                onActivated: chat.swapDrafts()
            }
            InkAction {
                id: saveDraftBtn
                objectName: "saveDraftLater"
                anchors.right: parent.right
                visible: feedback.hasSaveDraft
                available: chat.canSaveDraft
                width: Math.round(chat.em * 7.2)
                height: chat.buttonHeight
                text: "Save draft"
                onActivated: draftsPanel.saveCurrent(true)
            }
        }
        Row {
            id: actions
            visible: chat.composing
            x: chatPanel.inputX
            y: chatPanel.height - chatPanel.margin - height
            height: chat.navHeight
            spacing: Math.round(chat.gap * 0.5)
            readonly property real unit: (chatPanel.inputWidth - spacing * 4) / 5
            InkAction {
                objectName: "toolsButton"
                width: actions.unit
                height: actions.height
                text: pageContext.selecting ? "Cancel" : chat.needsSelection || chat.attachView || chat.reviewOnly ? "Tools +" : "Tools"
                available: chat.actionsAvailable
                onActivated: {
                    if (pageContext.selecting) chat.circle()
                    else chat.sheet = "tools"
                }
            }
            ModeAction {
                objectName: "typeMode"
                text: chat.hasText && chat.mode !== "type" ? "Type +" : "Type"
                current: chat.mode === "type"
                onActivated: {
                    providerPanel.guardKeyboard = false
                    if (chat.actionNote === chat.resumeTyping) chat.actionNote = ""
                    chat.mode = "type"
                    chat.forceActiveFocus()
                }
            }
            ModeAction {
                objectName: "inkMode"
                text: chat.hasInk && chat.mode !== "ink" ? "Ink +" : "Ink"
                current: chat.mode === "ink"
                onActivated: chat.mode = "ink"
            }
            ModeAction {
                objectName: "readMode"
                text: "Read"
                current: chat.mode === "read"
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
                          chat.reviewOnly ? "Review" : chat.errorText && !chat.changed && !chat.otherDraft ? "Retry" :
                          chat.viewReview ? "Review" : "Send"
                    available: chat.reviewOnly ? chat.composing && chat.contextAccessible : chat.sendAvailable
                    selected: true
                    onActivated: {
                        if (chat.reviewOnly) chat.openContextReview()
                        else chat.send()
                    }
                }
                KeyButton {
                    objectName: "stop"
                    anchors.fill: parent
                    pressScope: () => chat.tapScope()
                    visible: !!chat.request
                    selected: true
                    text: "Stop"
                    onClicked: chat.stop()
                }
            }
        }
        Item {
            id: editorArea
            objectName: "editorArea"
            visible: chat.composing
            x: chatPanel.inputX
            width: chatPanel.inputWidth
            // Size notices against the compact editor, never against the space
            // left after expanding. Only a separate editor lane has slack:
            // Side and stacked Bottom keep all spare height for the transcript.
            readonly property int step: chat.buttonHeight + chat.gap
            readonly property real compactHeight: chat.mode === "type" ? keyboard.implicitHeight :
                chat.mode === "ink" ? inkSlot.implicitWidth / 2 + step : 0
            readonly property real compactTop: actions.y - compactHeight - (compactHeight ? chat.gap : 0)
            readonly property real slack: chatPanel.separateEditor ? Math.max(0, compactTop - chatPanel.margin) : 0
            // Ordinary streaming progress should not move the field while the
            // user is typing. Longer errors and recovery controls take priority.
            readonly property real notice: chat.mode === "type" ? Math.max(feedback.lineHeight, feedback.height) : feedback.height
            readonly property real extra: Math.max(0, slack - (feedback.footer || !notice ? 0 : notice + chat.gap))
            y: compactTop - extra
            height: compactHeight + extra
            enabled: chat.canEdit && !chatPanel.resizing
            TextKeyboard {
                id: keyboard
                pressScope: () => chat.tapScope()
                visible: chat.mode === "type"
                width: 400
                height: implicitHeight
                em: 20
                readonly property bool layoutActive: chat.opened && chat.composing && chat.mode === "type"
                Binding { when: keyboard.layoutActive; target: keyboard; property: "width"; value: editorArea.width; restoreMode: Binding.RestoreNone }
                Binding { when: keyboard.layoutActive; target: keyboard; property: "height"; value: editorArea.height; restoreMode: Binding.RestoreNone }
                Binding { when: keyboard.layoutActive; target: keyboard; property: "em"; value: chat.em; restoreMode: Binding.RestoreNone }
                placeholder: chat.provider === "demo" ? "Try the offline demo…" :
                             chat.provider ? "Message " + chat.assistant + "…" : "Write a message…"
            }
            // When the pad is width-limited, keep a little of a mixed draft
            // in sight. This is neither a second editor nor a writing surface.
            Text {
                objectName: "inkDraftExcerpt"
                anchors.bottom: inkTools.top
                anchors.bottomMargin: chat.gap
                width: parent.width
                readonly property real room: parent.height - inkTools.height - chat.gap
                // Bound the actual glyphs, not an estimated line height:
                // fallback fonts can be taller than the surrounding labels.
                height: Math.max(0, Math.min(room, implicitHeight))
                clip: true
                visible: text.length > 0 && contentHeight <= height
                text: editorArea.visible && chat.mode === "ink" && room >= chat.em && chat.hasText ?
                    chat.draft.trim().slice(0, 512).replace(/[\ud800-\udbff]$/, "") : ""
                font.pixelSize: chat.em
                color: "#444444"
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                maximumLineCount: 3
                elide: Text.ElideRight
            }
            Item {
                id: inkTools
                visible: chat.mode === "ink"
                anchors.bottom: parent.bottom
                width: parent.width
                height: inkSlot.height + (rail ? 0 : editorArea.step)
                // A pen-down can clear an error; a late reply can add one.
                // Reserve the maximum notice up front so neither moves the pad.
                readonly property int reserve: feedback.footer ? 0 : chat.gap +
                    Math.max(chat.buttonHeight, feedback.lineHeight * status.maximumLineCount)
                readonly property real rowWidth: inkSlot.implicitWidth +
                    (chat.mode === "ink" ? 2 * Math.max(0, editorArea.slack - reserve) : 0)
                // Move tools alongside the pad only when this actually makes
                // it larger. Stack from the top to keep Clear off the footer.
                readonly property int railWidth: Math.round(chat.em * 8.5)
                readonly property bool rail: chat.mode === "ink" && chatPanel.split && width > rowWidth + railWidth + chat.gap
                Text {
                    height: chat.buttonHeight
                    width: inkTools.rail ? inkTools.railWidth : expand.x - chat.gap
                    horizontalAlignment: inkTools.rail ? Text.AlignHCenter : Text.AlignLeft
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: Math.round(chat.em * 0.88)
                    fontSizeMode: Text.HorizontalFit
                    minimumPixelSize: Math.round(chat.em * 0.7)
                    text: chat.hasText ? "Text included" : "Pen or touch"
                    color: "#444444"
                }
                InkAction {
                    id: expand
                    objectName: "fullInk"
                    x: inkTools.rail ? 0 : undoButton.x - width - chat.gap
                    y: inkTools.rail ? editorArea.step : 0
                    width: inkTools.rail ? inkTools.railWidth : Math.round(chat.em * 6.5)
                    height: chat.buttonHeight
                    text: chat.height > chat.width ? "Expand\nTurn tablet left" : "Expand"
                    available: chat.actionsAvailable && !pageContext.selecting
                    onActivated: inkSheet.open()
                }
                InkAction {
                    id: undoButton
                    objectName: "undoInk"
                    x: inkTools.rail ? 0 : clearButton.x - width - chat.gap
                    y: inkTools.rail ? 2 * editorArea.step : 0
                    width: inkTools.rail ? inkTools.railWidth : Math.round(chat.em * 4.5)
                    height: chat.buttonHeight
                    text: "Undo"
                    available: chat.hasInk
                    onActivated: ink.undo()
                }
                InkAction {
                    id: clearButton
                    objectName: "clearInk"
                    x: inkTools.rail ? 0 : parent.width - width
                    y: inkTools.rail ? 3 * editorArea.step : 0
                    width: inkTools.rail ? inkTools.railWidth : Math.round(chat.em * 4.5)
                    height: chat.buttonHeight
                    text: "Clear"
                    available: chat.hasInk
                    onActivated: ink.clear()
                }
                Item {
                    id: inkSlot
                    anchors.bottom: parent.bottom
                    x: inkTools.rail ? parent.width - width : Math.round((parent.width - width) / 2)
                    readonly property int maxPadHeight: chatPanel.height - 2 * (chatPanel.margin + chat.gap) - chat.buttonHeight - actions.height
                    implicitWidth: Math.min(parent.width, chat.em * 24, chatPanel.panoramic ? Math.max(0, maxPadHeight * 2) : parent.width)
                    width: inkTools.rail ? Math.min(parent.width - inkTools.railWidth - chat.gap, inkTools.rowWidth + 2 * editorArea.step) :
                        Math.min(parent.width, inkTools.rowWidth)
                    height: width / 2
                }
                // One editor, including its limits, stroke array and Undo stack.
                InkPad {
                    id: ink
                    objectName: "inkSurface"
                    parent: inkSheet.visible ? largeSlot : inkSlot
                    width: 400
                    Binding { when: ink.visible; target: ink; property: "width"; value: ink.parent.width; restoreMode: Binding.RestoreNone }
                    onPointCountChanged: if (!chat.busy && !chat.changed) chat.errorText = ""
                }
            }
        }
    }

    Rectangle {
        id: inkSheet
        objectName: "inkSheet"
        anchors.fill: parent
        color: "white"
        visible: false
        property string openingScope: ""
        property string clearScope: ""
        readonly property bool eligible: chat.opened && chat.composing && chat.canEdit && chat.mode === "ink"
        onEligibleChanged: if (!eligible) visible = false

        function open() {
            if (!eligible || !chat.verifyDocument()) return
            chat.confirmClear = false
            openingScope = JSON.stringify(chat.permissions())
            visible = true
        }
        function back() {
            if (clearScope) {
                clearScope = ""
                return
            }
            if (!chat.verifyDocument()) return
            // Never carry a one-question permission across a silent page
            // change while the user could not see the notebook.
            if ((chat.attachView || chat.needsSelection || (access.expanded && !access.persistent))
                    && openingScope !== JSON.stringify(chat.permissions())) {
                chat.disarmView()
                chat.actionNote = "Page or access changed. Check attachments before sending."
            }
            visible = false
        }
        function interrupt() {
            ++chat.draftRevision
            clearScope = ""
            ink.interrupt()
        }
        onVisibleChanged: {
            interrupt()
            if (!visible) openingScope = ""
        }
        onWidthChanged: if (visible) interrupt()
        onHeightChanged: if (visible) interrupt()

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            preventStealing: true
            onWheel: function(wheel) { wheel.accepted = true }
        }
        MultiPointTouchArea { anchors.fill: parent; mouseEnabled: false }
        TapHandler {
            acceptedDevices: PointerDevice.Stylus
            gesturePolicy: TapHandler.ReleaseWithinBounds
            grabPermissions: PointerHandler.TakeOverForbidden
        }

        // Align the 2:1 page with the long edge in either orientation. Never
        // stretch, rotate or resample the actual 1440×720 draft coordinates.
        Item {
            id: inkPage
            anchors.centerIn: parent
            rotation: chat.height > chat.width ? 90 : 0
            width: Math.max(chat.width, chat.height)
            height: Math.min(chat.width, chat.height)
            readonly property int unit: Math.max(10, Math.floor(Math.min(width / 34, height / 24)))
            readonly property int gap: Math.round(unit / 2)
            readonly property int key: Math.round(unit * 2.35)
            readonly property int keyWidth: Math.round(unit * 5.8)
            Item {
                width: largeSlot.width
                height: inkPage.key
                x: largeSlot.x
                y: largeSlot.y - height - inkPage.gap
                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - 3 * (inkPage.keyWidth + inkPage.gap)
                    Text {
                        width: parent.width
                        font.pixelSize: inkPage.unit
                        fontSizeMode: Text.HorizontalFit
                        font.weight: Font.DemiBold
                        text: inkSheet.clearScope ? "Clear all draft ink?" : ink.full ? "Pad full · Undo a stroke" : "Ink draft"
                    }
                    Text {
                        width: parent.width
                        color: "#444444"
                        font.pixelSize: Math.round(inkPage.unit * 0.76)
                        fontSizeMode: Text.HorizontalFit
                        text: inkSheet.clearScope ? "This can’t be undone." : "Done returns without sending."
                    }
                }
                // Fixed slots don't move while Qt polishes the new geometry.
                // Cancel occupies the old Clear target: a double tap is safe.
                component SheetKey: InkAction {
                    required property int slot
                    width: inkPage.keyWidth
                    height: inkPage.key
                    anchors.right: parent.right
                    anchors.rightMargin: slot * (width + inkPage.gap)
                }
                SheetKey {
                    objectName: "undoFullInk"
                    slot: 2
                    visible: !inkSheet.clearScope
                    text: "Undo"
                    available: chat.hasInk
                    onActivated: if (chat.verifyDocument()) ink.undo()
                }
                SheetKey {
                    objectName: "clearFullInk"
                    slot: 1
                    visible: !inkSheet.clearScope
                    text: "Clear"
                    available: chat.hasInk
                    onActivated: if (chat.verifyDocument()) inkSheet.clearScope = chat.inputScope()
                }
                SheetKey {
                    objectName: "doneInk"
                    slot: 0
                    visible: !inkSheet.clearScope
                    text: "Done"
                    selected: true
                    available: true
                    onActivated: inkSheet.back()
                }
                SheetKey {
                    objectName: "cancelClearInk"
                    slot: 1
                    visible: !!inkSheet.clearScope
                    text: "Cancel"
                    available: true
                    selected: true
                    onActivated: inkSheet.back()
                }
                SheetKey {
                    objectName: "confirmClearInk"
                    slot: 0
                    visible: !!inkSheet.clearScope
                    text: "Clear ink"
                    available: chat.hasInk
                    onActivated: {
                        if (chat.verifyDocument() && inkSheet.clearScope === chat.inputScope()) ink.clear()
                        inkSheet.clearScope = ""
                    }
                }
            }
            Item {
                id: largeSlot
                enabled: !inkSheet.clearScope
                width: Math.max(0, 2 * Math.floor(Math.min(inkPage.width / 2 - inkPage.gap,
                                                         inkPage.height - inkPage.key - 3 * inkPage.gap)))
                height: width / 2
                x: Math.round((inkPage.width - width) / 2)
                y: Math.round((inkPage.height - height + inkPage.key + inkPage.gap) / 2)
            }
        }
    }
}
