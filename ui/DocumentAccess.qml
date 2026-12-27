import QtQuick 2.15

// Settings for the next request. Only the user's decision to disable saved
// text survives a turn; neither wider permission is stored in chat history.
Item {
    id: access
    property int em: 20
    property string assistant
    property bool hasDocument: false
    property bool hasMessages: false
    property var makeRequest
    readonly property alias history: memory
    readonly property alias web: webPanel
    property bool canChangeWeb: false
    signal historyLoaded(var messages)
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
    readonly property bool expanded: library || images || selectionImages
    readonly property int gap: Math.round(em * 0.5)
    readonly property int buttonHeight: Math.round(em * 2.25)
    readonly property string summary: !textEnabled ? "Saved text off" :
        selectionOnly ? (!hasSelection ? "Circle again" : selectionImages ? "Box + image · once" : "Box · text only") :
        library && images ? "Library + image · once" :
        library ? "Library text · once" :
        images ? "Document + image · once" :
        hasDocument ? "This document’s text" : "File unavailable"

    // A held grant belongs to the scope shown on press, even if a second
    // gesture changes that scope and changes it back before release.
    property int grantRevision: 0
    property var readScope: null

    function resetGrants() {
        ++grantRevision
        library = false
        images = false
        selectionImages = false
        editing = false
        choosing = false
    }

    onEditingChanged: ++grantRevision
    onImagesChanged: ++grantRevision
    onSelectionImagesChanged: ++grantRevision
    onSelectionOnlyChanged: ++grantRevision
    onTextEnabledChanged: {
        ++grantRevision
        if (!textEnabled) {
            library = false
            images = false
            selectionImages = false
        }
    }
    onHasSelectionChanged: {
        ++grantRevision
        if (!hasSelection) selectionImages = false
    }
    onLibraryChanged: {
        ++grantRevision
        images = false // A wider scope always needs a fresh image grant.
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
        text: "Done"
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
                width: parent.width
                text: "Questions go to " + access.assistant + ". The title, page and position are included when available."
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
                onClicked: access.textEnabled = !access.textEnabled
            }
            Text {
                width: parent.width
                text: access.selectionOnly ?
                      "Include the library path and allow access only to the box on this saved page. No other pages, library search or attached view. Turning this off clears the box." :
                      "Include the library path and let the model request text from this saved document, including other pages. Off blocks saved-document tools, not local chat history."
                font.pixelSize: Math.round(access.em * 0.9)
                wrapMode: Text.WordWrap
            }
            Text {
                topPadding: access.gap
                text: "THIS QUESTION ONLY"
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
                enabled: access.textEnabled && access.hasSelection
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
                enabled: access.textEnabled && !access.selectionOnly
                onClicked: access.library = !access.library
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
                enabled: access.textEnabled && !access.selectionOnly && (access.hasDocument || access.library)
                onClicked: access.images = !access.images
            }
            Text {
                visible: !access.selectionOnly
                width: parent.width
                text: (access.library ? "Share images of one page from this document or a library match." :
                                        "Share images of one page from this document.") +
                      " Includes scans or handwriting. No preview. Separate from Attach view."
                font.pixelSize: Math.round(access.em * 0.9)
                wrapMode: Text.WordWrap
            }
        }
    }

    // Web access is a bridge preference, not a one-question file grant.
    // A failed or interrupted save stays off here, even on the next health
    // check. Only a confirmed, deliberate Turn on may release that lock.
    Item {
        id: webPanel
        anchors.fill: parent
        visible: editing
        property bool editing: false
        property string session: ""
        property bool allowed: false
        property bool keepOff: false
        property bool unconfirmed: false
        property bool requestedOn: false
        onSessionChanged: ++access.grantRevision
        onEditingChanged: ++access.grantRevision
        onAllowedChanged: ++access.grantRevision
        property var request: null
        readonly property bool available: !!session
        readonly property bool pending: request !== null
        readonly property string disclosure: "Even local AI may send DuckDuckGo queries based on chat and notes. API calls can cost extra."
        readonly property string warning: requestedOn ?
            "Web is off here. Could not confirm turning it on. Try again or save Off." :
            "Web is off here. Could not confirm saving Off. Retry before restarting InkBot."

        function identify(info) {
            if (!info || info.demo || typeof info.webSearch !== "boolean") {
                hide()
                session = ""
                allowed = false
                return
            }
            session = info.session
            // A bridge can be off in memory after a disk error. A health
            // response cannot confirm that the preference was saved.
            if (!info.webSearch)
                keepOff = true
            allowed = info.webSearch && !keepOff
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
            if (!editing || !available || !access.canChangeWeb || pending)
                return
            requestedOn = enable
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
                let result = null
                if (xhr.status === 200) {
                    try { result = JSON.parse(xhr.responseText) } catch (e) { /* keep disabled */ }
                }
                if (result && Object.keys(result).length === 1 && result.enabled === enable) {
                    allowed = enable
                    keepOff = !enable
                    unconfirmed = false
                    editing = false
                }
            }
            try {
                xhr.open("POST", "http://127.0.0.1:47831/v1/web")
                xhr.setRequestHeader("Content-Type", "application/json")
                xhr.send(JSON.stringify({session: session, enabled: enable}))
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
            height: access.buttonHeight
            verticalAlignment: Text.AlignVCenter
            text: "Web search"
            font.pixelSize: Math.round(access.em * 1.27)
            font.weight: Font.DemiBold
        }
        KeyButton {
            id: webBack
            objectName: "webBack"
            anchors.right: parent.right
            width: Math.round(access.em * 4.4)
            height: access.buttonHeight
            text: "Back"
            enabled: !webPanel.pending
            onClicked: webPanel.hide()
        }
        Column {
            width: parent.width
            y: webBack.height + 2 * access.gap
            spacing: 2 * access.gap
            Text {
                width: parent.width
                text: webPanel.disclosure
                wrapMode: Text.WordWrap
                font.pixelSize: access.em
                font.weight: Font.DemiBold
            }
            Text {
                width: parent.width
                text: "InkBot contacts DuckDuckGo only when the AI requests a search. The AI chooses the search terms, which can include private details. No result page is opened."
                wrapMode: Text.WordWrap
                font.pixelSize: access.em
            }
            Text {
                width: parent.width
                text: "Applies to all supported chats on this tablet, including after restart. Does not change document access."
                wrapMode: Text.WordWrap
                font.pixelSize: access.em
            }
            KeyButton {
                objectName: "webToggle"
                pressScope: access.readScope
                width: parent.width
                height: access.buttonHeight
                text: webPanel.pending ? "Saving…" :
                      webPanel.unconfirmed ? (webPanel.requestedOn ? "Retry turning on" : "Retry saving Off") :
                      webPanel.allowed ? "Turn off" : "Turn on"
                enabled: access.canChangeWeb && webPanel.available
                selected: true
                onClicked: webPanel.save(webPanel.unconfirmed ? webPanel.requestedOn : !webPanel.allowed)
            }
            Text {
                objectName: "webError"
                visible: webPanel.unconfirmed && !webPanel.pending
                width: parent.width
                text: webPanel.warning
                wrapMode: Text.WordWrap
                font.pixelSize: access.em
                font.weight: Font.DemiBold
            }
            KeyButton {
                objectName: "webKeepOff"
                pressScope: access.readScope
                visible: webPanel.unconfirmed && webPanel.requestedOn && !webPanel.pending
                width: parent.width
                height: access.buttonHeight
                text: "Save Off instead"
                onClicked: webPanel.save(false)
            }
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
            width: parent.width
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
                text: access.translating ? "Type a language below or keep English. You can edit the prompt before sending." :
                      "Add a prompt above your draft. Text and ink stay in place. Nothing is sent until you choose Send."
                font.pixelSize: access.em
                wrapMode: Text.WordWrap
            }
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
            width: parent.width
            height: access.buttonHeight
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
            width: parent.width
            anchors.bottom: parent.bottom
            sourceComponent: TextKeyboard {
                em: access.em
                placeholder: "Language, e.g. French"
            }
        }
    }

    // History is a separate local permission. This client sees only a verified
    // session, the document UUID and completed, undecorated messages.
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
        property bool remember: false
        property string error: ""
        property var request: null
        property string action: ""
        property var unsaved: null
        readonly property bool pending: request !== null
        readonly property bool available: !!session && !!document
        readonly property int limit: available && remember ? 40 : 10

        function detach() {
            deadline.stop()
            const xhr = request
            request = null
            action = ""
            if (xhr && xhr.readyState !== XMLHttpRequest.DONE)
                xhr.abort()
        }

        function hide() {
            editing = false
            confirmation = ""
            if (action === "load") {
                detach()
                if (!revision && !error)
                    session = document = ""
            }
        }

        function reset() {
            detach()
            hide()
            session = document = revision = error = ""
            remember = false
            unsaved = null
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

        function append(user, reply) {
            // On failure keep the conversation usable in memory. An explicit
            // retry can replay one unsaved pair, never a guessed transcript.
            unsaved = null
            if (!available || !remember || error || !revision)
                return
            const question = {role: "user", text: user.text}
            if (user.ink)
                question.ink = user.ink
            unsaved = [question, {role: "assistant", text: reply.text}]
            post("append")
        }

        function post(operation) {
            if (!available || pending || (operation !== "load" && !revision))
                return
            const body = {action: operation, session: session, id: document}
            if (operation !== "load")
                body.revision = revision
            if (operation === "append")
                body.messages = unsaved
            const xhr = access.makeRequest()
            request = xhr
            action = operation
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

        function finish(status, text) {
            const operation = action
            detach()
            if (status === 409) {
                access.staleSession()
                return
            }
            let result = null
            if (status === 200) {
                try { result = JSON.parse(text) } catch (e) { /* invalid local response */ }
            }
            const loaded = result && operation === "load" ? rows(result.messages) : null
            const expected = operation === "clear" ? remember : operation !== "disable"
            if (!result || typeof result.remember !== "boolean" || typeof result.revision !== "string"
                    || !/^[0-9a-f]{32}$/.test(result.revision)
                    || (operation === "load" ? !loaded || (!result.remember && loaded.length) : result.remember !== expected)) {
                if (status === 410 || status === 403) {
                    revision = ""
                    unsaved = null
                }
                error = status === 410 ? "History changed. Reload the saved chat before changing it." :
                        status === 507 ? "History is full. Clear an older chat to make space." :
                        operation === "append" ? "Could not save this reply. Check free space and the bridge, then retry." :
                        operation === "load" ? "Could not load this chat. Check the bridge and try again." :
                        "Could not confirm the change. Reload to check the saved chat."
                return
            }
            const replace = operation === "load" && (revision !== result.revision || !!error)
            remember = result.remember
            revision = result.revision
            error = ""
            unsaved = null
            if (replace)
                access.historyLoaded(loaded)
            editing = false
        }

        function show(clear) {
            editing = true
            confirmation = clear ? (error ? "local" : "clear") : ""
        }

        function confirm() {
            if (!editing || !confirmation || pending)
                return
            // Never resend context the user asked us to erase, even when a
            // write acknowledgement is lost. A failure is not proof of deletion.
            if (confirmation !== "load") {
                unsaved = null
                access.historyErased(confirmation !== "disable")
            }
            if (confirmation === "local")
                hide()
            else
                post(confirmation)
        }

        function back() {
            if (pending)
                return
            if (confirmation === "load" || confirmation === "disable")
                confirmation = ""
            else
                hide()
        }

        Component.onDestruction: detach()
        Timer {
            id: deadline
            interval: 5000
            onTriggered: if (memory.pending) memory.finish(0, "")
        }
        Column {
            width: parent.width
            spacing: access.gap
            Item {
                width: parent.width
                height: access.buttonHeight
                Text {
                    height: parent.height
                    text: "Chat history"
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: Math.round(access.em * 1.27)
                    font.weight: Font.DemiBold
                }
                KeyButton {
                    objectName: "historyBack"
                    visible: !memory.confirmation
                    anchors.right: parent.right
                    width: Math.round(access.em * 4.5)
                    height: parent.height
                    enabled: !memory.pending
                    text: "Back"
                    onClicked: memory.back()
                }
            }
            Text {
                width: parent.width
                text: "This document · " + access.assistant
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                font.pixelSize: access.em
                font.weight: Font.DemiBold
            }
            Text {
                objectName: "historyStatus"
                width: parent.width
                text: memory.pending ? "Updating history…" :
                      memory.confirmation === "local" ? "History is unavailable. Clear this panel and its drafts only? This won’t delete any saved chat on the tablet." :
                      memory.confirmation === "clear" ? "Clear this chat, including any saved copy and unsent drafts? This can’t be undone." :
                      memory.confirmation === "disable" ? "Turn off saving and delete this chat from the tablet? Unsent drafts will stay in this panel." :
                      memory.confirmation === "load" ? "Replace the chat in this panel with the saved copy? Unsaved replies will be lost." :
                      memory.error || (memory.remember ? "Recent questions and replies are saved on this tablet, not encrypted." :
                          "History is off. Turning it on saves only future questions and replies.")
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                font.pixelSize: access.em
            }
            Text {
                width: parent.width
                visible: !memory.confirmation && !memory.pending
                text: "History is separate for each document and provider profile. It keeps up to 20 questions with sketches and replies. No drafts or page images are saved.\n\nYour next question includes up to five recent exchanges, even with saving off."
                wrapMode: Text.WordWrap
                font.pixelSize: Math.round(access.em * 0.91)
            }
            KeyButton {
                objectName: "historyToggle"
                visible: !memory.confirmation && !memory.error && !memory.pending
                width: parent.width
                height: access.buttonHeight
                text: memory.remember ? "Turn off & delete…" : "Turn on"
                onClicked: {
                    if (memory.remember)
                        memory.confirmation = "disable"
                    else
                        memory.post("enable")
                }
            }
            KeyButton {
                objectName: "historyRetry"
                visible: !memory.confirmation && !!memory.error && !memory.pending
                width: parent.width
                height: access.buttonHeight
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
        }
        Row {
            visible: !!memory.confirmation
            width: parent.width
            anchors.bottom: parent.bottom
            spacing: access.gap
            KeyButton {
                objectName: "historyCancel"
                width: (parent.width - access.gap) / 2
                height: access.buttonHeight
                text: "Cancel"
                onClicked: memory.back()
            }
            KeyButton {
                objectName: "historyConfirm"
                width: (parent.width - access.gap) / 2
                height: access.buttonHeight
                text: memory.confirmation === "clear" ? "Clear chat" :
                      memory.confirmation === "local" ? "Clear panel only" :
                      memory.confirmation === "disable" ? "Turn off & delete" : "Reload chat"
                selected: true
                onClicked: memory.confirm()
            }
        }
    }
}
