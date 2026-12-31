package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"math"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

const (
	semanticDirName      = "inkbot-semantic"
	semanticSettingsFile = "settings.json"
	semanticIndexFile    = "index.json"
	semanticPending      = ".pending-"

	semanticRequestBytes          = 4 << 10
	semanticMaxSettingsBytes      = 1024
	semanticMaxIndexBytes         = 16 << 20
	semanticMaxEmbedResponseBytes = 8 << 20

	semanticMaxDocs             = 256
	semanticMaxPagesPerDoc      = 64
	semanticMaxChunks           = 1024
	semanticMaxChunksPerPage    = 8
	semanticMaxTotalTextBytes   = 8 << 20
	semanticChunkRunes          = 1000
	semanticChunkOverlap        = 150
	semanticMaxDim              = 4096
	semanticBatchSize           = 16
	semanticBatchTimeout        = 15 * time.Second
	semanticRebuildTimeout      = 75 * time.Second
	semanticQueryTimeout        = 4 * time.Second
	semanticMinCosine           = 0.15
	semanticMaxSearchCandidates = 64
	semanticRRFK                = 60.0
)

var (
	errSemanticFile    = errors.New("unsafe or unrecognized semantic search file")
	errSemanticStorage = errors.New("semantic search storage unavailable")
)

type semanticSettings struct {
	Enabled    bool   `json:"enabled"`
	CustomSlug string `json:"customSlug"`
	Model      string `json:"model"`
}

type semanticProfileOption struct {
	Slug  string `json:"slug"`
	Label string `json:"label"`
	Model string `json:"model"`
}

type semanticStatus struct {
	Enabled        bool                    `json:"enabled"`
	CustomSlug     string                  `json:"customSlug"`
	Model          string                  `json:"model"`
	IndexedDocs    int                     `json:"indexedDocs"`
	IndexedChunks  int                     `json:"indexedChunks"`
	LastIndexedAt  int64                   `json:"lastIndexedAt"`
	Building       bool                    `json:"building"`
	LastError      string                  `json:"lastError"`
	CustomProfiles []semanticProfileOption `json:"customProfiles"`
}

type semanticChunk struct {
	DocID   string    `json:"docId"`
	Page    int       `json:"page"`
	Unit    string    `json:"unit"`
	Chunk   int       `json:"chunk"`
	Hash    string    `json:"hash"`
	Snippet string    `json:"snippet"`
	Vector  []float32 `json:"vector"`
}

type semanticIndex struct {
	CustomSlug  string          `json:"customSlug"`
	Model       string          `json:"model"`
	Dim         int             `json:"dim"`
	IndexedAt   int64           `json:"indexedAt"`
	IndexedDocs int             `json:"indexedDocs"`
	Chunks      []semanticChunk `json:"chunks"`
}

type semanticHealthSummary struct {
	enabled     bool
	indexedDocs int
}

type semanticStatCache struct {
	dir           string
	settingsExist bool
	settingsInfo  os.FileInfo
	indexExist    bool
	indexInfo     os.FileInfo
	enabled       bool
	indexedDocs   int
}

type semanticStore struct {
	mu          sync.Mutex
	ioMu        sync.Mutex
	closed      bool
	building    bool
	buildCancel context.CancelFunc
	lastError   string
	cache       semanticStatCache
	transport   http.RoundTripper // nil in production; injectable in tests
}

func localSemantic() *semanticStore {
	if !semanticSupportedOS() {
		return nil
	}
	return &semanticStore{}
}

func (s *semanticStore) close() {
	if s == nil {
		return
	}
	s.mu.Lock()
	s.closed = true
	cancel := s.buildCancel
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
}

func (s *semanticStore) isBuilding() bool {
	if s == nil {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.building
}

func validSemanticSlug(slug string) bool {
	return slug == "" || customSlugPattern.MatchString(slug)
}

func validSemanticSettings(st semanticSettings) bool {
	if !validSemanticSlug(st.CustomSlug) {
		return false
	}
	if st.Model != "" && !modelID.MatchString(st.Model) {
		return false
	}
	if st.Enabled && st.Model == "" {
		return false
	}
	return true
}

func encodeSemanticSettings(st semanticSettings) ([]byte, error) {
	if !validSemanticSettings(st) {
		return nil, errSemanticFile
	}
	data, err := json.Marshal(st)
	if err != nil {
		return nil, errSemanticFile
	}
	data = append(data, '\n')
	if len(data) > semanticMaxSettingsBytes {
		return nil, errSemanticFile
	}
	return data, nil
}

func decodeSemanticSettings(raw []byte) (semanticSettings, error) {
	if len(raw) == 0 || len(raw) > semanticMaxSettingsBytes || !utf8.Valid(raw) {
		return semanticSettings{}, errSemanticFile
	}
	var st semanticSettings
	if json.Unmarshal(raw, &st) != nil {
		return semanticSettings{}, errSemanticFile
	}
	canonical, err := encodeSemanticSettings(st)
	if err != nil || !bytes.Equal(canonical, raw) {
		return semanticSettings{}, errSemanticFile
	}
	return st, nil
}

type semanticIndexEnvelope struct {
	Format   string          `json:"format"`
	Checksum string          `json:"checksum"`
	Index    json.RawMessage `json:"index"`
}

func semanticChecksum(name string, body []byte) string {
	h := sha256.New()
	io.WriteString(h, name)
	h.Write(body)
	return hex.EncodeToString(h.Sum(nil))
}

func encodeSemanticIndex(name string, idx *semanticIndex) ([]byte, error) {
	if idx == nil || !validSemanticIndex(idx) {
		return nil, errSemanticFile
	}
	body, err := json.Marshal(idx)
	if err != nil {
		return nil, errSemanticFile
	}
	data, err := json.Marshal(semanticIndexEnvelope{
		Format:   "inkbot-semantic-v1",
		Checksum: semanticChecksum(name, body),
		Index:    body,
	})
	if err != nil || len(data) > semanticMaxIndexBytes {
		return nil, errSemanticFile
	}
	return data, nil
}

func validSemanticHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

func validSemanticIndex(idx *semanticIndex) bool {
	if idx == nil || !validSemanticSlug(idx.CustomSlug) {
		return false
	}
	if idx.Model != "" && !modelID.MatchString(idx.Model) {
		return false
	}
	if idx.Dim < 0 || idx.Dim > semanticMaxDim {
		return false
	}
	if validMillis(idx.IndexedAt) != idx.IndexedAt {
		return false
	}
	if idx.IndexedDocs < 0 || idx.IndexedDocs > semanticMaxDocs {
		return false
	}
	if idx.Chunks == nil || len(idx.Chunks) > semanticMaxChunks {
		return false
	}
	if len(idx.Chunks) > 0 && idx.Dim == 0 {
		return false
	}
	docs := make(map[string]bool)
	for _, c := range idx.Chunks {
		if localUUID(c.DocID) != c.DocID || c.Page < 1 || c.Page > maxDocumentPages ||
			(c.Unit != "page" && c.Unit != "chapter") ||
			c.Chunk < 0 || c.Chunk >= semanticMaxChunksPerPage ||
			!validSemanticHash(c.Hash) ||
			!utf8.ValidString(c.Snippet) || len(c.Snippet) > 1024 ||
			len(c.Vector) != idx.Dim {
			return false
		}
		for _, v := range c.Vector {
			if math.IsNaN(float64(v)) || math.IsInf(float64(v), 0) {
				return false
			}
		}
		docs[c.DocID] = true
	}
	return len(docs) == idx.IndexedDocs
}

func decodeSemanticIndex(name string, raw []byte) (*semanticIndex, error) {
	if len(raw) == 0 || len(raw) > semanticMaxIndexBytes || !utf8.Valid(raw) {
		return nil, errSemanticFile
	}
	if !bytes.HasPrefix(raw, []byte(`{"format":"inkbot-semantic-v1",`)) {
		return nil, errSemanticFile
	}
	var env semanticIndexEnvelope
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&env); err != nil || len(bytes.TrimSpace(raw[dec.InputOffset():])) != 0 {
		return nil, errSemanticFile
	}
	if env.Format != "inkbot-semantic-v1" || len(env.Index) == 0 {
		return nil, errSemanticFile
	}
	if env.Checksum != semanticChecksum(name, env.Index) {
		return nil, errSemanticFile
	}
	canonicalEnv, err := json.Marshal(semanticIndexEnvelope{
		Format:   env.Format,
		Checksum: env.Checksum,
		Index:    env.Index,
	})
	if err != nil || !bytes.Equal(canonicalEnv, raw) {
		return nil, errSemanticFile
	}
	var idx semanticIndex
	idxDec := json.NewDecoder(bytes.NewReader(env.Index))
	idxDec.DisallowUnknownFields()
	if err := idxDec.Decode(&idx); err != nil || len(bytes.TrimSpace(env.Index[idxDec.InputOffset():])) != 0 {
		return nil, errSemanticFile
	}
	if !validSemanticIndex(&idx) {
		return nil, errSemanticFile
	}
	return &idx, nil
}

// Strictly restrict semantic search to saved custom profiles. Never load
// OpenAI, Anthropic, OpenRouter or ChatGPT profiles or keys.
func loadSemanticCustomProfile(slug string) (providerProfile, connectionLabel, error) {
	if !validSemanticSlug(slug) {
		return providerProfile{}, connectionLabel{}, errProfileName
	}
	target := "custom"
	if slug != "" {
		target = "custom:" + slug
	}
	p, err := loadProviderProfile(target)
	if err != nil {
		return providerProfile{}, connectionLabel{}, err
	}
	if p.Provider != "custom" || !strings.HasSuffix(p.Endpoint, "/chat/completions") {
		return providerProfile{}, connectionLabel{}, errProfileStorage
	}
	label := connectionLabel{Provider: target, Tools: p.Tools}
	if !label.custom(p) {
		return providerProfile{}, connectionLabel{}, errProfileStorage
	}
	return p, label, nil
}

func semanticEmbeddingsURL(p providerProfile) (string, bool) {
	if p.Provider != "custom" {
		return "", false
	}
	base, ok := strings.CutSuffix(p.Endpoint, "/chat/completions")
	if !ok || base == "" {
		return "", false
	}
	return base + "/embeddings", true
}

func safeSemanticProfileModel(p providerProfile) string {
	if !modelID.MatchString(p.Model) || !validOpenRouterID(p.Model) || !publicConnectionValue(p.Model, p.APIKey) {
		return ""
	}
	return p.Model
}

func listSemanticCustomProfiles() []semanticProfileOption {
	out := make([]semanticProfileOption, 0, maxCustomProfiles+1)
	if p, label, err := loadSemanticCustomProfile(""); err == nil {
		out = append(out, semanticProfileOption{
			Slug:  "",
			Label: "Custom · " + label.Authority,
			Model: safeSemanticProfileModel(p),
		})
	}
	if presets, err := listCustomPresets(); err == nil {
		for _, p := range presets {
			if p.Provider != "custom" || p.CustomName == "" {
				continue
			}
			label := connectionLabel{Provider: "custom:" + p.CustomName, Tools: p.Tools}
			if !label.custom(p) {
				continue
			}
			out = append(out, semanticProfileOption{
				Slug:  p.CustomName,
				Label: p.CustomName + " · " + label.Authority,
				Model: safeSemanticProfileModel(p),
			})
		}
	}
	return out
}

func normalizeVector(raw []float64) ([]float32, bool) {
	if len(raw) == 0 || len(raw) > semanticMaxDim {
		return nil, false
	}
	var sumSq float64
	for _, v := range raw {
		if math.IsNaN(v) || math.IsInf(v, 0) {
			return nil, false
		}
		sumSq += v * v
	}
	norm := math.Sqrt(sumSq)
	if !(norm > 1e-12) || math.IsNaN(norm) || math.IsInf(norm, 0) {
		return nil, false
	}
	out := make([]float32, len(raw))
	for i, v := range raw {
		q := math.Round((v/norm)*1e5) / 1e5
		out[i] = float32(q)
	}
	return out, true
}

func cosineSimilarity(a, b []float32) float64 {
	if len(a) == 0 || len(a) != len(b) {
		return 0
	}
	var dot float64
	for i := range a {
		dot += float64(a[i]) * float64(b[i])
	}
	if math.IsNaN(dot) || math.IsInf(dot, 0) {
		return 0
	}
	return dot
}

// Split normalized page text into bounded overlapping rune windows aligned to
// spaces where possible.
func chunkPageText(text string) []string {
	clean := cleanSnippetDisplay(text)
	if clean == "" {
		return nil
	}
	runes := []rune(clean)
	if len(runes) <= semanticChunkRunes {
		return []string{clean}
	}
	var chunks []string
	start := 0
	for start < len(runes) && len(chunks) < semanticMaxChunksPerPage {
		end := min(len(runes), start+semanticChunkRunes)
		if end < len(runes) {
			for k := end; k > start+semanticChunkRunes/2; k-- {
				if runes[k] == ' ' {
					end = k
					break
				}
			}
		}
		part := strings.TrimSpace(string(runes[start:end]))
		if part != "" {
			chunks = append(chunks, part)
		}
		if end >= len(runes) {
			break
		}
		next := end - semanticChunkOverlap
		if next <= start {
			next = end
		} else {
			for k := next; k < end && k < next+24; k++ {
				if runes[k] == ' ' {
					next = k + 1
					break
				}
			}
		}
		start = next
	}
	return chunks
}

func semanticChunkSnippet(chunkText string) string {
	runes := []rune(chunkText)
	if len(runes) <= maxSnippetRunes {
		return chunkText
	}
	end := maxSnippetRunes
	for k := end; k > maxSnippetRunes-24 && k > 0; k-- {
		if runes[k] == ' ' {
			end = k
			break
		}
	}
	return strings.TrimSpace(string(runes[:end])) + "…"
}

func (s *semanticStore) embedBatch(ctx context.Context, p providerProfile, model string, inputs []string, timeout time.Duration) ([][]float32, string) {
	if len(inputs) == 0 || len(inputs) > semanticBatchSize {
		return nil, "Invalid embedding batch size."
	}
	endpoint, ok := semanticEmbeddingsURL(p)
	if !ok {
		return nil, "Selected custom server profile is invalid."
	}
	payload := struct {
		Model string   `json:"model"`
		Input []string `json:"input"`
	}{Model: model, Input: inputs}
	body, err := json.Marshal(payload)
	if err != nil {
		return nil, "Could not prepare embedding request."
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return nil, "Invalid custom embedding server address."
	}
	req.GetBody = nil
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	if p.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+p.APIKey)
	}
	transport := s.transport
	if transport == nil {
		transport = &http.Transport{
			ForceAttemptHTTP2:     true,
			TLSHandshakeTimeout:   5 * time.Second,
			ResponseHeaderTimeout: timeout,
			DisableKeepAlives:     true,
		}
	}
	client := &http.Client{
		Transport: transport,
		Timeout:   timeout,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	resp, err := client.Do(req)
	if err != nil {
		var netErr net.Error
		if errors.Is(err, context.DeadlineExceeded) || (errors.As(err, &netErr) && netErr.Timeout()) {
			return nil, "Timed out reaching local embedding server. Check Wi-Fi, Tailscale and server address."
		}
		return nil, "Cannot reach local embedding server. Check Wi-Fi, Tailscale, address and certificates."
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		switch resp.StatusCode {
		case http.StatusUnauthorized, http.StatusPaymentRequired, http.StatusForbidden:
			return nil, "Local embedding server denied access. Check this custom profile's API key."
		case http.StatusNotFound:
			return nil, "Embedding model or /embeddings endpoint was not found on the custom server."
		case http.StatusBadRequest, http.StatusUnprocessableEntity:
			return nil, "Local embedding server rejected the request. Check the embedding model ID."
		case http.StatusTooManyRequests:
			return nil, "Local embedding server rate-limited requests. Wait and retry."
		default:
			if resp.StatusCode >= 500 && resp.StatusCode <= 599 {
				return nil, "Local embedding server returned an error. Try again later."
			}
			return nil, "Unexpected response from the local embedding server."
		}
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, semanticMaxEmbedResponseBytes+1))
	if err != nil || len(raw) > semanticMaxEmbedResponseBytes || !utf8.Valid(raw) {
		return nil, "Invalid embedding response from the local custom server."
	}
	var out struct {
		Data []struct {
			Index     *int      `json:"index"`
			Embedding []float64 `json:"embedding"`
		} `json:"data"`
	}
	if json.Unmarshal(raw, &out) != nil || len(out.Data) != len(inputs) {
		return nil, "Invalid embedding response from the local custom server."
	}
	vectors := make([][]float32, len(inputs))
	dim := 0
	for i, item := range out.Data {
		idx := i
		if item.Index != nil {
			idx = *item.Index
		}
		if idx < 0 || idx >= len(inputs) || vectors[idx] != nil {
			return nil, "Invalid embedding response from the local custom server."
		}
		vec, ok := normalizeVector(item.Embedding)
		if !ok {
			return nil, "Invalid embedding vector from the local custom server."
		}
		if dim == 0 {
			dim = len(vec)
		} else if len(vec) != dim {
			return nil, "Inconsistent embedding dimensions from the local custom server."
		}
		vectors[idx] = vec
	}
	return vectors, ""
}

func sameFileStat(aExist bool, a os.FileInfo, bExist bool, b os.FileInfo) bool {
	if aExist != bExist {
		return false
	}
	if !aExist {
		return true
	}
	return os.SameFile(a, b) && a.Size() == b.Size() && a.ModTime().Equal(b.ModTime())
}

// Fast cached summary for GET /health so polling never parses index.json repeatedly.
func (s *semanticStore) healthSummary() semanticHealthSummary {
	if s == nil {
		return semanticHealthSummary{}
	}
	config, err := profileConfigDir(false)
	if err != nil {
		return semanticHealthSummary{}
	}
	dir := filepath.Join(config, semanticDirName)
	stInfo, stErr := os.Lstat(filepath.Join(dir, semanticSettingsFile))
	stExist := stErr == nil
	idxInfo, idxErr := os.Lstat(filepath.Join(dir, semanticIndexFile))
	idxExist := idxErr == nil

	s.mu.Lock()
	if s.cache.dir == dir &&
		sameFileStat(s.cache.settingsExist, s.cache.settingsInfo, stExist, stInfo) &&
		sameFileStat(s.cache.indexExist, s.cache.indexInfo, idxExist, idxInfo) {
		res := semanticHealthSummary{enabled: s.cache.enabled, indexedDocs: s.cache.indexedDocs}
		s.mu.Unlock()
		return res
	}
	s.mu.Unlock()

	s.ioMu.Lock()
	settings, _, err := readSemanticSettingsFile()
	if err != nil {
		settings = semanticSettings{}
	}
	var indexedDocs int
	if idx, err := readSemanticIndexFile(); err == nil && idx != nil {
		indexedDocs = idx.IndexedDocs
	}
	s.ioMu.Unlock()

	s.mu.Lock()
	s.cache = semanticStatCache{
		dir:           dir,
		settingsExist: stExist,
		settingsInfo:  stInfo,
		indexExist:    idxExist,
		indexInfo:     idxInfo,
		enabled:       settings.Enabled,
		indexedDocs:   indexedDocs,
	}
	s.mu.Unlock()
	return semanticHealthSummary{enabled: settings.Enabled, indexedDocs: indexedDocs}
}

func (s *semanticStore) status() semanticStatus {
	s.ioMu.Lock()
	settings, _, err := readSemanticSettingsFile()
	if err != nil {
		settings = semanticSettings{}
	}
	var indexedDocs, indexedChunks int
	var lastIndexedAt int64
	if idx, err := readSemanticIndexFile(); err == nil && idx != nil {
		indexedDocs = idx.IndexedDocs
		indexedChunks = len(idx.Chunks)
		lastIndexedAt = idx.IndexedAt
	}
	s.ioMu.Unlock()

	s.mu.Lock()
	building := s.building
	lastErr := s.lastError
	s.mu.Unlock()

	return semanticStatus{
		Enabled:        settings.Enabled,
		CustomSlug:     settings.CustomSlug,
		Model:          settings.Model,
		IndexedDocs:    indexedDocs,
		IndexedChunks:  indexedChunks,
		LastIndexedAt:  lastIndexedAt,
		Building:       building,
		LastError:      lastErr,
		CustomProfiles: listSemanticCustomProfiles(),
	}
}

func (s *semanticStore) configure(enabled bool, customSlug, model string) (semanticStatus, *problem) {
	model = strings.TrimSpace(model)
	if !validSemanticSlug(customSlug) {
		return semanticStatus{}, &problem{http.StatusBadRequest, "Invalid custom server profile selection."}
	}
	if model != "" && !modelID.MatchString(model) {
		return semanticStatus{}, &problem{http.StatusBadRequest, "Enter a valid embedding model ID (up to 256 characters without spaces)."}
	}
	if enabled {
		if model == "" {
			return semanticStatus{}, &problem{http.StatusBadRequest, "Enter an embedding model ID (for example nomic-embed-text)."}
		}
		if _, _, err := loadSemanticCustomProfile(customSlug); err != nil {
			if errors.Is(err, errProfileMissing) {
				return semanticStatus{}, &problem{http.StatusBadRequest, "Save a Custom server in Connections before enabling semantic search."}
			}
			return semanticStatus{}, &problem{http.StatusBadRequest, "Selected custom server profile is unavailable."}
		}
	}

	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return semanticStatus{}, &problem{http.StatusServiceUnavailable, "Semantic search is unavailable."}
	}
	if s.building {
		s.mu.Unlock()
		return semanticStatus{}, &problem{http.StatusLocked, "Wait for the semantic index rebuild to finish first."}
	}
	s.mu.Unlock()

	st := semanticSettings{Enabled: enabled, CustomSlug: customSlug, Model: model}
	s.ioMu.Lock()
	err := writeSemanticSettingsFile(st)
	s.ioMu.Unlock()
	if err != nil {
		return semanticStatus{}, &problem{http.StatusServiceUnavailable, "Could not save semantic search settings. Check permissions and free space."}
	}
	s.mu.Lock()
	s.lastError = ""
	s.cache = semanticStatCache{}
	s.mu.Unlock()
	return s.status(), nil
}

func (s *semanticStore) clearIndex() (semanticStatus, *problem) {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return semanticStatus{}, &problem{http.StatusServiceUnavailable, "Semantic search is unavailable."}
	}
	if s.building {
		s.mu.Unlock()
		return semanticStatus{}, &problem{http.StatusLocked, "Wait for the semantic index rebuild to finish first."}
	}
	s.mu.Unlock()

	s.ioMu.Lock()
	err := deleteSemanticIndexFile()
	s.ioMu.Unlock()
	if err != nil {
		return semanticStatus{}, &problem{http.StatusServiceUnavailable, "Could not clear the semantic index. Check permissions and storage."}
	}
	s.mu.Lock()
	s.lastError = ""
	s.cache = semanticStatCache{}
	s.mu.Unlock()
	return s.status(), nil
}

type semanticPendingChunk struct {
	docID      string
	page       int
	unit       string
	chunkIdx   int
	hash       string
	snippet    string
	embedInput string
}

func collectSemanticChunks(ctx context.Context, root, customSlug, model string) ([]semanticPendingChunk, *problem) {
	dir, err := libraryDirectory(root)
	if err != nil {
		return nil, &problem{http.StatusForbidden, "Local library is unavailable."}
	}
	defer dir.Close()

	var entries []libraryEntry
	for batch := 0; batch < 512 && ctx.Err() == nil; batch++ {
		names, readErr := dir.Readdirnames(128)
		for _, name := range names {
			if ctx.Err() != nil {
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
			entries = append(entries, entry)
			if len(entries) >= semanticMaxDocs {
				break
			}
		}
		if len(entries) >= semanticMaxDocs || len(names) < 128 || readErr != nil {
			break
		}
	}
	sort.Slice(entries, func(i, j int) bool {
		if entries[i].path != entries[j].path {
			return entries[i].path < entries[j].path
		}
		return entries[i].id < entries[j].id
	})

	var chunks []semanticPendingChunk
	remainingBytes := semanticMaxTotalTextBytes
	for _, entry := range entries {
		if ctx.Err() != nil || len(chunks) >= semanticMaxChunks || remainingBytes <= 0 {
			break
		}
		book, err := openSavedBook(dir, entry.id)
		if err != nil {
			continue
		}
		if !book.local(ctx) {
			book.close()
			continue
		}
		unit := book.unit()
		count := min(book.load(ctx), semanticMaxPagesPerDoc)
		for n := 1; n <= count && ctx.Err() == nil && len(chunks) < semanticMaxChunks && remainingBytes > 0; n++ {
			ex := book.excerpt(ctx, n, false, nil)
			text := ex.text
			if len(text) > remainingBytes {
				end := remainingBytes
				for end > 0 && !utf8.RuneStart(text[end]) {
					end--
				}
				text = text[:end]
			}
			remainingBytes -= len(text)
			parts := chunkPageText(text)
			for idx, part := range parts {
				if len(chunks) >= semanticMaxChunks {
					break
				}
				embedInput := entry.path + "\n" + part
				hash := historyDigest("chunk-v1", customSlug, model, entry.id, strconv.Itoa(n), strconv.Itoa(idx), embedInput)
				chunks = append(chunks, semanticPendingChunk{
					docID:      entry.id,
					page:       n,
					unit:       unit,
					chunkIdx:   idx,
					hash:       hash,
					snippet:    semanticChunkSnippet(part),
					embedInput: embedInput,
				})
			}
		}
		book.close()
	}
	return chunks, nil
}

func (s *semanticStore) rebuild(parent context.Context, root string, installing func() bool) (semanticStatus, *problem) {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return semanticStatus{}, &problem{http.StatusServiceUnavailable, "Semantic search is unavailable."}
	}
	if s.building {
		s.mu.Unlock()
		return semanticStatus{}, &problem{http.StatusLocked, "A semantic index rebuild is already in progress."}
	}
	ctx, cancel := context.WithTimeout(parent, semanticRebuildTimeout)
	s.building = true
	s.buildCancel = cancel
	s.mu.Unlock()
	defer func() {
		cancel()
		s.mu.Lock()
		s.building = false
		s.buildCancel = nil
		s.mu.Unlock()
	}()

	s.ioMu.Lock()
	settings, exists, err := readSemanticSettingsFile()
	existingIdx, idxErr := readSemanticIndexFile()
	s.ioMu.Unlock()
	if err != nil && !errors.Is(err, errProfileMissing) {
		return semanticStatus{}, &problem{http.StatusServiceUnavailable, "Could not read semantic search settings. Check permissions."}
	}
	if !exists || !settings.Enabled {
		return semanticStatus{}, &problem{http.StatusBadRequest, "Enable and save semantic search settings before building the index."}
	}
	if settings.Model == "" || !modelID.MatchString(settings.Model) {
		return semanticStatus{}, &problem{http.StatusBadRequest, "Enter a valid embedding model ID before building the index."}
	}
	if idxErr != nil && !errors.Is(idxErr, errProfileMissing) {
		return semanticStatus{}, &problem{http.StatusServiceUnavailable, "Existing semantic index file is unrecognized. Check private storage."}
	}
	profile, _, err := loadSemanticCustomProfile(settings.CustomSlug)
	if err != nil {
		return semanticStatus{}, &problem{http.StatusBadRequest, "Selected custom server profile was not found. Save a Custom server in Connections first."}
	}

	pending, issue := collectSemanticChunks(ctx, root, settings.CustomSlug, settings.Model)
	if issue != nil {
		return semanticStatus{}, issue
	}

	// Build cache of unchanged chunk vectors when slug and model match.
	cached := make(map[string][]float32)
	cachedDim := 0
	if existingIdx != nil && existingIdx.CustomSlug == settings.CustomSlug && existingIdx.Model == settings.Model && existingIdx.Dim > 0 {
		cachedDim = existingIdx.Dim
		for _, c := range existingIdx.Chunks {
			if len(c.Vector) == cachedDim {
				cached[c.Hash] = c.Vector
			}
		}
	}

	buildIndex := func(useCache bool) (*semanticIndex, string, bool) {
		vectors := make([][]float32, len(pending))
		var toEmbed []int
		dim := 0
		if useCache && cachedDim > 0 {
			dim = cachedDim
		}
		for i, c := range pending {
			if useCache {
				if v, ok := cached[c.hash]; ok {
					vectors[i] = v
					continue
				}
			}
			toEmbed = append(toEmbed, i)
		}
		for start := 0; start < len(toEmbed); start += semanticBatchSize {
			if ctx.Err() != nil {
				return nil, "Semantic index rebuild timed out or was canceled.", false
			}
			if installing != nil && installing() {
				return nil, "InkBot is restarting for an update.", false
			}
			end := min(len(toEmbed), start+semanticBatchSize)
			batchIndices := toEmbed[start:end]
			inputs := make([]string, len(batchIndices))
			for j, idx := range batchIndices {
				inputs[j] = pending[idx].embedInput
			}
			batchVecs, msg := s.embedBatch(ctx, profile, settings.Model, inputs, semanticBatchTimeout)
			if msg != "" {
				return nil, msg, false
			}
			for j, vec := range batchVecs {
				if dim == 0 {
					dim = len(vec)
				} else if len(vec) != dim {
					if useCache {
						// Embedding model changed dimension on the server; signal full re-embed.
						return nil, "", true
					}
					return nil, "Inconsistent embedding dimensions from the local custom server.", false
				}
				vectors[batchIndices[j]] = vec
			}
		}
		builtChunks := make([]semanticChunk, 0, len(pending))
		docSet := make(map[string]bool)
		for i, c := range pending {
			if len(vectors[i]) == 0 {
				continue
			}
			builtChunks = append(builtChunks, semanticChunk{
				DocID:   c.docID,
				Page:    c.page,
				Unit:    c.unit,
				Chunk:   c.chunkIdx,
				Hash:    c.hash,
				Snippet: c.snippet,
				Vector:  vectors[i],
			})
			docSet[c.docID] = true
		}
		idx := &semanticIndex{
			CustomSlug:  settings.CustomSlug,
			Model:       settings.Model,
			Dim:         dim,
			IndexedAt:   validMillis(time.Now().UnixMilli()),
			IndexedDocs: len(docSet),
			Chunks:      builtChunks,
		}
		// Ensure serialized index fits strictly within semanticMaxIndexBytes.
		for len(idx.Chunks) > 0 {
			if _, err := encodeSemanticIndex(semanticIndexFile, idx); err == nil {
				break
			}
			keep := max(1, (len(idx.Chunks)*3)/4)
			if keep == len(idx.Chunks) {
				keep--
			}
			idx.Chunks = idx.Chunks[:keep]
			recount := make(map[string]bool)
			for _, c := range idx.Chunks {
				recount[c.DocID] = true
			}
			idx.IndexedDocs = len(recount)
		}
		if len(idx.Chunks) == 0 {
			idx.Dim = 0
			idx.IndexedDocs = 0
		}
		return idx, "", false
	}

	built, errMsg, dimChanged := buildIndex(len(cached) > 0)
	if dimChanged {
		built, errMsg, _ = buildIndex(false)
	}
	if errMsg != "" {
		s.mu.Lock()
		s.lastError = errMsg
		s.mu.Unlock()
		return semanticStatus{}, &problem{http.StatusServiceUnavailable, errMsg}
	}
	if installing != nil && installing() {
		return semanticStatus{}, &problem{http.StatusLocked, "InkBot is restarting for an update."}
	}

	s.ioMu.Lock()
	writeErr := writeSemanticIndexFile(built)
	s.ioMu.Unlock()
	if writeErr != nil {
		msg := "Could not save the semantic index. Check permissions and free space."
		s.mu.Lock()
		s.lastError = msg
		s.mu.Unlock()
		return semanticStatus{}, &problem{http.StatusServiceUnavailable, msg}
	}
	s.mu.Lock()
	s.lastError = ""
	s.cache = semanticStatCache{}
	s.building = false
	s.buildCancel = nil
	s.mu.Unlock()
	return s.status(), nil
}

type semanticMatch struct {
	entry   libraryEntry
	page    int
	unit    string
	snippet string
	cosine  float64
}

// Attempt semantic query embedding + cosine matching against the local index.
// Always fails closed/gracefully: returns (matches, mode, fallbackNotice).
func (s *semanticStore) queryMatches(ctx context.Context, dir *os.File, rawQuery string, explicit *bool) ([]semanticMatch, string, string) {
	if s == nil {
		return nil, "keyword", ""
	}
	if explicit != nil && !*explicit {
		return nil, "keyword", ""
	}
	s.ioMu.Lock()
	settings, exists, err := readSemanticSettingsFile()
	if err != nil || !exists || !settings.Enabled {
		s.ioMu.Unlock()
		return nil, "keyword", ""
	}
	idx, idxErr := readSemanticIndexFile()
	s.ioMu.Unlock()

	if idxErr != nil || idx == nil || len(idx.Chunks) == 0 || idx.Dim == 0 {
		return nil, "keyword", "Keyword search (semantic index is empty)"
	}
	if idx.CustomSlug != settings.CustomSlug || idx.Model != settings.Model {
		return nil, "keyword", "Keyword search (rebuild semantic index for new settings)"
	}
	profile, _, err := loadSemanticCustomProfile(settings.CustomSlug)
	if err != nil {
		return nil, "keyword", "Keyword search (saved custom server unavailable)"
	}
	vecs, errMsg := s.embedBatch(ctx, profile, settings.Model, []string{rawQuery}, semanticQueryTimeout)
	if errMsg != "" || len(vecs) != 1 || len(vecs[0]) != idx.Dim {
		return nil, "keyword", "Keyword search (local embedding server unavailable)"
	}
	qVec := vecs[0]

	type pageKey struct {
		docID string
		page  int
	}
	bestByPage := make(map[pageKey]semanticChunk)
	bestCosine := make(map[pageKey]float64)
	for _, c := range idx.Chunks {
		if len(c.Vector) != idx.Dim {
			continue
		}
		cos := cosineSimilarity(qVec, c.Vector)
		if cos < semanticMinCosine {
			continue
		}
		key := pageKey{docID: c.DocID, page: c.Page}
		if prev, ok := bestCosine[key]; !ok || cos > prev {
			bestCosine[key] = cos
			bestByPage[key] = c
		}
	}
	type scoredChunk struct {
		chunk  semanticChunk
		cosine float64
	}
	scored := make([]scoredChunk, 0, len(bestByPage))
	for k, c := range bestByPage {
		scored = append(scored, scoredChunk{chunk: c, cosine: bestCosine[k]})
	}
	sort.Slice(scored, func(i, j int) bool {
		if math.Abs(scored[i].cosine-scored[j].cosine) > 1e-9 {
			return scored[i].cosine > scored[j].cosine
		}
		if scored[i].chunk.DocID != scored[j].chunk.DocID {
			return scored[i].chunk.DocID < scored[j].chunk.DocID
		}
		return scored[i].chunk.Page < scored[j].chunk.Page
	})
	if len(scored) > semanticMaxSearchCandidates {
		scored = scored[:semanticMaxSearchCandidates]
	}

	// Re-verify every document live against the library directory so deleted,
	// trashed, archived or cloud-only items NEVER resurface from a stale index.
	docCache := make(map[string]libraryEntry)
	docMiss := make(map[string]bool)
	matches := make([]semanticMatch, 0, len(scored))
	for _, sc := range scored {
		if ctx.Err() != nil {
			break
		}
		if docMiss[sc.chunk.DocID] {
			continue
		}
		entry, ok := docCache[sc.chunk.DocID]
		if !ok {
			entry, ok = lookupDocument(ctx, dir, sc.chunk.DocID)
			if !ok {
				docMiss[sc.chunk.DocID] = true
				continue
			}
			docCache[sc.chunk.DocID] = entry
		}
		matches = append(matches, semanticMatch{
			entry:   entry,
			page:    sc.chunk.Page,
			unit:    sc.chunk.Unit,
			snippet: sc.chunk.Snippet,
			cosine:  sc.cosine,
		})
	}
	return matches, "hybrid", ""
}

type fusedCandidate struct {
	entry    libraryEntry
	page     int
	unit     string
	snippet  string
	rrfScore float64
	hasBM25  bool
}

// Fuse BM25 ranked candidates and semantic cosine ranked matches with
// Reciprocal Rank Fusion: score = sum(1 / (K + rank)).
func fuseBM25AndSemantic(bm25 []bm25Candidate, sem []semanticMatch) []fusedCandidate {
	type hitKey struct {
		docID string
		page  int
	}
	byKey := make(map[hitKey]*fusedCandidate, len(bm25)+len(sem))
	order := make([]hitKey, 0, len(bm25)+len(sem))

	for rank, c := range bm25 {
		k := hitKey{docID: c.entry.id, page: c.page}
		fc, ok := byKey[k]
		if !ok {
			fc = &fusedCandidate{
				entry:   c.entry,
				page:    c.page,
				unit:    c.unit,
				snippet: c.snippet,
				hasBM25: true,
			}
			byKey[k] = fc
			order = append(order, k)
		}
		fc.rrfScore += 1.0 / (semanticRRFK + float64(rank+1))
	}
	for rank, m := range sem {
		k := hitKey{docID: m.entry.id, page: m.page}
		fc, ok := byKey[k]
		if !ok {
			fc = &fusedCandidate{
				entry:   m.entry,
				page:    m.page,
				unit:    m.unit,
				snippet: m.snippet,
			}
			byKey[k] = fc
			order = append(order, k)
		} else if fc.snippet == "" && m.snippet != "" {
			fc.snippet = m.snippet
		}
		fc.rrfScore += 1.0 / (semanticRRFK + float64(rank+1))
	}

	out := make([]fusedCandidate, 0, len(order))
	for _, k := range order {
		out = append(out, *byKey[k])
	}
	sort.SliceStable(out, func(i, j int) bool {
		a, b := out[i], out[j]
		if math.Abs(a.rrfScore-b.rrfScore) > 1e-12 {
			return a.rrfScore > b.rrfScore
		}
		if a.hasBM25 != b.hasBM25 {
			return a.hasBM25
		}
		if a.entry.path != b.entry.path {
			return a.entry.path < b.entry.path
		}
		if a.page != b.page {
			return a.page < b.page
		}
		return a.entry.id < b.entry.id
	})
	return out
}

type semanticRequest struct {
	session    string
	action     string
	enabled    bool
	customSlug string
	model      string
	extra      map[string]json.RawMessage
}

func (q *semanticRequest) take(key string, dst any) bool {
	value := q.extra[key]
	delete(q.extra, key)
	return len(value) > 0 && !bytes.Equal(value, []byte("null")) && json.Unmarshal(value, dst) == nil
}

func decodeSemanticRequest(raw []byte) (semanticRequest, bool) {
	q := semanticRequest{extra: make(map[string]json.RawMessage)}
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
		!q.take("session", &q.session) || q.session == "" || !q.take("action", &q.action) {
		return q, false
	}
	switch q.action {
	case "status", "rebuild", "clear":
		return q, len(q.extra) == 0
	case "configure":
		if !q.take("enabled", &q.enabled) || !q.take("customSlug", &q.customSlug) || !q.take("model", &q.model) {
			return q, false
		}
		return q, len(q.extra) == 0
	default:
		return q, false
	}
}

func (b *bridge) serveSemantic(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		fail(w, http.StatusMethodNotAllowed, "Use POST.")
		return
	}
	if !checkStrictLocalHeader(r, "X-InkBot-Semantic") {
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
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, semanticRequestBytes))
	if err != nil {
		fail(w, http.StatusRequestEntityTooLarge, "Invalid semantic search request size.")
		return
	}
	q, ok := decodeSemanticRequest(data)
	if !ok {
		fail(w, http.StatusBadRequest, "Invalid semantic search request.")
		return
	}
	if q.session != b.session {
		fail(w, http.StatusConflict, "InkBot changed. Reopen the panel.")
		return
	}
	root := b.documentStoreRoot()
	if b.demo || b.semantic == nil || root == "" {
		fail(w, http.StatusForbidden, "Local semantic search is unavailable.")
		return
	}
	switch q.action {
	case "status":
		writeJSON(w, http.StatusOK, b.semantic.status())
	case "configure":
		st, issue := b.semantic.configure(q.enabled, q.customSlug, q.model)
		if issue != nil {
			fail(w, issue.status, issue.message)
			return
		}
		writeJSON(w, http.StatusOK, st)
	case "clear":
		st, issue := b.semantic.clearIndex()
		if issue != nil {
			fail(w, issue.status, issue.message)
			return
		}
		writeJSON(w, http.StatusOK, st)
	case "rebuild":
		_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(semanticRebuildTimeout + 15*time.Second))
		st, issue := b.semantic.rebuild(r.Context(), root, b.updates.installing)
		if issue != nil {
			fail(w, issue.status, issue.message)
			return
		}
		writeJSON(w, http.StatusOK, st)
	}
}
