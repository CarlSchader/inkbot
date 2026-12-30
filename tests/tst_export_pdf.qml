// Run via TestExportPdfPanel. Verifies Tools -> Save reply as PDF:
// preview (zero disk writes), title/toggle invalidation, explicit cancel,
// explicit confirm creating a brand-new standalone PDF without touching existing docs.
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
        name: "ExportPdfPanel"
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

        function typeText(text) {
            for (let i = 0; i < text.length; ++i)
                keyClick(text.charAt(i))
        }

        function test_previewInvalidateCancelAndSavePdf() {
            const nonce = Qt.application.arguments.find(a => /^export-[0-9a-f]{32}$/.test(a))
            if (!nonce) skip("Run via TestExportPdfPanel")
            const spec = fixture()
            verify(spec && spec.token === nonce && !!spec.id, "Not the expected export fixture")
            paper.document = {id: spec.id, visibleName: "Research Notes", pageCount: 2}

            chat.opened = true
            tryVerify(() => chat.exportPdfSupported && !chat.checking && chat.bridgeState === "ready", 5000)

            // Disabled before any completed assistant reply.
            tap("toolsButton")
            const toolBefore = findChild(chat, "exportPdfTool")
            verify(toolBefore && toolBefore.visible && !toolBefore.enabled)
            tap("sheetBack")

            // Complete one offline demo exchange.
            chat.draft = "Summarize the key principles."
            tap("send")
            tryVerify(() => !chat.busy && chat.messages.length === 2 && chat.hasCompletedReply, 6000)

            // Open Tools -> Save reply as PDF.
            tap("toolsButton")
            tap("exportPdfTool")
            const panel = findChild(chat, "exportPdfPanel")
            tryVerify(() => panel && panel.visible, 3000)
            verify(findChild(chat, "exportDisclosure").text.includes("never modifies your current notebook"))
            verify(!findChild(chat, "exportConfirm").enabled, "Save must require Preview first")

            // Preview builds PDF in memory with zero disk writes.
            tap("exportPreview")
            tryVerify(() => findChild(chat, "exportConfirm").enabled, 5000)
            const meta = findChild(chat, "exportPreviewMeta").text
            verify(meta.includes("page"), meta)
            if (spec.folderLabel)
                verify(meta.includes(spec.folderLabel), meta)
            verify(findChild(chat, "exportPreviewText").text.length > 0)
            let docs = fixture("/docs")
            compare(docs.exportedIds.length, 0)
            verify(docs.existingUnchanged)

            // Editing title invalidates the preview ticket immediately.
            tap("exportEditTitle")
            tryVerify(() => !!findChild(chat, "exportTitleKeyboard").item, 3000)
            typeText("Field Summary")
            tap("exportTitleDone")
            verify(!findChild(chat, "exportConfirm").enabled, "Title edit must invalidate ticket")

            // Include question + fresh Preview -> still zero disk writes.
            tap("exportIncludeQuestion")
            verify(findChild(chat, "exportIncludeQuestion").selected)
            tap("exportPreview")
            tryVerify(() => findChild(chat, "exportConfirm").enabled, 5000)
            verify(findChild(chat, "exportPreviewMeta").text.includes("Field Summary"))
            verify(findChild(chat, "exportPreviewText").text.includes("Summarize the key principles."))
            docs = fixture("/docs")
            compare(docs.exportedIds.length, 0)
            verify(docs.existingUnchanged)

            // Cancel discards ticket and returns cleanly without writing.
            tap("exportCancel")
            tryVerify(() => !panel.visible && chat.composing, 5000)
            docs = fixture("/docs")
            compare(docs.exportedIds.length, 0)
            verify(docs.existingUnchanged)

            // Reopen, edit title, toggle Include question, Preview, and Save new PDF.
            tap("toolsButton")
            tap("exportPdfTool")
            tryVerify(() => panel.visible, 3000)
            tap("exportEditTitle")
            tryVerify(() => !!findChild(chat, "exportTitleKeyboard").item, 3000)
            typeText("Final Study Note")
            tap("exportTitleDone")
            tap("exportIncludeQuestion")
            tap("exportPreview")
            tryVerify(() => findChild(chat, "exportConfirm").enabled, 5000)
            tap("exportConfirm")

            tryVerify(() => findChild(chat, "exportSuccessBox").visible, 5000)
            const detail = findChild(chat, "exportSuccessDetail").text
            verify(detail.includes("Final Study Note"), detail)
            verify(detail.includes("page"), detail)
            if (spec.folderLabel)
                verify(detail.includes(spec.folderLabel), detail)

            docs = fixture("/docs")
            compare(docs.exportedIds.length, 1)
            verify(docs.existingUnchanged)

            tap("exportDone")
            tryVerify(() => !panel.visible && chat.composing, 3000)
            verify(chat.actionNote.includes("Final Study Note"))
            chat.opened = false
        }
    }
}
