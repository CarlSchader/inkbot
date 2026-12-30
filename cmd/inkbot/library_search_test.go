package main

import (
	"strings"
	"testing"
	"unicode/utf8"
)

func TestBM25ScoringProperties(t *testing.T) {
	t.Run("idf-rarity", func(t *testing.T) {
		// "energy" appears in 4 pages, "carnot" appears in only 1 page.
		// At equal TF=1 and equal doc length, "carnot" must outrank "energy".
		q := parseSearchQuery("energy carnot")
		s := newBM25Scorer(q)
		e1 := libraryEntry{id: "doc-1", name: "Notes A", path: "Notes A"}
		e2 := libraryEntry{id: "doc-2", name: "Notes B", path: "Notes B"}
		e3 := libraryEntry{id: "doc-3", name: "Notes C", path: "Notes C"}
		e4 := libraryEntry{id: "doc-4", name: "Notes D", path: "Notes D"}
		e5 := libraryEntry{id: "doc-5", name: "Notes E", path: "Notes E"}
		s.observePage(e1, "page", 1, "alpha beta energy delta epsilon", s.evalTitle(e1))
		s.observePage(e2, "page", 1, "alpha beta energy delta epsilon", s.evalTitle(e2))
		s.observePage(e3, "page", 1, "alpha beta energy delta epsilon", s.evalTitle(e3))
		s.observePage(e4, "page", 1, "alpha beta energy delta epsilon", s.evalTitle(e4))
		s.observePage(e5, "page", 1, "alpha beta carnot delta epsilon", s.evalTitle(e5))
		ranked := s.rank()
		if len(ranked) != 5 || ranked[0].entry.id != "doc-5" || !(ranked[0].score > ranked[1].score) {
			t.Fatalf("expected rarer term doc-5 first, got %+v", ranked)
		}
	})

	t.Run("tf-saturation", func(t *testing.T) {
		q := parseSearchQuery("entropy")
		scoreForTF := func(tf int) float64 {
			s := newBM25Scorer(q)
			pad := strings.Repeat("filler ", 40-tf)
			text := strings.Repeat("entropy ", tf) + pad
			e := libraryEntry{id: "doc-1", name: "Thermo", path: "Thermo"}
			other := libraryEntry{id: "doc-2", name: "Other", path: "Other"}
			s.observePage(e, "page", 1, text, s.evalTitle(e))
			s.observePage(other, "page", 1, strings.Repeat("filler ", 40), s.evalTitle(other))
			ranked := s.rank()
			if len(ranked) != 1 {
				t.Fatalf("expected 1 match, got %d", len(ranked))
			}
			return ranked[0].score
		}
		s1, s2, s10, s11 := scoreForTF(1), scoreForTF(2), scoreForTF(10), scoreForTF(11)
		if !(s1 < s2 && s2 < s10 && s10 < s11) {
			t.Fatalf("TF scores not monotonic: s1=%f s2=%f s10=%f s11=%f", s1, s2, s10, s11)
		}
		if !((s2 - s1) > (s11-s10)*3) {
			t.Fatalf("expected BM25 TF saturation: delta(1->2)=%f delta(10->11)=%f", s2-s1, s11-s10)
		}
	})

	t.Run("length-normalization", func(t *testing.T) {
		q := parseSearchQuery("quantum")
		s := newBM25Scorer(q)
		shortDoc := libraryEntry{id: "short", name: "Brief", path: "Brief"}
		longDoc := libraryEntry{id: "long", name: "Verbose", path: "Verbose"}
		s.observePage(shortDoc, "page", 1, "quantum tunneling effect", s.evalTitle(shortDoc))
		s.observePage(longDoc, "page", 1, "quantum "+strings.Repeat("background prose ", 80), s.evalTitle(longDoc))
		ranked := s.rank()
		if len(ranked) != 2 || ranked[0].entry.id != "short" || !(ranked[0].score > ranked[1].score) {
			t.Fatalf("shorter page should outrank verbose page at equal TF: %+v", ranked)
		}
	})

	t.Run("exact-quoted-phrase", func(t *testing.T) {
		q := parseSearchQuery(`"reversible cycles"`)
		if len(q.phrases) != 1 || q.phrases[0] != "reversible cycles" {
			t.Fatalf("phrase parse failed: %+v", q)
		}
		s := newBM25Scorer(q)
		exact := libraryEntry{id: "exact", name: "Thermo", path: "Thermo"}
		split := libraryEntry{id: "split", name: "Thermo 2", path: "Thermo 2"}
		partial := libraryEntry{id: "partial", name: "Thermo 3", path: "Thermo 3"}
		s.observePage(exact, "page", 1, "Ideal heat engines use reversible cycles for maximum work.", s.evalTitle(exact))
		s.observePage(split, "page", 1, "Reversible processes appear in many thermodynamic cycles.", s.evalTitle(split))
		s.observePage(partial, "page", 1, "Only reversible evolution is mentioned here.", s.evalTitle(partial))
		ranked := s.rank()
		if len(ranked) != 1 || ranked[0].entry.id != "exact" {
			t.Fatalf("quoted phrase should match only exact adjacent phrase, got %+v", ranked)
		}
		// Word-boundary check: "car" must not match "carnot".
		if containsPhrase("carnot efficiency", "car") {
			t.Fatalf("phrase matched inside word boundary")
		}
	})

	t.Run("title-boost", func(t *testing.T) {
		q := parseSearchQuery("carnot")
		s := newBM25Scorer(q)
		titled := libraryEntry{id: "titled", name: "Carnot", path: "Physics/Carnot"}
		bodyOnly := libraryEntry{id: "body", name: "Misc", path: "Misc"}
		s.observePage(titled, "page", 1, "Carnot theorem bounds efficiency.", s.evalTitle(titled))
		s.observePage(bodyOnly, "page", 1, "Carnot theorem bounds efficiency.", s.evalTitle(bodyOnly))
		ranked := s.rank()
		if len(ranked) != 2 || ranked[0].entry.id != "titled" || !(ranked[0].score > ranked[1].score) {
			t.Fatalf("title boost did not elevate matching title: %+v", ranked)
		}
	})

	t.Run("diacritics-cjk-and-snippet", func(t *testing.T) {
		q := parseSearchQuery("CAFÉ 東京")
		if len(q.terms) != 2 || q.terms[0] != "cafe" || q.terms[1] != "東京" {
			t.Fatalf("unexpected folded terms: %+v", q.terms)
		}
		longText := strings.Repeat("Introductory context sentence without target words. ", 18) +
			"Found the café note in 東京都 near the end of page." +
			strings.Repeat(" Trailing remarks after the target passage.", 12)
		snip := extractSearchSnippet(longText, q)
		if !strings.HasPrefix(snip, "…") || !strings.Contains(snip, "café note in 東京都") || utf8.RuneCountInString(snip) > maxSnippetRunes+4 {
			t.Fatalf("snippet not centered or bounded: %q (runes=%d)", snip, utf8.RuneCountInString(snip))
		}
		// UUID redaction in snippets.
		uid := "00000001-bbaa-4000-9056-000000000001"
		redacted := extractSearchSnippet("Reference "+uid+" mentions café notes.", parseSearchQuery("cafe"))
		if strings.Contains(redacted, uid) || !strings.Contains(redacted, "[id]") {
			t.Fatalf("UUID leaked in snippet: %q", redacted)
		}
	})
}
