// Count actual per-bubble rich layout changes, not wall time. A dock change
// can present many intermediate widths and text sizes in a single event.
import QtQuick 2.15
import QtTest 1.3
import ".."

Rectangle {
    id: surface
    width: 1024
    height: 760
    color: "white"
    Transcript {
        id: thread
        documentKey: "11111111-1111-4111-8111-111111111111"
        pageCount: 8
        canJump: true
    }
    QtObject {
        id: changing
        property string role: "assistant"
        property string text: "**Initial**"
        property bool pending: false
    }
    Item {
        id: frame
        width: surface.width * Screen.devicePixelRatio
        height: surface.height * Screen.devicePixelRatio
    }
    Item {
        id: host
        width: 1024
        height: 760
        visible: false
        readonly property var rmSceneView: paper
        readonly property bool rmAllowQtGrab: true
        Item {
            id: paper
            anchors.fill: parent
            property var document: ({id: "11111111-1111-4111-8111-111111111111", visibleName: "Notes", pageCount: 8,
                                     idForPage: i => "00000000-0000-4000-8000-" + (100000000001 + i)})
            property int page: 0
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function viewToScene(p) { return Qt.point(p.x - width / 2, p.y) }
            function goToPageId(id) { return true }
        }
    }
    Component {
        id: overlayComponent
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.method = method; xhr.url = url },
                    setRequestHeader: function() {},
                    send: function(body) { xhr.body = body; sent.push(xhr) },
                    abort: function() {},
                    reply: function(value, status = 200) {
                        xhr.status = status
                        xhr.responseText = JSON.stringify(value)
                        xhr.readyState = XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }
    TestCase {
        name: "ReflowWork"
        when: windowShown
        property var list

        function init() {
            list = findChild(thread, "transcript")
            thread.visible = true
            thread.width = 720
            thread.height = 490
            thread.em = 22
            thread.partial = ""
            thread.messages = []
            tryCompare(list, "contentHeight", 0)
        }
        function bubbles() {
            return list.contentItem.children[0].children.filter(item => !!item.modelData)
        }
        function history(count) {
            const rows = []
            for (let i = 0; i < count; ++i) {
                rows.push({role: "user", text: "Question " + i},
                          {role: "assistant", text: "## Reply " + i + "\n" +
                             "Compare **these routes** and check the map. ".repeat(4) +
                             "\n> A `note` with \\(x^2\\).",
                           sources: ["Page 1", "Page 2", "Page 3", "Page 4", "Page 5", "Page 6"],
                           sourceDocumentKey: thread.documentKey, sourcePages: [1, 2, 3, 4, 5, 6]})
            }
            return rows
        }
        function resize() {
            thread.width = 912
            thread.em = 34
            thread.width = 530
            thread.em = 18
            thread.width = 480
            thread.em = 21
        }
        function test_oneLayoutPerReply_data() {
            return [{tag: "visible"}, {tag: "under a sheet", hidden: true}, {tag: "canceled", cancel: true}]
        }
        function test_oneLayoutPerReply(data) {
            thread.messages = history(20)
            tryVerify(() => list.contentHeight > list.height * 20 && list.contentY > 0)
            const rows = bubbles(), row = rows[23]
            compare(rows.length, 40)
            list.contentY = row.y + row.height / 4
            thread.following = false
            thread.rememberPosition()
            const counts = rows.map(() => 0)
            rows.forEach((item, i) => item.layoutChanged.connect(() => ++counts[i]))
            thread.visible = !data.hidden
            resize()
            if (data.cancel) {
                thread.width = 720
                thread.em = 22
            }
            wait(0) // drain queued reflow even when there is no new paint
            if (data.hidden) {
                verify(counts.every(n => n === 0), "Hidden replies should not be reformatted")
                thread.visible = true
            }
            if (!data.cancel) tryVerify(() => counts[23] > 0)
            thread.reflow()
            const current = bubbles()
            compare(current.length, rows.length)
            for (let i = 0; i < rows.length; ++i) {
                compare(current[i], rows[i], "Replaced bubble " + i)
                compare(counts[i], rows[i].mine || data.cancel ? 0 : 1, "Reformatted bubble " + i)
            }
            verify(!thread.following && Math.abs(list.contentY - row.y - row.height / 4) < 2)
            verify(!!findChild(row, "sourcePage5"), "Lost the sixth source after reflow")
            const expected = thread.format(row.modelData.text, (list.width - thread.inset) * 0.93 - 2 * row.padding)
            compare(row.layout, expected)
        }
        function test_liveAndChangedContent() {
            thread.messages = [changing]
            const row = bubbles()[0]
            verify(!!row.layout)
            changing.pending = true
            thread.partial = "**Still literal**"
            compare(row.layout, null)
            compare(findChild(row, "liveReply").text, thread.partial)
            resize()
            thread.reflow()
            compare(row.layout, null)
            changing.text = "**New**"
            changing.pending = false
            verify(row.layout.runs.some(run => run.text === "New"))
            changing.text = "Plain replacement"
            compare(row.layout, null)
            changing.text = "**Last**"
            verify(row.layout.runs.some(run => run.text === "Last"))
            changing.role = "user"
            compare(row.layout, null)
            changing.role = "assistant"
            verify(row.layout.runs.some(run => run.text === "Last"))
            thread.em = 23
            thread.reflow()
            const before = row.padding
            thread.em = 24
            compare(row.padding, before) // Same available width, different glyph metrics.
            tryVerify(() => row.layout.runs.some(run => run.text === "Last" && run.size === 24))
        }
        function test_rolloverMatchesFreshPixels() {
            const rows = history(20)
            thread.messages = rows
            tryVerify(() => list.contentY > 0)
            resize()
            const next = rows.slice(2).concat([{role: "user", text: "Next"},
                {role: "assistant", text: "**Fresh answer**\n" + "Check the next line.\n".repeat(40)}])
            thread.messages = next
            const last = bubbles()[39]
            tryVerify(() => Math.abs(last.y - list.contentY) <= 1 && !!findChild(last, "replyRun"))
            verify(!list.atYEnd)
            const rendered = grabImage(frame)
            thread.messages = []
            tryCompare(list, "contentHeight", 0)
            verify(!rendered.equals(grabImage(frame)))
            thread.messages = next
            tryVerify(() => Math.abs(bubbles()[39].y - list.contentY) <= 1 && list.contentY > 0)
            tryVerify(() => rendered.equals(grabImage(frame)), 1000, "Queued resize left a stale or mis-sized reply")
        }
        function test_dockAndResizeWork() {
            host.visible = true
            const chat = createTemporaryObject(overlayComponent, host)
            try {
                const panel = findChild(chat, "chatPanel")
                const overlayList = findChild(chat, "transcript")
                const overlayThread = overlayList.parent
                const access = panel.children.find(c => c instanceof DocumentAccess)
                const updates = findChild(chat, "updatePanel")
                const providerPanel = findChild(chat, "providerPanel")
                const draftsPanel = findChild(chat, "draftsPanel")
                const studyPanel = findChild(chat, "studyPanel")
                const exportPdfPanel = findChild(chat, "exportPdfPanel")
                const librarySearchPanel = findChild(chat, "librarySearchPanel")
                const keyQ = findChild(chat, "key_q")
                const pad = findChild(chat, "inkSurface")
                const inkCanvas = pad.children.find(c => c instanceof Canvas)
                verify(!!panel && !!access && !!updates && !!providerPanel && !!draftsPanel && !!studyPanel && !!exportPdfPanel && !!librarySearchPanel && !!keyQ && !!inkCanvas)

                chat.opened = true
                chat.sent.shift().reply({ok: true, session: "a".repeat(32), demo: false, provider: "openrouter",
                                         version: "0.14.0", updates: false, webEngine: "exa", webSearch: true, webPending: false,
                                         documents: true, documentAccess: {text: true, library: true, images: true},
                                         documentActions: true, drafts: true, study: true, exportPdf: true, librarySearch: true,
                                         layout: {dock: "side", side: 0, bottom: 0}})
                const mathRows = []
                for (let i = 0; i < 9; ++i) {
                    mathRows.push({role: "user", text: "Question " + i},
                                  {role: "assistant", text: "## Solution " + i + "\n" +
                                      "Evaluate $\\sqrt[3]{27}=3$ and $\\frac{a+b}{2}$.\n" +
                                      "$$\\boxed{x = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}}$$\n" +
                                      "Compare **these routes** and check the map. ".repeat(3),
                                   sources: ["Page 1", "Page 2"],
                                   sourceDocumentKey: "11111111-1111-4111-8111-111111111111",
                                   sourcePages: [1, 2]})
                }
                chat.messages = mathRows
                chat.mode = "read"
                waitForRendering(chat, 100)

                const rows = overlayList.contentItem.children[0].children.filter(c => !!c.modelData)
                compare(rows.length, 18)
                let emChanges = 0, menuEmChanges = 0, accessEmChanges = 0, updatesEmChanges = 0, providerEmChanges = 0
                let draftsEmChanges = 0, studyEmChanges = 0, exportEmChanges = 0, searchEmChanges = 0
                let keyWChanges = 0, inkPaints = 0, runAdds = 0
                const layoutCounts = rows.map(() => 0)
                chat.emChanged.connect(() => ++emChanges)
                panel.menuEmChanged.connect(() => ++menuEmChanges)
                access.emChanged.connect(() => ++accessEmChanges)
                updates.emChanged.connect(() => ++updatesEmChanges)
                providerPanel.emChanged.connect(() => ++providerEmChanges)
                draftsPanel.emChanged.connect(() => ++draftsEmChanges)
                studyPanel.emChanged.connect(() => ++studyEmChanges)
                exportPdfPanel.emChanged.connect(() => ++exportEmChanges)
                librarySearchPanel.emChanged.connect(() => ++searchEmChanges)
                keyQ.widthChanged.connect(() => ++keyWChanges)
                inkCanvas.painted.connect(() => ++inkPaints)
                rows.forEach((b, i) => {
                    b.layoutChanged.connect(() => ++layoutCounts[i])
                    const body = findChild(b, "assistantMessage")
                    if (body) {
                        const reps = body.children.filter(c => c.count !== undefined && c.itemAdded !== undefined)
                        if (reps[1]) reps[1].itemAdded.connect(() => ++runAdds)
                    }
                })
                function resetCounters() {
                    emChanges = menuEmChanges = accessEmChanges = updatesEmChanges = providerEmChanges = draftsEmChanges = studyEmChanges = exportEmChanges = searchEmChanges = keyWChanges = inkPaints = runAdds = 0
                    for (let i = 0; i < layoutCounts.length; ++i) layoutCounts[i] = 0
                }
                function expectedNearbyRuns() {
                    let n = 0
                    for (const b of rows) if (b.layout && b.nearby) n += b.layout.runs.length
                    return n
                }

                // Side -> Bottom and Bottom -> Side via real Menu -> dockToggle.
                for (const expectBottom of [true, false]) {
                    mouseClick(findChild(chat, "menuButton"))
                    waitForRendering(chat, 80)
                    resetCounters()
                    mouseClick(findChild(chat, "dockToggle"))
                    compare(chat.bottomDocked, expectBottom)
                    // Synchronous reflow must have settled before the next paint.
                    verify(rows.every(b => b.layoutCurrent), "Dock switch left unreflowed bubbles")
                    waitForRendering(chat, 100)
                    if (chat.sent.length) chat.sent.shift().reply({dock: expectBottom ? "bottom" : "side", side: 0, bottom: 0})
                    compare(emChanges, 1, "Intermediate scale thrash on dock switch")
                    compare(menuEmChanges, 1, "Intermediate menu scale thrash on dock switch")
                    compare(accessEmChanges, 0, "Hidden DocumentAccess relaid out during dock switch")
                    compare(updatesEmChanges, 0, "Hidden Updates relaid out during dock switch")
                    compare(providerEmChanges, 0, "Hidden ProviderPanel relaid out during dock switch")
                    compare(draftsEmChanges, 0, "Hidden DraftsPanel relaid out during dock switch")
                    compare(studyEmChanges, 0, "Hidden StudyPanel relaid out during dock switch")
                    compare(exportEmChanges, 0, "Hidden ExportPdfPanel relaid out during dock switch")
                    compare(searchEmChanges, 0, "Hidden LibrarySearchPanel relaid out during dock switch")
                    compare(keyWChanges, 0, "Hidden TextKeyboard relaid out during Read dock switch")
                    compare(inkPaints, 0, "Hidden InkPad Canvas painted during Read dock switch")
                    compare(runAdds, expectedNearbyRuns(), "Mid-reflow bubble delegate churn on dock switch")
                    for (let i = 0; i < rows.length; ++i)
                        compare(layoutCounts[i], rows[i].mine ? 0 : 1, "Reformatted bubble " + i)
                }

                // Direct Side resize commit via resizeHandle.
                const grip = findChild(chat, "resizeHandle")
                const gx = Math.round(panel.x + grip.width / 2), gy = Math.round(host.height / 2)
                mousePress(host, gx, gy)
                mouseMove(host, gx - 160, gy)
                wait(80)
                resetCounters()
                mouseRelease(host, gx - 160, gy)
                verify(rows.every(b => b.layoutCurrent), "Resize commit left unreflowed bubbles")
                waitForRendering(chat, 100)
                if (chat.sent.length) chat.sent.shift().reply({dock: "side", side: Math.round(panel.widthRatio * 10000), bottom: 0})
                compare(emChanges, 1)
                compare(accessEmChanges, 0)
                compare(updatesEmChanges, 0)
                compare(providerEmChanges, 0)
                compare(draftsEmChanges, 0)
                compare(studyEmChanges, 0)
                compare(exportEmChanges, 0)
                compare(searchEmChanges, 0)
                compare(keyWChanges, 0)
                compare(inkPaints, 0)
                compare(runAdds, expectedNearbyRuns(), "Mid-reflow bubble delegate churn on resize")

                // Opening deferred sheets and editors after resizing snaps to final geometry.
                mouseClick(findChild(chat, "sharingButton"))
                waitForRendering(chat, 50)
                mouseClick(findChild(chat, "documentAccess"))
                compare(access.width, panel.innerWidth)
                compare(access.em, panel.menuEm)
                mouseClick(findChild(chat, "accessDone"))
                mouseClick(findChild(chat, "toolsButton"))
                waitForRendering(chat, 50)
                if (chat.sent.length) chat.sent.shift().reply({count: 0, limit: 8, items: []})
                mouseClick(findChild(chat, "savedDrafts"))
                if (chat.sent.length) chat.sent.shift().reply({count: 0, limit: 8, items: []})
                compare(draftsPanel.width, panel.innerWidth)
                compare(draftsPanel.em, panel.menuEm)
                mouseClick(findChild(chat, "draftsBack"))
                mouseClick(findChild(chat, "toolsButton"))
                waitForRendering(chat, 50)
                mouseClick(findChild(chat, "studyTool"))
                if (chat.sent.length) chat.sent.shift().reply({deck: null})
                compare(studyPanel.width, panel.innerWidth)
                compare(studyPanel.em, panel.menuEm)
                mouseClick(findChild(chat, "studyBack"))
                mouseClick(findChild(chat, "toolsButton"))
                waitForRendering(chat, 50)
                mouseClick(findChild(chat, "exportPdfTool"))
                compare(exportPdfPanel.width, panel.innerWidth)
                compare(exportPdfPanel.em, panel.menuEm)
                mouseClick(findChild(chat, "exportCancel"))
                mouseClick(findChild(chat, "toolsButton"))
                waitForRendering(chat, 50)
                mouseClick(findChild(chat, "librarySearchTool"))
                compare(librarySearchPanel.width, panel.innerWidth)
                compare(librarySearchPanel.em, panel.menuEm)
                mouseClick(findChild(chat, "librarySearchBack"))
                mouseClick(findChild(chat, "typeMode"))
                compare(keyQ.parent.parent.parent.em, chat.em)
                compare(keyQ.parent.parent.parent.width, findChild(chat, "editorArea").width)
                chat.opened = false
            } finally {
                chat.opened = false
                host.visible = false
            }
        }
    }
}
