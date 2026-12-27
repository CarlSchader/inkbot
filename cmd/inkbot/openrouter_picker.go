package main

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"os"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

func routerFold(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			return unicode.ToLower(r)
		}
		return -1
	}, s)
}

// Preserve catalog order within each tier. Match punctuation-insensitively
// first, then allow gaps between the letters without changing their order.
func filterOpenRouterModels(models []openRouterModel, query string) []openRouterModel {
	q := routerFold(query)
	if q == "" {
		return models
	}
	var groups [4][]openRouterModel
	for _, model := range models {
		rank := len(groups)
		for _, field := range []string{model.ID, model.Vendor, model.Name, model.Vendor + " " + model.Name} {
			value := routerFold(field)
			switch {
			case value == q:
				rank = 0
			case strings.HasPrefix(value, q):
				rank = min(rank, 1)
			case strings.Contains(value, q):
				rank = min(rank, 2)
			default:
				left := q
				for _, r := range value {
					next, size := utf8.DecodeRuneInString(left)
					if r == next {
						left = left[size:]
						if left == "" {
							rank = min(rank, 3)
							break
						}
					}
				}
			}
		}
		if rank < len(groups) {
			groups[rank] = append(groups[rank], model)
		}
	}
	var matches []openRouterModel
	for _, group := range groups {
		matches = append(matches, group...)
	}
	return matches
}

func pickOpenRouter(input *bufio.Reader, state string, load openRouterLoader) (string, error) {
	if load == nil || os.Getenv("TERM") == "dumb" {
		return "", nil
	}
	fmt.Fprintln(os.Stderr, "Loading OpenRouter’s public model list without a key. Search stays local.")
	models, err := load(context.Background())
	if err != nil || len(models) == 0 {
		fmt.Fprintln(os.Stderr, errOpenRouterCatalog)
		return "", nil
	}
	height, width := 24, 80
	if size, err := profileStty("size"); err == nil {
		var h, w int
		if _, err := fmt.Sscan(size, &h, &w); err == nil && h > 0 && w > 0 {
			height, width = h, w
		}
	}
	if height < 9 || width < 32 {
		fmt.Fprintln(os.Stderr, "Terminal too small for the picker. Enter a model ID manually.")
		return "", nil
	}
	// Leave output processing enabled. No process arguments or terminal
	// settings contain search terms, saved settings or credentials.
	options := []string{"-echo", "-icanon", "-isig", "-ixon", "min", "1", "time", "0"}
	return withProfileTerminal(state, options, func(interrupt <-chan os.Signal) (string, error) {
		return browseOpenRouter(input, os.Stderr, models, height, width, interrupt)
	})
}

func browseOpenRouter(input *bufio.Reader, out io.Writer, models []openRouterModel, height, width int, interrupt <-chan os.Signal) (string, error) {
	// Use a temporary screen, with no terminal escape sequences from data.
	defer io.WriteString(out, "\x1b[?1049l")
	if _, err := io.WriteString(out, "\x1b[?1049h"); err != nil {
		return "", errProfileCancel
	}
	var query []rune
	matches, cursor := models, -1 // -1 is manual entry, never an implicit model
	for {
		if err := drawRouterMenu(out, matches, cursor, string(query), height, width); err != nil {
			return "", errProfileCancel
		}
		key, err := routerKey(input, interrupt)
		if err != nil {
			return "", err
		}
		switch key {
		case '\t':
			return "", nil
		case '\r', '\n':
			if cursor < 0 {
				return "", nil
			}
			return matches[cursor].ID, nil
		case routerUp:
			cursor = max(-1, cursor-1)
			continue
		case routerDown:
			cursor = min(len(matches)-1, cursor+1)
			continue
		case '\b', 127:
			if len(query) > 0 {
				query = query[:len(query)-1]
			}
		case 21: // Ctrl+U
			query = nil
		default:
			if !unicode.IsPrint(key) || len(query) >= 100 {
				continue
			}
			query = append(query, key)
		}
		matches = filterOpenRouterModels(models, string(query))
		cursor = -1 // editing a filter always revokes any earlier choice
	}
}

func drawRouterMenu(out io.Writer, matches []openRouterModel, cursor int, query string, height, width int) error {
	var screen strings.Builder
	screen.WriteString("\x1b[H\x1b[JOpenRouter · Type to filter\n↑/↓ move · Enter choose\nTab manual ID · Esc cancel\n")
	line := func(s string) {
		if r := []rune(s); len(r) >= width {
			s = string(r[:width-2]) + "…"
		}
		screen.WriteString(s + "\n")
	}
	mark := func(i int) string {
		if i == cursor {
			return "> "
		}
		return "  "
	}
	line(fmt.Sprintf("Filter (%d): %s", len(matches), query))
	line(mark(-1) + "Enter a model ID manually")
	if len(matches) == 0 {
		line("No matches. Edit or press Tab.")
	}
	// IDs are ASCII. Reserve wrapped lines for the entire highlighted ID,
	// including routing suffixes that distinguish otherwise identical rows.
	available, extra := width-3, 0
	if cursor >= 0 {
		extra = (len(matches[cursor].ID) - 1) / available
	}
	rows := max(1, min(6, (height-6-extra)/2))
	start := max(0, cursor-rows+1)
	for i := start; i < min(start+rows, len(matches)); i++ {
		m := matches[i]
		id, prefix := m.ID, mark(i)
		if i == cursor {
			for len(id) > available {
				line(prefix + id[:available])
				id, prefix = id[available:], "  "
			}
		} else if len(id) > available {
			half := (available - 2) / 2
			id = id[:half] + "…" + id[len(id)-half:]
		}
		line(prefix + id)
		var badges string
		if m.Images != "" {
			badges += "Images:" + m.Images + " "
		}
		if m.Tools != "" {
			badges += "Tools:" + m.Tools + " "
		}
		line("  " + badges + m.Name)
	}
	_, err := io.WriteString(out, screen.String())
	return err
}

const (
	routerUp   rune = -1
	routerDown rune = -2
)

// Read only on demand. In particular, never run a background keystroke loop
// that could consume part of the subsequent hidden API-key prompt.
func routerKey(input *bufio.Reader, interrupt <-chan os.Signal) (rune, error) {
	var timeout <-chan time.Time
	next := func() rune {
		read := make(chan rune, 1)
		go func() {
			r, _, err := input.ReadRune()
			if err != nil {
				r = 0
			}
			read <- r
		}()
		select {
		case r := <-read:
			return r
		case <-interrupt:
		case <-timeout:
		}
		return 0
	}
	switch r := next(); r {
	case 0, 3, 4, 26, 28, utf8.RuneError: // EOF, Ctrl+C/D/Z/\ or bad input
		return 0, errProfileCancel
	case 27:
		// A lone Escape cancels; allow an SSH arrow sequence to arrive split.
		timeout = time.After(200 * time.Millisecond)
		if introducer := next(); introducer == '[' || introducer == 'O' {
			switch next() {
			case 'A':
				return routerUp, nil
			case 'B':
				return routerDown, nil
			}
		}
		return 0, errProfileCancel
	default:
		return r, nil
	}
}
