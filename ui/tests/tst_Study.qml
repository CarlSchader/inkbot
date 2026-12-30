// Synthetic Study mode (Quiz me & Flashcards) tests. Enforces Document Access and layout bounds.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 2160
    height: 2160
    Item {
        id: host
        readonly property var rmSceneView: paper
        Item {
            id: paper
            anchors.fill: parent
            property var document
            property int page: 0
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function viewToScene(p) { return Qt.point(p.x - width / 2, p.y) }
        }
    }
    Component {
        id: overlay
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const r = {
                    open: (method, path) => { r.path = path; r.method = method },
                    setRequestHeader: (k, v) => { r[k] = v },
                    send: data => { r.data = data ? JSON.parse(data) : null; sent.push(r) },
                    abort: () => { r.aborted = true },
                    reply: function(result, status = 200) {
                        r.status = status
                        r.responseText = JSON.stringify(result)
                        r.readyState = XMLHttpRequest.DONE
                        if (r.onreadystatechange) r.onreadystatechange()
                    }
                }
                return r
            }
        }
    }
    TestCase {
        name: "Study"
        when: windowShown
        property var chat
        property var panel
        readonly property string docA: "11111111-1111-4111-8111-111111111111"
        readonly property string docB: "22222222-2222-4222-8222-222222222222"
        readonly property string p1: "33333333-3333-4333-8333-333333333331"
        readonly property string p2: "33333333-3333-4333-8333-333333333332"
        readonly property string sess: "a".repeat(32)
        readonly property var sampleDeck: ({
            mode: "quiz", scope: "page", page: 1, sourceLabel: "Biology · p. 1", updated: 1700000000000,
            cards: [
                {front: "What does <b>photosynthesis</b> convert?", back: "Light energy into chemical energy."},
                {front: "Where do light reactions occur?", back: "In the thylakoid membranes."},
                {front: "Name one output molecule.", back: "Glucose (or oxygen)."}
            ]
        })

        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function inside(name) {
            const item = control(name)
            const container = control("chatPanel")
            const pt = item.mapToItem(container, 0, 0)
            verify(item.visible && item.width > 0 && item.height > 0 && pt.x >= -1 && pt.y >= -1
                   && pt.x + item.width <= container.width + 1 && pt.y + item.height <= container.height + 1,
                   name + " outside panel " + pt + " " + item.width + "x" + item.height)
            return item
        }
        function tap(name) {
            waitForRendering(chat, 45)
            const item = inside(name)
            verify(item.enabled, name + " disabled")
            mouseClick(item)
        }
        function takeHealth(extra = {}) {
            const r = chat.sent.shift()
            verify(!!r && r.path === "http://127.0.0.1:47831/health")
            compare(r["X-InkBot-Study"], "1")
            r.reply(Object.assign({
                ok: true, provider: "custom", demo: false, session: sess, version: "0.16.0",
                updates: false, documents: true, documentActions: true,
                documentAccess: {text: true, library: false, images: false}, study: true
            }, extra))
        }
        function takeStudy(action) {
            const r = chat.sent.shift()
            verify(!!r, "Missing study request: " + action)
            compare(r.method, "POST")
            compare(r.path, "http://127.0.0.1:47831/v1/study")
            compare(r["Content-Type"], "application/json")
            compare(r["X-InkBot-Study"], "1")
            compare(r.data.session, sess)
            compare(r.data.action, action)
            return r
        }
        function init() {
            host.width = 1404
            host.height = 1872
            paper.document = {id: docA, visibleName: "Biology", pageCount: 2, idForPage: i => i === 0 ? p1 : p2}
            paper.page = 0
            chat = createTemporaryObject(overlay, host)
            panel = control("studyPanel")
            chat.opened = true
        }
        function cleanup() {
            chat.opened = false
            compare(chat.sent.length, 0, "Unexpected request")
        }

        function test_quizDeckNavigationAndClear() {
            takeHealth()
            tap("toolsButton")
            tap("studyTool")
            takeStudy("load").reply({deck: null})
            verify(panel.visible && !chat.composing)

            tap("studyScopeChapter")
            tap("studyCount_3")
            tap("studyQuiz")
            const gen = takeStudy("generate")
            compare(gen.data, {
                session: sess, id: docA, action: "generate", mode: "quiz",
                scope: "chapter", page: 1, pages: 2, pageId: p1, count: 3
            })
            verify(gen.data.region === undefined && gen.data.viewport === undefined)
            gen.reply({deck: sampleDeck})

            compare(control("studyTitle").text, "Quiz me · 1/3")
            compare(control("studyFront").textFormat, Text.PlainText)
            compare(control("studyFront").text, "What does <b>photosynthesis</b> convert?")
            verify(!control("studyBackText").visible)
            verify(!control("studyPrev").enabled && control("studyNext").enabled)

            // Show / hide answer and step through cards.
            tap("studyReveal")
            verify(control("studyBackText").visible)
            compare(control("studyBackText").text, "Light energy into chemical energy.")
            tap("studyNext")
            compare(control("studyTitle").text, "Quiz me · 2/3")
            verify(!control("studyBackText").visible, "Next card must hide answer")
            verify(control("studyPrev").enabled && control("studyNext").enabled)
            tap("studyNext")
            compare(control("studyTitle").text, "Quiz me · 3/3")
            verify(!control("studyNext").enabled)
            tap("studyPrev")
            compare(control("studyTitle").text, "Quiz me · 2/3")

            // New deck view -> Back to saved deck -> explicit Clear deck confirmation.
            tap("studyNew")
            verify(control("studyReturnDeck").visible)
            tap("studyReturnDeck")
            compare(control("studyTitle").text, "Quiz me · 2/3")

            tap("studyClear")
            tap("studyClearCancel")
            verify(panel.hasDeck)
            tap("studyClear")
            tap("studyClearConfirm")
            takeStudy("clear").reply({ok: true})
            verify(!panel.hasDeck && !panel.viewingDeck)

            // Ctrl+Enter inside StudyPanel must never submit chat.
            chat.draft = "Do not send"
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(chat.sent.length, 0)
            keyClick(Qt.Key_Escape)
            verify(!panel.visible && chat.composing)
        }

        function test_demoAndSavedTextOffEnforcement() {
            // Demo mode must never offer Study, even if a buggy bridge sets study: true.
            takeHealth({provider: "demo", demo: true, documents: false, documentAccess: undefined, study: true})
            verify(!chat.studySupported)
            tap("toolsButton")
            verify(!control("studyTool").visible)
            tap("sheetBack")

            // Fresh custom bridge with Saved text OFF: load & clear still work, generate is strictly blocked!
            chat.resetBridge("", "")
            takeHealth({documentAccess: {text: false, library: false, images: false}})
            verify(chat.studySupported)
            tap("toolsButton")
            verify(control("studyTool").detail.includes("Saved text"))
            tap("studyTool")
            takeStudy("load").reply({deck: sampleDeck})
            verify(panel.viewingDeck)
            tap("studyNew")
            verify(!control("studyQuiz").enabled && !control("studyFlashcards").enabled)
            verify(control("studyNotice").text.includes("Saved text is off"))
            tap("studyReturnDeck")
            tap("studyClear")
            tap("studyClearConfirm")
            takeStudy("clear").reply({ok: true})
            verify(!panel.hasDeck)
            tap("studyBack")
        }

        function test_selectionScopedStudy() {
            takeHealth()
            // Circle a box on page 1.
            tap("toolsButton")
            tap("circle")
            const surface = control("selectionSurface")
            mousePress(surface, 30, 60)
            mouseMove(surface, 140, 180)
            mouseRelease(surface, 140, 180)
            verify(chat.needsSelection)

            tap("toolsButton")
            tap("studyTool")
            takeStudy("load").reply({deck: null})
            // Circled box locks Study scope to selection — cannot silently widen to page/chapter.
            verify(!control("studyScopePage").visible && !control("studyScopeChapter").visible)
            tap("studyFlashcards")
            const gen = takeStudy("generate")
            compare(gen.data.mode, "flashcards")
            compare(gen.data.scope, "selection")
            verify(!!gen.data.region && !!gen.data.viewport && gen.data.pageAspect > 0)
            gen.reply({deck: Object.assign({}, sampleDeck, {mode: "flashcards", scope: "selection"})})
            compare(control("studyTitle").text, "Flashcards · 1/3")
            tap("studyBack")
        }

        function test_errorsAndDocumentSwitch() {
            takeHealth()
            tap("toolsButton")
            tap("studyTool")
            takeStudy("load").reply({deck: null})
            tap("studyQuiz")
            takeStudy("generate").reply({error: "no text"}, 422)
            verify(control("studyNotice").text.includes("No readable saved text"))

            // Malformed deck rejected safely.
            tap("studyQuiz")
            takeStudy("generate").reply({deck: {mode: "quiz", scope: "page", page: 1, sourceLabel: "x", updated: 1, cards: []}})
            verify(!panel.hasDeck && control("studyNotice").text.includes("Could not generate"))

            // Document switch aborts in-flight generate and clears state.
            tap("studyQuiz")
            const req = takeStudy("generate")
            paper.document = {id: docB, visibleName: "History", pageCount: 1}
            verify(req.aborted && !panel.visible && !panel.hasDeck)
        }

        function test_sizes_data() {
            return [
                {tag: "compact-side", w: 480, h: 720, bottom: false},
                {tag: "move-side", w: 954, h: 1696, bottom: false},
                {tag: "pro-bottom", w: 1620, h: 2160, bottom: true},
                {tag: "flat-bottom", w: 576, h: 576, bottom: true},
                {tag: "landscape-bottom", w: 1696, h: 954, bottom: true}
            ]
        }
        function test_sizes(row) {
            takeHealth()
            host.width = row.w
            host.height = row.h
            chat.bottomDocked = row.bottom
            tap("toolsButton")
            tap("studyTool")
            takeStudy("load").reply({deck: sampleDeck})
            waitForRendering(chat, 60)
            inside("studyBack")
            inside("studyCard")
            inside("studyPrev")
            inside("studyReveal")
            inside("studyNext")
            inside("studyNew")
            inside("studyClear")
            tap("studyReveal")
            waitForRendering(chat, 40)
            inside("studyBackText")
            tap("studyBack")
        }
    }
}
