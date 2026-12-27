// Drive the real panel and wire format without a bridge, accounts or page data.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    width: 1620
    height: 2160
    Item {
        id: host
        readonly property bool rmAllowQtGrab: true
    }
    Component {
        id: panel
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.method = method; xhr.url = url },
                    setRequestHeader: function(name, value) { xhr[name] = value },
                    send: function(body) { xhr.body = body; sent.push(xhr) },
                    abort: function() { xhr.aborted = true },
                    reply: function(status, result) {
                        xhr.status = status
                        xhr.responseText = typeof result === "string" ? result : JSON.stringify(result)
                        xhr.readyState = XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }
    TestCase {
        name: "Providers"
        when: windowShown
        property var chat
        readonly property var requests: chat ? chat.sent : []
        readonly property string first: "0123456789abcdef".repeat(2)
        readonly property string second: "b".repeat(32)

        function init() {
            host.width = 1404
            host.height = 1872
            chat = createTemporaryObject(panel, host)
            compare(requests.length, 0)
            chat.opened = true
            verify(chat.checking)
            compare(requests.length, 1)
        }
        function cleanup() { compare(requests.length, 0, "Unexpected request") }
        function control(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            return item
        }
        function take(method) {
            const xhr = requests.shift()
            verify(!!xhr, "Missing " + method)
            compare(xhr.method, method)
            compare(xhr.url, "http://127.0.0.1:47831" + (method === "GET" ? "/health" : "/v1/chat"))
            if (method === "GET") compare(xhr.body, undefined)
            else compare(xhr["Content-Type"], "application/json")
            return xhr
        }
        function health(provider, session = first) {
            return {ok: true, demo: provider === "demo", provider: provider, session: session}
        }
        function ready(provider, session = first) {
            take("GET").reply(200, health(provider, session))
            verify(!chat.checking)
        }
        function draftWithInk(text) {
            chat.draft = text
            chat.mode = "ink"
            control("inkSurface").addPoint(Qt.point(5, 5), true)
            verify(chat.hasInk)
        }

        function test_labels_data() {
            return [
                {tag: "chatgpt", name: "ChatGPT", status: "Using ChatGPT plan", placeholder: "Message ChatGPT…"},
                {tag: "anthropic", name: "Claude", status: "Using Claude API", placeholder: "Message Claude…"},
                {tag: "demo", name: "Offline demo", status: "Offline demo · No live AI", placeholder: "Try the offline demo…"}
            ]
        }
        function test_labels(row) {
            ready(row.tag)
            compare(control("providerStatus").text, row.status)
            compare(control("draftPlaceholder").text, row.placeholder)
            compare(control("manageUsage").visible, row.tag === "chatgpt")
            chat.draft = "hello"
            mouseClick(control("send"))
            chat.send() // Never queue a second tap while verifying the provider.
            ready(row.tag)
            const post = take("POST")
            compare(JSON.parse(post.body), {session: first, messages: [{role: "user", text: "hello"}]})
            compare(control("chatError").text, "Waiting for " + row.name + "…")
            post.reply(200, {reply: "ok"})
            const label = control("assistantLabel")
            compare(label.text, row.name.toUpperCase())
            verify(label.implicitWidth <= label.parent.width + 1, "Speaker must fit even on a short reply")
        }

        function test_usage_data() { return [{tag: "portrait", w: 1404}, {tag: "paper-pro", w: 1620}] }
        function test_usage(row) {
            host.width = row.w
            host.height = row.w === 1404 ? 1872 : 2160
            ready("chatgpt")
            verify(waitForRendering(chat)) // Let keyboard and action rows lay out before recording positions.
            const button = control("manageUsage")
            const url = control("usageUrl")
            const controls = ["closeChat", "newChat", "attachView", "send", "inkMode", "key_q"]
            const positions = () => controls.map(key => control(key).mapToItem(host, 0, 0))
            const before = positions()
            compare(button.text, "Manage usage")
            verify(!url.visible)
            touchEvent(button).press(0).commit().release(0).commit()
            verify(url.visible && url.contentWidth <= url.width)
            compare(url.text, "https://chatgpt.com/settings/usage")
            compare(url.textFormat, Text.PlainText)
            compare(positions(), before)
            mouseClick(button)
            verify(!url.visible)
            chat.draft = "hello"
            chat.send()
            ready("chatgpt")
            take("POST").reply(429, {error: "ChatGPT usage limit reached. Manage usage: https://example.invalid"})
            compare(control("chatError").text, "ChatGPT usage limit reached.")
            verify(url.visible && button.visible)
            compare(url.text, "https://chatgpt.com/settings/usage")
            compare(positions(), before)
            compare(chat.draft, "hello")
        }

        function test_invalidHealth_data() {
            return [
                {tag: "legacy", info: {ok: true, demo: false}},
                {tag: "malformed", info: "invalid"},
                {tag: "unknown", info: health("<b>ChatGPT</b>")},
                {tag: "not-ready", info: {ok: false, demo: false, provider: "chatgpt", session: first}},
                {tag: "mismatch", info: {ok: true, demo: true, provider: "anthropic", session: first}},
                {tag: "bad-session", info: health("demo", first.toUpperCase())}
            ]
        }
        function test_invalidHealth(row) {
            take("GET").reply(200, row.info)
            compare(control("providerStatus").text, "InkBot bridge unavailable")
            verify(!control("manageUsage").visible)
            chat.draft = "private"
            chat.send()
            take("GET").reply(200, row.info)
            verify(!chat.busy && chat.errorText && !chat.session && !chat.provider)
            compare(chat.draft, "private")
        }

        function test_retry_data() { return test_labels_data() }
        function test_retry(row) {
            take("GET").reply(0, "")
            draftWithInk("private")
            chat.send()
            take("GET").reply(0, "")
            compare(control("send").text, "Retry")
            mouseClick(control("send"))
            ready(row.tag)
            compare(control("providerStatus").text, row.status)
            if (row.tag !== "demo") {
                compare(requests.length, 0, "Retry must not silently send to a live service")
                verify(!chat.busy && chat.hasInk && control("chatError").text.includes(row.name))
                compare(control("send").text, "Send")
                keyClick(Qt.Key_Return, Qt.ControlModifier)
                ready(row.tag)
            }
            const post = take("POST")
            const body = JSON.parse(post.body)
            compare(body.session, first)
            compare(body.messages[0].text, "private")
            compare(body.messages[0].ink.strokes.length, 1)
            post.reply(200, {reply: "ok"})
        }

        function test_reopenOfflineDraft() {
            take("GET").reply(0, "")
            draftWithInk("private")
            chat.opened = false
            chat.opened = true
            ready("chatgpt")
            verify(chat.hasInk && chat.canSend)
            compare(control("providerStatus").text, "Using ChatGPT plan")
            verify(control("chatError").text.includes("Review your draft"))
        }

        function test_changed_data() {
            return [
                {tag: "reopen", old: "demo", next: "chatgpt", session: second},
                {tag: "outage", old: "anthropic", next: "demo", session: second},
                {tag: "provider-only", old: "anthropic", next: "chatgpt", session: first},
                {tag: "restart", old: "chatgpt", next: "chatgpt", session: second},
                {tag: "409", old: "chatgpt", next: "demo", session: second}
            ]
        }
        function test_changed(row) {
            ready(row.old)
            draftWithInk("old message")
            chat.send()
            ready(row.old)
            take("POST").reply(200, {reply: "old answer"})
            draftWithInk("old draft")
            if (row.tag === "outage") {
                chat.send()
                take("GET").reply(0, "")
                compare(control("send").text, "Retry")
            }
            if (row.tag === "reopen") {
                chat.opened = false
                chat.opened = true
            } else {
                chat.attachView = row.tag !== "409"
                chat.send()
            }
            if (row.tag === "409") {
                ready(row.old)
                take("POST").reply(409, {error: "InkBot changed. Reopen the panel and start a new chat."})
            } else ready(row.next, row.session)
            verify(!chat.canSend && !chat.busy && !chat.attachView)
            verify(control("chatError").text.includes("new chat"))
            compare(chat.provider, row.old, "Never relabel an earlier conversation")
            chat.opened = false
            chat.opened = true
            ready(row.next, row.session)
            chat.send()
            mouseClick(control("newChat"))
            compare(requests.length, 0)
            verify(chat.hasInk && chat.draft && chat.messages.length === 2)
            mouseClick(control("newChat"))
            ready(row.next, row.session)
            verify(!chat.hasInk && !chat.draft && !chat.messages.length && !chat.attachView)
            chat.draft = "fresh"
            chat.send()
            ready(row.next, row.session)
            const post = take("POST")
            compare(JSON.parse(post.body), {session: row.session, messages: [{role: "user", text: "fresh"}]})
            post.reply(200, {reply: "ok"})
        }

        function test_latePost() {
            ready("chatgpt")
            chat.draft = "old question"
            chat.send()
            ready("chatgpt")
            const pending = take("POST")
            chat.opened = false
            chat.opened = true
            ready("demo", second)
            verify(!chat.canSend && pending.aborted)
            chat.newChat()
            ready("demo", second)
            chat.draft = "new question"
            pending.reply(200, {reply: "old answer"})
            verify(chat.canSend && !chat.messages.length)
            compare(chat.draft, "new question")
        }

        function test_lateHealth() {
            const firstOpen = take("GET")
            chat.opened = false
            chat.opened = true
            ready("demo")
            firstOpen.reply(200, health("chatgpt"))
            compare(chat.provider, "demo")
            chat.draft = "private"
            chat.send()
            const pending = take("GET")
            chat.opened = false
            pending.reply(200, health("demo"))
            verify(firstOpen.aborted && pending.aborted && !chat.busy)
            compare(chat.draft, "private")
        }
    }
}
