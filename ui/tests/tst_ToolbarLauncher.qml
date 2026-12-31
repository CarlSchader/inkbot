// Synthetic DocumentView, uiContainer, duck-typed Toolbar/toolbarLayout and scripted local XHR.
// No tablet captures, firmware files or live bridge.
import QtQuick 2.15
import QtTest 1.3
import ".."

Item {
    id: root
    width: 1404
    height: 1872

    // Mock DocumentView hierarchy matching Paper Pro OS 3.27.1.0 (#137 / #248):
    // chat.parent (Loader) -> chat.parent.parent (DocumentView) -> docRoot.uiContainer.children
    Item {
        id: docRoot
        width: 1404
        height: 1872
        property Item uiContainer: container
        Item {
            id: scene
            anchors.fill: parent
            property var document: ({id: "11111111-1111-4111-8111-111111111111", visibleName: "Notes", pageCount: 4})
            property int page: 0
            property int presses: 0
            readonly property rect pageBorderRect: Qt.rect(0, 0, width, height)
            function viewToScene(p) { return p }
            MouseArea { anchors.fill: parent; onPressed: scene.presses++ }
        }
        Item {
            id: container
            anchors.fill: parent
        }
        Item {
            id: overlayLoader
            anchors.fill: parent
            z: 10000
            readonly property var rmSceneView: scene
            readonly property bool rmAllowQtGrab: true
        }
    }

    Component {
        id: toolbarConfigComponent
        Item {
            property bool expanded: true
            property var toolbarConfiguration: ({side: "left"})
        }
    }

    Component {
        id: toolbarProviderComponent
        Item {
            property bool expanded: true
            property var toolbarProvider: ({kind: "native"})
        }
    }

    // Faithful synthetic replica of Paper Pro OS 3.27.1.0 Toolbar -> railContainer -> toolbarLayout
    // with upper tools, empty flex spacer, bottom 3 tools, dragTarget, close button, and drop zone.
    Component {
        id: realisticRailToolbarComponent
        Item {
            id: tb
            width: docRoot.width
            height: docRoot.height
            property bool expanded: true
            property bool shown: true
            property bool dragging: false
            property var toolbarConfiguration: ({autoRotation: true})
            property var toolbarProvider: ({kind: "native"})
            state: "left"
            property int upperTaps: 0
            property int pageOverviewTaps: 0
            property int tagsTaps: 0
            property int settingsTaps: 0
            property alias railContainerItem: railContainer
            property alias layoutItem: tl
            property alias spacerItemRef: spacer
            property alias closeBtnItem: closeBtn
            property alias upperToolItem: upperTool
            property alias pageOverviewItem: pageOverviewBtn
            property alias tagsItem: tagsBtn
            property alias settingsItem: settingsBtn

            // Helper to simulate Left / Right / Top edge docking, including delayed
            // QQuickGridLayout::updatePolish() spacer resize after horizontal -> vertical drag.
            function dockEdge(edge, deferSpacerPolish) {
                state = edge
                if (edge === "top") {
                    railContainer.x = 0; railContainer.y = 0; railContainer.width = 1292; railContainer.height = 112
                    tl.x = 0; tl.y = 20; tl.width = 1292; tl.height = 92; tl.flow = 0
                    hideBtn.x = 0; hideBtn.y = 0; hideBtn.width = 112; hideBtn.height = 92
                    upperTool.x = 112; upperTool.y = 0; upperTool.width = 784; upperTool.height = 92
                    spacer.x = 896; spacer.y = 0; spacer.width = 60; spacer.height = 92
                    pageOverviewBtn.x = 956; pageOverviewBtn.y = 0; pageOverviewBtn.width = 112; pageOverviewBtn.height = 92
                    tagsBtn.visible = false
                    settingsBtn.x = 1068; settingsBtn.y = 0; settingsBtn.width = 112; settingsBtn.height = 92
                    closeBtn.x = 1292; closeBtn.y = 20
                } else {
                    const rx = edge === "right" ? tb.width - 112 : 0
                    railContainer.x = rx; railContainer.y = 0; railContainer.width = 112; railContainer.height = tb.height
                    tl.x = 0; tl.y = 20; tl.width = 112; tl.height = tb.height - 20; tl.flow = 1
                    hideBtn.x = 0; hideBtn.y = 0; hideBtn.width = 112; hideBtn.height = 92
                    upperTool.x = 0; upperTool.y = 92; upperTool.width = 112; upperTool.height = 896
                    pageOverviewBtn.x = 0; pageOverviewBtn.y = 1516; pageOverviewBtn.width = 112; pageOverviewBtn.height = 112
                    tagsBtn.x = 0; tagsBtn.y = 1628; tagsBtn.width = 112; tagsBtn.height = 112; tagsBtn.visible = tb.expanded
                    settingsBtn.x = 0; settingsBtn.y = 1740; settingsBtn.width = 112; settingsBtn.height = 112
                    closeBtn.x = edge === "right" ? 0 : tb.width - 112; closeBtn.y = 20
                    if (!deferSpacerPolish) {
                        spacer.x = 0; spacer.y = 988; spacer.width = 112; spacer.height = 528
                    }
                }
            }

            function finishSpacerPolish() {
                spacer.x = 0; spacer.y = 988; spacer.width = 112; spacer.height = 528
            }

            Item {
                objectName: "dragTarget"
                x: 0; y: 0; width: 112; height: 112
            }
            Item {
                id: railContainer
                x: 0; y: 0; width: 112; height: tb.height
                Rectangle {
                    anchors.fill: parent
                    color: "white"
                    visible: tb.expanded
                }
                Item {
                    id: tl
                    objectName: "toolbarLayout"
                    x: 0; y: 20; width: 112; height: tb.height - 20
                    property int flow: 1
                    property real rowSpacing: 0
                    Item {
                        id: hideBtn
                        objectName: "hide-show-toolbar-button"
                        x: 0; y: 0; width: 112; height: 92
                        implicitWidth: 112; implicitHeight: 92
                        Rectangle { anchors.fill: parent; color: "transparent" }
                    }
                    Item {
                        id: upperTool
                        objectName: "editingToolLoader_redoButton"
                        x: 0; y: 92; width: 112; height: 896
                        implicitWidth: 112; implicitHeight: 896
                        visible: tb.expanded
                        MouseArea { anchors.fill: parent; onClicked: tb.upperTaps++ }
                    }
                    // Repeater metadata stub (model defined, 0x0) matching xochitl editingTools
                    Item {
                        objectName: "editingTools"
                        property var model: 8
                        x: 0; y: 0; width: 0; height: 0
                    }
                    // Explicit empty flex spacer between upper and bottom 3 tools
                    Item {
                        id: spacer
                        x: 0; y: 988; width: 112; height: 528
                    }
                    Item {
                        id: pageOverviewBtn
                        objectName: "secondaryToolLoader_pageOverviewButton"
                        x: 0; y: 1516; width: 112; height: 112
                        implicitWidth: 112; implicitHeight: 112
                        visible: tb.expanded
                        MouseArea { anchors.fill: parent; onClicked: tb.pageOverviewTaps++ }
                    }
                    Item {
                        id: tagsBtn
                        objectName: "secondaryToolLoader_tagsMenu"
                        x: 0; y: 1628; width: 112; height: 112
                        implicitWidth: 112; implicitHeight: 112
                        visible: tb.expanded
                        MouseArea { anchors.fill: parent; onClicked: tb.tagsTaps++ }
                    }
                    Item {
                        id: settingsBtn
                        objectName: "secondaryToolLoader_settingsMenu"
                        x: 0; y: 1740; width: 112; height: 112
                        implicitWidth: 112; implicitHeight: 112
                        visible: tb.expanded
                        MouseArea { anchors.fill: parent; onClicked: tb.settingsTaps++ }
                    }
                    Item {
                        objectName: "secondaryTools"
                        property var model: 3
                        x: 0; y: 0; width: 0; height: 0
                    }
                }
            }
            Item {
                id: closeBtn
                objectName: "close-documentview-button"
                x: tb.width - 112; y: 20; width: 112; height: 92
                visible: tb.expanded
            }
            // Full-screen drop zone sibling (must NOT trigger false sibling-overlap fail-open!)
            Item {
                anchors.fill: parent
                visible: true
            }
        }
    }

    Component {
        id: handlerSpacerToolbarComponent
        Item {
            width: docRoot.width; height: docRoot.height
            property bool expanded: true
            property var toolbarConfiguration: ({side: "left"})
            Item {
                x: 0; y: 0; width: 112; height: docRoot.height
                Item {
                    objectName: "toolbarLayout"
                    x: 0; y: 20; width: 112; height: docRoot.height - 20
                    property int flow: 1
                    property real rowSpacing: 0
                    Item { x: 0; y: 0; width: 112; height: 988; implicitHeight: 988; Rectangle { anchors.fill: parent } }
                    // Spacer carrying a TapHandler MUST be rejected (strict fail-open)!
                    Item {
                        x: 0; y: 988; width: 112; height: 528
                        TapHandler {}
                    }
                    Item { x: 0; y: 1516; width: 112; height: 112; implicitHeight: 112; Rectangle { anchors.fill: parent } }
                    Item { x: 0; y: 1628; width: 112; height: 112; implicitHeight: 112; Rectangle { anchors.fill: parent } }
                    Item { x: 0; y: 1740; width: 112; height: 112; implicitHeight: 112; Rectangle { anchors.fill: parent } }
                }
            }
        }
    }

    Component {
        id: unrelatedExpandedComponent
        Item {
            property bool expanded: false
        }
    }

    Component {
        id: invalidExpandedComponent
        Item {
            property string expanded: "false"
            property var toolbarConfiguration: ({})
        }
    }

    Component {
        id: overlayComponent
        ChatOverlay {
            property var sent: []
            function createRequest() {
                const xhr = {
                    open: function(method, url) { xhr.method = method; xhr.url = url },
                    setRequestHeader: function(name, value) { xhr[name] = value },
                    send: function(body) { xhr.body = body; sent.push(xhr) },
                    abort: function() { xhr.aborted = true },
                    reply: function(value, status = 200) {
                        xhr.status = status
                        xhr.responseText = typeof value === "string" ? value : JSON.stringify(value)
                        xhr.readyState = XMLHttpRequest.DONE
                        xhr.onreadystatechange()
                    }
                }
                return xhr
            }
        }
    }

    TestCase {
        name: "ToolbarLauncher"
        when: windowShown
        readonly property string session: "a".repeat(32)
        readonly property var sideLayout: ({dock: "side", side: 0, bottom: 0})
        readonly property var cornerDefault: ({hideWithToolbar: false, placement: "corner"})
        readonly property var cornerHide: ({hideWithToolbar: true, placement: "corner"})
        readonly property var railMode: ({hideWithToolbar: true, placement: "rail"})

        function init() {
            docRoot.width = 1404
            docRoot.height = 1872
            docRoot.uiContainer = container
            scene.presses = 0
            scene.page = 0
        }

        function makeEnv(toolbarComp) {
            const bar = toolbarComp ? createTemporaryObject(toolbarComp, container) : null
            const chat = createTemporaryObject(overlayComponent, overlayLoader)
            verify(!!chat)
            return {bar: bar, chat: chat}
        }

        function control(chat, name) {
            const item = findChild(chat, name)
            verify(!!item, "Missing " + name)
            return item
        }

        function take(chat, path) {
            tryVerify(() => chat.sent.length > 0, 1000, "Missing request for " + path)
            const xhr = chat.sent.shift()
            compare(xhr.url, "http://127.0.0.1:47831" + path)
            compare(xhr.method, path === "/health" ? "GET" : "POST")
            if (xhr.method === "POST") compare(xhr["Content-Type"], "application/json")
            return xhr
        }

        function replyHealth(chat, launcher, extra = {}) {
            const xhr = take(chat, "/health")
            compare(xhr["X-InkBot-Launcher"], "2")
            compare(xhr["X-InkBot-Layout"], "1")
            const info = {
                ok: true, session: session, demo: true, provider: "demo",
                version: "0.20.0", updates: false,
                layout: sideLayout
            }
            if (launcher !== undefined) info.launcher = launcher
            xhr.reply(Object.assign(info, extra))
        }

        function tap(chat, name) {
            const item = control(chat, name)
            if (item.sourceSheet && !chat.sheet) tap(chat, item.sourceSheet + "Button")
            waitForRendering(chat, 45)
            verify(item.visible && item.enabled, "Cannot tap " + name)
            mouseClick(item)
        }

        function test_defaultOff_data() {
            return [{tag: "toolbarConfiguration", comp: toolbarConfigComponent},
                    {tag: "toolbarProvider", comp: toolbarProviderComponent},
                    {tag: "realisticRail", comp: realisticRailToolbarComponent}]
        }
        function test_defaultOff(row) {
            const env = makeEnv(row.comp)
            const chat = env.chat, bar = env.bar
            const tab = control(chat, "chatTab")
            const rail = control(chat, "chatRailTab")
            const probe = take(chat, "/health")
            compare(probe["X-InkBot-Launcher"], "2")
            probe.reply({ok: true, session: session, demo: true, provider: "demo", launcher: cornerDefault})

            verify(chat.nativeToolbarDetected, "Expected duck-typed Toolbar to be detected")
            compare(chat.hideLauncherWithToolbar, false)
            compare(chat.launcherPlacement, "corner")
            verify(tab.visible && !rail.visible)

            bar.expanded = false
            compare(chat.nativeToolbarExpanded, false)
            verify(tab.visible && !rail.visible, "Default OFF must keep corner launcher visible when toolbar collapses")

            bar.expanded = true
            compare(chat.nativeToolbarExpanded, true)
            verify(tab.visible && !rail.visible)
            compare(chat.sent.length, 0)
        }

        function test_optInCornerSyncAndNeverUsesVisible_data() {
            return [{tag: "toolbarConfiguration", comp: toolbarConfigComponent},
                    {tag: "toolbarProvider", comp: toolbarProviderComponent}]
        }
        function test_optInCornerSyncAndNeverUsesVisible(row) {
            const env = makeEnv(row.comp)
            const chat = env.chat, bar = env.bar
            const tab = control(chat, "chatTab")
            const rail = control(chat, "chatRailTab")

            chat.opened = true
            replyHealth(chat, cornerDefault)
            compare(chat.launcherAvailable, true)
            compare(chat.hideLauncherWithToolbar, false)
            compare(chat.launcherPlacement, "corner")

            tap(chat, "menuButton")
            const toggle = control(chat, "launcherToggle")
            verify(toggle.visible && toggle.enabled && !toggle.selected)
            compare(toggle.text, "Launcher: Top right (always)")

            // Cycle 1: Top right (always) -> Top right (hide with toolbar)
            tap(chat, "launcherToggle")
            compare(chat.hideLauncherWithToolbar, true)
            compare(chat.launcherPlacement, "corner")
            compare(toggle.text, "Launcher: Top right (hide with toolbar)")
            verify(toggle.selected)

            const saveReq = take(chat, "/v1/launcher")
            compare(JSON.parse(saveReq.body), {session: session, hideWithToolbar: true, placement: "corner"})
            saveReq.reply(cornerHide)
            verify(!chat.launcherSaving && !chat.launcherError)

            tap(chat, "sheetBack")
            tap(chat, "closeChat")
            verify(!chat.opened && tab.visible && !rail.visible)

            // In corner-hide mode, Toolbar.visible MUST NOT hide the corner launcher while expanded is true.
            bar.visible = false
            verify(tab.visible, "Corner hide mode must never bind to Toolbar.visible")
            bar.visible = true
            verify(tab.visible)

            const cx = Math.round(tab.x + tab.width / 2)
            const cy = Math.round(tab.y + tab.height / 2)
            bar.expanded = false
            verify(!tab.visible && !rail.visible)
            compare(scene.presses, 0)
            mouseClick(scene, cx, cy)
            compare(scene.presses, 1)
            verify(!chat.opened)

            bar.expanded = true
            verify(tab.visible)
            mouseClick(tab)
            verify(chat.opened)
            compare(scene.presses, 1)
            replyHealth(chat, cornerHide)
            chat.opened = false
            compare(chat.sent.length, 0)
        }

        function test_inRailPlacementTapCollapsePageOverviewAndMenuCycle() {
            const env = makeEnv(realisticRailToolbarComponent)
            const chat = env.chat, bar = env.bar
            const tab = control(chat, "chatTab")
            const rail = control(chat, "chatRailTab")

            // Open InkBot and cycle Menu: always -> hide-with-toolbar -> rail
            chat.opened = true
            replyHealth(chat, cornerDefault)
            verify(chat.nativeToolbarRailAvailable)

            tap(chat, "menuButton")
            const toggle = control(chat, "launcherToggle")
            compare(toggle.text, "Launcher: Top right (always)")
            tap(chat, "launcherToggle")
            take(chat, "/v1/launcher").reply(cornerHide)
            compare(toggle.text, "Launcher: Top right (hide with toolbar)")

            tap(chat, "launcherToggle")
            compare(chat.launcherPlacement, "rail")
            compare(chat.hideLauncherWithToolbar, true)
            compare(toggle.text, "Launcher: In toolbar rail")
            verify(toggle.detail.includes("Square button"))
            const railSave = take(chat, "/v1/launcher")
            compare(JSON.parse(railSave.body), {session: session, hideWithToolbar: true, placement: "rail"})
            railSave.reply(railMode)

            tap(chat, "sheetBack")
            tap(chat, "closeChat")

            // In-rail square button positioned directly above bottom 3 tools, corner tab hidden!
            verify(!chat.opened && !tab.visible && rail.visible && chat.nativeToolbarRailActive)
            compare(rail.x, 0)
            compare(rail.y, 1424)
            compare(rail.width, 112)
            compare(rail.height, 112)

            // Verify zero displacement of native tools
            compare(bar.pageOverviewItem.y, 1516)
            compare(bar.tagsItem.y, 1628)
            compare(bar.settingsItem.y, 1740)

            // Tapping native bottom tools (including 8px below rail bottom edge) & upper tools has ZERO interception
            mouseClick(docRoot, 56, 1544) // 8px below rail (1424+112=1536) -> hits pageOverviewButton!
            compare(bar.pageOverviewTaps, 1)
            verify(!chat.opened)
            mouseClick(docRoot, 56, 1704) // tagsMenu
            compare(bar.tagsTaps, 1)
            verify(!chat.opened)
            mouseClick(docRoot, 56, 1816) // settingsMenu
            compare(bar.settingsTaps, 1)
            verify(!chat.opened)
            mouseClick(docRoot, 56, 952) // redoButton directly above spacer
            compare(bar.upperTaps, 1)
            verify(!chat.opened)

            // Tapping the in-rail InkBot button opens InkBot without leaking to canvas or native tools
            mouseClick(rail)
            verify(chat.opened && !rail.visible && !tab.visible)
            compare(scene.presses, 0)
            compare(bar.pageOverviewTaps, 1)
            replyHealth(chat, railMode)
            tap(chat, "closeChat")
            verify(!chat.opened && rail.visible && !tab.visible)

            // Collapsing toolbar hides rail cleanly without flashing corner tab; tapping vacated slot reaches canvas
            bar.expanded = false
            verify(!rail.visible && !tab.visible, "Collapsed rail must hide both rail and corner launchers")
            mouseClick(docRoot, 56, 1480)
            verify(!chat.opened)
            compare(scene.presses, 1)
            bar.expanded = true
            verify(rail.visible && !tab.visible, "Expanding toolbar restores rail button synchronously")

            // Page Overview / Typing OSK sets Toolbar.visible = false while expanded stays true -> hides BOTH cleanly
            bar.visible = false
            bar.shown = false
            verify(!rail.visible && !tab.visible, "Page Overview / OSK hiding Toolbar must hide rail without flashing corner")
            bar.visible = true
            bar.shown = true
            verify(rail.visible && !tab.visible, "Leaving Page Overview / OSK restores rail button cleanly")

            // Dragging toolbar hides rail cleanly without flashing corner mid-drag
            bar.dragging = true
            tryVerify(() => !rail.visible && !tab.visible)
            bar.dragging = false
            tryVerify(() => rail.visible && !tab.visible)

            // Stale held press on rail button invalidated when toolbar collapses
            waitForRendering(chat, 50)
            const held = touchEvent(rail)
            held.press(0).commit()
            verify(rail.pressed)
            bar.expanded = false
            verify(!rail.visible && !rail.pressed)
            bar.expanded = true
            verify(rail.visible)
            held.release(0).commit()
            verify(!chat.opened, "Stale held press on rail button must not open InkBot")

            // 3rd cycle tap returns cleanly from rail -> Top right (always)
            mouseClick(rail)
            replyHealth(chat, railMode)
            tap(chat, "launcherToggle")
            compare(chat.launcherPlacement, "corner")
            compare(chat.hideLauncherWithToolbar, false)
            compare(control(chat, "launcherToggle").text, "Launcher: Top right (always)")
            const resetReq = take(chat, "/v1/launcher")
            compare(JSON.parse(resetReq.body), {session: session, hideWithToolbar: false, placement: "corner"})
            resetReq.reply(cornerDefault)
            tap(chat, "sheetBack")
            tap(chat, "closeChat")
            verify(!chat.opened && tab.visible && !rail.visible)
            compare(chat.sent.length, 0)
        }

        function test_railDragFailOpenAndSpacerPostPolishRecovery() {
            const env = makeEnv(realisticRailToolbarComponent)
            const chat = env.chat, bar = env.bar
            const tab = control(chat, "chatTab")
            const rail = control(chat, "chatRailTab")

            const probe = take(chat, "/health")
            probe.reply({ok: true, session: session, demo: true, provider: "demo", launcher: railMode})
            verify(rail.visible && !tab.visible)
            compare(rail.x, 0); compare(rail.y, 1424)

            // 1) Left -> Top horizontal bar (flow=0, 60px gap): MUST strictly fail open to corner tab!
            bar.dockEdge("top", false)
            tryVerify(() => !rail.visible && tab.visible && !chat.nativeToolbarRailAvailable, 1000,
                      "Horizontal top toolbar must strictly fail open to corner launcher")

            // 2) Top -> Right vertical bar WITH deferred QQuickGridLayout::updatePolish() spacer resize!
            // Initially spacer still has stale horizontal width=60 while toolbarLayout is vertical 112x1852.
            bar.dockEdge("right", true)
            wait(20)
            verify(!rail.visible && tab.visible, "Stale spacer width must fail open until GridLayout polishes")

            // Now GridLayout finishes updatePolish() and resizes ONLY spacerItem to 112x528!
            // Persistent Connections on spacerItem MUST wake recomputeRail() reactively (zero timers)!
            bar.finishSpacerPolish()
            tryVerify(() => rail.visible && !tab.visible && rail.x === 1292 && rail.y === 1424, 1000,
                      "Persistent spacerItem Connections must recover rail button after post-polish resize")

            // Tapping right-rail InkBot button opens InkBot cleanly
            mouseClick(rail)
            verify(chat.opened)
            replyHealth(chat, railMode)
            tap(chat, "closeChat")
            verify(rail.visible && !tab.visible && rail.x === 1292)

            // 3) Right -> Left vertical bar tracks seamlessly back to x=0
            bar.dockEdge("left", false)
            tryVerify(() => rail.visible && !tab.visible && rail.x === 0 && rail.y === 1424, 1000)
            compare(chat.sent.length, 0)
        }

        function test_railStrictFailOpenEdgeCases() {
            // A) Tight gap (< slot + 16, simulating ungrouped 8-tool Landscape Notebook with 60px spacer)
            const env = makeEnv(realisticRailToolbarComponent)
            const chat = env.chat, bar = env.bar
            const tab = control(chat, "chatTab")
            const rail = control(chat, "chatRailTab")
            take(chat, "/health").reply({ok: true, session: session, demo: true, provider: "demo", launcher: railMode})
            verify(rail.visible && !tab.visible)

            bar.upperToolItem.height = 1364 // upper bottom = 20 + 92 + 1364 = 1476; lowerTop = 1536 -> 60px gap!
            bar.spacerItemRef.y = 1456
            bar.spacerItemRef.height = 60
            tryVerify(() => !rail.visible && tab.visible && !chat.nativeToolbarRailAvailable, 1000,
                      "Gap < slot + 16 (60px tight landscape) must strictly fail open")

            // Restore spacious gap -> rail returns cleanly
            bar.upperToolItem.height = 896
            bar.spacerItemRef.y = 988
            bar.spacerItemRef.height = 528
            tryVerify(() => rail.visible && !tab.visible, 1000)

            // B) Non-fullscreen sibling overlapping candidate slot (e.g. close button moved over rail slot)
            bar.closeBtnItem.x = 0
            bar.closeBtnItem.y = 1440
            // Trigger recompute via layout/toolbar geometry notification
            bar.spacerItemRef.y = 989
            bar.spacerItemRef.y = 988
            tryVerify(() => !rail.visible && tab.visible, 1000,
                      "Sibling overlapping candidate rail slot must fail open")
            bar.closeBtnItem.x = 1292
            bar.closeBtnItem.y = 20
            bar.spacerItemRef.y = 989
            bar.spacerItemRef.y = 988
            tryVerify(() => rail.visible && !tab.visible, 1000)

            // C) Destroying toolbar while hidden in Page Overview MUST fail open to corner tab!
            bar.visible = false
            verify(!rail.visible && !tab.visible)
            bar.destroy()
            tryVerify(() => !chat.nativeToolbarDetected && !rail.visible && tab.visible, 1000,
                      "Destroying toolbar while in Page Overview must fail open")
            compare(chat.sent.length, 0)

            // D) Spacer containing a TapHandler MUST be rejected (strict fail-open)
            const envH = makeEnv(handlerSpacerToolbarComponent)
            const chatH = envH.chat
            take(chatH, "/health").reply({ok: true, session: session, demo: true, provider: "demo", launcher: railMode})
            verify(!chatH.nativeToolbarRailAvailable)
            verify(!control(chatH, "chatRailTab").visible)
            verify(control(chatH, "chatTab").visible, "Spacer with TapHandler must fail open to corner tab")
            compare(chatH.sent.length, 0)
        }

        function test_coldStartProbeBeforeOpen_data() {
            return [{tag: "saved-hide-collapsed", expanded: false, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo", launcher: {hideWithToolbar: true, placement: "corner"}},
                     wantHide: true, wantPlace: "corner", wantTab: false, wantRail: false},
                    {tag: "saved-hide-expanded", expanded: true, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo", launcher: {hideWithToolbar: true, placement: "corner"}},
                     wantHide: true, wantPlace: "corner", wantTab: true, wantRail: false},
                    {tag: "saved-rail-expanded", expanded: true, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo", launcher: {hideWithToolbar: true, placement: "rail"}},
                     wantHide: true, wantPlace: "rail", wantTab: false, wantRail: true},
                    {tag: "saved-rail-collapsed", expanded: false, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo", launcher: {hideWithToolbar: true, placement: "rail"}},
                     wantHide: true, wantPlace: "rail", wantTab: false, wantRail: false},
                    {tag: "offline-fail-open", expanded: false, status: 0, reply: "",
                     wantHide: false, wantPlace: "corner", wantTab: true, wantRail: false},
                    {tag: "legacy-v1-shape-fail-open", expanded: false, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo", launcher: {hideWithToolbar: true}},
                     wantHide: false, wantPlace: "corner", wantTab: true, wantRail: false},
                    {tag: "invalid-rail-without-hide-fail-open", expanded: true, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo", launcher: {hideWithToolbar: false, placement: "rail"}},
                     wantHide: false, wantPlace: "corner", wantTab: true, wantRail: false},
                    {tag: "unknown-placement-fail-open", expanded: true, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo", launcher: {hideWithToolbar: true, placement: "left"}},
                     wantHide: false, wantPlace: "corner", wantTab: true, wantRail: false},
                    {tag: "extra-field-fail-open", expanded: false, status: 200,
                     reply: {ok: true, session: "a".repeat(32), demo: true, provider: "demo", launcher: {hideWithToolbar: true, placement: "rail", extra: 1}},
                     wantHide: false, wantPlace: "corner", wantTab: true, wantRail: false},
                    {tag: "bad-session-fail-open", expanded: false, status: 200,
                     reply: {ok: true, session: "not-hex", demo: true, provider: "demo", launcher: {hideWithToolbar: true, placement: "rail"}},
                     wantHide: false, wantPlace: "corner", wantTab: true, wantRail: false}]
        }
        function test_coldStartProbeBeforeOpen(row) {
            const env = makeEnv(realisticRailToolbarComponent)
            env.bar.expanded = row.expanded
            const chat = env.chat, tab = control(chat, "chatTab"), rail = control(chat, "chatRailTab")
            verify(tab.visible && !rail.visible)
            const probe = take(chat, "/health")
            compare(probe["X-InkBot-Launcher"], "2")
            compare(probe["X-InkBot-Updates"], undefined)
            probe.reply(row.reply, row.status)
            compare(chat.hideLauncherWithToolbar, row.wantHide)
            compare(chat.launcherPlacement, row.wantPlace)
            compare(tab.visible, row.wantTab)
            compare(rail.visible, row.wantRail)
            if (row.wantPlace === "rail" && !row.expanded) {
                env.bar.expanded = true
                verify(rail.visible && !tab.visible, "Expanding cold-start collapsed rail must reveal rail button without flashing corner")
            } else if (row.wantHide && !row.expanded) {
                env.bar.expanded = true
                verify(tab.visible && !rail.visible)
            }
            compare(chat.sent.length, 0)
        }

        function test_strictFailOpenMissingHierarchy() {
            const standalone = createTemporaryObject(overlayComponent, root)
            standalone.hideLauncherWithToolbar = true
            standalone.launcherPlacement = "rail"
            verify(!standalone.nativeToolbarDetected && !standalone.nativeToolbarRailAvailable)
            verify(standalone.nativeToolbarExpanded)
            verify(control(standalone, "chatTab").visible && !control(standalone, "chatRailTab").visible)
            wait(10)
            compare(standalone.sent.length, 0, "Must not probe when no native toolbar is detected")

            docRoot.uiContainer = null
            const chatNoContainer = createTemporaryObject(overlayComponent, overlayLoader)
            chatNoContainer.hideLauncherWithToolbar = true
            chatNoContainer.launcherPlacement = "rail"
            verify(!chatNoContainer.nativeToolbarDetected)
            verify(control(chatNoContainer, "chatTab").visible && !control(chatNoContainer, "chatRailTab").visible)

            docRoot.uiContainer = container
            createTemporaryObject(unrelatedExpandedComponent, container)
            createTemporaryObject(invalidExpandedComponent, container)
            const chatNoToolbar = createTemporaryObject(overlayComponent, overlayLoader)
            chatNoToolbar.hideLauncherWithToolbar = true
            chatNoToolbar.launcherPlacement = "rail"
            verify(!chatNoToolbar.nativeToolbarDetected)
            verify(control(chatNoToolbar, "chatTab").visible && !control(chatNoToolbar, "chatRailTab").visible)

            chatNoToolbar.opened = true
            replyHealth(chatNoToolbar, railMode)
            tap(chatNoToolbar, "menuButton")
            const toggle = control(chatNoToolbar, "launcherToggle")
            verify(toggle.visible && toggle.detail.includes("stays visible"))
            chatNoToolbar.opened = false
            verify(control(chatNoToolbar, "chatTab").visible && !control(chatNoToolbar, "chatRailTab").visible)
            compare(chatNoToolbar.sent.length, 0)
        }

        function test_strictFailOpenAmbiguousAndDynamicRemoval() {
            const env = makeEnv(realisticRailToolbarComponent)
            const bar1 = env.bar, chat = env.chat
            const tab = control(chat, "chatTab"), rail = control(chat, "chatRailTab")

            take(chat, "/health").reply({ok: true, session: session, demo: true, provider: "demo", launcher: railMode})
            verify(chat.nativeToolbarDetected && rail.visible && !tab.visible)

            const bar2 = createTemporaryObject(toolbarProviderComponent, container)
            bar2.expanded = false
            tryVerify(() => !chat.nativeToolbarDetected)
            verify(chat.nativeToolbarExpanded && tab.visible && !rail.visible,
                   "Ambiguous toolbar (2 matching children) must fail open to corner tab")

            bar2.destroy()
            tryVerify(() => chat.nativeToolbarDetected && rail.visible && !tab.visible)

            docRoot.uiContainer = null
            tryVerify(() => !chat.nativeToolbarDetected && tab.visible && !rail.visible)
            docRoot.uiContainer = container
            tryVerify(() => chat.nativeToolbarDetected && rail.visible && !tab.visible)

            bar1.destroy()
            tryVerify(() => !chat.nativeToolbarDetected && tab.visible && !rail.visible)
            compare(chat.sent.length, 0)
        }

        function test_panelOpenNeverLockedOutOnToolbarCollapseInRailMode() {
            const env = makeEnv(realisticRailToolbarComponent)
            const chat = env.chat, bar = env.bar
            const tab = control(chat, "chatTab"), rail = control(chat, "chatRailTab")
            const panel = control(chat, "chatPanel")

            chat.opened = true
            replyHealth(chat, railMode)
            verify(chat.opened && panel.visible && !tab.visible && !rail.visible)

            // Collapsing or hiding the native toolbar while panel is open MUST NOT close or disable the panel.
            bar.expanded = false
            verify(chat.opened && panel.visible, "Collapsing toolbar must never close an open panel")
            verify(control(chat, "closeChat").visible && control(chat, "closeChat").enabled)
            verify(control(chat, "menuButton").visible && control(chat, "menuButton").enabled)
            chat.draft = "Still usable"
            verify(chat.canSend)

            tap(chat, "closeChat")
            verify(!chat.opened && !panel.visible && !tab.visible && !rail.visible)

            bar.expanded = true
            verify(rail.visible && !tab.visible)
            mouseClick(rail)
            verify(chat.opened && panel.visible)
            replyHealth(chat, railMode)

            // Cycling back to Top right (always) while collapsed guarantees corner launcher appears on close.
            bar.expanded = false
            tap(chat, "launcherToggle")
            take(chat, "/v1/launcher").reply(cornerDefault)
            tap(chat, "sheetBack")
            tap(chat, "closeChat")
            verify(!chat.opened && tab.visible && !rail.visible)
            compare(chat.sent.length, 0)
        }

        function test_errorsLegacyCoalescingAndLayoutIsolation() {
            const env = makeEnv(realisticRailToolbarComponent)
            const chat = env.chat

            // Legacy bridge without launcher v2 field -> local-only session fallback with clear error.
            chat.opened = true
            replyHealth(chat, undefined)
            verify(!chat.launcherAvailable && !chat.hideLauncherWithToolbar && chat.launcherPlacement === "corner")
            tap(chat, "launcherToggle")
            verify(chat.hideLauncherWithToolbar && chat.launcherPlacement === "corner" && !!chat.launcherError && !chat.launcherSaving)
            compare(chat.sent.length, 0, "Must not POST /v1/launcher to legacy bridge")
            tap(chat, "sheetBack")
            verify(control(chat, "chatError").text.includes("panel only"))

            // Reconnect to v2-capable bridge: dirty unsaved local choice is preserved across health refresh.
            chat.opened = false
            chat.opened = true
            replyHealth(chat, cornerDefault)
            verify(chat.hideLauncherWithToolbar && chat.launcherPlacement === "corner" && chat.launcherAvailable)

            // Coalesce rapid toggles while first save is in flight:
            // Current state is corner-hide -> tap -> rail (in flight) -> tap (always) -> tap (hide) -> tap (rail)
            tap(chat, "launcherToggle") // -> rail (POST #1)
            const first = take(chat, "/v1/launcher")
            compare(JSON.parse(first.body), {session: session, hideWithToolbar: true, placement: "rail"})
            tap(chat, "launcherToggle") // -> always (queued)
            tap(chat, "launcherToggle") // -> hide (queued)
            tap(chat, "launcherToggle") // -> rail (queued)
            compare(chat.sent.length, 0)
            first.reply(railMode)
            const second = take(chat, "/v1/launcher")
            compare(JSON.parse(second.body), {session: session, hideWithToolbar: true, placement: "rail"})
            second.reply(railMode)
            verify(!chat.launcherSaving && !chat.launcherError && chat.launcherPlacement === "rail")

            // Layout save remains strictly 3 fields and independent of launcher setting.
            tap(chat, "dockToggle")
            const layoutReq = take(chat, "/v1/layout")
            compare(JSON.parse(layoutReq.body), {session: session, dock: "bottom", side: 0, bottom: 0})
            layoutReq.reply({dock: "bottom", side: 0, bottom: 0})
            verify(!chat.layoutSaving && !chat.layoutError)

            // 503 failure keeps local choice and surfaces error cleanly.
            tap(chat, "launcherToggle") // -> always
            take(chat, "/v1/launcher").reply({error: "disk"}, 503)
            verify(!chat.hideLauncherWithToolbar && chat.launcherPlacement === "corner" && !!chat.launcherError && !chat.launcherSaving)

            // 409 session mismatch triggers bridgeChanged().
            tap(chat, "launcherToggle")
            take(chat, "/v1/launcher").reply({}, 409)
            verify(chat.changed && !chat.launcherAvailable && !chat.launcherSaving && !chat.canSend)

            chat.opened = false
            compare(chat.sent.length, 0)
        }

        function test_deferredWhileReplyingAndPenDown() {
            const env = makeEnv(realisticRailToolbarComponent)
            const chat = env.chat
            chat.opened = true
            replyHealth(chat, cornerHide)

            chat.draft = "Question"
            chat.send()
            replyHealth(chat, railMode)
            compare(chat.launcherPlacement, "corner", "Send preflight must not flip launcher setting")
            const chatReq = take(chat, "/v1/chat")

            tap(chat, "launcherToggle") // -> rail (queued while chat in flight)
            verify(chat.launcherPlacement === "rail" && chat.launcherSaving && !chat.sent.length)
            tap(chat, "sheetBack")

            tap(chat, "inkMode")
            const pad = control(chat, "inkSurface")
            mousePress(pad, 25, 25)
            chatReq.reply({reply: "Offline demo: received your text."})
            wait(160)
            const sentWhilePenDown = chat.sent.length > 0
            verify(chat.penDown)
            mouseRelease(pad, 60, 40)
            verify(!sentWhilePenDown, "Deferred launcher save must wait for pen-up")
            const saveReq = take(chat, "/v1/launcher")
            compare(JSON.parse(saveReq.body), {session: session, hideWithToolbar: true, placement: "rail"})
            saveReq.reply(railMode)
            verify(!chat.launcherSaving && !chat.launcherError)

            chat.opened = false
            compare(chat.sent.length, 0)
        }

        function test_staleReleaseGuardOnLauncherToggle() {
            const env = makeEnv(toolbarConfigComponent)
            const chat = env.chat
            chat.opened = true
            replyHealth(chat, cornerDefault)
            tap(chat, "menuButton")
            const toggle = control(chat, "launcherToggle")
            waitForRendering(chat, 50)
            const held = touchEvent(toggle)
            held.press(0).commit()
            verify(toggle.pressed)
            tap(chat, "sheetBack")
            tap(chat, "menuButton")
            held.release(0).commit()
            compare(chat.hideLauncherWithToolbar, false, "Stale held press must not toggle launcher setting")
            compare(chat.launcherPlacement, "corner")
            compare(chat.sent.length, 0)
            chat.opened = false
        }

        function test_menuFitAcrossProfiles_data() {
            return [{tag: "portrait-side", w: 1404, h: 1872, bottom: false},
                    {tag: "landscape-bottom", w: 1872, h: 1404, bottom: true},
                    {tag: "move-side", w: 954, h: 1696, bottom: false},
                    {tag: "move-bottom", w: 1696, h: 954, bottom: true},
                    {tag: "compact-side", w: 480, h: 720, bottom: false},
                    {tag: "small-wide-bottom", w: 800, h: 600, bottom: true}]
        }
        function test_menuFitAcrossProfiles(row) {
            docRoot.width = row.w
            docRoot.height = row.h
            try {
                const env = makeEnv(realisticRailToolbarComponent)
                const chat = env.chat
                chat.opened = true
                replyHealth(chat, cornerDefault)
                chat.bottomDocked = row.bottom
                tap(chat, "menuButton")
                const panel = control(chat, "chatPanel")
                const toggle = control(chat, "launcherToggle")
                const p = toggle.mapToItem(panel, 0, 0)
                verify(toggle.visible && toggle.width > 0 && toggle.height > 0
                       && p.x >= -1 && p.y >= -1
                       && p.x + toggle.width <= panel.width + 1
                       && p.y + toggle.height <= panel.height + 1,
                       "launcherToggle outside panel in " + row.tag)
                chat.opened = false
                compare(chat.sent.length, 0)
            } finally {
                docRoot.width = 1404
                docRoot.height = 1872
            }
        }

        Component {
            id: realLoaderComponent
            Loader {
                anchors.fill: parent
                z: 10000
                readonly property var rmSceneView: scene
                readonly property bool rmAllowQtGrab: true
                sourceComponent: overlayComponent
            }
        }

        function test_realLoaderHierarchy() {
            // Mirrors tablet/inkbot.qmd: DocumentView -> Loader { z: 10000; source: "ChatOverlay.qml" }
            const bar = createTemporaryObject(realisticRailToolbarComponent, container)
            const ldr = createTemporaryObject(realLoaderComponent, docRoot)
            tryCompare(ldr, "status", Loader.Ready, 2000)
            const chat = ldr.item
            verify(!!chat)
            tryVerify(() => chat.nativeToolbarDetected && chat.nativeToolbarRailAvailable, 1000,
                      "Real Loader must detect DocumentView uiContainer Toolbar and rail slot")
            const probe = take(chat, "/health")
            compare(probe["X-InkBot-Launcher"], "2")
            probe.reply({ok: true, session: session, demo: true, provider: "demo", launcher: railMode})
            const tab = control(chat, "chatTab"), rail = control(chat, "chatRailTab")
            verify(rail.visible && !tab.visible)
            compare(rail.x, 0); compare(rail.y, 1424)
            bar.expanded = false
            verify(!rail.visible && !tab.visible)
            bar.expanded = true
            verify(rail.visible && !tab.visible)
            compare(chat.sent.length, 0)
            ldr.active = false
        }
    }
}
