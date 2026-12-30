// Never open the editor or post settings without the disposable Go fixture.
import QtQuick 2.15
import QtTest 1.3
import "../ui"

Item {
    width: 1404
    height: 1872
    ChatOverlay { id: chat }
    TestCase {
        name: "ConnectionsPanel"
        when: windowShown

        function tap(name) {
            const item = findChild(chat, name)
            verify(!!item, name)
            tryVerify(() => item.visible && item.enabled, 3000, name)
            waitForRendering(chat, 60)
            mouseClick(item)
        }

        function openConnections() {
            tap("providerButton")
            verify(chat.showModel && !chat.composing)
            tap("connectionsButton")
            verify(!chat.showModel && !chat.composing)
        }

        function test_switch() {
            const token = Qt.application.arguments.find(s => /^connections-[0-9a-f]{32}$/.test(s))
            if (!token) skip("Run via TestConnectionsPanel")
            const xhr = new XMLHttpRequest()
            xhr.open("GET", "http://127.0.0.1:47831/fixture")
            xhr.send()
            tryVerify(() => xhr.readyState === XMLHttpRequest.DONE, 5000)
            verify(xhr.status === 200 && JSON.parse(xhr.responseText).token === token, "Not the expected fixture")

            chat.opened = true
            tryCompare(chat, "connectionsSupported", true)
            compare(chat.provider, "demo")
            chat.draft = "Prior question"
            const first = chat.session, panel = findChild(chat, "providerPanel")
            openConnections()
            tap("connection_openai")
            tryCompare(panel, "step", "missing")
            tap("connectionNext")
            tryCompare(panel, "step", "model")
            for (const key of "gpt-5") panel.press(key)
            tap("connectionNext")
            tap("connectionNext")
            compare(panel.step, "key")
            for (const index of [0, 30, 1, 31, 4]) tap("privateKey" + index)
            compare(findChild(chat, "connectionField").text, "•••")
            tap("connectionNext")
            tryCompare(panel, "step", "saved")
            compare(chat.provider, "demo")
            compare(chat.draft, "Prior question")
            tap("connectionNext")
            tryCompare(panel, "step", "review")
            tap("connectionNext")
            tryCompare(chat, "provider", "openai")
            tryCompare(chat, "bridgeState", "ready")
            verify(!chat.draft && !chat.messages.length && chat.session !== first)

            // A saved synthetic plan with an expired access token needs
            // neither a browser nor an online refresh until a later Send.
            openConnections()
            tap("connection_chatgpt")
            tryCompare(panel, "step", "review")
            verify(findChild(chat, "connectionInfo").text.includes("saved ChatGPT plan"))
            tap("connectionNext")
            tryCompare(chat, "provider", "chatgpt")
            tryCompare(chat, "bridgeState", "ready")
            openConnections()
            tap("connection_demo")
            tryCompare(panel, "step", "review")
            tap("connectionNext")
            tryCompare(chat, "provider", "demo")
            tryCompare(chat, "bridgeState", "ready")
            verify(chat.session !== first && !chat.messages.length)
            chat.opened = false
        }
    }
}
