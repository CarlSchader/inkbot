// Script every loopback response. Neither browsing nor changing threads may
// contact a provider, unlock a one-shot grant, or submit a waiting draft.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 2160
    height: 2160
    Item {
        id: host
        readonly property bool rmAllowQtGrab: true
        readonly property var rmSceneView: notebook
        Item {
            id: notebook
            anchors.fill: parent
            property var document
            property int page: 2
            function viewToScene(p) { return p }
        }
    }
    Component {
        id: overlay
        ChatOverlay {
            property var requests: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.method = method; xhr.url = url },
                    setRequestHeader: function(k, v) { xhr[k] = v },
                    send: function(text) { xhr.text = text; requests.push(xhr) },
                    abort: function() { xhr.aborted = true },
                    reply: function(status, data) {
                        xhr.status = status
                        xhr.responseText = JSON.stringify(data)
                        xhr.readyState = XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }
    TestCase {
        name: "Threads"
        when: windowShown
        property var chat
        property var saved
        readonly property string book: "11111111-1111-4111-8111-111111111111"
        readonly property string other: "22222222-2222-4222-8222-222222222222"
        readonly property string pageKey: "33333333-3333-4333-8333-333333333333"
        readonly property string session: "a".repeat(32)
        readonly property string revision: "1".repeat(32)
        readonly property string updated: "2".repeat(32)
        readonly property string active: "b".repeat(32)
        readonly property string old: "c".repeat(32)
        readonly property var pair: [{role: "user", text: "Current"}, {role: "assistant", text: "Answer"}]
        readonly property var sketch: [{role: "user", text: "", ink: {width: 1440, height: 720, strokes: [[[12, 14], [52, 64]]]}},
                                       {role: "assistant", text: "**Sketch answer**"}]
        readonly property var entry: ({current: true, document: "d".repeat(32), title: "Same title", thread: old,
                                       preview: "Ink question", updated: 1770000000000, page: 5, active: false, revision: revision})
        readonly property var foreign: Object.assign({}, entry, {current: false, document: "e".repeat(32), preview: "Other question"})

        function init() {
            host.width = 1404
            host.height = 1872
            notebook.page = 2
            notebook.document = {id: book, visibleName: entry.title, pageCount: 8, idForPage: i => i === 2 ? pageKey : ""}
            chat = createTemporaryObject(overlay, host)
            saved = chat.history
            chat.opened = true
            health()
            load()
        }
        function cleanup() {
            chat.opened = false
            compare(chat.requests.length, 0, "Unexpected history or provider request")
        }
        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function click(item) {
            waitForRendering(chat, 60)
            verify(item.visible && item.enabled, item.objectName)
            const panel = control("chatPanel"), at = item.mapToItem(panel, 0, 0)
            verify(at.x >= -1 && at.y >= -1 && at.x + item.width <= panel.width + 1
                   && at.y + item.height <= panel.height + 1, item.objectName + " outside dock")
            mouseClick(item)
        }
        function tap(name) {
            const item = control(name)
            if (item.sourceSheet && !chat.sheet) tap(item.sourceSheet + "Button")
            click(item)
        }
        function take(path) {
            const xhr = chat.requests.shift()
            verify(!!xhr, "No request: " + path)
            compare(xhr.url, "http://127.0.0.1:47831" + path)
            return xhr
        }
        function health() {
            const xhr = take("/health")
            compare(xhr["X-InkBot-Threads"], "1")
            xhr.reply(200, {ok: true, demo: true, provider: "demo", session: session, history: true, historyThreads: true})
        }
        function request(action, extra = {}, id = book) {
            const xhr = take("/v1/history")
            compare(xhr.method, "POST")
            compare(xhr["Content-Type"], "application/json")
            compare(JSON.parse(xhr.text), Object.assign({action: action, session: session, threads: true, id: id}, extra))
            return xhr
        }
        function load(id = book, messages = pair, rev = revision) {
            request("load", {}, id).reply(200, {remember: true, thread: messages.length ? active : "", messages: messages, revision: rev})
            verify(!saved.error && !saved.pending)
        }
        function list(view, items = [entry], fields = {}, more = false) {
            const pick = view === "documents" || view === "pages"
            request(pick ? view : "list", Object.assign(pick ? {} : {view: view}, fields))
                .reply(200, {items: items, partial: false, more: more})
            compare(control("historyList").count, items.length, view)
        }
        function show(items = [entry]) {
            tap("historyButton")
            list("current", items)
        }
        function row(index = 0) {
            const list = control("historyList")
            tryVerify(() => !!list.itemAtIndex(index), 1000, "Missing local thread row")
            return list.itemAtIndex(index)
        }
        function ref(item) { return {thread: item.thread, revision: item.revision, document: item.document} }
        function open(item = entry) {
            click(row())
            request("preview", ref(item)).reply(200, Object.assign(ref(item), {current: item.current, messages: sketch}))
            compare(control("historyPreview").messages, sketch)
            verify(!control("historyPreview").canJump)
        }

        function test_otherDocument() {
            chat.draft = "Keep me"
            chat.attachView = true
            show()
            tap("historyAll")
            list("all", [foreign, entry])
            open(foreign) // Deliberately identical title, thread and revision.
            verify(control("historyReadOnly").visible)
            for (const name of ["historyDelete", "historyContinue"]) verify(!control(name).visible)
            keyClick(Qt.Key_Return, Qt.ControlModifier)
            tap("historyBack")
            tap("historyDocument")
            list("current")
            tap("historyChooseDocument")
            const group = {document: foreign.document, title: foreign.title + " · Work", current: false, count: 1, updated: foreign.updated}
            list("documents", [group])
            click(row())
            list("document", [foreign], {document: foreign.document})
            verify(row().subtitle.includes(group.title), "Keep the chooser’s disambiguated label")
            open(foreign)
            tap("historyBack")
            tap("historyBack")
            verify(chat.attachView && !saved.editing && saved.thread === active)
            compare(chat.messages, pair)
            compare(chat.draft, "Keep me")
        }

        function test_pages() {
            show()
            tap("historyPage")
            list("page", [entry], {page: 3, pageId: pageKey})
            verify(row().subtitle.includes("Last: p. 5") && row().subtitle.includes("Saved"))
            for (const page of [3, 0]) {
                tap("historyChoosePage")
                list("pages", [{page: page, count: 1, updated: entry.updated}])
                compare(row().text, page ? "Page 3" : "Page unknown")
                click(row())
                const result = page ? entry : Object.assign({}, entry, {page: 0, updated: 0})
                list("page", [result], {page: page})
                if (!page) verify(row().subtitle.includes("Page unknown") && row().subtitle.includes("Date unknown"))
            }
        }

        function test_resume_data() {
            return ["ok", "stale", "wrongThread", "closed", "switched", "signedOut"].map(tag => ({tag: tag}))
        }
        function test_resume(data) {
            chat.draft = "Keep me"
            control("inkSurface").addPoint(Qt.point(5, 10), true)
            show()
            open()
            tap("historyContinue")
            tap("historyCancel")
            compare(chat.messages, pair)
            tap("historyContinue")
            tap("historyConfirm")
            const change = request("resume", {thread: old, revision: revision})
            verify(chat.hasInk && chat.draft && !chat.canSend && !chat.canEdit)
            if (data.tag === "closed") {
                chat.opened = false
                chat.opened = true
                health()
                verify(change.aborted)
            } else if (data.tag === "switched") {
                notebook.document = {id: other, visibleName: entry.title, pageCount: 8}
                load(other, [], updated)
                verify(change.aborted)
            }
            const dirty = [Object.assign({title: "PRIVATE", page: 3, includedView: true}, sketch[0]),
                           Object.assign({sources: ["PRIVATE"], sourcePages: [3]}, sketch[1])]
            change.reply(data.tag === "stale" ? 410 : data.tag === "signedOut" ? 409 : 200,
                         {remember: true, revision: updated, thread: data.tag === "wrongThread" ? active : old, messages: dirty})
            if (data.tag === "switched") {
                verify(!saved.thread && !chat.messages.length && !chat.draft)
            } else if (data.tag === "ok") {
                compare(chat.messages, sketch)
                verify(saved.thread === old && !chat.draft && !chat.hasInk && !saved.editing)
            } else {
                verify(chat.draft && chat.hasInk)
                compare(chat.messages, pair)
                if (data.tag === "signedOut") verify(chat.changed && !saved.available)
                else verify(!!saved.error && saved.thread === active)
            }
        }

        function test_delete_data() {
            return [{tag: "active"}, {tag: "not active"}, {tag: "ack lost"}]
        }
        function test_delete(data) {
            const current = data.tag !== "not active"
            const target = current ? Object.assign({}, entry, {thread: active, active: true}) : entry
            chat.draft = "Unsent"
            show([target])
            open(target)
            tap("historyDelete")
            verify(control("historyStatus").text.includes("can’t be undone"))
            tap("historyCancel")
            compare(chat.messages, pair)
            tap("historyDelete")
            tap("historyConfirm")
            const deletion = request("delete", {thread: target.thread, revision: revision})
            compare(chat.messages, current ? [] : pair)
            deletion.reply(data.tag === "ack lost" ? 0 : 200, {remember: true, revision: updated, thread: current ? "" : active})
            compare(chat.draft, "Unsent")
            compare(chat.messages, current ? [] : pair)
            if (data.tag === "ack lost") verify(!!saved.error)
            else verify(!saved.error && !saved.editing && saved.thread === (current ? "" : active))
        }

        function test_fullNew() {
            chat.draft = "Keep this draft"
            tap("newChat")
            tap("historyConfirm")
            request("new", {revision: revision, thread: active}).reply(507, {error: "PRIVATE"})
            verify(control("historyStatus").text.includes("limit reached") && !saved.error)
            compare(chat.draft, "Keep this draft")
            compare(chat.messages, pair)
            tap("historyManage")
            list("current")
            open()
            tap("historyDelete")
            tap("historyConfirm")
            request("delete", {revision: revision, thread: old}).reply(200, {revision: updated, remember: true, thread: active})
            compare(chat.draft, "Keep this draft")
            compare(chat.messages, pair)
            tap("newChat")
            tap("historyConfirm")
            request("new", {revision: updated, thread: active}).reply(200, {revision: revision, remember: true, thread: ""})
            verify(!chat.draft && !chat.messages.length && !saved.thread && !saved.notice)
        }

        function test_hideDuringErase_data() { return [{tag: "delete"}, {tag: "disable"}] }
        function test_hideDuringErase(data) {
            chat.draft = "Do not send"
            const target = Object.assign({}, entry, {thread: active, active: true})
            show([target])
            if (data.tag === "delete") {
                open(target)
                tap("historyDelete")
            } else {
                tap("historySettings")
                tap("historyToggle")
            }
            tap("historyConfirm")
            const change = request(data.tag, {revision: revision, thread: active})
            chat.opened = false
            chat.opened = true
            health()
            verify(change.aborted)
            change.reply(200, {revision: updated, remember: data.tag === "delete", thread: ""})
            verify(!chat.messages.length && !!saved.error && !chat.requests.length)
            compare(chat.draft, "Do not send")
        }

        function test_unsavedEscape_data() {
            return [{tag: "new", status: 507}, {tag: "reload", status: 507}, {tag: "lost", status: 503}]
        }
        function test_unsavedEscape(data) {
            chat.messages = pair.concat(sketch)
            chat.draft = "Keep this draft"
            saved.append(sketch[0], sketch[1], 3, pageKey)
            request("append", {thread: active, revision: revision, page: 3, pageId: pageKey, messages: sketch}).reply(data.status, {})
            tap("newChat")
            compare(control("historyConfirm").text, data.status === 507 ? "New chat" : "Clear panel only")
            tap("historyCancel")
            tap("historyButton")
            compare(control("historyRetry").text, "Retry save")
            tap("historyReload")
            tap("historyCancel")
            compare(saved.unsaved, sketch)
            compare(chat.messages, pair.concat(sketch))
            compare(chat.draft, "Keep this draft")
            if (data.tag === "new") {
                tap("historyBack")
                tap("newChat")
                tap("historyConfirm")
                const fresh = request("new", {thread: active, revision: revision})
                compare(chat.messages, pair.concat(sketch))
                fresh.reply(200, {thread: "", revision: updated, remember: true})
                verify(!chat.draft && !chat.messages.length && !saved.thread)
            } else {
                tap("historyReload")
                tap("historyConfirm")
                load()
                compare(chat.draft, "Keep this draft")
                compare(chat.messages, pair)
            }
            verify(!saved.error && !saved.editing && !saved.unsaved && !saved.appendRejected)
        }

        function test_savedSpaceRetry() {
            chat.messages = pair.concat(sketch)
            saved.append(sketch[0], sketch[1], 3, pageKey)
            const body = {thread: active, revision: revision, page: 3, pageId: pageKey, messages: sketch}
            request("append", body).reply(507, {})
            notebook.page = 4
            tap("historyButton")
            tap("historyManage")
            list("current")
            open()
            verify(!control("historyContinue").visible)
            tap("historyDelete")
            tap("historyConfirm")
            request("delete", {revision: revision, thread: old}).reply(200, {revision: updated, remember: true, thread: active})
            compare(chat.messages, pair.concat(sketch))
            tap("historyRetry")
            request("append", Object.assign({}, body, {revision: updated})).reply(200, {revision: revision, remember: true, thread: active})
            verify(!saved.error && !saved.unsaved && !saved.editing)
        }

        function test_off() {
            chat.draft = "Unsent"
            show()
            tap("historySettings")
            tap("historyToggle")
            verify(control("historyStatus").text.includes("ALL chats for this document and profile"))
            tap("historyConfirm")
            request("disable", {thread: active, revision: revision}).reply(200, {revision: updated, thread: "", remember: false})
            verify(!chat.messages.length && !saved.remember && chat.draft)
            chat.messages = pair
            saved.append(pair[0], pair[1], 3, pageKey)
            tap("newChat")
            tap("historyCancel")
            show([])
            tap("historySettings")
            tap("historyToggle")
            request("enable", {thread: "", revision: updated}).reply(200, {revision: revision, thread: "", remember: true})
            chat.draft = ""
            tap("newChat")
            verify(control("historyConfirm").visible, "In-memory replies still need confirmation after re-enabling")
            tap("historyConfirm")
            request("new", {thread: "", revision: revision}).reply(200, {revision: updated, thread: "", remember: true})
            verify(!chat.messages.length && !saved.localOnly)
        }

        function batch() {
            const entries = []
            for (let i = 0; i < 16; ++i)
                entries.push(Object.assign({}, entry, {thread: i.toString(16).repeat(32), preview: "Question " + i}))
            return entries
        }

        function test_scrollAndBack() {
            const entries = batch()
            show(entries)
            const view = control("historyList")
            tryVerify(() => view.contentHeight > view.height)
            waitForRendering(chat, 75)
            const finger = touchEvent(view)
            finger.press(0, view, 100, 400).commit()
            finger.move(0, view, 100, 320).commit()
            wait(20) // Give Qt distinct touch frames instead of a single coalesced move.
            finger.move(0, view, 100, 160).commit()
            wait(20)
            finger.move(0, view, 100, 100).commit()
            finger.release(0, view, 100, 100).commit()
            tryVerify(() => view.contentY > 0 && !view.moving)
            verify(!chat.requests.length, "A finger scroll must not open a chat")
            const offset = view.contentY, index = view.indexAt(100, offset + 300)
            click(row(index))
            const selection = ref(entries[index])
            request("preview", selection).reply(200, Object.assign({}, selection, {current: true, messages: pair}))
            tap("historyBack")
            compare(view.contentY, offset)
        }

        function test_pagingAndMalformedData() {
            show()
            tap("historyAll")
            list("all", batch(), {}, true)
            tap("historyNext")
            list("all", [foreign], {offset: 16})
            compare(row().text, foreign.preview)
            tap("historyPrevious")
            request("list", {view: "all", offset: 0}).reply(200, {items: [Object.assign({}, entry, {thread: "bad"})], more: false, partial: false})
            verify(control("historyRefresh").visible && !saved.error)
            tap("historyRefresh")
            list("all", [foreign], {offset: 0})
            click(row())
            request("preview", ref(foreign)).reply(200, Object.assign(ref(foreign), {current: true, messages: sketch}))
            verify(!findChild(chat, "historyPreview") && !control("historyDelete").visible && !saved.error)
            compare(chat.messages, pair)
        }

        function test_staleListOrPreview() {
            tap("historyButton")
            const delayed = request("list", {view: "current"})
            tap("historyBack")
            verify(delayed.aborted && !saved.editing)
            show()
            delayed.reply(200, {items: [foreign], more: false, partial: false})
            compare(row().text, entry.preview)
            click(row())
            request("preview", ref(entry)).reply(410, {error: "PRIVATE"})
            verify(control("historyRefresh").visible && !saved.error && saved.thread === active)
            tap("historyRefresh")
            const stale = Object.assign({}, entry, {revision: updated})
            list("current", [stale])
            open(stale)
            verify(control("historyReadOnly").visible && !control("historyContinue").visible && !control("historyDelete").visible)
            compare(chat.messages, pair)
        }

        function test_latePreview() {
            show()
            click(row())
            const delayed = request("preview", ref(entry))
            tap("historyBack")
            verify(delayed.aborted)
            tap("historyAll")
            list("all", [foreign])
            open(foreign)
            delayed.reply(200, Object.assign(ref(entry), {current: true, messages: pair}))
            verify(control("historyReadOnly").visible && !control("historyDelete").visible)
            compare(control("historyPreview").messages, sketch)
        }

        function test_silentDocument_data() {
            return ["delete", "disable", "continue", "append", "listReply", "previewReply", "resumeReply"].map(tag => ({tag: tag}))
        }
        function test_silentDocument(data) {
            // No documentChanged signal, same object and title. A fresh press
            // on stale UI and an already outstanding reply must both fail shut.
            const op = data.tag
            if (op === "listReply") {
                tap("historyButton")
                const listing = request("list", {view: "current"})
                notebook.document.id = other
                listing.reply(200, {items: [entry], more: false, partial: false})
            } else if (op === "append") {
                notebook.document.id = other
                saved.append(pair[0], pair[1], 3, pageKey)
            } else {
                show()
                if (op === "previewReply") {
                    click(row())
                    const preview = request("preview", ref(entry))
                    notebook.document.id = other
                    preview.reply(200, Object.assign(ref(entry), {current: true, messages: sketch}))
                } else if (op === "resumeReply") {
                    open()
                    tap("historyContinue")
                    const resume = request("resume", {thread: old, revision: revision})
                    notebook.document.id = other
                    resume.reply(200, {remember: true, thread: old, revision: updated, messages: sketch})
                } else {
                    if (op === "disable") {
                        tap("historySettings")
                        tap("historyToggle")
                    } else {
                        open()
                        if (op === "delete") tap("historyDelete")
                    }
                    const button = control(op === "continue" ? "historyContinue" : "historyConfirm")
                    waitForRendering(chat, 60)
                    notebook.document.id = other
                    mouseClick(button)
                }
            }
            verify(!saved.available && !saved.editing && !saved.pending && !chat.messages.length)
            compare(chat.requests.length, 0, "A silent identity change cannot authorize another request")
        }

        function test_heldConfirmation_data() { return ["rotate", "reopen", "other", "revision"].map(tag => ({tag: tag})) }
        function test_heldConfirmation(data) {
            show()
            open()
            tap("historyDelete")
            const button = control("historyConfirm"), finger = touchEvent(button)
            waitForRendering(chat, 75)
            finger.press(0).commit()
            verify(button.pressed)
            if (data.tag === "rotate") {
                host.width = 1872
                host.width = 1404
            } else if (data.tag === "reopen") {
                tap("historyCancel")
                tap("historyDelete")
            } else if (data.tag === "revision") {
                saved.revision = updated
            } else {
                notebook.document = {id: other, visibleName: entry.title, pageCount: 8}
                load(other)
            }
            finger.release(0).commit()
            verify(!saved.pending && !chat.requests.length)
            compare(chat.messages, pair)
        }

        function test_docks_data() {
            return [{tag: "side", w: 480, h: 720}, {tag: "narrow", w: 954, h: 1696},
                    {tag: "short", w: 576, h: 720, bottom: true}, {tag: "landscape", w: 1872, h: 1404, bottom: true}]
        }
        function test_docks(data) {
            host.width = data.w
            host.height = data.h
            chat.bottomDocked = !!data.bottom
            const panel = control("chatPanel")
            panel.widthRatio = panel.heightRatio = 0.1
            const longRow = Object.assign({}, entry, {preview: "<b>Question</b> ".repeat(10), title: "Long title ".repeat(12)})
            show([longRow])
            compare(row().text, longRow.preview)
            verify(control("historyList").height >= row().height)
            open(longRow)
            verify(control("historyPreview").height >= chat.em * 6)
            tap("historyDelete")
            tap("historyCancel")
            tap("historyBack")
            tap("historySettings")
            tap("historyToggle")
            tap("historyCancel")
            tap("historyBack")
            tap("historyBack")
            verify(!saved.editing)
        }
    }
}
