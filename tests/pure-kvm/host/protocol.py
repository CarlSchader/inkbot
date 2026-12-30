"""Bounded host-side wire protocol for the isolated Paper Pure KVM harness.

Security invariants enforced on every inbound and outbound message:
- Fixed 12-byte header with explicit magic ("PKV1"), version (1), allowlisted
  msg_type, and per-type maximum payload length caps.
- Inbound FRAME_RECT packets validate geometry (w > 0, h > 0, x+w <= 1404,
  y+h <= 1872), zlen == payload_len - 12 <= 4 MiB, and stream-inflate with a
  strict max_length cap (expected_raw + 1) to defeat zip bombs.
- Outbound GESTURE packets validate op allowlist (P, T, K, S, M, C, B), exact
  16-byte ppemu/rmemud encoding, coordinate/pressure/battery bounds.
- Zero arbitrary exec, zero file-transfer protocol, zero TCP/network framing.
"""

from __future__ import annotations

import json
import math
import socket
import struct
import zlib
from dataclasses import dataclass
from typing import Any

PURE_MAGIC = b"PKV1"
PURE_PROTO_VER = 1
HDR_STRUCT = struct.Struct("<4sBBHI")
RECT_HDR_STRUCT = struct.Struct("<HHHHI")
GESTURE_STRUCT = struct.Struct("<BBHiihh")

SCREEN_W = 1404
SCREEN_H = 1872
MAX_RAW_FRAME_BYTES = SCREEN_W * SCREEN_H * 4
MAX_FRAME_ZLIB_BYTES = 4 * 1024 * 1024
MAX_CONTROL_PAYLOAD_BYTES = 4096
MAX_PING_BYTES = 64

# Host -> Guest
MSG_HELLO_REQ = 0x01
MSG_PING = 0x02
MSG_GESTURE = 0x03
MSG_REQ_FULL_FRAME = 0x04
MSG_GET_STATE = 0x05
MSG_SHUTDOWN = 0x06

# Guest -> Host
MSG_HELLO = 0x81
MSG_PONG = 0x82
MSG_FRAME_RECT = 0x83
MSG_ACTIVITY = 0x84
MSG_ACK = 0x85
MSG_STATE = 0x86
MSG_ERROR = 0x87

ALLOWED_INBOUND_LIMITS = {
    MSG_HELLO: MAX_CONTROL_PAYLOAD_BYTES,
    MSG_PONG: MAX_PING_BYTES,
    MSG_FRAME_RECT: RECT_HDR_STRUCT.size + MAX_FRAME_ZLIB_BYTES,
    MSG_ACTIVITY: 0,
    MSG_ACK: MAX_CONTROL_PAYLOAD_BYTES,
    MSG_STATE: MAX_CONTROL_PAYLOAD_BYTES,
    MSG_ERROR: 512,
}

ALLOWED_GESTURE_OPS = frozenset({"P", "T", "K", "S", "M", "C", "B"})

# Pen flags (matching renxida/paper-pure emu/daemon/rmemud.c)
PEN_RANGE = 1
PEN_TOUCH = 2
PEN_ERASER = 4
PEN_BUTTON = 8

KEY_POWER = 116
SW_LID = 0


class ProtocolError(ValueError):
    """Raised whenever inbound or outbound data violates protocol bounds."""


@dataclass(frozen=True)
class FrameRect:
    x: int
    y: int
    w: int
    h: int
    rgba: bytes
    compressed_len: int


def encode_header(msg_type: int, payload_len: int) -> bytes:
    if payload_len < 0 or payload_len > MAX_FRAME_ZLIB_BYTES + RECT_HDR_STRUCT.size:
        raise ProtocolError(f"outbound payload_len out of range: {payload_len}")
    return HDR_STRUCT.pack(PURE_MAGIC, PURE_PROTO_VER, msg_type, 0, payload_len)


def encode_message(msg_type: int, payload: bytes = b"") -> bytes:
    return encode_header(msg_type, len(payload)) + payload


def decode_header(raw: bytes) -> tuple[int, int]:
    if len(raw) != HDR_STRUCT.size:
        raise ProtocolError(f"header size mismatch: {len(raw)}")
    magic, version, msg_type, flags, length = HDR_STRUCT.unpack(raw)
    if magic != PURE_MAGIC:
        raise ProtocolError(f"invalid magic: {magic!r}")
    if version != PURE_PROTO_VER:
        raise ProtocolError(f"unsupported protocol version: {version}")
    if flags != 0:
        raise ProtocolError(f"unexpected non-zero flags: {flags}")
    if msg_type not in ALLOWED_INBOUND_LIMITS:
        raise ProtocolError(f"disallowed inbound msg_type: 0x{msg_type:02x}")
    max_len = ALLOWED_INBOUND_LIMITS[msg_type]
    if length > max_len:
        raise ProtocolError(
            f"inbound length {length} exceeds cap {max_len} for msg_type 0x{msg_type:02x}"
        )
    return msg_type, length


def decode_frame_rect(payload: bytes, width: int = SCREEN_W, height: int = SCREEN_H) -> FrameRect:
    if len(payload) < RECT_HDR_STRUCT.size:
        raise ProtocolError("FRAME_RECT payload shorter than 12-byte rect header")
    x, y, w, h, zlen = RECT_HDR_STRUCT.unpack_from(payload, 0)
    if w == 0 or h == 0:
        raise ProtocolError(f"empty rect dimensions: {w}x{h}")
    if x + w > width or y + h > height:
        raise ProtocolError(
            f"rect ({x},{y},{w},{h}) exceeds framebuffer bounds {width}x{height}"
        )
    if zlen > MAX_FRAME_ZLIB_BYTES:
        raise ProtocolError(f"compressed rect {zlen} exceeds cap {MAX_FRAME_ZLIB_BYTES}")
    zdata = payload[RECT_HDR_STRUCT.size :]
    if len(zdata) != zlen:
        raise ProtocolError(f"zlen mismatch: header={zlen} actual={len(zdata)}")

    expected_raw = w * h * 4
    if expected_raw > MAX_RAW_FRAME_BYTES:
        raise ProtocolError(f"raw rect size {expected_raw} exceeds screen cap")

    # Bounded streaming decompression defeats zip bombs without allocating unbounded RAM
    decomp = zlib.decompressobj()
    try:
        rgba = decomp.decompress(zdata, expected_raw + 1)
        if not decomp.eof:
            raise ProtocolError("zlib stream truncated or exceeds expected_raw (possible zip bomb)")
        if decomp.unconsumed_tail or decomp.unused_data:
            raise ProtocolError("zlib stream has trailing/unconsumed bytes")
        tail = decomp.flush(1)
        if tail:
            raise ProtocolError("zlib flush produced extra bytes beyond expected_raw")
    except zlib.error as exc:
        raise ProtocolError(f"corrupt zlib payload: {exc}") from exc

    if len(rgba) != expected_raw:
        raise ProtocolError(f"inflated size mismatch: got {len(rgba)} expected {expected_raw}")

    return FrameRect(x=x, y=y, w=w, h=h, rgba=rgba, compressed_len=zlen)


def encode_gesture_record(
    op: str,
    flags: int = 0,
    x: float = 0.0,
    y: float = 0.0,
    pressure: int = 0,
    tilt_x: int = 0,
    tilt_y: int = 0,
) -> bytes:
    """Validate and pack a 16-byte ppemu/rmemud input record."""
    if op not in ALLOWED_GESTURE_OPS:
        raise ProtocolError(f"disallowed gesture op: {op!r}")
    if not (0 <= flags <= 0xFF):
        raise ProtocolError(f"flags out of u8 range: {flags}")
    if not (0 <= pressure <= 4095):
        raise ProtocolError(f"pressure out of range 0..4095: {pressure}")
    if not (-32768 <= tilt_x <= 32767 and -32768 <= tilt_y <= 32767):
        raise ProtocolError(f"tilt out of i16 range: ({tilt_x}, {tilt_y})")
    if not (math.isfinite(x) and math.isfinite(y)):
        raise ProtocolError("non-finite gesture coordinates")

    if op in ("P", "T"):
        if not (0.0 <= x <= SCREEN_W and 0.0 <= y <= SCREEN_H):
            raise ProtocolError(
                f"{op} coordinates ({x}, {y}) out of Paper Pure bounds 0..{SCREEN_W} x 0..{SCREEN_H}"
            )
    elif op == "B":
        if not (0 <= x <= 100):
            raise ProtocolError(f"battery percent out of range 0..100: {x}")
    elif op == "K":
        if not (1 <= x <= 767):
            raise ProtocolError(f"key code out of range 1..767: {x}")
    elif op == "S":
        if not (0 <= x <= 16):
            raise ProtocolError(f"switch code out of range 0..16: {x}")

    return GESTURE_STRUCT.pack(
        ord(op),
        flags,
        int(pressure),
        int(round(x * 8)),
        int(round(y * 8)),
        int(tilt_x),
        int(tilt_y),
    )


def recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise EOFError(f"socket closed after {len(buf)}/{n} bytes")
        buf.extend(chunk)
    return bytes(buf)


class PureFrameBuffer:
    """Host-side 1404x1872 RGBA framebuffer updated via bounded FRAME_RECTs."""

    def __init__(self, width: int = SCREEN_W, height: int = SCREEN_H) -> None:
        self.width = width
        self.height = height
        self.data = bytearray(b"\xff" * (width * height * 4))
        self.rect_count = 0
        self.total_compressed_bytes = 0

    def apply_rect(self, rect: FrameRect) -> None:
        row_bytes = rect.w * 4
        stride = self.width * 4
        mv = memoryview(rect.rgba)
        for r in range(rect.h):
            dst_off = (rect.y + r) * stride + rect.x * 4
            src_off = r * row_bytes
            self.data[dst_off : dst_off + row_bytes] = mv[src_off : src_off + row_bytes]
        self.rect_count += 1
        self.total_compressed_bytes += rect.compressed_len

    def pixel_rgb(self, x: int, y: int) -> tuple[int, int, int]:
        if not (0 <= x < self.width and 0 <= y < self.height):
            raise IndexError(f"pixel ({x}, {y}) out of bounds")
        off = (y * self.width + x) * 4
        return self.data[off], self.data[off + 1], self.data[off + 2]

    def count_dark_pixels(self, x0: int, y0: int, x1: int, y1: int, threshold: int = 64) -> int:
        dark = 0
        stride = self.width * 4
        for y in range(max(0, y0), min(self.height, y1)):
            row_base = y * stride
            for x in range(max(0, x0), min(self.width, x1)):
                off = row_base + x * 4
                if (
                    self.data[off] < threshold
                    and self.data[off + 1] < threshold
                    and self.data[off + 2] < threshold
                ):
                    dark += 1
        return dark

    def encode_png(self, scale: int = 1) -> bytes:
        """Minimal pure-Python RGB PNG encoder (optional integer downscale)."""
        s = max(1, int(scale))
        w = self.width // s
        h = self.height // s
        raw = bytearray((w * 3 + 1) * h)
        stride = self.width * 4
        for y in range(h):
            out = y * (w * 3 + 1)
            raw[out] = 0
            out += 1
            src_row = (y * s) * stride
            for x in range(w):
                off = src_row + (x * s) * 4
                raw[out] = self.data[off]
                raw[out + 1] = self.data[off + 1]
                raw[out + 2] = self.data[off + 2]
                out += 3

        def _chunk(ctype: bytes, cdata: bytes) -> bytes:
            crc = zlib.crc32(ctype + cdata) & 0xFFFFFFFF
            return struct.pack(">I", len(cdata)) + ctype + cdata + struct.pack(">I", crc)

        ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
        idat = zlib.compress(bytes(raw), level=6)
        return b"\x89PNG\r\n\x1a\n" + _chunk(b"IHDR", ihdr) + _chunk(b"IDAT", idat) + _chunk(b"IEND", b"")


class PureSerialClient:
    """Bounded client over the private host AF_UNIX virtio-serial socket."""

    def __init__(self, sock_path: str, timeout: float = 15.0) -> None:
        self.sock_path = sock_path
        self.timeout = timeout
        self.sock: socket.socket | None = None
        self.fb = PureFrameBuffer()
        self.activity_ticks = 0
        self.hello_info: dict[str, Any] = {}

    def connect(self) -> None:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(self.timeout)
        s.connect(self.sock_path)
        self.sock = s

    def close(self) -> None:
        if self.sock is not None:
            try:
                self.sock.close()
            finally:
                self.sock = None

    def _send(self, msg_type: int, payload: bytes = b"") -> None:
        if self.sock is None:
            raise RuntimeError("not connected")
        self.sock.sendall(encode_message(msg_type, payload))

    def recv_one(self) -> tuple[int, Any]:
        if self.sock is None:
            raise RuntimeError("not connected")
        hdr = recv_exact(self.sock, HDR_STRUCT.size)
        msg_type, length = decode_header(hdr)
        payload = recv_exact(self.sock, length) if length else b""
        if msg_type == MSG_FRAME_RECT:
            rect = decode_frame_rect(payload, self.fb.width, self.fb.height)
            self.fb.apply_rect(rect)
            return msg_type, rect
        if msg_type == MSG_ACTIVITY:
            self.activity_ticks += 1
            return msg_type, None
        if msg_type == MSG_PONG:
            return msg_type, payload
        if msg_type in (MSG_HELLO, MSG_ACK, MSG_STATE, MSG_ERROR):
            try:
                obj = json.loads(payload.decode("utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError) as exc:
                raise ProtocolError(f"invalid UTF-8 JSON for msg_type 0x{msg_type:02x}: {exc}") from exc
            if not isinstance(obj, dict):
                raise ProtocolError("expected JSON object payload")
            if msg_type == MSG_HELLO:
                self.hello_info = obj
            return msg_type, obj
        raise ProtocolError(f"unhandled msg_type: 0x{msg_type:02x}")

    def handshake(self, deadline_s: float = 15.0) -> tuple[dict[str, Any], FrameRect]:
        if self.sock is None:
            raise RuntimeError("not connected")
        import time

        end = time.monotonic() + deadline_s
        hello_obj: dict[str, Any] | None = None
        first_rect: FrameRect | None = None
        self.sock.settimeout(0.5)
        try:
            while time.monotonic() < end:
                if hello_obj is None:
                    self._send(MSG_HELLO_REQ)
                try:
                    mtype, data = self.recv_one()
                except socket.timeout:
                    continue
                if mtype == MSG_HELLO:
                    hello_obj = data
                elif mtype == MSG_FRAME_RECT and hello_obj is not None:
                    first_rect = data
                    return hello_obj, first_rect
                elif mtype == MSG_ERROR:
                    raise ProtocolError(f"guest error during handshake: {data}")
        finally:
            self.sock.settimeout(self.timeout)
        raise TimeoutError("timed out waiting for guest HELLO + initial FRAME_RECT")

    def ping(self, nonce: bytes) -> bytes:
        if len(nonce) > MAX_PING_BYTES:
            raise ProtocolError(f"ping nonce too large: {len(nonce)}")
        self._send(MSG_PING, nonce)
        while True:
            mtype, data = self.recv_one()
            if mtype == MSG_PONG:
                return data
            if mtype == MSG_ERROR:
                raise ProtocolError(f"guest error on PING: {data}")

    def send_gesture(
        self,
        op: str,
        flags: int = 0,
        x: float = 0.0,
        y: float = 0.0,
        pressure: int = 0,
        tilt_x: int = 0,
        tilt_y: int = 0,
    ) -> tuple[dict[str, Any], list[FrameRect]]:
        rec = encode_gesture_record(op, flags, x, y, pressure, tilt_x, tilt_y)
        self._send(MSG_GESTURE, rec)
        rects: list[FrameRect] = []
        while True:
            mtype, data = self.recv_one()
            if mtype == MSG_FRAME_RECT:
                rects.append(data)
            elif mtype == MSG_ACTIVITY:
                continue
            elif mtype == MSG_ACK:
                return data, rects
            elif mtype == MSG_ERROR:
                raise ProtocolError(f"guest rejected gesture: {data}")

    def request_full_frame(self) -> FrameRect:
        self._send(MSG_REQ_FULL_FRAME)
        while True:
            mtype, data = self.recv_one()
            if mtype == MSG_FRAME_RECT:
                return data
            if mtype == MSG_ERROR:
                raise ProtocolError(f"guest error on REQ_FULL_FRAME: {data}")

    def get_state(self) -> dict[str, Any]:
        self._send(MSG_GET_STATE)
        while True:
            mtype, data = self.recv_one()
            if mtype == MSG_STATE:
                return data
            if mtype == MSG_ERROR:
                raise ProtocolError(f"guest error on GET_STATE: {data}")
