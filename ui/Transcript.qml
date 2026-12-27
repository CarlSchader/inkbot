import QtQuick 2.15

Item {
    id: thread
    property int em: 20
    property var messages: []
    property string assistant: "InkBot"
    property string heading: "Start a conversation"
    property string hint
    readonly property int inset: Math.round(em * 0.52)
    clip: true

    // Start a long answer at its first line, rather than dropping the reader
    // on the last screenful. Do this only for a new message, not on scroll.
    function revealLatest() {
        stack.forceLayout()
        const last = bubbles.itemAt(bubbles.count - 1)
        if (!last)
            return
        list.cancelFlick()
        list.contentY = Math.max(0, Math.min(last.y, list.contentHeight - list.height))
    }
    property bool revealOnOpen: false
    onMessagesChanged: {
        revealOnOpen = !visible
        if (visible)
            Qt.callLater(revealLatest)
    }
    onVisibleChanged: {
        if (visible && revealOnOpen) {
            revealOnOpen = false
            Qt.callLater(revealLatest)
        }
    }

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
                    readonly property bool hasInk: !!modelData.ink
                    readonly property bool hasSources: !mine && !!modelData.sources && modelData.sources.length > 0
                    readonly property real padding: thread.inset * 1.3
                    x: mine ? stack.width - width : 0
                    width: Math.min(stack.width * 0.93,
                                    Math.max(thread.em * 5.5, body.implicitWidth + padding * 2,
                                             speaker.implicitWidth + padding * 2,
                                             hasSources ? stack.width : hasInk ? stack.width * 0.78 : 0))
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
                            width: parent.width
                            text: bubble.modelData.text || ""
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
