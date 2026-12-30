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

    // Bounded per-scale advance-width cache so resizing long rich/math threads
    // avoids redundant FontMetrics queries without changing glyph metrics.
    property var widthCache: null
    property int widthCacheCount: 0
    property int widthCacheEm: -1
    function advance(style, text) {
        if (widthCacheEm !== em || !widthCache) {
            widthCache = Object.create(null)
            widthCacheCount = 0
            widthCacheEm = em
        }
        const key = style + "\x00" + text
        let w = widthCache[key]
        if (w === undefined) {
            w = face(style).advanceWidth(text)
            if (widthCacheCount < 2048) {
                widthCache[key] = w
                ++widthCacheCount
            }
        }
        return w
    }

    // Coordinates within a box are relative to its baseline.
    function box() {
        return {w: 0, up: 0, down: 0, runs: [], rules: []}
    }
    function glyph(text, style, size) {
        const b = box(), font = face(style), ratio = size / em
        b.w = advance(style, text) * ratio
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
        "{": "{", "}": "}", "%": "%", "$": "$", "_": "_", "|": "‖", "#": "#", "&": "&", ":": " ",
        vartheta: "ϑ", varrho: "ϱ", varpi: "ϖ", varsigma: "ς", ell: "ℓ", hbar: "ℏ", prime: "′",
        iint: "∬", iiint: "∭", bigcup: "⋃", bigcap: "⋂", ast: "∗", circ: "∘", bullet: "•",
        oplus: "⊕", otimes: "⊗", sim: "∼", simeq: "≃", cong: "≅", ll: "≪", gg: "≫",
        implies: "⇒", iff: "⇔", Leftarrow: "⇐", Leftrightarrow: "⇔", leftrightarrow: "↔", gets: "←",
        longrightarrow: "⟶", Longrightarrow: "⟹", uparrow: "↑", downarrow: "↓", therefore: "∴", because: "∵",
        neg: "¬", lnot: "¬", land: "∧", lor: "∨", wedge: "∧", vee: "∨", nexists: "∄", ni: "∋",
        varnothing: "∅", supset: "⊃", supseteq: "⊇", setminus: "∖", perp: "⊥", parallel: "∥", angle: "∠",
        lbrace: "{", rbrace: "}", lbrack: "[", rbrack: "]", langle: "⟨", rangle: "⟩",
        lfloor: "⌊", rfloor: "⌋", lceil: "⌈", rceil: "⌉", vert: "|", lvert: "|", rvert: "|",
        Vert: "‖", lVert: "‖", rVert: "‖", dotsc: "…", dotsb: "⋯", vdots: "⋮", ddots: "⋱",
        sec: "sec", csc: "csc", cot: "cot", sinh: "sinh", cosh: "cosh", tanh: "tanh", arcsin: "arcsin",
        arccos: "arccos", arctan: "arctan", det: "det", dim: "dim", gcd: "gcd", ker: "ker", arg: "arg",
        inf: "inf", sup: "sup", limsup: "lim sup", liminf: "lim inf", mod: "mod", bmod: "mod"
    })

    // Stretch fences with the same measured rules as radicals. This works
    // for tall stacks without a math font, raster layer or per-glyph scale.
    function mathPath(b, kind, points, stroke) {
        for (let i = 1; i < points.length; ++i) {
            const p = points[i - 1], dx = points[i][0] - p[0], dy = points[i][1] - p[1]
            rule(b, kind, p[0], p[1], Math.sqrt(dx * dx + dy * dy) + 0.5, stroke,
                 Math.atan2(dy, dx) * 180 / Math.PI)
        }
    }
    function fenced(value, left, right, px) {
        const out = box(), stroke = Math.max(1, Math.round(px / 17))
        const top = -value.up, bottom = value.down, mid = (top + bottom) / 2
        const bend = Math.min(px * 0.42, (bottom - top) / 5)
        function side(c) {
            if (c === ".") return
            const width = px * (c === "|" ? 0.26 : 0.5)
            const flip = ")]}⟩⌋⌉".includes(c)
            const l = out.w + stroke, r = out.w + width - stroke
            const a = flip ? r : l, b = flip ? l : r, center = (a + b) / 2
            function path(p) { mathPath(out, "delimiter", p, stroke) }
            if (c === "|" || c === "‖") {
                const gap = c === "|" ? 0 : px * 0.09
                path([[center - gap, top], [center - gap, bottom]])
                if (gap) path([[center + gap, top], [center + gap, bottom]])
            } else if ("⟨⟩".includes(c)) {
                path([[b, top], [a, mid], [b, bottom]])
            } else if ("()".includes(c)) {
                path([[b, top], [center, top + bend / 2], [a, top + 2 * bend],
                      [a, bottom - 2 * bend], [center, bottom - bend / 2], [b, bottom]])
            } else if ("{}".includes(c)) {
                path([[b, top], [center, top + bend / 2], [center, mid - bend / 2], [a, mid],
                      [center, mid + bend / 2], [center, bottom - bend / 2], [b, bottom]])
            } else {
                path([[a, top], [a, bottom]])
                if (!"⌊⌋".includes(c)) path([[l, top], [r, top]])
                if (!"⌈⌉".includes(c)) path([[l, bottom], [r, bottom]])
            }
            out.w += width
        }
        side(left)
        place(out, value, out.w, 0)
        side(right)
        out.up += stroke
        out.down += stroke
        return out
    }

    // A bounded TeX subset. Unknown or unbalanced expressions are shown
    // literally instead of silently dropping a command or changing its meaning.
    function formula(source, size, display) {
        if (!source.trim() || source.length > 512)
            return null
        let offset = 0, budget = 112, cells = 36, style = null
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
        // Permit just one unbraced letter or digit. Never eat a control,
        // separator, operator or comment as a missing operand.
        function operand(px, depth) {
            space()
            if (source[offset] === "{") return group(px, depth)
            if (!/^[a-zA-Z0-9]$/.test(source[offset] || "")) throw "operand"
            return atom(px, depth + 1)
        }
        function command() {
            const token = /^([a-zA-Z]+|.)/.exec(source.slice(offset))
            if (!token) throw "control"
            offset += token[1].length
            return token[1]
        }
        function at(name) {
            return source.startsWith("\\" + name, offset) && !/[a-zA-Z]/.test(source[offset + 1 + name.length] || "")
        }
        function delimiter() {
            space()
            let c = source[offset++]
            if (c === "{" || c === "}") throw "unescaped brace"
            if (c === "\\") c = symbols[command()]
            if (typeof c !== "string" || c.length !== 1 || !".()[]{}|‖⟨⟩⌈⌉⌊⌋".includes(c)) throw "delimiter"
            return c
        }
        function name() {
            space()
            const token = /^\{([a-zA-Z]+\*?)\}/.exec(source.slice(offset))
            if (!token) throw "name"
            offset += token[0].length
            return token[1]
        }
        function environment(px, depth) {
            const env = name(), which = env.replace(/\*$/, "")
            const align = ["align", "aligned", "split"].includes(which)
            const single = ["equation", "gather", "gathered"].includes(which)
            const sides = ({matrix: "..", smallmatrix: "..", pmatrix: "()", bmatrix: "[]", Bmatrix: "{}",
                            vmatrix: "||", Vmatrix: "‖‖", cases: "{.", array: ".."})[env]
            if (which !== env && !["align", "equation", "gather"].includes(which)) throw "star"
            if (!display && (align || single)) throw "display"
            if (!align && !single && typeof sides !== "string") throw "environment"
            const spec = env === "array" ? name() : ""
            if (spec && !/^[lcr]{1,6}$/.test(spec)) throw "columns"
            const rows = [], widths = [], gap = px * 0.32
            let height = 0
            // Separators end a cell, not a nested group, text label or grid.
            while (true) {
                if (rows.length === 8) throw "rows"
                const row = {items: [], up: 0, down: 0}
                do {
                    const i = row.items.length
                    if (i) ++offset // ampersand
                    if (i === 6 || --cells < 0) throw "cells"
                    const value = sequence(env === "smallmatrix" ? small(px) : px, depth + 1, "cell")
                    if (!value.w && !(align && i % 2 === 0 && source[offset] === "&")) throw "empty"
                    row.items.push(value)
                    widths[i] = Math.max(widths[i] || 0, value.w)
                    row.up = Math.max(row.up, value.up)
                    row.down = Math.max(row.down, value.down)
                } while (source[offset] === "&")
                const count = row.items.length
                if ((rows.length && count !== rows[0].items.length) || (single && count !== 1)
                        || (env === "cases" && count > 2) || (spec && count !== spec.length)) throw "columns"
                rows.push(row)
                height += row.up + row.down + gap
                if (at("end")) break
                if (!source.startsWith("\\\\", offset) || which === "equation") throw "row break"
                offset += 2
                space()
                if (at("end")) break
                if (source[offset] === "[") throw "row spacing"
            }
            offset += 4
            if (name() !== env) throw "end"
            if (which === "equation") return rows[0].items[0]
            const grid = box()
            let y = -(height - gap) / 2 - px * 0.28
            for (const row of rows) {
                let x = 0
                for (let i = 0; i < row.items.length; ++i) {
                    if (i) x += px * (align && i % 2 ? 0.08 : 0.8)
                    const c = row.items[i], extra = widths[i] - c.w
                    const side = spec ? spec[i] : align ? (i % 2 ? "l" : "r") : env === "cases" ? "l" : "c"
                    place(grid, c, x + (side === "l" ? 0 : side === "r" ? extra : extra / 2), y + row.up)
                    x += widths[i]
                }
                y += row.up + row.down + gap
            }
            return sides && sides !== ".." ? fenced(grid, sides[0], sides[1], px) : grid
        }
        function atom(px, depth) {
            space()
            if (depth > 8 || --budget < 0 || offset >= source.length) throw "limit"
            if (source[offset] === "{") return group(px, depth)
            let ch = String.fromCodePoint(source.codePointAt(offset))
            offset += ch.length
            if (/[}_^&$%#]/.test(ch)) throw "unsupported"
            if (ch === "\\") {
                const cmd = command()
                const gap = px * 0.14, stroke = Math.max(1, Math.round(px / 17))
                if (cmd === "begin") return environment(px, depth)
                if (cmd === "left") {
                    const left = delimiter(), value = sequence(px, depth + 1, "pair")
                    if (!value.w || !at("right")) throw "right"
                    offset += 6
                    return fenced(value, left, delimiter(), px)
                }
                if (cmd === "boxed") {
                    const answer = group(px, depth), frame = box(), pad = gap + stroke
                    place(frame, answer, pad, 0)
                    frame.w += pad
                    frame.up += pad
                    frame.down += pad
                    for (const y of [-frame.up + stroke / 2, frame.down - stroke / 2])
                        rule(frame, "boxEdge", 0, y, frame.w, stroke)
                    for (const x of [0, frame.w - stroke])
                        rule(frame, "boxEdge", x, (frame.down - frame.up) / 2, stroke, frame.up + frame.down)
                    return frame
                }
                if (/^[dt]?(frac|binom)$/.test(cmd)) {
                    const s = Math.max(8, Math.round(px * 0.88))
                    const top = operand(s, depth), bottom = operand(s, depth)
                    const f = box(), axis = -px * 0.28
                    f.w = Math.max(top.w, bottom.w) + 2 * gap
                    place(f, top, (f.w - top.w) / 2, axis - gap - top.down)
                    place(f, bottom, (f.w - bottom.w) / 2, axis + gap + bottom.up)
                    if (cmd.endsWith("binom")) return fenced(f, "(", ")", px)
                    rule(f, "fraction", 0, axis, f.w, stroke)
                    return f
                }
                if (["bar", "overline", "underline", "hat", "widehat", "vec", "overrightarrow"].includes(cmd)) {
                    const value = operand(px, depth), w = value.w, y = -value.up
                    if (cmd === "underline") {
                        rule(value, cmd, 0, value.down, w, stroke)
                        value.down += stroke
                    } else if (cmd === "bar" || cmd === "overline") {
                        rule(value, "overline", 0, y, w, stroke)
                        value.up += stroke
                    } else {
                        const d = Math.min(gap, w / 3)
                        if (cmd.endsWith("hat")) mathPath(value, "hat", [[0, y], [w / 2, y - d], [w, y]], stroke)
                        else {
                            rule(value, "vector", 0, y - d, w, stroke)
                            mathPath(value, "vector", [[w - 2 * d, y - 2 * d], [w, y - d], [w - 2 * d, y]], stroke)
                        }
                        value.up += 2 * d + stroke
                    }
                    return value
                }
                if (cmd === "sqrt") {
                    space()
                    let degree = null
                    if (source[offset] === "[") {
                        ++offset
                        degree = sequence(small(px), depth + 1, "index")
                        if (!degree.w || source[offset++] !== "]") throw "index"
                    }
                    const radicand = operand(px, depth), root = box()
                    const shift = degree ? Math.max(0, degree.w - gap) : 0
                    const left = shift + 0.84 * px, top = -radicand.up - gap / 2
                    place(root, radicand, left + gap, 0)
                    root.up = -top + stroke
                    root.w += gap
                    if (degree) place(root, degree, 0, -px * 0.4 - degree.down)
                    mathPath(root, "radical", [[shift, -px * 0.19], [shift + px * 0.2, -px * 0.29],
                             [shift + px * 0.45, radicand.down * 0.7], [left, top], [root.w, top]], stroke)
                    return root
                }
                if (["mathrm", "mathbf", "mathit", "mathtt"].includes(cmd)) {
                    const previous = style
                    style = cmd === "mathbf" ? "bold" : cmd === "mathit" ? "italic" : cmd === "mathtt" ? "code" : ""
                    const value = group(px, depth)
                    style = previous
                    return value
                }
                if (["text", "textbf", "textit", "textrm", "operatorname"].includes(cmd)) {
                    space()
                    const literal = /^\{((?:[^{}\\\r\n$%#&_^~]|\\[{}%#&_$])+)\}/.exec(source.slice(offset))
                    if (!literal || !literal[1].trim()) throw "text"
                    offset += literal[0].length
                    return glyph(literal[1].replace(/\\(.)/g, "$1"), cmd === "textbf" ? "bold" : cmd === "textit" ? "italic" : "", px)
                }
                if (cmd === "mathbb") {
                    const letter = name()
                    ch = ({C: "ℂ", H: "ℍ", N: "ℕ", P: "ℙ", Q: "ℚ", R: "ℝ", Z: "ℤ"})[letter]
                } else ch = symbols[cmd]
                if (typeof ch !== "string") throw "unknown"
            }
            const large = ["∑", "∏", "∫", "∮", "∬", "∭", "⋃", "⋂"].includes(ch)
            const operator = large || ["lim", "lim sup", "lim inf", "inf", "sup", "min", "max"].includes(ch)
            if (ch === "-") ch = "−"
            if (/[+−=<>±∓≈≠≤≥→⇒×÷·⇐⇔∈∉∧∨⊂⊃⊆⊇≡]/.test(ch)) ch = " " + ch + " "
            const font = style === null ? (/^[a-zA-Z]$/.test(ch) ? "italic" : "") : style
            const b = glyph(ch, font, large ? Math.round(px * (display ? 1.45 : 1.18)) : px)
            // The italic f projects beyond its advance into a following '('.
            if (font === "italic" && ch === "f") b.w += px * 0.16
            b.limits = operator && display
            if (operator) {
                space()
                if (at("limits") || at("nolimits")) {
                    ++offset
                    b.limits = command() === "limits"
                }
            }
            return b
        }
        function sequence(px, depth, until = "") {
            if (depth > 8) throw "depth"
            const out = box()
            space()
            while (offset < source.length && source[offset] !== "}") {
                if (until === "index" && source[offset] === "]") break
                if (until === "pair" && at("right")) break
                if (until === "cell" && (source[offset] === "&" || source.startsWith("\\\\", offset) || at("end"))) break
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
            return offset === source.length && result.w && result.runs.length + result.rules.length <= 240 ? result : null
        } catch (error) { return null }
    }

    // Compose one line at a time. Adjacent words of the same style share a
    // single Text item. On an excessive input, let Qt wrap the original text.
    function format(source, width) {
        if (!source || source.length > 8192 || width < 6 * em || !/[#>`*_~$\\]|\]\(|(^|\n)\s*(?:[-+]|\d+[.)])\s/.test(source))
            return null
        const lines = source.replace(/\r\n?/g, "\n").split("\n")
        if (lines.length > 140 || lines.some(row => row.length > 2048)) return null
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
                    spaceWidth = advance(style, space) * size / em
                    continue
                }
                const word = glyph(token, style, size)
                if (word.w <= right - left)
                    add(word, true)
                else
                    for (const c of token) add(glyph(c, style, size), true)
            }
        }
        function math(value, display, punctuation = "") {
            if (++formulas > 24) throw "expressions"
            const mark = punctuation ? glyph(punctuation, "", em) : null
            const available = right - left - (mark ? mark.w : 0)
            let b = formula(value, display ? Math.round(em * 1.1) : em, display)
            if (b && b.w > available) {
                const px = Math.floor(em * available / b.w)
                b = px >= em * 0.76 ? formula(value, px, display) : null
            }
            if (!b || b.w > available) return null
            if (mark) place(b, mark, b.w, 0)
            return b
        }
        // A dollar sign or a fence label alone isn't enough to make prices,
        // shell variables or sample code into equations. Prefer literal text.
        function plausible(text, single) {
            if (text.length > 512 || /["`]|==|=>|:=|\/\//.test(text)) return false
            if (/\\[a-zA-Z]+/.test(text)) return true
            const terms = text.replace(/\b(?:sin|cos|tan|log|lim|exp|max|min)\b/g, "")
            if (/^[A-Z][A-Z0-9_]+$/.test(text) || /[A-Za-z]{3,}/.test(terms)) return false
            if (!single) return /[A-Za-z0-9α-ωΑ-Ω]/.test(text)
            if (/^[+-]?[\d., ]+(?:[-–—][\d., ]*)?$/.test(text)) return false
            return /^[A-Za-zα-ωΑ-Ω]$/.test(text) || /[=+^_*/×÷±≤≥−-]/.test(text)
        }
        // Look ahead only to a bounded closing delimiter. Leave the following
        // display or code block alone if this one was never closed. A negative
        // row restricts scanning to the supplied string (fence or emphasis).
        function expression(value, at, open, row) {
            const env = open.startsWith("\\begin")
            const end = env ? "\\end" + open.slice(6) : open === "\\[" ? "\\]" : open === "\\(" ? "\\)" : open
            let rest = value.slice(at), from = open.length, close
            while (true) {
                close = rest.indexOf(end, from)
                if (close >= 0) {
                    let j = close
                    while (j > 0 && rest[j - 1] === "\\") --j
                    if ((close - j) % 2 === 0) break
                    from = close + 1
                    continue
                }
                if (open === "$" || row < 0 || row + 1 >= lines.length || rest.length > 512) return null
                const next = lines[row + 1].trim()
                if (!next || (env && next.includes(open)) || /^(?:```|~~~|\\\[|\\\()/.test(next) || (next.startsWith("$$") &&
                        (open !== "$$" || next.slice(2).includes("$$")))) return null
                from = rest.length
                rest += "\n" + lines[++row]
            }
            const raw = rest.slice(0, close + end.length), tail = rest.slice(raw.length)
            let body = env ? raw : rest.slice(open.length, close)
            // Do not steal a later, well-formed expression or inline code
            // as part of an unterminated opener.
            if (!env && /\\\[|\\\(|`|\$\$/.test(body)) return null
            if (open === "$" && (/^\s|\s$/.test(body) || /^[\w$]/.test(tail) || !plausible(body, true))) return null
            if (open === "$$" && /^[\w\\]/.test(tail) && tail.includes("$$")) return null
            if (/^[\w\\/$]|^\.\w/.test(tail) || (open === "$$" && !plausible(body, false))) body = ""
            return {raw, body: body.replace(/\n/g, " "), tail, row, display: env || open === "$$" || open === "\\["}
        }
        function fencedMath(body) {
            const open = /^(?:\\\[|\\\(|\$\$?)/.exec(body)
            if (!open) {
                // Never concatenate independent rows into a single equation.
                if (body.includes("\n") && !body.includes("\\begin{")) return null
                return plausible(body, false) ? math(body.replace(/\n/g, " "), true) : null
            }
            const m = expression(body, 0, open[0], -1)
            if (!m || !m.body || !/^\s*[.,;:!?。！？、，；：]?$/.test(m.tail)) return null
            return math(m.body, true, m.tail.trim())
        }
        const punctuation = /^\s*([.,;:!?。！？、，；：])(?=\s|$)/
        let centered = false
        function display(b) {
            centered = changed = true
            left = (edge - b.w) / 2
            spaceWidth = 0
            y += em * 0.2
            add(b, false)
        }
        function inline(value, style, size, row) {
            const spans = /`+|!?\[[^\[\]]*\]\([^()]*\)|\\\(|\\\[|\\begin\{[a-zA-Z]+\*?\}|\$+|\*\*[^*]+\*\*|__[^_]+__|\*[^*]+\*|_[^_]+_/g
            let pos = 0, match
            while ((match = spans.exec(value))) {
                const token = match[0], first = token[0], at = match.index
                const before = value[at - 1] || "", after = value[spans.lastIndex] || ""
                if (first === "\\" || first === "$") {
                    // A path segment can be non-Latin. Test the separators,
                    // not all non-ASCII letters preceding a formula in prose.
                    if (/[\w\\/$"'`~.]/.test(before) || (first === "$" && token.length > 2)) continue
                    const prefix = value.slice(0, at)
                    if (/(?:^|\W)[A-Za-z]:$|[\\/][^\s\\/]*$/.test(prefix)) continue
                    if (token === "$" && /\d/.test(after) && /\b(?:price|pay|cost|total):?\s*$/i.test(prefix)) continue
                    const m = expression(value, at, token, row)
                    if (!m) {
                        if (token === "$") continue
                        const next = /\\\[|\\\(|\\begin\{|`|\$/.exec(value.slice(spans.lastIndex))
                        if (!next) break
                        // Shield malformed scripts from Markdown, but resume at
                        // the next independent opening mark on this line.
                        const resume = spans.lastIndex + next.index
                        literal(value.slice(pos, resume), style, size)
                        pos = spans.lastIndex = resume
                        continue
                    }
                    literal(value.slice(pos, at), style, size)
                    const mark = m.display && punctuation.exec(m.tail)
                    const b = m.body && math(m.body, m.display, mark ? mark[1] : "")
                    value = m.tail
                    row = m.row
                    pos = spans.lastIndex = 0
                    if (!b) {
                        const parts = m.raw.split("\n")
                        for (let i = 0; i < parts.length; ++i) {
                            if (i) flush()
                            literal(parts[i], style, size)
                        }
                        continue
                    }
                    if (mark) value = value.slice(mark[0].length)
                    if (m.display && row >= 0 && !line.w && !left && !value.trim()) display(b)
                    else add(b, false)
                } else if (first === "`") {
                    const marks = /`+/g
                    marks.lastIndex = spans.lastIndex
                    let close
                    while ((close = marks.exec(value)) && close[0] !== token) {}
                    if (!close) break
                    literal(value.slice(pos, at), style, size)
                    literal(value.slice(spans.lastIndex, close.index), "code", codeSize)
                    pos = spans.lastIndex = marks.lastIndex
                } else {
                    // Subscripts and identifiers are not Markdown emphasis.
                    if ((first === "_" || first === "*") && (/[\w}\])\\]/.test(before) || /\w/.test(after)
                            || /^[_*]+\s|\s[_*]+$/.test(token))) {
                        // The other marker might belong to a later code span,
                        // passive link, or equation. Skip just this opener.
                        spans.lastIndex = at + (token[1] === first ? 2 : 1)
                        continue
                    }
                    literal(value.slice(pos, at), style, size)
                    pos = spans.lastIndex
                    if (first === "[" || first === "!") {
                        // Only show the label, never interpret a destination.
                        literal(token.slice(token.indexOf("[") + 1, token.indexOf("]")) || "[image]", style, size)
                    } else {
                        const count = first === token[1] ? 2 : 1
                        const inner = token.slice(count, -count), font = count === 2 ? "bold" : "italic"
                        if (row >= 0 && /[\\$`\[]/.test(inner)) inline(inner, font, size, -1)
                        else literal(inner, font, size)
                    }
                }
                changed = true
            }
            literal(value.slice(pos), style, size)
            return row
        }
        try {
            for (let i = 0; i < lines.length; ++i) {
                let value = lines[i]
                centered = false
                line = box()
                left = 0
                right = edge
                space = ""
                spaceWidth = 0
                const raw = value.trim(), start = y
                const fence = /^(`{3,}|~{3,})(.*)$/.exec(raw)
                if (fence) {
                    const first = i + 1
                    while (++i < lines.length) {
                        const close = lines[i].trim()
                        if (close.startsWith(fence[1]) && /^(?:`+|~+)$/.test(close)) break
                    }
                    if (i === lines.length) return null
                    if (/^(?:math|latex|tex)$/i.test(fence[2].trim())) {
                        const b = fencedMath(lines.slice(first, i).join("\n").trim())
                        if (b) {
                            display(b)
                            flush()
                            y += em * 0.2
                            continue
                        }
                    }
                    changed = true
                    left = em * 0.4
                    right -= left
                    y += left
                    for (let n = first; n < i; ++n) {
                        literal(lines[n], "code", codeSize)
                        flush()
                    }
                    y += left
                    rule(result, "code", 0, (start + y) / 2, edge, y - start)
                    continue
                }
                const heading = /^(#{1,6})\s+/.exec(value)
                const marker = /^( {0,6})([-*+]|\d{1,3}[.)])\s+/.exec(value)
                const quote = /^>\s?/.exec(value)
                if ((!marker && /^(?: {4}|\t)/.test(value)) || /<(?:code|pre)>/i.test(value)) {
                    literal(value, "", em)
                    flush()
                    continue
                }
                if (heading) {
                    changed = true
                    if (y) y += em * 0.18
                    i = inline(value.slice(heading[0].length), "bold", Math.round(em * (heading[1].length === 1 ? 1.26 : 1.12)), i)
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
                    i = inline(value, "", em, i)
                }
                flush()
                if (centered) y += em * 0.2
                if (quote) rule(result, "quote", 0, (start + y) / 2, Math.max(2, em * 0.12), y - start)
            }
        } catch (error) { return null }
        result.height = Math.ceil(y)
        // A final quote or code rule is added after its last line flush.
        return changed && result.runs.length + result.rules.length <= 360 ? result : null
    }

    // Follow a live answer until the reader scrolls away. Scrolling back to
    // the bottom opts back in. A non-streamed long reply opens at line one.
    property bool following: true
    property bool pending: false
    property bool sawPartial: false
    property bool reflowing: false
    property var bookmark: null
    function rememberPosition() {
        if (!following) {
            for (let i = bubbles.count - 1; i >= 0; --i) {
                const b = bubbles.itemAt(i)
                if (b && b.height > 0 && b.y <= list.contentY) {
                    bookmark = {index: i, offset: (list.contentY - b.y) / b.height, top: list.contentY, width: list.width}
                    return
                }
            }
        }
        bookmark = null
    }
    function positionAfterReflow() {
        if (following) {
            revealLatest()
        } else if (bookmark && !list.moving) {
            stack.forceLayout()
            const b = bubbles.itemAt(bookmark.index)
            if (b) list.contentY = Math.max(0, Math.min(b.y + b.height * bookmark.offset, list.contentHeight - list.height))
        }
    }
    function batchReflow(fn) {
        const prior = reflowing
        reflowing = true
        try {
            fn()
            reflow()
        } finally {
            reflowing = prior
        }
    }
    function reflow() {
        // A Loader can retire this panel before the queued resize runs.
        // Do not invoke methods on hidden delegates. Reflow when shown.
        if (!visible) return
        let dirty = false
        for (let i = 0; i < bubbles.count; i++) {
            const b = bubbles.itemAt(i)
            if (b && !b.layoutCurrent) {
                dirty = true
                break
            }
        }
        if (!dirty) {
            for (let i = 0; i < bubbles.count; i++) {
                const b = bubbles.itemAt(i)
                if (b) b.layoutContents()
            }
            positionAfterReflow()
            return
        }
        // Hold off recreating rich glyph runs until every bubble height and
        // the final scroll offset have settled, avoiding mid-loop churn.
        const prior = reflowing
        reflowing = true
        try {
            // The outer stack cannot settle its rows until wrapped text and
            // credits have laid out at the new width. Do this only on resize.
            for (let i = 0; i < bubbles.count; i++) {
                const b = bubbles.itemAt(i)
                if (b) b.layoutContents()
            }
            positionAfterReflow()
        } finally {
            reflowing = prior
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
        list.contentY = sawPartial || list.returned ? bottom : Math.min(last.y, bottom)
    }
    onMessagesChanged: {
        const live = !!messages.length && !!messages[messages.length - 1].pending
        if (live || !pending) {
            list.cancelFlick()
            list.returned = false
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
    onVisibleChanged: if (visible) Qt.callLater(reflow)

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
        clip: true
        contentWidth: width
        // A disappearing status line can clamp a detached reader to the end.
        // Preserve the top row for small changes only (up to a three-line
        // footer and gaps). Two pixels of travel past Qt's end tolerance let
        // the next deliberate scroll reach the end and drop the extra room.
        // Changing the extent can synchronously finish a flick and update the
        // bookmark. Only a real change to the extra space should resize it.
        readonly property real shortage: {
            if (thread.following || !thread.bookmark || thread.bookmark.width !== width)
                return 0
            const gap = thread.bookmark.top + height - stack.height
            return gap > 1 && gap <= 5 * thread.em ? gap + 2 : 0
        }
        contentHeight: stack.height + shortage
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        // Count the drag from the press, not just the fraction left after
        // crossing Qt's threshold. A small reversal at lift can erase that.
        synchronousDrag: true
        flickDeceleration: 6500
        maximumFlickVelocity: thread.em * 45
        pixelAligned: true
        property bool leavingEnd: false
        // A bounds adjustment can outlive the lift. Remember a deliberate
        // return to the end even if a mode change now rewraps the reply.
        property bool returned: false
        onDraggingChanged: returned = !dragging && !flicking && !thread.following && atYEnd
        onMovementStarted: {
            returned = false // A wheel or trackpad need not start a drag.
            leavingEnd = thread.following && verticalVelocity < 0
            thread.following = false
            if (!thread.bookmark || thread.bookmark.width !== width)
                thread.rememberPosition() // A save can finish before the finger lifts.
        }
        onFlickStarted: {
            returned = false
            // Near the end, a fast lift can impart momentum opposite to a
            // reading drag. Keep the release position, not that last flick.
            if (leavingEnd && verticalVelocity > 0 && contentHeight - height - contentY < 3 * thread.em)
                cancelFlick()
        }
        onMovementEnded: {
            leavingEnd = false
            // A new model can take over while the old gesture is still held.
            if (thread.following) {
                Qt.callLater(thread.revealLatest)
                return
            }
            if (returned && !atYEnd) Qt.callLater(thread.revealLatest)
            returned = returned || atYEnd
            thread.following = returned
            thread.rememberPosition()
        }
        onContentHeightChanged: if ((thread.pending || returned) && thread.following) Qt.callLater(thread.revealLatest)
        onHeightChanged: if ((thread.pending || returned) && thread.following) Qt.callLater(thread.revealLatest)
        Column {
            id: stack
            width: list.width - thread.inset
            spacing: thread.inset
            Repeater {
                id: bubbles
                model: thread.messages
                delegate: Item {
                    id: bubble
                    required property var modelData
                    required property int index
                    // Use the original JS object to reject a press on a replaced row.
                    readonly property var original: thread.messages[index]
                    readonly property bool mine: modelData.role === "user"
                    readonly property bool live: !!modelData.pending
                    readonly property bool hasInk: !!modelData.ink
                    readonly property var webStatus: modelData.role !== "assistant" ? null :
                                                     live ? thread.tailWebStatus : original && original.webStatus
                    readonly property bool hasSources: !!original && original.role === "assistant" && !live
                                                       && Array.isArray(original.sources) && original.sources.length > 0
                    readonly property var targets: hasSources ? thread.sourceTargets(original) : []
                    readonly property real padding: thread.inset * 1.3
                    readonly property real targetWidth: stack.width * 0.93 - padding * 2
                    // A dock change cascades through several widths and font
                    // metrics. Measure only the final geometry in reflow(),
                    // but never show one row's rich layout for new content.
                    readonly property string richText: mine || live ? "" : modelData.text || ""
                    property var layout: null
                    property real measuredWidth: -1
                    property int measuredEm: -1
                    readonly property bool layoutCurrent: measuredWidth === targetWidth && measuredEm === thread.em
                    onRichTextChanged: if (measuredEm >= 0) layoutContents(true)
                    Component.onCompleted: layoutContents(true)
                    // Layout heights remain stable while offscreen. Only keep
                    // drawing items for this screen and a one-screen margin.
                    readonly property bool nearby: y + height >= list.contentY - list.height
                                                   && y <= list.contentY + list.height * 2
                    x: mine ? stack.width - width : 0
                    width: layout || live || hasSources || webNotice.text ? stack.width * 0.93 : Math.min(stack.width * 0.93,
                                    Math.max(thread.em * 5.5, body.implicitWidth + padding * 2,
                                             speaker.implicitWidth + quietWeb.extra + padding * 2, hasInk ? stack.width * 0.78 : 0))
                    height: contents.height + padding * 1.6
                    // Preserve the layout footprint without projecting offscreen
                    // paint or hit regions onto the exposed notebook.
                    readonly property bool inView: nearby && y + height > list.contentY && y < list.contentY + list.height
                    enabled: inView
                    Rectangle {
                        id: band
                        // The latest reply can replace a long model before its
                        // old scroll offset has been reset by the next polish.
                        visible: bubble.inView || (bubble.index === thread.messages.length - 1 && bubble.y < list.contentY)
                        width: parent.width
                        y: bubble.inView ? Math.max(0, list.contentY - bubble.y) : 0
                        height: bubble.inView ? Math.max(0, Math.min(bubble.height, list.contentY + list.height - bubble.y) - y) : 0
                        clip: y > 0 || height < bubble.height
                        color: bubble.mine ? "#e4e4e4" : "white"
                        radius: thread.em * 0.6
                        border.color: bubble.mine ? "#e4e4e4" : "#888888"
                        border.width: Math.max(1, Math.round(thread.em * 0.05))
                    }

                    function layoutContents(changed = false) {
                        const target = targetWidth
                        if (changed || target !== measuredWidth || thread.em !== measuredEm) {
                            measuredWidth = target
                            measuredEm = thread.em
                            layout = richText ? thread.format(richText, target) : null
                        }
                        contents.forceLayout()
                    }
                    Column {
                        id: contents
                        parent: band
                        x: bubble.padding
                        y: bubble.padding * 0.8 - band.y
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
                            // A non-search isn't a warning. Label only the
                            // latest answer without adding a line on completion.
                            Loader {
                                id: quietWeb
                                active: bubble.index === thread.messages.length - 1
                                        && (bubble.webStatus === "unused" || bubble.webStatus === "rejected")
                                readonly property real extra: item ? thread.inset + item.implicitWidth : 0
                                x: speaker.width + thread.inset
                                width: Math.max(0, contents.width - x)
                                height: speaker.height
                                sourceComponent: Text {
                                    objectName: "webStatus"
                                    text: bubble.webStatus === "unused" ? "Model didn’t use Web" : "Web query not sent"
                                    textFormat: Text.PlainText
                                    font.pixelSize: speaker.font.pixelSize
                                    font.weight: Font.Normal
                                    fontSizeMode: Text.Fit
                                    minimumPixelSize: Math.max(6, Math.round(font.pixelSize * 0.8))
                                    verticalAlignment: Text.AlignVCenter
                                    color: "#555555"
                                }
                            }
                        }
                        Text {
                            id: webNotice
                            objectName: text ? "webStatus" : ""
                            visible: !!text
                            width: parent.width
                            text: bubble.webStatus === "unavailable" ? "Web search unavailable" :
                                  bubble.webStatus === "limited" ? "Exa rate limit reached" :
                                  bubble.webStatus === "denied" ? "Exa access denied" :
                                  bubble.webStatus === "empty" ? "No web results" : ""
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
                                model: !thread.reflowing && bubble.layout && bubble.nearby ? bubble.layout.rules : []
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
                                model: !thread.reflowing && bubble.layout && bubble.nearby ? bubble.layout.runs : []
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
                                        // A held credit can't jump after scrolling away
                                        // and back. Only observe the viewport while held.
                                        Connections {
                                            target: tap.pressed ? list : null
                                            function onContentYChanged() { tap.origin = null }
                                            function onWidthChanged() { tap.origin = null }
                                            function onHeightChanged() { tap.origin = null }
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
