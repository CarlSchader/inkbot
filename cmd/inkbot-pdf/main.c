// One-shot PDFium adapter. Only the already-open, read-only PDF on fd 3
// crosses the process boundary. No filesystem paths, JS or form callbacks.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <math.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef PDFIUM_LIBRARY
#define PDFIUM_LIBRARY "/usr/lib/libpdfium.so"
#endif

// Public C ABI: pdfium.googlesource.com/pdfium/+/main/public/{fpdfview,fpdf_text}.h
// Resolve against the installed library, not a specific firmware SDK.
typedef struct {
    unsigned long length;
    int (*read)(void *, unsigned long, unsigned char *, unsigned long);
    void *user;
} FileAccess;

#define LOAD(type, name, args)                                      \
    type (*name) args = (type (*) args)dlsym(lib, #name);           \
    if (!name) return UNAVAILABLE

enum { INVALID = 2, UNAVAILABLE = 3, PROTECTED = 4, SCALE = 1000000,
       MAX_CHARS = 65536, MAX_DIM = 1536, MAX_PIXELS = 1200000 };

static int limit(int resource, rlim_t value) {
    struct rlimit r = { value, value };
    return setrlimit(resource, &r);
}

static int isolate(void) {
    alarm(5);
    // Keep the zero file-size limit, but return EFBIG instead of dying on
    // incidental file writes (e.g. an emulated ARM CPU information memfd).
    if (signal(SIGXFSZ, SIG_IGN) == SIG_ERR) return 0;
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0)) return 0;
    if (geteuid() == 0 && (setgroups(0, NULL) || setgid(65534) || setuid(65534))) return 0;
    return getuid() != 0 && geteuid() != 0 && !prctl(PR_SET_DUMPABLE, 0, 0, 0, 0)
        && !limit(RLIMIT_CORE, 0) && !limit(RLIMIT_FSIZE, 0) && !limit(RLIMIT_CPU, 3)
        && !limit(RLIMIT_AS, 256UL << 20) && !limit(RLIMIT_NOFILE, 32) && !limit(RLIMIT_NPROC, 0);
}

static int read_block(void *user, unsigned long offset, unsigned char *buf, unsigned long n) {
    const FileAccess *file = user;
    if (offset > file->length || n > file->length - offset) return 0;
    return pread(3, buf, n, (off_t)offset) == (ssize_t)n;
}

static int number(const char *str, int max) {
    char *end;
    errno = 0;
    long n = strtol(str, &end, 10);
    if (errno || end == str || *end || n < 0 || n > max) exit(INVALID);
    return (int)n;
}

int main(int argc, char **argv) {
    // No args = page count. Else page, image grant, and integer millionths
    // of the displayed page from its top left. Round crop edges inward.
    if (argc != 1 && argc != 7) return INVALID;
    if (!isolate()) return UNAVAILABLE;
    struct stat st;
    if (fstat(3, &st) || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > (256L << 20)
        || (fcntl(3, F_GETFL) & O_ACCMODE) != O_RDONLY) return INVALID;
    FileAccess file = { (unsigned long)st.st_size, read_block, &file };
    void *lib = dlopen(PDFIUM_LIBRARY, RTLD_NOW | RTLD_LOCAL);
    if (!lib) return UNAVAILABLE;
    LOAD(void, FPDF_InitLibrary, (void));
    LOAD(void *, FPDF_LoadCustomDocument, (FileAccess *, const char *));
    LOAD(int, FPDF_GetSecurityHandlerRevision, (void *));
    LOAD(int, FPDF_GetPageCount, (void *));
    FPDF_InitLibrary();
    void *doc = FPDF_LoadCustomDocument(&file, NULL);
    if (!doc) return INVALID;
    if (FPDF_GetSecurityHandlerRevision(doc) != -1) return PROTECTED;
    int count = FPDF_GetPageCount(doc);
    if (count <= 0 || count > 1000000) return INVALID;

    // Little-endian uint32s on the supported Linux ARM/x86 targets:
    // pages, text codepoints, bitmap width and height; then UTF-32 and BGRx.
    uint32_t header[4] = { (uint32_t)count, 0, 0, 0 };
    if (argc == 1) return fwrite(header, sizeof(header), 1, stdout) == 1 ? 0 : INVALID;
    int index = number(argv[1], count) - 1, render = number(argv[2], 1);
    int l = number(argv[3], SCALE), t = number(argv[4], SCALE);
    int r = number(argv[5], SCALE), b = number(argv[6], SCALE);
    if (index < 0 || r <= l || b <= t) return INVALID;
    LOAD(void *, FPDF_LoadPage, (void *, int));
    LOAD(void *, FPDFText_LoadPage, (void *));
    LOAD(int, FPDFText_CountChars, (void *));
    LOAD(unsigned, FPDFText_GetUnicode, (void *, int));
    LOAD(int, FPDFText_GetCharBox, (void *, int, double *, double *, double *, double *));
    LOAD(int, FPDF_DeviceToPage, (void *, int, int, int, int, int, int, int, double *, double *));
    void *page = FPDF_LoadPage(doc, index);
    if (!page) return INVALID;
    void *text = FPDFText_LoadPage(page);
    if (!text) return INVALID;
    int n = FPDFText_CountChars(text);
    if (n < 0 || n > MAX_CHARS) return INVALID;
    // DeviceToPage accounts for the PDF's CropBox and intrinsic rotation.
    double x0, y0, x1, y1;
    if (!FPDF_DeviceToPage(page, 0, 0, SCALE, SCALE, 0, l, t, &x0, &y0) ||
        !FPDF_DeviceToPage(page, 0, 0, SCALE, SCALE, 0, r, b, &x1, &y1) ||
        !isfinite(x0) || !isfinite(y0) || !isfinite(x1) || !isfinite(y1)) return INVALID;
    double xmin = fmin(x0, x1), xmax = fmax(x0, x1);
    double ymin = fmin(y0, y1), ymax = fmax(y0, y1);
    static uint32_t chars[MAX_CHARS];
    int gap = 0;
    for (int i = 0; i < n; i++) {
        unsigned c = FPDFText_GetUnicode(text, i);
        if (!c) continue;
        double left, right, bottom, top;
        if (c > 32 && (!FPDFText_GetCharBox(text, i, &left, &right, &bottom, &top) ||
            !(left >= xmin && right <= xmax && bottom >= ymin && top <= ymax))) {
            gap = 1;
            continue;
        }
        if (gap) chars[header[1]++] = '\n';
        gap = 0;
        chars[header[1]++] = c;
    }

    unsigned char *pixels = NULL;
    if (render) {
        LOAD(double, FPDF_GetPageWidth, (void *));
        LOAD(double, FPDF_GetPageHeight, (void *));
        LOAD(void *, FPDFBitmap_CreateEx, (int, int, int, void *, int));
        LOAD(void, FPDF_RenderPageBitmap, (void *, void *, int, int, int, int, int, int));
        double w = FPDF_GetPageWidth(page), h = FPDF_GetPageHeight(page);
        if (!(w >= 1 && w <= 100000 && h >= 1 && h <= 100000)) return INVALID;
        double cw = w * (r - l) / SCALE, ch = h * (b - t) / SCALE;
        double scale = fmin(4096.0 / fmax(w, h),
                            fmin(MAX_DIM / fmax(cw, ch), sqrt(MAX_PIXELS / (cw * ch))));
        int sw = (int)(w * scale), sh = (int)(h * scale);
        int x = (int)ceil((double)sw * l / SCALE), y = (int)ceil((double)sh * t / SCALE);
        int width = (int)((double)sw * r / SCALE) - x;
        int height = (int)((double)sh * b / SCALE) - y;
        if (width <= 0 || height <= 0 || width > MAX_DIM || height > MAX_DIM ||
            width * height > MAX_PIXELS) return INVALID;
        pixels = malloc((size_t)width * height * 4);
        if (!pixels) return INVALID;
        memset(pixels, 255, (size_t)width * height * 4);
        void *bitmap = FPDFBitmap_CreateEx(width, height, 3 /* BGRx */, pixels, width * 4);
        if (!bitmap) return INVALID;
        FPDF_RenderPageBitmap(bitmap, page, -x, -y, sw, sh, 0, 0);
        header[2] = width;
        header[3] = height;
    }
    // This helper processes exactly one request and exits; no persistent
    // library state, callbacks or document contents survive the process.
    if (fwrite(header, sizeof(header), 1, stdout) != 1 ||
        fwrite(chars, 4, header[1], stdout) != header[1] ||
        (pixels && fwrite(pixels, 4, header[2] * header[3], stdout) != header[2] * header[3])) return INVALID;
    return fflush(stdout) == 0 ? 0 : INVALID;
}
