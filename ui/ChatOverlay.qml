import QtQuick 2.15

Item {
    id: chat
    objectName: "chatOverlay"
    anchors.fill: parent

    property bool opened: false
    property string mode: "type"
    property alias draft: keyboard.text
    property var messages: []
    property string errorText: ""
    property bool attachView: false
    property bool confirmClear: false
    property bool preparing: false
    property var request: null
    property int attempt: 0
    // A conversation, including its unsent draft, belongs to one bridge instance.
    property string provider: ""
    property string session: ""
    property string bridgeState: "offline"
    property var healthRequest: null
    property bool reviewDraft: false
    property bool showUsage: false
    property bool documentsAvailable: false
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
    readonly property bool busy: preparing || request !== null
    readonly property bool reviewingView: opened && preparing && !!pageContext.viewPreview
    readonly property bool composing: !reviewingView && !access.editing
    readonly property bool hasText: draft.trim().length > 0
    readonly property bool hasInk: ink.pointCount > 0
    readonly property bool tooLong: utf8Length(draft) > 4096
    readonly property bool canSend: opened && composing && !busy && !checking && !changed && !ink.writing && !tooLong && (hasText || hasInk)
    // Reserve room for provider, permissions and a multi-line error in landscape.
    readonly property int em: Math.max(11, Math.round(Math.min(chatPanel.width / 25.5, height / 36)))
    readonly property int gap: Math.round(em * 0.55)
    readonly property int buttonHeight: Math.round(em * 2.25)

    function utf8Length(text) {
        let bytes = 0
        for (let i = 0; i < text.length; i++) {
            const c = text.charCodeAt(i)
            bytes += c < 128 ? 1 : c < 2048 ? 2 : c >= 0xd800 && c <= 0xdfff ? 2 : 3
        }
        return bytes
    }

    function newChat() {
        if (busy || ink.writing)
            return
        confirmClear = false
        pageContext.cancel()
        messages = []
        errorText = ""
        attachView = false
        keyboard.reset()
        ink.clear()
        mode = "type"
        provider = ""
        session = ""
        documentsAvailable = false
        access.resetGrants()
        bridgeState = "offline"
        reviewDraft = false
        showUsage = false
        if (opened)
            checkHealth()
    }

    function createRequest() {
        return new XMLHttpRequest()
    }

    function cancelHealth() {
        healthTimeout.stop()
        const xhr = healthRequest
        healthRequest = null
        if (xhr && xhr.readyState !== XMLHttpRequest.DONE)
            xhr.abort()
    }

    // Check on open and on each explicit submit, never in the background.
    // Session validation on POST also covers a restart during page review.
    function checkHealth() {
        cancelHealth()
        const xhr = createRequest()
        healthRequest = xhr
        healthTimeout.start()
        xhr.onreadystatechange = function() {
            if (xhr !== healthRequest || xhr.readyState !== XMLHttpRequest.DONE)
                return
            let info = null
            if (xhr.status === 200) {
                try { info = JSON.parse(xhr.responseText) } catch (error) { /* unavailable */ }
            }
            finishHealth(info)
        }
        try {
            xhr.open("GET", "http://127.0.0.1:47831/health")
            xhr.send()
        } catch (error) {
            finishHealth(null)
        }
    }

    function finishHealth(info) {
        cancelHealth()
        if (changed)
            return // Only New chat can release a stale conversation.
        if (!info || info.ok !== true
                || typeof info.provider !== "string" || !Object.keys(providers).includes(info.provider)
                || info.demo !== (info.provider === "demo")
                || typeof info.session !== "string" || !/^[0-9a-f]{32}$/.test(info.session)) {
            bridgeState = "offline"
            documentsAvailable = false
            access.resetGrants()
            reviewDraft = false
            if (preparing)
                fail("Cannot verify the InkBot bridge. Check that it is running, then retry.")
            return
        }
        if (session && (provider !== info.provider || session !== info.session)) {
            bridgeChanged()
            return
        }
        const wasOffline = bridgeState === "offline"
        const hadDocuments = documentsAvailable
        provider = info.provider
        session = info.session
        bridgeState = "ready"
        documentsAvailable = !info.demo && info.documents === true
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
            prepareMessage()
    }

    function bridgeChanged() {
        bridgeState = "changed"
        documentsAvailable = false
        confirmClear = false
        attachView = false
        showUsage = false
        reviewDraft = false
        fail("InkBot changed. Reopen the panel and start a new chat.")
    }

    function fail(message) {
        access.resetGrants()
        timeout.stop()
        cancelHealth()
        attempt++
        pageContext.cancel()
        const pendingRequest = request
        request = null
        preparing = false
        if (pendingRequest) {
            if (!changed)
                bridgeState = "offline"
            pendingRequest.abort()
        }
        errorText = message
    }

    function disarmView() {
        const hadView = attachView
        access.resetGrants()
        attachView = false
        if (preparing)
            fail(hadView ? "View changed. Nothing sent. Select Attach view again to include it." :
                           "Message canceled. Nothing sent.")
        else
            pageContext.cancel()
    }

    function send() {
        if (!canSend)
            return
        confirmClear = false
        errorText = ""
        reviewDraft = false
        preparing = true
        checkHealth()
    }

    function prepareMessage() {
        const current = ++attempt
        const includeView = attachView
        const grants = documentsAvailable && access.textEnabled ?
                       {library: access.library, images: access.images} : null
        const user = {role: "user", text: draft}
        if (hasInk)
            user.ink = ink.snapshot()
        timeout.restart()
        try {
            pageContext.prepare(includeView, function(fields, error) {
                if (current !== attempt || !preparing)
                    return
                if (error || (includeView && (!fields || !fields.pageImage))) {
                    fail(error || "Could not attach this view. Try again or deselect Attach view.")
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
                if (fields && fields.context)
                    body.context = fields.context
                if (fields && fields.documents)
                    body.documents = fields.documents
                else if (access.expanded) {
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
        // Consume the grant even on an HTTP error. Retry is a new question.
        access.resetGrants()
        const usingDocuments = !!body.documents
        // Preview time is separate from the bridge request's timeout.
        timeout.restart()
        const xhr = createRequest()
        request = xhr
        preparing = false
        xhr.onreadystatechange = function() {
            if (xhr !== request || current !== attempt || xhr.readyState !== XMLHttpRequest.DONE)
                return
            timeout.stop()
            request = null
            if (xhr.status === 409) {
                bridgeChanged()
                return
            }
            if (xhr.status === 0) {
                bridgeState = "offline"
                documentsAvailable = false
            }
            let result = null
            try {
                result = JSON.parse(xhr.responseText)
            } catch (error) { /* A stopped bridge has no response body. */ }
            if (xhr.status === 429 && provider === "chatgpt") {
                showUsage = true
                // The bridge also includes the URL for non-UI clients.
                if (result && typeof result.error === "string" && result.error.startsWith("ChatGPT usage limit reached.")) {
                    errorText = "ChatGPT usage limit reached."
                    return
                }
            }
            if (xhr.status !== 200 || !result || typeof result.reply !== "string" || !result.reply.trim()) {
                errorText = result && typeof result.error === "string" ? result.error :
                    xhr.status === 0 ? "Cannot reach the InkBot bridge. Start it, then retry." :
                                       "Invalid response from the InkBot bridge. Please retry."
                return
            }
            if (includeView)
                user.includedView = true
            const reply = {role: "assistant", text: result.reply}
            if (usingDocuments && Array.isArray(result.sources)) {
                reply.sources = result.sources.slice(0, 6)
                    .filter(label => typeof label === "string" && label.trim())
                    .map(label => Array.from(label).slice(0, 180).join("").replace(/\s+/g, " "))
            }
            messages = messages.concat([user, reply]).slice(-10)
            keyboard.reset()
            ink.clear()
            attachView = false
            mode = "read"
        }
        try {
            xhr.open("POST", "http://127.0.0.1:47831/v1/chat")
            xhr.setRequestHeader("Content-Type", "application/json")
            xhr.send(JSON.stringify(body))
        } catch (error) {
            fail("Could not send to the local bridge. Please retry.")
        }
    }

    onOpenedChanged: {
        confirmClear = false
        if (opened) {
            forceActiveFocus()
            checkHealth()
        } else {
            focus = false
            cancelHealth()
            disarmView()
        }
    }
    onVisibleChanged: if (!visible) opened = false
    onDraftChanged: if (!busy) errorText = ""
    Keys.onPressed: function(event) {
        if (!opened)
            return
        event.accepted = true
        if (access.editing) {
            if (event.key === Qt.Key_Escape)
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
                 && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter))
            send()
        else if (!busy && !changed && mode === "type")
            keyboard.hardwareKey(event)
    }
    Component.onDestruction: {
        attempt++
        cancelHealth()
        if (request)
            request.abort()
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
        sceneView: chat.parent && chat.parent.rmSceneView ? chat.parent.rmSceneView : null
        // Only the desktop preview and tests opt into native Qt captures.
        allowQtGrab: !!chat.parent && chat.parent.rmAllowQtGrab === true
        panel: chatPanel
        active: chat.opened
        onDocumentKeyChanged: chat.disarmView()
        onPageTextChanged: {
            if (access.expanded && chat.preparing)
                chat.fail("Page changed. Check document access before retrying.")
            else
                access.resetGrants()
        }
    }

    KeyButton {
        objectName: "chatTab"
        visible: !chat.opened
        anchors.right: parent.right
        anchors.rightMargin: chat.gap
        y: Math.round(parent.height * 0.17)
        width: Math.round(chat.em * 5.8)
        height: chat.buttonHeight
        text: chat.busy ? "InkBot…" : "InkBot"
        selected: true
        onClicked: chat.opened = true
    }

    Rectangle {
        id: chatPanel
        objectName: "chatPanel"
        visible: chat.opened
        anchors.right: parent.right
        height: parent.height
        width: Math.round(Math.min(parent.width * 0.77, parent.height * 1.04,
                                    Math.max(352, parent.width * (parent.width > parent.height ? 0.46 :
                                                                  parent.width < 1050 ? 0.66 : 0.56))))
        color: "white"
        readonly property real margin: Math.round(chat.em * 0.7)
        readonly property real innerWidth: width - margin * 2

        // Only the column consumes events. The exposed notebook remains live.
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
            width: Math.max(1, Math.round(chat.em * 0.09))
            height: parent.height
            color: "black"
        }

        DocumentAccess {
            id: access
            anchors.fill: parent
            anchors.margins: chatPanel.margin
            visible: editing
            em: chat.em
            assistant: chat.assistant
            hasDocument: !!pageContext.documentId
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
            width: chatPanel.innerWidth
            height: chat.buttonHeight * 2 + chat.gap
            Text {
                objectName: "chatTitle"
                anchors.left: parent.left
                anchors.right: newButton.left
                anchors.rightMargin: chat.gap
                height: chat.buttonHeight
                verticalAlignment: Text.AlignVCenter
                text: "InkBot"
                font.pixelSize: Math.round(chat.em * 1.45)
                font.weight: Font.DemiBold
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: chat.em
            }
            KeyButton {
                id: newButton
                objectName: "newChat"
                anchors.right: closeButton.left
                anchors.rightMargin: chat.gap
                width: Math.round(chat.em * 5.8)
                height: chat.buttonHeight
                enabled: !chat.busy && !ink.writing
                selected: chat.confirmClear
                text: chat.confirmClear ? "Clear?" : "New chat"
                onClicked: {
                    if (chat.confirmClear)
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
                width: parent.width - viewButton.width - chat.gap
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
            KeyButton {
                id: viewButton
                objectName: "attachView"
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                width: Math.round(chat.em * 7)
                height: chat.buttonHeight
                text: chat.attachView ? "Remove view" :
                      pageContext.rendererSupported ? "Attach view" : "View\nunavailable"
                selected: chat.attachView
                enabled: !chat.busy && !chat.changed && (pageContext.canCapture || chat.attachView)
                onClicked: chat.attachView = !chat.attachView
            }
        }
        Rectangle {
            id: divider
            visible: chat.composing
            x: chatPanel.margin
            y: header.y + header.height + chat.gap
            width: chatPanel.innerWidth
            height: Math.max(1, Math.round(chat.em * 0.05))
            color: "#888888"
        }
        Item {
            id: providerRow
            visible: chat.composing
            x: chatPanel.margin
            y: divider.y + divider.height + chat.gap
            width: chatPanel.innerWidth
            height: usageButton.height + (usageUrl.visible ? chat.gap + usageUrl.height : 0)
            Text {
                objectName: "providerStatus"
                width: parent.width - (usageButton.visible ? usageButton.width + chat.gap : 0)
                height: usageButton.height
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: Math.round(chat.em * 0.92)
                font.weight: Font.DemiBold
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: Math.round(chat.em * 0.7)
                textFormat: Text.PlainText
                text: chat.changed ? "Previous chat: " + chat.assistant :
                      chat.checking && !chat.preparing ? "Checking InkBot…" :
                      chat.bridgeState === "offline" || !chat.provider ? "InkBot bridge unavailable" :
                      chat.providers[chat.provider].status
            }
            KeyButton {
                id: usageButton
                objectName: "manageUsage"
                visible: chat.provider === "chatgpt" && !chat.changed
                anchors.right: parent.right
                width: Math.round(chat.em * 7.5)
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
            visible: chat.composing && chat.documentsAvailable
            x: chatPanel.margin
            y: providerRow.y + providerRow.height + chat.gap
            width: chatPanel.innerWidth
            height: chat.buttonHeight
            KeyButton {
                id: accessButton
                objectName: "documentAccess"
                text: "Document access"
                width: Math.round(chat.em * 9.5)
                height: parent.height
                enabled: !chat.busy && !chat.checking && !ink.writing
                selected: access.expanded
                onClicked: access.editing = true
            }
            Text {
                objectName: "documentAccessSummary"
                anchors.left: accessButton.right
                anchors.leftMargin: chat.gap
                anchors.right: parent.right
                height: parent.height
                text: access.summary
                textFormat: Text.PlainText
                verticalAlignment: Text.AlignVCenter
                wrapMode: Text.WordWrap
                font.pixelSize: Math.round(chat.em * 0.78)
                font.weight: access.expanded ? Font.DemiBold : Font.Normal
            }
        }
        Transcript {
            visible: chat.composing
            x: chatPanel.margin
            y: accessBar.y + (accessBar.visible ? accessBar.height + chat.gap : 0)
            width: chatPanel.innerWidth
            height: Math.max(0, status.y - y - chat.gap)
            em: chat.em
            messages: chat.messages
            assistant: chat.assistant
            heading: chat.provider === "demo" ? "Try the offline demo" :
                     chat.provider ? "Chat with " + chat.assistant : "Start a conversation"
            hint: chat.documentsAvailable ?
                      "Choose Document access to control saved text, library search and scanned or handwritten pages." :
                      "The title, page and position are sent when available. " +
                      (pageContext.rendererSupported ? "Attach view includes a picture of the exposed page for one message." :
                                                       "Page images are unavailable here. Use Ink to share a sketch.")
        }
        Text {
            id: status
            objectName: "chatError"
            x: chatPanel.margin
            width: chatPanel.innerWidth
            y: actions.y - (text.length ? height + chat.gap : 0)
            font.pixelSize: Math.round(chat.em * 0.84)
            font.weight: Font.DemiBold
            wrapMode: Text.Wrap
            maximumLineCount: 3
            elide: Text.ElideRight
            visible: chat.composing && text.length > 0
            textFormat: Text.PlainText
            text: chat.changed ? chat.errorText :
                  chat.tooLong ? "Shorten your message to 4,096 UTF-8 bytes." :
                  chat.preparing ? (chat.checking ? "Checking InkBot…" : "Preparing message…") :
                  chat.busy ? "Waiting for " + chat.assistant + "…" :
                  chat.reviewDraft && (chat.hasText || chat.hasInk) ?
                      (chat.attachView ? "Review your draft and attachment" : "Review your draft") +
                      " before sending to " + chat.assistant + "." :
                  chat.errorText ? chat.errorText + (chat.attachView ? "\nRetry captures the current view once." : "") :
                  ink.full ? "Ink pad full. Undo a stroke or send what’s here." : ""
        }
        Row {
            id: actions
            visible: chat.composing
            x: chatPanel.margin
            y: editorArea.y - height - (editorArea.height ? chat.gap : 0)
            height: chat.buttonHeight
            spacing: Math.round(chat.gap * 0.6)
            readonly property real unit: (chatPanel.innerWidth - spacing * 3) / 4
            KeyButton {
                objectName: "typeMode"
                width: actions.unit
                height: actions.height
                text: chat.hasText && chat.mode !== "type" ? "Type +" : "Type"
                selected: chat.mode === "type"
                onClicked: { chat.mode = "type"; chat.forceActiveFocus() }
            }
            KeyButton {
                objectName: "inkMode"
                width: actions.unit
                height: actions.height
                text: chat.hasInk && chat.mode !== "ink" ? "Ink +" : "Ink"
                selected: chat.mode === "ink"
                onClicked: chat.mode = "ink"
            }
            KeyButton {
                objectName: "readMode"
                width: actions.unit
                height: actions.height
                text: "Read"
                selected: chat.mode === "read"
                onClicked: chat.mode = "read"
            }
            KeyButton {
                objectName: "send"
                width: actions.unit
                height: actions.height
                text: chat.busy ? "Sending" : chat.errorText && !chat.changed ? "Retry" :
                      chat.attachView && !pageContext.allowQtGrab ? "Review" : "Send"
                enabled: chat.canSend
                selected: true
                onClicked: chat.send()
            }
        }
        Item {
            id: editorArea
            visible: chat.composing
            x: chatPanel.margin
            y: parent.height - chatPanel.margin - height
            width: chatPanel.innerWidth
            height: chat.mode === "type" ? keyboard.height : chat.mode === "ink" ? ink.height + chat.buttonHeight + chat.gap : 0
            enabled: !chat.busy && !chat.changed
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
                KeyButton {
                    objectName: "undoInk"
                    anchors.right: clearButton.left
                    anchors.rightMargin: chat.gap
                    width: Math.round(chat.em * 4.5)
                    height: chat.buttonHeight
                    text: "Undo"
                    enabled: chat.hasInk && !ink.writing
                    onClicked: ink.undo()
                }
                KeyButton {
                    id: clearButton
                    objectName: "clearInk"
                    anchors.right: parent.right
                    width: Math.round(chat.em * 4.5)
                    height: chat.buttonHeight
                    text: "Clear"
                    enabled: chat.hasInk && !ink.writing
                    onClicked: ink.clear()
                }
                InkPad {
                    id: ink
                    objectName: "inkSurface"
                    anchors.bottom: parent.bottom
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: Math.min(parent.width, chat.em * 24)
                    onPointCountChanged: if (!chat.busy) chat.errorText = ""
                }
            }
        }
    }
}
