package main

import (
	"bytes"
	"compress/zlib"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf16"
	"unicode/utf8"
)

const (
	exportRequestBytes    = 64 << 10
	exportMaxTitleRunes   = 120
	exportMaxTitleBytes   = 256
	exportMaxPages        = 32
	exportMaxPDFBytes     = 512 << 10
	exportMaxPreviewBytes = 16 << 10
	exportTicketLifetime  = 120 * time.Second

	// Exact 3:4 portrait aspect ratio matching reMarkable 1404x1872 screens.
	pdfPageWidth   = 594.0
	pdfPageHeight  = 792.0
	pdfMarginX     = 48.0
	pdfMarginTop   = 54.0
	pdfBodyBottom  = 60.0
	pdfFooterRuleY = 44.0
	pdfFooterTextY = 28.0
	pdfContentW    = pdfPageWidth - 2*pdfMarginX
)

var (
	errExportTooLarge = errors.New("Reply is too long to export as a single PDF.")
	exportStale       = &problem{http.StatusGone, "This PDF preview expired or changed. Preview again before saving."}
	exportUnavailable = &problem{http.StatusServiceUnavailable, "Could not save PDF. Check storage permissions and free space."}
)

type exportTicket struct {
	id          string
	expires     time.Time
	root        string
	owner       os.FileInfo
	parent      string
	folderLabel string
	title       string
	pages       int
	pdf         []byte
}

// One bounded, expiring in-memory PDF preview ticket per bridge.
type exportTickets struct {
	mu      sync.Mutex
	closed  bool
	pending *exportTicket
	timer   *time.Timer
}

func validExportTicket(ticket string) bool {
	return len(ticket) == 64 && validRequestID(ticket[:32]) && validRequestID(ticket[32:])
}

func (t *exportTickets) put(p *exportTicket) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.closed {
		return false
	}
	if t.timer != nil {
		t.timer.Stop()
	}
	id := randomHex(32)
	p.id = id
	p.expires = time.Now().Add(exportTicketLifetime)
	t.pending = p
	t.timer = time.AfterFunc(exportTicketLifetime, func() { t.take(id) })
	return true
}

func (t *exportTickets) take(id string) *exportTicket {
	t.mu.Lock()
	defer t.mu.Unlock()
	p := t.pending
	if p == nil || (id != "" && p.id != id) {
		return nil
	}
	if t.timer != nil {
		t.timer.Stop()
	}
	t.pending, t.timer = nil, nil
	return p
}

func (t *exportTickets) invalidate() {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.closed = true
	if t.timer != nil {
		t.timer.Stop()
	}
	t.pending, t.timer = nil, nil
}

func (t *exportTickets) clear() {
	t.take("")
}

type exportRequest struct {
	session         string
	action          string
	ticket          string
	title           string
	question        string
	reply           string
	includeQuestion bool
	sourceDocID     string
	extra           map[string]json.RawMessage
}

func (q *exportRequest) take(key string, dst any) bool {
	value := q.extra[key]
	delete(q.extra, key)
	return len(value) > 0 && !bytes.Equal(value, []byte("null")) && json.Unmarshal(value, dst) == nil
}

func decodeExportRequest(raw []byte) (exportRequest, bool) {
	q := exportRequest{extra: make(map[string]json.RawMessage)}
	d := json.NewDecoder(bytes.NewReader(raw))
	if v, err := d.Token(); err != nil || v != json.Delim('{') || !utf8.Valid(raw) {
		return q, false
	}
	for d.More() {
		k, err := d.Token()
		key, ok := k.(string)
		var value json.RawMessage
		if err != nil || !ok || len(key) > 32 || len(q.extra) >= 12 || q.extra[key] != nil || d.Decode(&value) != nil {
			return q, false
		}
		q.extra[key] = value
	}
	if v, err := d.Token(); err != nil || v != json.Delim('}') || len(bytes.TrimSpace(raw[d.InputOffset():])) != 0 ||
		!q.take("session", &q.session) || q.session == "" || !q.take("action", &q.action) {
		return q, false
	}
	switch q.action {
	case "preview":
		if !q.take("reply", &q.reply) || strings.TrimSpace(q.reply) == "" || len(q.reply) > maxReplyBytes {
			return q, false
		}
		if q.extra["title"] != nil {
			if !q.take("title", &q.title) || len(q.title) > exportMaxTitleBytes {
				return q, false
			}
		}
		if q.extra["question"] != nil {
			if !q.take("question", &q.question) || len(q.question) > maxUserBytes {
				return q, false
			}
		}
		if q.extra["includeQuestion"] != nil {
			if !q.take("includeQuestion", &q.includeQuestion) {
				return q, false
			}
		}
		if q.extra["sourceDocId"] != nil {
			if !q.take("sourceDocId", &q.sourceDocID) {
				return q, false
			}
			if q.sourceDocID != "" {
				id := localUUID(q.sourceDocID)
				if id == "" {
					return q, false
				}
				q.sourceDocID = id
			}
		}
		return q, len(q.extra) == 0
	case "confirm", "cancel":
		if !q.take("ticket", &q.ticket) || !validExportTicket(q.ticket) {
			return q, false
		}
		return q, len(q.extra) == 0
	default:
		return q, false
	}
}

func sanitizeExportTitle(raw, question, reply string) string {
	clean := func(s string) string {
		s = documentUUID.ReplaceAllString(s, "[id]")
		s = strings.Map(func(r rune) rune {
			switch {
			case r == '/' || r == '\\':
				return ' '
			case unicode.IsControl(r) || unicode.Is(unicode.Cf, r):
				return ' '
			}
			return r
		}, s)
		s = strings.Join(strings.Fields(s), " ")
		if s == "." || s == ".." {
			return ""
		}
		if r := []rune(s); len(r) > exportMaxTitleRunes {
			return strings.TrimSpace(string(r[:exportMaxTitleRunes]))
		}
		return s
	}
	if t := clean(raw); t != "" {
		return t
	}
	for _, src := range []string{question, reply} {
		for _, line := range strings.Split(src, "\n") {
			line = strings.TrimSpace(strings.TrimLeft(line, "#*-•> \t"))
			if line == "" {
				continue
			}
			t := clean(line)
			if r := []rune(t); len(r) > 64 {
				t = strings.TrimSpace(string(r[:64]))
			}
			if t != "" {
				return t
			}
		}
	}
	return "InkBot Note"
}

func newUUIDv4() (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return fmt.Sprintf("%08x-%04x-%04x-%04x-%012x",
		b[0:4], b[4:6], b[6:8], b[8:10], b[10:16]), nil
}

// Walk a CollectionType ancestor chain read-only, rejecting cycles, trash or hidden folders.
func resolveCollectionPath(ctx context.Context, dir *os.File, folderID string) (string, bool) {
	var parts []string
	seen := make(map[string]bool)
	id := localUUID(folderID)
	if id == "" {
		return "", false
	}
	for id != "" {
		if ctx.Err() != nil || seen[id] || len(seen) >= maxFolderDepth || localUUID(id) != id {
			return "", false
		}
		seen[id] = true
		var m struct {
			Type, Parent, VisibleName, ID          string
			Deleted, Trashed, Archived, IsArchived bool
			CloudOnly, IsCloudOnly                 bool
			Hidden, IsHidden                       bool
		}
		if libraryJSON(dir, id+".metadata", 64<<10, &m) != nil || m.Type != "CollectionType" ||
			m.Deleted || m.Trashed || m.Archived || m.IsArchived ||
			m.CloudOnly || m.IsCloudOnly || m.Hidden || m.IsHidden ||
			(m.ID != "" && localUUID(m.ID) != id) {
			return "", false
		}
		name := strings.TrimSpace(strings.Map(func(r rune) rune {
			switch {
			case r == '/' || r == '\\':
				return '∕'
			case unicode.IsControl(r) || unicode.Is(unicode.Cf, r):
				return ' '
			}
			return r
		}, documentUUID.ReplaceAllString(m.VisibleName, "[id]")))
		if name == "" || name == "." || name == ".." || len(name) > 1024 {
			return "", false
		}
		parts = append([]string{name}, parts...)
		next := localUUID(m.Parent)
		if next == "" && m.Parent != "" {
			return "", false
		}
		id = next
	}
	if len(parts) == 0 {
		return "", false
	}
	return pathTail(strings.Join(parts, "/"), maxSourceRunes), true
}

func resolveExportFolder(ctx context.Context, dir *os.File, sourceDocID string) (string, string) {
	if sourceDocID == "" {
		return "", "My files"
	}
	var m struct {
		Type, Parent, ID                       string
		Deleted, Trashed, Archived, IsArchived bool
		CloudOnly, IsCloudOnly                 bool
		Hidden, IsHidden                       bool
	}
	if libraryJSON(dir, sourceDocID+".metadata", 64<<10, &m) != nil || m.Type != "DocumentType" ||
		m.Deleted || m.Trashed || m.Archived || m.IsArchived ||
		m.CloudOnly || m.IsCloudOnly || m.Hidden || m.IsHidden ||
		(m.ID != "" && localUUID(m.ID) != sourceDocID) {
		return "", "My files"
	}
	if m.Parent == "" {
		return "", "My files"
	}
	parent := localUUID(m.Parent)
	if parent == "" {
		return "", "My files"
	}
	label, ok := resolveCollectionPath(ctx, dir, parent)
	if !ok {
		return "", "My files"
	}
	return parent, label
}

// Pure-Go PDF 1.4 rendering for standalone e-ink reply documents.

type pdfLineKind int

const (
	pdfLineBody pdfLineKind = iota
	pdfLineTitle
	pdfLineSubtitle
	pdfLineHeading
	pdfLineQuestion
	pdfLineBullet
	pdfLineCode
	pdfLineRule
	pdfLineSpacer
)

type pdfRenderedLine struct {
	kind   pdfLineKind
	text   string
	indent float64
}

type pdfDocumentResult struct {
	bytes       []byte
	pages       int
	previewText string
}

// Map arbitrary Unicode / LaTeX symbols to valid WinAnsi (CP1252) bytes so
// standard Type1 PDF streams are always well-formed and legible on e-ink.
func toWinAnsi(s string) []byte {
	out := make([]byte, 0, len(s))
	appendASCII := func(a string) {
		out = append(out, a...)
	}
	for _, r := range s {
		if r >= 0x20 && r <= 0x7E {
			out = append(out, byte(r))
			continue
		}
		if r == '\t' {
			appendASCII("    ")
			continue
		}
		if r == '\n' || r == '\r' || unicode.IsControl(r) || unicode.Is(unicode.Cf, r) {
			continue
		}
		if b, ok := winAnsiByte(r); ok {
			out = append(out, b)
			continue
		}
		if rep, ok := unicodeASCIIFallback[r]; ok {
			appendASCII(rep)
			continue
		}
		if unicode.IsSpace(r) {
			out = append(out, ' ')
			continue
		}
		out = append(out, '?')
	}
	return out
}

func winAnsiByte(r rune) (byte, bool) {
	if r >= 0xA0 && r <= 0xFF {
		if r == 0xA0 || r == 0xAD {
			return ' ', true
		}
		return byte(r), true
	}
	switch r {
	case 0x20AC:
		return 0x80, true // €
	case 0x201A:
		return 0x82, true // ‚
	case 0x0192:
		return 0x83, true // ƒ
	case 0x201E:
		return 0x84, true // „
	case 0x2026:
		return 0x85, true // …
	case 0x2020:
		return 0x86, true // †
	case 0x2021:
		return 0x87, true // ‡
	case 0x02C6:
		return 0x88, true // ˆ
	case 0x2030:
		return 0x89, true // ‰
	case 0x0160:
		return 0x8A, true // Š
	case 0x2039:
		return 0x8B, true // ‹
	case 0x0152:
		return 0x8C, true // Œ
	case 0x017D:
		return 0x8E, true // Ž
	case 0x2018:
		return 0x91, true // ‘
	case 0x2019:
		return 0x92, true // ’
	case 0x201C:
		return 0x93, true // “
	case 0x201D:
		return 0x94, true // ”
	case 0x2022:
		return 0x95, true // •
	case 0x2013:
		return 0x96, true // –
	case 0x2014:
		return 0x97, true // —
	case 0x02DC:
		return 0x98, true // ˜
	case 0x2122:
		return 0x99, true // ™
	case 0x0161:
		return 0x9A, true // š
	case 0x203A:
		return 0x9B, true // ›
	case 0x0153:
		return 0x9C, true // œ
	case 0x017E:
		return 0x9E, true // ž
	case 0x0178:
		return 0x9F, true // Ÿ
	}
	return 0, false
}

var unicodeASCIIFallback = map[rune]string{
	'→': "->", '←': "<-", '↔': "<->", '⇒': "=>", '⇐': "<=", '⇔': "<=>",
	'↦': "|->", '↑': "^", '↓': "v",
	'≤': "<=", '≥': ">=", '≠': "!=", '≈': "~=", '≡': "==", '∼': "~",
	'∞': "inf", '−': "-", '‐': "-", '‑': "-", '‒': "-", '―': "--",
	'∗': "*", '⋅': "*", '∙': "*", '∘': "o",
	'√': "sqrt", '∑': "sum", '∏': "prod", '∫': "int", '∂': "d", '∇': "grad",
	'∈': " in ", '∉': " not in ", '⊂': " subset ", '⊆': " subseteq ",
	'∪': " U ", '∩': " n ", '∅': "{}", '∀': "forall ", '∃': "exists ",
	'∧': " and ", '∨': " or ", '⊕': "(+)", '⊗': "(x)", '∝': "~", '∠': "angle ",
	'α': "alpha", 'β': "beta", 'γ': "gamma", 'δ': "delta", 'ε': "epsilon", 'ϵ': "epsilon",
	'ζ': "zeta", 'η': "eta", 'θ': "theta", 'ι': "iota", 'κ': "kappa", 'λ': "lambda",
	'μ': "mu", 'ν': "nu", 'ξ': "xi", 'π': "pi", 'ρ': "rho", 'σ': "sigma", 'ς': "sigma",
	'τ': "tau", 'υ': "upsilon", 'φ': "phi", 'ϕ': "phi", 'χ': "chi", 'ψ': "psi", 'ω': "omega",
	'Γ': "Gamma", 'Δ': "Delta", 'Θ': "Theta", 'Λ': "Lambda", 'Ξ': "Xi", 'Π': "Pi",
	'Σ': "Sigma", 'Φ': "Phi", 'Ψ': "Psi", 'Ω': "Omega",
	'⁰': "^0", '⁴': "^4", '⁵': "^5", '⁶': "^6", '⁷': "^7", '⁸': "^8", '⁹': "^9",
	'⁺': "^+", '⁻': "^-", 'ⁿ': "^n",
	'₀': "_0", '₁': "_1", '₂': "_2", '₃': "_3", '₄': "_4",
	'₅': "_5", '₆': "_6", '₇': "_7", '₈': "_8", '₉': "_9",
	'✓': "[x]", '✔': "[x]", '✗': "[ ]", '✘': "[ ]", '★': "*", '☆': "*",
	'∕': "/",
}

// Convert UTF-8 text into a clean printable string whose runes are all WinAnsi
// representable, so previewText and rendered PDF lines match faithfully.
func normalizePDFLineText(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		if r >= 0x20 && r <= 0x7E {
			b.WriteRune(r)
			continue
		}
		if r == '\t' {
			b.WriteString("    ")
			continue
		}
		if r == '\n' || r == '\r' || unicode.IsControl(r) || unicode.Is(unicode.Cf, r) {
			continue
		}
		if _, ok := winAnsiByte(r); ok {
			if r == 0xA0 || r == 0xAD {
				b.WriteByte(' ')
			} else {
				b.WriteRune(r)
			}
			continue
		}
		if rep, ok := unicodeASCIIFallback[r]; ok {
			b.WriteString(rep)
			continue
		}
		if unicode.IsSpace(r) {
			b.WriteByte(' ')
			continue
		}
		b.WriteByte('?')
	}
	return b.String()
}

func pdfEscapeWinAnsi(s string) string {
	raw := toWinAnsi(s)
	var b strings.Builder
	b.Grow(len(raw) + 8)
	for _, c := range raw {
		switch {
		case c == '\\' || c == '(' || c == ')':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c >= 0x20 && c <= 0x7E:
			b.WriteByte(c)
		default:
			fmt.Fprintf(&b, "\\%03o", c)
		}
	}
	return b.String()
}

// Encode a PDF 1.4 Info dictionary text string (§3.8.1): literal ASCII when
// purely 7-bit printable, otherwise UTF-16BE hex with BOM (<FEFF...>) so
// punctuation like em-dash, curly quotes, ellipsis and accents decode cleanly.
func pdfEncodeInfoText(s string) string {
	ascii := true
	for _, r := range s {
		if r < 0x20 || r > 0x7E {
			ascii = false
			break
		}
	}
	if ascii {
		return "(" + pdfEscapeWinAnsi(s) + ")"
	}
	units := utf16.Encode([]rune(s))
	var b strings.Builder
	b.Grow(6 + len(units)*4)
	b.WriteString("<FEFF")
	for _, u := range units {
		fmt.Fprintf(&b, "%04X", u)
	}
	b.WriteByte('>')
	return b.String()
}

// Conservative glyph width factor (in units of fontSize) for PDF Base-14 fonts.
func pdfCharWidthFactor(c byte, mono, bold bool) float64 {
	if mono {
		return 0.60
	}
	var w float64
	switch c {
	case ' ':
		w = 0.28
	case 'i', 'l', 'I', '!', '|', '.', ',', ':', ';', '\'', '`':
		w = 0.29
	case 'j', 'f', 't', 'r', '(', ')', '[', ']', '{', '}', '-', '"', '/', '\\':
		w = 0.35
	case 'm', 'w', 'M', 'W', '@', '%', 0x97, 0x85:
		w = 0.86
	case 'G', 'O', 'Q', 'C', 'D', 'H', 'N', 'U', 'A', 'B', 'K', 'R', 'V', 'X', 'Y', '&':
		w = 0.72
	default:
		if c >= 'A' && c <= 'Z' {
			w = 0.67
		} else {
			w = 0.56
		}
	}
	if bold {
		w *= 1.06
	}
	return w * 1.04 // slight safety cushion to prevent right-edge clipping
}

func pdfMeasureWidth(s string, fontSize float64, mono, bold bool) float64 {
	var total float64
	for _, c := range toWinAnsi(s) {
		total += pdfCharWidthFactor(c, mono, bold)
	}
	return total * fontSize
}

func pdfWrapText(text string, maxWidth, fontSize float64, mono, bold bool) []string {
	clean := normalizePDFLineText(text)
	if strings.TrimSpace(clean) == "" {
		return nil
	}
	if mono {
		return pdfWrapPreservingSpaces(clean, maxWidth, fontSize)
	}
	words := strings.Fields(clean)
	if len(words) == 0 {
		return nil
	}
	var lines []string
	var cur strings.Builder
	curW := 0.0
	spaceW := pdfMeasureWidth(" ", fontSize, false, bold)

	flush := func() {
		if cur.Len() > 0 {
			lines = append(lines, cur.String())
			cur.Reset()
			curW = 0
		}
	}

	for _, word := range words {
		ww := pdfMeasureWidth(word, fontSize, false, bold)
		if cur.Len() > 0 && curW+spaceW+ww <= maxWidth {
			cur.WriteByte(' ')
			cur.WriteString(word)
			curW += spaceW + ww
			continue
		}
		if cur.Len() > 0 {
			flush()
		}
		if ww <= maxWidth {
			cur.WriteString(word)
			curW = ww
			continue
		}
		// Hard-wrap long unbroken tokens (URLs, paths, formulas).
		for _, r := range word {
			piece := string(r)
			rw := pdfMeasureWidth(piece, fontSize, false, bold)
			if cur.Len() > 0 && curW+rw > maxWidth {
				flush()
			}
			cur.WriteRune(r)
			curW += rw
		}
	}
	flush()
	return lines
}

func pdfWrapPreservingSpaces(line string, maxWidth, fontSize float64) []string {
	maxCols := int(maxWidth / (0.60 * fontSize))
	if maxCols < 12 {
		maxCols = 12
	}
	runes := []rune(line)
	if len(runes) == 0 {
		return []string{""}
	}
	var out []string
	for len(runes) > maxCols {
		out = append(out, string(runes[:maxCols]))
		runes = runes[maxCols:]
	}
	out = append(out, string(runes))
	return out
}

func pdfLineSpec(kind pdfLineKind) (font string, size, leading float64, mono, bold bool) {
	switch kind {
	case pdfLineTitle:
		return "/F2", 18, 23, false, true
	case pdfLineSubtitle:
		return "/F4", 9.5, 14, false, false
	case pdfLineHeading:
		return "/F2", 13, 18.5, false, true
	case pdfLineQuestion:
		return "/F1", 11, 15.5, false, false
	case pdfLineBullet:
		return "/F1", 11.5, 16.5, false, false
	case pdfLineCode:
		return "/F3", 9.5, 13.5, true, false
	case pdfLineRule:
		return "", 0, 12, false, false
	case pdfLineSpacer:
		return "", 0, 8, false, false
	default:
		return "/F1", 11.5, 16.5, false, false
	}
}

func layoutMarkdownBlock(text string, defaultKind pdfLineKind) []pdfRenderedLine {
	var out []pdfRenderedLine
	rawLines := strings.Split(strings.ReplaceAll(text, "\r\n", "\n"), "\n")
	inCode := false
	prevBlank := true

	appendSpacer := func() {
		if len(out) > 0 && !prevBlank {
			out = append(out, pdfRenderedLine{kind: pdfLineSpacer})
			prevBlank = true
		}
	}

	for _, raw := range rawLines {
		trimmed := strings.TrimSpace(raw)
		if strings.HasPrefix(trimmed, "```") {
			if !inCode {
				appendSpacer()
			}
			inCode = !inCode
			if !inCode {
				appendSpacer()
			}
			continue
		}
		if inCode {
			_, size, _, _, _ := pdfLineSpec(pdfLineCode)
			for _, wrapped := range pdfWrapPreservingSpaces(normalizePDFLineText(raw), pdfContentW-20, size) {
				out = append(out, pdfRenderedLine{kind: pdfLineCode, text: wrapped, indent: 14})
			}
			prevBlank = false
			continue
		}
		if trimmed == "" {
			appendSpacer()
			continue
		}
		if defaultKind == pdfLineBody && (trimmed == "---" || trimmed == "***" || trimmed == "___") {
			out = append(out, pdfRenderedLine{kind: pdfLineRule})
			prevBlank = true
			continue
		}
		if defaultKind == pdfLineBody && strings.HasPrefix(trimmed, "#") {
			rest := strings.TrimLeft(trimmed, "#")
			if len(rest) < len(trimmed) && (strings.HasPrefix(rest, " ") || strings.HasPrefix(rest, "\t")) {
				heading := strings.TrimSpace(rest)
				if heading != "" {
					appendSpacer()
					_, size, _, _, bold := pdfLineSpec(pdfLineHeading)
					for _, wrapped := range pdfWrapText(heading, pdfContentW, size, false, bold) {
						out = append(out, pdfRenderedLine{kind: pdfLineHeading, text: wrapped})
					}
					prevBlank = false
					continue
				}
			}
		}
		if defaultKind == pdfLineBody {
			var bulletBody string
			switch {
			case strings.HasPrefix(trimmed, "- "):
				bulletBody = strings.TrimSpace(trimmed[2:])
			case strings.HasPrefix(trimmed, "* "):
				bulletBody = strings.TrimSpace(trimmed[2:])
			case strings.HasPrefix(trimmed, "• "):
				bulletBody = strings.TrimSpace(strings.TrimPrefix(trimmed, "• "))
			}
			if bulletBody != "" {
				_, size, _, _, bold := pdfLineSpec(pdfLineBullet)
				wrapped := pdfWrapText(bulletBody, pdfContentW-18, size, false, bold)
				for i, w := range wrapped {
					if i == 0 {
						out = append(out, pdfRenderedLine{kind: pdfLineBullet, text: "• " + w, indent: 8})
					} else {
						out = append(out, pdfRenderedLine{kind: pdfLineBullet, text: w, indent: 18})
					}
				}
				prevBlank = false
				continue
			}
		}
		indent := 0.0
		if defaultKind == pdfLineQuestion {
			indent = 12.0
		}
		_, size, _, mono, bold := pdfLineSpec(defaultKind)
		for _, wrapped := range pdfWrapText(trimmed, pdfContentW-indent, size, mono, bold) {
			out = append(out, pdfRenderedLine{kind: defaultKind, text: wrapped, indent: indent})
		}
		prevBlank = false
	}
	return out
}

func renderReplyPDF(title, question, reply string, includeQuestion bool, date time.Time) (pdfDocumentResult, error) {
	cleanTitle := normalizePDFLineText(title)
	if strings.TrimSpace(cleanTitle) == "" {
		cleanTitle = "InkBot Note"
	}
	var all []pdfRenderedLine
	_, titleSize, _, _, titleBold := pdfLineSpec(pdfLineTitle)
	for _, w := range pdfWrapText(cleanTitle, pdfContentW, titleSize, false, titleBold) {
		all = append(all, pdfRenderedLine{kind: pdfLineTitle, text: w})
	}
	if date.IsZero() {
		date = time.Now()
	}
	all = append(all, pdfRenderedLine{
		kind: pdfLineSubtitle,
		text: "Saved from InkBot · " + date.Format("2006-01-02"),
	})
	all = append(all, pdfRenderedLine{kind: pdfLineRule})

	hasQuestion := includeQuestion && strings.TrimSpace(question) != ""
	if hasQuestion {
		all = append(all, pdfRenderedLine{kind: pdfLineHeading, text: "Question"})
		all = append(all, layoutMarkdownBlock(question, pdfLineQuestion)...)
		all = append(all, pdfRenderedLine{kind: pdfLineRule})
		all = append(all, pdfRenderedLine{kind: pdfLineHeading, text: "Reply"})
	}
	all = append(all, layoutMarkdownBlock(reply, pdfLineBody)...)

	// Paginate lines across bounded 3:4 portrait pages.
	var pages [][]pdfRenderedLine
	var curPage []pdfRenderedLine
	y := pdfPageHeight - pdfMarginTop

	startNewPage := func() error {
		if len(curPage) > 0 {
			pages = append(pages, curPage)
			curPage = nil
		}
		if len(pages) >= exportMaxPages {
			return errExportTooLarge
		}
		y = pdfPageHeight - pdfMarginTop
		return nil
	}

	for _, line := range all {
		if len(curPage) == 0 && line.kind == pdfLineSpacer {
			continue
		}
		_, _, leading, _, _ := pdfLineSpec(line.kind)
		if y-leading < pdfBodyBottom {
			if err := startNewPage(); err != nil {
				return pdfDocumentResult{}, err
			}
			if line.kind == pdfLineSpacer {
				continue
			}
		}
		curPage = append(curPage, line)
		y -= leading
	}
	if len(curPage) > 0 {
		pages = append(pages, curPage)
	}
	if len(pages) == 0 {
		pages = [][]pdfRenderedLine{{{kind: pdfLineTitle, text: cleanTitle}}}
	}
	if len(pages) > exportMaxPages {
		return pdfDocumentResult{}, errExportTooLarge
	}

	footerTitle := cleanTitle
	if r := []rune(footerTitle); len(r) > 54 {
		footerTitle = strings.TrimSpace(string(r[:53])) + "…"
	}

	pdfBytes, err := assemblePDF14(cleanTitle, footerTitle, pages)
	if err != nil {
		return pdfDocumentResult{}, err
	}
	if len(pdfBytes) > exportMaxPDFBytes {
		return pdfDocumentResult{}, errExportTooLarge
	}
	return pdfDocumentResult{
		bytes:       pdfBytes,
		pages:       len(pages),
		previewText: buildExportPreviewText(pages),
	}, nil
}

func buildExportPreviewText(pages [][]pdfRenderedLine) string {
	var b strings.Builder
	for pi, lines := range pages {
		if pi > 0 {
			fmt.Fprintf(&b, "\n--- Page %d ---\n", pi+1)
		}
		for _, line := range lines {
			switch line.kind {
			case pdfLineSpacer:
				b.WriteByte('\n')
			case pdfLineRule:
				b.WriteString("────────\n")
			default:
				if line.kind == pdfLineCode {
					b.WriteString("  ")
				}
				b.WriteString(line.text)
				b.WriteByte('\n')
			}
			if b.Len() >= exportMaxPreviewBytes {
				break
			}
		}
		if b.Len() >= exportMaxPreviewBytes {
			break
		}
	}
	out := strings.TrimSpace(b.String())
	if len(out) > exportMaxPreviewBytes {
		const marker = "\n…"
		end := exportMaxPreviewBytes - len(marker)
		for end > 0 && !utf8.RuneStart(out[end]) {
			end--
		}
		out = strings.TrimSpace(out[:end]) + marker
	}
	return out
}

func renderPDFPageStream(footerTitle string, pageNum, totalPages int, lines []pdfRenderedLine) []byte {
	var s bytes.Buffer
	s.WriteString("0 g\n0 G\n")
	y := pdfPageHeight - pdfMarginTop

	for _, line := range lines {
		font, size, leading, _, _ := pdfLineSpec(line.kind)
		switch line.kind {
		case pdfLineSpacer:
			y -= leading
		case pdfLineRule:
			ruleY := y - leading*0.45
			fmt.Fprintf(&s, "q 0.6 G 0.6 w %.2f %.2f m %.2f %.2f l S Q\n",
				pdfMarginX, ruleY, pdfPageWidth-pdfMarginX, ruleY)
			y -= leading
		default:
			baseline := y - size
			if line.kind == pdfLineQuestion {
				fmt.Fprintf(&s, "q 0.55 G 1.5 w %.2f %.2f m %.2f %.2f l S Q\n",
					pdfMarginX+3, y-1, pdfMarginX+3, y-leading+1)
			} else if line.kind == pdfLineCode {
				fmt.Fprintf(&s, "q 0.94 g %.2f %.2f %.2f %.2f re f Q\n",
					pdfMarginX+6, y-leading+1, pdfContentW-12, leading)
				fmt.Fprintf(&s, "q 0.65 G 1.0 w %.2f %.2f m %.2f %.2f l S Q\n",
					pdfMarginX+6, y+1, pdfMarginX+6, y-leading+1)
			}
			gray := "0"
			if line.kind == pdfLineSubtitle {
				gray = "0.35"
			}
			fmt.Fprintf(&s, "BT %s g %s %.2f Tf %.2f %.2f Td (%s) Tj ET\n",
				gray, font, size, pdfMarginX+line.indent, baseline, pdfEscapeWinAnsi(line.text))
			y -= leading
		}
	}

	// Footer hairline + left title + right "Page N of M".
	fmt.Fprintf(&s, "q 0.7 G 0.5 w %.2f %.2f m %.2f %.2f l S Q\n",
		pdfMarginX, pdfFooterRuleY, pdfPageWidth-pdfMarginX, pdfFooterRuleY)
	fmt.Fprintf(&s, "BT 0.35 g /F4 9 Tf %.2f %.2f Td (%s) Tj ET\n",
		pdfMarginX, pdfFooterTextY, pdfEscapeWinAnsi(footerTitle))
	pageLabel := fmt.Sprintf("Page %d of %d", pageNum, totalPages)
	labelW := pdfMeasureWidth(pageLabel, 9, false, false)
	rightX := pdfPageWidth - pdfMarginX - labelW
	if rightX < pdfMarginX+120 {
		rightX = pdfMarginX + 120
	}
	fmt.Fprintf(&s, "BT 0.35 g /F4 9 Tf %.2f %.2f Td (%s) Tj ET\n",
		rightX, pdfFooterTextY, pdfEscapeWinAnsi(pageLabel))

	return s.Bytes()
}

func assemblePDF14(title, footerTitle string, pages [][]pdfRenderedLine) ([]byte, error) {
	// Object IDs:
	// 1: Catalog, 2: Pages, 3..6: Fonts (/F1../F4), 7: Info,
	// 8 + 2*i: Page i Content stream, 9 + 2*i: Page i dictionary.
	const fixedObjects = 7
	totalObjects := fixedObjects + 2*len(pages)
	var kids strings.Builder
	for i := range pages {
		if i > 0 {
			kids.WriteByte(' ')
		}
		fmt.Fprintf(&kids, "%d 0 R", fixedObjects+2+2*i)
	}

	objects := make([][]byte, 0, totalObjects)
	objects = append(objects,
		[]byte("<< /Type /Catalog /Pages 2 0 R >>"),
		[]byte(fmt.Sprintf("<< /Type /Pages /Count %d /Kids [%s] >>", len(pages), kids.String())),
		[]byte("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"),
		[]byte("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>"),
		[]byte("<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding >>"),
		[]byte("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Oblique /Encoding /WinAnsiEncoding >>"),
		[]byte(fmt.Sprintf("<< /Title %s /Creator (InkBot) /Producer (InkBot PDF Export) >>", pdfEncodeInfoText(title))),
	)

	for i, pageLines := range pages {
		rawStream := renderPDFPageStream(footerTitle, i+1, len(pages), pageLines)
		var compressed bytes.Buffer
		zw := zlib.NewWriter(&compressed)
		if _, err := zw.Write(rawStream); err != nil {
			zw.Close()
			return nil, err
		}
		if err := zw.Close(); err != nil {
			return nil, err
		}
		streamObjNum := fixedObjects + 1 + 2*i
		var streamObj bytes.Buffer
		fmt.Fprintf(&streamObj, "<< /Filter /FlateDecode /Length %d >>\nstream\n", compressed.Len())
		streamObj.Write(compressed.Bytes())
		streamObj.WriteString("\nendstream")
		objects = append(objects, streamObj.Bytes())

		pageObj := fmt.Sprintf(
			"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.0f %.0f] /Resources << /Font << /F1 3 0 R /F2 4 0 R /F3 5 0 R /F4 6 0 R >> >> /Contents %d 0 R >>",
			pdfPageWidth, pdfPageHeight, streamObjNum,
		)
		objects = append(objects, []byte(pageObj))
	}

	var doc bytes.Buffer
	doc.WriteString("%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
	offsets := make([]int, len(objects))
	for i, obj := range objects {
		offsets[i] = doc.Len()
		fmt.Fprintf(&doc, "%d 0 obj\n", i+1)
		doc.Write(obj)
		doc.WriteString("\nendobj\n")
	}
	xrefOffset := doc.Len()
	fmt.Fprintf(&doc, "xref\n0 %d\n0000000000 65535 f \n", len(objects)+1)
	for _, off := range offsets {
		fmt.Fprintf(&doc, "%010d 00000 n \n", off)
	}
	fmt.Fprintf(&doc, "trailer\n<< /Size %d /Root 1 0 R /Info 7 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(objects)+1, xrefOffset)
	return doc.Bytes(), nil
}

func buildXochitlPDFContent(pages int, pdfByteSize int) ([]byte, error) {
	pageIDs := make([]string, pages)
	redir := make([]int, pages)
	for i := 0; i < pages; i++ {
		id, err := newUUIDv4()
		if err != nil {
			return nil, err
		}
		pageIDs[i] = id
		redir[i] = i
	}
	payload := struct {
		CoverPageNumber    int            `json:"coverPageNumber"`
		DummyDocument      bool           `json:"dummyDocument"`
		ExtraMetadata      map[string]any `json:"extraMetadata"`
		FileType           string         `json:"fileType"`
		FontName           string         `json:"fontName"`
		FormatVersion      int            `json:"formatVersion"`
		LineHeight         int            `json:"lineHeight"`
		Margins            int            `json:"margins"`
		Orientation        string         `json:"orientation"`
		OriginalPageCount  int            `json:"originalPageCount"`
		PageCount          int            `json:"pageCount"`
		Pages              []string       `json:"pages"`
		RedirectionPageMap []int          `json:"redirectionPageMap"`
		SizeInBytes        string         `json:"sizeInBytes"`
		Tags               []string       `json:"tags"`
		TextAlignment      string         `json:"textAlignment"`
		TextScale          int            `json:"textScale"`
	}{
		CoverPageNumber:    0,
		DummyDocument:      false,
		ExtraMetadata:      map[string]any{},
		FileType:           "pdf",
		FontName:           "",
		FormatVersion:      1,
		LineHeight:         -1,
		Margins:            125,
		Orientation:        "portrait",
		OriginalPageCount:  pages,
		PageCount:          pages,
		Pages:              pageIDs,
		RedirectionPageMap: redir,
		SizeInBytes:        strconv.Itoa(pdfByteSize),
		Tags:               []string{},
		TextAlignment:      "justify",
		TextScale:          1,
	}
	data, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	return append(data, '\n'), nil
}

func buildXochitlPDFMetadata(title, parent string, now time.Time) ([]byte, error) {
	payload := struct {
		Deleted          bool   `json:"deleted"`
		LastModified     string `json:"lastModified"`
		LastOpened       string `json:"lastOpened"`
		LastOpenedPage   int    `json:"lastOpenedPage"`
		MetadataModified bool   `json:"metadatamodified"`
		Modified         bool   `json:"modified"`
		Parent           string `json:"parent"`
		Pinned           bool   `json:"pinned"`
		Synced           bool   `json:"synced"`
		Type             string `json:"type"`
		Version          int    `json:"version"`
		VisibleName      string `json:"visibleName"`
	}{
		Deleted:          false,
		LastModified:     strconv.FormatInt(validMillis(now.UnixMilli()), 10),
		LastOpened:       "0",
		LastOpenedPage:   0,
		MetadataModified: false,
		Modified:         false,
		Parent:           parent,
		Pinned:           false,
		Synced:           false,
		Type:             "DocumentType",
		Version:          1,
		VisibleName:      title,
	}
	data, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	return append(data, '\n'), nil
}

// Local-only Preview -> Confirm / Cancel endpoint for saving a reply as a
// brand-new standalone PDF. Never modifies any existing notebook or document.
func (b *bridge) serveExportPDF(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		fail(w, http.StatusMethodNotAllowed, "Use POST.")
		return
	}
	if !checkStrictLocalHeader(r, "X-InkBot-Export") {
		fail(w, http.StatusForbidden, "Only local app requests are accepted.")
		return
	}
	if !checkStrictJSONContentType(r) {
		fail(w, http.StatusUnsupportedMediaType, "Send application/json.")
		return
	}
	if b.updates.installing() {
		fail(w, http.StatusLocked, "InkBot is restarting for an update.")
		return
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, exportRequestBytes))
	if err != nil {
		fail(w, http.StatusRequestEntityTooLarge, "Invalid PDF export request size.")
		return
	}
	q, ok := decodeExportRequest(data)
	if !ok {
		fail(w, http.StatusBadRequest, "Invalid PDF export request.")
		return
	}
	if q.session != b.session {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel.")
		return
	}
	root := b.documentStoreRoot()
	if root == "" {
		b.exports.clear()
		fail(w, http.StatusForbidden, "PDF export is unavailable.")
		return
	}

	switch q.action {
	case "cancel":
		b.exports.take(q.ticket)
		writeJSON(w, http.StatusOK, map[string]bool{"ok": true})

	case "preview":
		b.exports.clear()
		dir, err := libraryDirectory(root)
		if err != nil {
			fail(w, http.StatusForbidden, "PDF export is unavailable.")
			return
		}
		owner, statErr := dir.Stat()
		parent, folderLabel := resolveExportFolder(r.Context(), dir, q.sourceDocID)
		dir.Close()
		if statErr != nil {
			fail(w, http.StatusForbidden, "PDF export is unavailable.")
			return
		}
		title := sanitizeExportTitle(q.title, q.question, q.reply)
		rendered, err := renderReplyPDF(title, q.question, q.reply, q.includeQuestion, time.Now())
		if errors.Is(err, errExportTooLarge) {
			fail(w, http.StatusRequestEntityTooLarge, errExportTooLarge.Error())
			return
		}
		if err != nil {
			fail(w, http.StatusInternalServerError, "Could not render PDF preview.")
			return
		}
		ticket := &exportTicket{
			root:        root,
			owner:       owner,
			parent:      parent,
			folderLabel: folderLabel,
			title:       title,
			pages:       rendered.pages,
			pdf:         rendered.bytes,
		}
		if !b.exports.put(ticket) {
			fail(w, http.StatusConflict, "InkBot changed. Reopen the panel.")
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"ticket":      ticket.id,
			"title":       ticket.title,
			"pages":       ticket.pages,
			"byteSize":    len(ticket.pdf),
			"folderLabel": ticket.folderLabel,
			"previewText": rendered.previewText,
		})

	case "confirm":
		ticket := b.exports.take(q.ticket)
		if ticket == nil || !time.Now().Before(ticket.expires) {
			fail(w, exportStale.status, exportStale.message)
			return
		}
		docID, issue := commitExportPDF(r.Context(), ticket)
		if issue != nil {
			fail(w, issue.status, issue.message)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"docId":       docID,
			"title":       ticket.title,
			"pages":       ticket.pages,
			"byteSize":    len(ticket.pdf),
			"folderLabel": ticket.folderLabel,
		})
	}
}
