#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <dirent.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

/*
 * pure_rmemud_bridge.c — Zero-TCP hardware hub & PUREKVM1 virtio-serial bridge
 * for real Paper Pure (Tatsu) userspace inside an isolated, unprivileged KVM guest.
 *
 * Security & ABI invariants:
 * - Zero AF_INET / AF_INET6 sockets (no TCP :8888, no SSH).
 * - Listens ONLY on guest-private AF_UNIX sockets (/run/rmemu/display.sock,
 *   /run/rmemu/input.sock) and feeds /dev/input/event0..3 FIFOs + /run/rmemu/state.
 * - Bridges display rects ('F') and activity ticks ('A') from rmemu-shim.so (fb.c)
 *   to host over /dev/virtio-ports/org.inkbot.pure.v1 using strictly bounded PUREKVM1
 *   framing (validating geometry <= 1404x1872 and zlen <= 4 MiB before forwarding).
 * - Bridges host 16-byte ppemu gesture records ('P','T','K','S','M','C','B') into
 *   evdev input_event streams, fake sysfs updates (/run/rmemu/hw/sys), and uevents.
 */

#define PURE_MAGIC_0 'P'
#define PURE_MAGIC_1 'K'
#define PURE_MAGIC_2 'V'
#define PURE_MAGIC_3 '1'
#define PURE_PROTO_VER 1

#define SCREEN_W 1404
#define SCREEN_H 1872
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

#define RMEMU_RUN          "/run/rmemu"
#define RMEMU_DISPLAY_SOCK RMEMU_RUN "/display.sock"
#define RMEMU_INPUT_SOCK   RMEMU_RUN "/input.sock"
#define RMEMU_STATE_FILE   RMEMU_RUN "/state"
#define RMEMU_BOOT_STATUS  RMEMU_RUN "/boot_status"
#define FAKE_SYS           RMEMU_RUN "/hw/sys"
#define RMEMU_STATE_MAGIC  0x524d4555u

enum { DEV_BUTTONS, DEV_PEN, DEV_TOUCH, DEV_HALL, NDEV };
#define DEV_UEVENT 0xfe
#define PEN_SCALE 10

/* Shared ABI with aarch64 rmemu-shim.so (verified identical on x86_64 and aarch64 LP64) */
struct shared_state {
    uint32_t magic;
    unsigned char key[NDEV][KEY_MAX / 8 + 1];
    unsigned char sw[NDEV][SW_MAX / 8 + 1];
};

_Static_assert(KEY_MAX == 0x2ff, "KEY_MAX ABI mismatch with rmemu-shim.so");
_Static_assert(SW_MAX == 0x11, "SW_MAX ABI mismatch with rmemu-shim.so");
_Static_assert(sizeof(struct input_event) == 24, "input_event ABI mismatch");
_Static_assert(sizeof(struct shared_state) == 400, "shared_state ABI mismatch");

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

_Static_assert(sizeof(struct pure_hdr) == 12, "pure_hdr must be 12 bytes");
_Static_assert(sizeof(struct gesture_rec) == 16, "gesture_rec must be 16 bytes");
_Static_assert(sizeof(struct rect_hdr) == 12, "rect_hdr must be 12 bytes");

#define MAXC 64
#define MAX_DISPLAY_BUF (13u + MAX_FRAME_ZLIB_BYTES + 65536u)

enum { C_FREE, C_DISPLAY, C_READER, C_PENDING };
struct conn {
    int fd;
    int kind;
    int dev;
    unsigned char *buf;
    size_t len;
    size_t cap;
};

static struct conn conns[MAXC];
static struct shared_state *g_state = NULL;
static volatile sig_atomic_t g_stop = 0;

static int g_vfd = -1;
static int g_host_up = 0;
static int g_host_hello_sent = 0;
static unsigned char g_vin[sizeof(struct pure_hdr) + MAX_CONTROL_PAYLOAD];
static size_t g_vin_len = 0;

static int g_battery = 85;
static int g_plugged = 0;
static int g_marker_docked = 0;
static int g_marker_capacity = 82;
static int g_folio_closed = 0;
static uint64_t g_seq = 0;
static uint64_t g_frames_relayed = 0;
static uint64_t g_activity_relayed = 0;

static int g_slot_ids[16];
static int g_next_tracking = 1;
static int g_fifo_fd[NDEV] = { -1, -1, -1, -1 };
static struct input_event g_batch[NDEV][64];
static int g_nbatch[NDEV];

#define LOG(...) do { fprintf(stderr, "[pure-rmemud-bridge] " __VA_ARGS__); fputc('\n', stderr); fflush(stderr); } while (0)

static const char *dev_path(int i) {
    static const char *const p[NDEV] = {
        "/dev/input/event0",
        "/dev/input/event1",
        "/dev/input/event2",
        "/dev/input/event3",
    };
    return (i >= 0 && i < NDEV) ? p[i] : p[0];
}

static void on_signal(int sig) {
    (void)sig;
    g_stop = 1;
}

/* ---------------- Helpers ---------------- */

static void read_first_line(const char *path, char *buf, size_t cap) {
    buf[0] = '\0';
    FILE *f = fopen(path, "r");
    if (!f) return;
    if (fgets(buf, (int)cap, f)) {
        size_t n = strlen(buf);
        while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r')) buf[--n] = '\0';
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

/* ---------------- AF_UNIX socket management ---------------- */

static int listen_unix(const char *path) {
    unlink(path);
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) {
        LOG("socket(%s) failed: %s", path, strerror(errno));
        exit(1);
    }
    struct sockaddr_un a;
    memset(&a, 0, sizeof(a));
    a.sun_family = AF_UNIX;
    snprintf(a.sun_path, sizeof(a.sun_path), "%s", path);
    if (bind(fd, (struct sockaddr *)&a, sizeof(a)) || listen(fd, 16)) {
        LOG("cannot listen on %s: %s", path, strerror(errno));
        exit(1);
    }
    chmod(path, 0666);
    return fd;
}

static struct conn *add_conn(int fd, int kind) {
    for (int i = 0; i < MAXC; i++) {
        if (conns[i].kind == C_FREE) {
            conns[i] = (struct conn){ .fd = fd, .kind = kind, .dev = -1, .buf = NULL, .len = 0, .cap = 0 };
            return &conns[i];
        }
    }
    close(fd);
    return NULL;
}

static void drop_conn(struct conn *c) {
    if (c->kind == C_DISPLAY) LOG("display disconnected");
    close(c->fd);
    free(c->buf);
    *c = (struct conn){ .kind = C_FREE, .fd = -1, .dev = -1 };
}

static int send_all_sock(int fd, const void *buf, size_t n) {
    const char *p = (const char *)buf;
    while (n > 0) {
        ssize_t w = send(fd, p, n, MSG_NOSIGNAL);
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) return -1;
        p += w;
        n -= (size_t)w;
    }
    return 0;
}

static struct conn *find_display(void) {
    for (int i = 0; i < MAXC; i++) {
        if (conns[i].kind == C_DISPLAY) return &conns[i];
    }
    return NULL;
}

/* ---------------- virtio-serial PUREKVM1 transport ---------------- */

static void host_disconnect(void) {
    if (g_host_up) LOG("host disconnected from virtio-serial");
    g_host_up = 0;
    g_host_hello_sent = 0;
    g_vin_len = 0;
}

static int vport_write_all(const void *buf, size_t n) {
    if (!g_host_up || g_vfd < 0) return -1;
    const unsigned char *p = (const unsigned char *)buf;
    size_t sent = 0;
    while (sent < n && !g_stop) {
        struct pollfd pfd = { .fd = g_vfd, .events = POLLOUT, .revents = 0 };
        int pr = poll(&pfd, 1, 5000);
        if (pr < 0) {
            if (errno == EINTR) continue;
            host_disconnect();
            return -1;
        }
        if (pr == 0) continue;
        if (pfd.revents & (POLLHUP | POLLERR | POLLNVAL)) {
            host_disconnect();
            return -1;
        }
        ssize_t w = write(g_vfd, p + sent, n - sent);
        if (w < 0) {
            if (errno == EINTR || errno == EAGAIN) continue;
            host_disconnect();
            return -1;
        }
        if (w == 0) {
            host_disconnect();
            return -1;
        }
        sent += (size_t)w;
    }
    return sent == n ? 0 : -1;
}

static int vport_send_msg(uint8_t msg_type, const void *payload, uint32_t len) {
    struct pure_hdr hdr;
    hdr.magic[0] = PURE_MAGIC_0;
    hdr.magic[1] = PURE_MAGIC_1;
    hdr.magic[2] = PURE_MAGIC_2;
    hdr.magic[3] = PURE_MAGIC_3;
    hdr.version = PURE_PROTO_VER;
    hdr.msg_type = msg_type;
    hdr.flags = 0;
    hdr.length = len;
    if (vport_write_all(&hdr, sizeof(hdr)) != 0) return -1;
    if (len > 0 && payload != NULL) {
        if (vport_write_all(payload, len) != 0) return -1;
    }
    return 0;
}

static int vport_send_json(uint8_t msg_type, const char *json) {
    size_t n = strlen(json);
    if (n > MAX_CONTROL_PAYLOAD) n = MAX_CONTROL_PAYLOAD;
    return vport_send_msg(msg_type, json, (uint32_t)n);
}

/* ---------------- Fake hardware / evdev input injection ---------------- */

static void emit(int dev, int type, int code, int value) {
    if (g_nbatch[dev] < 64) {
        g_batch[dev][g_nbatch[dev]++] = (struct input_event){
            .type = (uint16_t)type,
            .code = (uint16_t)code,
            .value = value,
        };
    }
}

static void fifo_send(int dev, const void *buf, size_t n) {
    if (g_fifo_fd[dev] < 0) {
        g_fifo_fd[dev] = open(dev_path(dev), O_WRONLY | O_NONBLOCK | O_CLOEXEC);
    }
    if (g_fifo_fd[dev] < 0) return;
    if (write(g_fifo_fd[dev], buf, n) < 0 && errno != EAGAIN) {
        close(g_fifo_fd[dev]);
        g_fifo_fd[dev] = -1;
    }
}

static void flush_dev(int dev) {
    emit(dev, EV_SYN, SYN_REPORT, 0);
    struct timeval tv;
    gettimeofday(&tv, NULL);
    for (int i = 0; i < g_nbatch[dev]; i++) g_batch[dev][i].time = tv;
    size_t n = sizeof(g_batch[dev][0]) * (size_t)g_nbatch[dev];
    fifo_send(dev, g_batch[dev], n);
    for (int i = 0; i < MAXC; i++) {
        struct conn *c = &conns[i];
        if (c->kind != C_READER || c->dev != dev) continue;
        ssize_t w = send(c->fd, g_batch[dev], n, MSG_NOSIGNAL | MSG_DONTWAIT);
        if (w < 0 && errno != EAGAIN) drop_conn(c);
    }
    g_nbatch[dev] = 0;
}

static int bit_get(const unsigned char *a, int n) { return (a[n / 8] >> (n % 8)) & 1; }
static void bit_set(unsigned char *a, int n, int v) {
    if (v) a[n / 8] |= (unsigned char)(1u << (n % 8));
    else a[n / 8] &= (unsigned char)~(1u << (n % 8));
}

static void send_key(int dev, int code, int down) {
    if (code < 0 || code > KEY_MAX) return;
    if (bit_get(g_state->key[dev], code) == !!down) return;
    bit_set(g_state->key[dev], code, down);
    emit(dev, EV_KEY, code, !!down);
}

static void send_sw(int dev, int code, int v) {
    if (code < 0 || code > SW_MAX) return;
    bit_set(g_state->sw[dev], code, v);
    emit(dev, EV_SW, code, !!v);
}

static void write_fake(const char *rel, const char *val) {
    char path[256];
    snprintf(path, sizeof(path), FAKE_SYS "%s", rel);
    FILE *f = fopen(path, "w");
    if (f) {
        fputs(val, f);
        fputc('\n', f);
        fclose(f);
    }
}

static void uevent(const char *subsystem, const char *sysname, const char *const *props) {
    char msg[2048];
    size_t n = 2;
    n += (size_t)snprintf(msg + n, sizeof(msg) - n, "%s", subsystem) + 1;
    n += (size_t)snprintf(msg + n, sizeof(msg) - n, "%s", sysname) + 1;
    for (; *props && n < sizeof(msg) - 64; props++) {
        n += (size_t)snprintf(msg + n, sizeof(msg) - n, "%s", *props) + 1;
    }
    uint16_t len = (uint16_t)(n - 2);
    memcpy(msg, &len, 2);
    for (int i = 0; i < MAXC; i++) {
        if (conns[i].kind == C_READER && conns[i].dev == DEV_UEVENT) {
            if (send_all_sock(conns[i].fd, msg, n)) drop_conn(&conns[i]);
        }
    }
}

static void marker_dock(int docked) {
    g_marker_docked = docked ? 1 : 0;
    char cap[48];
    snprintf(cap, sizeof(cap), "POWER_SUPPLY_CAPACITY=%d", g_marker_capacity);
    write_fake("/nfc/status/device_state", docked ? "DEVICE_DOCKED" : "DEVICE_UNDOCKED");
    write_fake("/class/power_supply/nfc-marker-battery/online", docked ? "1" : "0");
    write_fake("/class/power_supply/nfc-marker-battery/present", docked ? "1" : "0");
    write_fake("/class/power_supply/nfc-marker-battery/status", docked ? "Charging" : "Discharging");
    send_sw(DEV_HALL, SW_PEN_INSERTED, docked);
    flush_dev(DEV_HALL);
    const char *const ps[] = {
        "ACTION=change",
        "POWER_SUPPLY_NAME=nfc-marker-battery",
        "POWER_SUPPLY_TYPE=Battery",
        docked ? "POWER_SUPPLY_ONLINE=1" : "POWER_SUPPLY_ONLINE=0",
        docked ? "POWER_SUPPLY_PRESENT=1" : "POWER_SUPPLY_PRESENT=0",
        docked ? "POWER_SUPPLY_STATUS=Charging" : "POWER_SUPPLY_STATUS=Discharging",
        cap,
        "POWER_SUPPLY_CAPACITY_LEVEL=Normal",
        "POWER_SUPPLY_SERIAL_NUMBER=RM0000EMU0001",
        NULL
    };
    uevent("power_supply", "nfc-marker-battery", ps);
    const char *const i2c[] = {
        "ACTION=change",
        docked ? "DEVICE_STATE=DEVICE_DOCKED" : "DEVICE_STATE=DEVICE_UNDOCKED",
        NULL
    };
    uevent("i2c", "nfc", i2c);
}

static void power_update(void) {
    char cap[16];
    snprintf(cap, sizeof(cap), "%d", g_battery);
    write_fake("/class/power_supply/max77818_battery/capacity", cap);
    write_fake("/class/power_supply/max77818_battery/status",
               g_plugged ? (g_battery >= 100 ? "Full" : "Charging") : "Discharging");
    write_fake("/class/power_supply/max77818_battery/current_now", g_plugged ? "900000" : "-150000");
    write_fake("/class/power_supply/max77818-charger/online", g_plugged ? "1" : "0");
    write_fake("/class/power_supply/max77818-charger/status", g_plugged ? "Charging" : "Not charging");
    write_fake("/class/power_supply/max77963-charger/online", g_plugged ? "1" : "0");
    const char *const ch[] = {
        "ACTION=change",
        "POWER_SUPPLY_NAME=max77818-charger",
        g_plugged ? "POWER_SUPPLY_ONLINE=1" : "POWER_SUPPLY_ONLINE=0",
        NULL
    };
    uevent("power_supply", "max77818-charger", ch);
    char capp[48];
    snprintf(capp, sizeof(capp), "POWER_SUPPLY_CAPACITY=%d", g_battery);
    const char *const bat[] = {
        "ACTION=change",
        "POWER_SUPPLY_NAME=max77818_battery",
        capp,
        NULL
    };
    uevent("power_supply", "max77818_battery", bat);
}

static int handle_gesture_record(const unsigned char rec[16]) {
    struct gesture_rec r;
    memcpy(&r, rec, sizeof(r));
    g_seq++;
    switch (r.type) {
    case 'P': {
        int in_range = (r.flags & 1) != 0;
        int touching = (r.flags & 2) != 0;
        int eraser   = (r.flags & 4) != 0;
        if (in_range) {
            emit(DEV_PEN, EV_ABS, ABS_X, (int)((int64_t)r.x * PEN_SCALE / 8));
            emit(DEV_PEN, EV_ABS, ABS_Y, (int)((int64_t)r.y * PEN_SCALE / 8));
            emit(DEV_PEN, EV_ABS, ABS_PRESSURE, touching ? (r.pressure ? r.pressure : 2048) : 0);
            emit(DEV_PEN, EV_ABS, ABS_DISTANCE, touching ? 0 : 20);
            emit(DEV_PEN, EV_ABS, ABS_TILT_X, r.tilt_x);
            emit(DEV_PEN, EV_ABS, ABS_TILT_Y, r.tilt_y);
        }
        send_key(DEV_PEN, eraser ? BTN_TOOL_RUBBER : BTN_TOOL_PEN, in_range);
        if (!in_range) {
            send_key(DEV_PEN, BTN_TOOL_PEN, 0);
            send_key(DEV_PEN, BTN_TOOL_RUBBER, 0);
        }
        send_key(DEV_PEN, BTN_TOUCH, touching);
        send_key(DEV_PEN, BTN_STYLUS, (r.flags & 8) != 0);
        flush_dev(DEV_PEN);
        return 0;
    }
    case 'T': {
        int slot = r.flags & 15;
        int down = (r.flags & 16) != 0;
        int more = (r.flags & 32) != 0;
        emit(DEV_TOUCH, EV_ABS, ABS_MT_SLOT, slot);
        if (down) {
            if (!g_slot_ids[slot]) {
                g_slot_ids[slot] = g_next_tracking++ & 0xffff;
                if (!g_slot_ids[slot]) g_slot_ids[slot] = 1;
                emit(DEV_TOUCH, EV_ABS, ABS_MT_TRACKING_ID, g_slot_ids[slot]);
            }
            emit(DEV_TOUCH, EV_ABS, ABS_MT_POSITION_X, r.x / 8);
            emit(DEV_TOUCH, EV_ABS, ABS_MT_POSITION_Y, r.y / 8);
            emit(DEV_TOUCH, EV_ABS, ABS_MT_PRESSURE, 64);
            emit(DEV_TOUCH, EV_ABS, ABS_MT_TOUCH_MAJOR, 16);
        } else if (g_slot_ids[slot]) {
            g_slot_ids[slot] = 0;
            emit(DEV_TOUCH, EV_ABS, ABS_MT_TRACKING_ID, -1);
        }
        if (!more) {
            int any = 0;
            for (int i = 0; i < 16; i++) any |= g_slot_ids[i];
            send_key(DEV_TOUCH, BTN_TOUCH, any);
            flush_dev(DEV_TOUCH);
        }
        return 0;
    }
    case 'K': {
        int code = r.x / 8;
        if (code > 0 && code <= KEY_MAX) send_key(DEV_BUTTONS, code, (r.flags & 1) != 0);
        flush_dev(DEV_BUTTONS);
        return 0;
    }
    case 'S': {
        int code = r.x / 8;
        int val = (r.flags & 1) != 0;
        if (code == SW_LID) g_folio_closed = val;
        if (code >= 0 && code <= SW_MAX) {
            send_sw(DEV_HALL, code, val);
            flush_dev(DEV_HALL);
        }
        return 0;
    }
    case 'M':
        marker_dock((r.flags & 1) != 0);
        return 0;
    case 'C':
        g_plugged = (r.flags & 1) != 0;
        power_update();
        return 0;
    case 'B': {
        int pct = r.x / 8;
        if (pct < 0) pct = 0;
        if (pct > 100) pct = 100;
        g_battery = pct;
        power_update();
        return 0;
    }
    default:
        return -1;
    }
}

/* ---------------- State / Hello JSON builders ---------------- */

static void build_info_json(char *out, size_t cap, int is_hello) {
    char kernel[128], model_raw[128], model[160], net_json[256], status_raw[256], status_esc[320];
    read_first_line("/proc/sys/kernel/osrelease", kernel, sizeof(kernel));
    read_first_line(FAKE_SYS "/devices/soc0/machine", model_raw, sizeof(model_raw));
    read_first_line(RMEMU_BOOT_STATUS, status_raw, sizeof(status_raw));
    json_escape(model_raw[0] ? model_raw : "reMarkable Tatsu", model, sizeof(model));
    json_escape(status_raw, status_esc, sizeof(status_esc));
    format_net_ifaces_json(net_json, sizeof(net_json));
    long mem_kib = read_mem_total_kib();
    long ncpu = sysconf(_SC_NPROCESSORS_ONLN);
    int cgroup_ok = (access("/sys/fs/cgroup/cgroup.controllers", R_OK) == 0);
    int binfmt_ok = (access("/proc/sys/fs/binfmt_misc/qemu-aarch64", R_OK) == 0);
    int fake_sysfs_ok = (access(FAKE_SYS "/devices/soc0/machine", R_OK) == 0);
    int disp_up = (find_display() != NULL);

    if (is_hello) {
        snprintf(out, cap,
                 "{\"protocol\":1,\"mode\":\"tatsu\",\"model\":\"%s\",\"width\":%d,\"height\":%d,"
                 "\"dpi\":226,\"bpp\":24,\"kernel\":\"%s\",\"net_ifaces\":%s,"
                 "\"mem_total_kib\":%ld,\"vcpus\":%ld,\"cgroup_isolated\":%s,"
                 "\"binfmt_misc_ready\":%s,\"fake_sysfs_ok\":%s,\"display_connected\":%s,"
                 "\"boot_status\":\"%s\"}",
                 model, SCREEN_W, SCREEN_H, kernel, net_json, mem_kib, ncpu,
                 cgroup_ok ? "true" : "false",
                 binfmt_ok ? "true" : "false",
                 fake_sysfs_ok ? "true" : "false",
                 disp_up ? "true" : "false",
                 status_esc);
    } else {
        snprintf(out, cap,
                 "{\"mode\":\"tatsu\",\"display_connected\":%s,\"frames_relayed\":%llu,"
                 "\"activity_relayed\":%llu,\"gestures\":%llu,\"battery\":%d,"
                 "\"usb_connected\":%s,\"marker_docked\":%s,\"folio_closed\":%s,"
                 "\"boot_status\":\"%s\"}",
                 disp_up ? "true" : "false",
                 (unsigned long long)g_frames_relayed,
                 (unsigned long long)g_activity_relayed,
                 (unsigned long long)g_seq,
                 g_battery,
                 g_plugged ? "true" : "false",
                 g_marker_docked ? "true" : "false",
                 g_folio_closed ? "true" : "false",
                 status_esc);
    }
}

/* ---------------- Inbound message handlers ---------------- */

static void on_vport_readable(void) {
    ssize_t n = read(g_vfd, g_vin + g_vin_len, sizeof(g_vin) - g_vin_len);
    if (n <= 0) {
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) return;
        host_disconnect();
        return;
    }
    g_vin_len += (size_t)n;

    char jbuf[MAX_CONTROL_PAYLOAD];
    while (g_vin_len >= sizeof(struct pure_hdr)) {
        struct pure_hdr hdr;
        memcpy(&hdr, g_vin, sizeof(hdr));
        if (hdr.magic[0] != PURE_MAGIC_0 || hdr.magic[1] != PURE_MAGIC_1 ||
            hdr.magic[2] != PURE_MAGIC_2 || hdr.magic[3] != PURE_MAGIC_3 ||
            hdr.version != PURE_PROTO_VER || hdr.flags != 0) {
            vport_send_json(MSG_ERROR, "{\"error\":\"bad_header\"}");
            g_vin_len = 0;
            return;
        }
        if (hdr.length > MAX_CONTROL_PAYLOAD) {
            vport_send_json(MSG_ERROR, "{\"error\":\"payload_too_large\"}");
            g_vin_len = 0;
            return;
        }
        size_t total = sizeof(hdr) + hdr.length;
        if (g_vin_len < total) break;

        const unsigned char *payload = g_vin + sizeof(hdr);
        switch (hdr.msg_type) {
        case MSG_HELLO_REQ: {
            build_info_json(jbuf, sizeof(jbuf), 1);
            if (vport_send_json(MSG_HELLO, jbuf) == 0) {
                g_host_hello_sent = 1;
                struct conn *d = find_display();
                if (d && send_all_sock(d->fd, "R", 1)) drop_conn(d);
            }
            break;
        }
        case MSG_PING:
            if (hdr.length > 64) {
                vport_send_json(MSG_ERROR, "{\"error\":\"ping_too_large\"}");
            } else {
                vport_send_msg(MSG_PONG, payload, hdr.length);
            }
            break;
        case MSG_GESTURE:
            if (hdr.length != GESTURE_RECORD_BYTES) {
                vport_send_json(MSG_ERROR, "{\"error\":\"gesture_len_mismatch\"}");
            } else if (handle_gesture_record(payload) != 0) {
                vport_send_json(MSG_ERROR, "{\"error\":\"unknown_gesture_op\"}");
            } else {
                snprintf(jbuf, sizeof(jbuf),
                         "{\"ok\":true,\"op\":\"%c\",\"seq\":%llu,\"frames_relayed\":%llu,\"display_connected\":%s}",
                         (char)payload[0], (unsigned long long)g_seq,
                         (unsigned long long)g_frames_relayed,
                         find_display() ? "true" : "false");
                vport_send_json(MSG_ACK, jbuf);
            }
            break;
        case MSG_REQ_FULL_FRAME: {
            struct conn *d = find_display();
            if (!d) {
                vport_send_json(MSG_ERROR, "{\"error\":\"display_not_connected\"}");
            } else if (send_all_sock(d->fd, "R", 1)) {
                drop_conn(d);
                vport_send_json(MSG_ERROR, "{\"error\":\"display_write_failed\"}");
            }
            break;
        }
        case MSG_GET_STATE:
            build_info_json(jbuf, sizeof(jbuf), 0);
            vport_send_json(MSG_STATE, jbuf);
            break;
        case MSG_SHUTDOWN:
            vport_send_json(MSG_ACK, "{\"ok\":true,\"shutting_down\":true}");
            g_stop = 1;
            break;
        default:
            vport_send_json(MSG_ERROR, "{\"error\":\"unknown_msg_type\"}");
            break;
        }

        memmove(g_vin, g_vin + total, g_vin_len - total);
        g_vin_len -= total;
    }
}

static void on_conn_readable(struct conn *c) {
    if (c->cap - c->len < 65536u) {
        size_t ncap = c->cap * 2u + 65536u;
        if (ncap > MAX_DISPLAY_BUF) ncap = MAX_DISPLAY_BUF;
        if (ncap <= c->len) {
            LOG("dropping oversized client buffer (%zu bytes)", c->len);
            drop_conn(c);
            return;
        }
        unsigned char *nb = realloc(c->buf, ncap);
        if (!nb) {
            drop_conn(c);
            return;
        }
        c->buf = nb;
        c->cap = ncap;
    }
    ssize_t n = recv(c->fd, c->buf + c->len, c->cap - c->len, 0);
    if (n <= 0) {
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) return;
        drop_conn(c);
        return;
    }
    c->len += (size_t)n;
    size_t off = 0;

    switch (c->kind) {
    case C_PENDING:
        if (c->len >= 2 && c->buf[0] == 'S') {
            c->kind = C_READER;
            c->dev = (c->buf[1] < NDEV || c->buf[1] == DEV_UEVENT) ? c->buf[1] : 0;
            off = c->len;
        } else if (c->len >= 8 && !memcmp(c->buf, "RMFB", 4)) {
            struct conn *old = find_display();
            if (old && old != c) drop_conn(old);
            c->kind = C_DISPLAY;
            off = 8;
            LOG("display connected (xochitl fb.c)");
            goto display_data;
        }
        break;
    case C_READER:
        off = c->len;
        break;
    case C_DISPLAY:
    display_data:
        while (off < c->len) {
            if (c->buf[off] == 'A') {
                g_activity_relayed++;
                if (g_host_up && g_host_hello_sent) {
                    vport_send_msg(MSG_ACTIVITY, NULL, 0);
                }
                off++;
                continue;
            }
            if (c->buf[off] != 'F') {
                LOG("invalid display tag 0x%02x; dropping display", c->buf[off]);
                drop_conn(c);
                return;
            }
            if (c->len - off < 13) break;
            struct rect_hdr rh;
            memcpy(&rh, c->buf + off + 1, sizeof(rh));
            if (rh.w == 0 || rh.h == 0 ||
                (uint32_t)rh.x + (uint32_t)rh.w > SCREEN_W ||
                (uint32_t)rh.y + (uint32_t)rh.h > SCREEN_H ||
                rh.zlen > MAX_FRAME_ZLIB_BYTES) {
                LOG("invalid display rect (%u,%u,%u,%u zlen=%u); dropping display",
                    rh.x, rh.y, rh.w, rh.h, rh.zlen);
                drop_conn(c);
                return;
            }
            size_t total = 13u + (size_t)rh.zlen;
            if (c->len - off < total) break;
            g_frames_relayed++;
            if (g_host_up && g_host_hello_sent) {
                vport_send_msg(MSG_FRAME_RECT, c->buf + off + 1, (uint32_t)(12u + rh.zlen));
            }
            off += total;
        }
        break;
    }

    if (off > 0 && c->kind != C_FREE) {
        memmove(c->buf, c->buf + off, c->len - off);
        c->len -= off;
    }
}

int main(int argc, char **argv) {
    const char *port_path = (argc > 1) ? argv[1] : "/dev/virtio-ports/org.inkbot.pure.v1";

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    signal(SIGPIPE, SIG_IGN);

    for (int i = 0; i < MAXC; i++) conns[i].fd = -1;

    mkdir(RMEMU_RUN, 0755);
    mkdir("/dev/input", 0755);
    mkdir("/dev/input/by-path", 0755);
    for (int i = 0; i < NDEV; i++) {
        unlink(dev_path(i));
        mkfifo(dev_path(i), 0660);
    }
    unlink("/dev/input/by-path/platform-gpio-hall-sensors-event");
    if (symlink("../event3", "/dev/input/by-path/platform-gpio-hall-sensors-event") != 0) {
        LOG("warn: hall symlink failed: %s", strerror(errno));
    }

    int sfd = open(RMEMU_STATE_FILE, O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (sfd < 0 || ftruncate(sfd, sizeof(*g_state)) != 0) {
        LOG("cannot create %s: %s", RMEMU_STATE_FILE, strerror(errno));
        return 1;
    }
    g_state = mmap(NULL, sizeof(*g_state), PROT_READ | PROT_WRITE, MAP_SHARED, sfd, 0);
    close(sfd);
    if (g_state == MAP_FAILED) {
        LOG("mmap %s failed: %s", RMEMU_STATE_FILE, strerror(errno));
        return 1;
    }
    memset(g_state, 0, sizeof(*g_state));
    g_state->magic = RMEMU_STATE_MAGIC;
    marker_dock(0);
    power_update();

    for (int attempt = 0; attempt < 100 && !g_stop; attempt++) {
        g_vfd = open(port_path, O_RDWR | O_CLOEXEC);
        if (g_vfd >= 0) break;
        struct timespec ts = { 0, 100 * 1000 * 1000 };
        nanosleep(&ts, NULL);
    }
    if (g_vfd < 0) {
        LOG("cannot open %s: %s", port_path, strerror(errno));
        return 1;
    }

    int ui = listen_unix(RMEMU_INPUT_SOCK);
    int ud = listen_unix(RMEMU_DISPLAY_SOCK);
    LOG("ready (zero-TCP: %s, %s, %s)", port_path, RMEMU_INPUT_SOCK, RMEMU_DISPLAY_SOCK);

    while (!g_stop) {
        if (!g_host_up) {
            struct pollfd vp = { .fd = g_vfd, .events = POLLIN | POLLOUT, .revents = 0 };
            if (poll(&vp, 1, 0) >= 0 && !(vp.revents & POLLHUP) && (vp.revents & (POLLIN | POLLOUT))) {
                g_host_up = 1;
                g_host_hello_sent = 0;
                g_vin_len = 0;
                LOG("host connected on virtio-serial");
            }
        }

        struct pollfd p[MAXC + 3];
        struct conn *who[MAXC + 3];
        int n = 0;
        p[n] = (struct pollfd){ ui, POLLIN, 0 }; who[n++] = NULL;
        p[n] = (struct pollfd){ ud, POLLIN, 0 }; who[n++] = NULL;
        int v_idx = -1;
        if (g_host_up) {
            v_idx = n;
            p[n] = (struct pollfd){ g_vfd, POLLIN, 0 }; who[n++] = NULL;
        }
        for (int i = 0; i < MAXC; i++) {
            if (conns[i].kind != C_FREE) {
                p[n] = (struct pollfd){ conns[i].fd, POLLIN, 0 };
                who[n++] = &conns[i];
            }
        }

        int pr = poll(p, (nfds_t)n, g_host_up ? 200 : 50);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (pr == 0) continue;

        for (int i = 0; i < 2; i++) {
            if (!(p[i].revents & POLLIN)) continue;
            int fd = accept4(p[i].fd, NULL, NULL, SOCK_CLOEXEC);
            if (fd >= 0) add_conn(fd, C_PENDING);
        }
        if (v_idx >= 0) {
            if (p[v_idx].revents & POLLIN) {
                on_vport_readable();
            } else if (p[v_idx].revents & (POLLHUP | POLLERR | POLLNVAL)) {
                host_disconnect();
            }
        }
        int start = (v_idx >= 0) ? (v_idx + 1) : 2;
        for (int i = start; i < n; i++) {
            if ((p[i].revents & (POLLIN | POLLHUP | POLLERR)) &&
                who[i]->kind != C_FREE && who[i]->fd == p[i].fd) {
                on_conn_readable(who[i]);
            }
        }
    }

    for (int i = 0; i < MAXC; i++) {
        if (conns[i].kind != C_FREE) drop_conn(&conns[i]);
    }
    for (int i = 0; i < NDEV; i++) {
        if (g_fifo_fd[i] >= 0) close(g_fifo_fd[i]);
    }
    close(ui);
    close(ud);
    if (g_vfd >= 0) close(g_vfd);
    munmap(g_state, sizeof(*g_state));
    LOG("exiting cleanly");
    return 0;
}
