// Recognize math in completed replies, never in literal code or currency.
import QtQuick 2.15
import QtTest 1.3
import ".."

Rectangle {
    width: 820
    height: 780
    color: "white"
    Transcript { id: thread; width: 740; height: 750; em: 22 }
    TestCase {
        name: "MathRecognition"
        when: windowShown
        readonly property string part: "\\frac{a_{1}}{b_{2}}"
        function visibleText(layout) { return layout.runs.map(r => r.text).join("") }
        function test_surrounds_data() {
            return [
                {tag: "after colon", raw: "Result: \\[" + part + "\\]."},
                {tag: "before prose", raw: "\\[" + part + "\\] is the ratio."},
                {tag: "both", raw: "So $$" + part + "$$ applies here."},
                {tag: "bold label", raw: "**Answer:** \\[" + part + "\\] (check the units)."},
                {tag: "bold answer", raw: "**\\(" + part + "\\)**"},
                {tag: "list", raw: "1. Compute $$" + part + "$$ first."},
                {tag: "line break", raw: "Evaluate \\(\n" + part + "\n\\) first."},
                {tag: "multiline", raw: "Hence: $$\r\n" + part + "\r\n$$, as required."},
                {tag: "two", raw: "Use \\[" + part + "\\] then $$" + part + "$$.", count: 2},
                {tag: "beside price", raw: "Costs $12; use $" + part + "$."},
                {tag: "math fence", raw: "```math\n" + part + "\n```"},
                {tag: "latex fence", raw: "~~~latex\n\\[\n" + part + "\n\\].\n~~~"},
                {tag: "tex fence", raw: "``` TeX\n$$" + part + "$$\n```"}
            ]
        }
        function test_surrounds(row) {
            for (const width of [160, 680]) {
                const layout = thread.format(row.raw, width)
                verify(!!layout)
                compare(layout.rules.filter(r => r.kind === "fraction").length, row.count || 1)
                const text = visibleText(layout)
                verify(!text.includes("frac") && !text.includes("_{"))
                for (const word of ["Result:", "Answer:", "first.", "ratio.", "$12;", "required."])
                    if (row.raw.includes(word)) verify(text.includes(word), word)
                verify(layout.w <= width && layout.height > 0)
            }
        }
        function test_polynomial_data() {
            const p = "ax^2+bx+c=0"
            return ["Solve $" + p + "$.", "$$" + p + "$$", "```math\n" + p + "\n```",
                    "**Answer: $" + p + "$**", "It costs $20–$30. Then $E=mc^2$."]
                .map((raw, i) => ({tag: String(i), raw}))
        }
        function test_polynomial(row) {
            const layout = thread.format(row.raw, 640)
            verify(!!layout && layout.runs.some(r => r.text === "2" && r.size < thread.em))
            verify(!visibleText(layout).includes("^"))
            if (row.raw.startsWith("It")) verify(visibleText(layout).includes("$20–$30."))
        }
        function test_malformedThenGood() {
            for (const prefix of ["\\(x_{1}+y_{2} but ", "\\[x^{2} or ", "$$x_1 and ", "\\[\\unknown{x}\\] or ",
                                  "snake_case then ", "a * b and "]) {
                const layout = thread.format(prefix + "\\[" + part + "\\].", 640)
                verify(!!layout && layout.rules.some(r => r.kind === "fraction"), prefix)
                verify(visibleText(layout).includes(prefix.trim()), prefix)
            }
        }
        function test_identifierBoundaries() {
            const raw = "a_b, [label](https://host.invalid/path_b) `c_d` and x**2 + y**2 then \\(" + part + "\\)"
            const layout = thread.format(raw, 640)
            verify(!!layout && layout.rules.some(r => r.kind === "fraction"))
            verify(layout.runs.some(r => r.style === "code" && r.text === "c_d"))
            const text = visibleText(layout)
            verify(text.includes("a_b") && text.includes("label") && !text.includes("host.invalid"))
            verify(text.includes("x**2 + y**2"))
            const combined = thread.format("計算\\[" + part + "\\]です。", 640)
            verify(!!combined && combined.rules.some(r => r.kind === "fraction"))
            verify(visibleText(combined).includes("計算") && visibleText(combined).includes("です。"))
        }
        function test_literal_data() {
            const samples = ["C:\\(Backup\\)\\file", "C:\\[bin\\]", "logs\\(v2\\)", "/tmp/$x$/notes", "$HOME/$PATH",
                             "Cost $20 and change ($).", "Was $5.00, now $10.00!", "Total $20$", "File $DATA_DIR$",
                             "Shell $$PID$$", "\\(x_{a}+y_{b}", "\\frac{a_{1}}{b_{2}}", "\\[x\\]extra",
                             "\\[\\unknown{x_{a}+y_{b}}\\]", "\\\\(temp\\\\)", "$$\\unknown{x}$$",
                             'Path "C:\\(Backup\\)".', "Open (C:\\[Archive\\]).", "..\\(Backup\\).zip", "$-4.00$",
                             "Use a_b or c_d and <name>.", "Pay $10–$30 per item", "Echo $$ and $PATH.",
                             "Folder D:\\資料\\(記録\\).", 'echo "$x$"', 'const s = "\\(literal\\)";',
                             "    s = \\(literal\\)", "<code>\\(literal\\)</code>", "$20-$", "Cost: $10+tx$",
                             "Compute x**2 + y**2", "Value x**y**z"]
            return samples.map((raw, i) => ({tag: String(i), raw}))
        }
        function test_literal(row) {
            compare(thread.format(row.raw, 660), null)
            const rich = thread.format("**Note**\n" + row.raw + "\n\\[\\sqrt{x}\\]", 660)
            verify(!!rich && rich.rules.some(r => r.kind === "radical"))
            // Leading indentation in a rich row is a measured x offset.
            verify(visibleText(rich).includes(row.raw.trim()), row.raw)
            if (row.raw.startsWith("    ")) verify(rich.runs.some(r => r.text === row.raw.trim() && r.x > 0))
        }
        function test_code_data() {
            return ["`$" + part + "$`", "``a ` tick $" + part + "$``", "```\n\\[" + part + "\\]\n```",
                    "~~~js\nlet price = '$" + part + "$'\n~~~", "```python title\n\\[" + part + "\\]\n```",
                    "````markdown\n```math\n" + part + "\n```\n````", "```latex\n\\unknown{x} " + part + "\n```",
                    "```python\n\\begin{matrix}" + part + "\\end{matrix}\n```", "`a_b ``\\[" + part + "\\]`` end`"]
                    .map((raw, i) => ({tag: String(i), raw}))
        }
        function test_code(row) {
            const layout = thread.format(row.raw + "\n**After**", 620)
            verify(!!layout && !layout.rules.some(r => r.kind === "fraction"))
            verify(visibleText(layout).includes(part) && layout.runs.some(r => r.text === "After" && r.style === "bold"))
        }
        function test_independentRows() {
            const raw = "```math\nx = 1\ny = 2\n```"
            const layout = thread.format(raw, 640)
            verify(layout && layout.runs.length === 2 && layout.runs.every(r => r.style === "code"))
            verify(layout.runs[0].y < layout.runs[1].y)
        }
        function test_bounds() {
            const quotes = Array(119).fill("> **x** `y`")
            verify(!!thread.format(quotes.concat(["> **x** `y`"]).join("\n"), 640))
            compare(thread.format(quotes.concat(["> **x** `y` *z*"]).join("\n"), 640), null)
            compare(thread.format("```math\n" + part + "\n``\n", 640), null)
            compare(thread.format("```math\n" + "x".repeat(2049) + "\n```", 640), null)
            compare(thread.format(("Result: \\[x\\]\n").repeat(25), 640), null)
            const raw = "Before \\[\\frac{x_{1}}{y_{2}}\\] after."
            thread.messages = [{role: "assistant", pending: true}]
            thread.partial = raw
            const active = findChild(thread, "liveReply")
            compare(active.text, raw)
            compare(active.textFormat, Text.PlainText)
            thread.messages = [{role: "assistant", text: raw}]
            tryVerify(() => !!findChild(thread, "fraction"))
            compare(thread.messages[0].text, raw)
            compare(findChild(thread, "assistantMessage").text, raw)
            thread.messages = []
        }
    }
}
