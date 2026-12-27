package main

import (
	"archive/zip"
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"encoding/xml"
	"errors"
	"io"
	"io/fs"
	"net/url"
	"os"
	"path"
	"strings"
	"time"
	"unicode"
)

const (
	maxEPUBBytes   = 128 << 20
	maxEPUBIndex   = 1 << 20
	maxEPUBEntries = 4096
	maxEPUBChapter = 2 << 20
	epubOCF        = "urn:oasis:names:tc:opendocument:xmlns:container"
	epubOPF        = "http://www.idpf.org/2007/opf"
	epubXHTML      = "http://www.w3.org/1999/xhtml"
)

var (
	errEPUBFormat = errors.New("Unsupported, protected or damaged EPUB content.")
	errEPUBLimit  = errors.New("EPUB content exceeds the local reading limits.")
)

// Chapters are linear spine positions, not reMarkable page numbers. Keep
// unsupported entries as nil slots so later citations cannot silently shift.
type epubBook struct{ chapters []*zip.File }

func (b *epubBook) chapterCount() int { return len(b.chapters) }

// archive/zip allocates its entire directory before returning. Check and
// freeze the bounded directory and footer first, explicitly excluding ZIP64,
// spanned archives and leading data. No extraction to a filesystem.
type epubArchive struct {
	file  *os.File
	start int64
	tail  *bytes.Reader
}

func (a epubArchive) ReadAt(p []byte, off int64) (int, error) {
	if off >= a.start {
		return a.tail.ReadAt(p, off-a.start)
	}
	return a.file.ReadAt(p, off)
}

func epubDirectory(f *os.File) (map[string]*zip.File, error) {
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() || fi.Size() < 22 {
		return nil, errEPUBFormat
	}
	if fi.Size() > maxEPUBBytes {
		return nil, errEPUBLimit
	}
	size := fi.Size()
	// At most a 20-byte ZIP64 locator, 22-byte footer and 16-bit comment.
	tail := make([]byte, min(size, 20+22+65535))
	start := size - int64(len(tail))
	if _, err := f.ReadAt(tail, start); err != nil {
		return nil, errEPUBFormat
	}
	i := bytes.LastIndex(tail[:len(tail)-18], []byte("PK\x05\x06"))
	if i < 0 || (i >= 20 && string(tail[i-20:i-16]) == "PK\x06\x07") {
		return nil, errEPUBFormat
	}
	end, le := tail[i:], binary.LittleEndian
	count := le.Uint16(end[10:])
	indexSize := le.Uint32(end[12:])
	if count > maxEPUBEntries || indexSize > maxEPUBIndex {
		return nil, errEPUBLimit
	}
	offset := int64(le.Uint32(end[16:]))
	if le.Uint32(end[4:]) != 0 || le.Uint16(end[8:]) != count || len(end) != 22+int(le.Uint16(end[20:])) ||
		offset+int64(indexSize) != start+int64(i) {
		return nil, errEPUBFormat
	}
	if offset < start {
		// Fetch only the rest of the directory, not a fixed-size chunk of the book.
		index := make([]byte, size-offset)
		if _, err := f.ReadAt(index[:start-offset], offset); err != nil {
			return nil, errEPUBFormat
		}
		copy(index[start-offset:], tail)
		start, tail = offset, index
	}
	r, err := zip.NewReader(epubArchive{f, start, bytes.NewReader(tail)}, size)
	if err != nil || len(r.File) != int(count) {
		return nil, errEPUBFormat
	}
	entries := make(map[string]*zip.File, count)
	for _, file := range r.File {
		name := strings.TrimSuffix(file.Name, "/")
		if len(name) > 1024 || !fs.ValidPath(name) || name == "." || strings.ContainsAny(name, `\:`) ||
			strings.ContainsFunc(name, unicode.IsControl) || entries[name] != nil {
			return nil, errEPUBFormat
		}
		if !file.Mode().IsDir() {
			if !file.Mode().IsRegular() {
				return nil, errEPUBFormat
			}
			entries[name] = file
		}
	}
	return entries, nil
}

// Resolve only local, manifest-declared members. A legitimate ../ may point
// to a sibling inside the archive, never above its root or into the host FS.
func epubTarget(files map[string]*zip.File, base, href string) *zip.File {
	href, _, _ = strings.Cut(href, "#")
	name, err := url.PathUnescape(href)
	if err != nil || name == "" || len(name) > 1024 || path.IsAbs(name) || strings.ContainsAny(name, `\:?#`) {
		return nil
	}
	return files[path.Join(base, name)]
}

// Keep a single pathological tag (e.g. hundreds of thousands of attributes)
// from consuming the memory budget before xml.Decoder.Token can return.
type epubInput struct {
	*bufio.Reader
	left int
}

func (r *epubInput) ReadByte() (byte, error) {
	if r.left <= 0 {
		return 0, errEPUBLimit
	}
	r.left--
	return r.Reader.ReadByte()
}

// The decoder is strict XML. No DTD or external entity resolution, browser,
// network fetches, ZIP-wide inflation or unbounded recursive unmarshalling.
func walkEPUB(ctx context.Context, file *zip.File, limit int, root, namespace string, visit func([]string, xml.Token) error) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if file == nil || file.Flags&1 != 0 || (file.Method != zip.Store && file.Method != zip.Deflate) {
		return errEPUBFormat
	}
	if file.UncompressedSize64 > uint64(limit) || file.CompressedSize64 > uint64(limit+65536) {
		return errEPUBLimit
	}
	r, err := file.Open()
	if err != nil {
		return errEPUBFormat
	}
	defer r.Close()
	input := &epubInput{Reader: bufio.NewReader(io.LimitReader(r, int64(limit)+1))}
	decoder := xml.NewDecoder(input)
	decoder.Entity = xml.HTMLEntity
	var stack []string
	var found bool
	for tokens := 0; ; tokens++ {
		if err := ctx.Err(); err != nil {
			return err
		}
		if tokens > 150000 {
			return errEPUBLimit
		}
		input.left = 128 << 10
		tok, err := decoder.Token()
		if err == io.EOF && found && len(stack) == 0 {
			return ctx.Err()
		}
		if err != nil {
			if errors.Is(err, errEPUBLimit) {
				return errEPUBLimit
			}
			return errEPUBFormat
		}
		switch v := tok.(type) {
		case xml.StartElement:
			if len(stack) >= 96 || len(v.Attr) > 128 {
				return errEPUBLimit
			}
			name := strings.ToLower(v.Name.Local)
			if v.Name.Space != "" && v.Name.Space != namespace {
				name = "" // foreign extension, not a manifest/spine/body element
			}
			if namespace != epubXHTML {
				// encoding/xml permits duplicate attributes. Don't guess which
				// href, base path, idref or linear setting was intended.
				attrs := make(map[string]bool)
				for _, a := range v.Attr {
					if a.Name.Space == "" {
						if attrs[a.Name.Local] {
							return errEPUBFormat
						}
						attrs[a.Name.Local] = true
					} else if a.Name.Local == "base" && a.Name.Space == "http://www.w3.org/XML/1998/namespace" {
						return errEPUBFormat
					}
				}
			}
			if len(stack) == 0 {
				if found || name != root {
					return errEPUBFormat
				}
				found = true
			}
			stack = append(stack, name)
		case xml.CharData:
			if len(stack) == 0 {
				if len(bytes.TrimSpace(bytes.TrimPrefix(v, []byte("\xef\xbb\xbf")))) != 0 {
					return errEPUBFormat
				}
				continue
			}
		case xml.EndElement:
		default:
			continue
		}
		if err := visit(stack, tok); err != nil {
			return err
		}
		if _, end := tok.(xml.EndElement); end {
			stack = stack[:len(stack)-1]
		}
	}
}

func epubAttr(e xml.StartElement, key string) string {
	for _, a := range e.Attr {
		if a.Name.Space == "" && a.Name.Local == key {
			return a.Value
		}
	}
	return ""
}

// openEPUB borrows f until the last chapter read. Only container and package
// metadata are inflated here; each spine item is decoded solely on demand.
func openEPUB(ctx context.Context, f *os.File) (*epubBook, error) {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	files, err := epubDirectory(f)
	if err != nil {
		return nil, err
	}
	var opf *zip.File
	err = walkEPUB(ctx, files["META-INF/container.xml"], 64<<10, "container", epubOCF, func(stack []string, token xml.Token) error {
		e, ok := token.(xml.StartElement)
		if ok && opf == nil && len(stack) == 3 && stack[1] == "rootfiles" && stack[2] == "rootfile" {
			if media := epubAttr(e, "media-type"); media == "" || media == "application/oebps-package+xml" {
				opf = epubTarget(files, ".", epubAttr(e, "full-path"))
				if opf == nil {
					return errEPUBFormat
				}
			}
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	manifest := make(map[string]*zip.File)
	var spine []string
	seen := make(map[string]bool)
	err = walkEPUB(ctx, opf, maxEPUBIndex, "package", epubOPF, func(stack []string, token xml.Token) error {
		e, ok := token.(xml.StartElement)
		if ok && len(stack) == 2 && (stack[1] == "manifest" || stack[1] == "spine") {
			if seen[stack[1]] {
				return errEPUBFormat
			}
			seen[stack[1]] = true
		}
		if !ok || len(stack) != 3 {
			return nil
		}
		switch {
		case stack[1] == "manifest" && stack[2] == "item":
			id := epubAttr(e, "id")
			if _, duplicate := manifest[id]; id == "" || duplicate || len(manifest) >= maxEPUBEntries {
				return errEPUBFormat
			}
			var target *zip.File
			switch epubAttr(e, "media-type") {
			case "application/xhtml+xml", "text/html":
				target = epubTarget(files, path.Dir(opf.Name), epubAttr(e, "href"))
			}
			manifest[id] = target
		case stack[1] == "spine" && stack[2] == "itemref" && epubAttr(e, "linear") != "no":
			if len(spine) >= maxEPUBEntries {
				return errEPUBLimit
			}
			spine = append(spine, epubAttr(e, "idref"))
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	if len(spine) == 0 || len(manifest) == 0 {
		return nil, errEPUBFormat
	}
	book := &epubBook{}
	for _, id := range spine {
		book.chapters = append(book.chapters, manifest[id])
	}
	return book, nil
}
