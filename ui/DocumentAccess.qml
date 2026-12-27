import QtQuick 2.15

// Settings for the next request. Only the user's decision to disable saved
// text survives a turn; neither wider permission is stored in chat history.
Item {
    id: access
    property int em: 20
    property string assistant
    property bool hasDocument: false
    property bool editing: false
    property bool textEnabled: true
    property bool library: false
    property bool images: false
    readonly property bool expanded: library || images
    readonly property int gap: Math.round(em * 0.5)
    readonly property int buttonHeight: Math.round(em * 2.25)
    readonly property string summary: !textEnabled ? "Off · no saved files" :
        library && images ? "Library text + one page image" :
        library ? "Library text · this question" :
        images ? "This document + one page image" :
        hasDocument ? "This document’s text on request" : "Current file unavailable"

    function resetGrants() {
        library = false
        images = false
        editing = false
    }

    onTextEnabledChanged: if (!textEnabled) {
        library = false
        images = false
    }
    // Never silently widen a previous image grant to the whole library.
    onLibraryChanged: images = false

    Text {
        height: access.buttonHeight
        verticalAlignment: Text.AlignVCenter
        text: "Document access"
        font.pixelSize: Math.round(access.em * 1.27)
        font.weight: Font.DemiBold
    }
    KeyButton {
        id: done
        objectName: "accessDone"
        anchors.right: parent.right
        width: Math.round(access.em * 4.4)
        height: access.buttonHeight
        text: "Done"
        selected: true
        onClicked: access.editing = false
    }
    Flickable {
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
                width: parent.width
                height: access.buttonHeight
                text: access.textEnabled ? "Saved text: On" : "Saved text: Off"
                selected: access.textEnabled
                onClicked: access.textEnabled = !access.textEnabled
            }
            Text {
                width: parent.width
                text: "Include the library path and let the model request text from this saved document, including other pages. Off blocks all file access."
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
                objectName: "searchLibrary"
                width: parent.width
                height: access.buttonHeight
                text: access.library ? "Search library: On" : "Search library: Off"
                selected: access.library
                enabled: access.textEnabled
                onClicked: access.library = !access.library
            }
            Text {
                width: parent.width
                text: "Let the model search other saved documents and receive matching names, folder paths and text excerpts."
                font.pixelSize: Math.round(access.em * 0.9)
                wrapMode: Text.WordWrap
            }
            KeyButton {
                objectName: "savedImages"
                width: parent.width
                height: access.buttonHeight
                text: access.images ? "Saved images: On" : "Saved images: Off"
                selected: access.images
                enabled: access.textEnabled && (access.hasDocument || access.library)
                onClicked: access.images = !access.images
            }
            Text {
                width: parent.width
                text: (access.library ? "Share images of one page from this document or a library match." :
                                        "Share images of one page from this document.") +
                      " Includes scans or handwriting. No preview. Separate from Attach view."
                font.pixelSize: Math.round(access.em * 0.9)
                wrapMode: Text.WordWrap
            }
        }
    }
}
