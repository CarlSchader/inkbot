package main

import (
	"math"
	"strings"
	"testing"
	"unicode/utf8"
)

func TestSemanticChunkingAndNormalization(t *testing.T) {
	// Short text stays a single chunk with UUIDs redacted.
	uid := "00000001-bbaa-4000-9056-000000000001"
	chunks := chunkPageText("Reference " + uid + " explains heat engines.")
	if len(chunks) != 1 || strings.Contains(chunks[0], uid) || !strings.Contains(chunks[0], "[id]") {
		t.Fatalf("unexpected short chunking: %+v", chunks)
	}

	// Long text splits into bounded overlapping chunks aligned cleanly.
	longText := strings.Repeat("Thermodynamics studies heat transfer and entropy across reversible processes. ", 45)
	longChunks := chunkPageText(longText)
	if len(longChunks) < 2 || len(longChunks) > semanticMaxChunksPerPage {
		t.Fatalf("expected bounded multi-chunk split, got %d chunks", len(longChunks))
	}
	for i, c := range longChunks {
		if utf8.RuneCountInString(c) > semanticChunkRunes {
			t.Fatalf("chunk %d exceeded max runes: %d", i, utf8.RuneCountInString(c))
		}
		snip := semanticChunkSnippet(c)
		if utf8.RuneCountInString(snip) > maxSnippetRunes+2 {
			t.Fatalf("snippet %d exceeded max runes: %d", i, utf8.RuneCountInString(snip))
		}
	}

	// Normalization & cosine similarity.
	v1, ok := normalizeVector([]float64{3, 4, 0})
	if !ok || len(v1) != 3 || math.Abs(float64(v1[0])-0.6) > 1e-4 || math.Abs(float64(v1[1])-0.8) > 1e-4 {
		t.Fatalf("unexpected normalized vector: ok=%v v=%v", ok, v1)
	}
	v2, ok := normalizeVector([]float64{0, 0, 5})
	if !ok {
		t.Fatalf("expected valid unit vector")
	}
	if got := cosineSimilarity(v1, v1); math.Abs(got-1.0) > 1e-3 {
		t.Fatalf("self-cosine should be ~1.0, got %f", got)
	}
	if got := cosineSimilarity(v1, v2); math.Abs(got) > 1e-6 {
		t.Fatalf("orthogonal cosine should be 0, got %f", got)
	}

	// Reject invalid vectors (empty, zero, NaN, Inf, oversized).
	for _, bad := range [][]float64{
		nil,
		{},
		{0, 0, 0},
		{math.NaN(), 1},
		{math.Inf(1), 1},
		make([]float64, semanticMaxDim+1),
	} {
		if _, ok := normalizeVector(bad); ok {
			t.Fatalf("expected invalid vector rejected (len=%d)", len(bad))
		}
	}
}

func TestSemanticSettingsAndIndexEncoding(t *testing.T) {
	// Valid settings round-trip canonically.
	for _, st := range []semanticSettings{
		{Enabled: false, CustomSlug: "", Model: ""},
		{Enabled: true, CustomSlug: "", Model: "nomic-embed-text"},
		{Enabled: true, CustomSlug: "local-gpu", Model: "bge-m3:latest"},
	} {
		raw, err := encodeSemanticSettings(st)
		if err != nil {
			t.Fatalf("encode %+v: %v", st, err)
		}
		got, err := decodeSemanticSettings(raw)
		if err != nil || got != st {
			t.Fatalf("decode %+v: got %+v err=%v", st, got, err)
		}
	}

	// Reject invalid settings (enabled without model, bad slug, bad model, extra/dup keys, no LF).
	for _, bad := range []string{
		`{"enabled":true,"customSlug":"","model":""}` + "\n",
		`{"enabled":false,"customSlug":"../evil","model":""}` + "\n",
		`{"enabled":false,"customSlug":"local","model":"has space"}` + "\n",
		`{"enabled":false,"customSlug":"","model":""}`,
		`{"enabled":false,"customSlug":"","model":"","extra":1}` + "\n",
		`{"model":"","customSlug":"","enabled":false}` + "\n",
	} {
		if _, err := decodeSemanticSettings([]byte(bad)); err == nil {
			t.Fatalf("expected invalid settings rejected: %q", bad)
		}
	}

	// Valid index round-trip & checksum tamper detection.
	idx := &semanticIndex{
		CustomSlug:  "local-gpu",
		Model:       "nomic-embed-text",
		Dim:         3,
		IndexedAt:   1735596000000,
		IndexedDocs: 1,
		Chunks: []semanticChunk{{
			DocID:   fixtureUUID(1),
			Page:    1,
			Unit:    "page",
			Chunk:   0,
			Hash:    strings.Repeat("a", 64),
			Snippet: "Carnot efficiency",
			Vector:  []float32{0.6, 0.8, 0},
		}},
	}
	raw, err := encodeSemanticIndex(semanticIndexFile, idx)
	if err != nil {
		t.Fatalf("encode index: %v", err)
	}
	got, err := decodeSemanticIndex(semanticIndexFile, raw)
	if err != nil || got.IndexedDocs != 1 || len(got.Chunks) != 1 || got.Dim != 3 {
		t.Fatalf("decode index failed: got=%+v err=%v", got, err)
	}
	// Flipping a byte inside snippet must fail checksum validation.
	tampered := strings.Replace(string(raw), "Carnot efficiency", "Carnot efficienzz", 1)
	if _, err := decodeSemanticIndex(semanticIndexFile, []byte(tampered)); err == nil {
		t.Fatalf("expected tampered index checksum rejection")
	}
	// Wrong filename binding must fail checksum validation.
	if _, err := decodeSemanticIndex("other.json", raw); err == nil {
		t.Fatalf("expected filename-mismatched index rejection")
	}
	// Empty index with non-nil [] chunks must round-trip cleanly.
	emptyIdx := &semanticIndex{CustomSlug: "local-gpu", Model: "nomic-embed-text", Dim: 0, IndexedAt: 1735596000000, IndexedDocs: 0, Chunks: []semanticChunk{}}
	rawEmpty, err := encodeSemanticIndex(semanticIndexFile, emptyIdx)
	if err != nil {
		t.Fatalf("encode empty index: %v", err)
	}
	if _, err := decodeSemanticIndex(semanticIndexFile, rawEmpty); err != nil {
		t.Fatalf("decode empty index: %v", err)
	}
}

func TestSemanticRRFFusion(t *testing.T) {
	eBoth := libraryEntry{id: fixtureUUID(1), name: "Both", path: "Physics/Both"}
	eBM25Only := libraryEntry{id: fixtureUUID(2), name: "BM25", path: "Physics/BM25"}
	eSemOnly := libraryEntry{id: fixtureUUID(3), name: "Semantic", path: "Botany/Semantic"}

	bm25 := []bm25Candidate{
		{entry: eBM25Only, page: 1, unit: "page", snippet: "bm25 top", score: 5.0},
		{entry: eBoth, page: 2, unit: "page", snippet: "query centered snippet", score: 4.0},
	}
	sem := []semanticMatch{
		{entry: eSemOnly, page: 1, unit: "page", snippet: "conceptual match", cosine: 0.95},
		{entry: eBoth, page: 2, unit: "page", snippet: "stored chunk snippet", cosine: 0.88},
	}
	fused := fuseBM25AndSemantic(bm25, sem)
	if len(fused) != 3 {
		t.Fatalf("expected 3 fused hits, got %d", len(fused))
	}
	// Item appearing in BOTH rankings must outrank single-source rank-1 items.
	if fused[0].entry.id != eBoth.id || fused[0].page != 2 || fused[0].snippet != "query centered snippet" {
		t.Fatalf("expected eBoth ranked first with BM25 snippet preserved, got %+v", fused[0])
	}
	// Both BM25-only and semantic-only items must survive fusion.
	seen := map[string]bool{fused[1].entry.id: true, fused[2].entry.id: true}
	if !seen[eBM25Only.id] || !seen[eSemOnly.id] {
		t.Fatalf("expected both single-source items retained, got %+v", fused)
	}
}

func TestSemanticRequestDecoding(t *testing.T) {
	validCases := []string{
		`{"session":"s1","action":"status"}`,
		`{"session":"s1","action":"rebuild"}`,
		`{"session":"s1","action":"clear"}`,
		`{"session":"s1","action":"configure","enabled":true,"customSlug":"dgx","model":"nomic-embed-text"}`,
		`{"session":"s1","action":"configure","enabled":false,"customSlug":"","model":""}`,
	}
	for _, raw := range validCases {
		if _, ok := decodeSemanticRequest([]byte(raw)); !ok {
			t.Fatalf("expected valid semantic request: %s", raw)
		}
	}
	invalidCases := []string{
		`{}`,
		`{"session":"","action":"status"}`,
		`{"session":"s1","action":"unknown"}`,
		`{"session":"s1","action":"status","extra":1}`,
		`{"session":"s1","action":"status","action":"status"}`,
		`{"session":"s1","action":"configure","enabled":true}`,
		`{"session":"s1","action":"configure","enabled":null,"customSlug":"","model":""}`,
		`{"session":"s1","action":"configure","enabled":true,"customSlug":null,"model":"m"}`,
		`{"session":"s1","action":"rebuild","model":"m"}`,
		`{"session":"s1","action":"clear","customSlug":"dgx"}`,
	}
	for _, raw := range invalidCases {
		if _, ok := decodeSemanticRequest([]byte(raw)); ok {
			t.Fatalf("expected invalid semantic request rejected: %s", raw)
		}
	}
}

func TestSemanticEmbeddingsURLAndCloudRejection(t *testing.T) {
	// Custom profile derives /embeddings from /chat/completions cleanly.
	customProf := providerProfile{
		Provider: "custom",
		Endpoint: "http://100.64.0.2:11434/v1/chat/completions",
	}
	u, ok := semanticEmbeddingsURL(customProf)
	if !ok || u != "http://100.64.0.2:11434/v1/embeddings" {
		t.Fatalf("unexpected custom embeddings URL: ok=%v u=%q", ok, u)
	}

	// Cloud providers must NEVER be accepted by semanticEmbeddingsURL.
	for _, prov := range []providerProfile{
		{Provider: "openai", Endpoint: "https://api.openai.com/v1/chat/completions"},
		{Provider: "openrouter", Endpoint: "https://openrouter.ai/api/v1/chat/completions"},
		{Provider: "anthropic", Endpoint: "https://api.anthropic.com/v1/messages"},
		{Provider: "chatgpt", Endpoint: "https://chatgpt.com/backend-api/codex/responses"},
		{Provider: "custom", Endpoint: "http://127.0.0.1:11434/v1/other"},
	} {
		if got, ok := semanticEmbeddingsURL(prov); ok {
			t.Fatalf("cloud/invalid provider %q unexpectedly allowed: %q", prov.Provider, got)
		}
	}
}
