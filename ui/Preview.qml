// Desktop only: qml ui/Preview.qml with inkbot -demo running locally.
pragma ComponentBehavior: Bound
import QtQuick 2.15
import QtQuick.Window 2.15

Window {
    visible: true
    width: 1000
    height: 760
    title: "InkBot · Preview"
    color: "white"

    Item {
        id: notebook
        anchors.fill: parent
        readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
        readonly property var document: ({
            id: "10000000-0000-4000-8000-000000000001", visibleName: "Field notes", pageCount: 8,
            idForPage: i => i >= 0 && i < 8 ? "20000000-0000-4000-8000-00000000000" + (i + 1) : "",
            pageForId: key => Number(key.slice(-1)) - 1
        })
        property int page: 1
        function goToPageId(key) {
            const index = document.pageForId(key)
            if (document.idForPage(index) !== key)
                return false
            page = index
            return true
        }
        readonly property int spacing: Math.round(Math.min(width, height) * 0.06)
        function viewToScene(point) { return point }

        Repeater {
            model: Math.ceil(notebook.height / notebook.spacing)
            Rectangle {
                required property int index
                x: notebook.spacing
                y: notebook.spacing * (2 + index)
                width: notebook.width - 2 * notebook.spacing
                height: 1
                color: "#cccccc"
            }
        }
        Text {
            x: notebook.spacing
            y: notebook.spacing
            text: "Field notes"
            font.pixelSize: Math.round(notebook.spacing * 0.58)
            font.weight: Font.DemiBold
        }
        Text {
            x: notebook.spacing
            y: notebook.spacing * 2.35
            font.pixelSize: Math.round(notebook.spacing * 0.4)
            text: "Page " + (notebook.page + 1) + "   /   Tap page to turn"
        }
        MouseArea {
            anchors.fill: parent
            onClicked: notebook.page = (notebook.page + 1) % notebook.document.pageCount
        }
    }
    Loader {
        anchors.fill: parent
        readonly property var rmSceneView: notebook
        readonly property bool rmAllowQtGrab: true
        source: "ChatOverlay.qml"
    }
}
