//go:build linux && integration

package main

import (
	"context"
	"encoding/json"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"testing"
	"time"
)

// Real Qt panel + native loopback PDF export. Verifies Preview (zero disk
// writes), Cancel (zero disk writes), Confirm (brand-new O_CREAT|O_EXCL PDF),
// and zero mutation of existing notebooks.
func TestExportPdfPanel(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, defaultLibraryRoot)
	folderID := fixtureUUID(10)
	docID := fixtureUUID(1)
	docMetadata(t, root, folderID, "", "Research", "CollectionType")
	docNotebook(t, root, docID, folderID, "Field Notes", "Existing notebook page untouched.")
	before := snapshotDir(t, root)

	b := &bridge{demo: true, session: randomHex(16)}
	defer b.close()

	inspectDocs := func() (int, []string, bool) {
		entries, err := os.ReadDir(root)
		if err != nil {
			return 0, nil, false
		}
		docCount := 0
		var exported []string
		for _, e := range entries {
			id, ok := strings.CutSuffix(e.Name(), ".metadata")
			if !ok || localUUID(id) != id {
				continue
			}
			raw, err := os.ReadFile(filepath.Join(root, e.Name()))
			if err != nil {
				continue
			}
			var m struct {
				Type string `json:"type"`
			}
			if json.Unmarshal(raw, &m) == nil && m.Type == "DocumentType" {
				docCount++
				if id != docID {
					exported = append(exported, id)
				}
			}
		}
		sort.Strings(exported)
		after := snapshotDir(t, root)
		unchanged := true
		for rel, orig := range before {
			cur, ok := after[rel]
			if !ok || cur.hash != orig.hash || cur.size != orig.size || !cur.mtime.Equal(orig.mtime) {
				unchanged = false
				break
			}
		}
		return docCount, exported, unchanged
	}

	ln, err := net.Listen("tcp4", listenAddr)
	if err != nil {
		t.Fatal(err)
	}
	nonce := "export-" + randomHex(16)
	srv := &http.Server{ReadHeaderTimeout: 3 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/fixture":
			w.Header().Set("Cache-Control", "no-store")
			writeJSON(w, http.StatusOK, map[string]any{
				"token":       nonce,
				"id":          docID,
				"folderLabel": "Research",
			})
			return
		case "/fixture/docs":
			w.Header().Set("Cache-Control", "no-store")
			count, exported, unchanged := inspectDocs()
			if exported == nil {
				exported = []string{}
			}
			writeJSON(w, http.StatusOK, map[string]any{
				"count":             count,
				"exportedIds":       exported,
				"existingUnchanged": unchanged,
			})
			return
		case "/health", "/v1/chat", "/v1/chat/cancel", "/v1/export-pdf":
			b.ServeHTTP(w, r)
		default:
			t.Errorf("unexpected route in export-pdf fixture: %s", r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
		}
	})}
	go srv.Serve(ln)
	defer srv.Close()

	runner := os.Getenv("QMLTESTRUNNER")
	if runner == "" {
		runner = "qmltestrunner"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, runner, "-input", "../../tests/tst_export_pdf.qml", "-file-selector", nonce)
	uiHome := actionHome(t)
	cmd.Env = []string{"HOME=" + uiHome, "TMPDIR=" + uiHome, "XDG_RUNTIME_DIR=" + uiHome,
		"LC_ALL=C.UTF-8", "QT_QPA_PLATFORM=offscreen", "QT_QUICK_BACKEND=software", "QT_FATAL_WARNINGS=1"}
	for _, key := range []string{"PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH", "QT_PLUGIN_PATH", "FONTCONFIG_FILE", "QSG_RENDER_LOOP"} {
		if value, ok := os.LookupEnv(key); ok {
			cmd.Env = append(cmd.Env, key+"="+value)
		}
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("export-pdf UI: %v: %s", err, out)
	}

	assertSnapshotUnchanged(t, root, before, true)
	_, exported, unchanged := inspectDocs()
	if !unchanged || len(exported) == 0 {
		t.Fatalf("expected at least 1 exported PDF and untouched originals; exported=%v unchanged=%v", exported, unchanged)
	}
	for _, id := range exported {
		for _, suffix := range []string{".pdf", ".content", ".metadata"} {
			info, err := os.Lstat(filepath.Join(root, id+suffix))
			if err != nil || !info.Mode().IsRegular() || info.Mode().Perm() != 0600 {
				t.Fatalf("exported %s%s missing or unsafe perms: %v", id, suffix, err)
			}
		}
		pdfRaw, err := os.ReadFile(filepath.Join(root, id+".pdf"))
		if err != nil {
			t.Fatal(err)
		}
		parseAndVerifyPDF14(t, pdfRaw)
	}
}
