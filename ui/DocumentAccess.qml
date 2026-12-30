import QtQuick 2.15

// A capable bridge stores ordinary saved-document choices across chats.
// Older bridges keep the two wider grants for one question only. A crop
// is always a separate one-question choice, never a stored page grant.
Item {
    id: access
    property int em: 20
    property bool wide: false
    property string assistant
    property bool hasDocument: false
    property bool hasMessages: false
    property bool hasDraft: false
    property bool historyThreads: false
    property int pageNumber: 0
    property string pageId
    property string pageTitle
    property var checkOwner: null
    property var makeRequest
    readonly property alias history: memory
    readonly property alias web: webPanel
    property bool canChangeSettings: false
    signal historyLoaded(var messages)
    signal historyResumed(var messages)
    signal historyErased(bool clearDraft)
    signal staleSession()
    property bool editing: false
    property bool textEnabled: true
    property bool library: false
    property bool images: false
    // This grant must never become a saved-page or library image grant.
    property bool selectionOnly: false
    property bool hasSelection: false
    property bool selectionImages: false
    readonly property bool persistent: !!preferenceSession
    readonly property bool useText: textEnabled && (!persistent || (hasDocument && !blocked))
    readonly property bool expanded: selectionOnly ? selectionImages : useText && (library || images)
    readonly property int gap: Math.round(em * 0.5)
    readonly property int buttonHeight: Math.round(em * 2.25)
    readonly property string summary: persistent && invalid ? "Access unavailable" :
        persistent && unconfirmed ? "Off · retry save" : !textEnabled ? "Saved text off" :
        selectionOnly ? (!hasSelection ? "Circle again" : selectionImages ? "Box + image · once" : "Box · text only") :
        persistent ? (!hasDocument ? "No saved file" :
                      library ? (images ? "Library text + images of 1 page" : "Library text") :
                      images ? "File text + images of 1 page" : "This file’s text") :
        library && images ? "Library + image · once" :
        library ? "Library text · once" :
        images ? "Document + image · once" :
        hasDocument ? "This document’s text" : "File unavailable"

    // A held grant belongs to the scope shown on press, even if a second
    // gesture changes that scope and changes it back before release.
    property int grantRevision: 0
    property var readScope: null

    property string preferenceSession: ""
    property var preferences: null
    property var savingRequest: null
    property bool invalid: false
    property bool unconfirmed: false
    readonly property bool saving: savingRequest !== null
    readonly property bool blocked: invalid || unconfirmed
    readonly property bool adjustable: canChangeSettings && !saving && (!persistent || !blocked)
    readonly property var allOff: ({text: false, library: false, images: false})

    function validChoices(value) {
        return !!value && Object.keys(value).length === 3 && typeof value.text === "boolean"
            && typeof value.library === "boolean" && typeof value.images === "boolean"
    }

    function applyChoices(value) {
        preferences = value
        textEnabled = value.text
        library = value.library
        images = value.images
    }

    function identify(info) {
        const available = info.documents === true && !info.demo
        const value = info.documentAccess
        if (!available || (value === undefined && info.session !== preferenceSession)) {
            if (persistent) {
                preferenceSession = ""
                invalid = false
                library = images = false
            }
            return // No opt-in handshake: retain legacy grants and wire shape.
        }
        preferenceSession = info.session
        invalid = !validChoices(value)
        if (invalid || unconfirmed) {
            applyChoices(allOff)
            return
        }
        // A stale check cannot re-enable a previously disabled capability.
        // Only an acknowledged local toggle can lift one of these limits.
        const last = preferences || {text: true, library: true, images: true}
        applyChoices({text: textEnabled && last.text && value.text,
                      library: last.library && value.library, images: last.images && value.images})
    }

    function detachSave() {
        saveTimeout.stop()
        const xhr = savingRequest
        savingRequest = null
        if (xhr && xhr.readyState !== XMLHttpRequest.DONE)
            xhr.abort()
    }

    function saveFailed() {
        detachSave()
        unconfirmed = true
        applyChoices(allOff)
    }

    function change(field) {
        if (!editing || !adjustable)
            return
        if (!persistent) {
            if (field === "text") textEnabled = !textEnabled
            else if (field === "library") library = !library
            else images = !images
            return
        }
        const next = {text: textEnabled, library: library, images: images}
        next[field] = !next[field]
        save(next, field)
    }

    // Name the one switch the user changed, so the bridge can compare the
    // previous state and reject an update from a stale panel.
    function save(next, field) {
        if (!editing || !persistent || !canChangeSettings || invalid || saving || (unconfirmed && field !== "off"))
            return
        const owner = preferenceSession
        const xhr = makeRequest()
        savingRequest = xhr
        saveTimeout.restart()
        xhr.onreadystatechange = function() {
            if (xhr !== savingRequest || xhr.readyState !== XMLHttpRequest.DONE)
                return
            let result = null
            if (xhr.status === 200) {
                try { result = JSON.parse(xhr.responseText) } catch (e) { /* fail closed */ }
            }
            if (owner !== preferenceSession || !validChoices(result) || result.text !== next.text
                    || result.library !== next.library || result.images !== next.images) {
                saveFailed()
                if (xhr.status === 409)
                    staleSession()
                return
            }
            detachSave()
            unconfirmed = false
            applyChoices(next)
        }
        try {
            xhr.open("POST", "http://127.0.0.1:47831/v1/document-access")
            xhr.setRequestHeader("Content-Type", "application/json")
            xhr.send(JSON.stringify({session: owner, field: field, text: next.text, library: next.library, images: next.images}))
        } catch (e) { saveFailed() }
    }

    Component.onDestruction: detachSave()
    Timer {
        id: saveTimeout
        interval: 5000
        onTriggered: if (access.saving) access.saveFailed()
    }

    function resetGrants() {
        ++grantRevision
        if (saving) saveFailed()
        if (!persistent) library = images = false
        selectionImages = false
        editing = false
        choosing = false
    }

    function syncLayout() {
        if (editing) choices.forceLayout()
        if (choosing) {
            instructions.forceLayout()
            quickButtons.forceLayout()
        }
        if (memory.editing) {
            filters.forceLayout()
            sourceDetails.forceLayout()
            detailText.forceLayout()
        }
    }

    onPreferenceSessionChanged: ++grantRevision
    onEditingChanged: ++grantRevision
    onImagesChanged: ++grantRevision
    onSelectionImagesChanged: ++grantRevision
    onSelectionOnlyChanged: ++grantRevision
    onTextEnabledChanged: {
        ++grantRevision
        if (!textEnabled) {
            if (!persistent) library = images = false
            selectionImages = false
        }
    }
    onHasSelectionChanged: {
        ++grantRevision
        if (!hasSelection) selectionImages = false
    }
    onLibraryChanged: {
        ++grantRevision
        if (!persistent) images = false // Legacy one-use image grants must not widen.
    }

    Text {
        visible: access.editing
        height: access.buttonHeight
        verticalAlignment: Text.AlignVCenter
        text: access.selectionOnly ? "Selection access" : "Document access"
        font.pixelSize: Math.round(access.em * 1.27)
        font.weight: Font.DemiBold
    }
    KeyButton {
        id: done
        visible: access.editing
        objectName: "accessDone"
        anchors.right: parent.right
        width: Math.round(access.em * 4.4)
        height: access.buttonHeight
        text: access.saving ? "Saving…" : "Done"
        enabled: !access.saving
        selected: true
        onClicked: access.editing = false
    }
    Flickable {
        visible: access.editing
        anchors.fill: parent
        anchors.topMargin: done.height + access.gap
        contentWidth: width
        contentHeight: choices.height
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        clip: true
        Column {
            id: choices
            width: parent.width
            spacing: access.gap
            Text {
                objectName: "accessNotice"
                visible: access.persistent
                width: parent.width
                text: access.invalid ? "Saved tools are off. Reopen InkBot to verify document access." :
                      access.unconfirmed ? "Could not confirm the change. Saved tools are off here. Save all off, then choose what to allow." :
                      access.selectionOnly ? "Saved text applies across chats and providers. Crop image is for this question only." :
                      "Changes save across chats and providers on this tablet. Saved text off pauses both options below."
                font.pixelSize: Math.round(access.em * 0.9)
                font.weight: Font.DemiBold
                wrapMode: Text.WordWrap
            }
            KeyButton {
                objectName: "accessRetry"
                pressScope: access.readScope
                visible: access.persistent && access.unconfirmed && !access.invalid
                enabled: access.canChangeSettings
                width: parent.width
                height: access.buttonHeight
                selected: true
                text: "Save all off"
                onClicked: access.save(access.allOff, "off")
            }
            Text {
                width: parent.width
                text: "Questions go to " + access.assistant + ". Normal chat includes title, page and position when available. "
                      + "If available, “Review saved content” skips these details."
                textFormat: Text.PlainText
                font.pixelSize: Math.round(access.em * 0.9)
                wrapMode: Text.WordWrap
            }
            KeyButton {
                objectName: "savedText"
                pressScope: access.readScope
                width: parent.width
                height: access.buttonHeight
                text: access.textEnabled ? "Saved text: On" : "Saved text: Off"
                selected: access.textEnabled
                enabled: access.adjustable
                onClicked: access.change("text")
            }
            Text {
                width: parent.width
                text: access.selectionOnly ?
                      "Include the library path and allow access only to the box on this saved page. No other pages, library search or attached view. Turning this off clears the box." :
                      "Include the library path and let the AI request text from this saved file, including other pages. Off blocks saved tools, not Web or chat history."
                font.pixelSize: Math.round(access.em * 0.9)
                wrapMode: Text.WordWrap
            }
            Text {
                topPadding: access.gap
                text: !access.persistent || access.selectionOnly ? "THIS QUESTION ONLY" :
                      access.textEnabled ? "ON REQUEST" : "PAUSED · CHOICES REMEMBERED"
                font.pixelSize: Math.round(access.em * 0.8)
                font.weight: Font.DemiBold
                font.letterSpacing: access.em * 0.06
            }
            KeyButton {
                objectName: "selectionImages"
                pressScope: access.readScope
                visible: access.selectionOnly
                width: parent.width
                height: access.buttonHeight
                text: access.selectionImages ? "Crop image: On" : "Crop image: Off"
                selected: access.selectionImages
                enabled: access.adjustable && access.useText && access.hasSelection
                onClicked: access.selectionImages = !access.selectionImages
            }
            Text {
                visible: access.selectionOnly
                width: parent.width
                text: "For scans and handwriting, allow one image of the entire outlined box, including its corners. Uses the saved page, not the screen. No preview."
                font.pixelSize: Math.round(access.em * 0.9)
                wrapMode: Text.WordWrap
            }
            KeyButton {
                objectName: "searchLibrary"
                pressScope: access.readScope
                visible: !access.selectionOnly
                width: parent.width
                height: access.buttonHeight
                text: access.library ? "Search library: On" : "Search library: Off"
                selected: access.library
                enabled: access.adjustable && !access.selectionOnly && (access.persistent || access.textEnabled)
                onClicked: access.change("library")
            }
            Text {
                visible: !access.selectionOnly
                width: parent.width
                text: "Let the model search other saved documents and receive matching names, folder paths and text excerpts."
                font.pixelSize: Math.round(access.em * 0.9)
                wrapMode: Text.WordWrap
            }
            KeyButton {
                objectName: "savedImages"
                pressScope: access.readScope
                visible: !access.selectionOnly
                width: parent.width
                height: access.buttonHeight
                text: access.images ? "Saved images: On" : "Saved images: Off"
                selected: access.images
                enabled: access.adjustable && !access.selectionOnly && (access.persistent ||
                         (access.textEnabled && (access.hasDocument || access.library)))
                onClicked: access.change("images")
            }
            Text {
                visible: !access.selectionOnly
                width: parent.width
                text: (access.library ? "Allow images of one saved page per question, including library matches." :
                                        "Allow images of one page from this file per question.") +
                      " Includes scans or handwriting. No preview. Separate from Attach view and Crop image."
                font.pixelSize: Math.round(access.em * 0.9)
                wrapMode: Text.WordWrap
            }
        }
    }

    // Web access is a bridge preference, not a one-question file grant.
    // Neither absence nor a pre-Exa setting is permission for Exa. A failed
    // or interrupted save stays off here; only an explicit confirmed Exa
    // enable may release that lock.
    Item {
        id: webPanel
        anchors.fill: parent
        visible: editing && available
        property bool editing: false
        property string session: ""
        property string engine: ""
        property string choiceState: "unavailable"
        property bool allowed: false
        property bool keepOff: false
        property bool unconfirmed: false
        property bool requestedOn: false
        property bool conflict: false
        property string expectedChoice: ""
        onSessionChanged: ++access.grantRevision
        onEngineChanged: ++access.grantRevision
        onChoiceStateChanged: ++access.grantRevision
        onAllowedChanged: ++access.grantRevision
        onKeepOffChanged: ++access.grantRevision
        onUnconfirmedChanged: ++access.grantRevision
        onConflictChanged: ++access.grantRevision
        onEditingChanged: {
            ++access.grantRevision
            if (editing && !available)
                editing = false
            if (editing)
                webDetailsScroll.contentY = 0
        }
        property var request: null
        readonly property bool available: !!session && engine === "exa" && choiceState !== "unavailable"
        readonly property bool pending: request !== null
        readonly property bool needsChoice: available && choiceState === "pending" && !unconfirmed
        readonly property bool mismatch: available && choiceState === "on" && keepOff
        readonly property bool offRecoveryOnly: unconfirmed ? (requestedOn && (conflict || mismatch)) : mismatch
        readonly property bool showToggle: pending || !offRecoveryOnly
        readonly property bool showKeepOff: !pending && (needsChoice || offRecoveryOnly || (unconfirmed && requestedOn))
        readonly property string disclosure: "Even local AI may send Exa queries based on chat and notes. API calls can cost extra."
        readonly property string warning:
            unconfirmed ? (
                !requestedOn ? "Web is off here. Could not confirm saving Off. Retry before restarting InkBot." :
                mismatch ? "Web is off here, but saved On for InkBot. Save Off instead, then choose Use Exa to turn it on." :
                conflict ? "Web is off here because the saved setting changed. Save Off instead, then choose Use Exa to turn it on." :
                "Web is off here. Could not confirm turning it on. Try again or save Off."
            ) : mismatch ? "Web is off here, but saved On for InkBot. Save Off first, then choose Use Exa to turn it on." : ""

        function identify(info) {
            if (!info || info.demo || typeof info.session !== "string" || !info.session
                    || info.webEngine !== "exa"
                    || typeof info.webSearch !== "boolean"
                    || typeof info.webPending !== "boolean"
                    || (info.webSearch && info.webPending)) {
                hide()
                session = ""
                engine = ""
                choiceState = "unavailable"
                allowed = false
                return
            }
            const nextChoice = info.webPending ? "pending" : info.webSearch ? "on" : "off"
            session = info.session
            engine = info.webEngine
            if (unconfirmed && requestedOn && expectedChoice && nextChoice !== expectedChoice)
                conflict = true
            choiceState = nextChoice
            // A bridge can be off in memory after a disk error, or awaiting an
            // explicit Exa choice. Health cannot confirm a write or widen a panel.
            if (nextChoice !== "on")
                keepOff = true
            allowed = nextChoice === "on" && !keepOff && !unconfirmed
        }

        function detach() {
            webTimeout.stop()
            const xhr = request
            request = null
            if (xhr && xhr.readyState !== XMLHttpRequest.DONE)
                xhr.abort()
        }

        function hide() {
            editing = false
            detach()
        }

        function save(enable) {
            if (!editing || !available || !access.canChangeSettings || pending)
                return
            if (access.checkOwner && !access.checkOwner())
                return
            if (enable && (offRecoveryOnly || (choiceState !== "pending" && choiceState !== "off")))
                return
            const expected = enable ? (unconfirmed && requestedOn && expectedChoice ? expectedChoice : choiceState) : ""
            if (enable && expected !== "pending" && expected !== "off")
                return
            const owner = session
            const targetEngine = engine
            requestedOn = enable
            conflict = false
            expectedChoice = expected
            allowed = false
            keepOff = true
            unconfirmed = true
            const xhr = access.makeRequest()
            request = xhr
            webTimeout.restart()
            xhr.onreadystatechange = function() {
                if (xhr !== request || xhr.readyState !== XMLHttpRequest.DONE)
                    return
                detach()
                if (xhr.status === 409) {
                    access.staleSession()
                    return
                }
                if (enable && xhr.status === 412) {
                    conflict = true
                    return
                }
                let result = null
                if (xhr.status === 200) {
                    try { result = JSON.parse(xhr.responseText) } catch (e) { /* keep disabled */ }
                }
                if (owner !== session || targetEngine !== engine)
                    return
                const keys = result && typeof result === "object" && !Array.isArray(result) ? Object.keys(result) : []
                const confirmed = enable
                    ? (keys.length === 2 && result.enabled === true && result.webEngine === targetEngine)
                    : (keys.length === 1 && result.enabled === false)
                if (confirmed) {
                    choiceState = enable ? "on" : "off"
                    allowed = enable
                    keepOff = !enable
                    unconfirmed = false
                    conflict = false
                    expectedChoice = ""
                    editing = false
                }
            }
            try {
                xhr.open("POST", "http://127.0.0.1:47831/v1/web")
                xhr.setRequestHeader("Content-Type", "application/json")
                const payload = enable
                    ? {session: owner, enabled: true, webEngine: targetEngine, expected: expected}
                    : {session: owner, enabled: false}
                xhr.send(JSON.stringify(payload))
            } catch (e) {
                detach()
            }
        }

        Component.onDestruction: detach()
        Timer {
            id: webTimeout
            interval: 5000
            onTriggered: webPanel.detach()
        }
        Text {
            anchors.left: parent.left
            anchors.right: webBack.left
            anchors.rightMargin: access.gap
            height: access.buttonHeight
            verticalAlignment: Text.AlignVCenter
            text: "Web search"
            textFormat: Text.PlainText
            elide: Text.ElideRight
            font.pixelSize: Math.round(access.em * 1.27)
            font.weight: Font.DemiBold
        }
        KeyButton {
            id: webBack
            objectName: "webBack"
            pressScope: access.readScope
            anchors.right: parent.right
            width: Math.round(access.em * 4.4)
            height: access.buttonHeight
            text: "Back"
            enabled: !webPanel.pending
            onClicked: webPanel.hide()
        }
        Text {
            id: webLead
            objectName: "webLead"
            y: webBack.height + access.gap
            width: parent.width
            text: webPanel.disclosure
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            font.pixelSize: access.wide ? Math.round(access.em * 0.94) : access.em
            font.weight: Font.DemiBold
        }
        Flickable {
            id: webDetailsScroll
            objectName: "webDetailsScroll"
            y: webLead.y + webLead.height + access.gap
            width: parent.width
            readonly property real reserved: access.gap + access.buttonHeight
                + (webError.visible ? access.gap + webError.implicitHeight : 0)
            height: Math.min(webDetails.height, Math.max(0, webPanel.height - y - reserved))
            contentWidth: width
            contentHeight: webDetails.height
            interactive: contentHeight > height
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            clip: true
            Text {
                id: webDetails
                objectName: "webDetails"
                width: webDetailsScroll.width
                text: "Exa replaces DuckDuckGo with no fallback. InkBot contacts Exa only when the AI requests a search, sending your IP address, any date filter and AI-chosen terms, which can include private details. No result page is opened. Web can also change OpenRouter routes and prices.\n\n"
                      + (webPanel.needsChoice
                         ? "Choosing saves your preference across supported chats, providers and restarts, then returns to your draft without sending. Does not change document access."
                         : "Applies to all supported chats and providers on this tablet, including after restart. Does not change document access.")
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                font.pixelSize: Math.round(access.em * (access.wide ? 0.9 : 0.95))
            }
        }
        Item {
            id: webActions
            y: webDetailsScroll.y + webDetailsScroll.height + access.gap
            width: parent.width
            height: access.buttonHeight
            KeyButton {
                objectName: "webToggle"
                pressScope: access.readScope
                visible: webPanel.showToggle
                x: 0
                width: webPanel.showKeepOff ? Math.floor((parent.width - access.gap) / 2) : parent.width
                height: access.buttonHeight
                text: webPanel.pending ? "Saving…" :
                      webPanel.unconfirmed ? (webPanel.requestedOn ? "Retry turning on" : "Retry saving Off") :
                      webPanel.allowed ? "Turn off" : "Use Exa"
                enabled: access.canChangeSettings && webPanel.available && !webPanel.pending
                selected: true
                onClicked: webPanel.save(webPanel.unconfirmed ? webPanel.requestedOn : webPanel.choiceState !== "on")
            }
            KeyButton {
                objectName: "webKeepOff"
                pressScope: access.readScope
                visible: webPanel.showKeepOff
                anchors.right: parent.right
                width: webPanel.showToggle ? parent.width - Math.floor((parent.width - access.gap) / 2) - access.gap : parent.width
                height: access.buttonHeight
                text: webPanel.needsChoice ? "Keep Web off" : webPanel.unconfirmed ? "Save Off instead" : "Save Off"
                enabled: access.canChangeSettings && webPanel.available && !webPanel.pending
                selected: !webPanel.showToggle
                onClicked: webPanel.save(false)
            }
        }
        Text {
            id: webError
            objectName: "webError"
            visible: (webPanel.unconfirmed || webPanel.mismatch) && !webPanel.pending
            y: webActions.y + webActions.height + access.gap
            width: parent.width
            text: webPanel.warning
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            font.pixelSize: access.wide ? Math.round(access.em * 0.92) : access.em
            font.weight: Font.DemiBold
        }
    }

    // Edit the language separately. Back must leave the draft (including
    // its caret, handwriting and any one-question grants) untouched.
    property bool choosing: false
    property bool translating: false
    property string subject
    signal addPrompt(string action, string language)
    onChoosingChanged: translating = false
    function quickKey(event) {
        if (event.key === Qt.Key_Escape && !event.isAutoRepeat)
            quickBack.clicked()
        else if (language.editor && !(event.modifiers & Qt.ControlModifier))
            language.editor.hardwareKey(event)
    }

    Item {
        visible: access.choosing
        anchors.fill: parent
        Text {
            height: access.buttonHeight
            verticalAlignment: Text.AlignVCenter
            text: access.translating ? "Translate into" : "Quick actions"
            font.pixelSize: Math.round(access.em * 1.27)
            font.weight: Font.DemiBold
        }
        KeyButton {
            id: quickBack
            objectName: "quickBack"
            anchors.right: parent.right
            width: Math.round(access.em * 4.4)
            height: access.buttonHeight
            text: "Back"
            onClicked: {
                if (access.translating)
                    access.translating = false
                else
                    access.choosing = false
            }
        }
        Column {
            id: instructions
            width: access.wide ? parent.width - language.width - 2 * access.gap : parent.width
            y: access.buttonHeight + 2 * access.gap
            spacing: 2 * access.gap
            Text {
                width: parent.width
                text: "For " + access.subject
                font.pixelSize: Math.round(access.em * 1.1)
                font.weight: Font.DemiBold
                wrapMode: Text.WordWrap
            }
            Text {
                width: parent.width
                text: access.translating ? "Type a language or keep English. You can edit the prompt before sending." :
                      "Add a prompt above your draft. Text and ink stay in place. Nothing is sent until you choose Send."
                font.pixelSize: access.em
                wrapMode: Text.WordWrap
            }
        }
        Column {
            id: quickButtons
            width: language.width
            anchors.right: parent.right
            y: access.wide ? instructions.y : instructions.y + instructions.height + 2 * access.gap
            spacing: access.wide ? access.gap : 2 * access.gap
            Repeater {
                model: ["Summarize", "Translate", "Explain", "Proofread"]
                KeyButton {
                    required property string modelData
                    objectName: "quick" + modelData
                    visible: !access.translating
                    width: parent.width
                    height: Math.round(access.em * 3)
                    text: modelData === "Translate" ? "Translate…" : modelData
                    onClicked: {
                        if (modelData === "Translate")
                            access.translating = true
                        else
                            access.addPrompt(modelData, "")
                    }
                }
            }
        }
        KeyButton {
            objectName: "addTranslation"
            visible: access.translating
            width: language.width
            height: access.buttonHeight
            anchors.right: parent.right
            anchors.bottom: language.top
            anchors.bottomMargin: access.gap
            selected: true
            readonly property string target: language.editor ? language.editor.text.trim() : ""
            enabled: target.length <= 64 && !/[\x00-\x1f\x7f]/.test(target)
            text: !enabled ? "Use a shorter, single-line name" : target ? "Add to draft" : "Use English"
            onClicked: access.addPrompt("Translate", target || "English")
        }
        Loader {
            id: language
            objectName: "languageEditor"
            readonly property TextKeyboard editor: item as TextKeyboard
            active: access.translating
            width: access.wide ? Math.min(parent.width / 2, access.em * 36) : parent.width
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            sourceComponent: TextKeyboard {
                em: access.em
                placeholder: "Language, e.g. French"
            }
        }
    }

    component HistoryKey: KeyButton {
        height: access.buttonHeight
        enabled: access.canChangeSettings && !memory.pending
        pressScope: () => memory.scope()
    }

    // The active thread and unsaved pair are independent of the local browser.
    // A list or preview can never install a transcript or update its revision.
    Item {
        id: memory
        objectName: "historyPanel"
        anchors.fill: parent
        visible: editing
        property bool editing: false
        property string confirmation: ""
        property string session: ""
        property string document: ""
        property string revision: ""
        property string thread: ""
        property bool remember: false
        property string error: ""
        property var request: null
        property string action: ""
        property var unsaved: null
        property var unsavedPage: null
        property bool localOnly: false
        property bool appendRejected: false
        property string notice
        property var sent: null
        readonly property bool pending: request !== null
        readonly property bool available: !!session && !!document
        readonly property int limit: available && remember ? 40 : 10
        readonly property bool browsing: ["list", "documents", "pages", "preview"].includes(action)
        readonly property bool settings: !browser.query || browser.settings || !!confirmation || (pending && !browsing)

        function scope() {
            if (!ownsDocument())
                return ""
            return [access.readScope ? access.readScope() : "", session, document, thread, revision,
                    confirmation, browser.selected ? browser.selected.thread : "", width, height].join(":")
        }

        // A firmware document object can change its ID without notifying
        // bindings. Sample the live owner at both ends of every operation.
        function ownsDocument() {
            return !access.checkOwner || access.checkOwner()
        }

        function validId(value) {
            return typeof value === "string" && /^[0-9a-f]{32}$/.test(value)
        }

        function pageFields(number, id) {
            const fields = {}
            if (Number.isInteger(number) && number > 0 && number <= 10000000) {
                fields.page = number
                if (typeof id === "string" && /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(id)
                        && id !== "00000000-0000-0000-0000-000000000000")
                    fields.pageId = id
            }
            return fields
        }

        function detach() {
            deadline.stop()
            const xhr = request
            request = sent = null
            action = ""
            if (xhr && xhr.readyState !== XMLHttpRequest.DONE)
                xhr.abort()
        }

        function hide() {
            editing = false
            confirmation = notice = ""
            browser.reset()
            if (browsing || action === "load") {
                detach()
                if (!revision && !error)
                    session = document = ""
            } else if (pending && access.historyThreads && action !== "append") {
                // The server may have committed. A lost acknowledgement cannot
                // authorize replacing the drafts in a subsequently reopened panel.
                detach()
                appendRejected = false
                error = "Could not confirm the change. Reload to check the saved chat."
            }
        }

        function reset() {
            detach()
            hide()
            session = document = revision = thread = error = ""
            remember = localOnly = appendRejected = false
            unsaved = unsavedPage = null
        }

        function activate(owner, id, refresh) {
            if (owner !== session || id !== document) {
                reset()
                session = owner
                document = id
            }
            if (available && !error && !pending && (refresh || !revision))
                post("load")
        }

        function append(user, reply, page, pageId) {
            if (!ownsDocument())
                return
            // A retry is exactly this completed turn on its original source
            // page. Once another in-memory pair follows, never guess a replay.
            unsaved = unsavedPage = null
            if (!available || !remember || error || !revision) {
                localOnly = true
                return
            }
            const question = {role: "user", text: user.text}
            if (user.ink)
                question.ink = user.ink
            unsaved = [question, {role: "assistant", text: reply.text}]
            unsavedPage = pageFields(page, pageId)
            post("append")
        }

        function post(operation, query) {
            if (!available || pending || (!query && operation !== "load" && !revision) || !ownsDocument())
                return
            const body = {action: operation, session: session, id: document}
            if (access.historyThreads)
                body.threads = true
            if (query) {
                if (!editing || !body.threads)
                    return
                Object.assign(body, query)
            } else if (operation !== "load") {
                body.revision = revision
                if (body.threads)
                    body.thread = thread
                if (operation === "resume" || operation === "delete") {
                    if (!browser.canChange || (error && (operation === "resume" || browser.selected.thread === thread)))
                        return
                    body.thread = browser.selected.thread
                }
                if (operation === "append") {
                    body.messages = unsaved
                    if (body.threads)
                        Object.assign(body, unsavedPage)
                }
            }
            const xhr = access.makeRequest()
            sent = body
            action = operation
            request = xhr
            confirmation = ""
            deadline.restart()
            xhr.onreadystatechange = function() {
                if (xhr === request && xhr.readyState === XMLHttpRequest.DONE)
                    finish(xhr.status, xhr.responseText)
            }
            try {
                xhr.open("POST", "http://127.0.0.1:47831/v1/history")
                xhr.setRequestHeader("Content-Type", "application/json")
                xhr.send(JSON.stringify(body))
            } catch (e) {
                finish(0, "")
            }
        }

        // Do not render local metadata, even if a malformed bridge returns it.
        function rows(messages) {
            if (!Array.isArray(messages) || messages.length > 40 || messages.length % 2)
                return null
            const clean = []
            for (let i = 0; i < messages.length; i++) {
                const m = messages[i]
                if (!m || m.role !== (i % 2 ? "assistant" : "user") || typeof m.text !== "string"
                        || m.text.length > (i % 2 ? 32768 : 4096) || (!m.text.trim() && !m.ink))
                    return null
                const entry = {role: m.role, text: m.text}
                if (m.ink) {
                    const lines = m.ink.strokes
                    if (i % 2 || m.ink.width !== 1440 || m.ink.height !== 720 || !Array.isArray(lines)
                            || !lines.length || lines.length > 1024)
                        return null
                    let count = 0
                    for (const line of lines) {
                        if (!Array.isArray(line) || !line.length || (count += line.length) > 16384)
                            return null
                        for (const p of line) {
                            if (!Array.isArray(p) || p.length !== 2 || !p.every(Number.isInteger)
                                    || p[0] < 0 || p[0] > 1440 || p[1] < 0 || p[1] > 720)
                                return null
                        }
                    }
                    entry.ink = {width: 1440, height: 720, strokes: lines}
                }
                clean.push(entry)
            }
            return clean
        }

        function validResult(body, result, loaded) {
            if (!result || typeof result.remember !== "boolean" || !validId(result.revision))
                return false
            const op = body.action
            if (op === "load" || op === "resume") {
                if (!loaded || (!result.remember && loaded.length))
                    return false
            } else if (result.remember !== (op === "clear" ? remember : op !== "disable")) {
                return false
            }
            if (!body.threads)
                return true
            const id = result.thread
            if (id !== "" && !validId(id))
                return false
            if (op === "load")
                return !!id === !!loaded.length
            if (op === "resume")
                return id === body.thread && !!loaded.length
            if (op === "append")
                return !!id && (!thread || id === thread)
            return id === (op === "delete" && body.thread !== thread ? thread : "")
        }

        function finish(status, text) {
            const body = sent, operation = action, read = browsing
            detach()
            if (!body || body.session !== session || body.id !== document || !!body.threads !== access.historyThreads || !ownsDocument())
                return
            if (status === 409) {
                access.staleSession()
                return
            }
            let result = null
            if (status === 200) {
                try { result = JSON.parse(text) } catch (e) { /* invalid local response */ }
            }
            if (read) {
                if (editing)
                    browser.finish(body, result, status)
                return
            }
            if (status === 507 && (operation === "new" || operation === "resume")) {
                // A refused switch hasn't changed this conversation. Keep its
                // revision usable: the user can delete another chat for space.
                browser.reset()
                notice = "History limit reached. The chat and drafts in this panel haven’t changed. Try freeing space or deleting an older saved chat."
                return
            }
            const loaded = result && (operation === "load" || operation === "resume") ? rows(result.messages) : null
            if (!validResult(body, result, loaded) || (body.revision && body.revision !== revision)) {
                if (status === 410 || status === 403) {
                    revision = ""
                    unsaved = unsavedPage = null
                }
                // Unlike a lost acknowledgement, a definite rejection leaves
                // the original revision valid for an explicitly confirmed New.
                appendRejected = !!body.threads && operation === "append" && status === 507
                error = status === 410 ? "History changed. Reload the saved chat before changing it." :
                        appendRejected ? "History limit reached. Keep a copy of unsaved replies. Free space and retry, or go back and start a new chat." :
                        status === 507 ? "History limit reached. Keep a copy of unsaved replies before trying again." :
                        operation === "append" ? "Could not save this reply. Check free space and the bridge, then retry." :
                        operation === "load" ? "Could not load this chat. Check the bridge and try again." :
                        "Could not confirm the change. Reload to check the saved chat."
                browser.reset()
                return
            }
            const replace = operation === "load" && (revision !== result.revision || !!error)
            if (replace && localOnly && access.historyThreads && !error) {
                error = "History changed. Reloading will replace unsaved replies."
                return
            }
            remember = result.remember
            revision = result.revision
            thread = result.thread || ""
            if (operation === "delete" && (unsaved || appendRejected)) {
                // Deleting a different chat can free space for the pending pair.
                // Its active ID did not change; only the collection revision did.
                browser.reset()
                return
            }
            error = ""
            appendRejected = false
            unsaved = unsavedPage = null
            if (replace || operation === "resume" || operation === "new")
                localOnly = false
            if (replace)
                access.historyLoaded(loaded)
            else if (operation === "resume")
                access.historyResumed(loaded)
            else if (operation === "new")
                access.historyErased(true)
            hide()
        }

        function show(clear, settingsOnly = false) {
            if (!available || pending || editing || !ownsDocument())
                return
            editing = true
            if (!access.historyThreads) {
                confirmation = clear ? (error ? "local" : "clear") : ""
            } else if (clear) {
                confirmation = !remember || (error && !appendRejected) ? "local" : "new"
                if (!access.hasDraft && !localOnly && !error && (remember || !access.hasMessages))
                    confirm()
            } else if (!error && !settingsOnly) {
                browser.current()
            }
        }

        function confirm() {
            if (!editing || !available || !confirmation || pending || !ownsDocument())
                return
            const op = confirmation
            if (op === "delete" && (!browser.canChange || (error && browser.selected.thread === thread)))
                return
            // Never replay erased context after a lost acknowledgement. New
            // and Continue, in contrast, only replace drafts *after* success.
            if (["clear", "disable", "local"].includes(op) || (op === "delete" && browser.selected.thread === thread)) {
                unsaved = unsavedPage = null
                localOnly = appendRejected = false
                access.historyErased(op === "clear" || op === "local")
            }
            if (op === "local")
                hide()
            else
                post(op)
        }

        function back() {
            if (!ownsDocument())
                return
            if (browsing) {
                detach()
                if (!browser.selected)
                    hide()
                else
                    browser.closePreview()
            } else if (!pending) {
                if (["load", "disable", "delete", "resume"].includes(confirmation))
                    confirmation = ""
                else if (browser.settings)
                    browser.settings = false
                else if (browser.selected)
                    browser.closePreview()
                else if (browser.picker)
                    browser.current()
                else
                    hide()
            }
        }

        Component.onDestruction: detach()
        Timer {
            id: deadline
            interval: 5000
            onTriggered: if (memory.pending) memory.finish(0, "")
        }
        Item {
            id: heading
            width: parent.width
            height: access.buttonHeight
            Text {
                anchors.left: parent.left
                anchors.right: options.visible ? options.left : goBack.left
                anchors.rightMargin: access.gap
                height: parent.height
                text: browser.selected && !memory.settings ? "Saved chat" : "Chat history"
                elide: Text.ElideRight
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: Math.round(access.em * 1.22)
                font.weight: Font.DemiBold
            }
            HistoryKey {
                id: options
                objectName: "historySettings"
                visible: !memory.settings && !browser.selected && !memory.error
                anchors.right: goBack.left
                anchors.rightMargin: access.gap
                width: access.em * 5.5
                text: "Settings"
                onClicked: browser.settings = true
            }
            HistoryKey {
                id: goBack
                objectName: "historyBack"
                visible: !memory.confirmation
                anchors.right: parent.right
                width: access.em * 4.5
                enabled: !memory.pending || memory.browsing
                text: "Back"
                onClicked: memory.back()
            }
        }

        Item {
            id: browser
            visible: !memory.settings
            anchors.fill: parent
            anchors.topMargin: heading.height + access.gap
            property bool settings: false
            property var query: null
            property string caption
            property var items: []
            property bool more: false
            property bool partial: false
            property string problem
            property var selected: null
            property var preview: []
            readonly property string view: query && query.view || ""
            readonly property bool picker: !!query && query.action !== "list"
            readonly property int offset: query && query.offset || 0
            readonly property bool canChange: access.historyThreads && memory.remember && !!selected
                && selected.current && selected.revision === memory.revision && !!preview.length
            readonly property bool canDelete: canChange && (!memory.error || selected.thread !== memory.thread)

            function closePreview() {
                selected = null
                preview = []
                // Let Transcript's queued reflow finish before its Loader
                // invalidates the context, even on a same-frame dismissal.
                if (previewLoader.active)
                    Qt.callLater(previewLoader.release)
            }

            function reset() {
                closePreview()
                query = null
                items = []
                caption = problem = ""
                more = partial = settings = false
            }

            function browse(fields, label) {
                if (!memory.editing || memory.pending)
                    return
                reset()
                memory.notice = ""
                query = fields
                caption = label
                memory.post(fields.action, fields)
            }

            function current() {
                browse({action: "list", view: "current"}, access.pageTitle || "Current document")
            }

            function byPage(number, id) {
                const fields = memory.pageFields(number, id)
                browse(Object.assign({action: "list", view: "page", page: 0}, fields),
                       fields.page ? "Page " + number + (fields.pageId ? " · selected" : " · when sent") : "Page unknown")
            }

            function choose(entry) {
                if (!query || memory.pending || !visible)
                    return
                if (query.action === "documents") {
                    if (entry.current)
                        current()
                    else
                        browse({action: "list", view: "document", document: entry.document}, entry.title)
                } else if (query.action === "pages") {
                    byPage(entry.page, "")
                } else {
                    selected = entry
                    memory.post("preview", {document: entry.document, thread: entry.thread, revision: entry.revision})
                }
            }

            function pageLabel(page) {
                return page ? "Page " + page : "Page unknown"
            }

            function sourceTitle(row) {
                // The explicit chooser may have disambiguated identical names
                // using other local folders; the single-source reply has not.
                return view === "document" ? caption : row.title
            }

            function lastPage(page) {
                return page ? "Last: p. " + page : "Page unknown"
            }

            function dateLabel(stamp) {
                return stamp ? "Saved " + Qt.formatDateTime(new Date(stamp), "yyyy-MM-dd  HH:mm") : "Date unknown"
            }

            function validRow(row) {
                if (!row || !Number.isSafeInteger(row.updated) || row.updated < 0 || row.updated > 8640000000000000)
                    return false
                if (query.action !== "documents" && (!Number.isInteger(row.page) || row.page < 0 || row.page > 10000000))
                    return false
                if (query.action !== "pages" && (!memory.validId(row.document) || typeof row.current !== "boolean"
                        || typeof row.title !== "string" || row.title.length > 4096))
                    return false
                if (picker)
                    return Number.isInteger(row.count) && row.count > 0 && row.count <= 32
                return memory.validId(row.thread) && memory.validId(row.revision) && typeof row.active === "boolean"
                    && typeof row.preview === "string" && row.preview.length <= 4096
                    && (view === "all" || (view === "document" ? row.document === query.document && !row.current : row.current))
            }

            function finish(body, result, status) {
                if (body.action === "preview") {
                    const rows = result && memory.rows(result.messages)
                    if (rows && rows.length && selected && result.current === selected.current
                            && result.document === body.document && result.thread === body.thread && result.revision === body.revision) {
                        preview = rows
                        sourceDetails.forceLayout()
                        previewLoader.active = true
                        return
                    }
                    closePreview()
                } else if (result && Array.isArray(result.items) && result.items.length <= 16
                           && typeof result.more === "boolean" && (!result.more || result.items.length === 16)
                           && typeof result.partial === "boolean" && result.items.every(row => validRow(row))) {
                    items = result.items
                    more = result.more
                    partial = result.partial
                    historyList.positionViewAtBeginning()
                    return
                }
                items = []
                more = partial = false
                problem = status === 410 ? "Saved chats changed. Refresh the list." : "Could not read saved chats. Check the local bridge."
            }

            Column {
                id: filters
                width: parent.width
                visible: !browser.selected
                spacing: access.gap
                Row {
                    width: parent.width
                    spacing: access.gap
                    HistoryKey {
                        objectName: "historyAll"
                        width: (parent.width - 2 * access.gap) * 0.31
                        text: "All chats"
                        selected: browser.view === "all"
                        onClicked: browser.browse({action: "list", view: "all"}, access.assistant + " · this profile")
                    }
                    HistoryKey {
                        objectName: "historyDocument"
                        width: (parent.width - 2 * access.gap) * 0.39
                        text: "By document"
                        selected: ["current", "document"].includes(browser.view) || !!browser.query && browser.query.action === "documents"
                        onClicked: browser.current()
                    }
                    HistoryKey {
                        objectName: "historyPage"
                        width: (parent.width - 2 * access.gap) * 0.30
                        text: "By page"
                        selected: browser.view === "page" || !!browser.query && browser.query.action === "pages"
                        onClicked: browser.byPage(access.pageNumber, access.pageId)
                    }
                }
                Item {
                    width: parent.width
                    height: access.buttonHeight
                    Text {
                        anchors.left: parent.left
                        anchors.right: chooseBook.visible ? chooseBook.left : choosePage.visible ? choosePage.left : parent.right
                        anchors.rightMargin: access.gap
                        height: parent.height
                        verticalAlignment: Text.AlignVCenter
                        text: browser.caption
                        textFormat: Text.PlainText
                        elide: Text.ElideMiddle
                        maximumLineCount: 1
                        font.pixelSize: access.em
                        font.weight: Font.DemiBold
                    }
                    HistoryKey {
                        id: chooseBook
                        objectName: "historyChooseDocument"
                        visible: ["current", "document"].includes(browser.view)
                        anchors.right: parent.right
                        width: access.em * 9.5
                        text: "Choose document"
                        onClicked: browser.browse({action: "documents"}, "Choose a document · " + access.assistant)
                    }
                    HistoryKey {
                        id: choosePage
                        objectName: "historyChoosePage"
                        visible: browser.view === "page"
                        anchors.right: parent.right
                        width: access.em * 7.5
                        text: "Choose page"
                        onClicked: browser.browse({action: "pages"}, "Page number when sent · this document")
                    }
                }
            }
            ListView {
                id: historyList
                objectName: "historyList"
                visible: !browser.selected
                anchors.fill: parent
                anchors.topMargin: filters.height + access.gap
                anchors.bottomMargin: paging.height + access.gap
                model: browser.items
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                flickDeceleration: 6500
                maximumFlickVelocity: access.em * 45
                pixelAligned: true
                delegate: Rectangle {
                    id: record
                    required property var modelData
                    objectName: "historyRow"
                    width: historyList.width
                    height: Math.round(access.em * 4.8)
                    color: hit.pressed ? "#dddddd" : "white"
                    readonly property string text: modelData.preview || modelData.title || browser.pageLabel(modelData.page)
                    readonly property string source: modelData.count ? modelData.count + (modelData.count === 1 ? " chat" : " chats")
                        + (modelData.current ? " · Current document" : "") : browser.lastPage(modelData.page) + " · " + browser.sourceTitle(modelData)
                    readonly property string subtitle: source + " · " + browser.dateLabel(modelData.updated)
                    readonly property bool active: !!modelData.current && !!modelData.active && memory.thread === modelData.thread
                    Rectangle { width: parent.width; height: 1; color: "#888888" }
                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width
                        spacing: Math.round(access.em * 0.1)
                        Text {
                            width: parent.width
                            text: (record.active ? "Active · " : "") + record.text
                            font.pixelSize: access.em
                            font.weight: Font.DemiBold
                            textFormat: Text.PlainText
                            elide: record.modelData.count ? Text.ElideMiddle : Text.ElideRight
                            maximumLineCount: 1
                        }
                        Text {
                            width: parent.width
                            text: record.source
                            font.pixelSize: Math.round(access.em * 0.93)
                            textFormat: Text.PlainText
                            maximumLineCount: 1
                            elide: Text.ElideMiddle
                        }
                        Text {
                            text: browser.dateLabel(record.modelData.updated)
                            color: "#444444"
                            font.pixelSize: Math.round(access.em * 0.86)
                        }
                    }
                    MouseArea {
                        id: hit
                        anchors.fill: parent
                        enabled: access.canChangeSettings && !memory.pending
                        property string initial
                        onVisibleChanged: if (!visible) initial = ""
                        onEnabledChanged: if (!enabled) initial = ""
                        onPressed: initial = memory.scope()
                        onCanceled: initial = ""
                        onClicked: if (visible && enabled && initial === memory.scope()) browser.choose(record.modelData)
                    }
                }
                Column {
                    anchors.centerIn: parent
                    width: parent.width
                    spacing: access.gap
                    visible: !historyList.count
                    Text {
                        objectName: "historyEmpty"
                        width: parent.width
                        text: memory.pending ? "Reading local history…" : browser.problem ||
                              (!memory.remember && ["current", "page"].includes(browser.view) ? "History is off for this document. See Settings." :
                               browser.view === "page" ? "No saved chats for this page." : "No saved chats here.")
                        font.pixelSize: access.em
                        wrapMode: Text.WordWrap
                        horizontalAlignment: Text.AlignHCenter
                    }
                    HistoryKey {
                        objectName: "historyRefresh"
                        visible: !!browser.problem
                        width: parent.width
                        text: "Refresh"
                        onClicked: browser.browse(browser.query, browser.caption)
                    }
                }
            }
            Column {
                id: paging
                width: parent.width
                visible: !browser.selected
                anchors.bottom: parent.bottom
                spacing: access.gap
                Text {
                    objectName: "historyPartial"
                    width: parent.width
                    visible: browser.partial
                    text: "Some saved chats are unavailable."
                    font.pixelSize: Math.round(access.em * 0.87)
                }
                Row {
                    visible: browser.more || browser.offset > 0
                    width: parent.width
                    spacing: access.gap
                    HistoryKey {
                        objectName: "historyPrevious"
                        width: (parent.width - access.gap) / 2
                        enabled: access.canChangeSettings && browser.offset > 0
                        text: "Previous"
                        onClicked: browser.browse(Object.assign({}, browser.query, {offset: browser.offset - 16}), browser.caption)
                    }
                    HistoryKey {
                        objectName: "historyNext"
                        width: (parent.width - access.gap) / 2
                        enabled: access.canChangeSettings && browser.more
                        text: "Next"
                        onClicked: browser.browse(Object.assign({}, browser.query, {offset: browser.offset + browser.items.length}), browser.caption)
                    }
                }
            }
            Item {
                anchors.fill: parent
                visible: !!browser.selected
                Column {
                    id: sourceDetails
                    width: parent.width
                    spacing: access.gap
                    Text {
                        width: parent.width
                        text: browser.selected ? browser.sourceTitle(browser.selected) : ""
                        font.pixelSize: access.em
                        font.weight: Font.DemiBold
                        textFormat: Text.PlainText
                        maximumLineCount: 1
                        elide: Text.ElideMiddle
                    }
                    Text {
                        width: parent.width
                        text: browser.selected ? browser.lastPage(browser.selected.page) + " · " + browser.dateLabel(browser.selected.updated) : ""
                        font.pixelSize: Math.round(access.em * 0.9)
                        wrapMode: Text.Wrap
                    }
                    Text {
                        objectName: "historyReadOnly"
                        width: parent.width
                        visible: !!text
                        text: memory.pending ? "Reading local history…" : !browser.selected ? "" :
                              !browser.selected.current ? "Read only. Open the original document to continue." :
                              !browser.canChange ? "Read only. Reopen InkBot to refresh this document’s history." :
                              memory.error ? "Retry the unsaved reply before switching chats." : ""
                        font.pixelSize: access.em
                        wrapMode: Text.WordWrap
                        font.weight: Font.DemiBold
                    }
                }
                Loader {
                    id: previewLoader
                    anchors.fill: parent
                    anchors.topMargin: sourceDetails.height + access.gap
                    anchors.bottomMargin: detailActions.visible ? access.buttonHeight + access.gap : 0
                    active: false
                    function release() {
                        if (!browser.preview.length)
                            active = false
                    }
                    sourceComponent: Transcript {
                        objectName: "historyPreview"
                        em: access.em
                        assistant: access.assistant
                        messages: browser.preview
                    }
                }
                Row {
                    id: detailActions
                    anchors.bottom: parent.bottom
                    visible: browser.canDelete
                    width: parent.width
                    spacing: access.gap
                    HistoryKey {
                        objectName: "historyDelete"
                        width: (parent.width - access.gap) / 2
                        text: "Delete…"
                        onClicked: memory.confirmation = "delete"
                    }
                    HistoryKey {
                        objectName: "historyContinue"
                        visible: !memory.error
                        width: (parent.width - access.gap) / 2
                        text: "Continue"
                        selected: true
                        onClicked: {
                            if (access.hasDraft || memory.localOnly)
                                memory.confirmation = "resume"
                            else
                                memory.post("resume")
                        }
                    }
                }
            }
        }

        // Keep confirmation controls pinned even in the shortest Bottom dock.
        Flickable {
            id: details
            visible: memory.settings
            anchors.fill: parent
            anchors.topMargin: heading.height + 2 * access.gap
            anchors.bottomMargin: access.buttonHeight + 2 * access.gap
            contentWidth: width
            contentHeight: detailText.height
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            clip: true
            onVisibleChanged: contentY = 0
            Column {
                id: detailText
                width: parent.width
                spacing: access.gap
                Text {
                    width: parent.width
                    text: "This document · " + access.assistant
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    font.pixelSize: access.em
                    font.weight: Font.DemiBold
                }
                Text {
                    width: parent.width
                    visible: access.historyThreads && !!text
                    text: access.pageTitle
                    maximumLineCount: 1
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    font.pixelSize: access.em
                }
                Text {
                    objectName: "historyStatus"
                    width: parent.width
                    text: memory.pending ? "Updating history…" :
                          memory.confirmation === "local" ? "Clear this panel, including unsaved replies and drafts? No saved chat will be deleted." :
                          memory.confirmation === "clear" ? "Clear this chat, including any saved copy and unsent drafts? This can’t be undone." :
                          memory.confirmation === "new" ? "Start a new chat? Drafts and unsaved replies in this panel will be lost. Saved chats stay on this tablet." :
                          memory.confirmation === "resume" ? "Continue this saved chat? Drafts and unsaved replies in this panel will be lost. Nothing will be sent." :
                          memory.confirmation === "delete" ? "Delete this chat from the tablet? This can’t be undone. Unsent text and ink will stay in this panel."
                              + (memory.localOnly && browser.selected && browser.selected.thread === memory.thread ? " Unsaved replies will be lost." : "") :
                          memory.confirmation === "disable" ? (access.historyThreads ? "Turn off saving and delete ALL chats for this document and profile? This can’t be undone. Unsent drafts will stay in this panel." :
                              "Turn off saving and delete this chat from the tablet? Unsent drafts will stay in this panel.") :
                          memory.confirmation === "load" ? "Replace the chat in this panel with the saved copy? Unsaved replies will be lost." :
                          memory.notice || memory.error || (memory.remember ? "History is saved on this tablet, not encrypted." :
                              "History is off. Turning it on saves only future questions and replies.")
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    font.pixelSize: access.em
                    onTextChanged: details.contentY = 0
                }
                HistoryKey {
                    objectName: "historyReload"
                    width: parent.width
                    visible: access.historyThreads && !memory.confirmation && !memory.pending && !!memory.error && !!memory.unsaved
                    text: "Reload saved chat"
                    onClicked: memory.confirmation = "load"
                }
                Text {
                    width: parent.width
                    visible: !!memory.confirmation && !!browser.selected
                    text: browser.selected ? browser.lastPage(browser.selected.page) + " · " + browser.dateLabel(browser.selected.updated)
                          + "\n" + browser.selected.preview : ""
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    font.pixelSize: Math.round(access.em * 0.92)
                    font.weight: Font.DemiBold
                }
                Text {
                    width: parent.width
                    visible: !memory.confirmation && !memory.pending
                    text: "History is separate for each document and provider profile. Each chat keeps up to 20 questions with sketches and replies. "
                          + (access.historyThreads ? "Saved chats include dates and source pages. " : "")
                          + "No drafts or page images are saved.\n\nNormal chat includes up to five recent exchanges, even with saving off. "
                          + "If available, “Review saved content” sends no earlier messages."
                    wrapMode: Text.WordWrap
                    font.pixelSize: Math.round(access.em * 0.91)
                }
            }
        }
        Row {
            visible: memory.settings && !memory.pending
            width: parent.width
            anchors.bottom: parent.bottom
            spacing: access.gap
            HistoryKey {
                objectName: "historyToggle"
                visible: !memory.confirmation && !memory.error
                width: manage.visible ? (parent.width - access.gap) / 2 : parent.width
                text: memory.remember ? "Turn off & delete…" : "Turn on"
                onClicked: {
                    if (memory.remember)
                        memory.confirmation = "disable"
                    else
                        memory.post("enable")
                }
            }
            HistoryKey {
                objectName: "historyRetry"
                visible: !memory.confirmation && !!memory.error
                width: manage.visible ? (parent.width - access.gap) / 2 : parent.width
                text: memory.unsaved ? "Retry save" : "Reload saved chat"
                onClicked: {
                    if (memory.unsaved)
                        memory.post("append")
                    else if (access.hasMessages)
                        memory.confirmation = "load"
                    else
                        memory.post("load")
                }
            }
            HistoryKey {
                id: manage
                objectName: "historyManage"
                visible: access.historyThreads && !memory.confirmation && (!!memory.notice || memory.appendRejected || (!!memory.error && !!memory.unsaved))
                width: (parent.width - access.gap) / 2
                text: "Saved chats"
                onClicked: browser.current()
            }
            HistoryKey {
                objectName: "historyCancel"
                visible: !!memory.confirmation
                width: (parent.width - access.gap) / 2
                text: "Cancel"
                onClicked: memory.back()
            }
            HistoryKey {
                objectName: "historyConfirm"
                visible: !!memory.confirmation
                width: (parent.width - access.gap) / 2
                text: memory.confirmation === "clear" ? "Clear chat" :
                      memory.confirmation === "new" ? "New chat" :
                      memory.confirmation === "resume" ? "Continue" :
                      memory.confirmation === "delete" ? "Delete chat" :
                      memory.confirmation === "local" ? "Clear panel only" :
                      memory.confirmation === "disable" ? "Turn off & delete" : "Reload chat"
                selected: true
                onClicked: memory.confirm()
            }
        }
    }
}
