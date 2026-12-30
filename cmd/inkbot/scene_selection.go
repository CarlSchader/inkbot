package main

import (
	"context"
	"encoding/binary"
	"errors"
	"math"
	"os"
)

var errSceneSelection = errors.New("Could not match this area to visible saved handwriting. Save the notebook and select an area again.")

type sceneSelection struct {
	left, top, right, bottom float64
	region                   pdfRegion
	pageAspect               float64
}

// The caller has checked the current page identity and obtained a one-turn
// image grant. Only the scene-space box is used for clipping, never the bounds
// of all the ink (which can extend well beyond the displayed page).
func readSceneSelection(ctx context.Context, f *os.File, box *viewport, region *pdfRegion, pageAspect float64) ([]byte, error) {
	if box == nil || box.X == nil || box.Y == nil || region == nil ||
		!(0 <= region.Left && region.Left < region.Right && region.Right <= 1 &&
			0 <= region.Top && region.Top < region.Bottom && region.Bottom <= 1) ||
		!(pageAspect >= 0 && pageAspect <= 1e6) {
		return nil, errSceneSelection
	}
	area := sceneSelection{*box.X, *box.Y, *box.X + box.Width, *box.Y + box.Height, *region, pageAspect}
	if !(area.left < area.right && area.top < area.bottom) {
		return nil, errSceneSelection
	}
	_, data, err := readSceneArea(ctx, f, true, &area)
	if err != nil {
		return nil, err
	}
	if len(data) == 0 {
		return nil, errSceneSelection
	}
	return data, nil
}

// SceneInfo field 5 is an optional little-endian paper size. Saved v6 ink
// uses a top-center origin, unlike the top-left normalized view rectangle.
// Require independent agreement on all four edges; don't infer a scale from
// the device type, visible ink, guessed paper size, or text layout.
// Continuous vertical scroll expands pageBorderRect.height while SceneInfo
// keeps the nominal single-page size: when an isotropic view reports
// pageAspect = border.height / border.width, allow vertical expansion only
// (hEff = w * pageAspect >= h) while still requiring exact four-edge agreement.
func (s *sceneSelection) matchesPaper(data []byte) bool {
	if len(data) != 8 {
		return false
	}
	w := float64(binary.LittleEndian.Uint32(data))
	h := float64(binary.LittleEndian.Uint32(data[4:]))
	const tolerance = 0.01 // scene units, for floating point view conversions only
	if !(w > 0 && w <= 1e6 && h > 0 && h <= 1e6) {
		return false
	}
	hEff := h
	if s.pageAspect > 0 {
		hEff = w * s.pageAspect
		if !(hEff >= h-tolerance && hEff <= 1e6) {
			return false
		}
	}
	r := s.region
	return math.Abs(s.left-(r.Left-0.5)*w) <= tolerance && math.Abs(s.right-(r.Right-0.5)*w) <= tolerance &&
		math.Abs(s.top-r.Top*hEff) <= tolerance && math.Abs(s.bottom-r.Bottom*hEff) <= tolerance
}

type scenePoint struct{ x, y float64 }

// Intersect the segment's parameter interval with both axes. Clamping the
// original endpoints would draw lines along the margin that were never there.
func (s *sceneSelection) clip(a, b scenePoint) (scenePoint, scenePoint, bool) {
	lo, hi := 0.0, 1.0
	axis := func(p, q, lower, upper float64) bool {
		if p == q {
			return lower <= p && p <= upper
		}
		u, v := (lower-p)/(q-p), (upper-p)/(q-p)
		lo, hi = max(lo, min(u, v)), min(hi, max(u, v))
		return lo <= hi
	}
	if !axis(a.x, b.x, s.left, s.right) || !axis(a.y, b.y, s.top, s.bottom) {
		return scenePoint{}, scenePoint{}, false
	}
	at := func(t float64) scenePoint { return scenePoint{a.x + t*(b.x-a.x), a.y + t*(b.y-a.y)} }
	return at(lo), at(hi), true
}

func (s *sceneSelection) render(ctx context.Context, lines []sceneStroke) ([]byte, error) {
	width, height := s.right-s.left, s.bottom-s.top
	scale := min(2.0, (maxSceneSide-1)/max(width, height))
	pixel := func(v float64) int { return int(math.Round(v * scale)) }
	img := ink{Width: pixel(width) + 1, Height: pixel(height) + 1}
	project := func(p scenePoint) point { return point{pixel(p.x - s.left), pixel(p.y - s.top)} }
	steps := 0
	for _, line := range lines {
		var prev scenePoint
		for i := 0; i < len(line.raw); i += line.stride {
			if err := ctx.Err(); err != nil {
				return nil, err
			}
			x, y := line.xy(i)
			if !(math.Abs(x) <= 1e6 && math.Abs(y) <= 1e6) {
				return nil, errSceneInk
			}
			next := scenePoint{x, y}
			if i == 0 {
				prev = next
				if len(line.raw) > line.stride {
					continue
				}
			}
			a, b, ok := s.clip(prev, next)
			prev = next
			if !ok {
				continue
			}
			p, q := project(a), project(b)
			steps += 1 + p.stepsTo(q)
			if steps > maxSceneSteps {
				return nil, errSceneLimit
			}
			// Emit separate clipped pieces: an excursion outside the box
			// must never connect its exit and re-entry points.
			img.Strokes = append(img.Strokes, stroke{p, q})
		}
	}
	if len(img.Strokes) == 0 {
		return nil, errSceneSelection
	}
	return scenePNG(ctx, &img)
}
