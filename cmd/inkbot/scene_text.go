package main

import (
	"container/heap"
	"context"
	"encoding/binary"
	"math"
	"strings"
	"unicode/utf8"
)

const maxSceneCharacters = 65536 // includes formatting IDs and deleted runs

// A text run assigns consecutive clocks to its characters. Left/right links
// can target the middle of a run, even a deleted one. Retain those positions
// as ordering constraints without ever treating their payload as text.
type sceneCharacter struct {
	left, right sceneID
	value       rune
	incoming    int
	next        []sceneID
}

func sceneText(ctx context.Context, b sceneData, ink *sceneInk) (string, error) {
	b.check(b.id(1) == 0)
	content := b.sub(2)
	sequence := content.sub(1)
	items := sequence.sub(1)
	content.sub(2) // paragraph styles, not text
	position := b.sub(3)
	coords := position.take(16)
	b.uint32(4) // width
	count := items.number()
	if *b.bad {
		return "", errSceneFormat
	}
	if count > maxSceneCharacters {
		return "", errSceneLimit
	}
	chars := make(map[sceneID]*sceneCharacter)
	for ; count != 0; count-- {
		if err := ctx.Err(); err != nil {
			return "", err
		}
		item := items.sub(0)
		first, left, right := item.id(2), item.id(3), item.id(4)
		deleted := item.uint32(5)
		var text []byte
		if len(item.data) != 0 {
			v := item.sub(6)
			if deleted == 0 {
				n := v.number()
				if v.byte() != 1 || n > uint64(len(v.data)) {
					return "", errSceneFormat
				}
				text = v.take(int(n))
				if len(v.data) != 0 {
					v.uint32(2) // inline format toggle
					v.check(len(text) == 0 && len(v.data) == 0)
				}
			}
		}
		if *b.bad || first == 0 || len(item.data) != 0 || !utf8.Valid(text) {
			return "", errSceneFormat
		}
		length := max(1, uint64(deleted), uint64(utf8.RuneCount(text)))
		if length > uint64(maxSceneCharacters-len(chars)) || uint64(first&sceneClockMask)+length-1 > sceneClockMask {
			return "", errSceneLimit
		}
		for id := first; id < first+sceneID(length); id++ {
			if chars[id] != nil {
				return "", errSceneFormat // ambiguous edit; don't reveal an old version
			}
			c := &sceneCharacter{left: left, right: id + 1}
			if len(text) != 0 {
				r, n := utf8.DecodeRune(text)
				c.value, text = r, text[n:]
			}
			chars[id], left = c, id
		}
		chars[left].right = right
	}
	if len(items.data) != 0 {
		return "", errSceneFormat
	}

	// Topological order of the surviving constraints. A compaction can leave
	// references to missing IDs, equivalent to open ends of the sequence.
	link := func(a, z sceneID) {
		if before, after := chars[a], chars[z]; before != nil && after != nil {
			before.next = append(before.next, z)
			after.incoming++
		}
	}
	for id, c := range chars {
		link(c.left, id)
		link(id, c.right)
	}
	var ready sceneQueue
	for id, c := range chars {
		if c.incoming == 0 {
			heap.Push(&ready, id)
		}
	}
	// Anchored ink uses paragraph-relative coordinates. Without tablet fonts
	// and reflow, these line offsets are approximate, not viewport geometry.
	y := math.Float64frombits(binary.LittleEndian.Uint64(coords[8:])) - 88
	if ink != nil {
		ink.anchorY[sceneClockMask-1] = y
	}
	var text strings.Builder
	for n := 0; n < len(chars); n++ {
		if n%1024 == 0 && ctx.Err() != nil {
			return "", ctx.Err()
		}
		if len(ready) == 0 {
			return "", errSceneFormat // cycle
		}
		id := heap.Pop(&ready).(sceneID)
		c := chars[id]
		if c.value != 0 {
			text.WriteRune(c.value)
			if c.value == '\n' {
				y += 70
			}
			if ink != nil {
				if _, wanted := ink.anchorY[id]; wanted {
					ink.anchorY[id] = y
				}
			}
		}
		for _, next := range c.next {
			chars[next].incoming--
			if chars[next].incoming == 0 {
				heap.Push(&ready, next)
			}
		}
	}
	if ink != nil {
		ink.anchorY[sceneClockMask] = y + 70
	}
	return savedPageText(text.String()), nil
}

// Concurrent insertions use higher author first, then increasing clock.
type sceneQueue []sceneID

func (q sceneQueue) Len() int      { return len(q) }
func (q sceneQueue) Swap(i, j int) { q[i], q[j] = q[j], q[i] }
func (q sceneQueue) Less(i, j int) bool {
	if q[i]>>48 != q[j]>>48 {
		return q[i]>>48 > q[j]>>48
	}
	return q[i] < q[j]
}
func (q *sceneQueue) Push(v any) { *q = append(*q, v.(sceneID)) }
func (q *sceneQueue) Pop() any {
	n := len(*q) - 1
	v := (*q)[n]
	*q = (*q)[:n]
	return v
}
