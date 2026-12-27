package main

// Reader for the saved .rm v6 scene format. Wire-format reference:
// https://github.com/ricklupton/rmscene (MIT, Copyright 2023 Rick Lupton).
// This is an independent, read-only subset: no round trip, raw-string search,
// highlights from a source PDF, author metadata, or guessed unknown blocks.

import (
	"context"
	"encoding/binary"
	"errors"
	"os"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

const (
	sceneHeader    = "reMarkable .lines file, version=6          "
	maxSceneBytes  = 8 << 20
	maxSceneBlocks = 32768
	sceneRoot      = sceneID(1) // (author 0, clock 1); (0,0) is the end marker.
	sceneClockMask = 1<<48 - 1
)

var (
	errSceneFormat = errors.New("Unsupported or damaged notebook page (expected a saved v6 scene).")
	errSceneLimit  = errors.New("Notebook page exceeds the local reading limits.")
)

type sceneID uint64 // author in the high byte of a 56-bit ID

// Every sub-block is a bounded view, not a reader into the rest of the file.
// A bad tag, varint or length in any consumed field invalidates the result.
type sceneData struct {
	data []byte
	bad  *bool
}

func (d *sceneData) check(ok bool) {
	if !ok {
		*d.bad = true
	}
}

func (d *sceneData) take(n int) []byte {
	if n < 0 || n > len(d.data) {
		*d.bad = true
		return nil
	}
	p := d.data[:n]
	d.data = d.data[n:]
	return p
}

func (d *sceneData) byte() byte {
	if p := d.take(1); p != nil {
		return p[0]
	}
	return 0
}

func (d *sceneData) number() uint64 {
	v, n := binary.Uvarint(d.data)
	if n <= 0 {
		*d.bad = true
		return 0
	}
	d.data = d.data[n:]
	return v
}

func (d *sceneData) word() uint32 {
	if p := d.take(4); p != nil {
		return binary.LittleEndian.Uint32(p)
	}
	return 0
}

func (d *sceneData) uint32(index int) uint32 {
	d.check(d.number() == uint64(index<<4|4))
	return d.word()
}

func (d *sceneData) id(index int) sceneID {
	d.check(d.number() == uint64(index<<4|15))
	author, clock := d.byte(), d.number()
	d.check(clock <= sceneClockMask)
	return sceneID(author)<<48 | sceneID(clock)
}

func (d *sceneData) sub(index int) sceneData {
	d.check(d.number() == uint64(index<<4|12))
	return sceneData{d.take(int(d.word())), d.bad}
}

func (d *sceneData) register(index int) sceneData {
	v := d.sub(index)
	v.id(1) // Last-write-wins timestamp; the scene holds the resolved value.
	return v
}

func (d *sceneData) visible(index int) bool {
	v := d.register(index)
	v.check(v.number() == 0x21)
	b := v.byte()
	v.check(b <= 1 && len(v.data) == 0)
	return b == 1
}

// readScene borrows f. Text is the root text document; the optional image
// contains only visible handwriting, not a composite or a viewport capture.
func readScene(ctx context.Context, f *os.File, render bool) (string, []byte, error) {
	return readSceneArea(ctx, f, render, nil)
}

func readSceneArea(ctx context.Context, f *os.File, render bool, area *sceneSelection) (string, []byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	if err := ctx.Err(); err != nil {
		return "", nil, err
	}
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() || fi.Size() < int64(len(sceneHeader)) {
		return "", nil, errSceneFormat
	}
	if fi.Size() > maxSceneBytes {
		return "", nil, errSceneLimit
	}
	data := make([]byte, int(fi.Size()))
	if _, err := f.ReadAt(data, 0); err != nil || string(data[:len(sceneHeader)]) != sceneHeader {
		return "", nil, errSceneFormat
	}
	var bad, recognized, hideText, hideRoot, seenInfo bool
	var paper []byte
	var textBlock *sceneData
	var ink *sceneInk
	if render {
		ink = newSceneInk()
	}
	r := sceneData{data[len(sceneHeader):], &bad}
	for blocks := 0; len(r.data) > 0; blocks++ {
		if err := ctx.Err(); err != nil {
			return "", nil, err
		}
		if blocks >= maxSceneBlocks {
			return "", nil, errSceneLimit
		}
		n := r.word()
		r.check(r.byte() == 0)
		minimum, version, kind := r.byte(), r.byte(), r.byte()
		b := sceneData{r.take(int(n)), &bad}
		if bad || minimum > version {
			return "", nil, errSceneFormat
		}
		switch kind {
		case 7: // RootText
			b.check(textBlock == nil && minimum <= 1)
			textBlock = &b
		case 13: // SceneInfo: current layer, background, root text, paper size
			if area != nil && seenInfo {
				return "", nil, errSceneSelection
			}
			seenInfo = true
			b.check(minimum <= 1)
			b.sub(1)
			if len(b.data) != 0 && b.data[0] == 0x2c {
				b.sub(2)
			}
			if len(b.data) != 0 && b.data[0] == 0x3c && !b.visible(3) {
				hideText = true
			}
			// 3.28 adds metadata after paper size (field 5). Skip only
			// well-framed, increasing sub-blocks, never another visibility flag.
			for last := uint64(4); len(b.data) != 0 && !bad; {
				tag := b.number()
				field := tag >> 4
				b.check(tag&15 == 12 && field > last && field <= 127)
				value := b.take(int(b.word()))
				if field == 5 {
					paper = value
				}
				last = field
			}
		case 2: // TreeNode: never return the layer name.
			b.check(minimum <= 2)
			id := b.id(1)
			b.sub(2)
			visible := b.visible(3)
			if id == sceneRoot && !visible {
				hideRoot = true
			}
			if render {
				ink.node(id, visible, b)
			}
		case 1, 4, 5, 8: // Tree declaration, group, line, tombstone
			if render {
				b.check(kind == 5 || minimum <= 1)
				if err := ink.item(kind, version, b); err != nil {
					return "", nil, err
				}
			}
		default:
			continue
		}
		if bad {
			return "", nil, errSceneFormat
		}
		recognized = true
	}
	if !recognized {
		return "", nil, errSceneFormat
	}
	if hideRoot {
		return "", nil, nil
	}
	if area != nil && !area.matchesPaper(paper) {
		return "", nil, errSceneSelection
	}
	// Text and its reflow-dependent anchors cannot be located precisely
	// within a selection. Never return the root text as a fallback.
	var text string
	if area == nil && textBlock != nil && !hideText {
		text, err = sceneText(ctx, *textBlock, ink)
		if err != nil {
			return "", nil, err
		}
	}
	var png []byte
	if render {
		png, err = ink.render(ctx, area)
	}
	if ctx.Err() != nil {
		return "", nil, ctx.Err()
	}
	return text, png, err
}

// Shared text boundary for scene and EPUB reads. Keep UTF-8 intact and never
// pass through control sequences or bidi overrides from an untrusted file.
func savedPageText(text string) string {
	text = strings.TrimSpace(strings.Map(func(r rune) rune {
		if r != '\n' && r != '\r' && r != '\t' && (unicode.IsControl(r) || unicode.Is(unicode.Bidi_Control, r)) {
			return -1
		}
		return r
	}, text))
	const suffix = "\n[truncated]"
	if len(text) <= 64<<10 {
		return text
	}
	n := (64 << 10) - len(suffix)
	for !utf8.RuneStart(text[n]) {
		n--
	}
	return text[:n] + suffix
}
