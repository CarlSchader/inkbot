import QtQuick 2.15

Item {
    id: thread
    property int em: 20
    property var messages: []
    property string partial: ""
    property string assistant: "InkBot"
    property string heading: "Start a conversation"
    property string hint
    readonly property int inset: Math.round(em * 0.52)
    clip: true

    // Follow a live answer until the reader scrolls away. Scrolling back to
    // the bottom opts back in. A non-streamed long reply opens at line one.
    property bool following: true
    property bool pending: false
    property bool sawPartial: false
    function revealLatest() {
        if (!visible || !following || list.moving)
            return
        stack.forceLayout()
        const last = bubbles.itemAt(bubbles.count - 1)
        if (!last)
            return
        const bottom = Math.max(0, list.contentHeight - list.height)
        list.contentY = sawPartial ? bottom : Math.min(last.y, bottom)
    }
    onMessagesChanged: {
        const live = !!messages.length && !!messages[messages.length - 1].pending
        if (live || !pending) {
            list.cancelFlick()
            following = true
            sawPartial = false
        }
        pending = live
        Qt.callLater(revealLatest)
    }
    onPartialChanged: {
        if (pending && partial)
            sawPartial = true
    }
    onVisibleChanged: if (visible) Qt.callLater(revealLatest)

    Column {
        anchors.centerIn: parent
        visible: !thread.messages.length && height <= thread.height
        width: parent.width * 0.93
        spacing: thread.inset
        Text {
            width: parent.width
            visible: thread.height > thread.em * 9
            text: thread.heading
            textFormat: Text.PlainText
            font.pixelSize: Math.round(thread.em * 1.21)
            font.weight: Font.DemiBold
            horizontalAlignment: Text.AlignHCenter
        }
        Text {
            width: parent.width
            text: thread.height > thread.em * 9 ? "Type, write with your pen, or combine both.\n" + thread.hint : thread.hint
            textFormat: Text.PlainText
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            font.pixelSize: Math.round(thread.em * 0.88)
            lineHeight: 1.12
            color: "#555555"
        }
    }

    Flickable {
        id: list
        objectName: "transcript"
        anchors.fill: parent
        contentWidth: width
        contentHeight: stack.height
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        flickDeceleration: 6500
        maximumFlickVelocity: thread.em * 45
        pixelAligned: true
        onMovementStarted: thread.following = false
        onMovementEnded: thread.following = atYEnd
        onContentHeightChanged: if (thread.pending && thread.following) Qt.callLater(thread.revealLatest)
        onHeightChanged: if (thread.pending && thread.following) Qt.callLater(thread.revealLatest)
        Column {
            id: stack
            width: list.width - thread.inset
            spacing: thread.inset
            Repeater {
                id: bubbles
                model: thread.messages
                delegate: Rectangle {
                    id: bubble
                    required property var modelData
                    readonly property bool mine: modelData.role === "user"
                    readonly property bool live: !!modelData.pending
                    readonly property bool hasInk: !!modelData.ink
                    readonly property bool hasSources: !mine && !!modelData.sources && modelData.sources.length > 0
                    readonly property real padding: thread.inset * 1.3
                    x: mine ? stack.width - width : 0
                    width: Math.min(stack.width * 0.93,
                                    Math.max(thread.em * 5.5, body.implicitWidth + padding * 2,
                                             speaker.implicitWidth + padding * 2,
                                             live || hasSources ? stack.width : hasInk ? stack.width * 0.78 : 0))
                    height: contents.height + padding * 1.6
                    color: mine ? "#e4e4e4" : "white"
                    radius: thread.em * 0.6
                    border.color: mine ? "#e4e4e4" : "#888888"
                    border.width: Math.max(1, Math.round(thread.em * 0.05))

                    Column {
                        id: contents
                        x: bubble.padding
                        y: bubble.padding * 0.8
                        width: parent.width - 2 * bubble.padding
                        spacing: thread.em * 0.22
                        Text {
                            id: speaker
                            objectName: bubble.mine ? "userLabel" : "assistantLabel"
                            text: bubble.mine ? (bubble.modelData.includedView ? "YOU  ·  VIEW" : "YOU") : thread.assistant.toUpperCase()
                            textFormat: Text.PlainText
                            color: "#444444"
                            font.weight: Font.DemiBold
                            font.letterSpacing: thread.em * 0.06
                            font.pixelSize: Math.round(thread.em * 0.72)
                        }
                        Text {
                            id: body
                            objectName: bubble.live ? "liveReply" : bubble.mine ? "userMessage" : "assistantMessage"
                            width: parent.width
                            text: bubble.live ? thread.partial || "…" : bubble.modelData.text || ""
                            textFormat: Text.PlainText
                            visible: text.length > 0
                            wrapMode: Text.Wrap
                            font.pixelSize: thread.em
                            lineHeight: 1.08
                        }
                        Text {
                            objectName: bubble.hasSources ? "sourceLabels" : ""
                            visible: bubble.hasSources
                            width: parent.width
                            topPadding: thread.inset
                            text: bubble.hasSources ? "Sources\n" + bubble.modelData.sources.join("\n") : ""
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.pixelSize: Math.round(thread.em * 0.78)
                            color: "#444444"
                        }
                        Loader {
                            active: bubble.hasInk
                            visible: active
                            width: parent.width
                            height: width / 2
                            sourceComponent: InkPad { preview: bubble.modelData.ink }
                        }
                    }
                }
            }
        }
    }
    Rectangle {
        anchors.right: parent.right
        width: Math.max(2, Math.round(thread.em * 0.16))
        height: Math.max(thread.em, list.visibleArea.heightRatio * list.height)
        y: (list.height - height) * list.contentY / Math.max(1, list.contentHeight - list.height)
        visible: list.contentHeight > list.height
        color: "#444444"
        radius: width / 2
    }
}
