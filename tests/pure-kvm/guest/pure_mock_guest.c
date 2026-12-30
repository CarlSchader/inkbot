#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>

/*
 * pure_mock_guest.c — Synthetic Paper Pure (Tatsu, 1404x1872) display & input
 * server running inside an isolated, unprivileged KVM guest.
 *
 * Bridges strictly bounded framed messages over virtio-serial
 * (/dev/virtio-ports/org.inkbot.pure.v1) with zero network interfaces and zero
 * host filesystem mounts.
 */

#define PURE_MAGIC_0 'P'
#define PURE_MAGIC_1 'K'
#define PURE_MAGIC_2 'V'
#define PURE_MAGIC_3 '1'
#define PURE_PROTO_VER 1

#define SCREEN_W 1404
#define SCREEN_H 1872
#define TILE_SIZE 52
#define TILES_X (SCREEN_W / TILE_SIZE) /* 27 */
#define TILES_Y (SCREEN_H / TILE_SIZE) /* 36 */

#define MAX_CONTROL_PAYLOAD 4096u
#define MAX_FRAME_ZLIB_BYTES (4u * 1024u * 1024u)
#define GESTURE_RECORD_BYTES 16u

/* Host -> Guest */
#define MSG_HELLO_REQ      0x01
#define MSG_PING           0x02
#define MSG_GESTURE        0x03
#define MSG_REQ_FULL_FRAME 0x04
#define MSG_GET_STATE      0x05
#define MSG_SHUTDOWN       0x06

/* Guest -> Host */
#define MSG_HELLO          0x81
#define MSG_PONG           0x82
#define MSG_FRAME_RECT     0x83
#define MSG_ACTIVITY       0x84
#define MSG_ACK            0x85
#define MSG_STATE          0x86
#define MSG_ERROR          0x87

/* Button hitbox in synthetic Paper Pure UI (bottom-right InkBot panel button) */
#define BTN_X0 1120
#define BTN_Y0 1660
#define BTN_X1 1360
#define BTN_Y1 1790

/* Paper white and ink colors (RGBA) */
#define BG_R 0xFA
#define BG_G 0xFA
#define BG_B 0xF8

#define FAKE_SYS_ROOT "/run/rmemu/hw/sys"

struct __attribute__((packed)) pure_hdr {
    uint8_t  magic[4];
    uint8_t  version;
    uint8_t  msg_type;
    uint16_t flags;
    uint32_t length;
};

struct __attribute__((packed)) gesture_rec {
    uint8_t  type;
    uint8_t  flags;
    uint16_t pressure;
    int32_t  x;
    int32_t  y;
    int16_t  tilt_x;
    int16_t  tilt_y;
};

struct __attribute__((packed)) rect_hdr {
    uint16_t x;
    uint16_t y;
    uint16_t w;
    uint16_t h;
    uint32_t zlen;
};

static volatile sig_atomic_t g_stop = 0;
static volatile sig_atomic_t g_shutdown_requested = 0;

static unsigned char *g_fb = NULL; /* SCREEN_W * SCREEN_H * 4 (RGBA) */
static uint8_t g_dirty[TILES_Y][TILES_X];

/* Synthetic hardware + UI state */
static int g_battery = 85;
static int g_usb_connected = 0;
static int g_marker_docked = 0;
static int g_folio_closed = 0;
static int g_power_sleep = 0;
static int g_ui_button_toggled = 0;
static int g_pen_down = 0;
static int g_pen_last_x = -1;
static int g_pen_last_y = -1;
static int g_touch_down[16];
static uint64_t g_seq = 0;
static uint64_t g_pen_events = 0;
static uint64_t g_touch_events = 0;
static uint64_t g_key_events = 0;
static uint64_t g_frames_sent = 0;
static uint64_t g_pen_pixels_drawn = 0;

static void on_signal(int sig) {
    (void)sig;
    g_stop = 1;
}

static void log_msg(const char *msg) {
    fprintf(stderr, "[pure-mock-guest] %s\n", msg);
    fflush(stderr);
}

static void write_sysfs_str(const char *rel, const char *val) {
    char path[256];
    snprintf(path, sizeof(path), "%s%s", FAKE_SYS_ROOT, rel);
    FILE *f = fopen(path, "w");
    if (!f) return;
    fputs(val, f);
    fputc('\n', f);
    fclose(f);
}

static void read_first_line(const char *path, char *buf, size_t cap) {
    buf[0] = '\0';
    FILE *f = fopen(path, "r");
    if (!f) return;
    if (fgets(buf, (int)cap, f)) {
        size_t n = strlen(buf);
        while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r')) {
            buf[--n] = '\0';
        }
    }
    fclose(f);
}

static long read_mem_total_kib(void) {
    FILE *f = fopen("/proc/meminfo", "r");
    if (!f) return -1;
    char line[128];
    long val = -1;
    while (fgets(line, sizeof(line), f)) {
        if (sscanf(line, "MemTotal: %ld kB", &val) == 1) break;
    }
    fclose(f);
    return val;
}

static void format_net_ifaces_json(char *out, size_t cap) {
    size_t pos = 0;
    pos += (size_t)snprintf(out + pos, cap - pos, "[");
    DIR *d = opendir("/sys/class/net");
    int first = 1;
    if (d) {
        struct dirent *de;
        while ((de = readdir(d)) != NULL) {
            if (de->d_name[0] == '.') continue;
            if (pos + strlen(de->d_name) + 8 >= cap) break;
            pos += (size_t)snprintf(out + pos, cap - pos, "%s\"%s\"", first ? "" : ",", de->d_name);
            first = 0;
        }
        closedir(d);
    }
    snprintf(out + pos, cap - pos, "]");
}

static void json_escape(const char *in, char *out, size_t cap) {
    size_t o = 0;
    for (size_t i = 0; in[i] && o + 2 < cap; i++) {
        unsigned char c = (unsigned char)in[i];
        if (c == '"' || c == '\\') {
            if (o + 3 >= cap) break;
            out[o++] = '\\';
            out[o++] = (char)c;
        } else if (c >= 0x20 && c < 0x7f) {
            out[o++] = (char)c;
        }
    }
    out[o] = '\0';
}

/* ---------------- Framebuffer drawing ---------------- */

static inline void mark_tile_px(int x, int y) {
    if (x < 0 || x >= SCREEN_W || y < 0 || y >= SCREEN_H) return;
    g_dirty[y / TILE_SIZE][x / TILE_SIZE] = 1;
}

static inline void put_pixel(int x, int y, uint8_t r, uint8_t g, uint8_t b) {
    if (x < 0 || x >= SCREEN_W || y < 0 || y >= SCREEN_H) return;
    size_t idx = ((size_t)y * SCREEN_W + (size_t)x) * 4u;
    if (g_fb[idx] != r || g_fb[idx + 1] != g || g_fb[idx + 2] != b || g_fb[idx + 3] != 0xFF) {
        g_fb[idx]     = r;
        g_fb[idx + 1] = g;
        g_fb[idx + 2] = b;
        g_fb[idx + 3] = 0xFF;
        mark_tile_px(x, y);
    }
}

static void fill_rect(int x0, int y0, int x1, int y1, uint8_t r, uint8_t g, uint8_t b) {
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > SCREEN_W) x1 = SCREEN_W;
    if (y1 > SCREEN_H) y1 = SCREEN_H;
    for (int y = y0; y < y1; y++) {
        for (int x = x0; x < x1; x++) {
            put_pixel(x, y, r, g, b);
        }
    }
}

static void draw_rect_border(int x0, int y0, int x1, int y1, int thick, uint8_t r, uint8_t g, uint8_t b) {
    fill_rect(x0, y0, x1, y0 + thick, r, g, b);
    fill_rect(x0, y1 - thick, x1, y1, r, g, b);
    fill_rect(x0, y0, x0 + thick, y1, r, g, b);
    fill_rect(x1 - thick, y0, x1, y1, r, g, b);
}

static void draw_disc(int cx, int cy, int radius, uint8_t r, uint8_t g, uint8_t b) {
    int r2 = radius * radius;
    for (int dy = -radius; dy <= radius; dy++) {
        for (int dx = -radius; dx <= radius; dx++) {
            if (dx * dx + dy * dy <= r2) {
                put_pixel(cx + dx, cy + dy, r, g, b);
                g_pen_pixels_drawn++;
            }
        }
    }
}

static void draw_line(int x0, int y0, int x1, int y1, int radius, uint8_t r, uint8_t g, uint8_t b) {
    int dx = abs(x1 - x0), sx = x0 < x1 ? 1 : -1;
    int dy = -abs(y1 - y0), sy = y0 < y1 ? 1 : -1;
    int err = dx + dy;
    for (;;) {
        draw_disc(x0, y0, radius, r, g, b);
        if (x0 == x1 && y0 == y1) break;
        int e2 = 2 * err;
        if (e2 >= dy) { err += dy; x0 += sx; }
        if (e2 <= dx) { err += dx; y0 += sy; }
    }
}

static void repaint_status_widgets(void) {
    /* Top status bar */
    fill_rect(0, 0, SCREEN_W, 72, 0xE8, 0xE8, 0xE4);
    fill_rect(0, 72, SCREEN_W, 76, 0x33, 0x33, 0x33);

    /* Sleep badge (top-left) */
    if (g_power_sleep) {
        fill_rect(24, 16, 184, 56, 0x11, 0x11, 0x11);
    } else {
        fill_rect(24, 16, 184, 56, 0xD0, 0xD0, 0xCC);
        draw_rect_border(24, 16, 184, 56, 3, 0x44, 0x44, 0x44);
    }

    /* Battery indicator bar (top-right: x=1240..1360, y=20..52) */
    fill_rect(1240, 20, 1360, 52, 0xFA, 0xFA, 0xF8);
    draw_rect_border(1240, 20, 1360, 52, 3, 0x22, 0x22, 0x22);
    int fill_w = (112 * g_battery) / 100;
    if (fill_w > 0) {
        uint8_t c = g_usb_connected ? 0x10 : 0x30;
        fill_rect(1244, 24, 1244 + fill_w, 48, c, c, c);
    }
}

static void repaint_ui_button(void) {
    if (g_ui_button_toggled) {
        fill_rect(BTN_X0, BTN_Y0, BTN_X1, BTN_Y1, 0x20, 0x20, 0x20);
        draw_rect_border(BTN_X0, BTN_Y0, BTN_X1, BTN_Y1, 4, 0x00, 0x00, 0x00);
    } else {
        fill_rect(BTN_X0, BTN_Y0, BTN_X1, BTN_Y1, 0xEC, 0xEC, 0xE8);
        draw_rect_border(BTN_X0, BTN_Y0, BTN_X1, BTN_Y1, 4, 0x30, 0x30, 0x30);
    }
}

static void init_mock_screen(void) {
    fill_rect(0, 0, SCREEN_W, SCREEN_H, BG_R, BG_G, BG_B);
    /* Subtle notebook rule lines in main canvas */
    for (int y = 200; y <= 1560; y += 80) {
        fill_rect(80, y, SCREEN_W - 80, y + 2, 0xDC, 0xDC, 0xD8);
    }
    repaint_status_widgets();
    repaint_ui_button();
    memset(g_dirty, 0, sizeof(g_dirty));
}

/* ---------------- Framed I/O over virtio-serial ---------------- */

static int read_exact(int fd, void *buf, size_t n) {
    unsigned char *p = (unsigned char *)buf;
    size_t got = 0;
    while (got < n && !g_stop) {
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        int pr = poll(&pfd, 1, 200);
        if (pr < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (pr == 0) continue;
        if (pfd.revents & POLLIN) {
            ssize_t r = read(fd, p + got, n - got);
            if (r < 0) {
                if (errno == EINTR || errno == EAGAIN) continue;
                return -1;
            }
            if (r == 0) {
                /* Host not connected or disconnected on virtio-serial */
                if (got == 0) {
                    struct timespec ts = { 0, 50 * 1000 * 1000 };
                    nanosleep(&ts, NULL);
                    continue;
                }
                return -2; /* mid-frame disconnect */
            }
            got += (size_t)r;
        } else if (pfd.revents & (POLLHUP | POLLERR)) {
            if (got > 0) return -2;
            struct timespec ts = { 0, 50 * 1000 * 1000 };
            nanosleep(&ts, NULL);
        }
    }
    return got == n ? 0 : -1;
}

static int write_exact(int fd, const void *buf, size_t n) {
    const unsigned char *p = (const unsigned char *)buf;
    size_t sent = 0;
    while (sent < n && !g_stop) {
        ssize_t w = write(fd, p + sent, n - sent);
        if (w < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN) {
                struct pollfd pfd = { .fd = fd, .events = POLLOUT };
                poll(&pfd, 1, 200);
                continue;
            }
            return -1;
        }
        if (w == 0) return -1;
        sent += (size_t)w;
    }
    return sent == n ? 0 : -1;
}

static int send_msg(int fd, uint8_t msg_type, const void *payload, uint32_t length) {
    struct pure_hdr hdr = {
        .magic = { PURE_MAGIC_0, PURE_MAGIC_1, PURE_MAGIC_2, PURE_MAGIC_3 },
        .version = PURE_PROTO_VER,
        .msg_type = msg_type,
        .flags = 0,
        .length = length,
    };
    if (write_exact(fd, &hdr, sizeof(hdr)) != 0) return -1;
    if (length > 0 && write_exact(fd, payload, length) != 0) return -1;
    return 0;
}

static int send_json(int fd, uint8_t msg_type, const char *json) {
    size_t len = strlen(json);
    if (len > MAX_CONTROL_PAYLOAD) len = MAX_CONTROL_PAYLOAD;
    return send_msg(fd, msg_type, json, (uint32_t)len);
}

static int send_frame_rect(int fd, uint16_t x, uint16_t y, uint16_t w, uint16_t h) {
    if (w == 0 || h == 0 || (uint32_t)x + w > SCREEN_W || (uint32_t)y + h > SCREEN_H) {
        return -1;
    }
    size_t raw_len = (size_t)w * (size_t)h * 4u;
    unsigned char *raw = (unsigned char *)malloc(raw_len);
    if (!raw) return -1;
    for (uint16_t row = 0; row < h; row++) {
        const unsigned char *src = g_fb + (((size_t)(y + row) * SCREEN_W) + x) * 4u;
        memcpy(raw + (size_t)row * w * 4u, src, (size_t)w * 4u);
    }
    uLongf zlen = compressBound((uLong)raw_len);
    unsigned char *pkt = (unsigned char *)malloc(sizeof(struct rect_hdr) + zlen);
    if (!pkt) {
        free(raw);
        return -1;
    }
    int zrc = compress2(pkt + sizeof(struct rect_hdr), &zlen, raw, (uLong)raw_len, 1);
    free(raw);
    if (zrc != Z_OK || zlen > MAX_FRAME_ZLIB_BYTES) {
        free(pkt);
        return -1;
    }
    struct rect_hdr rh = {
        .x = x,
        .y = y,
        .w = w,
        .h = h,
        .zlen = (uint32_t)zlen,
    };
    memcpy(pkt, &rh, sizeof(rh));
    int rc = send_msg(fd, MSG_FRAME_RECT, pkt, (uint32_t)(sizeof(rh) + zlen));
    free(pkt);
    if (rc == 0) g_frames_sent++;
    return rc;
}

static int flush_dirty_rects(int fd) {
    int min_tx = TILES_X, min_ty = TILES_Y, max_tx = -1, max_ty = -1;
    for (int ty = 0; ty < TILES_Y; ty++) {
        for (int tx = 0; tx < TILES_X; tx++) {
            if (g_dirty[ty][tx]) {
                if (tx < min_tx) min_tx = tx;
                if (ty < min_ty) min_ty = ty;
                if (tx > max_tx) max_tx = tx;
                if (ty > max_ty) max_ty = ty;
            }
        }
    }
    if (max_tx < 0) return 0;
    memset(g_dirty, 0, sizeof(g_dirty));
    if (send_msg(fd, MSG_ACTIVITY, NULL, 0) != 0) return -1;
    uint16_t x = (uint16_t)(min_tx * TILE_SIZE);
    uint16_t y = (uint16_t)(min_ty * TILE_SIZE);
    uint16_t w = (uint16_t)((max_tx - min_tx + 1) * TILE_SIZE);
    uint16_t h = (uint16_t)((max_ty - min_ty + 1) * TILE_SIZE);
    if (send_frame_rect(fd, x, y, w, h) != 0) return -1;
    return 1;
}

static void build_state_json(char *buf, size_t cap, int include_hello_fields) {
    char kernel_raw[128], kernel[160];
    char model_raw[128], model[160];
    char bat_sysfs_raw[32], bat_sysfs[64];
    char net_json[256];
    read_first_line("/proc/sys/kernel/osrelease", kernel_raw, sizeof(kernel_raw));
    read_first_line(FAKE_SYS_ROOT "/devices/soc0/machine", model_raw, sizeof(model_raw));
    read_first_line(FAKE_SYS_ROOT "/class/power_supply/max77818_battery/capacity", bat_sysfs_raw, sizeof(bat_sysfs_raw));
    json_escape(kernel_raw, kernel, sizeof(kernel));
    json_escape(model_raw, model, sizeof(model));
    json_escape(bat_sysfs_raw, bat_sysfs, sizeof(bat_sysfs));
    format_net_ifaces_json(net_json, sizeof(net_json));
    long mem_kib = read_mem_total_kib();
    long vcpus = sysconf(_SC_NPROCESSORS_ONLN);
    int cgroup_ok = (access("/sys/fs/cgroup/cgroup.controllers", R_OK) == 0);
    int binfmt_ok = (access("/proc/sys/fs/binfmt_misc/status", R_OK) == 0);
    int fake_sysfs_ok = (strcmp(model_raw, "reMarkable Tatsu") == 0);

    if (include_hello_fields) {
        snprintf(buf, cap,
            "{\"protocol\":%d,\"model\":\"%s\",\"mode\":\"mock-kvm\","
            "\"width\":%d,\"height\":%d,\"dpi\":226,\"bpp\":24,"
            "\"kernel\":\"%s\",\"net_ifaces\":%s,\"mem_total_kib\":%ld,"
            "\"vcpus\":%ld,\"cgroup_isolated\":%s,\"binfmt_misc_ready\":%s,"
            "\"fake_sysfs_ok\":%s}",
            PURE_PROTO_VER, model, SCREEN_W, SCREEN_H, kernel, net_json,
            mem_kib, vcpus, cgroup_ok ? "true" : "false",
            binfmt_ok ? "true" : "false", fake_sysfs_ok ? "true" : "false");
    } else {
        snprintf(buf, cap,
            "{\"seq\":%llu,\"model\":\"%s\",\"kernel\":\"%s\",\"net_ifaces\":%s,"
            "\"mem_total_kib\":%ld,\"vcpus\":%ld,\"cgroup_isolated\":%s,"
            "\"binfmt_misc_ready\":%s,\"fake_sysfs_ok\":%s,"
            "\"battery\":%d,\"battery_sysfs\":\"%s\",\"usb_connected\":%s,"
            "\"marker_docked\":%s,\"folio_closed\":%s,\"power_sleep\":%s,"
            "\"ui_button_toggled\":%s,\"pen_events\":%llu,\"touch_events\":%llu,"
            "\"key_events\":%llu,\"frames_sent\":%llu,\"pen_pixels_drawn\":%llu}",
            (unsigned long long)g_seq, model, kernel, net_json, mem_kib, vcpus,
            cgroup_ok ? "true" : "false", binfmt_ok ? "true" : "false",
            fake_sysfs_ok ? "true" : "false", g_battery, bat_sysfs,
            g_usb_connected ? "true" : "false", g_marker_docked ? "true" : "false",
            g_folio_closed ? "true" : "false", g_power_sleep ? "true" : "false",
            g_ui_button_toggled ? "true" : "false",
            (unsigned long long)g_pen_events, (unsigned long long)g_touch_events,
            (unsigned long long)g_key_events, (unsigned long long)g_frames_sent,
            (unsigned long long)g_pen_pixels_drawn);
    }
}

static int handle_gesture(int fd, const struct gesture_rec *r) {
    g_seq++;
    int dirty_sent = 0;
    char ack[512];

    switch (r->type) {
    case 'P': {
        g_pen_events++;
        int in_range = (r->flags & 1) != 0;
        int touching = (r->flags & 2) != 0;
        int eraser   = (r->flags & 4) != 0;
        int px = r->x / 8;
        int py = r->y / 8;
        if (px < 0) px = 0;
        if (px >= SCREEN_W) px = SCREEN_W - 1;
        if (py < 0) py = 0;
        if (py >= SCREEN_H) py = SCREEN_H - 1;
        if (in_range && touching) {
            int radius = 2 + (r->pressure > 3000 ? 2 : (r->pressure > 1500 ? 1 : 0));
            uint8_t cr = eraser ? BG_R : 0x00;
            uint8_t cg = eraser ? BG_G : 0x00;
            uint8_t cb = eraser ? BG_B : 0x00;
            if (g_pen_down && g_pen_last_x >= 0) {
                draw_line(g_pen_last_x, g_pen_last_y, px, py, radius, cr, cg, cb);
            } else {
                draw_disc(px, py, radius, cr, cg, cb);
            }
            g_pen_down = 1;
            g_pen_last_x = px;
            g_pen_last_y = py;
        } else {
            g_pen_down = 0;
            g_pen_last_x = -1;
            g_pen_last_y = -1;
        }
        dirty_sent = flush_dirty_rects(fd);
        if (dirty_sent < 0) return -1;
        snprintf(ack, sizeof(ack),
                 "{\"op\":\"P\",\"seq\":%llu,\"x\":%d,\"y\":%d,\"touching\":%s,\"dirty_rects\":%d}",
                 (unsigned long long)g_seq, px, py, (in_range && touching) ? "true" : "false", dirty_sent);
        return send_json(fd, MSG_ACK, ack);
    }
    case 'T': {
        g_touch_events++;
        int slot = r->flags & 0x0F;
        int down = (r->flags & 16) != 0;
        int tx = r->x / 8;
        int ty = r->y / 8;
        if (down && !g_touch_down[slot]) {
            if (tx >= BTN_X0 && tx < BTN_X1 && ty >= BTN_Y0 && ty < BTN_Y1) {
                g_ui_button_toggled = !g_ui_button_toggled;
                repaint_ui_button();
            }
        }
        g_touch_down[slot] = down;
        dirty_sent = flush_dirty_rects(fd);
        if (dirty_sent < 0) return -1;
        snprintf(ack, sizeof(ack),
                 "{\"op\":\"T\",\"seq\":%llu,\"slot\":%d,\"down\":%s,\"ui_button_toggled\":%s,\"dirty_rects\":%d}",
                 (unsigned long long)g_seq, slot, down ? "true" : "false",
                 g_ui_button_toggled ? "true" : "false", dirty_sent);
        return send_json(fd, MSG_ACK, ack);
    }
    case 'K': {
        g_key_events++;
        int code = r->x / 8;
        int pressed = (r->flags & 1) != 0;
        if (code == 116 && pressed) { /* KEY_POWER */
            g_power_sleep = !g_power_sleep;
            repaint_status_widgets();
        }
        dirty_sent = flush_dirty_rects(fd);
        if (dirty_sent < 0) return -1;
        snprintf(ack, sizeof(ack),
                 "{\"op\":\"K\",\"seq\":%llu,\"code\":%d,\"pressed\":%s,\"power_sleep\":%s,\"dirty_rects\":%d}",
                 (unsigned long long)g_seq, code, pressed ? "true" : "false",
                 g_power_sleep ? "true" : "false", dirty_sent);
        return send_json(fd, MSG_ACK, ack);
    }
    case 'S': {
        int code = r->x / 8;
        int val = (r->flags & 1) != 0;
        if (code == 0) g_folio_closed = val; /* SW_LID */
        snprintf(ack, sizeof(ack),
                 "{\"op\":\"S\",\"seq\":%llu,\"code\":%d,\"folio_closed\":%s}",
                 (unsigned long long)g_seq, code, g_folio_closed ? "true" : "false");
        return send_json(fd, MSG_ACK, ack);
    }
    case 'M': {
        g_marker_docked = (r->flags & 1) != 0;
        write_sysfs_str("/nfc/status/device_state", g_marker_docked ? "DEVICE_DOCKED" : "DEVICE_UNDOCKED");
        write_sysfs_str("/class/power_supply/nfc-marker-battery/online", g_marker_docked ? "1" : "0");
        write_sysfs_str("/class/power_supply/nfc-marker-battery/present", g_marker_docked ? "1" : "0");
        write_sysfs_str("/class/power_supply/nfc-marker-battery/status", g_marker_docked ? "Charging" : "Discharging");
        snprintf(ack, sizeof(ack),
                 "{\"op\":\"M\",\"seq\":%llu,\"marker_docked\":%s}",
                 (unsigned long long)g_seq, g_marker_docked ? "true" : "false");
        return send_json(fd, MSG_ACK, ack);
    }
    case 'C': {
        g_usb_connected = (r->flags & 1) != 0;
        write_sysfs_str("/class/power_supply/max77818-charger/online", g_usb_connected ? "1" : "0");
        write_sysfs_str("/class/power_supply/max77818-charger/status", g_usb_connected ? "Charging" : "Not charging");
        write_sysfs_str("/class/power_supply/max77963-charger/online", g_usb_connected ? "1" : "0");
        write_sysfs_str("/class/power_supply/max77818_battery/status",
                        g_usb_connected ? (g_battery >= 100 ? "Full" : "Charging") : "Discharging");
        repaint_status_widgets();
        dirty_sent = flush_dirty_rects(fd);
        if (dirty_sent < 0) return -1;
        snprintf(ack, sizeof(ack),
                 "{\"op\":\"C\",\"seq\":%llu,\"usb_connected\":%s,\"dirty_rects\":%d}",
                 (unsigned long long)g_seq, g_usb_connected ? "true" : "false", dirty_sent);
        return send_json(fd, MSG_ACK, ack);
    }
    case 'B': {
        int pct = r->x / 8;
        if (pct < 0) pct = 0;
        if (pct > 100) pct = 100;
        g_battery = pct;
        char cbuf[16];
        snprintf(cbuf, sizeof(cbuf), "%d", g_battery);
        write_sysfs_str("/class/power_supply/max77818_battery/capacity", cbuf);
        repaint_status_widgets();
        dirty_sent = flush_dirty_rects(fd);
        if (dirty_sent < 0) return -1;
        snprintf(ack, sizeof(ack),
                 "{\"op\":\"B\",\"seq\":%llu,\"battery\":%d,\"dirty_rects\":%d}",
                 (unsigned long long)g_seq, g_battery, dirty_sent);
        return send_json(fd, MSG_ACK, ack);
    }
    default:
        return send_json(fd, MSG_ERROR, "{\"error\":\"unknown_gesture_op\"}");
    }
}

int main(int argc, char **argv) {
    const char *port_path = (argc > 1) ? argv[1] : "/dev/virtio-ports/org.inkbot.pure.v1";

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    signal(SIGPIPE, SIG_IGN);

    g_fb = (unsigned char *)calloc(SCREEN_W * SCREEN_H, 4u);
    if (!g_fb) {
        log_msg("failed to allocate 1404x1872 RGBA framebuffer");
        return 1;
    }
    init_mock_screen();

    int fd = -1;
    for (int attempt = 0; attempt < 100 && !g_stop; attempt++) {
        fd = open(port_path, O_RDWR | O_CLOEXEC);
        if (fd >= 0) break;
        struct timespec ts = { 0, 100 * 1000 * 1000 };
        nanosleep(&ts, NULL);
    }
    if (fd < 0) {
        fprintf(stderr, "[pure-mock-guest] cannot open %s: %s\n", port_path, strerror(errno));
        free(g_fb);
        return 1;
    }

    fprintf(stderr, "[pure-mock-guest] ready on %s (1404x1872 RGBA mock Paper Pure)\n", port_path);
    fflush(stderr);

    unsigned char payload[MAX_CONTROL_PAYLOAD];
    char json_buf[MAX_CONTROL_PAYLOAD];

    while (!g_stop && !g_shutdown_requested) {
        struct pure_hdr hdr;
        int rc = read_exact(fd, &hdr, sizeof(hdr));
        if (rc == -2) {
            /* Mid-frame disconnect from host; stay alive waiting for reconnect */
            continue;
        }
        if (rc != 0) break;

        if (hdr.magic[0] != PURE_MAGIC_0 || hdr.magic[1] != PURE_MAGIC_1 ||
            hdr.magic[2] != PURE_MAGIC_2 || hdr.magic[3] != PURE_MAGIC_3 ||
            hdr.version != PURE_PROTO_VER) {
            send_json(fd, MSG_ERROR, "{\"error\":\"bad_header\"}");
            continue;
        }
        if (hdr.length > MAX_CONTROL_PAYLOAD) {
            send_json(fd, MSG_ERROR, "{\"error\":\"payload_too_large\"}");
            break;
        }
        if (hdr.length > 0) {
            if (read_exact(fd, payload, hdr.length) != 0) continue;
        }

        switch (hdr.msg_type) {
        case MSG_HELLO_REQ:
            build_state_json(json_buf, sizeof(json_buf), 1);
            if (send_json(fd, MSG_HELLO, json_buf) != 0) break;
            if (send_frame_rect(fd, 0, 0, SCREEN_W, SCREEN_H) != 0) break;
            break;

        case MSG_PING:
            if (hdr.length > 64) {
                send_json(fd, MSG_ERROR, "{\"error\":\"ping_too_large\"}");
            } else {
                send_msg(fd, MSG_PONG, payload, hdr.length);
            }
            break;

        case MSG_GESTURE:
            if (hdr.length != GESTURE_RECORD_BYTES) {
                send_json(fd, MSG_ERROR, "{\"error\":\"invalid_gesture_len\"}");
            } else {
                struct gesture_rec rec;
                memcpy(&rec, payload, sizeof(rec));
                handle_gesture(fd, &rec);
            }
            break;

        case MSG_REQ_FULL_FRAME:
            send_frame_rect(fd, 0, 0, SCREEN_W, SCREEN_H);
            break;

        case MSG_GET_STATE:
            build_state_json(json_buf, sizeof(json_buf), 0);
            send_json(fd, MSG_STATE, json_buf);
            break;

        case MSG_SHUTDOWN:
            send_json(fd, MSG_ACK, "{\"op\":\"SHUTDOWN\",\"ok\":true}");
            g_shutdown_requested = 1;
            break;

        default:
            send_json(fd, MSG_ERROR, "{\"error\":\"unknown_msg_type\"}");
            break;
        }
    }

    log_msg("exiting cleanly");
    close(fd);
    free(g_fb);
    return 0;
}
