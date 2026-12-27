package main

import (
	"bytes"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"io"
	"mime"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"
)

// Only the exposed 1:1 portrait rectangle verified on this firmware. The
// foreground and live transform must be checked separately by the QML caller.
const (
	viewWidth  = 618
	viewHeight = 1872
	viewTTL    = 10 * time.Second
)

type viewServer struct {
	base  string
	probe func() string
	ttl   time.Duration

	mu      sync.Mutex
	dir     string
	owner   os.FileInfo
	watch   *os.File
	pending *viewSlot
	late    map[string]time.Time
	closed  bool
}

type viewSlot struct {
	proc, token string
	file        *os.File
	expires     time.Time
	timer       *time.Timer
}

func (v *viewServer) available() bool {
	if v == nil {
		return false
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	return !v.closed && (v.dir == "" || v.owned()) && v.probe() != ""
}

// Called only after the standard local-client checks. No route starts a
// capture. The broker only sees a random filename, never the claim token.
func (v *viewServer) serve(w http.ResponseWriter, r *http.Request) {
	if v == nil {
		fail(w, 404, "Page capture unavailable.")
		return
	}
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", "POST")
		fail(w, 405, "Use POST.")
		return
	}
	media, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || media != "application/json" {
		fail(w, 415, "Send application/json.")
		return
	}
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 512))
	dec.DisallowUnknownFields()
	decode := func(dst any) bool {
		return r.URL.RawQuery == "" && dec.Decode(dst) == nil && dec.Decode(new(any)) == io.EOF
	}
	if r.URL.Path == "/v1/view/reserve" {
		var rect struct {
			Left, Top     *int
			Right, Bottom int
		}
		if !decode(&rect) || rect.Left == nil || rect.Top == nil || *rect.Left != 0 || *rect.Top != 0 || rect.Right != viewWidth || rect.Bottom != viewHeight {
			fail(w, 400, "Unsupported page layout.")
			return
		}
		if slot := v.reserve(); slot != nil {
			writeJSON(w, 200, map[string]string{"token": slot.token, "path": slot.file.Name()})
		} else {
			fail(w, 409, "Page capture unavailable or in progress.")
		}
		return
	}
	var req struct{ Token string }
	if !decode(&req) || len(req.Token) != 64 {
		fail(w, 400, "Invalid capture request.")
		return
	}
	switch r.URL.Path {
	case "/v1/view/discard":
		v.consume(req.Token, false)
		writeJSON(w, 200, map[string]bool{"ok": true})
	case "/v1/view/claim":
		uri := v.consume(req.Token, true)
		if uri == "" {
			fail(w, 409, "Capture failed or expired. Try again.")
			return
		}
		writeJSON(w, 200, map[string]string{"pageImage": uri})
	default:
		fail(w, 404, "Unknown endpoint.")
	}
}

func (v *viewServer) reserve() *viewSlot {
	v.mu.Lock()
	defer v.mu.Unlock()
	if v.closed || v.pending != nil {
		return nil
	}
	proc := v.probe()
	var nonce [64]byte
	if proc == "" {
		return nil
	}
	if _, err := rand.Read(nonce[:]); err != nil {
		return nil
	}
	if v.dir == "" && !v.initDir(hex.EncodeToString(nonce[:16])) {
		return nil
	}
	if !v.sweepLocked() || len(v.late) >= 32 {
		return nil
	}
	path := filepath.Join(v.dir, hex.EncodeToString(nonce[16:32])+".png")
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_RDONLY, 0600)
	if err != nil {
		return nil
	}
	slot := &viewSlot{proc: proc, token: hex.EncodeToString(nonce[32:]), file: f, expires: time.Now().Add(v.ttl)}
	v.pending = slot
	slot.timer = time.AfterFunc(v.ttl, func() { v.consume(slot.token, false) })
	return slot
}

// Only read the descriptor we created, not a path supplied by an HTTP client
// or broker. Unlink before decoding, including expired or rejected captures.
func (v *viewServer) consume(token string, claim bool) string {
	v.mu.Lock()
	defer v.mu.Unlock()
	slot := v.pending
	if slot == nil || subtle.ConstantTimeCompare([]byte(token), []byte(slot.token)) != 1 {
		return ""
	}
	return v.finishLocked(claim)
}

func (v *viewServer) finishLocked(claim bool) string {
	slot := v.pending
	v.pending = nil
	slot.timer.Stop()
	defer slot.file.Close()
	info, err := slot.file.Stat()
	path := slot.file.Name()
	current, pathErr := os.Lstat(path)
	if err != nil || pathErr != nil || !os.SameFile(info, current) || os.Remove(path) != nil {
		return ""
	}
	if info.Size() == 0 {
		// A queued writer may not have opened the file yet. Remember only
		// this canceled name, not the token or any image or document data.
		v.late[path] = time.Now().Add(time.Minute)
		return ""
	}
	stat := info.Sys().(*syscall.Stat_t)
	if !claim || !v.owned() || !time.Now().Before(slot.expires) || !info.Mode().IsRegular() || info.Mode().Perm() != 0600 ||
		stat.Uid != uint32(os.Geteuid()) || stat.Nlink != 1 || info.Size() > maxPageBytes || v.probe() != slot.proc {
		return ""
	}
	data, err := io.ReadAll(io.LimitReader(slot.file, maxPageBytes+1))
	if err != nil || int64(len(data)) != info.Size() {
		return ""
	}
	return viewPNG(data)
}

// rm-shot writes asynchronously, including after cancellation. Keep one
// private tmpfs directory and reap late files on close, without idle polling.
func (v *viewServer) initDir(suffix string) bool {
	dir := filepath.Join(v.base, "inkbot-view-"+suffix)
	if os.Mkdir(dir, 0700) != nil {
		return false
	}
	owner, err := os.Lstat(dir)
	if err != nil || !owner.IsDir() || owner.Mode().Perm() != 0700 {
		return false
	}
	fd, err := syscall.InotifyInit1(syscall.IN_CLOEXEC | syscall.IN_NONBLOCK)
	if err != nil {
		os.Remove(dir)
		return false
	}
	watch := os.NewFile(uintptr(fd), "inkbot-view-watch")
	if _, err = syscall.InotifyAddWatch(fd, dir, syscall.IN_CLOSE_WRITE|syscall.IN_DONT_FOLLOW|syscall.IN_ONLYDIR); err != nil {
		watch.Close()
		os.Remove(dir)
		return false
	}
	v.dir, v.owner, v.watch = dir, owner, watch
	v.late = make(map[string]time.Time)
	go v.reap(watch)
	return true
}

func (v *viewServer) owned() bool {
	info, err := os.Lstat(v.dir)
	return err == nil && info.IsDir() && info.Mode().Perm() == 0700 && os.SameFile(info, v.owner) &&
		info.Sys().(*syscall.Stat_t).Uid == uint32(os.Geteuid())
}

func (v *viewServer) reap(watch *os.File) {
	defer v.close() // fail closed if the watcher stops working
	var events [4096]byte
	for {
		if _, err := watch.Read(events[:]); err != nil {
			return
		}
		v.mu.Lock()
		ok := v.sweepLocked()
		v.mu.Unlock()
		if !ok {
			return
		}
	}
}

func (v *viewServer) sweepLocked() bool {
	if !v.owned() {
		return false
	}
	for path, deadline := range v.late {
		info, err := os.Lstat(path)
		if os.IsNotExist(err) {
			if time.Now().After(deadline) {
				delete(v.late, path)
			}
			continue
		}
		if err != nil || !info.Mode().IsRegular() || info.Sys().(*syscall.Stat_t).Uid != uint32(os.Geteuid()) || os.Remove(path) != nil {
			return false
		}
		delete(v.late, path)
	}
	return true
}

func (v *viewServer) close() {
	if v == nil {
		return
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	if v.closed {
		return
	}
	v.closed = true
	if v.pending != nil {
		v.finishLocked(false)
	}
	if v.watch != nil {
		v.watch.Close()
		// Keep the directory private until reboot. Removing it would allow
		// a late rm-shot thread to recreate the parent with mode 0755.
		v.sweepLocked()
	}
}

// The pinned plugin writes opaque RGB. Keep only the visible pixels and use
// area averaging when shrinking to preserve thin pen marks; strip all metadata.
func viewPNG(data []byte) string {
	cfg, err := png.DecodeConfig(bytes.NewReader(data))
	if err != nil || cfg.Width != viewWidth || cfg.Height != viewHeight || cfg.ColorModel != color.RGBAModel {
		return ""
	}
	decoded, err := png.Decode(bytes.NewReader(data))
	src, ok := decoded.(*image.RGBA)
	if err != nil || !ok || !src.Opaque() {
		return ""
	}
	const h = 1536
	const w = viewWidth * h / viewHeight
	dst := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			var r, g, b, n uint32
			for sy := y * viewHeight / h; sy < (y+1)*viewHeight/h; sy++ {
				for sx := x * viewWidth / w; sx < (x+1)*viewWidth/w; sx++ {
					p := src.RGBAAt(sx, sy)
					r, g, b, n = r+uint32(p.R), g+uint32(p.G), b+uint32(p.B), n+1
				}
			}
			dst.SetRGBA(x, y, color.RGBA{R: uint8(r / n), G: uint8(g / n), B: uint8(b / n), A: 255})
		}
	}
	var buf bytes.Buffer
	enc := png.Encoder{CompressionLevel: png.BestSpeed}
	if enc.Encode(&buf, dst) != nil || buf.Len() > maxPageBytes {
		return ""
	}
	return pagePrefix + base64.StdEncoding.EncodeToString(buf.Bytes())
}
