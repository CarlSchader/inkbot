package main

import (
	"context"
	"encoding/xml"
	"errors"
	"strings"
	"time"
	"unicode"
)

// This is XHTML reading order, not a layout engine. Exclude explicit hidden
// content and non-reading elements; never execute script or load stylesheets.
func epubHidden(e xml.StartElement) bool {
	if e.Name.Space != "" && e.Name.Space != epubXHTML {
		return true
	}
	switch strings.ToLower(e.Name.Local) {
	case "head", "title", "script", "style", "template", "noscript", "object", "embed", "iframe", "canvas",
		"svg", "math", "audio", "video", "form", "del", "s", "strike", "rt", "rp":
		return true
	}
	for _, a := range e.Attr {
		switch strings.ToLower(a.Name.Local) {
		case "hidden", "inert":
			return true
		case "aria-hidden":
			if v := strings.TrimSpace(a.Value); strings.EqualFold(v, "true") || v == "1" {
				return true
			}
		case "class":
			for _, class := range strings.Fields(a.Value) {
				switch strings.ToLower(class) {
				case "hidden", "visually-hidden", "sr-only", "d-none":
					return true
				}
			}
		case "style":
			style := strings.ToLower(strings.Join(strings.Fields(a.Value), ""))
			for _, prop := range strings.Split(style, ";") {
				switch strings.TrimSuffix(prop, "!important") {
				case "display:none", "visibility:hidden", "visibility:collapse", "content-visibility:hidden", "opacity:0", "font-size:0", "color:transparent":
					return true
				}
			}
		}
	}
	return false
}

func epubParagraph(name string) bool {
	switch name {
	case "article", "aside", "blockquote", "br", "dd", "div", "dl", "dt", "figcaption", "figure", "footer",
		"h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p", "pre", "section", "table", "tr", "ul":
		return true
	}
	return false
}

var errEPUBNoText = errors.New("No readable XHTML body text in this EPUB chapter.")

func (b *epubBook) readChapter(ctx context.Context, n int) (string, error) {
	if n < 1 || n > len(b.chapters) {
		return "", errors.New("No such EPUB chapter.")
	}
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	var text strings.Builder
	var pending rune
	var hidden int
	var body bool
	err := walkEPUB(ctx, b.chapters[n-1], maxEPUBChapter, "html", epubXHTML, func(stack []string, tok xml.Token) error {
		depth := len(stack)
		if hidden != 0 {
			if _, end := tok.(xml.EndElement); end && depth == hidden {
				hidden = 0
			}
			return nil
		}
		if e, start := tok.(xml.StartElement); start {
			if depth == 2 && stack[1] == "body" {
				if body {
					return errEPUBFormat
				}
				body = true
			}
			if epubHidden(e) {
				hidden = depth
				return nil
			}
		}
		if depth < 2 || stack[1] != "body" || text.Len() > 64<<10 {
			return nil
		}
		if chars, ok := tok.(xml.CharData); ok {
			for _, c := range string(chars) {
				if text.Len() > 64<<10 {
					break
				}
				if unicode.IsSpace(c) {
					if pending == 0 {
						pending = ' '
					}
					continue
				}
				if unicode.IsControl(c) || unicode.Is(unicode.Bidi_Control, c) {
					continue
				}
				if pending != 0 && text.Len() > 0 {
					text.WriteRune(pending)
				}
				pending = 0
				text.WriteRune(c)
			}
		} else if name := stack[depth-1]; epubParagraph(name) {
			pending = '\n'
		} else if (name == "td" || name == "th") && pending == 0 {
			pending = ' '
		}
		return nil
	})
	if err != nil {
		return "", err
	}
	out := savedPageText(text.String())
	if !body || out == "" {
		return "", errEPUBNoText
	}
	return out, nil
}
