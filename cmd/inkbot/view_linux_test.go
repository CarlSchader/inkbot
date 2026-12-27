package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"image"
	"image/draw"
	"image/png"
	"log"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"testing"
	"time"
)

const portrait = `{"left":0,"top":0,"right":618,"bottom":1872}`

func fixtureViews(t *testing.T) *viewServer {
	t.Helper()
	v := &viewServer{base: t.TempDir(), probe: func() string { return "fixture" }, ttl: viewTTL}
	t.Cleanup(v.close)
	return v
}

func viewRequest(t *testing.T, v *viewServer, action, body string, status int) []byte {
	t.Helper()
	r := httptest.NewRequest("POST", "http://"+listenAddr+"/v1/view/"+action, strings.NewReader(body))
	r.Header.Set("Content-Type", "application/json;charset=utf-8")
	w := httptest.NewRecorder()
	v.serve(w, r)
	if w.Code != status {
		t.Fatalf("%s returned HTTP %d, want %d", action, w.Code, status)
	}
	if status != 200 && (bytes.Contains(w.Body.Bytes(), []byte(v.base)) || bytes.Contains(w.Body.Bytes(), []byte("data:image"))) {
		t.Fatal("error contains private capture details")
	}
	return w.Body.Bytes()
}

func TestViewOneShot(t *testing.T) {
	v := fixtureViews(t)
	var ticket struct{ Token, Path string }
	if json.Unmarshal(viewRequest(t, v, "reserve", portrait, 200), &ticket) != nil ||
		!regexp.MustCompile(`^[0-9a-f]{64}$`).MatchString(ticket.Token) ||
		!regexp.MustCompile(`^/inkbot-view-[0-9a-f]{32}/[0-9a-f]{32}\.png$`).MatchString(strings.TrimPrefix(ticket.Path, v.base)) {
		t.Fatal("unexpected slot or token format")
	}
	for path, mode := range map[string]os.FileMode{ticket.Path: 0600, filepath.Dir(ticket.Path): 0700} {
		if info, err := os.Lstat(path); err != nil || info.Mode().Perm() != mode || info.Mode()&os.ModeSymlink != 0 {
			t.Fatal("slot not private")
		}
	}
	viewRequest(t, v, "reserve", portrait, 409)
	viewRequest(t, v, "claim", `{"token":"`+strings.Repeat("0", 64)+`"}`, 409)
	request := `{"token":"` + ticket.Token + `"}`
	page := image.NewRGBA(image.Rect(0, 0, viewWidth, viewHeight))
	draw.Draw(page, page.Bounds(), image.White, image.Point{}, draw.Src)
	draw.Draw(page, image.Rect(0, 0, 50, 50), image.Black, image.Point{}, draw.Src)
	if err := os.WriteFile(ticket.Path, append(encodedPNG(t, page), "private metadata"...), 0600); err != nil {
		t.Fatal(err)
	}
	var reply struct{ PageImage json.RawMessage }
	if json.Unmarshal(viewRequest(t, v, "claim", request, 200), &reply) != nil {
		t.Fatal("bad claim response")
	}
	if _, err := os.Lstat(ticket.Path); !os.IsNotExist(err) {
		t.Fatal("slot persisted past claim")
	}
	viewRequest(t, v, "claim", request, 409)
	data, err := pagePNG(reply.PageImage) // must pass the usual /v1/chat validation
	if err != nil || bytes.Contains(data, []byte("private metadata")) {
		t.Fatal("invalid page preview")
	}
	got, err := png.Decode(bytes.NewReader(data))
	if err != nil || got.Bounds() != image.Rect(0, 0, 507, 1536) {
		t.Fatal("wrong preview shape")
	}
	checkPixel(t, got, 5, 5, 0)
	checkPixel(t, got, 506, 1535, 0xffff)
}

func TestViewRefusesUntrustedInput(t *testing.T) {
	v := fixtureViews(t)
	for _, bad := range []string{
		`{}`, `{"right":618,"bottom":1872}`, `{"path":"/tmp/unknown"}`,
		strings.Replace(portrait, "618", "619", 1), strings.Replace(portrait, "1872", "2160", 1),
		strings.Replace(portrait, `"top":0`, `"top":null`, 1), portrait + `{}`, strings.Repeat(" ", 513) + portrait,
	} {
		viewRequest(t, v, "reserve", bad, 400)
	}
	viewRequest(t, v, "claim", `{"path":"/tmp/unknown"}`, 400)
	viewRequest(t, v, "claim?token=bad", `{}`, 400)
	if v.dir != "" {
		t.Fatal("invalid requests created a directory")
	}
	for _, data := range [][]byte{
		[]byte("not an image"), encodedPNG(t, image.NewGray(image.Rect(0, 0, 1404, 1872))),
		make([]byte, maxPageBytes+1), encodedPNG(t, image.NewRGBA(image.Rect(0, 0, viewWidth, viewHeight))),
	} {
		s := v.reserve()
		if err := os.WriteFile(s.file.Name(), data, 0600); err != nil {
			t.Fatal(err)
		}
		if v.consume(s.token, true) != "" {
			t.Fatal("accepted an invalid screenshot")
		}
	}
	s := v.reserve()
	outside := filepath.Join(v.base, "unrelated")
	if err := os.WriteFile(outside, []byte("unrelated"), 0600); err != nil {
		t.Fatal(err)
	}
	if os.Remove(s.file.Name()) != nil || os.Symlink(outside, s.file.Name()) != nil || v.consume(s.token, true) != "" {
		t.Fatal("slot replacement not rejected")
	}
	v.close()
	if data, err := os.ReadFile(outside); err != nil || string(data) != "unrelated" {
		t.Fatal("touched unrelated data")
	}
}

func TestViewCancelExpiryAndLateWrite(t *testing.T) {
	v := fixtureViews(t)
	waitFor := func(ok func() bool) {
		t.Helper()
		deadline := time.Now().Add(3 * time.Second)
		for !ok() {
			if time.Now().After(deadline) {
				t.Fatal("slot cleanup timed out")
			}
			time.Sleep(time.Millisecond)
		}
	}
	v.ttl = 30 * time.Millisecond
	for _, discard := range []bool{true, false} {
		s := v.reserve()
		path := s.file.Name()
		if discard {
			viewRequest(t, v, "discard", `{"token":"`+s.token+`"}`, 200)
		}
		absent := func() bool { _, err := os.Lstat(path); return os.IsNotExist(err) }
		waitFor(absent)
		if err := os.WriteFile(path, []byte("late plugin output"), 0600); err != nil {
			t.Fatal(err)
		}
		waitFor(absent)
	}
	v.ttl = viewTTL
	s := v.reserve()
	v.watch.Close()
	waitFor(func() bool { return !v.available() })
	if _, err := os.Lstat(s.file.Name()); !os.IsNotExist(err) || v.reserve() != nil {
		t.Fatal("watcher loss must clean up and disable capture")
	}
}

func TestViewShutdownAndAccess(t *testing.T) {
	v := fixtureViews(t)
	b := &bridge{demo: true, views: v}
	var logs bytes.Buffer
	defer log.SetOutput(log.Writer())
	log.SetOutput(&logs)
	for _, tc := range []struct {
		method, path, origin string
		status               int
	}{
		{"GET", "/health", "", 200},
		{"GET", "/v1/view/claim", "", 405},
		{"POST", "/v1/view/reserve", "https://example.invalid", 403},
		{"POST", "/v1/view/discard", "null", 403},
	} {
		r := httptest.NewRequest(tc.method, "http://"+listenAddr+tc.path, strings.NewReader(portrait))
		r.Header.Set("Content-Type", "application/json")
		if tc.origin != "" {
			r.Header.Set("Origin", tc.origin)
		}
		w := httptest.NewRecorder()
		b.ServeHTTP(w, r)
		if w.Code != tc.status || (tc.path == "/health" && !strings.Contains(w.Body.String(), `"rmShot":true`)) {
			t.Fatal("unexpected capture access")
		}
	}
	if v.dir != "" {
		t.Fatal("a health check or rejected request created a slot")
	}
	s := v.reserve()
	if err := os.WriteFile(s.file.Name(), []byte("synthetic pending output"), 0600); err != nil {
		t.Fatal(err)
	}
	other := filepath.Join(v.dir, strings.Repeat("a", 32)+".png")
	if err := os.WriteFile(other, []byte("unrelated"), 0600); err != nil {
		t.Fatal(err)
	}
	v.close()
	if _, err := os.Lstat(s.file.Name()); !os.IsNotExist(err) || v.available() || !v.owned() || logs.Len() > 0 {
		t.Fatal("shutdown left output, exposed the directory, logged details or allowed reuse")
	}
	if data, err := os.ReadFile(other); err != nil || string(data) != "unrelated" {
		t.Fatal("shutdown touched unrelated files")
	}
}

func TestViewRuntimeProof(t *testing.T) {
	const osRelease = "ID=codex\nIMG_VERSION=\"3.27.1.0\"\n"
	if !verifiedTablet("reMarkable Ferrari\n", osRelease) || verifiedTablet("reMarkable Chiappa", osRelease) ||
		verifiedTablet("reMarkable Ferrari", strings.Replace(osRelease, "3.27.1.0", "3.27.1.00", 1)) {
		t.Fatal("incorrect model/firmware gate")
	}
	dir := t.TempDir()
	pins := make(map[string]string)
	var maps strings.Builder
	for _, name := range []string{"rm-shot.so", "framebuffer-spy.so", "xovi-message-broker.so"} {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte(name), 0600); err != nil {
			t.Fatal(err)
		}
		pins[name] = fmt.Sprintf("%x", sha256.Sum256([]byte(name)))
		info, _ := os.Stat(path)
		stat := info.Sys().(*syscall.Stat_t)
		d := uint64(stat.Dev)
		fmt.Fprintf(&maps, "a-b r-xp 0000 %02x:%02x %d %s\n", (d>>8)&0xfff|(d>>32)&0xfffff000, d&0xff|(d>>12)&0xffffff00, stat.Ino, path)
	}
	loaded := maps.String()
	if !verifiedPlugins(strings.NewReader(loaded), dir, pins) {
		t.Fatal("matching mapped fixture rejected")
	}
	for _, bad := range []string{"", loaded + loaded, strings.Replace(loaded, "r-xp", "r--p", 1),
		strings.Replace(loaded, ".so", ".so (deleted)", 1), strings.Replace(loaded, "0000 ", "0000 1", 1)} {
		if verifiedPlugins(strings.NewReader(bad), dir, pins) {
			t.Fatal("stale, missing, or ambiguous executable accepted")
		}
	}
	pins["rm-shot.so"] = "different-version"
	if verifiedPlugins(strings.NewReader(loaded), dir, pins) {
		t.Fatal("wrong plugin version accepted")
	}
}
