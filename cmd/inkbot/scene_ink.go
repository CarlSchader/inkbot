package main

import (
	"context"
	"encoding/binary"
	"errors"
	"math"
)

const (
	maxScenePoints = 150000
	maxSceneSteps  = 600000
	maxSceneSide   = 1536
)

var errSceneInk = errors.New("This page uses unsupported ink, erasure or layer geometry; no handwriting image was produced.")

type sceneNode struct {
	visible bool
	placed  bool // text anchor or an unknown placement extension
	anchor  sceneID
	x       float64
}

type sceneItem struct {
	id, group sceneID
	line      sceneData
	version   byte
}

type sceneInk struct {
	nodes    map[sceneID]sceneNode
	parent   map[sceneID]sceneID
	children map[sceneID][]sceneItem
	anchorY  map[sceneID]float64
	deleted  map[sceneID]bool
	tombs    int
}

func newSceneInk() *sceneInk {
	return &sceneInk{
		nodes: make(map[sceneID]sceneNode), parent: make(map[sceneID]sceneID),
		children: make(map[sceneID][]sceneItem), deleted: make(map[sceneID]bool),
		anchorY: map[sceneID]float64{sceneClockMask - 1: 0, sceneClockMask: 1872},
	}
}

func (s *sceneInk) node(id sceneID, visible bool, b sceneData) {
	_, duplicate := s.nodes[id]
	b.check(!duplicate)
	node := sceneNode{visible: visible, placed: len(b.data) != 0}
	if visible && len(b.data) != 0 && b.data[0] == 0x7c {
		a := b.register(7)
		node.anchor = a.id(2)
		if node.anchor == 0 {
			node.anchor = sceneClockMask - 1 // beginning of the text document
		}
		b.sub(8) // anchor type
		b.sub(9) // threshold
		x := b.register(10)
		node.x = float64(math.Float32frombits(x.uint32(2)))
		if _, known := s.anchorY[node.anchor]; !known {
			s.anchorY[node.anchor] = math.NaN() // do not guess an unresolved anchor
		}
	}
	s.nodes[id] = node
}

func (s *sceneInk) item(kind, version byte, b sceneData) error {
	if kind == 1 { // A declaration alone is not a live link to the layer.
		id := b.id(1)
		b.id(2)
		b.check(b.number() == 0x31)
		b.byte()
		p := b.sub(4)
		_, duplicate := s.parent[id]
		b.check(id != 0 && !duplicate)
		s.parent[id] = p.id(1)
		return nil
	}
	parent, id := b.id(1), b.id(2)
	b.id(3) // left and right need not be sorted: accepted inks are
	b.id(4) // monochrome and additive, never masks or eraser strokes.
	deleted := b.uint32(5)
	b.check(id != 0)
	if kind == 8 || deleted != 0 || len(b.data) == 0 {
		n := max(1, deleted)
		if n > uint32(maxSceneBlocks-s.tombs) || (id&sceneClockMask)+sceneID(n)-1 > sceneClockMask {
			return errSceneLimit
		}
		s.tombs += int(n)
		for i := range n {
			s.deleted[id+sceneID(i)] = true
		}
		return nil
	}
	v := b.sub(6)
	item := sceneItem{id: id, version: version}
	if kind == 4 {
		v.check(v.byte() == 2)
		item.group = v.id(2)
		v.check(item.group != 0)
	} else {
		item.line = v // decode points only after visibility and tombstones are known
	}
	s.children[parent] = append(s.children[parent], item)
	return nil
}

// A single bounded traversal from the root excludes orphaned groups, deleted
// links, and every descendant of a hidden layer. Never expand aliases or DAGs.
func (s *sceneInk) strokes(ctx context.Context, exact bool) ([]sceneStroke, error) {
	var strokes []sceneStroke
	var points int
	seen := make(map[sceneID]bool)
	live := make(map[sceneID]bool)
	var walk func(sceneID, int, float64, float64) error
	walk = func(id sceneID, depth int, x, y float64) error {
		if depth > 64 || seen[id] {
			return errSceneInk
		}
		seen[id] = true
		node, exists := s.nodes[id]
		if (exists && !node.visible) || (!exists && id != sceneRoot) {
			return nil
		}
		if exact && node.placed {
			return errSceneSelection // never approximate anchors for a private crop
		}
		x, y = x+node.x, y+s.anchorY[node.anchor]
		for _, item := range s.children[id] {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			if s.deleted[item.id] {
				continue
			}
			if live[item.id] {
				return errSceneInk // ambiguous replacement: don't display an obsolete stroke
			}
			live[item.id] = true
			if item.group != 0 {
				if p, ok := s.parent[item.group]; ok && p != id {
					return errSceneInk
				}
				if err := walk(item.group, depth+1, x, y); err != nil {
					return err
				}
				continue
			}
			line, err := item.stroke(x, y)
			if err != nil {
				return err
			}
			points += len(line.raw) / line.stride
			if points > maxScenePoints {
				return errSceneLimit
			}
			strokes = append(strokes, line)
		}
		return nil
	}
	err := walk(sceneRoot, 0, 0, 0)
	return strokes, err
}

type sceneStroke struct {
	raw    []byte
	stride int
	x, y   float64
}

func (item sceneItem) stroke(x, y float64) (sceneStroke, error) {
	line := sceneStroke{x: x, y: y}
	switch item.version {
	case 1:
		line.stride = 24
	case 2:
		line.stride = 14
	default:
		return line, errSceneInk
	}
	v := item.line
	v.check(v.byte() == 3)
	tool, color := v.uint32(1), v.uint32(2)
	switch tool {
	case 0, 1, 2, 3, 4, 5, 7, 12, 13, 14, 15, 16, 17, 18, 21, 23:
	default: // Includes both eraser tools (6 and 8).
		return line, errSceneInk
	}
	if color == 2 || color > 13 { // white ink could conceal an earlier stroke
		return line, errSceneInk
	}
	v.check(v.number() == 0x38)
	v.take(8)   // thickness scale
	v.uint32(4) // initial length
	line.raw = v.sub(5).data
	v.id(6)
	if len(v.data) != 0 && v.data[0] == 0x7f {
		v.id(7) // move ID
	}
	if len(v.data) != 0 {
		rgba := v.uint32(8)
		if rgba>>24 == 0 || rgba&0xffffff == 0xffffff {
			return line, errSceneInk
		}
	}
	if *v.bad || len(v.data) != 0 || len(line.raw) == 0 || len(line.raw)%line.stride != 0 {
		return line, errSceneInk
	}
	return line, nil
}

func (s sceneStroke) xy(offset int) (float64, float64) {
	p := s.raw[offset:]
	return s.x + float64(math.Float32frombits(binary.LittleEndian.Uint32(p))),
		s.y + float64(math.Float32frombits(binary.LittleEndian.Uint32(p[4:])))
}

func (s *sceneInk) render(ctx context.Context, area *sceneSelection) ([]byte, error) {
	lines, err := s.strokes(ctx, area != nil)
	if err != nil || len(lines) == 0 {
		return nil, err
	}
	if area != nil {
		return area.render(ctx, lines)
	}
	x0, y0 := lines[0].xy(0)
	x1, y1 := x0, y0
	for _, line := range lines {
		for i := 0; i < len(line.raw); i += line.stride {
			x, y := line.xy(i)
			if !(math.Abs(x) <= 1e6 && math.Abs(y) <= 1e6) { // also excludes NaN
				return nil, errSceneInk
			}
			x0, y0 = min(x0, x), min(y0, y)
			x1, y1 = max(x1, x), max(y1, y)
		}
	}
	// Crop to visible ink (including scrolled notes); normalized points fit
	// the existing two-color renderer even for very long or single-dot notes.
	const margin = 16
	scale := (maxSceneSide - 2*margin - 1) / max(x1-x0, y1-y0, 750.0)
	pixel := func(v float64) int { return margin + int(math.Round(v*scale)) }
	img := ink{Width: pixel(x1-x0) + margin + 1, Height: pixel(y1-y0) + margin + 1}
	steps := 0
	for _, line := range lines {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		st := make(stroke, len(line.raw)/line.stride)
		for i := range st {
			x, y := line.xy(i * line.stride)
			st[i] = point{pixel(x - x0), pixel(y - y0)}
			if i > 0 {
				steps += st[i-1].stepsTo(st[i])
				if steps > maxSceneSteps {
					return nil, errSceneLimit
				}
			}
		}
		img.Strokes = append(img.Strokes, st)
	}
	return scenePNG(ctx, &img)
}

func scenePNG(ctx context.Context, img *ink) ([]byte, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	png, err := img.pngBytes()
	if err != nil || len(png) > 512<<10 {
		return nil, errSceneInk
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	return png, nil
}
