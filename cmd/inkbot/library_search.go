package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"math"
	"net/http"
	"sort"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

const (
	librarySearchRequestBytes = 8 << 10
	librarySearchMaxQuery     = 128
	librarySearchDefaultLimit = 10
	librarySearchMaxLimit     = 20
	librarySearchMaxDocs      = 512
	librarySearchMaxPages     = 256
	librarySearchMaxTextBytes = 4 << 20
	librarySearchMaxCands     = 256
	librarySearchTimeout      = 6 * time.Second

	maxSearchQueryTerms   = 16
	maxSearchQueryPhrases = 8
	maxSearchUnitTokens   = 8192
	maxSnippetRunes       = 240

	bm25K1 = 1.2
	bm25B  = 0.75
)

type parsedSearchQuery struct {
	raw        string
	normalized string   // folded, whitespace-collapsed query without quotes
	terms      []string // deduplicated normalized search tokens
	phrases    []string // explicit quoted phrases (folded, whitespace-collapsed)
	literal    string   // fallback folded substring when query has no alphanumeric tokens
}

func foldSearchRune(r rune) string {
	r = unicode.ToLower(r)
	switch r {
	case 'á', 'à', 'â', 'ä', 'ã', 'å', 'ā', 'ă', 'ą':
		return "a"
	case 'é', 'è', 'ê', 'ë', 'ē', 'ĕ', 'ė', 'ę', 'ě':
		return "e"
	case 'í', 'ì', 'î', 'ï', 'ĩ', 'ī', 'ĭ', 'į', 'ı':
		return "i"
	case 'ó', 'ò', 'ô', 'ö', 'õ', 'ø', 'ō', 'ŏ', 'ő':
		return "o"
	case 'ú', 'ù', 'û', 'ü', 'ũ', 'ū', 'ŭ', 'ů', 'ű', 'ų':
		return "u"
	case 'ñ', 'ń', 'ņ', 'ň':
		return "n"
	case 'ç', 'ć', 'ĉ', 'ċ', 'č':
		return "c"
	case 'ý', 'ÿ', 'ŷ':
		return "y"
	case 'š', 'ś', 'ŝ', 'ş':
		return "s"
	case 'ž', 'ź', 'ż':
		return "z"
	case 'ł', 'ĺ', 'ļ', 'ľ':
		return "l"
	case 'ř', 'ŕ', 'ŗ':
		return "r"
	case 'ť', 'ţ', 'ŧ':
		return "t"
	case 'ď', 'đ':
		return "d"
	case 'ğ', 'ĝ', 'ġ', 'ģ':
		return "g"
	case 'ß':
		return "ss"
	case 'æ':
		return "ae"
	case 'œ':
		return "oe"
	}
	return string(r)
}

func isSearchCJK(r rune) bool {
	return unicode.In(r, unicode.Han, unicode.Hiragana, unicode.Katakana, unicode.Hangul)
}

func isSearchWordRune(r rune) bool {
	return unicode.IsLetter(r) || unicode.IsNumber(r)
}

func normalizePhraseString(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	inSpace := true
	for _, r := range s {
		if unicode.IsSpace(r) || unicode.IsControl(r) || unicode.Is(unicode.Cf, r) {
			if !inSpace {
				b.WriteByte(' ')
				inSpace = true
			}
			continue
		}
		b.WriteString(foldSearchRune(r))
		inSpace = false
	}
	return strings.TrimSpace(b.String())
}

// Tokenize text into normalized lowercase folded words, with CJK single/bigram
// support so queries over Japanese/Chinese/Korean notes work cleanly.
func tokenizeSearchText(s string, maxTokens int) []string {
	var tokens []string
	var word strings.Builder
	var cjk []rune

	flushWord := func() {
		if word.Len() == 0 {
			return
		}
		if len(tokens) < maxTokens {
			tokens = append(tokens, word.String())
		}
		word.Reset()
	}

	flushCJK := func() {
		if len(cjk) == 0 {
			return
		}
		if len(cjk) == 1 {
			if len(tokens) < maxTokens {
				tokens = append(tokens, string(cjk[0]))
			}
		} else {
			for i := 0; i < len(cjk) && len(tokens) < maxTokens; i++ {
				tokens = append(tokens, string(cjk[i]))
			}
			for i := 0; i+1 < len(cjk) && len(tokens) < maxTokens; i++ {
				tokens = append(tokens, string(cjk[i:i+2]))
			}
		}
		cjk = cjk[:0]
	}

	for _, r := range s {
		if len(tokens) >= maxTokens {
			break
		}
		switch {
		case isSearchCJK(r):
			flushWord()
			cjk = append(cjk, unicode.ToLower(r))
		case isSearchWordRune(r):
			flushCJK()
			word.WriteString(foldSearchRune(r))
		default:
			flushWord()
			flushCJK()
		}
	}
	flushWord()
	flushCJK()
	return tokens
}

// Tokenize query CJK runs as bigrams (or single char if length 1) so multi-char
// CJK queries like "東京" match accurately without over-matching single glyphs.
func tokenizeQueryTerms(s string) []string {
	var tokens []string
	var word strings.Builder
	var cjk []rune
	seen := make(map[string]bool)

	add := func(tok string) {
		if tok == "" || seen[tok] || len(tokens) >= maxSearchQueryTerms {
			return
		}
		seen[tok] = true
		tokens = append(tokens, tok)
	}

	flushWord := func() {
		if word.Len() == 0 {
			return
		}
		add(word.String())
		word.Reset()
	}

	flushCJK := func() {
		if len(cjk) == 0 {
			return
		}
		if len(cjk) == 1 {
			add(string(cjk[0]))
		} else {
			for i := 0; i+1 < len(cjk); i++ {
				add(string(cjk[i : i+2]))
			}
		}
		cjk = cjk[:0]
	}

	for _, r := range s {
		switch {
		case isSearchCJK(r):
			flushWord()
			cjk = append(cjk, unicode.ToLower(r))
		case isSearchWordRune(r):
			flushCJK()
			word.WriteString(foldSearchRune(r))
		default:
			flushWord()
			flushCJK()
		}
	}
	flushWord()
	flushCJK()
	return tokens
}

func parseSearchQuery(raw string) parsedSearchQuery {
	trimmed := strings.TrimSpace(raw)
	q := parsedSearchQuery{raw: trimmed}
	var unquoted strings.Builder
	seenPhrase := make(map[string]bool)

	runes := []rune(trimmed)
	for i := 0; i < len(runes); {
		if runes[i] == '"' {
			end := -1
			for j := i + 1; j < len(runes); j++ {
				if runes[j] == '"' {
					end = j
					break
				}
			}
			if end > i+1 {
				phrase := normalizePhraseString(string(runes[i+1 : end]))
				if phrase != "" && !seenPhrase[phrase] && len(q.phrases) < maxSearchQueryPhrases {
					seenPhrase[phrase] = true
					q.phrases = append(q.phrases, phrase)
				}
				unquoted.WriteByte(' ')
				unquoted.WriteString(string(runes[i+1 : end]))
				unquoted.WriteByte(' ')
				i = end + 1
				continue
			}
			// Unclosed quote: treat remaining text as ordinary tokens.
			i++
			continue
		}
		unquoted.WriteRune(runes[i])
		i++
	}

	q.normalized = normalizePhraseString(unquoted.String())
	q.terms = tokenizeQueryTerms(unquoted.String())
	if len(q.terms) == 0 && len(q.phrases) == 0 {
		q.literal = normalizePhraseString(trimmed)
	}
	return q
}

func (q parsedSearchQuery) empty() bool {
	return len(q.terms) == 0 && len(q.phrases) == 0 && q.literal == ""
}

// Match a folded phrase on word boundaries for Latin/numeric edges while
// allowing substring boundary matches for CJK or punctuation edges.
func containsPhrase(haystackNorm, phrase string) bool {
	if phrase == "" || haystackNorm == "" {
		return false
	}
	firstRune, _ := utf8.DecodeRuneInString(phrase)
	lastRune, _ := utf8.DecodeLastRuneInString(phrase)
	needLeftBoundary := isSearchWordRune(firstRune) && !isSearchCJK(firstRune)
	needRightBoundary := isSearchWordRune(lastRune) && !isSearchCJK(lastRune)

	offset := 0
	for offset <= len(haystackNorm)-len(phrase) {
		idx := strings.Index(haystackNorm[offset:], phrase)
		if idx < 0 {
			return false
		}
		start := offset + idx
		end := start + len(phrase)
		leftOK := true
		if needLeftBoundary && start > 0 {
			prev, _ := utf8.DecodeLastRuneInString(haystackNorm[:start])
			if isSearchWordRune(prev) && !isSearchCJK(prev) {
				leftOK = false
			}
		}
		rightOK := true
		if needRightBoundary && end < len(haystackNorm) {
			next, _ := utf8.DecodeRuneInString(haystackNorm[end:])
			if isSearchWordRune(next) && !isSearchCJK(next) {
				rightOK = false
			}
		}
		if leftOK && rightOK {
			return true
		}
		_, step := utf8.DecodeRuneInString(haystackNorm[start:])
		if step <= 0 {
			step = 1
		}
		offset = start + step
	}
	return false
}

func countQueryTerms(tokens []string, termSet map[string]bool) map[string]int {
	var counts map[string]int
	for _, tok := range tokens {
		if termSet[tok] {
			if counts == nil {
				counts = make(map[string]int, 4)
			}
			counts[tok]++
		}
	}
	return counts
}

func cleanSnippetDisplay(text string) string {
	clean := documentUUID.ReplaceAllString(text, "[id]")
	var b strings.Builder
	b.Grow(min(len(clean), 1024))
	inSpace := true
	for _, r := range clean {
		if unicode.IsSpace(r) || unicode.IsControl(r) || unicode.Is(unicode.Cf, r) {
			if !inSpace {
				b.WriteByte(' ')
				inSpace = true
			}
			continue
		}
		b.WriteRune(r)
		inSpace = false
	}
	return strings.TrimSpace(b.String())
}

// Extract a query-centered plain-text excerpt around the best phrase or term match.
func extractSearchSnippet(text string, q parsedSearchQuery) string {
	display := cleanSnippetDisplay(text)
	if display == "" {
		return ""
	}
	displayRunes := []rune(display)
	// Map each display rune index to its byte offset in the folded string.
	var folded strings.Builder
	folded.Grow(len(display))
	runeStarts := make([]int, len(displayRunes)+1)
	for i, r := range displayRunes {
		runeStarts[i] = folded.Len()
		folded.WriteString(foldSearchRune(r))
	}
	runeStarts[len(displayRunes)] = folded.Len()
	haystack := folded.String()

	byteToRune := func(bytePos int) int {
		lo, hi := 0, len(displayRunes)
		for lo < hi {
			mid := (lo + hi) / 2
			if runeStarts[mid] < bytePos {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		return min(lo, len(displayRunes))
	}

	matchByte := -1
	matchLen := 0

	// 1. Prefer explicit quoted phrase match.
	for _, p := range q.phrases {
		if idx := findTermByteOffset(haystack, p); idx >= 0 {
			matchByte, matchLen = idx, len(p)
			break
		}
	}
	// 2. Next prefer full normalized multi-word query match.
	if matchByte < 0 && len(q.terms) >= 2 && q.normalized != "" {
		if idx := findTermByteOffset(haystack, q.normalized); idx >= 0 {
			matchByte, matchLen = idx, len(q.normalized)
		}
	}
	// 3. Otherwise locate the earliest boundary-matching query term.
	if matchByte < 0 {
		for _, term := range q.terms {
			if idx := findTermByteOffset(haystack, term); idx >= 0 && (matchByte < 0 || idx < matchByte) {
				matchByte, matchLen = idx, len(term)
			}
		}
	}
	// 4. Literal fallback.
	if matchByte < 0 && q.literal != "" {
		if idx := strings.Index(haystack, q.literal); idx >= 0 {
			matchByte, matchLen = idx, len(q.literal)
		}
	}

	centerRune := 0
	spanRunes := 0
	if matchByte >= 0 {
		centerRune = byteToRune(matchByte)
		endRune := byteToRune(matchByte + matchLen)
		spanRunes = max(1, endRune-centerRune)
	}

	if len(displayRunes) <= maxSnippetRunes {
		return display
	}
	before := 80
	start := max(0, centerRune-before)
	end := min(len(displayRunes), start+maxSnippetRunes)
	if end-start < maxSnippetRunes && start > 0 {
		start = max(0, end-maxSnippetRunes)
	}
	// Ensure the matched term stays inside the window.
	if centerRune+spanRunes > end {
		end = min(len(displayRunes), centerRune+spanRunes+40)
		start = max(0, end-maxSnippetRunes)
	}

	// Gently align edges to spaces so words aren't chopped mid-letter.
	if start > 0 {
		for k := start; k < min(len(displayRunes), start+18) && k < centerRune; k++ {
			if displayRunes[k] == ' ' {
				start = k + 1
				break
			}
		}
	}
	if end < len(displayRunes) {
		for k := end; k > max(start+24, end-18) && k > centerRune+spanRunes; k-- {
			if displayRunes[k] == ' ' {
				end = k
				break
			}
		}
	}

	var out strings.Builder
	if start > 0 {
		out.WriteString("…")
	}
	out.WriteString(strings.TrimSpace(string(displayRunes[start:end])))
	if end < len(displayRunes) {
		out.WriteString("…")
	}
	return out.String()
}

func findTermByteOffset(haystack, term string) int {
	if term == "" {
		return -1
	}
	firstRune, _ := utf8.DecodeRuneInString(term)
	lastRune, _ := utf8.DecodeLastRuneInString(term)
	needLeft := isSearchWordRune(firstRune) && !isSearchCJK(firstRune)
	needRight := isSearchWordRune(lastRune) && !isSearchCJK(lastRune)

	offset := 0
	for offset <= len(haystack)-len(term) {
		idx := strings.Index(haystack[offset:], term)
		if idx < 0 {
			return -1
		}
		start := offset + idx
		end := start + len(term)
		leftOK := true
		if needLeft && start > 0 {
			prev, _ := utf8.DecodeLastRuneInString(haystack[:start])
			if isSearchWordRune(prev) && !isSearchCJK(prev) {
				leftOK = false
			}
		}
		rightOK := true
		if needRight && end < len(haystack) {
			next, _ := utf8.DecodeRuneInString(haystack[end:])
			if isSearchWordRune(next) && !isSearchCJK(next) {
				rightOK = false
			}
		}
		if leftOK && rightOK {
			return start
		}
		_, step := utf8.DecodeRuneInString(haystack[start:])
		if step <= 0 {
			step = 1
		}
		offset = start + step
	}
	return -1
}

type bm25Candidate struct {
	entry           libraryEntry
	unit            string
	page            int // 0 for title-only match; 1-based for page/chapter match
	dl              int
	tf              map[string]int
	titleLen        int
	titleTF         map[string]int
	phraseHits      int
	implicitPhrase  bool
	exactTitle      bool
	allTermsInTitle bool
	literalMatch    bool
	snippet         string
	score           float64
}

type bm25Scorer struct {
	query         parsedSearchQuery
	termSet       map[string]bool
	unitsScanned  int
	totalTokens   int
	titlesScanned int
	totalTitleTok int
	df            map[string]int
	titleDF       map[string]int
	candidates    []bm25Candidate
	totalMatches  int
	truncated     bool
}

func newBM25Scorer(q parsedSearchQuery) *bm25Scorer {
	termSet := make(map[string]bool, len(q.terms))
	for _, t := range q.terms {
		termSet[t] = true
	}
	return &bm25Scorer{
		query:   q,
		termSet: termSet,
		df:      make(map[string]int, len(q.terms)),
		titleDF: make(map[string]int, len(q.terms)),
	}
}

type titleEval struct {
	normName        string
	normPath        string
	tokens          int
	tf              map[string]int
	exactTitle      bool
	allTermsInTitle bool
	phraseHits      int
	matched         bool
}

func (s *bm25Scorer) evalTitle(e libraryEntry) titleEval {
	normName := normalizePhraseString(e.name)
	normPath := normalizePhraseString(e.path)
	tokens := tokenizeSearchText(e.path, 256)
	tf := countQueryTerms(tokens, s.termSet)
	s.titlesScanned++
	s.totalTitleTok += len(tokens)
	for term := range tf {
		s.titleDF[term]++
	}

	ev := titleEval{
		normName: normName,
		normPath: normPath,
		tokens:   len(tokens),
		tf:       tf,
	}
	if s.query.normalized != "" && normName == s.query.normalized {
		ev.exactTitle = true
	}
	if len(s.query.terms) > 0 {
		allIn := true
		for _, t := range s.query.terms {
			if tf[t] == 0 {
				allIn = false
				break
			}
		}
		ev.allTermsInTitle = allIn
	}
	for _, p := range s.query.phrases {
		if containsPhrase(normPath, p) {
			ev.phraseHits++
		}
	}
	if len(s.query.phrases) > 0 {
		ev.matched = ev.phraseHits == len(s.query.phrases)
	} else if len(s.query.terms) > 0 {
		ev.matched = len(tf) > 0
		// Also catch compound/unsplit title substrings for single-token queries.
		if !ev.matched && len(s.query.terms) == 1 && strings.Contains(normPath, s.query.terms[0]) {
			ev.matched = true
		}
	} else if s.query.literal != "" {
		ev.matched = strings.Contains(normPath, s.query.literal)
	}
	return ev
}

func (s *bm25Scorer) observePage(e libraryEntry, unit string, page int, text string, tv titleEval) {
	tokens := tokenizeSearchText(text, maxSearchUnitTokens)
	tf := countQueryTerms(tokens, s.termSet)
	s.unitsScanned++
	s.totalTokens += len(tokens)
	for term := range tf {
		s.df[term]++
	}

	if strings.TrimSpace(text) == "" {
		return
	}
	normText := normalizePhraseString(text)
	if normText == "" {
		return
	}

	// Verify explicit quoted phrases (each must match in page text or title/path,
	// without spanning artificially across the title/body boundary).
	phraseHits := 0
	if len(s.query.phrases) > 0 {
		for _, p := range s.query.phrases {
			if containsPhrase(normText, p) {
				phraseHits++
			} else if !containsPhrase(tv.normPath, p) {
				return
			}
		}
		// Require the page itself to contribute at least one phrase or query term
		// so a title-only phrase match doesn't falsely list every unrelated page.
		if phraseHits == 0 && len(tf) == 0 {
			return
		}
	}

	literalMatch := false
	if len(s.query.terms) == 0 && len(s.query.phrases) == 0 {
		if s.query.literal == "" || !strings.Contains(normText, s.query.literal) {
			return
		}
		literalMatch = true
	} else if len(tf) == 0 && phraseHits == 0 {
		return
	}

	implicitPhrase := len(s.query.terms) >= 2 && s.query.normalized != "" && containsPhrase(normText, s.query.normalized)
	cand := bm25Candidate{
		entry:           e,
		unit:            unit,
		page:            page,
		dl:              max(1, len(tokens)),
		tf:              tf,
		titleLen:        max(1, tv.tokens),
		titleTF:         tv.tf,
		phraseHits:      phraseHits,
		implicitPhrase:  implicitPhrase,
		exactTitle:      tv.exactTitle,
		allTermsInTitle: tv.allTermsInTitle,
		literalMatch:    literalMatch,
		snippet:         extractSearchSnippet(text, s.query),
	}
	s.addCandidate(cand)
}

func (s *bm25Scorer) addTitleCandidate(e libraryEntry, unit string, tv titleEval) {
	if !tv.matched {
		return
	}
	cand := bm25Candidate{
		entry:           e,
		unit:            unit,
		page:            0,
		titleLen:        max(1, tv.tokens),
		titleTF:         tv.tf,
		phraseHits:      tv.phraseHits,
		exactTitle:      tv.exactTitle,
		allTermsInTitle: tv.allTermsInTitle,
		literalMatch:    len(tv.tf) == 0 && tv.phraseHits == 0,
	}
	s.addCandidate(cand)
}

func roughCandidatePriority(c bm25Candidate) int {
	p := len(c.tf)*10 + c.phraseHits*30
	if c.exactTitle {
		p += 100
	}
	if c.allTermsInTitle {
		p += 25
	}
	if c.implicitPhrase {
		p += 15
	}
	if c.page > 0 {
		p += 5
	}
	return p
}

func (s *bm25Scorer) addCandidate(c bm25Candidate) {
	s.totalMatches++
	if len(s.candidates) < librarySearchMaxCands {
		s.candidates = append(s.candidates, c)
		return
	}
	s.truncated = true
	// Keep highest-signal candidates under the hard memory cap.
	minIdx := 0
	minPrio := roughCandidatePriority(s.candidates[0])
	for i := 1; i < len(s.candidates); i++ {
		if p := roughCandidatePriority(s.candidates[i]); p < minPrio {
			minPrio = p
			minIdx = i
		}
	}
	if roughCandidatePriority(c) > minPrio {
		s.candidates[minIdx] = c
	}
}

func (s *bm25Scorer) rank() []bm25Candidate {
	if len(s.candidates) == 0 {
		return nil
	}
	nBody := max(1, s.unitsScanned)
	avgBodyDL := float64(s.totalTokens) / float64(nBody)
	if avgBodyDL < 1.0 {
		avgBodyDL = 1.0
	}
	nTitle := max(1, s.titlesScanned)
	avgTitleDL := float64(s.totalTitleTok) / float64(nTitle)
	if avgTitleDL < 1.0 {
		avgTitleDL = 1.0
	}

	bodyIDF := make(map[string]float64, len(s.query.terms))
	titleIDF := make(map[string]float64, len(s.query.terms))
	for _, t := range s.query.terms {
		df := float64(s.df[t])
		bodyIDF[t] = math.Log(1.0 + (float64(nBody)-df+0.5)/(df+0.5))
		tdf := float64(s.titleDF[t])
		titleIDF[t] = math.Log(1.0 + (float64(nTitle)-tdf+0.5)/(tdf+0.5))
	}

	for i := range s.candidates {
		c := &s.candidates[i]
		score := 0.0
		if c.page > 0 {
			for term, count := range c.tf {
				tf := float64(count)
				denom := tf + bm25K1*(1.0-bm25B+bm25B*(float64(c.dl)/avgBodyDL))
				score += bodyIDF[term] * (tf * (bm25K1 + 1.0)) / denom
			}
			// Bonus when multiple distinct query terms co-occur on the same page.
			if len(s.query.terms) > 1 && len(c.tf) == len(s.query.terms) {
				score += 1.0
			}
		}
		if len(c.titleTF) > 0 {
			for term, count := range c.titleTF {
				tf := float64(count)
				denom := tf + bm25K1*(1.0-bm25B+bm25B*(float64(c.titleLen)/avgTitleDL))
				score += 2.0 * titleIDF[term] * (tf * (bm25K1 + 1.0)) / denom
			}
		}
		if c.phraseHits > 0 {
			score += 3.0 * float64(c.phraseHits)
		}
		if c.implicitPhrase {
			score += 1.5
		}
		if c.exactTitle {
			score += 8.0
		} else if c.allTermsInTitle {
			score += 3.0
		}
		if score == 0 && c.literalMatch {
			score = 0.5
		}
		c.score = score
	}

	sort.SliceStable(s.candidates, func(i, j int) bool {
		a, b := s.candidates[i], s.candidates[j]
		if math.Abs(a.score-b.score) > 1e-9 {
			return a.score > b.score
		}
		if (a.page > 0) != (b.page > 0) {
			return a.page > 0
		}
		if a.entry.path != b.entry.path {
			return a.entry.path < b.entry.path
		}
		if a.page != b.page {
			return a.page < b.page
		}
		return a.entry.id < b.entry.id
	})
	return s.candidates
}

// Local 100%-offline library search HTTP endpoint (POST /v1/library-search).

type librarySearchRequest struct {
	session  string
	query    string
	limit    int
	semantic *bool
	extra    map[string]json.RawMessage
}

func (q *librarySearchRequest) take(key string, dst any) bool {
	value := q.extra[key]
	delete(q.extra, key)
	return len(value) > 0 && !bytes.Equal(value, []byte("null")) && json.Unmarshal(value, dst) == nil
}

func decodeLibrarySearchRequest(raw []byte) (librarySearchRequest, bool) {
	q := librarySearchRequest{
		limit: librarySearchDefaultLimit,
		extra: make(map[string]json.RawMessage),
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	if v, err := d.Token(); err != nil || v != json.Delim('{') || !utf8.Valid(raw) {
		return q, false
	}
	for d.More() {
		k, err := d.Token()
		key, ok := k.(string)
		var value json.RawMessage
		if err != nil || !ok || len(key) > 32 || len(q.extra) >= 8 || q.extra[key] != nil || d.Decode(&value) != nil {
			return q, false
		}
		q.extra[key] = value
	}
	if v, err := d.Token(); err != nil || v != json.Delim('}') || len(bytes.TrimSpace(raw[d.InputOffset():])) != 0 ||
		!q.take("session", &q.session) || q.session == "" || !q.take("query", &q.query) {
		return q, false
	}
	q.query = strings.TrimSpace(q.query)
	if q.query == "" || utf8.RuneCountInString(q.query) > librarySearchMaxQuery {
		return q, false
	}
	if q.extra["limit"] != nil {
		if !q.take("limit", &q.limit) || q.limit < 1 || q.limit > librarySearchMaxLimit {
			return q, false
		}
	}
	if q.extra["semantic"] != nil {
		var sem bool
		if !q.take("semantic", &sem) {
			return q, false
		}
		q.semantic = &sem
	}
	return q, len(q.extra) == 0
}

type librarySearchHit struct {
	DocID   string  `json:"docId"`
	Title   string  `json:"title"`
	Page    int     `json:"page"`
	Unit    string  `json:"unit,omitempty"`
	Snippet string  `json:"snippet"`
	Score   float64 `json:"score"`
}

type librarySearchResponse struct {
	Query          string             `json:"query"`
	TotalMatches   int                `json:"totalMatches"`
	Truncated      bool               `json:"truncated"`
	Mode           string             `json:"mode"`
	FallbackNotice string             `json:"fallbackNotice,omitempty"`
	Results        []librarySearchHit `json:"results"`
}

func runLocalLibrarySearch(ctx context.Context, root, rawQuery string, limit int) (librarySearchResponse, *problem) {
	return runLibrarySearch(ctx, root, rawQuery, limit, nil, nil)
}

func runLibrarySearch(ctx context.Context, root, rawQuery string, limit int, semStore *semanticStore, wantSemantic *bool) (librarySearchResponse, *problem) {
	parsed := parseSearchQuery(rawQuery)
	if parsed.empty() {
		return librarySearchResponse{}, &problem{http.StatusBadRequest, "Enter a search query of at most 128 characters."}
	}
	ctx, cancel := context.WithTimeout(ctx, librarySearchTimeout)
	defer cancel()

	dir, err := libraryDirectory(root)
	if err != nil {
		return librarySearchResponse{}, &problem{http.StatusForbidden, "Local library search is unavailable."}
	}
	defer dir.Close()

	// Collect bounded list of valid local document metadata entries.
	type docMeta struct {
		entry libraryEntry
		title titleEval
	}
	scorer := newBM25Scorer(parsed)
	var docs []docMeta
	truncated := false

	for batch := 0; batch < 512 && ctx.Err() == nil; batch++ {
		names, readErr := dir.Readdirnames(128)
		for _, name := range names {
			if ctx.Err() != nil {
				truncated = true
				break
			}
			id, ok := strings.CutSuffix(name, ".metadata")
			if !ok || id == "" || localUUID(id) != id {
				continue
			}
			entry, ok := lookupDocument(ctx, dir, id)
			if !ok {
				continue
			}
			if len(docs) >= librarySearchMaxDocs {
				truncated = true
				break
			}
			tv := scorer.evalTitle(entry)
			docs = append(docs, docMeta{entry: entry, title: tv})
		}
		if truncated || len(names) < 128 || readErr != nil {
			if batch == 511 && len(names) == 128 {
				truncated = true
			}
			break
		}
	}

	// Sort deterministically so tie-breaks and fair-share quotas never depend on filesystem readdir order.
	sort.Slice(docs, func(i, j int) bool {
		if docs[i].title.exactTitle != docs[j].title.exactTitle {
			return docs[i].title.exactTitle
		}
		if docs[i].title.matched != docs[j].title.matched {
			return docs[i].title.matched
		}
		if docs[i].entry.path != docs[j].entry.path {
			return docs[i].entry.path < docs[j].entry.path
		}
		return docs[i].entry.id < docs[j].entry.id
	})

	remainingPages := librarySearchMaxPages
	remainingBytes := librarySearchMaxTextBytes
	leftDocs := len(docs)

	for _, dm := range docs {
		if ctx.Err() != nil {
			truncated = true
			break
		}
		if remainingPages <= 0 || remainingBytes <= 0 {
			truncated = true
			if !dm.title.matched {
				break
			}
			book, err := openSavedBook(dir, dm.entry.id)
			if err == nil {
				if book.local(ctx) {
					scorer.addTitleCandidate(dm.entry, book.unit(), dm.title)
				}
				book.close()
			}
			continue
		}
		quota := max(1, remainingPages/max(1, leftDocs))
		leftDocs--

		book, err := openSavedBook(dir, dm.entry.id)
		if err != nil {
			continue
		}
		isLocal := book.local(ctx)
		if !isLocal {
			book.close()
			continue
		}
		unit := book.unit()
		count := book.load(ctx)

		pagesMatchedForDoc := 0
		beforeMatches := scorer.totalMatches
		scanLimit := min(count, quota)
		if scanLimit < count {
			truncated = true
		}

		for n := 1; n <= scanLimit && ctx.Err() == nil; n++ {
			if remainingPages <= 0 || remainingBytes <= 0 {
				truncated = true
				break
			}
			remainingPages--
			ex := book.excerpt(ctx, n, false, nil)
			if len(ex.text) > remainingBytes {
				truncated = true
				end := remainingBytes
				for end > 0 && !utf8.RuneStart(ex.text[end]) {
					end--
				}
				ex.text = ex.text[:end]
			}
			remainingBytes -= len(ex.text)
			scorer.observePage(dm.entry, unit, n, ex.text, dm.title)
		}
		book.close()

		pagesMatchedForDoc = scorer.totalMatches - beforeMatches
		// Include title-only hit when the title matched and no page of this
		// document already matched (e.g. handwriting-only or scan notebooks).
		if dm.title.matched && pagesMatchedForDoc == 0 {
			scorer.addTitleCandidate(dm.entry, unit, dm.title)
		}
	}

	if ctx.Err() != nil || scorer.truncated {
		truncated = true
	}

	ranked := scorer.rank()
	mode := "keyword"
	fallbackNotice := ""
	totalMatches := scorer.totalMatches
	var results []librarySearchHit

	if semStore != nil {
		semMatches, semMode, notice := semStore.queryMatches(ctx, dir, parsed.raw, wantSemantic)
		if semMode == "hybrid" {
			mode = "hybrid"
			fused := fuseBM25AndSemantic(ranked, semMatches)
			totalMatches = len(fused)
			results = make([]librarySearchHit, 0, min(limit, len(fused)))
			for i := 0; i < len(fused) && i < limit; i++ {
				c := fused[i]
				results = append(results, librarySearchHit{
					DocID:   c.entry.id,
					Title:   pathTail(c.entry.path, maxSourceRunes),
					Page:    c.page,
					Unit:    c.unit,
					Snippet: c.snippet,
					Score:   math.Round(c.rrfScore*10000) / 10000,
				})
			}
		} else {
			fallbackNotice = notice
		}
	}

	if mode == "keyword" {
		results = make([]librarySearchHit, 0, min(limit, len(ranked)))
		for i := 0; i < len(ranked) && i < limit; i++ {
			c := ranked[i]
			results = append(results, librarySearchHit{
				DocID:   c.entry.id,
				Title:   pathTail(c.entry.path, maxSourceRunes),
				Page:    c.page,
				Unit:    c.unit,
				Snippet: c.snippet,
				Score:   math.Round(c.score*100) / 100,
			})
		}
	}
	return librarySearchResponse{
		Query:          parsed.raw,
		TotalMatches:   totalMatches,
		Truncated:      truncated,
		Mode:           mode,
		FallbackNotice: fallbackNotice,
		Results:        results,
	}, nil
}

// Local-only library search endpoint. Uses 100% offline BM25 by default, and
// optionally fuses with opt-in local custom-server semantic search via RRF
// with graceful offline fallback. Zero LLM calls; independent of AI Document access.
func (b *bridge) serveLibrarySearch(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		fail(w, http.StatusMethodNotAllowed, "Use POST.")
		return
	}
	if !checkStrictLocalHeader(r, "X-InkBot-LibrarySearch") {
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
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, librarySearchRequestBytes))
	if err != nil {
		fail(w, http.StatusRequestEntityTooLarge, "Invalid library search request size.")
		return
	}
	q, ok := decodeLibrarySearchRequest(data)
	if !ok {
		fail(w, http.StatusBadRequest, "Enter a search query of at most 128 characters.")
		return
	}
	if q.session != b.session {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel.")
		return
	}
	root := b.documentStoreRoot()
	if root == "" {
		fail(w, http.StatusForbidden, "Local library search is unavailable.")
		return
	}
	var semStore *semanticStore
	if !b.demo {
		semStore = b.semantic
	}
	out, issue := runLibrarySearch(r.Context(), root, q.query, q.limit, semStore, q.semantic)
	if issue != nil {
		fail(w, issue.status, issue.message)
		return
	}
	writeJSON(w, http.StatusOK, out)
}
