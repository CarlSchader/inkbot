// Run via TestStudyPanel. Verifies Study mode generation, card navigation,
// local persistence, Saved text enforcement, and explicit Clear deck.
import QtQuick 2.15
import QtTest 1.3
import "../ui"

Item {
    id: host
    width: 1404
    height: 1872
    readonly property bool rmAllowQtGrab: true
    readonly property var rmSceneView: paper
    Item {
        id: paper
        anchors.fill: parent
        property int page: 0
        property var document
        readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
        function viewToScene(p) { return Qt.point(p.x - width / 2, p.y) }
    }
    ChatOverlay { id: chat }
    TestCase {
        name: "StudyPanel"
        when: windowShown

        function fixture(path = "") {
            const xhr = new XMLHttpRequest()
            xhr.open("GET", "http://127.0.0.1:47831/fixture" + path)
            xhr.send()
            tryVerify(() => xhr.readyState === XMLHttpRequest.DONE, 5000)
            compare(xhr.status, 200)
            return JSON.parse(xhr.responseText)
        }

        function control(name) {
            let item
            tryVerify(() => {
                item = findChild(chat, name)
                return item && item.visible && item.enabled
            }, 5000, name)
            return item
        }

        function tap(name) {
            const item = control(name)
            waitForRendering(chat, 50)
            mouseClick(item)
        }

        function test_studyModeAndPermissions() {
            const nonce = Qt.application.arguments.find(a => /^study-[0-9a-f]{32}$/.test(a))
            if (!nonce) skip("Run via TestStudyPanel")
            const spec = fixture()
            verify(spec && spec.token === nonce && !!spec.id && Array.isArray(spec.pages) && spec.pages.length >= 2)
            paper.document = {id: spec.id, visibleName: "Biology", pageCount: spec.pages.length, idForPage: i => spec.pages[i]}

            chat.opened = true
            tryVerify(() => chat.studySupported && !chat.checking && !chat.busy && chat.bridgeState === "ready", 5000)

            // Generate a quiz deck from saved text on page 1.
            tap("toolsButton")
            tap("studyTool")
            tap("studyQuiz")
            tryVerify(() => findChild(chat, "studyCard").visible && findChild(chat, "studyTitle").text === "Quiz me · 1/3", 6000)
            const front = findChild(chat, "studyFront")
            const back = findChild(chat, "studyBackText")
            verify(front.visible && front.text.length > 0 && !back.visible)

            tap("studyReveal")
            tryVerify(() => back.visible && back.text.length > 0, 2000)
            tap("studyNext")
            tryVerify(() => findChild(chat, "studyTitle").text === "Quiz me · 2/3" && !back.visible, 2000)
            tap("studyPrev")
            tryVerify(() => findChild(chat, "studyTitle").text === "Quiz me · 1/3", 2000)
            tap("studyBack")

            // Turn Saved text OFF: existing saved deck still loads & clears, but generate is blocked!
            tap("sharingButton")
            tap("documentAccess")
            tap("savedText")
            tryVerify(() => !findChild(chat, "savedText").selected, 5000)
            tap("accessDone")

            // Reopen panel to confirm deck persistence with Saved text OFF.
            chat.opened = false
            chat.opened = true
            tryVerify(() => chat.studySupported && !chat.checking && !chat.busy, 5000)
            tap("toolsButton")
            tap("studyTool")
            tryVerify(() => findChild(chat, "studyTitle").text === "Quiz me · 1/3", 5000)

            tap("studyNew")
            tryVerify(() => !findChild(chat, "studyQuiz").enabled && !findChild(chat, "studyFlashcards").enabled, 2000)
            verify(findChild(chat, "studyNotice").text.includes("Saved text is off"))
            tap("studyReturnDeck")

            // Explicit Clear deck.
            tap("studyClear")
            tap("studyClearConfirm")
            tryVerify(() => !findChild(chat, "studyPanel").hasDeck, 5000)
            tap("studyBack")
            chat.opened = false
        }
    }
}
