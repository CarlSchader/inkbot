package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"image"
	"image/draw"
	"image/png"
	"math"
	"strings"
)

// Location and the optional view describe the current turn, not prior history.
type pageContext struct {
	Title    string    `json:"title,omitempty"`
	Page     *int      `json:"page,omitempty"`
	Pages    *int      `json:"pages,omitempty"`
	Viewport *viewport `json:"viewport,omitempty"`
}

type viewport struct {
	X      *float64 `json:"x"`
	Y      *float64 `json:"y"`
	Width  float64  `json:"width"`
	Height float64  `json:"height"`
}

func (p *pageContext) valid() bool {
	if len(p.Title) > 512 || (p.Page != nil && p.Pages != nil && *p.Page > *p.Pages) {
		return false
	}
	for _, n := range []*int{p.Page, p.Pages} {
		if n != nil && (*n < 1 || *n > 10_000_000) {
			return false
		}
	}
	v := p.Viewport
	return v == nil || (v.X != nil && v.Y != nil && math.Abs(*v.X) <= 1e9 && math.Abs(*v.Y) <= 1e9 &&
		v.Width > 0 && v.Width <= 1e9 && v.Height > 0 && v.Height <= 1e9)
}

// Keep document titles and page pixels in user blocks, never in system instructions.
func (c *chatRequest) references(location string) ([]block, error) {
	var refs []block
	if c.Context != nil || location != "" {
		// Never serialize the document request, its IDs, or the filesystem root.
		var p pageContext
		if c.Context != nil {
			p = *c.Context
			if !p.valid() {
				return nil, errors.New("Invalid notebook location. Check the page and try again.")
			}
			title := strings.ToLower(strings.TrimSpace(p.Title))
			if location != "" || strings.HasPrefix(title, "/") || strings.HasPrefix(title, "file:") {
				p.Title = ""
			} else {
				p.Title = documentUUID.ReplaceAllString(p.Title, "[id]")
			}
		}
		metadata, err := json.Marshal(struct {
			Path string `json:"path,omitempty"`
			pageContext
		}{location, p})
		if err != nil {
			return nil, errors.New("Invalid notebook location.")
		}
		refs = append(refs, block{Type: "text", Text: "Current notebook location (metadata only): " + string(metadata)})
	}
	if c.PageImage != nil {
		data, err := pagePNG(c.PageImage)
		if err != nil {
			return nil, err
		}
		refs = append(refs, block{Type: "text", Text: "Current page view (reference only):"}, imageBlock(data))
	}
	return refs, nil
}

const (
	pagePrefix   = "data:image/png;base64,"
	maxPageBytes = 4 << 20
)

func pagePNG(raw json.RawMessage) ([]byte, error) {
	invalid := errors.New("Invalid page image. Capture the view again.")
	tooLarge := errors.New("Page image exceeds 4 MiB. Try a smaller view.")
	var uri string
	if json.Unmarshal(raw, &uri) != nil || !strings.HasPrefix(uri, pagePrefix) {
		return nil, invalid
	}
	encoded := uri[len(pagePrefix):]
	if len(encoded) > base64.StdEncoding.EncodedLen(maxPageBytes) {
		return nil, tooLarge
	}
	data, err := base64.StdEncoding.Strict().DecodeString(encoded)
	if err != nil {
		return nil, invalid
	}
	if len(data) > maxPageBytes {
		return nil, tooLarge
	}
	// Check dimensions before allocating pixels, then fully decode to reject a
	// truncated capture. Forward only visible pixels, not PNG metadata or hidden RGB.
	cfg, err := png.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return nil, invalid
	}
	if cfg.Width > 1536 || cfg.Height > 1536 {
		return nil, errors.New("Page image must fit within 1536 by 1536 pixels.")
	}
	img, err := png.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, invalid
	}
	flat := image.NewRGBA(img.Bounds())
	draw.Draw(flat, flat.Bounds(), image.White, image.Point{}, draw.Src)
	draw.Draw(flat, flat.Bounds(), img, image.Point{}, draw.Over)
	var buf bytes.Buffer
	enc := png.Encoder{CompressionLevel: png.BestSpeed}
	if enc.Encode(&buf, flat) != nil {
		return nil, invalid
	}
	if buf.Len() > maxPageBytes {
		return nil, tooLarge
	}
	return buf.Bytes(), nil
}
