package main

import (
	"bytes"
	"context"
	"errors"
	"image/png"
	"math"
	"strings"
	"testing"
)

func selectionPaper(w, h uint32) []byte {
	return v6Block(13, 1, v6Sub(1, v6ID(1, 2), v6ID(2, -11)),
		v6Sub(5, v6Word(w), v6Word(h)), v6Sub(6, []byte("PRIVATE metadata")))
}

func selectionBox(x, y, width, height float64) *viewport {
	return &viewport{X: &x, Y: &y, Width: width, Height: height}
}

func TestSceneSelectionGeometryAndPrivacy(t *testing.T) {
	ctx := context.Background()
	region := &pdfRegion{Left: 0.25, Top: 0.25, Right: 0.75, Bottom: 0.75}
	for _, size := range [][2]uint32{{1404, 1872}, {1620, 2160}} {
		w, h := size[0], size[1]
		paper := selectionPaper(w, h)
		box := selectionBox(-float64(w)/4, float64(h)/4, float64(w)/2, float64(h)/2)
		center := float32(h) / 2
		valid := v6Join(paper, v6Node(-1, 1), v6Group(-1, -11, -13, 1),
			v6Line(2, -11, 70, 15, 0, 0, center))
		cropped, err := readSceneSelection(ctx, v6File(t, valid), box, region)
		if err != nil || len(cropped) > 512<<10 {
			t.Fatalf("%dx%d: no bounded crop: %v", w, h, err)
		}
		img, err := png.Decode(bytes.NewReader(cropped))
		if err != nil {
			t.Fatal(err)
		}
		x, y := img.Bounds().Dx(), img.Bounds().Dy()
		if x < 1000 || y != maxSceneSide || math.Abs(float64(x)/float64(y)-0.75) > 0.001 {
			t.Fatalf("selection size followed ink instead of view: %dx%d", x, y)
		}
		if red, _, _, _ := img.At(x/2, y/2).RGBA(); red != 0 {
			t.Fatal("unanchored dot not centered in selected area")
		}
		// None of these may affect even the dimensions or scale of the PNG.
		private := v6Join(v6Text(v6Item(16, 0, 0, 0, "PRIVATE typed note")),
			v6Line(1, -11, 71, 15, 0, -4000, -1000, 4000, -1000),
			v6Line(2, -11, 72, 15, 0, 0, 8000),
			v6Group(-1, -20, -21, 0), v6Line(2, -20, 73, 15, 0, 100, center),
			v6Line(2, -30, 74, 15, 0, 150, center),
			v6Line(2, -11, 75, 15, 0, 200, center), v6Object(8, 1, -11, 75, 1, nil))
		mixed, err := readSceneSelection(ctx, v6File(t, valid, private), box, region)
		if err != nil || !bytes.Equal(cropped, mixed) {
			t.Fatalf("unselected content changed crop: %v", err)
		}
	}
}

func TestSceneSelectionClipsWithoutJoining(t *testing.T) {
	ctx := context.Background()
	// The selected bounds in scene coordinates are [-50,50] by [100,180].
	box := selectionBox(-50, 100, 100, 80)
	region := &pdfRegion{Left: 652.0 / 1404, Top: 100.0 / 1872, Right: 752.0 / 1404, Bottom: 180.0 / 1872}
	crop := func(lines ...[]byte) []byte {
		t.Helper()
		data, err := readSceneSelection(ctx, v6File(t, selectionPaper(1404, 1872), v6Join(lines...)), box, region)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	// Exit right and re-enter from the top. Another line crosses the whole
	// selection with both samples outside. Near-misses must not round in.
	actual := crop(v6Line(2, -1, 70, 15, 0, -35, 160, 80, 160, 80, 70, -35, 70, -35, 130),
		v6Line(1, -1, 71, 15, 0, 250, 140, -250, 140),
		v6Line(2, -1, 72, 15, 0, 50.125, 100, 50.125, 180),
		v6Line(2, -1, 73, 15, 0, 0, 99.875),
		v6Line(2, -1, 74, 15, 0, -100, 100, 100, 180))
	expected := crop(v6Line(2, -1, 70, 15, 0, -35, 160, 50, 160),
		v6Line(2, -1, 71, 15, 0, -35, 100, -35, 130),
		v6Line(1, -1, 72, 15, 0, 50, 140, -50, 140),
		v6Line(2, -1, 73, 15, 0, -50, 120, 50, 160))
	if !bytes.Equal(actual, expected) {
		t.Fatal("crop differed from explicitly clipped independent segments")
	}
	img, err := png.Decode(bytes.NewReader(actual))
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range [][2]int{{30, 0}, {200, 120}, {0, 80}, {200, 80}} {
		if r, _, _, _ := img.At(p[0], p[1]).RGBA(); r != 0 {
			t.Fatalf("missing clipped ink at %v", p)
		}
	}
	for _, p := range [][2]int{{115, 60}, {200, 60}, {100, 0}, {30, 100}} {
		if r, _, _, _ := img.At(p[0], p[1]).RGBA(); r != 0xffff {
			t.Fatalf("spurious connector or clipped-out stroke at %v", p)
		}
	}
}

func TestSceneSelectionNeverWidensForRounding(t *testing.T) {
	ctx := context.Background()
	// The normalized left edge maps to zero. The actual selected left edge
	// is slightly positive; even within the tolerance it must win.
	r := &pdfRegion{Left: .5, Top: .25, Right: .75, Bottom: .5}
	box := selectionBox(.005, 468, 350.995, 468)
	paper := selectionPaper(1404, 1872)
	for _, x := range []float32{0, 1} {
		f := v6File(t, paper, v6Line(2, -1, 50, 15, 0, x, 600))
		img, err := readSceneSelection(ctx, f, box, r)
		if x == 0 && (err == nil || img != nil) || x == 1 && (err != nil || len(img) == 0) {
			t.Fatal("selection changed to accommodate rounding")
		}
	}
}

func TestSceneSelectionRefusesAmbiguity(t *testing.T) {
	ctx := context.Background()
	paper := selectionPaper(1404, 1872)
	box := selectionBox(-351, 468, 702, 936)
	r := &pdfRegion{Left: .25, Top: .25, Right: .75, Bottom: .75}
	line := v6Line(2, -1, 50, 15, 0, 0, 936)
	file := v6File(t, paper, line)
	for _, bad := range []*viewport{nil, {}, selectionBox(-351, 468, 0, 936), selectionBox(-351, 468, 702, -936),
		selectionBox(-350, 468, 702, 936), selectionBox(-351, 468, 701, 936), selectionBox(-351, 468, 702, 935),
		selectionBox(math.NaN(), 468, 702, 936), selectionBox(-351, 468, 702, math.Inf(1))} {
		if img, err := readSceneSelection(ctx, file, bad, r); err == nil || img != nil {
			t.Fatal("invalid or mismatched scene viewport accepted")
		}
	}
	for _, bad := range []*pdfRegion{nil, {}, {Left: .25, Top: .24, Right: .75, Bottom: .75},
		{Left: -1, Top: .25, Right: .75, Bottom: .75}, {Left: .25, Top: .25, Right: math.NaN(), Bottom: .75}} {
		if img, err := readSceneSelection(ctx, file, box, bad); err == nil || img != nil {
			t.Fatal("invalid or mismatched page-relative selection accepted")
		}
	}
	anchored := v6Block(2, 2, v6Node(-1, 1)[8:], v6Sub(7, v6ID(1, 5), v6ID(2, 0)),
		v6Sub(8, v6ID(1, 6), []byte{0x21, 1}), v6Sub(9, v6ID(1, 7), []byte{0x24, 0, 0, 0, 0}),
		v6Sub(10, v6ID(1, 8), []byte{0x24}, v6Word(math.Float32bits(10))))
	for name, data := range map[string][]byte{
		"missing SceneInfo": line,
		"missing paper":     v6Join(v6Block(13, 1, v6Sub(1)), line),
		"short paper":       v6Join(v6Block(13, 1, v6Sub(1), v6Sub(5, v6Word(1404))), line),
		"duplicate info":    v6Join(paper, paper, line),
		"wrong paper":       v6Join(selectionPaper(1620, 2160), line),
		"empty paper":       v6Join(selectionPaper(0, 1872), line),
		"typed only":        v6Join(paper, v6Text(v6Item(16, 0, 0, 0, "PRIVATE"))),
		"outside only":      v6Join(paper, v6Line(2, -1, 51, 15, 0, -600, 400, -600, 1800)),
		"anchor":            v6Join(paper, anchored, line),
		"unknown placement": v6Join(paper, v6Block(2, 2, v6Node(-1, 1)[8:], v6Sub(6)), line),
		"hidden root":       v6Join(paper, v6Node(-1, 0), line),
		"deleted":           v6Join(paper, line, v6Object(8, 1, -1, 50, 1, nil)),
		"eraser":            v6Join(paper, line, v6Line(2, -1, 51, 6, 0, 20, 500)),
		"NaN":               v6Join(paper, line, v6Line(2, -1, 51, 15, 0, float32(math.NaN()), 0)),
	} {
		t.Run(name, func(t *testing.T) {
			img, err := readSceneSelection(ctx, v6File(t, data), box, r)
			if err == nil || img != nil || strings.Contains(err.Error(), "PRIVATE") {
				t.Fatal("ambiguous scene returned data")
			}
		})
	}
	canceled, cancel := context.WithCancel(ctx)
	cancel()
	if img, err := readSceneSelection(canceled, file, box, r); !errors.Is(err, context.Canceled) || img != nil {
		t.Fatal("cancellation ignored")
	}
	var zigzag []float32
	for range 300 {
		zigzag = append(zigzag, -500, 936, 500, 936)
	}
	large := v6File(t, paper, v6Line(2, -1, 52, 15, 0, zigzag...))
	if img, err := readSceneSelection(ctx, large, box, r); !errors.Is(err, errSceneLimit) || img != nil {
		t.Fatal("drawing work limit ignored")
	}
}
