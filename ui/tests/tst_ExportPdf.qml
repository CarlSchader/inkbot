// Synthetic standalone PDF export checks. Verifies zero disk writes before confirm,
// ticket invalidation on title/toggle edits, cancel semantics, errors, and layout bounds.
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
        name: "ExportPdf"
        when: windowShown
        property var chat
        property var panel
        readonly property string docA: "11111111-1111-4111-8111-111111111111"
        readonly property string docB: "22222222-2222-4222-8222-222222222222"
        readonly property string docNew: "99999999-9999-4999-8999-999999999999"
        readonly property string sess: "a".repeat(32)
        readonly property string t1: "1".repeat(64)
        readonly property string t2: "2".repeat(64)
        readonly property string t3: "3".repeat(64)
        readonly property string t4: "4".repeat(64)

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
            compare(r["X-InkBot-Export"], "1")
            r.reply(Object.assign({
                ok: true, provider: "demo", demo: true, session: sess,
                version: "0.18.0", updates: false, exportPdf: true
            }, extra))
        }
        function takeExport(action) {
            const r = chat.sent.shift()
            verify(!!r, "Missing export request: " + action)
            compare(r.method, "POST")
            compare(r.path, "http://127.0.0.1:47831/v1/export-pdf")
            compare(r["Content-Type"], "application/json")
            compare(r["X-InkBot-Export"], "1")
            compare(r.data.session, sess)
            compare(r.data.action, action)
            return r
        }
        function init() {
            host.width = 1404
            host.height = 1872
            paper.document = {id: docA, visibleName: "Research Notes", pageCount: 3}
            chat = createTemporaryObject(overlay, host)
            panel = control("exportPdfPanel")
            chat.opened = true
        }
        function cleanup() {
            chat.opened = false
            compare(chat.sent.length, 0, "Unexpected request")
        }

        function test_capabilityAndReplyGating() {
            // Hidden when bridge does not advertise exportPdf.
            takeHealth({exportPdf: undefined})
            verify(!chat.exportPdfSupported)
            tap("toolsButton")
            verify(!control("exportPdfTool").visible)
            tap("sheetBack")

            // Offered in demo mode when exportPdf: true, disabled until a completed assistant reply exists.
            chat.resetBridge("", "")
            takeHealth({provider: "demo", demo: true, exportPdf: true})
            verify(chat.exportPdfSupported && !chat.hasCompletedReply)
            tap("toolsButton")
            verify(control("exportPdfTool").visible && !control("exportPdfTool").enabled)
            tap("sheetBack")

            // Pending assistant reply does not count as completed.
            chat.messages = [{role: "user", text: "Hello"}, {role: "assistant", text: "Half", pending: true}]
            verify(!chat.hasCompletedReply)

            // Completed assistant reply enables Tools -> Save reply as PDF.
            chat.messages = [{role: "user", text: "Explain Carnot cycle"}, {role: "assistant", text: "Carnot efficiency depends on T_c and T_h."}]
            verify(chat.hasCompletedReply)
            tap("toolsButton")
            verify(control("exportPdfTool").visible && control("exportPdfTool").enabled)
            tap("sheetBack")
        }

        function test_previewInvalidateCancelAndSave() {
            takeHealth()
            chat.messages = [
                {role: "user", text: "Summarize entropy"},
                {role: "assistant", text: "Entropy measures disorder and available work."}
            ]
            chat.draft = "Unsent draft stays untouched"

            tap("toolsButton")
            tap("exportPdfTool")
            verify(panel.visible && !chat.composing)
            verify(control("exportDisclosure").text.includes("never modifies your current notebook"))
            verify(!control("exportConfirm").enabled)

            // Ctrl+Enter inside ExportPdfPanel must never submit chat.
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            compare(chat.sent.length, 0)

            // Preview -> exact request fields, zero disk writes.
            tap("exportPreview")
            const prev1 = takeExport("preview")
            compare(prev1.data, {
                session: sess,
                action: "preview",
                reply: "Entropy measures disorder and available work.",
                includeQuestion: false,
                sourceDocId: docA
            })
            prev1.reply({
                ticket: t1,
                title: "<b>Entropy</b> Note",
                pages: 2,
                byteSize: 3421,
                folderLabel: "Research",
                previewText: "<b>Page 1</b>\nEntropy measures disorder."
            })
            verify(control("exportConfirm").enabled)
            compare(control("exportPreviewText").textFormat, Text.PlainText)
            compare(control("exportPreviewText").text, "<b>Page 1</b>\nEntropy measures disorder.")
            verify(control("exportPreviewMeta").text.includes("<b>Entropy</b> Note"))
            verify(control("exportPreviewMeta").text.includes("2 pages"))
            verify(control("exportPreviewMeta").text.includes("Research"))

            // Editing title via on-screen keyboard immediately invalidates ticket and disables Save.
            tap("exportEditTitle")
            const kbd = control("exportTitleKeyboard").item
            verify(!!kbd)
            for (const ch of "note") mouseClick(findChild(kbd, "key_" + ch))
            const cancel1 = takeExport("cancel")
            compare(cancel1.data.ticket, t1)
            cancel1.reply({ok: true})
            tap("exportTitleDone")
            compare(panel.titleText, "note")
            verify(!control("exportConfirm").enabled, "Title edit must disable Save new PDF")
            verify(control("exportStatus").text.includes("Preview again"))

            // Re-preview with custom title, then toggle Include question -> invalidates ticket again!
            tap("exportPreview")
            const prev2 = takeExport("preview")
            compare(prev2.data.title, "note")
            compare(prev2.data.includeQuestion, false)
            prev2.reply({
                ticket: t2, title: "note", pages: 1, byteSize: 2048,
                folderLabel: "Research", previewText: "note\nEntropy measures disorder."
            })
            verify(control("exportConfirm").enabled)

            tap("exportIncludeQuestion")
            verify(control("exportIncludeQuestion").selected)
            const cancel2 = takeExport("cancel")
            compare(cancel2.data.ticket, t2)
            cancel2.reply({ok: true})
            verify(!control("exportConfirm").enabled, "Toggle change must disable Save new PDF")

            // Preview with Include question ON sends question field.
            tap("exportPreview")
            const prev3 = takeExport("preview")
            compare(prev3.data.includeQuestion, true)
            compare(prev3.data.question, "Summarize entropy")
            prev3.reply({
                ticket: t3, title: "note", pages: 2, byteSize: 2600,
                folderLabel: "Research", previewText: "Question: Summarize entropy\nEntropy measures disorder."
            })
            verify(control("exportConfirm").enabled)

            // Cancel button calls action: "cancel" and closes cleanly without writing.
            tap("exportCancel")
            const cancel3 = takeExport("cancel")
            compare(cancel3.data.ticket, t3)
            cancel3.reply({ok: true})
            verify(!panel.visible && chat.composing)
            compare(chat.draft, "Unsent draft stays untouched")

            // Reopen, Preview, and Save new PDF.
            tap("toolsButton")
            tap("exportPdfTool")
            verify(!panel.includeQuestion && panel.titleText === "", "Reopen resets form cleanly")
            tap("exportPreview")
            takeExport("preview").reply({
                ticket: t4, title: "Entropy Summary", pages: 2, byteSize: 3072,
                folderLabel: "Research", previewText: "Entropy Summary"
            })
            tap("exportConfirm")
            const conf = takeExport("confirm")
            compare(conf.data, {session: sess, action: "confirm", ticket: t4})
            conf.reply({
                docId: docNew, title: "Entropy Summary", pages: 2, byteSize: 3072, folderLabel: "Research"
            })
            verify(control("exportSuccessBox").visible)
            verify(control("exportSuccessDetail").text.includes("Entropy Summary"))
            verify(control("exportSuccessDetail").text.includes("2 pages"))
            verify(control("exportSuccessDetail").text.includes("Research"))
            verify(chat.actionNote.includes("Entropy Summary") && chat.actionNote.includes("2 pages"))
            tap("exportDone")
            verify(!panel.visible && chat.composing)
        }

        function test_errorsMalformedStale409AndDocSwitch() {
            takeHealth()
            // Ink-only question -> Include question toggle disabled.
            chat.messages = [{role: "user", text: ""}, {role: "assistant", text: "Sketch answer."}]
            tap("toolsButton")
            tap("exportPdfTool")
            verify(!control("exportIncludeQuestion").enabled)

            // 413 too large.
            tap("exportPreview")
            takeExport("preview").reply({error: "too large"}, 413)
            verify(control("exportStatus").text.includes("32 pages") && !control("exportConfirm").enabled)

            // Malformed preview response rejected safely.
            tap("exportPreview")
            takeExport("preview").reply({ticket: "bad", title: "x", pages: 0, byteSize: 10, folderLabel: "My files", previewText: "x"})
            verify(!control("exportConfirm").enabled && control("exportStatus").text.includes("Could not build"))

            // Confirm 410 expired ticket.
            tap("exportPreview")
            takeExport("preview").reply({ticket: t1, title: "Note", pages: 1, byteSize: 1024, folderLabel: "My files", previewText: "Note"})
            tap("exportConfirm")
            takeExport("confirm").reply({error: "expired"}, 410)
            verify(!control("exportConfirm").enabled && control("exportStatus").text.includes("expired"))

            // Switching document discards active ticket and resets sheet.
            tap("exportPreview")
            takeExport("preview").reply({ticket: t2, title: "Note", pages: 1, byteSize: 1024, folderLabel: "My files", previewText: "Note"})
            paper.document = {id: docB, visibleName: "Other book", pageCount: 1}
            const docCancel = takeExport("cancel")
            compare(docCancel.data.ticket, t2)
            docCancel.reply({ok: true})
            verify(!panel.visible && !panel.hasValidPreview)

            // Closing the overlay while a preview ticket is held sends action: "cancel".
            chat.messages = [{role: "user", text: "Q"}, {role: "assistant", text: "A"}]
            tap("toolsButton")
            tap("exportPdfTool")
            tap("exportPreview")
            takeExport("preview").reply({ticket: t3, title: "Note", pages: 1, byteSize: 1024, folderLabel: "My files", previewText: "Note"})
            verify(panel.hasValidPreview)
            chat.opened = false
            const closeCancel = takeExport("cancel")
            compare(closeCancel.data.ticket, t3)
            closeCancel.reply({ok: true})
            verify(!panel.visible && !panel.hasValidPreview)

            // Reopen and verify 409 stale session locks bridge (without sending cancel to changed bridge).
            chat.opened = true
            takeHealth()
            tap("toolsButton")
            tap("exportPdfTool")
            tap("exportPreview")
            takeExport("preview").reply({error: "stale"}, 409)
            compare(chat.bridgeState, "changed")
            verify(!panel.visible && !chat.canSend)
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
            chat.messages = [{role: "user", text: "Q"}, {role: "assistant", text: "Detailed answer for layout verification."}]
            tap("toolsButton")
            tap("exportPdfTool")
            waitForRendering(chat, 60)
            inside("exportCancel")
            inside("exportDisclosure")
            inside("exportTitleDisplay")
            inside("exportEditTitle")
            inside("exportIncludeQuestion")
            inside("exportPreviewBox")
            inside("exportPreview")
            inside("exportConfirm")
            tap("exportEditTitle")
            waitForRendering(chat, 60)
            inside("exportClearTitle")
            inside("exportTitleDone")
            inside("exportTitleKeyboard")
            tap("exportTitleDone")
            tap("exportPreview")
            takeExport("preview").reply({
                ticket: t1, title: "Layout Check PDF", pages: 1, byteSize: 1800,
                folderLabel: "My files", previewText: "Preview body text for e-ink layout."
            })
            waitForRendering(chat, 50)
            inside("exportPreviewMeta")
            tap("exportCancel")
            takeExport("cancel").reply({ok: true})
            verify(!panel.visible)
        }

        function test_hardwareKeyboardAndStaleRelease() {
            takeHealth()
            chat.messages = [{role: "user", text: "Q"}, {role: "assistant", text: "Answer body."}]
            tap("toolsButton")
            tap("exportPdfTool")
            tap("exportEditTitle")
            const text = "Field Summary"
            for (let i = 0; i < text.length; ++i)
                keyClick(text.charAt(i))
            compare(panel.titleText, "Field Summary")
            keyClick(Qt.Key_Return)
            verify(!panel.editingTitle)

            // Preview, then test stale held release on Save new PDF after title edit.
            tap("exportPreview")
            takeExport("preview").reply({
                ticket: t1, title: "Field Summary", pages: 1, byteSize: 1200,
                folderLabel: "My files", previewText: "Field Summary"
            })
            const confirmBtn = control("exportConfirm")
            const held = touchEvent(confirmBtn)
            held.press(0).commit()
            verify(confirmBtn.pressed)
            panel.setTitle("Field Summary 2")
            takeExport("cancel").reply({ok: true})
            held.release(0).commit()
            compare(chat.sent.length, 0, "Stale held Save must not confirm after invalidation")
            keyClick(Qt.Key_Escape)
            verify(!panel.visible)
        }
    }
}
