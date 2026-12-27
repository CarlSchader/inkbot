package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"image"
	"image/png"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unicode/utf8"
)

// Coordinates are fractions of the displayed PDF page, from its top left.
type pdfRegion struct {
	Left   float64 `json:"left"`
	Top    float64 `json:"top"`
	Right  float64 `json:"right"`
	Bottom float64 `json:"bottom"`
}

type pdfBook struct {
	file   *os.File // caller-owned, read via pread; never reopened by name
	helper string
	pages  int
}

var (
	errPDFUnavailable = errors.New("PDF reading unavailable: this device needs the InkBot helper and compatible system PDFium.")
	errPDFInvalid     = errors.New("This PDF or page is unavailable, protected, malformed or exceeds the reading limits.")
)

const (
	pdfHeader = 16
	pdfChars  = 65536
	pdfPixels = 1200000
	pdfScale  = 1000000
)

func openPDF(ctx context.Context, f *os.File) (*pdfBook, error) {
	exe, err := os.Executable()
	if err != nil {
		return nil, errPDFUnavailable
	}
	return openPDFWithHelper(ctx, f, filepath.Join(filepath.Dir(exe), "inkbot-pdf"))
}

func openPDFWithHelper(ctx context.Context, f *os.File, helper string) (*pdfBook, error) {
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > 256<<20 {
		return nil, errPDFInvalid
	}
	book := &pdfBook{file: f, helper: helper}
	data, err := book.run(ctx, pdfHeader)
	if err != nil {
		return nil, err
	}
	book.pages = int(binary.LittleEndian.Uint32(data))
	if book.pages <= 0 || book.pages > 1000000 || !bytes.Equal(data[4:], make([]byte, 12)) {
		return nil, errPDFInvalid
	}
	return book, nil
}

func (b *pdfBook) pageCount() int { return b.pages }

func (b *pdfBook) readPage(ctx context.Context, n int, render bool) (string, []byte, error) {
	return b.readRegion(ctx, n, render, nil)
}

func (b *pdfBook) readRegion(ctx context.Context, n int, render bool, focus *pdfRegion) (string, []byte, error) {
	if n < 1 || n > b.pages {
		return "", nil, errPDFInvalid
	}
	if focus == nil {
		focus = &pdfRegion{Right: 1, Bottom: 1}
	}
	if !(0 <= focus.Left && focus.Left < focus.Right && focus.Right <= 1 &&
		0 <= focus.Top && focus.Top < focus.Bottom && focus.Bottom <= 1) {
		return "", nil, errPDFInvalid
	}
	limit := pdfHeader + 4*pdfChars
	imageFlag := "0"
	if render {
		limit += 4 * pdfPixels
		imageFlag = "1"
	}
	data, err := b.run(ctx, limit, strconv.Itoa(n), imageFlag,
		strconv.Itoa(int(math.Ceil(focus.Left*pdfScale))), strconv.Itoa(int(math.Ceil(focus.Top*pdfScale))),
		strconv.Itoa(int(math.Floor(focus.Right*pdfScale))), strconv.Itoa(int(math.Floor(focus.Bottom*pdfScale))))
	if err != nil {
		return "", nil, err
	}
	return b.decode(data, render)
}

// Consume only a bounded response, even if a broken helper reports success.
type pdfOutput struct {
	buf   bytes.Buffer
	limit int
}

func (w *pdfOutput) Write(p []byte) (int, error) {
	if len(p) > w.limit-w.buf.Len() {
		return 0, errPDFInvalid
	}
	return w.buf.Write(p)
}

func (b *pdfBook) run(ctx context.Context, limit int, args ...string) ([]byte, error) {
	// Launch only the installed sibling, never a symlink or a writable
	// replacement. On tablets the helper runs its privilege drop as root.
	info, err := os.Lstat(b.helper)
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0022 != 0 ||
		(os.Geteuid() == 0 && info.Sys().(*syscall.Stat_t).Uid != 0) {
		return nil, errPDFUnavailable
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	out := pdfOutput{limit: limit}
	cmd := exec.CommandContext(ctx, b.helper, args...)
	cmd.ExtraFiles = []*os.File{b.file}
	cmd.Dir = "/"
	cmd.Env = []string{"LC_ALL=C"}
	cmd.Stdout = &out
	cmd.WaitDelay = 250 * time.Millisecond
	err = cmd.Run()
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	if err != nil {
		var exit *exec.ExitError
		if !errors.As(err, &exit) || exit.ExitCode() == 3 {
			return nil, errPDFUnavailable
		}
		return nil, errPDFInvalid
	}
	if out.buf.Len() < pdfHeader {
		return nil, errPDFInvalid
	}
	return out.buf.Bytes(), nil
}

func (b *pdfBook) decode(data []byte, render bool) (string, []byte, error) {
	// cmd/inkbot-pdf writes 4 little-endian words, UTF-32LE, optional BGRx.
	if len(data) < pdfHeader {
		return "", nil, errPDFInvalid
	}
	u32 := binary.LittleEndian.Uint32
	pages, n, w, h := u32(data), u32(data[4:]), u32(data[8:]), u32(data[12:])
	data = data[pdfHeader:]
	if pages != uint32(b.pages) || n > pdfChars || w > 1536 || h > 1536 || w*h > pdfPixels ||
		(w > 0) != render || (h > 0) != render || len(data) != int(4*(n+w*h)) {
		return "", nil, errPDFInvalid
	}
	var text strings.Builder
	for i := uint32(0); i < n; i++ {
		r := rune(u32(data))
		data = data[4:]
		if utf8.ValidRune(r) && (r >= ' ' || r == '\r' || r == '\n' || r == '\t') {
			text.WriteRune(r)
		}
	}
	s := strings.TrimSpace(strings.ReplaceAll(text.String(), "\r\n", "\n"))
	if len(s) > 64<<10 {
		const marker = "\n[truncated]"
		end := (64 << 10) - len(marker)
		for !utf8.RuneStart(s[end]) {
			end--
		}
		s = s[:end] + marker
	}
	if !render {
		return s, nil, nil
	}
	for i := 0; i < len(data); i += 4 {
		data[i], data[i+2], data[i+3] = data[i+2], data[i], 255
	}
	img := image.RGBA{Pix: data, Stride: int(4 * w), Rect: image.Rect(0, 0, int(w), int(h))}
	var buf bytes.Buffer
	enc := png.Encoder{CompressionLevel: png.BestSpeed}
	if enc.Encode(&buf, &img) != nil || buf.Len() > 4<<20 {
		return "", nil, errPDFInvalid
	}
	return s, buf.Bytes(), nil
}
