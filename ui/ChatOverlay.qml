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
    readonly property bool busy: preparing || request !== null
    readonly property bool reviewingView: opened && preparing && !!pageContext.viewPreview
    readonly property bool hasText: draft.trim().length > 0
    readonly property bool hasInk: ink.pointCount > 0
    readonly property bool tooLong: utf8Length(draft) > 4096
    readonly property bool canSend: opened && !busy && !ink.writing && !tooLong && (hasText || hasInk)
    readonly property int em: Math.max(11, Math.round(Math.min(chatPanel.width / 25.5, height / 30)))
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
    }

    function fail(message) {
        timeout.stop()
        attempt++
        pageContext.cancel()
        const pendingRequest = request
        request = null
        preparing = false
        if (pendingRequest)
            pendingRequest.abort()
        errorText = message
    }

    function disarmView() {
        attachView = false
        if (preparing)
            fail("View changed. Nothing sent. Select Attach view again to include it.")
        else
            pageContext.cancel()
    }

    function send() {
        if (!canSend)
            return
        confirmClear = false
        errorText = ""
        const current = ++attempt
        const includeView = attachView
        const user = {role: "user", text: draft}
        if (hasInk)
            user.ink = ink.snapshot()
        preparing = true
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
                const body = {messages: history.concat([user])}
                if (fields && fields.context)
                    body.context = fields.context
                if (includeView)
                    body.pageImage = fields.pageImage
                post(current, body, user, includeView)
            })
        } catch (error) {
            fail("Could not prepare the message. Check the current page and retry.")
        }
    }

    function post(current, body, user, includeView) {
        // Preview time is separate from the bridge request's timeout.
        timeout.restart()
        const xhr = new XMLHttpRequest()
        request = xhr
        preparing = false
        xhr.onreadystatechange = function() {
            if (current !== attempt || xhr.readyState !== XMLHttpRequest.DONE)
                return
            timeout.stop()
            request = null
            let result = null
            try {
                result = JSON.parse(xhr.responseText)
            } catch (error) { /* A stopped bridge has no response body. */ }
            if (xhr.status !== 200 || !result || typeof result.reply !== "string" || !result.reply.trim()) {
                errorText = result && typeof result.error === "string" ? result.error :
                    xhr.status === 0 ? "Cannot reach the InkBot bridge. Start it, then retry." :
                                       "Invalid response from the InkBot bridge. Please retry."
                return
            }
            if (includeView)
                user.includedView = true
            messages = messages.concat([user, {role: "assistant", text: result.reply}]).slice(-10)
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
        if (opened)
            forceActiveFocus()
        else {
            focus = false
            disarmView()
        }
    }
    onVisibleChanged: if (!visible) opened = false
    onDraftChanged: if (!busy) errorText = ""
    Keys.onPressed: function(event) {
        if (!opened)
            return
        event.accepted = true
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
        else if (!busy && mode === "type")
            keyboard.hardwareKey(event)
    }
    Component.onDestruction: {
        attempt++
        if (request)
            request.abort()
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
                      "Check for private information before sending this image with your message."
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
            visible: !chat.reviewingView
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
                enabled: !chat.busy && (pageContext.canCapture || chat.attachView)
                onClicked: chat.attachView = !chat.attachView
            }
        }
        Rectangle {
            id: divider
            visible: !chat.reviewingView
            x: chatPanel.margin
            y: header.y + header.height + chat.gap
            width: chatPanel.innerWidth
            height: Math.max(1, Math.round(chat.em * 0.05))
            color: "#888888"
        }
        Transcript {
            visible: !chat.reviewingView
            x: chatPanel.margin
            y: divider.y + divider.height + chat.gap
            width: chatPanel.innerWidth
            height: Math.max(0, status.y - y - chat.gap)
            em: chat.em
            messages: chat.messages
            hint: "The title, page and position are sent when available. " +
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
            visible: !chat.reviewingView && text.length > 0
            textFormat: Text.PlainText
            text: chat.tooLong ? "Shorten your message to 4,096 UTF-8 bytes." :
                  chat.preparing ? "Preparing message…" : chat.busy ? "Waiting for Claude…" :
                  chat.errorText ? chat.errorText + (chat.attachView ? "\nRetry captures the current view once." : "") :
                  ink.full ? "Ink pad full. Undo a stroke or send what’s here." : ""
        }
        Row {
            id: actions
            visible: !chat.reviewingView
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
                text: chat.busy ? "Sending" : chat.errorText ? "Retry" :
                      chat.attachView && !pageContext.allowQtGrab ? "Review" : "Send"
                enabled: chat.canSend
                selected: true
                onClicked: chat.send()
            }
        }
        Item {
            id: editorArea
            visible: !chat.reviewingView
            x: chatPanel.margin
            y: parent.height - chatPanel.margin - height
            width: chatPanel.innerWidth
            height: chat.mode === "type" ? keyboard.height : chat.mode === "ink" ? ink.height + chat.buttonHeight + chat.gap : 0
            enabled: !chat.busy
            TextKeyboard {
                id: keyboard
                visible: chat.mode === "type"
                width: parent.width
                em: chat.em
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
                    width: Math.min(parent.width, chat.height * 0.82)
                    onPointCountChanged: if (!chat.busy) chat.errorText = ""
                }
            }
        }
    }
}
