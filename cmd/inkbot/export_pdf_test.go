package main

import (
	"bytes"
	"compress/zlib"
	"context"
	"errors"
	"fmt"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// Validate PDF 1.4 header, exact 20-byte xref table offsets, trailer, and
// decompress every FlateDecode page stream to return its operator text.
func parseAndVerifyPDF14(t *testing.T, data []byte) []string {
	t.Helper()
	if !bytes.HasPrefix(data, []byte("%PDF-1.4\n")) {
		t.Fatalf("missing PDF-1.4 header")
	}
	if !bytes.HasSuffix(data, []byte("%%EOF\n")) {
		t.Fatalf("missing EOF marker")
	}
	sxIdx := bytes.LastIndex(data, []byte("startxref\n"))
	if sxIdx < 0 {
		t.Fatalf("missing startxref")
	}
	rest := string(data[sxIdx+len("startxref\n"):])
	line, _, _ := strings.Cut(rest, "\n")
	xrefOff, err := strconv.Atoi(strings.TrimSpace(line))
	if err != nil || xrefOff <= 0 || xrefOff >= len(data) {
		t.Fatalf("invalid startxref offset %q: %v", line, err)
	}
	if !bytes.HasPrefix(data[xrefOff:], []byte("xref\n")) {
		t.Fatalf("startxref does not point to xref table")
	}
	xrefSection := string(data[xrefOff:sxIdx])
	xrefLines := strings.Split(xrefSection, "\n")
	if len(xrefLines) < 3 {
		t.Fatalf("truncated xref section")
	}
	var base, count int
	if _, err := fmt.Sscanf(xrefLines[1], "%d %d", &base, &count); err != nil || base != 0 || count < 9 {
		t.Fatalf("bad xref header %q", xrefLines[1])
	}
	for objNum := 1; objNum < count; objNum++ {
		entry := xrefLines[2+objNum]
		if len(entry) != 19 { // 20 bytes minus the split '\n'
			t.Fatalf("xref entry %d wrong length %d: %q", objNum, len(entry), entry)
		}
		off, err := strconv.Atoi(entry[:10])
		if err != nil || off <= 0 || off >= xrefOff {
			t.Fatalf("bad offset for obj %d: %q", objNum, entry)
		}
		wantPrefix := fmt.Sprintf("%d 0 obj\n", objNum)
		if !bytes.HasPrefix(data[off:], []byte(wantPrefix)) {
			t.Fatalf("obj %d offset %d does not start with %q", objNum, off, wantPrefix)
		}
	}

	// Decompress every content stream and verify pure printable 7-bit ASCII
	// operators and balanced literal string parentheses.
	var streams []string
	pos := 0
	for {
		marker := bytes.Index(data[pos:], []byte("stream\n"))
		if marker < 0 {
			break
		}
		start := pos + marker + len("stream\n")
		endMarker := bytes.Index(data[start:], []byte("\nendstream"))
		if endMarker < 0 {
			t.Fatalf("unterminated PDF stream")
		}
		compressed := data[start : start+endMarker]
		zr, err := zlib.NewReader(bytes.NewReader(compressed))
		if err != nil {
			t.Fatalf("invalid FlateDecode stream: %v", err)
		}
		raw, err := io.ReadAll(zr)
		zr.Close()
		if err != nil {
			t.Fatalf("corrupt FlateDecode payload: %v", err)
		}
		for i, b := range raw {
			if b != '\n' && (b < 0x20 || b > 0x7E) {
				t.Fatalf("non-ASCII byte 0x%02x at offset %d in PDF stream", b, i)
			}
		}
		verifyBalancedPDFStrings(t, string(raw))
		streams = append(streams, string(raw))
		pos = start + endMarker + len("\nendstream")
	}
	if len(streams) == 0 {
		t.Fatalf("no PDF content streams found")
	}
	return streams
}

func verifyBalancedPDFStrings(t *testing.T, stream string) {
	t.Helper()
	inString := false
	escaped := false
	for i := 0; i < len(stream); i++ {
		c := stream[i]
		if inString {
			if escaped {
				escaped = false
				continue
			}
			if c == '\\' {
				escaped = true
				continue
			}
			if c == '(' {
				t.Fatalf("unescaped '(' inside PDF string at %d", i)
			}
			if c == ')' {
				inString = false
			}
		} else if c == '(' {
			inString = true
		}
	}
	if inString {
		t.Fatalf("unterminated PDF string literal")
	}
}

func TestExportPDFRenderAndStructure(t *testing.T) {
	fixedDate := time.Date(2026, 12, 30, 12, 0, 0, 0, time.UTC)
	reply := strings.Join([]string{
		"## Summary of Café Résumé",
		"Parentheses (like this) and backslash \\frac{1}{2} stay valid.",
		"- First bullet with Greek α + β ≤ γ → ∞ and CJK 東京 plus emoji 🚀.",
		"- Second bullet with long unbroken token: " + strings.Repeat("abcdefghij", 14),
		"",
		"```go",
		"func energy(m, c float64) float64 { return m * c * c }",
		"```",
		"",
		"---",
		"",
		strings.Repeat("Word-wrapped e-ink paragraph text explaining Carnot efficiency and thermodynamic reversibility in clear prose. ", 45),
	}, "\n")

	res, err := renderReplyPDF("Physics Notes — Café’s… (1)", "Explain α → β in detail?", reply, true, fixedDate)
	if err != nil {
		t.Fatalf("renderReplyPDF failed: %v", err)
	}
	if res.pages < 2 {
		t.Fatalf("expected multi-page PDF, got %d page(s)", res.pages)
	}
	if len(res.bytes) == 0 || len(res.bytes) > exportMaxPDFBytes {
		t.Fatalf("unexpected PDF size %d", len(res.bytes))
	}
	if !bytes.Contains(res.bytes, []byte("/Title <FEFF")) {
		t.Fatalf("expected UTF-16BE BOM Info /Title for non-ASCII title")
	}
	if !bytes.Contains(res.bytes, []byte("/MediaBox [0 0 594 792]")) {
		t.Fatalf("expected 3:4 portrait MediaBox [0 0 594 792]")
	}
	for _, font := range []string{"/BaseFont /Helvetica", "/BaseFont /Helvetica-Bold", "/BaseFont /Courier", "/BaseFont /Helvetica-Oblique"} {
		if !bytes.Contains(res.bytes, []byte(font)) {
			t.Fatalf("missing standard Type1 font %s", font)
		}
	}

	streams := parseAndVerifyPDF14(t, res.bytes)
	if len(streams) != res.pages {
		t.Fatalf("stream count %d != page count %d", len(streams), res.pages)
	}
	joined := strings.Join(streams, "\n")
	for _, want := range []string{
		`Physics Notes \227 Caf\351\222s\205 \(1\)`,
		`Saved from InkBot \267 2026-12-30`,
		`(Question) Tj`,
		`(Reply) Tj`,
		`alpha -> beta`,
		`\\frac{1}{2}`,
		`alpha + beta <= gamma -> inf`,
		`func energy\(m, c float64\)`,
		fmt.Sprintf("(Page 1 of %d) Tj", res.pages),
		fmt.Sprintf("(Page %d of %d) Tj", res.pages, res.pages),
	} {
		if !strings.Contains(joined, want) {
			t.Fatalf("PDF streams missing expected text %q", want)
		}
	}
	if !strings.Contains(res.previewText, "Question") || !strings.Contains(res.previewText, "--- Page 2 ---") {
		t.Fatalf("unexpected previewText: %q", res.previewText)
	}

	// Exclude question: Question header and text must be omitted.
	noQ, err := renderReplyPDF("Reply Only", "SECRET_QUESTION", "Simple answer.", false, fixedDate)
	if err != nil {
		t.Fatal(err)
	}
	noQStreams := strings.Join(parseAndVerifyPDF14(t, noQ.bytes), "\n")
	if strings.Contains(noQStreams, "SECRET_QUESTION") || strings.Contains(noQ.previewText, "SECRET_QUESTION") {
		t.Fatalf("excluded question leaked into PDF or preview")
	}
}

func TestExportPDFBoundsAndTitleSanitization(t *testing.T) {
	// Exceeding 32 pages must fail cleanly with errExportTooLarge.
	huge := strings.Repeat("Line of text for pagination overflow.\n\n", 1500)
	if _, err := renderReplyPDF("Too Long", "", huge, false, time.Now()); !errors.Is(err, errExportTooLarge) {
		t.Fatalf("expected errExportTooLarge, got %v", err)
	}

	// Title sanitization strips control chars, slashes, UUIDs, and derives defaults.
	uid := "00000001-bbaa-4000-9056-000000000001"
	got := sanitizeExportTitle("Notes/"+uid+"\n\t\\Draft", "", "")
	if strings.Contains(got, "/") || strings.Contains(got, "\\") || strings.Contains(got, uid) || got != "Notes [id] Draft" {
		t.Fatalf("unexpected sanitized title: %q", got)
	}
	if derived := sanitizeExportTitle("   ", "What is entropy?", "Entropy measures disorder."); derived != "What is entropy?" {
		t.Fatalf("unexpected derived title from question: %q", derived)
	}
	if derived := sanitizeExportTitle("", "", "# Carnot Cycle\nDetails..."); derived != "Carnot Cycle" {
		t.Fatalf("unexpected derived title from reply: %q", derived)
	}
	if fallback := sanitizeExportTitle("..", "", "   "); fallback != "InkBot Note" {
		t.Fatalf("unexpected fallback title: %q", fallback)
	}
	longTitle := sanitizeExportTitle(strings.Repeat("é", 200), "", "")
	if len([]rune(longTitle)) != exportMaxTitleRunes {
		t.Fatalf("title rune cap failed: got %d", len([]rune(longTitle)))
	}
}

func TestExportPDFWithPDFium(t *testing.T) {
	helper := os.Getenv("INKBOT_TEST_PDF_HELPER")
	if helper == "" {
		t.Skip("real PDFium runs under nix flake check on Linux")
	}
	fixedDate := time.Date(2026, 12, 30, 12, 0, 0, 0, time.UTC)
	reply := "## Thermodynamics\nCarnot efficiency depends on T_hot and T_cold: η = 1 - T_c / T_h.\n\n" +
		"```python\ndef eta(tc, th):\n    return 1.0 - tc / th\n```\n\n" +
		strings.Repeat("Reversible heat engines achieve maximum theoretical efficiency across isothermal and adiabatic steps. ", 36)
	res, err := renderReplyPDF("Café Physics", "How does Carnot efficiency work?", reply, true, fixedDate)
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "exported.pdf")
	if err := os.WriteFile(path, res.bytes, 0600); err != nil {
		t.Fatal(err)
	}
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()

	ctx := context.Background()
	book, err := openPDFWithHelper(ctx, f, helper)
	if err != nil {
		t.Fatalf("PDFium rejected exported PDF: %v", err)
	}
	if book.pageCount() != res.pages {
		t.Fatalf("PDFium page count %d != rendered %d", book.pageCount(), res.pages)
	}

	var allText strings.Builder
	for p := 1; p <= book.pageCount(); p++ {
		text, img, err := book.readPage(ctx, p, p == 1)
		if err != nil {
			t.Fatalf("PDFium failed reading page %d: %v", p, err)
		}
		allText.WriteString(text)
		allText.WriteByte('\n')
		if p == 1 {
			pic, err := png.Decode(bytes.NewReader(img))
			if err != nil {
				t.Fatalf("PDFium page 1 PNG decode failed: %v", err)
			}
			darkPixels := 0
			bounds := pic.Bounds()
			for y := bounds.Min.Y; y < bounds.Max.Y; y++ {
				for x := bounds.Min.X; x < bounds.Max.X; x++ {
					r, g, b, _ := pic.At(x, y).RGBA()
					if r < 0x8000 && g < 0x8000 && b < 0x8000 {
						darkPixels++
					}
				}
			}
			if darkPixels < 200 {
				t.Fatalf("expected rendered text ink on page 1, only found %d dark pixels", darkPixels)
			}
		}
	}
	extracted := allText.String()
	for _, want := range []string{"Café Physics", "How does Carnot efficiency work?", "Thermodynamics", "def eta(tc, th):", fmt.Sprintf("Page %d of %d", res.pages, res.pages)} {
		if !strings.Contains(extracted, want) {
			t.Fatalf("PDFium extracted text missing %q:\n%s", want, extracted)
		}
	}
}
