package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"image/png"
	"math"
	"os"
	"strings"
	"testing"
	"unicode/utf8"
)

// Synthetic wire fixtures. Negative IDs denote author 0 (root and layers),
// positive ones author 1. These helpers don't call the production decoder.
func v6Join(parts ...[]byte) []byte { return bytes.Join(parts, nil) }
func v6Word(v uint32) []byte        { return binary.LittleEndian.AppendUint32(nil, v) }
func v6Num(v int) []byte            { return binary.AppendUvarint(nil, uint64(v)) }
func v6ID(index byte, id int) []byte {
	author := byte(1)
	if id <= 0 {
		author, id = 0, -id
	}
	return append([]byte{index<<4 | 15, author}, v6Num(id)...)
}
func v6Sub(index byte, parts ...[]byte) []byte {
	data := v6Join(parts...)
	return v6Join(v6Num(int(index)<<4|12), v6Word(uint32(len(data))), data)
}
func v6Block(kind, version byte, parts ...[]byte) []byte {
	data := v6Join(parts...)
	minimum := byte(1)
	if kind == 5 {
		minimum = version
	} else if kind == 13 {
		minimum = 0
	}
	return v6Join(v6Word(uint32(len(data))), []byte{0, minimum, version, kind}, data)
}
func v6String(value string) []byte {
	return v6Join(v6Num(len(value)), []byte{1}, []byte(value))
}
func v6Item(id, left, right int, deleted uint32, value string) []byte {
	var data []byte
	if value != "" {
		data = v6Sub(6, v6String(value))
	} else if deleted == 0 {
		data = v6Sub(6, v6String(""), []byte{0x24, 1, 0, 0, 0}) // bold toggle
	}
	return v6Sub(0, v6ID(2, id), v6ID(3, left), v6ID(4, right), []byte{0x54}, v6Word(deleted), data)
}
func v6Text(runs ...[]byte) []byte {
	styles := v6Sub(2, v6Sub(1, []byte{1, 0, 0}, v6ID(1, 15), v6Sub(2, []byte{17, 1})))
	pos := binary.LittleEndian.AppendUint64(nil, math.Float64bits(-468))
	pos = binary.LittleEndian.AppendUint64(pos, math.Float64bits(234))
	return v6Block(7, 1, v6ID(1, 0), v6Sub(2, v6Sub(1, v6Sub(1, v6Num(len(runs)), v6Join(runs...))), styles),
		v6Sub(3, pos), []byte{0x44}, v6Word(math.Float32bits(936)))
}
func v6Node(id int, visible byte) []byte {
	return v6Block(2, 2, v6ID(1, id), v6Sub(2, v6ID(1, 4), v6Sub(2, v6String("PRIVATE layer"))),
		v6Sub(3, v6ID(1, 5), []byte{0x21, visible}))
}
func v6Object(kind, version byte, parent, id int, deleted uint32, data []byte) []byte {
	return v6Block(kind, version, v6ID(1, parent), v6ID(2, id), v6ID(3, 0), v6ID(4, 0),
		[]byte{0x54}, v6Word(deleted), data)
}
func v6Group(parent, id, link int, visible byte) []byte {
	return v6Join(v6Block(1, 1, v6ID(1, id), v6ID(2, 0), []byte{0x31, 1}, v6Sub(4, v6ID(1, parent))),
		v6Node(id, visible), v6Object(4, 1, parent, link, 0, v6Sub(6, []byte{2}, v6ID(2, id))))
}
func v6Line(version byte, parent, id int, pen, color uint32, xy ...float32) []byte {
	var points []byte
	for i := 0; i < len(xy); i += 2 {
		points = binary.LittleEndian.AppendUint32(points, math.Float32bits(xy[i]))
		points = binary.LittleEndian.AppendUint32(points, math.Float32bits(xy[i+1]))
		if version == 1 {
			points = append(points, make([]byte, 16)...)
		} else {
			points = append(points, 0, 0, 6, 0, 0, 128)
		}
	}
	return v6Object(5, version, parent, id, 0, v6Sub(6, []byte{3, 0x14}, v6Word(pen), []byte{0x24}, v6Word(color),
		[]byte{0x38}, binary.LittleEndian.AppendUint64(nil, math.Float64bits(1)), []byte{0x44, 0, 0, 0, 0}, v6Sub(5, points), v6ID(6, -1)))
}
func v6File(t *testing.T, parts ...[]byte) *os.File {
	t.Helper()
	f, err := os.CreateTemp(t.TempDir(), "notebook-*.rm")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { f.Close() })
	if _, err := f.Write(v6Join([]byte("reMarkable .lines file, version=6          "), v6Join(parts...))); err != nil {
		t.Fatal(err)
	}
	return f // offset deliberately left at EOF
}

func TestSceneTypedText(t *testing.T) {
	ctx := context.Background()
	// Unsorted runs: insert 'a' between implicit character IDs 16 and 17,
	// retain two deleted positions and an inline format as order constraints.
	text := v6Text(v6Item(22, 21, 0, 0, "\n東京 🌙"), v6Item(21, 20, 22, 0, ""),
		v6Item(16, 0, 19, 0, "Cfé"), v6Item(33, 16, 17, 0, "a"), v6Item(19, 18, 21, 2, "PRIVATE deleted"))
	unknown := v6Block(0x7e, 1, []byte("PRIVATE unsupported"))
	// Newer scenes have additional length-delimited metadata following
	// the paper size, including multi-byte tags. It is not readable text.
	info := v6Block(13, 1, v6Sub(1, v6ID(1, 2), v6ID(2, -11)),
		v6Sub(2, v6ID(1, 2), []byte{0x21, 1}), v6Sub(3, v6ID(1, 2), []byte{0x21, 1}),
		v6Sub(5, v6Word(1404), v6Word(1872)), v6Sub(6, []byte("PRIVATE metadata")),
		v6Sub(7, make([]byte, 16)), v6Sub(8, make([]byte, 24)), v6Sub(9, []byte{1, 2}))
	f := v6File(t, unknown, info, text, v6Node(-1, 1), v6Group(-1, -11, -13, 1))
	for _, render := range []bool{false, true} {
		got, image, err := readScene(ctx, f, render)
		if got != "Café\n東京 🌙" || image != nil || err != nil {
			t.Fatalf("render=%v text=%q image=%d err=%v", render, got, len(image), err)
		}
	}
	hide := v6Block(13, 1, v6Sub(1, v6ID(1, 2), v6ID(2, -11)),
		v6Sub(2, v6ID(1, 2), []byte{0x21, 1}), v6Sub(3, v6ID(1, 2), []byte{0x21, 0}))
	for _, hidden := range [][]byte{hide, v6Node(-1, 0)} {
		if got, img, err := readScene(ctx, v6File(t, text, hidden), true); got != "" || img != nil || err != nil {
			t.Fatalf("hidden text=%q image=%d err=%v", got, len(img), err)
		}
	}
	deleted := v6File(t, v6Text(v6Item(16, 0, 0, 50, "")), v6Object(8, 1, -1, 70, 1, nil))
	if got, img, err := readScene(ctx, deleted, true); err != nil || got != "" || img != nil {
		t.Fatalf("deleted-only scene: text=%q image=%d err=%v", got, len(img), err)
	}
	long := v6File(t, v6Text(v6Item(16, 0, 0, 0, strings.Repeat("界", 23000))))
	if got, _, err := readScene(ctx, long, false); err != nil || !utf8.ValidString(got) || len(got) > 65536 || !strings.HasSuffix(got, "\n[truncated]") {
		t.Fatalf("truncation: bytes=%d err=%v", len(got), err)
	}
}

func TestSceneConcurrentTextAndAnchoredGroup(t *testing.T) {
	// Authors 1 and 2 inserted into the same gap. Only the actual text
	// contributes characters, not formatting or tombstone positions.
	second := v6Sub(0, []byte{0x2f, 2, 55}, v6ID(3, 0), v6ID(4, 0), []byte{0x54, 0, 0, 0, 0}, v6Sub(6, v6String("β")))
	text := v6Text(v6Item(40, 0, 0, 0, "a"), second)
	node := v6Block(2, 2, v6Node(-11, 1)[8:], v6Sub(7, v6ID(1, 5), v6ID(2, 0)),
		v6Sub(8, v6ID(1, 6), []byte{0x21, 1}), v6Sub(9, v6ID(1, 7), []byte{0x24, 0, 0, 0, 0}),
		v6Sub(10, v6ID(1, 8), []byte{0x24}, v6Word(math.Float32bits(10))))
	f := v6File(t, text, v6Block(1, 1, v6ID(1, -11), v6ID(2, 0), []byte{0x31, 1}, v6Sub(4, v6ID(1, -1))), node,
		v6Object(4, 1, -1, -13, 0, v6Sub(6, []byte{2}, v6ID(2, -11))),
		v6Line(2, -11, 80, 15, 0, 0, 0), v6Line(2, -1, 81, 15, 0, 0, 0))
	got, img, err := readScene(context.Background(), f, true)
	if got != "βa" || err != nil {
		t.Fatalf("text=%q err=%v", got, err)
	}
	cfg, err := png.DecodeConfig(bytes.NewReader(img))
	if err != nil || cfg.Height < 250 || cfg.Width < 50 {
		t.Fatalf("missing anchored dot: %dx%d err=%v", cfg.Width, cfg.Height, err)
	}
}

func TestSceneVisibleHandwriting(t *testing.T) {
	ctx := context.Background()
	base := v6Join(v6Group(-1, -11, -13, 1), v6Text(v6Item(40, 0, 0, 0, "Annotation")), v6Node(-1, 1),
		v6Line(1, -11, 80, 15, 0, -500, 0, 500, 0), v6Line(2, -11, 82, 17, 6, 0, -100, 0, 100))
	extra := v6Join(v6Group(-1, -20, -21, 0), v6Group(-20, -22, -23, 1), // hidden ancestor
		v6Line(2, -22, 100, 15, 0, 9000, 1000), v6Line(2, -24, 101, 15, 0, -9000, -1000), // orphan
		v6Object(5, 2, -11, 102, 1, []byte("PRIVATE deleted")),
		v6Line(2, -11, 104, 15, 0, 10000, 1000), v6Object(8, 1, -11, 103, 2, nil), // later range tombstone
		v6Group(-1, -30, -31, 1), v6Line(1, -30, 120, 15, 0, -12000, 500), v6Object(8, 1, -1, -31, 1, nil))
	f := v6File(t, base, extra)
	if text, img, err := readScene(ctx, f, false); text != "Annotation" || img != nil || err != nil {
		t.Fatalf("text only: %q image=%d err=%v", text, len(img), err)
	}
	text, img, err := readScene(ctx, f, true)
	if err != nil || text != "Annotation" || len(img) == 0 || len(img) > 512<<10 {
		t.Fatalf("text=%q image=%d err=%v", text, len(img), err)
	}
	if _, clean, err := readScene(ctx, v6File(t, base), true); err != nil || !bytes.Equal(clean, img) {
		t.Fatalf("hidden, deleted or disconnected ink changed the image: %v", err)
	}
	p, err := png.Decode(bytes.NewReader(img))
	if err != nil {
		t.Fatal(err)
	}
	w, h := p.Bounds().Dx(), p.Bounds().Dy()
	if w != 1536 || h < 300 || h > 350 {
		t.Fatalf("cropped bounds %dx%d", w, h)
	}
	for _, xy := range [][2]int{{16, h / 2}, {w / 2, 16}, {w / 2, h / 2}} {
		if r, _, _, _ := p.At(xy[0], xy[1]).RGBA(); r != 0 {
			t.Fatalf("expected ink at %v", xy)
		}
	}
	if r, _, _, _ := p.At(20, 20).RGBA(); r != 0xffff {
		t.Fatal("unexpected ink")
	}
}

func TestSceneMalformedAndWorkLimits(t *testing.T) {
	ctx := context.Background()
	valid := v6Text(v6Item(16, 0, 0, 0, "PRIVATE"))
	for name, data := range map[string][]byte{
		"unknown only": v6Block(0x6b, 1, []byte("PRIVATE")), "truncated": valid[:len(valid)-1],
		"bad length": v6Join(valid, v6Word(math.MaxUint32), []byte{0, 1, 1, 7}),
		"bad varint": v6Block(7, 1, bytes.Repeat([]byte{0xff}, 30)), "duplicate root": v6Join(valid, valid),
		"non UTF8": v6Text(v6Item(10, 0, 0, 0, "\xff")), "excess tombstones": v6Text(v6Item(10, 0, 0, math.MaxUint32, "")),
		"overlap":             v6Text(v6Item(10, 0, 0, 0, "PRIVATE"), v6Item(12, 0, 0, 3, "")),
		"cycle":               v6Text(v6Item(10, 11, 0, 0, "a"), v6Item(11, 10, 0, 0, "b")),
		"bad metadata length": v6Join(valid, v6Block(13, 1, v6Sub(1), []byte{0x5c}, v6Word(math.MaxUint32))),
		"late visibility":     v6Join(valid, v6Block(13, 1, v6Sub(1), v6Sub(5), v6Sub(3, v6ID(1, 2), []byte{0x21, 0}))),
		"too many blocks":     bytes.Repeat(v6Block(0x7e, 1), maxSceneBlocks+1),
	} {
		t.Run(name, func(t *testing.T) {
			if got, img, err := readScene(ctx, v6File(t, data), true); err == nil || got != "" || img != nil || strings.Contains(err.Error(), "PRIVATE") {
				t.Fatalf("text=%q image=%d err=%v", got, len(img), err)
			}
		})
	}
	zigzag := make([]float32, 1000)
	for i := 0; i < len(zigzag); i += 4 {
		zigzag[i] = 2000
	}
	for name, data := range map[string][]byte{
		"white mask": v6Line(2, -1, 70, 15, 2, 0, 0), "eraser": v6Line(2, -1, 70, 6, 0, 0, 0),
		"nan": v6Line(2, -1, 70, 15, 0, float32(math.NaN()), 0), "bad point data": v6Object(5, 2, -1, 70, 0, v6Sub(6, []byte{3})),
		"duplicate stroke": v6Join(v6Line(2, -1, 70, 15, 0, 0, 0), v6Line(2, -1, 70, 15, 0, 20, 20)),
		"too many points":  v6Line(2, -1, 70, 15, 0, make([]float32, (maxScenePoints+1)*2)...),
		"too much drawing": v6Line(2, -1, 70, 15, 0, zigzag...), "group cycle": v6Group(-1, -1, 70, 1),
	} {
		t.Run(name, func(t *testing.T) {
			f := v6File(t, valid, data)
			if text, img, err := readScene(ctx, f, false); err != nil || text != "PRIVATE" || img != nil {
				t.Fatalf("text-only touched ink: %q image=%d err=%v", text, len(img), err)
			}
			if _, img, err := readScene(ctx, f, true); err == nil || img != nil {
				t.Fatalf("unsupported ink: image=%d err=%v", len(img), err)
			}
		})
	}
	f := v6File(t, valid)
	if err := f.Truncate(maxSceneBytes + 1); err != nil {
		t.Fatal(err)
	}
	if _, _, err := readScene(ctx, f, true); !errors.Is(err, errSceneLimit) {
		t.Fatal(err)
	}
	canceled, cancel := context.WithCancel(ctx)
	cancel()
	if _, _, err := readScene(canceled, f, true); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
}
