import QtQuick 2.15
import QtQuick.Window 2.15

Item {
    id: thread
    property int em: 20
    property var messages: []
    property string partial: ""
    property string tailWebStatus: ""
    property string assistant: "InkBot"
    property string heading: "Start a conversation"
    property string hint
    property bool canJump: false
    property string documentKey: ""
    property int pageCount: 0
    // Send positions, not a copy of the message (Qt can convert JS objects).
    signal sourceTapped(int row, int index)
    readonly property int inset: Math.round(em * 0.52)
    clip: true

    // Only a complete, aligned set of bridge credits can supply page targets.
    // Neither the source labels nor the model's words are navigation commands.
    function sourceTargets(message) {
        const pages = message.sourcePages, labels = message.sources
        if (!documentKey || message.sourceDocumentKey !== documentKey || pageCount <= 0
                || !Array.isArray(pages) || pages.length !== labels.length || pages.length > 6
                || !pages.every(p => Number.isInteger(p) && p >= 0 && p <= pageCount)
                || !labels.every(s => typeof s === "string" && s.trim()) || !pages.some(p => p > 0))
            return []
        return pages
    }

    // No markup engine or URLs: a finished reply becomes measured plain
    // glyph runs and simple rules. The message itself is never modified.
    FontMetrics { id: regular; font.pixelSize: thread.em }
    FontMetrics { id: strong; font.pixelSize: thread.em; font.bold: true }
    FontMetrics { id: italic; font.pixelSize: thread.em; font.italic: true }
    FontMetrics { id: mono; font.pixelSize: thread.em; font.family: "monospace" }

    function face(style) {
        return style === "bold" ? strong : style === "italic" ? italic : style === "code" ? mono : regular
    }

    // Coordinates within a box are relative to its baseline.
    function box() {
        return {w: 0, up: 0, down: 0, runs: [], rules: []}
    }
    function glyph(text, style, size) {
        const b = box(), font = face(style), ratio = size / em
        b.w = font.advanceWidth(text) * ratio
        b.up = font.ascent * ratio
        b.down = font.descent * ratio
        b.runs.push({x: 0, y: 0, text: text, style: style, size: size})
        return b
    }
    function place(parentBox, child, x, y) {
        // Flatten as we compose: no recursive QML delegate tree.
        for (const part of child.runs) {
            part.x += x
            part.y += y
            parentBox.runs.push(part)
        }
        for (const part of child.rules) {
            part.x += x
            part.y += y
            parentBox.rules.push(part)
        }
        parentBox.w = Math.max(parentBox.w, x + child.w)
        parentBox.up = Math.max(parentBox.up, child.up - y)
        parentBox.down = Math.max(parentBox.down, child.down + y)
    }
    function rule(b, kind, x, y, w, h, angle = 0) {
        b.rules.push({kind: kind, x: x, y: y, w: w, h: h, angle: angle})
    }

    readonly property var symbols: ({
        alpha: "α", beta: "β", gamma: "γ", delta: "δ", epsilon: "ε", varepsilon: "ϵ", zeta: "ζ",
        eta: "η", theta: "θ", iota: "ι", kappa: "κ", lambda: "λ", mu: "μ", nu: "ν", xi: "ξ",
        pi: "π", rho: "ρ", sigma: "σ", tau: "τ", upsilon: "υ", phi: "φ", varphi: "ϕ",
        chi: "χ", psi: "ψ", omega: "ω", Gamma: "Γ", Delta: "Δ", Theta: "Θ", Lambda: "Λ",
        Xi: "Ξ", Pi: "Π", Sigma: "Σ", Upsilon: "Υ", Phi: "Φ", Psi: "Ψ", Omega: "Ω",
        sum: "∑", prod: "∏", int: "∫", oint: "∮", infty: "∞", partial: "∂", nabla: "∇",
        pm: "±", mp: "∓", cdot: "·", times: "×", div: "÷", approx: "≈", equiv: "≡",
        le: "≤", leq: "≤", ge: "≥", geq: "≥", neq: "≠", ne: "≠", propto: "∝",
        to: "→", rightarrow: "→", leftarrow: "←", Rightarrow: "⇒", mapsto: "↦",
        in: "∈", notin: "∉", subset: "⊂", subseteq: "⊆", cup: "∪", cap: "∩", emptyset: "∅",
        forall: "∀", exists: "∃", ldots: "…", dots: "…", cdots: "⋯", degree: "°",
        sin: "sin", cos: "cos", tan: "tan", log: "log", ln: "ln", exp: "exp", lim: "lim",
        min: "min", max: "max", quad: "  ", qquad: "    ", ",": " ", ";": " ", " ": " ",
        "{": "{", "}": "}", "%": "%", "$": "$", "_": "_", "|": "‖"
    })

    // A bounded TeX subset. Unknown or unbalanced expressions are shown
    // literally instead of silently dropping a command or changing its meaning.
    function formula(source, size, display) {
        if (!source.trim() || source.length > 512)
            return null
        let offset = 0, budget = 112
        function space() {
            while (offset < source.length && /\s/.test(source[offset])) ++offset
        }
        function small(px) { return Math.max(8, Math.round(px * 0.72)) }
        function group(px, depth) {
            space()
            if (source[offset++] !== "{") throw "group"
            const b = sequence(px, depth + 1)
            if (!b.w || source[offset++] !== "}") throw "group"
            return b
        }
        function atom(px, depth) {
            space()
            if (depth > 8 || --budget < 0 || offset >= source.length) throw "limit"
            if (source[offset] === "{") return group(px, depth)
            let ch = String.fromCodePoint(source.codePointAt(offset))
            offset += ch.length
            if (/[}_^&$%#]/.test(ch)) throw "unsupported"
            if (ch === "\\") {
                const token = /^([a-zA-Z]+|.)/.exec(source.slice(offset))
                if (!token) throw "control"
                const command = token[1]
                offset += command.length
                const gap = px * 0.14, stroke = Math.max(1, Math.round(px / 17))
                if (command === "frac" || command === "dfrac" || command === "tfrac") {
                    const s = Math.max(8, Math.round(px * 0.88))
                    const top = group(s, depth), bottom = group(s, depth)
                    const f = box(), axis = -px * 0.28
                    f.w = Math.max(top.w, bottom.w) + 2 * gap
                    place(f, top, (f.w - top.w) / 2, axis - gap - top.down)
                    place(f, bottom, (f.w - bottom.w) / 2, axis + gap + bottom.up)
                    rule(f, "fraction", 0, axis, f.w, stroke)
                    return f
                }
                if (command === "bar" || command === "overline") {
                    const value = group(px, depth)
                    rule(value, "overline", 0, -value.up, value.w, stroke)
                    value.up += stroke
                    return value
                }
                if (command === "sqrt") {
                    const radicand = group(px, depth), root = box()
                    const left = 0.84 * px, top = -radicand.up - gap / 2
                    place(root, radicand, left + gap, 0)
                    root.up = -top + stroke
                    root.w += gap
                    const path = [[0, -px * 0.19], [px * 0.2, -px * 0.29],
                                  [px * 0.45, radicand.down * 0.7], [left, top], [root.w, top]]
                    for (let i = 1; i < path.length; ++i) {
                        const p = path[i - 1], dx = path[i][0] - p[0], dy = path[i][1] - p[1]
                        rule(root, "radical", p[0], p[1], Math.sqrt(dx*dx + dy*dy) + 0.5, stroke,
                             Math.atan2(dy, dx) * 180 / Math.PI)
                    }
                    return root
                }
                if (["text", "mathrm", "mathbf", "mathit"].includes(command)) {
                    const literal = /^\{([^{}\\]+)\}/.exec(source.slice(offset))
                    if (!literal) throw "text"
                    offset += literal[0].length
                    return glyph(literal[1], command === "mathbf" ? "bold" : command === "mathit" ? "italic" : "", px)
                }
                if ((command === "left" || command === "right") && /[()[\]|]/.test(source[offset]))
                    ch = source[offset++]
                else {
                    ch = symbols[command]
                    if (typeof ch !== "string") throw "unknown"
                }
            }
            const operator = ["∑", "∏", "∫", "∮", "lim"].includes(ch)
            const large = operator && ch !== "lim" ? Math.round(px * (display ? 1.45 : 1.18)) : px
            if (ch === "-") ch = "−"
            if (/[+−=<>±∓≈≠≤≥→⇒×÷·]/.test(ch)) ch = " " + ch + " "
            const b = glyph(ch, /^[a-zA-Z]$/.test(ch) ? "italic" : "", large)
            b.limits = operator && display
            return b
        }
        function sequence(px, depth) {
            const out = box()
            space()
            while (offset < source.length && source[offset] !== "}") {
                const base = atom(px, depth)
                let sup = null, sub = null
                space()
                while (source[offset] === "^" || source[offset] === "_") {
                    const upper = source[offset++] === "^"
                    if (upper ? sup : sub) throw "script"
                    const script = atom(small(px), depth + 1)
                    if (upper) sup = script
                    else sub = script
                    space()
                }
                const x = out.w + (base.limits && out.w ? px * 0.12 : 0)
                if (base.limits && (sup || sub)) {
                    const w = Math.max(base.w, sup ? sup.w : 0, sub ? sub.w : 0)
                    place(out, base, x + (w - base.w) / 2, 0)
                    if (sup) place(out, sup, x + (w - sup.w) / 2, -base.up - sup.down)
                    if (sub) place(out, sub, x + (w - sub.w) / 2, base.down + sub.up)
                    out.w += px * 0.12
                } else {
                    place(out, base, x, 0)
                    const after = out.w + px * 0.04
                    if (sup) place(out, sup, after, -Math.max(base.up * 0.6, sup.down + px * 0.25))
                    if (sub) place(out, sub, after, Math.max(base.down + px * 0.12, sub.up - px * 0.15))
                }
            }
            return out
        }
        try {
            const result = sequence(size, 0)
            return offset === source.length && result.w ? result : null
        } catch (error) { return null }
    }

    // Compose one line at a time. Adjacent words of the same style share a
    // single Text item. On an excessive input, let Qt wrap the original text.
    function format(source, width) {
        if (!source || source.length > 8192 || width < 6 * em || !/[#>`*_~$\\]|\]\(|(^|\n)\s*(?:[-+]|\d+[.)])\s/.test(source))
            return null
        const lines = source.replace(/\r\n?/g, "\n").split("\n")
        if (lines.length > 140) return null
        const result = box(), edge = width - em * 0.12
        const codeSize = Math.max(9, Math.round(em * 0.88))
        let y = 0, changed = false, tokens = 0, formulas = 0
        let line, left, right, previous, space, spaceWidth, markerBox

        function flush() {
            if (markerBox) {
                line.up = Math.max(line.up, markerBox.up)
                place(result, markerBox, left - markerBox.w - em * 0.36, y + line.up)
                markerBox = null
            }
            if (line.w) {
                place(result, line, left, y + line.up)
                y += line.up + line.down + em * 0.11
            } else {
                y += em * 0.46
            }
            if (result.runs.length + result.rules.length > 360) throw "items"
            line = box()
            previous = null
            space = ""
            spaceWidth = 0
        }
        function add(b, word) {
            if (++tokens > 1800 || b.w > right - left) throw "size"
            const run = word && b.runs[0]
            if (left + line.w + spaceWidth + b.w > right) {
                if (line.w) flush()
                spaceWidth = 0
            }
            if (run && previous && previous.style === run.style && previous.size === run.size) {
                previous.text += space + run.text
                line.w += spaceWidth + b.w
            } else {
                place(line, b, line.w + spaceWidth, 0)
                previous = run
            }
            space = ""
            spaceWidth = 0
        }
        function literal(value, style, size) {
            for (const token of value.match(/\s+|\S+/g) || []) {
                if (/^\s/.test(token)) {
                    space = token.replace(/\t/g, "    ")
                    spaceWidth = face(style).advanceWidth(space) * size / em
                    continue
                }
                const word = glyph(token, style, size)
                if (word.w <= right - left)
                    add(word, true)
                else
                    for (const c of token) add(glyph(c, style, size), true)
            }
        }
        function math(value, display) {
            if (++formulas > 24) throw "expressions"
            let b = formula(value, display ? Math.round(em * 1.1) : em, display)
            if (b && b.w > right - left) {
                const px = Math.floor(em * (right - left) / b.w)
                b = px >= em * 0.76 ? formula(value, px, display) : null
            }
            return b && b.w <= right - left ? b : null
        }
        function inline(value, style, size) {
            const spans = /`[^`]+`|!?\[[^\[\]]*\]\([^()]*\)|\\\(.+?\\\)|\$(?![\s$])[^$]*[^\s$]\$(?![$\w])|\*\*[^*]+\*\*|__[^_]+__|\*[^*]+\*|_[^_]+_/g
            let pos = 0, match
            while ((match = spans.exec(value))) {
                const token = match[0], first = token[0]
                if (first === "$" && /[\\$\w]/.test(value[match.index - 1] || ""))
                    continue
                if ((first === "_" || first === "*") && /\w/.test(value[match.index - 1] || "")
                        && /\w/.test(value[spans.lastIndex] || ""))
                    continue
                literal(value.slice(pos, match.index), style, size)
                pos = spans.lastIndex
                if (first === "\\" || first === "$") {
                    const cut = first === "$" ? 1 : 2
                    const b = math(token.slice(cut, -cut), false)
                    if (!b) {
                        literal(token, style, size)
                        continue
                    }
                    add(b, false)
                } else if (first === "`") {
                    literal(token.slice(1, -1), "code", codeSize)
                } else if (first === "[" || first === "!") {
                    // Only show the label, never interpret a destination.
                    literal(token.slice(token.indexOf("[") + 1, token.indexOf("]")) || "[image]", style, size)
                } else {
                    const count = first === token[1] ? 2 : 1
                    literal(token.slice(count, -count), count === 2 ? "bold" : "italic", size)
                }
                changed = true
            }
            literal(value.slice(pos), style, size)
        }
        try {
            for (let i = 0; i < lines.length; ++i) {
                let value = lines[i]
                if (value.length > 2048) return null
                line = box()
                left = 0
                right = edge
                space = ""
                spaceWidth = 0
                const raw = value.trim(), start = y
                const fence = /^(```|~~~)[\w+.-]*$/.exec(raw)
                if (fence) {
                    changed = true
                    left = em * 0.4
                    right -= left
                    y += left
                    while (++i < lines.length && lines[i].trim() !== fence[1]) {
                        literal(lines[i], "code", codeSize)
                        flush()
                    }
                    if (i === lines.length) return null
                    y += left
                    rule(result, "code", 0, (start + y) / 2, edge, y - start)
                    continue
                }
                const end = raw.startsWith("\\[") ? "\\]" : raw.startsWith("$$") ? "$$" : ""
                if (end) {
                    let expression = raw.slice(2)
                    while (!expression.endsWith(end) && i + 1 < lines.length && expression.length <= 512)
                        expression += " " + lines[++i].trim()
                    if (!expression.endsWith(end)) return null
                    const b = math(expression.slice(0, -2), true)
                    if (!b) return null
                    changed = true
                    y += em * 0.2
                    left = (edge - b.w) / 2
                    add(b, false)
                    flush()
                    y += em * 0.2
                    continue
                }
                const heading = /^(#{1,6})\s+/.exec(value)
                const marker = /^( {0,6})([-*+]|\d{1,3}[.)])\s+/.exec(value)
                const quote = /^>\s?/.exec(value)
                if (heading) {
                    changed = true
                    if (y) y += em * 0.18
                    inline(value.slice(heading[0].length), "bold", Math.round(em * (heading[1].length === 1 ? 1.26 : 1.12)))
                } else {
                    if (marker) {
                        changed = true
                        markerBox = glyph(marker[2].length === 1 ? "•" : marker[2], "", em)
                        left = marker[1].length * em * 0.4 + markerBox.w + em * 0.36
                        value = value.slice(marker[0].length)
                    } else if (quote) {
                        changed = true
                        left = em * 0.64
                        value = value.slice(quote[0].length)
                    }
                    inline(value, "", em)
                }
                flush()
                if (quote) rule(result, "quote", 0, (start + y) / 2, Math.max(2, em * 0.12), y - start)
            }
        } catch (error) { return null }
        result.height = Math.ceil(y)
        return changed ? result : null
    }

    // Follow a live answer until the reader scrolls away. Scrolling back to
    // the bottom opts back in. A non-streamed long reply opens at line one.
    property bool following: true
    property bool pending: false
    property bool sawPartial: false
    property var bookmark: null
    function rememberPosition() {
        bookmark = null
        if (following) return
        for (let i = bubbles.count - 1; i >= 0; --i) {
            const b = bubbles.itemAt(i)
            if (b && b.height > 0 && b.y <= list.contentY) {
                bookmark = {index: i, offset: (list.contentY - b.y) / b.height}
                break
            }
        }
    }
    function reflow() {
        // Settle wrapped credits before restoring the bookmark on resize.
        // Do not move a reader when new sources arrive below a live reply.
        for (let i = 0; i < bubbles.count; i++) {
            const b = bubbles.itemAt(i)
            if (b && b.hasSources)
                b.layoutCredits()
        }
        if (following) {
            revealLatest()
        } else if (bookmark && !list.moving) {
            stack.forceLayout()
            const b = bubbles.itemAt(bookmark.index)
            if (b) list.contentY = Math.max(0, Math.min(b.y + b.height * bookmark.offset, list.contentHeight - list.height))
        }
    }
    onWidthChanged: Qt.callLater(reflow)
    onEmChanged: Qt.callLater(reflow)

    function revealLatest() {
        if (!visible || !following || list.moving)
            return
        stack.forceLayout()
        const last = bubbles.itemAt(bubbles.count - 1)
        if (!last)
            return
        const bottom = Math.max(0, list.contentHeight - list.height)
        list.contentY = sawPartial ? bottom : Math.min(last.y, bottom)
    }
    onMessagesChanged: {
        const live = !!messages.length && !!messages[messages.length - 1].pending
        if (live || !pending) {
            list.cancelFlick()
            following = true
            bookmark = null
            sawPartial = false
        }
        pending = live
        Qt.callLater(revealLatest)
    }
    // A synchronous LOADING → DONE can replace the text before it paints.
    // Only follow the end of an answer the reader actually saw in progress.
    Connections {
        target: thread.visible && thread.pending && thread.partial && !thread.sawPartial
                ? thread.Window.window : null
        function onFrameSwapped() {
            thread.sawPartial = true
            Qt.callLater(thread.revealLatest)
        }
    }
    onVisibleChanged: if (visible) Qt.callLater(revealLatest)

    Column {
        anchors.centerIn: parent
        visible: !thread.messages.length && height <= thread.height
        width: parent.width * 0.93
        spacing: thread.inset
        Text {
            width: parent.width
            visible: thread.height > thread.em * 9
            text: thread.heading
            textFormat: Text.PlainText
            font.pixelSize: Math.round(thread.em * 1.21)
            font.weight: Font.DemiBold
            horizontalAlignment: Text.AlignHCenter
        }
        Text {
            width: parent.width
            text: thread.height > thread.em * 9 ? "Type, write with your pen, or combine both.\n" + thread.hint : thread.hint
            textFormat: Text.PlainText
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            font.pixelSize: Math.round(thread.em * 0.88)
            lineHeight: 1.12
            color: "#555555"
        }
    }

    Flickable {
        id: list
        objectName: "transcript"
        anchors.fill: parent
        contentWidth: width
        contentHeight: stack.height
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        flickDeceleration: 6500
        maximumFlickVelocity: thread.em * 45
        pixelAligned: true
        onMovementStarted: thread.following = false
        onMovementEnded: {
            thread.following = atYEnd
            thread.rememberPosition()
        }
        onContentHeightChanged: if (thread.pending && thread.following) Qt.callLater(thread.revealLatest)
        onHeightChanged: if (thread.pending && thread.following) Qt.callLater(thread.revealLatest)
        Column {
            id: stack
            width: list.width - thread.inset
            spacing: thread.inset
            Repeater {
                id: bubbles
                model: thread.messages
                delegate: Rectangle {
                    id: bubble
                    required property var modelData
                    required property int index
                    // Use the original JS object to reject a press on a replaced row.
                    readonly property var original: thread.messages[index]
                    readonly property bool mine: modelData.role === "user"
                    readonly property bool live: !!modelData.pending
                    readonly property bool hasInk: !!modelData.ink
                    readonly property bool hasSources: !!original && original.role === "assistant" && !live
                                                       && Array.isArray(original.sources) && original.sources.length > 0
                    readonly property var targets: hasSources ? thread.sourceTargets(original) : []
                    readonly property real padding: thread.inset * 1.3
                    readonly property var layout: mine || live ? null :
                        thread.format(modelData.text, stack.width * 0.93 - padding * 2)
                    // Layout heights remain stable while offscreen. Only keep
                    // drawing items for this screen and a one-screen margin.
                    readonly property bool nearby: y + height >= list.contentY - list.height
                                                   && y <= list.contentY + list.height * 2
                    x: mine ? stack.width - width : 0
                    width: layout || live || hasSources || webNotice.text ? stack.width * 0.93 : Math.min(stack.width * 0.93,
                                    Math.max(thread.em * 5.5, body.implicitWidth + padding * 2,
                                             speaker.implicitWidth + padding * 2, hasInk ? stack.width * 0.78 : 0))
                    height: contents.height + padding * 1.6
                    color: mine ? "#e4e4e4" : "white"
                    radius: thread.em * 0.6
                    border.color: mine ? "#e4e4e4" : "#888888"
                    border.width: Math.max(1, Math.round(thread.em * 0.05))

                    function layoutCredits() { contents.forceLayout() }
                    Column {
                        id: contents
                        x: bubble.padding
                        y: bubble.padding * 0.8
                        width: parent.width - 2 * bubble.padding
                        spacing: thread.em * 0.22
                        Text {
                            id: speaker
                            objectName: bubble.mine ? "userLabel" : "assistantLabel"
                            text: !bubble.mine ? thread.assistant.toUpperCase() :
                                  bubble.modelData.includedSelection ? "YOU  ·  SELECTION" :
                                  bubble.modelData.includedView ? "YOU  ·  VIEW" : "YOU"
                            textFormat: Text.PlainText
                            color: "#444444"
                            font.weight: Font.DemiBold
                            font.letterSpacing: thread.em * 0.06
                            font.pixelSize: Math.round(thread.em * 0.72)
                        }
                        Text {
                            id: webNotice
                            objectName: text ? "webStatus" : ""
                            visible: !!text
                            width: parent.width
                            text: {
                                if (bubble.modelData.role !== "assistant")
                                    return ""
                                const status = bubble.live ? thread.tailWebStatus : bubble.original && bubble.original.webStatus
                                return status === "unavailable" ? "Web search unavailable" :
                                       status === "empty" ? "No web results" : ""
                            }
                            textFormat: Text.PlainText
                            wrapMode: Text.WordWrap
                            font.pixelSize: Math.round(thread.em * 0.8)
                            font.weight: Font.DemiBold
                            color: "#444444"
                        }
                        Item {
                            id: body
                            objectName: bubble.layout ? "assistantMessage" : ""
                            width: parent.width
                            readonly property string text: bubble.live ? thread.partial || "…" : bubble.modelData.text || ""
                            visible: text.length > 0
                            implicitWidth: bubble.layout ? bubble.layout.w : literalText.implicitWidth
                            implicitHeight: bubble.layout ? bubble.layout.height : literalText.implicitHeight
                            Text {
                                id: literalText
                                objectName: bubble.layout ? "" : bubble.live ? "liveReply" :
                                            bubble.mine ? "userMessage" : "assistantMessage"
                                visible: !bubble.layout && (bubble.live || bubble.nearby)
                                width: parent.width
                                text: bubble.layout ? "" : body.text
                                textFormat: Text.PlainText
                                // Searching for word boundaries in a 32 KiB
                                // unbroken token is costly on every resize.
                                wrapMode: /\S{80}/.test(text) ? Text.WrapAnywhere : Text.Wrap
                                font.pixelSize: thread.em
                                lineHeight: 1.08
                            }
                            Repeater {
                                model: bubble.layout && bubble.nearby ? bubble.layout.rules : []
                                Rectangle {
                                    required property var modelData
                                    objectName: modelData.kind
                                    x: modelData.x
                                    y: modelData.y - height / 2
                                    width: modelData.w
                                    height: modelData.h
                                    transformOrigin: Item.Left
                                    rotation: modelData.angle
                                    antialiasing: rotation !== 0
                                    color: modelData.kind === "code" ? "#eeeeee" :
                                           modelData.kind === "quote" ? "#777777" : "black"
                                }
                            }
                            Repeater {
                                model: bubble.layout && bubble.nearby ? bubble.layout.runs : []
                                Text {
                                    required property var modelData
                                    objectName: "replyRun"
                                    x: modelData.x
                                    y: modelData.y - baselineOffset
                                    text: modelData.text
                                    textFormat: Text.PlainText
                                    font.pixelSize: modelData.size
                                    font.family: thread.face(modelData.style).font.family
                                    font.bold: modelData.style === "bold"
                                    font.italic: modelData.style === "italic"
                                }
                            }
                        }
                        Text {
                            objectName: bubble.hasSources ? "sourceLabels" : ""
                            visible: bubble.hasSources
                            width: parent.width
                            topPadding: thread.inset
                            text: !bubble.hasSources ? "" : bubble.targets.length ? "Sources" :
                                  "Sources\n" + bubble.original.sources.join("\n")
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.pixelSize: Math.round(thread.em * 0.78)
                            color: "#444444"
                        }
                        Repeater {
                            model: bubble.targets
                            delegate: Item {
                                id: credit
                                required property int index
                                required property int modelData
                                width: contents.width
                                // Keep the row size stable when the panel temporarily locks
                                // navigation or an offscreen target is unloaded.
                                height: modelData ? Math.max(Math.round(thread.em * 2.25), label.implicitHeight + thread.inset)
                                                  : label.implicitHeight
                                Loader {
                                    id: action
                                    anchors.fill: parent
                                    active: credit.modelData > 0 && thread.canJump && bubble.nearby
                                    sourceComponent: Rectangle {
                                        id: jump
                                        objectName: "sourcePage" + credit.index
                                        readonly property bool pressed: tap.pressed
                                        color: pressed ? "black" : "white"
                                        border.color: "#555555"
                                        border.width: Math.max(1, Math.round(thread.em * 0.05))
                                        radius: Math.round(thread.em * 0.25)
                                        // Some embedded Qt builds omit the Accessible type.
                                        Component.onCompleted: {
                                            if (typeof Accessible !== "undefined") {
                                                Accessible.role = Accessible.Button
                                                Accessible.name = Qt.binding(() => "Go to page " + credit.modelData + ": " + label.text)
                                                Accessible.pressAction.connect(() => jump.activate(bubble.original))
                                                arrow.Accessible.ignored = true
                                            }
                                        }
                                        function activate(message) {
                                            if (visible && enabled && thread.canJump && !list.moving
                                                    && message && message === bubble.original && bubble.hasSources
                                                    && thread.sourceTargets(message)[credit.index] === credit.modelData)
                                                thread.sourceTapped(bubble.index, credit.index)
                                        }
                                        Text {
                                            id: arrow
                                            anchors.right: parent.right
                                            anchors.rightMargin: thread.inset
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "Go →"
                                            textFormat: Text.PlainText
                                            font.pixelSize: Math.round(thread.em * 0.8)
                                            font.weight: Font.DemiBold
                                            color: jump.pressed ? "white" : "black"
                                        }
                                        // A passive press lets the transcript take a scroll.
                                        TapHandler {
                                            id: tap
                                            property var origin: null
                                            gesturePolicy: TapHandler.DragThreshold
                                            onPressedChanged: if (pressed) origin = list.moving ? null : bubble.original
                                            onTapped: jump.activate(origin)
                                        }
                                    }
                                }
                                Text {
                                    id: label
                                    objectName: "sourceText" + credit.index
                                    visible: bubble.nearby
                                    x: credit.modelData ? thread.inset : 0
                                    width: Math.max(0, parent.width - (credit.modelData ? thread.em * 4 : 0))
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: bubble.hasSources ? bubble.original.sources[credit.index] || "" : ""
                                    textFormat: Text.PlainText
                                    wrapMode: Text.Wrap
                                    font.pixelSize: Math.round(thread.em * 0.8)
                                    color: !action.item ? "#444444" : action.item.pressed ? "white" : "black"
                                    Component.onCompleted: if (typeof Accessible !== "undefined")
                                        Accessible.ignored = Qt.binding(() => !!action.item)
                                }
                            }
                        }
                        Loader {
                            active: bubble.hasInk && bubble.nearby
                            visible: bubble.hasInk
                            width: parent.width
                            height: width / 2
                            sourceComponent: InkPad { preview: bubble.modelData.ink }
                        }
                    }
                }
            }
        }
    }
    Rectangle {
        anchors.right: parent.right
        width: Math.max(2, Math.round(thread.em * 0.16))
        height: Math.max(thread.em, list.visibleArea.heightRatio * list.height)
        y: (list.height - height) * list.contentY / Math.max(1, list.contentHeight - list.height)
        visible: list.contentHeight > list.height
        color: "#444444"
        radius: width / 2
    }
}
