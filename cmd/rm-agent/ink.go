package main

import (
	"bytes"
	"errors"
	"image"
	"image/color"
	"image/png"
	"strconv"
)

const (
	maxStrokes = 1024
	maxPoints  = 16384
)

type ink struct {
	Width   int     `json:"width"`
	Height  int     `json:"height"`
	Strokes strokes `json:"strokes"`
}

type strokes []stroke
type stroke []point
type point struct{ x, y int }

func (s *strokes) UnmarshalJSON(raw []byte) error {
	return decodeList(raw, (*[]stroke)(s), maxStrokes)
}

func (s *stroke) UnmarshalJSON(raw []byte) error {
	return decodeList(raw, (*[]point)(s), maxPoints)
}

var errPoint = errors.New("expected [x,y]")

// A fixed-size Go array would silently pad or discard coordinates. The JSON
// decoder has checked syntax already; accept exactly two decimal integers.
func (p *point) UnmarshalJSON(data []byte) error {
	if len(data) < 5 || data[0] != '[' || data[len(data)-1] != ']' {
		return errPoint
	}
	x, y, ok := bytes.Cut(data[1:len(data)-1], []byte(","))
	var xErr, yErr error
	p.x, xErr = strconv.Atoi(string(bytes.TrimSpace(x)))
	p.y, yErr = strconv.Atoi(string(bytes.TrimSpace(y)))
	if !ok || xErr != nil || yErr != nil {
		return errPoint
	}
	return nil
}

func (p point) stepsTo(q point) int {
	return max(p.x-q.x, q.x-p.x, p.y-q.y, q.y-p.y)
}

func (in *ink) validate() error {
	if in.Width < 1 || in.Width > 2048 || in.Height < 1 || in.Height > 2048 {
		return errors.New("Ink width and height must each be 1 to 2048 pixels.")
	}
	if len(in.Strokes) < 1 || len(in.Strokes) > maxStrokes {
		return errors.New("Send 1 to 1024 ink strokes.")
	}
	points, steps := 0, 0
	for _, stroke := range in.Strokes {
		points += len(stroke)
		if len(stroke) == 0 || points > maxPoints {
			return errors.New("Each stroke needs points, up to 16384 total per message.")
		}
		for i, p := range stroke {
			if p.x < 0 || p.x > in.Width || p.y < 0 || p.y > in.Height {
				return errors.New("Ink point outside the pad.")
			}
			// Bound drawing work too: even a short stroke can zigzag across the pad.
			if i > 0 {
				steps += stroke[i-1].stepsTo(p)
				if steps > 250000 {
					return errors.New("Too much handwriting. Send a shorter note.")
				}
			}
		}
	}
	return nil
}

// Render only validated ink. A two-color palette yields opaque, high-contrast
// one-bit PNGs even on a large canvas. A single pen tap still leaves a dot.
func (in *ink) pngBytes() ([]byte, error) {
	img := image.NewPaletted(image.Rect(0, 0, in.Width, in.Height), color.Palette{color.White, color.Black})
	radius := max(1, max(in.Width, in.Height)/600)
	dot := func(x, y int) {
		x, y = min(x, in.Width-1), min(y, in.Height-1)
		for dy := -radius; dy <= radius; dy++ {
			for dx := -radius; dx <= radius; dx++ {
				if dx*dx+dy*dy <= radius*radius {
					img.SetColorIndex(x+dx, y+dy, 1) // clips at the edges
				}
			}
		}
	}
	for _, stroke := range in.Strokes {
		a := stroke[0]
		dot(a.x, a.y)
		for _, b := range stroke[1:] {
			n := a.stepsTo(b)
			for i := 1; i <= n; i++ {
				dot((a.x*(n-i)+b.x*i+n/2)/n, (a.y*(n-i)+b.y*i+n/2)/n)
			}
			a = b
		}
	}
	var buf bytes.Buffer
	enc := png.Encoder{CompressionLevel: png.BestSpeed}
	err := enc.Encode(&buf, img)
	return buf.Bytes(), err
}
