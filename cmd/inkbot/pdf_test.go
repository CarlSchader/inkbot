package main

import (
	"bytes"
	"compress/zlib"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"image/png"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"unicode/utf8"
)

// A self-contained fixture: compressed text over a red/blue page, a green
// image-only scan and the first page again with an intrinsic 90° rotation.
func syntheticPDF(t *testing.T) *os.File {
	t.Helper()
	var doc, compressed bytes.Buffer
	z := zlib.NewWriter(&compressed)
	_, _ = z.Write([]byte(`1 0 0 rg 0 400 600 400 re f 0 0 1 rg 0 0 600 400 re f 0 g
BT /F1 18 Tf 50 690 Td (UPPER R\351sum\351) Tj 310 0 Td (OFFSCREEN) Tj -310 -550 Td (LOWER) Tj ET`))
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	data := compressed.String()
	page := "/Type /Page /Parent 2 0 R /MediaBox [0 0 600 800]"
	text := page + " /Resources << /Font << /F1 6 0 R >> >> /Contents 7 0 R"
	objects := []string{
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Count 3 /Kids [3 0 R 4 0 R 5 0 R] >>",
		"<< " + text + " >>",
		"<< " + page + " /Resources << /XObject << /scan 9 0 R >> >> /Contents 8 0 R >>",
		"<< " + text + " /Rotate 90 >>",
		"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
		fmt.Sprintf("<< /Filter /FlateDecode /Length %d >>\nstream\n%s\nendstream", len(data), data),
		"<< /Length 31 >>\nstream\nq 600 0 0 800 0 0 cm /scan Do Q\nendstream",
		"<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length 3 >>\nstream\n\x00\xff\x00\nendstream",
	}
	doc.WriteString("%PDF-1.4\n")
	var offsets []int
	for i, entry := range objects {
		offsets = append(offsets, doc.Len())
		fmt.Fprintf(&doc, "%d 0 obj\n%s\nendobj\n", i+1, entry)
	}
	xref := doc.Len()
	fmt.Fprintf(&doc, "xref\n0 %d\n0000000000 65535 f \n", len(objects)+1)
	for _, offset := range offsets {
		fmt.Fprintf(&doc, "%010d 00000 n \n", offset)
	}
	fmt.Fprintf(&doc, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(objects)+1, xref)
	path := filepath.Join(t.TempDir(), "private-fixture.pdf")
	if err := os.WriteFile(path, doc.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { f.Close() })
	// Success must not depend on reopening the filename.
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	return f
}

func TestPDFium(t *testing.T) {
	helper := os.Getenv("INKBOT_TEST_PDF_HELPER")
	if helper == "" {
		t.Skip("real PDFium runs under nix flake check on Linux")
	}
	ctx := context.Background()
	f := syntheticPDF(t)
	book, err := openPDFWithHelper(ctx, f, helper)
	if err != nil {
		t.Fatal(err)
	}
	if book.pageCount() != 3 {
		t.Fatal("wrong page count")
	}
	s, img, err := book.readPage(ctx, 1, false)
	if err != nil || img != nil || !strings.Contains(s, "UPPER Résumé") || !strings.Contains(s, "OFFSCREEN") || !strings.HasSuffix(s, "LOWER") {
		t.Fatalf("full text: %q, image bytes=%d, err=%v", s, len(img), err)
	}
	for _, test := range []struct {
		n     int
		focus *pdfRegion
		want  string
		color int
	}{
		{1, &pdfRegion{0, 0, 0.44, 0.5}, "UPPER Résumé", 0},
		{1, &pdfRegion{0, 0.5, 1, 1}, "LOWER", 2},
		{2, nil, "", 1},
		{3, &pdfRegion{0, 0, 0.5, 1}, "LOWER", 2},
	} {
		s, img, err := book.readRegion(ctx, test.n, true, test.focus)
		if err != nil || s != test.want {
			t.Fatalf("page %d: %q %v", test.n, s, err)
		}
		pic, err := png.Decode(bytes.NewReader(img))
		if err != nil {
			t.Fatal(err)
		}
		w, h := pic.Bounds().Dx(), pic.Bounds().Dy()
		r, g, b, _ := pic.At(w/2, h/2).RGBA()
		if w > 1536 || h > 1536 || w*h > pdfPixels || [3]uint32{r, g, b}[test.color] < 50000 {
			t.Fatalf("page %d: unexpected crop %dx%d center %d %d %d", test.n, w, h, r, g, b)
		}
	}
	if off, err := f.Seek(0, 1); err != nil || off != 0 {
		t.Fatal("helper changed file offset")
	}
	if _, _, err := book.readPage(ctx, 4, true); err == nil {
		t.Fatal("accepted page beyond end")
	}
}

func TestPDFIsolationAndLimits(t *testing.T) {
	f := syntheticPDF(t)
	helper := filepath.Join(t.TempDir(), "inkbot-pdf")
	ctx := context.Background()
	if _, err := openPDFWithHelper(ctx, f, helper); !errors.Is(err, errPDFUnavailable) {
		t.Fatal("absent helper did not fail safely")
	}
	t.Setenv("INKBOT_TEST_PRIVATE", "not-for-child")
	if err := os.WriteFile(helper, []byte(`#!/bin/sh
set -eu
[ -z "${INKBOT_TEST_PRIVATE+x}" ] && [ "$#" -eq 0 ] || exit 3
IFS= read -r header <&3
[ "$header" = '%PDF-1.4' ] || exit 3
printf '\001\000\000\000\000\000\000\000\000\000\000\000\000\000\000\000'
`), 0700); err != nil {
		t.Fatal(err)
	}
	book, err := openPDFWithHelper(ctx, f, helper)
	if err != nil || book.pages != 1 {
		t.Fatal("expected only an open descriptor, no names or inherited values", err)
	}
	c, cancel := context.WithCancel(ctx)
	cancel()
	if _, _, err := book.readPage(c, 1, false); !errors.Is(err, context.Canceled) {
		t.Fatal("ignored cancellation")
	}
	for _, r := range []*pdfRegion{{-0.01, 0, 1, 1}, {0, 0, 1, 0}, {0, 0, math.NaN(), 1}} {
		if _, _, err := book.readRegion(ctx, 1, true, r); !errors.Is(err, errPDFInvalid) {
			t.Fatal("invalid region accepted")
		}
	}
	if err := os.WriteFile(helper, []byte("#!/bin/sh\nprintf '0123456789abcdefEXTRA'\n"), 0700); err != nil {
		t.Fatal(err)
	}
	if _, err := openPDFWithHelper(ctx, f, helper); err == nil {
		t.Fatal("oversized metadata accepted")
	}
	if err := os.Symlink(helper, helper+".link"); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(helper, 0777); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{helper + ".link", helper} {
		if _, err := openPDFWithHelper(ctx, f, path); !errors.Is(err, errPDFUnavailable) {
			t.Fatal("accepted unsafe helper")
		}
	}
}

func TestPDFDecode(t *testing.T) {
	book := &pdfBook{pages: 2}
	data := make([]byte, pdfHeader+pdfChars*4)
	put := binary.LittleEndian.PutUint32
	put(data, 2)
	put(data[4:], pdfChars)
	for i := pdfHeader; i < len(data); i += 4 {
		put(data[i:], '手')
	}
	s, img, err := book.decode(data, false)
	if err != nil || !utf8.ValidString(s) || len(s) > 64<<10 || !strings.HasSuffix(s, "[truncated]") || img != nil {
		t.Fatal("invalid truncation")
	}
	for _, bad := range [][]byte{nil, data[:13], data[:len(data)-1], append(data, 1)} {
		if _, _, err := book.decode(bad, false); err == nil {
			t.Fatal("malformed response accepted")
		}
	}
	put(data[4:], 0)
	put(data[8:], 1)
	put(data[12:], 1)
	if _, _, err := book.decode(data[:20], false); err == nil {
		t.Fatal("unrequested image accepted")
	}
	put(data[8:], math.MaxUint32)
	if _, _, err := book.decode(data[:20], true); err == nil {
		t.Fatal("impossible dimensions accepted")
	}
}
