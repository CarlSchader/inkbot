import QtQuick 2.15
import QtTest 1.3
import ".."

Rectangle {
    width: 1024
    height: 850
    color: "white"
    Transcript {
        id: thread
        width: 640
        height: 800
        em: 24
    }
    TestCase {
        name: "Formatting"
        when: windowShown
        readonly property string example: "# A sample\n**First** and *second*. Use `a < b` here.\n" +
            "- Small list\n2. Ordered list\n> Quote\n```js\n  const raw = '**text**'\n```"
        readonly property string equation: "\\[\\frac{a}{b} + \\sqrt{x_i^2} = \\alpha\\]"

        function init() {
            thread.width = 640
            thread.em = 24
            thread.partial = ""
            thread.messages = []
        }
        function show(text) {
            thread.messages = [{role: "assistant", text}]
            return findChild(thread, "assistantMessage")
        }
        function runs(body) {
            return body.children.filter(child => child.objectName === "replyRun")
        }
        function test_blocks() {
            const body = show(example)
            tryVerify(() => runs(body).length > 4)
            const items = runs(body)
            verify(items.every(run => run.textFormat === Text.PlainText))
            verify(items.some(run => run.font.bold && run.font.pixelSize > thread.em))
            verify(items.some(run => run.font.bold && run.text === "First"))
            verify(items.some(run => run.font.italic && run.text === "second"))
            verify(items.some(run => run.text === "•") && items.some(run => run.text === "2."))
            verify(items.some(run => run.text.includes("'**text**'")), "No formatting inside code")
            verify(!!findChild(body, "quote") && !!findChild(body, "code"))
            const code = items.find(run => run.text === "a < b")
            const after = items.find(run => run.text === "here.")
            verify(code && after && after.x >= code.x + code.implicitWidth, "Gap after inline code")
            verify(body.text === example && thread.messages[0].text === example, "Keep raw Markdown")
        }
        function test_math() {
            const body = show(equation)
            tryVerify(() => !!findChild(body, "fraction") && !!findChild(body, "radical"))
            const bar = findChild(body, "fraction")
            const item = key => runs(body).find(run => run.text === key)
            verify(item("a").y < bar.y && item("b").y > bar.y, "Stacked numerator and denominator")
            verify(item("2").y < item("x").y && item("i").y > item("x").y, "Both scripts")
            verify(item("i").font.pixelSize < item("x").font.pixelSize && !!item("α"))
            verify(body.text === equation && thread.messages[0].text === equation)
        }
        function test_delimitersAndLimits() {
            const doc = thread.format("Use \\(\\bar{x}\\) and $y^2$.\n$$\\sum_{i=1}^n i$$\n" +
                                      "\\[\n\\int_0^1 t\\,dt\n\\]", 560)
            verify(!!doc && doc.rules.some(rule => rule.kind === "overline"))
            const glyph = s => doc.runs.find(item => item.text === s)
            verify(glyph("n").y < glyph("∑").y && glyph("i").y > glyph("∑").y)
            verify(!!glyph("∫") && !!glyph("t"))
            verify(doc.runs.every(item => !/[\\$^_]/.test(item.text)))
        }
        function test_displayPunctuation_data() {
            return [
                {tag: "period", text: "\\[\\frac{a}{b}\\].", mark: "."},
                {tag: "comma", text: "$$\\frac{a}{b}$$,", mark: ","},
                {tag: "multiline", text: "\\[\n \\frac{a}{b}\n\\] ;", mark: ";"},
                {tag: "multiline-dollar", text: "$$\n \\frac{a}{b}\n$$:", mark: ":"}
            ]
        }
        function test_displayPunctuation(row) {
            for (const width of [180, 540]) {
                const doc = thread.format(row.text + "\n**After**\n\\[\\sqrt{x}\\]", width)
                verify(!!doc)
                const bar = doc.rules.find(r => r.kind === "fraction")
                const mark = doc.runs.find(r => r.text === row.mark)
                verify(!!bar && !!mark && mark.x >= bar.x + bar.w - 0.1 && mark.x < width)
                verify(doc.rules.some(r => r.kind === "radical") && doc.runs.some(r => r.text === "After" && r.style === "bold"))
            }
        }
        function test_completedAnswers_data() {
            return [
                {tag: "boxed", text: "\\[\\boxed{x}\\]", symbol: "x"},
                {tag: "dollars", text: "$$\\boxed{3}$$", symbol: "3"},
                {tag: "punctuation", text: "\\[\\boxed{x}\\].", symbol: "x", period: true},
                {tag: "prose", text: "Use \\[\\boxed{\\frac{a}{b}}\\] here.", symbol: "a", prose: true},
                {tag: "matrix", text: "$$\n\\begin{matrix}\na&b\n\\end{matrix}\n$$"},
                {tag: "fence", text: "```latex\n\\begin{bmatrix}a&b\\\\c&d\\end{bmatrix}\n```", bracketed: true}
            ]
        }
        function test_completedAnswers(row) {
            const answer = "**Result**\n" + row.text + "\nPrice: $5 and `\\boxed{raw}`"
            for (const width of [320, 640]) {
                thread.width = width
                thread.messages = [{role: "assistant", pending: true}]
                thread.partial = answer
                const live = findChild(thread, "liveReply")
                verify(live.text === answer && live.textFormat === Text.PlainText && !runs(live).length)
                const body = show(answer), items = runs(body)
                const glyph = s => items.find(r => r.text === s)
                compare(thread.messages[0].text, answer)
                verify(items.some(r => r.text.includes("$5")) && !!glyph("\\boxed{raw}"))
                verify(items.every(r => r.textFormat === Text.PlainText && r.x >= -1 && r.x + r.width <= body.width + 1))
                if (row.symbol) {
                    verify(!!glyph(row.symbol) && !!findChild(body, "boxEdge"))
                    if (row.period) verify(!!glyph(".") && glyph(".").x > glyph(row.symbol).x)
                    if (row.prose) verify(!!findChild(body, "fraction") && !!glyph("Use") && !!glyph("here."))
                } else {
                    verify(!!glyph("a") && !!glyph("b") && glyph("a").x < glyph("b").x)
                    verify(!items.some(r => /[&`]|\\(begin|end)/.test(r.text)))
                    if (row.bracketed) {
                        verify(!!findChild(body, "delimiter") && !!glyph("c") && !!glyph("d"))
                        verify(glyph("a").y < glyph("c").y && glyph("b").y < glyph("d").y)
                    }
                }
            }
        }
        function test_localDisplayFallback_data() {
            return [
                {tag: "unsupported", text: "\\[\\colorbox{red}{x}\\]"},
                {tag: "group", text: "\\[\\frac{1}\\]"},
                {tag: "unclosed", text: "\\[\\unknown{x}"},
                {tag: "unclosed-dollar", text: "$$x_{1}"},
                {tag: "wide", text: "\\[" + "M".repeat(80) + "\\]"},
                {tag: "oversize", text: "\\[" + "M".repeat(534) + "\\]"},
                {tag: "multiline", text: "$$\n\\begin{tabular}{cc}\na&b\n\\end{tabular}\n$$"},
                {tag: "trailing-word", text: "\\[x\\]extra"},
                {tag: "dollars", text: "$$\\colorbox{red}{3}$$"},
                {tag: "punctuation", text: "\\[\\colorbox{red}{x}\\]."}
            ]
        }
        function test_localDisplayFallback(row) {
            for (const width of [180, 540]) {
                const doc = thread.format("\\(\\frac{1}{2}\\)\n" + row.text +
                                          "\nPrice: $5\n```\n\\] $$\n```\n\\[\\sqrt{z}\\]", width)
                verify(!!doc && doc.rules.some(r => r.kind === "radical") && doc.rules.some(r => r.kind === "fraction"))
                const text = doc.runs.map(r => r.text).join("")
                verify(text.includes(row.text.replace(/\n/g, "")), "Keep unsupported math literal")
                verify(text.includes("$5") && doc.runs.some(r => r.style === "code" && r.text === "\\] $$"))
            }
        }
        function test_passive() {
            const markup = "<img src='file:///never-read'> <a href='x'>plain</a>"
            const text = "**Safe**\n" + markup + "\n[description](https://example.invalid/)\n" +
                         "![sketch](file:///no-file) [link](javascript:test)"
            thread.messages = [{role: "user", text}, {role: "assistant", text, sources: [markup]}]
            const user = findChild(thread, "userMessage")
            verify(user.text === text && user.textFormat === Text.PlainText && !runs(user).length)
            const labels = findChild(thread, "sourceLabels")
            verify(labels.textFormat === Text.PlainText && labels.text.includes(markup))
            const rendered = runs(findChild(thread, "assistantMessage"))
            const words = rendered.map(item => item.text).join(" ")
            verify(rendered.every(item => item.textFormat === Text.PlainText))
            verify(words.includes("<img") && words.includes("description") && words.includes("sketch"))
            verify(!/example\.invalid|no-file|javascript:/.test(words), "No link destinations")
        }
        function test_plainFallback_data() {
            return [
                {tag: "plain", text: "Unformatted text"},
                {tag: "prices", text: "Was $20, now $9.99. Save $10!"},
                {tag: "variable", text: "Use $HOME:$PATH, or a stray $."},
                {tag: "unsupported", text: "\\[\\unknown{x}\\]"},
                {tag: "malformed", text: "\\(\\frac{2}\\)"},
                {tag: "unclosed", text: "```js\nunclosed"},
                {tag: "too-deep", text: "\\[" + "{".repeat(80) + "x" + "}".repeat(80) + "\\]"},
                {tag: "too-many", text: "**many** ".repeat(500)},
                {tag: "too-long", text: "# Title\n" + "x".repeat(8200)},
                {tag: "too-many-formulas", text: "\\(x\\) ".repeat(25)},
                {tag: "oversize-line", text: "\\[" + "x".repeat(2050) + "\\]\nPrice: $5\n" + equation},
                {tag: "too-wide", text: "\\[" + "M".repeat(90) + "\\]"}
            ]
        }
        function test_plainFallback(row) {
            const body = show(row.text)
            verify(!runs(body).length && body.text === row.text && body.textFormat === Text.PlainText)
            verify(body.height > 0 && body.width <= thread.width)
        }
        function test_stream() {
            thread.messages = [{role: "assistant", pending: true}]
            const live = findChild(thread, "liveReply")
            const answer = example + "\n" + equation + "."
            thread.partial = answer
            verify(live.text === answer && live.textFormat === Text.PlainText && !runs(live).length)
            verify(live.paintedHeight > 0 && live.visible, "A live reply is painted by the original Text item")
            const finalBody = show(answer)
            tryVerify(() => !!findChild(finalBody, "fraction") && runs(finalBody).length > 0)
            compare(finalBody.text, answer)
        }
        function test_historyReflow() {
            const entries = []
            for (let i = 0; i < 20; ++i) {
                entries.push({role: "user", text: "Prompt " + i})
                const text = i % 4 === 0 ? "[".repeat(32768) : (example + "\n" + equation + "\n").repeat(4)
                entries.push({role: "assistant", text})
            }
            thread.messages = entries
            const list = findChild(thread, "transcript")
            tryVerify(() => list.contentHeight > 20 * list.height && list.contentY > 0)
            const bubbles = list.contentItem.children[0].children.filter(child => !!child.modelData)
            compare(bubbles.length, 40)
            const current = bubbles[23]
            list.contentY = current.y + current.height * 0.25
            thread.following = false
            thread.rememberPosition()
            for (const size of [350, 800, 470, 640]) {
                thread.width = size
                tryVerify(() => Math.abs(list.contentY - current.y - current.height * 0.25) < 3)
                verify(current.width <= size && current.height > 0)
                let count = 0
                for (const bubble of bubbles) {
                    if (!bubble.mine) count += runs(findChild(bubble, "assistantMessage")).length
                }
                verify(count > 0 && count < 1000, "Only nearby rich messages should allocate drawing items")
            }
            verify(thread.messages.length === 40 && thread.messages[1].text.length === 32768)
        }
    }
}
