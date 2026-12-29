#!/usr/bin/env python3
"""Decode a packet capture of an app talking to XREAL One-family glasses over their USB network.

Made to see how an app built on XREAL's own SDK drives host render: which control commands it sends, the head poses it
streams to the glasses' remote tracker and how far ahead of the glasses' sensor clock their timestamps run, its render
messages (frame info) and the glasses' sensor stream. Read only: it never talks to the glasses.

Record on a Mac (the glasses' interface has a 169.254.x.x address; start it before the app):

    sudo tcpdump -i en5 -w ~/Desktop/xreal-sdk.pcap port 52998 or port 52999

then:

    python3 scripts/xreal-capture.py ~/Desktop/xreal-sdk.pcap [--csv poses.csv] [--all-commands]

Formats are the ones Pocket XR already speaks (Sources/PocketXRCore/ControlWire.swift, ImuFramer.swift,
HostRender.swift):

- 52999, the control link: frames of u16 type, u32 length (big endian), body. An RPC body is a u32 big endian id (top
  bit set on requests) and a protobuf, the request in field 3, the answer in field 4 {1 result, 2 value, 3 value2}.
  Type 11000 (0x2AF8) is a device message: a 32-byte little endian header (category u64 at 0, description length u32
  at 16, message length u32 at 28), the description, the message. Category 0x10 carries perception messages (the
  poses: PerceptionMsg {1 GUID {1 high, 2 low}, 2 type, 3 definition, 4 DevicePose {1 Transform {1 position, 2
  rotation x y z w}, 2 time, 3 time, 4 tracking reason, 5..9 Vector3f}}); category 32 carries render messages, each
  framed again as u16 id, u32 length, protobuf (205 glasses mode, 102 frame info, ...).
- 52998, the sensor stream from the glasses: magic 0x28 (or 0x27) 0x36, u32 big endian length 128, a little endian
  body with the time in ns at 0x08, the report type at 0x18 (0x0B IMU) and the gyro xyz f32 rad/s at 0x1C.

Only the standard library is used, so it runs on macOS's own Python as well.
"""

import argparse
import math
import struct
import sys
from collections import Counter, defaultdict

CONTROL_PORT = 52999
SENSOR_PORT = 52998
HEARTBEAT = 10000
DEVICE_MESSAGE = 0x2AF8
CAT_PERCEPTION = 0x10
CAT_RENDER = 32
IMU_TYPE = 0x0B
IMU_BODY = 128
FORBIDDEN = {10079, 10325, 10326, 10327, 10328}

NAMES = {
    10000: "heartbeat", 10015: "factory calibration", 10025: "serial", 10273: "3D get", 10274: "3D set",
    10277: "Ultrawide get", 10278: "Ultrawide set", 10279: "recenter", 10280: "net log", 10281: "scene mode",
    10284: "space mode set", 10396: "size range", 10397: "size get", 10398: "size set", 10400: "distance get",
    10404: "Spatial Anchor get", 10405: "Spatial Anchor set", 10421: "space mode get", 10424: "diagonal range",
    10425: "diagonal get", 11000: "device message",
}
RENDER_NAMES = {
    100: "full record", 101: "simple record", 102: "frame info", 200: "close encrypt", 201: "close encrypt",
    202: "render heartbeat", 203: "update HMD info", 204: "DP vsync info", 205: "set glasses mode",
}
FRAME_INFO_FIELDS = {
    3: "frame_number", 4: "warp_mode", 5: "guid_high", 6: "guid_low", 7: "buffer_mode", 8: "pose_time",
    9: "unknown9", 10: "data_device_time", 11: "eye", 12: "unknown12", 13: "unknown13",
}
POSE_VECTOR_FIELDS = (5, 6, 7, 8, 9)


# ---------------------------------------------------------------------------------------------------------------------
# capture files


class CaptureError(Exception):
    pass


WARNINGS = []
SNAPPED = [0]  # packets recorded shorter than they were (tcpdump -s)


def warn(msg):
    if msg not in WARNINGS:
        WARNINGS.append(msg)


class _Bytes(bytes):
    def close(self):
        pass


def read_packets(path):
    """Yields (time in ns, link type, frame bytes) from a pcap or pcapng file, mapped rather than read whole."""
    import mmap
    try:
        f = open(path, "rb")
    except OSError as e:
        raise CaptureError("can't open %s: %s" % (path, e.strerror or e))
    with f:
        try:
            data = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
        except ValueError:  # empty file
            raise CaptureError("file is empty")
        except OSError:  # not a regular file (a pipe, say): read it whole
            data = _Bytes(f.read())
        try:
            if len(data) < 24:
                raise CaptureError("file too short to be a capture")
            magic = data[:4]
            if magic == b"\x0a\x0d\x0d\x0a":
                yield from _pcapng(data)
                return
            for endian in ("<", ">"):
                m = struct.unpack(endian + "I", magic)[0]
                if m in (0xA1B2C3D4, 0xA1B23C4D):
                    nano = m == 0xA1B23C4D
                    link = struct.unpack(endian + "I", data[20:24])[0] & 0x0FFFFFFF
                    pos = 24
                    while pos + 16 <= len(data):
                        sec, frac, incl, _orig = struct.unpack(endian + "IIII", data[pos:pos + 16])
                        pos += 16
                        if incl > len(data) - pos:
                            warn("the capture file ends part way through a packet (truncated recording)")
                            break
                        if incl < _orig:
                            SNAPPED[0] += 1
                        t = sec * 1_000_000_000 + (frac if nano else frac * 1000)
                        yield t, link, data[pos:pos + incl]
                        pos += incl
                    if 0 < len(data) - pos < 16:
                        warn("the capture file ends part way through a packet header (truncated recording)")
                    return
            raise CaptureError("not a pcap or pcapng file")
        finally:
            data.close()


def _pcapng(data):
    pos = 0
    endian = "<"
    links = []  # per interface: (link type, ticks per second, offset ns)
    simple = 0
    while pos + 12 <= len(data):
        btype = struct.unpack(endian + "I", data[pos:pos + 4])[0]
        if btype == 0x0A0D0D0A:  # section header: its byte order mark decides the endianness
            bom = data[pos + 8:pos + 12]
            endian = "<" if bom == b"\x4d\x3c\x2b\x1a" else ">"
            links = []
        blen = struct.unpack(endian + "I", data[pos + 4:pos + 8])[0]
        if blen < 12 or pos + blen > len(data):
            warn("the capture file ends part way through a block (truncated recording)")
            break
        body = data[pos + 8:pos + blen - 4]
        if btype == 1 and len(body) >= 8:  # interface description
            link = struct.unpack(endian + "H", body[:2])[0]
            per_s = 1_000_000  # default resolution: microseconds
            offset_ns = 0
            opt = 8
            while opt + 4 <= len(body):
                code, olen = struct.unpack(endian + "HH", body[opt:opt + 4])
                if code == 0:
                    break
                val = body[opt + 4:opt + 4 + olen]
                if len(val) < olen:
                    break
                if code == 9 and olen >= 1:
                    r = val[0]
                    per_s = 2 ** (r & 0x7F) if r & 0x80 else 10 ** r
                elif code == 14 and olen >= 8:
                    offset_ns = struct.unpack(endian + "q", val[:8])[0] * 1_000_000_000
                opt += 4 + ((olen + 3) & ~3)
            links.append((link, per_s, offset_ns))
        elif btype == 6 and len(body) >= 20:  # enhanced packet
            iface, hi, lo, incl, _orig = struct.unpack(endian + "IIIII", body[:20])
            if incl < _orig:
                SNAPPED[0] += 1
            if incl > len(body) - 20:
                warn("some packet blocks claim more bytes than they hold (damaged file)")
            if iface >= len(links):
                warn("some packets name an interface the file never described; they were skipped")
            else:
                link, per_s, offset_ns = links[iface]
                yield ((hi << 32) | lo) * 1_000_000_000 // per_s + offset_ns, link, body[20:20 + incl]
        elif btype == 3:  # simple packet: no time, can't be placed
            simple += 1
        pos += blen
    if simple:
        warn("%d simple packet blocks (no timestamps) were skipped; record with tcpdump -w to get timed packets" %
             simple)


UNSUPPORTED_LINKS = Counter()
IPV6 = [0]


def ip_packet(link, frame):
    """The IPv4 packet inside a link-layer frame, or None."""
    if link == 1:  # Ethernet
        if len(frame) < 14:
            return None
        etype = struct.unpack(">H", frame[12:14])[0]
        off = 14
        while etype in (0x8100, 0x88A8) and len(frame) >= off + 4:  # VLAN tags
            etype = struct.unpack(">H", frame[off + 2:off + 4])[0]
            off += 4
        if etype == 0x86DD:
            IPV6[0] += 1
        return frame[off:] if etype == 0x0800 else None
    if link == 0:  # BSD loopback / null: 4-byte family in host order
        if len(frame) < 4:
            return None
        fam = struct.unpack("<I", frame[:4])[0]
        if fam not in (2, 0x02000000):
            return None
        return frame[4:]
    if link == 108:  # OpenBSD loopback, family big endian
        return frame[4:] if len(frame) >= 4 and struct.unpack(">I", frame[:4])[0] == 2 else None
    if link in (12, 14, 101, 228):  # raw IP (228: raw IPv4)
        return frame if frame and frame[0] >> 4 == 4 else None
    if link == 113:  # Linux cooked
        return frame[16:] if len(frame) >= 16 and struct.unpack(">H", frame[14:16])[0] == 0x0800 else None
    if link == 276:  # Linux cooked v2
        return frame[20:] if len(frame) >= 20 and struct.unpack(">H", frame[:2])[0] == 0x0800 else None
    if link in (149, 258):  # Apple PKTAP (tcpdump -k, -i pktap): header length, next-header type, inner link type
        if len(frame) < 12:
            return None
        hlen, _next, inner = struct.unpack("<III", frame[:12])
        if hlen < 12 or hlen > len(frame) or inner in (149, 258):
            return None
        return ip_packet(inner, frame[hlen:])
    UNSUPPORTED_LINKS[link] += 1
    return None


def parse_ip(pkt):
    """(src, dst, proto, sport, dport, flags, seq, payload) for TCP/UDP over IPv4, or None."""
    if len(pkt) < 20 or pkt[0] >> 4 != 4:
        return None
    ihl = (pkt[0] & 0x0F) * 4
    total = struct.unpack(">H", pkt[2:4])[0]
    if ihl < 20 or total < ihl:
        return None
    pkt = pkt[:min(total, len(pkt))]
    proto = pkt[9]
    src = ".".join(str(b) for b in pkt[12:16])
    dst = ".".join(str(b) for b in pkt[16:20])
    frag = struct.unpack(">H", pkt[6:8])[0]
    if frag & 0x1FFF:  # a later fragment: no transport header
        return None
    seg = pkt[ihl:]
    if proto == 6 and len(seg) >= 20:
        sport, dport, seq = struct.unpack(">HHI", seg[:8])
        doff = (seg[12] >> 4) * 4
        if doff < 20 or doff > len(seg):
            return None
        return src, dst, 6, sport, dport, seg[13], seq, seg[doff:]
    if proto == 17 and len(seg) >= 8:
        sport, dport = struct.unpack(">HH", seg[:4])
        return src, dst, 17, sport, dport, 0, 0, seg[8:]
    return None


class TcpStream:
    """Puts one direction of a TCP connection back in order and hands the bytes on with the time they completed."""

    MAX_PENDING = 512

    def __init__(self, sink):
        self.sink = sink
        self.next = None
        self.pending = {}  # seq -> (capture time, payload)
        self.gaps = 0
        self.gap_times = []
        self.retransmitted = 0

    def segment(self, t, flags, seq, payload):
        if flags & 0x02:  # SYN: a new connection on these ports, data starts at a frame boundary
            self.next = (seq + 1) & 0xFFFFFFFF
            self.pending.clear()
            self.sink.reset(synced=True)
            if not payload:
                return
            seq = (seq + 1) & 0xFFFFFFFF
        if not payload:
            return
        if self.next is None:  # the capture starts part way into the connection
            self.next = seq
            self.sink.reset(synced=False)
        rel = self._rel(seq)
        if rel <= 0:  # in order, or a retransmission maybe with new bytes at its end
            skip = -rel
            if skip >= len(payload):
                self.retransmitted += 1
                return
            self._deliver(t, payload[skip:])
            self._drain(t)
        else:
            if seq not in self.pending or len(payload) > len(self.pending[seq][1]):
                self.pending[seq] = (t, payload)
            if len(self.pending) > self.MAX_PENDING:  # bytes the capture never saw: jump over the hole
                self._skip_gap()

    def _rel(self, seq):
        rel = (seq - self.next) & 0xFFFFFFFF
        return rel - 0x100000000 if rel >= 0x80000000 else rel

    def _deliver(self, t, data):
        self.next = (self.next + len(data)) & 0xFFFFFFFF
        self.sink.feed(t, data)

    def _drain(self, t=None):
        """Delivers held segments that now follow on: at time t (the packet that filled the hole), or with no t at
        each segment's own capture time (after jumping a hole the capture never filled)."""
        while self.pending:
            ready = [s for s in self.pending if self._rel(s) <= 0]
            if not ready:
                return
            for seq in sorted(ready, key=self._rel):
                if seq not in self.pending:
                    continue
                st, data = self.pending.pop(seq)
                skip = -self._rel(seq)
                if skip < len(data):
                    self._deliver(st if t is None else max(t, st), data[skip:])
                else:
                    self.retransmitted += 1

    def _skip_gap(self):
        first = min(self.pending, key=lambda s: (s - self.next) & 0xFFFFFFFF)
        self.gaps += 1
        self.gap_times.append(self.pending[first][0])
        self.sink.reset(synced=False)
        self.next = first
        self._drain()

    def finish(self):
        while self.pending:
            self._skip_gap()


# ---------------------------------------------------------------------------------------------------------------------
# protobuf


def pb_parse(b):
    """{field: [(wire type, value)]}, value an int (varint, fixed32 bits, fixed64 bits) or bytes; None if malformed."""
    out = defaultdict(list)
    i, n = 0, len(b)

    def varint():
        nonlocal i
        v = shift = 0
        while i < n:
            c = b[i]
            i += 1
            v |= (c & 0x7F) << shift
            if not c & 0x80:
                return v
            shift += 7
            if shift > 70:
                return None
        return None

    while i < n:
        key = varint()
        if key is None:
            return None
        field, wire = key >> 3, key & 7
        if field == 0:
            return None
        if wire == 0:
            v = varint()
            if v is None:
                return None
        elif wire == 5:
            if i + 4 > n:
                return None
            v = struct.unpack("<I", b[i:i + 4])[0]
            i += 4
        elif wire == 1:
            if i + 8 > n:
                return None
            v = struct.unpack("<Q", b[i:i + 8])[0]
            i += 8
        elif wire == 2:
            ln = varint()
            if ln is None or ln > n - i:
                return None
            v = bytes(b[i:i + ln])
            i += ln
        else:
            return None
        out[field].append((wire, v))
    return out


def f32(bits):
    return struct.unpack("<f", struct.pack("<I", bits & 0xFFFFFFFF))[0]


def last(pb, field, wire=None):
    vals = pb.get(field) if pb else None
    if not vals:
        return None
    for w, v in reversed(vals):
        if wire is None or w == wire:
            return v
    return None


def floats(b, count):
    """Fields 1..count of a message of floats (proto3 leaves zeros out)."""
    pb = pb_parse(b) if isinstance(b, (bytes, bytearray)) else None
    if pb is None:
        return None
    return [f32(last(pb, k, 5) or 0) for k in range(1, count + 1)]


def show_pb(pb, depth=0):
    """A short one-line view of a parsed protobuf."""
    if pb is None:
        return "<not protobuf>"
    parts = []
    for field in sorted(pb):
        for wire, v in pb[field]:
            if wire == 0:
                s = str(v)
            elif wire == 5:
                s = "%gf(0x%08x)" % (f32(v), v)
            elif wire == 1:
                s = "0x%016x" % v
            else:
                sub = pb_parse(v) if depth < 3 and v else None
                s = "{%s}" % show_pb(sub, depth + 1) if sub else (v.hex() if len(v) <= 24 else "<%d bytes>" % len(v))
            parts.append("%d:%s" % (field, s))
    return " ".join(parts)


# ---------------------------------------------------------------------------------------------------------------------
# the two streams


class SensorFramer:
    """The glasses' sensor stream: IMU sample times and gyros, with the capture time they arrived."""

    def __init__(self, out):
        self.out = out
        self.buf = bytearray()
        self.resyncs = 0
        self.bad = 0

    def reset(self, synced=True):
        self.buf = bytearray()

    def feed(self, t, data):
        buf = self.buf
        buf += data
        pos = 0
        n = len(buf)
        while n - pos >= 6:
            if buf[pos] not in (0x28, 0x27) or buf[pos + 1] != 0x36 or struct.unpack(">I", buf[pos + 2:pos + 6])[0] != IMU_BODY:
                pos += 1
                self.resyncs += 1
                continue
            if n - pos < 6 + IMU_BODY:
                break
            body = buf[pos + 6:pos + 6 + IMU_BODY]
            if struct.unpack("<I", body[0x18:0x1C])[0] == IMU_TYPE:
                ts = struct.unpack("<Q", body[0x08:0x10])[0]
                gyro = struct.unpack("<fff", body[0x1C:0x28])
                if all(math.isfinite(g) for g in gyro):
                    self.out.append((t, ts, gyro))
                else:
                    self.bad += 1
            pos += 6 + IMU_BODY
        del buf[:pos]


class ControlFramer:
    """The control link, one direction: frames with the capture time they completed.

    After a hole, or when the capture starts part way into the connection, a frame header is only believed if it is
    small and the header after it is believable too, so stray bytes can't swallow real frames."""

    MAX_FRAME = 1 << 20
    MAX_RESYNC_FRAME = 1 << 16

    def __init__(self, out, from_glasses):
        self.out = out
        self.from_glasses = from_glasses
        self.buf = bytearray()
        self.resyncs = 0
        self.synced = True

    def reset(self, synced=True):
        self.buf = bytearray()
        self.synced = synced

    @staticmethod
    def _plausible(buf, pos, limit):
        ftype = struct.unpack(">H", buf[pos:pos + 2])[0]
        ln = struct.unpack(">I", buf[pos + 2:pos + 6])[0]
        return (10000 <= ftype <= 12999 and ln <= limit), ftype, ln

    def feed(self, t, data):
        buf = self.buf
        buf += data
        pos = 0
        n = len(buf)
        while n - pos >= 6:
            limit = self.MAX_FRAME if self.synced else self.MAX_RESYNC_FRAME
            ok, ftype, ln = self._plausible(buf, pos, limit)
            if not ok:
                pos += 1
                self.resyncs += 1
                self.synced = False  # lost the frame boundary: the stricter check from here
                continue
            if not self.synced:
                nxt = pos + 6 + ln
                if n - nxt < 6:
                    break
                if not self._plausible(buf, nxt, self.MAX_FRAME)[0]:
                    pos += 1
                    self.resyncs += 1
                    continue
                self.synced = True
            if n - pos < 6 + ln:
                break
            self.out.append((t, self.from_glasses, ftype, bytes(buf[pos + 6:pos + 6 + ln])))
            pos += 6 + ln
        del buf[:pos]


# ---------------------------------------------------------------------------------------------------------------------
# analysis


def stats(xs):
    if not xs:
        return None
    s = sorted(xs)

    def q(p):
        return s[min(len(s) - 1, max(0, int(round(p * (len(s) - 1)))))]

    return {"n": len(s), "min": s[0], "p1": q(0.01), "med": q(0.5), "p99": q(0.99), "max": s[-1],
            "mean": sum(s) / len(s)}


def fmt_stats(st, unit="ms", scale=1.0, digits=2):
    if not st:
        return "none"
    f = "%%.%df" % digits
    return ("n %d, min %s, 1%% %s, median %s, 99%% %s, max %s %s" % (
        st["n"], f % (st["min"] * scale), f % (st["p1"] * scale), f % (st["med"] * scale), f % (st["p99"] * scale),
        f % (st["max"] * scale), unit))


class ClockMap:
    """The glasses' sensor clock against the capture's: per second of capture, the smallest (arrival - sample time),
    the way xreal-spatial-desk's lsrcard tracks it. glasses_now(t) is then an estimate of the glasses' clock at
    capture time t (slightly early by the shortest transit)."""

    def __init__(self, imu):
        self.buckets = {}
        for t, ts, _g in imu:
            k = t // 1_000_000_000
            d = t - ts
            if k not in self.buckets or d < self.buckets[k]:
                self.buckets[k] = d
        self.keys = sorted(self.buckets)

    def ok(self):
        return bool(self.buckets)

    def glasses_now(self, t):
        if not self.keys:
            return None
        k = t // 1_000_000_000
        cands = [self.buckets[x] for x in (k, k - 1) if x in self.buckets]
        if not cands:  # outside the sensor stream: nearest second
            near = min(self.keys, key=lambda x: abs(x - k))
            cands = [self.buckets[near]]
        return t - min(cands)


def gyro_at(imu_ts, imu, ts):
    """The gyro of the sample nearest sensor time ts (binary search), or None."""
    import bisect
    if not imu_ts:
        return None
    i = bisect.bisect_left(imu_ts, ts)
    best = None
    for j in (i - 1, i):
        if 0 <= j < len(imu_ts) and (best is None or abs(imu_ts[j] - ts) < abs(imu_ts[best] - ts)):
            best = j
    if best is None or abs(imu_ts[best] - ts) > 20_000_000:
        return None
    return imu[best][2]


def correlation(a, b):
    n = len(a)
    if n < 10:
        return None
    ma, mb = sum(a) / n, sum(b) / n
    va = sum((x - ma) ** 2 for x in a)
    vb = sum((y - mb) ** 2 for y in b)
    if not (va > 0 and vb > 0 and math.isfinite(va) and math.isfinite(vb)):
        return None
    c = sum((x - ma) * (y - mb) for x, y in zip(a, b)) / math.sqrt(va * vb)
    return c if math.isfinite(c) else None


def per_window_max(times_ns, window_ns):
    """The most events in any window [t, t + window) starting at an event."""
    best = 0
    j = 0
    for i, t in enumerate(times_ns):
        while times_ns[j] < t - window_ns + 1:
            j += 1
        best = max(best, i - j + 1)
    return best


def csv_text(s):
    """A text cell that can't break the row or start a spreadsheet formula."""
    s = "".join(c if c.isprintable() and c not in ',"' else " " for c in s)
    return "'" + s if s[:1] in ("=", "+", "-", "@") else s


def relative_turn_rates(seq):
    """(mid stamp ns, turn rate rad/s) from pose orientations about 10 ms of stamps apart, at most ~3000 of them."""
    series = []
    j = 0
    step = max(1, len(seq) // 3000)
    for i in range(0, len(seq), step):
        r1 = seq[i]
        if j < i:
            j = i
        while j < len(seq) and seq[j]["ts"] < r1["ts"] + 10_000_000:
            j += 1
        if j >= len(seq):
            break
        r2 = seq[j]
        dt = (r2["ts"] - r1["ts"]) / 1e9
        if dt <= 0 or dt > 0.05:
            continue
        x1, y1, z1, w1 = r1["q"]
        x2, y2, z2, w2 = r2["q"]
        rw = w1 * w2 + x1 * x2 + y1 * y2 + z1 * z2  # relative turn q1^-1 * q2
        rx = w1 * x2 - x1 * w2 - y1 * z2 + z1 * y2
        ry = w1 * y2 + x1 * z2 - y1 * w2 - z1 * x2
        rz = w1 * z2 - x1 * y2 + y1 * x2 - z1 * w2
        ang = 2 * math.atan2(math.sqrt(rx * rx + ry * ry + rz * rz), abs(rw))
        if math.isfinite(ang):
            series.append(((r1["ts"] + r2["ts"]) // 2, ang / dt))
    return series


def lag_search(series, imu_ts_sorted, imu_by_ts, reach_ms):
    """The shift (ms) of the gyro that best matches the poses' turn rates, and its correlation; coarse 2 ms steps then
    1 ms around the best."""
    def corr_at(shift_ms):
        a, b = [], []
        for t_mid, w in series:
            g = gyro_at(imu_ts_sorted, imu_by_ts, t_mid + shift_ms * 1_000_000)
            if g is not None:
                a.append(w)
                b.append(math.sqrt(sum(x * x for x in g)))
        return correlation(a, b)

    best = None
    for shift in range(-reach_ms, reach_ms + 1, 2):
        c = corr_at(shift)
        if c is not None and (best is None or c > best[1]):
            best = (shift, c)
    if best:
        for shift in (best[0] - 1, best[0] + 1):
            if -reach_ms <= shift <= reach_ms:
                c = corr_at(shift)
                if c is not None and c > best[1]:
                    best = (shift, c)
    return best


def analyse_pose_group(p, group, imu, clock, imu_ts_sorted, imu_by_ts, holes):
    """The report for one stream of perception messages (one description, GUID, definition and type)."""
    import bisect
    times = [r["t"] for r in group]
    span = (times[-1] - times[0]) / 1e9
    p("DevicePose fields present: %s" % dict(Counter(tuple(r["fields"]) for r in group)))
    p("%d messages%s" % (len(group), ", %.0f/s over %.1f s" % (len(group) / span, span) if span > 0 else ""))
    if holes:
        p("  note: the capture missed some of the host's control-link packets (%d holes); poses in them are missing,"
          " the rest keep their own times" % holes)
    gaps = [(b - a) / 1e6 for a, b in zip(times, times[1:])]
    p("send gaps (capture time): %s" % fmt_stats(stats(gaps)))
    p("most messages in any 100 ms: %d (steady 1 kHz would be ~100)" % per_window_max(times, 100_000_000))
    with_ts = [r for r in group if r["ts"] is not None]
    if not with_ts:
        wires = Counter(w for r in group for w in r["ts_wires"])
        p("no varint time in DevicePose field 2%s: leads can't be measured" % (
            " (field 2 seen with wire types %s)" % dict(wires) if wires else ""))
        return
    tss = [r["ts"] for r in with_ts]
    dts = [(b - a) / 1e6 for a, b in zip(tss, tss[1:])]
    p("timestamp (field 2) step: %s; %d not rising" % (fmt_stats(stats(dts)), sum(1 for d in dts if d <= 0)))
    ts3 = [r for r in with_ts if r["ts3"] is not None]
    if ts3:
        p("field 3 present on %d; field 3 - field 2: %s" % (
            len(ts3), fmt_stats(stats([(r["ts3"] - r["ts"]) / 1e6 for r in ts3]))))
    reasons = Counter(r["reason"] for r in group if r["reason"] is not None)
    if reasons:
        p("tracking reason (field 4): %s" % dict(reasons))
    if not imu:
        p("no sensor stream in the capture: leads can't be measured against the glasses' clock")
        return

    arrivals = [x[0] for x in imu]
    lead_newest, lead_now = [], []
    for r in with_ts:
        i = bisect.bisect_right(arrivals, r["t"]) - 1
        if i >= 0:
            lead_newest.append((r["ts"] - imu[i][1]) / 1e6)
        gn = clock.glasses_now(r["t"])
        if gn is not None:
            lead_now.append((r["ts"] - gn) / 1e6)
    p()
    p("How far ahead the timestamps run (positive = stamped in the future):")
    p("  vs the newest sensor sample received before the message left: %s" % fmt_stats(stats(lead_newest)))
    p("  vs the glasses' clock now, estimated from the sensor stream (reads high by the shortest sensor transit,"
      " about 1 ms): %s" % fmt_stats(stats(lead_now)))
    p("  (raw samples, like Pocket XR's baseline, read 0 or a little below against the newest sample)")

    if any(r["vec"] for r in group):
        p()
        p("Vector fields against the gyro at the message's time (|v| vs |gyro| correlation; near 1 marks angular"
          " velocity):")
        for k in POSE_VECTOR_FIELDS:
            a, b = [], []
            for r in with_ts:
                v = r["vec"].get(k)
                if not v:
                    continue
                g = gyro_at(imu_ts_sorted, imu_by_ts, r["ts"])
                if g is None:
                    continue
                a.append(math.sqrt(sum(x * x for x in v)))
                b.append(math.sqrt(sum(x * x for x in g)))
            if not a:
                continue
            c = correlation(a, b)
            ex = max((r["vec"][k] for r in group if r["vec"].get(k)), key=lambda v: sum(x * x for x in v))
            moving = [x / y for x, y in zip(a, b) if y > 0.05]
            p("  field %d: on %d messages, correlation %s, largest (%.4f, %.4f, %.4f), |v|/|gyro| median %s" % (
                k, len(a), "%.3f" % c if c is not None else "n/a", ex[0], ex[1], ex[2],
                "%.3f" % stats(moving)["med"] if moving else "n/a (head still)"))

    # do the orientations match their stamps? the best gyro shift against the poses' own turn rates: 0 = each
    # orientation turned to its stamp; -lead = only the stamp moved ahead; +x = orientation predicted x ms but the
    # stamp left at the sample time
    p()
    seq = [r for r in with_ts if r["q"]]
    series = relative_turn_rates(seq)
    turning = sum(1 for _t, w in series if w > 0.3)
    if len(series) < 50 or turning < max(25, len(series) // 10):
        p("Orientation vs its stamp: not enough head turning in the capture to tell (turn your head while recording).")
        return
    biggest = max([abs(x) for x in lead_newest] or [0])
    reach = int(min(300, max(120, biggest + 40)))
    best = lag_search(series, imu_ts_sorted, imu_by_ts, reach)
    if not best or best[1] < 0.5:
        p("Orientation vs its stamp: no clear match with the gyro (best correlation %s); can't tell." % (
            "%.2f" % best[1] if best else "n/a"))
        return
    edge = " (at the edge of the +/-%d ms searched: the true shift may be larger)" % reach if abs(best[0]) >= reach - 1 \
        else ""
    p("Orientation vs its stamp: the poses' turning lines up best with the gyro %+d ms from the stamp (correlation"
      " %.3f)%s." % (best[0], best[1], edge))
    p("  0: each orientation was turned to its stamp (if the stamps also run ahead, a real prediction).")
    p("  negative, about minus the lead: only the stamp was moved ahead, the orientation is the sample's own.")
    p("  positive: the orientation was predicted ahead but stamped with the sample time.")


def analyse(path, csv_path=None, all_commands=False, out=sys.stdout):
    def p(*a):
        print(*a, file=out)

    import os
    WARNINGS.clear()
    UNSUPPORTED_LINKS.clear()
    SNAPPED[0] = IPV6[0] = 0
    if csv_path:  # check now, write at the end: a failed run must not leave the file empty
        if os.path.exists(csv_path):
            if os.path.exists(path) and os.path.samefile(csv_path, path):
                raise CaptureError("the CSV path is the capture itself; pick another file")
            if not os.path.isfile(csv_path) or not os.access(csv_path, os.W_OK):
                raise CaptureError("can't write %s" % csv_path)
        elif not os.access(os.path.dirname(os.path.abspath(csv_path)), os.W_OK):
            raise CaptureError("can't write %s: its folder is missing or not writable" % csv_path)

    imu = []
    frames = []
    flows = defaultdict(lambda: [0, 0])  # (src, sport, dst, dport, proto) -> [packets, bytes]
    streams = {}
    sinks = []
    links = Counter()
    first_t = last_t = None
    packets = 0
    non_ip = 0

    for t, link, frame in read_packets(path):
        packets += 1
        links[link] += 1
        first_t = t if first_t is None else min(first_t, t)
        last_t = t if last_t is None else max(last_t, t)
        pkt = ip_packet(link, frame)
        parsed = parse_ip(pkt) if pkt is not None else None
        if parsed is None:
            non_ip += 1
            continue
        src, dst, proto, sport, dport, flags, seq, payload = parsed
        key = (src, sport, dst, dport, proto)
        flows[key][0] += 1
        flows[key][1] += len(payload)
        if proto != 6:
            continue
        port = sport if sport in (CONTROL_PORT, SENSOR_PORT) else dport if dport in (CONTROL_PORT, SENSOR_PORT) else None
        if port is None:
            continue
        if key not in streams:
            from_glasses = sport == port
            if port == SENSOR_PORT:
                sink = SensorFramer(imu) if from_glasses else None
            else:
                sink = ControlFramer(frames, from_glasses)
            streams[key] = TcpStream(sink) if sink else None
            if sink:
                sinks.append((key, sink, streams[key]))
        st = streams[key]
        if st:
            st.segment(t, flags, seq, payload)

    for _k, _s, st in sinks:
        st.finish()

    if packets == 0:
        p("No packets in the capture.")
        for w in WARNINGS:
            p("warning: %s" % w)
        return 1
    t0 = first_t
    rel = lambda t: (t - t0) / 1e9  # noqa: E731
    imu.sort(key=lambda x: x[0])
    frames.sort(key=lambda x: x[0])

    p("== Capture: %s" % path)
    p("%d packets over %.1f s; link types %s; %d not IPv4 TCP/UDP" % (
        packets, (last_t - first_t) / 1e9, dict(links), non_ip))
    for w in WARNINGS:
        p("warning: %s" % w)
    if SNAPPED[0]:
        p("warning: %d packets were recorded cut short (tcpdump's -s limit); record without -s, or with -s 0, or the"
          " streams read as full of holes" % SNAPPED[0])
    if IPV6[0]:
        p("warning: %d IPv6 packets were not decoded (this script reads IPv4 only)" % IPV6[0])
    if UNSUPPORTED_LINKS:
        p("warning: link types this script can't read: %s (packets %s); record with tcpdump -i <interface> -w" % (
            sorted(UNSUPPORTED_LINKS), sum(UNSUPPORTED_LINKS.values())))
    p()
    p("Flows (packets, payload bytes):")
    for (src, sport, dst, dport, proto), (pk, by) in sorted(flows.items(), key=lambda kv: -kv[1][1])[:20]:
        p("  %s %s:%d -> %s:%d  %d pkts, %d bytes" % ("TCP" if proto == 6 else "UDP", src, sport, dst, dport, pk, by))
    control_holes = 0
    for key, sink, st in sinks:
        notes = []
        if st.gaps:
            notes.append("%d holes in the capture" % st.gaps)
            if isinstance(sink, ControlFramer) and not sink.from_glasses:
                control_holes += st.gaps
        if getattr(sink, "bad", 0):
            notes.append("%d sensor samples with a non-number gyro dropped" % sink.bad)
        if getattr(sink, "resyncs", 0):
            notes.append("%d bytes skipped to find frames" % sink.resyncs)
        if notes:
            p("  note %s:%d -> %s:%d: %s" % (key[0], key[1], key[2], key[3], ", ".join(notes)))
    if not any(k[1] == CONTROL_PORT or k[3] == CONTROL_PORT for k in flows):
        p("  No control link (port %d) in the capture. If the app talks to the glasses some other way, look at the"
          " flows above." % CONTROL_PORT)
    p()

    # -- sensor stream ------------------------------------------------------------------------------------------------
    clock = ClockMap(imu)
    imu_ts = [x[1] for x in imu]
    imu_by_ts = sorted(imu, key=lambda x: x[1])
    imu_ts_sorted = [x[1] for x in imu_by_ts]
    p("== Sensor stream (port %d, glasses -> host)" % SENSOR_PORT)
    if imu:
        steps = [(b - a) / 1e6 for a, b in zip(imu_ts, imu_ts[1:]) if b > a]
        arrivals = [x[0] for x in imu]
        span = (arrivals[-1] - arrivals[0]) / 1e9
        p("%d IMU samples%s; sample time step %s" % (
            len(imu), ", %.0f/s" % (len(imu) / span) if span > 0 else "", fmt_stats(stats(steps))))
        p("arrival bursts: most samples arriving in any 10 ms: %d (steady 1 kHz would be ~10)" % per_window_max(
            arrivals, 10_000_000))
    else:
        p("none (the app did not open the sensor stream, or the capture missed it): pose leads can't be measured"
          " against the glasses' clock.")
    p()

    # -- control link -------------------------------------------------------------------------------------------------
    requests = {}
    commands = []
    cmd_counts = Counter()
    cmd_values = defaultdict(Counter)
    device = Counter()
    poses = []
    render = []
    heartbeats = Counter()
    glasses_rpc = Counter()

    def req_text(req):
        if req is None:
            return "<not protobuf>"
        return show_pb(req) if req else "(empty)"

    for t, from_glasses, ftype, body in frames:
        if ftype == HEARTBEAT:
            heartbeats["glasses" if from_glasses else "host"] += 1
            continue
        if ftype == DEVICE_MESSAGE:
            if len(body) < 32:
                continue
            cat = struct.unpack("<Q", body[0:8])[0]
            dlen = struct.unpack("<I", body[16:20])[0]
            mlen = struct.unpack("<I", body[28:32])[0]
            if 32 + dlen + mlen > len(body):
                device[("glasses" if from_glasses else "host", cat, "<truncated>")] += 1
                continue
            desc = body[32:32 + dlen].decode("utf-8", "replace")
            msg = body[32 + dlen:32 + dlen + mlen]
            device[("glasses" if from_glasses else "host", cat, desc)] += 1
            if cat == CAT_PERCEPTION:
                pm = pb_parse(msg)
                if pm is None:
                    continue
                dp_b = last(pm, 4, 2)
                dp = pb_parse(dp_b) if dp_b else None
                guid = pb_parse(last(pm, 1, 2) or b"") or {}
                rec = {"t": t, "from_glasses": from_glasses, "desc": desc, "type": last(pm, 2, 0) or 0,
                       "definition": last(pm, 3, 0) or 0, "guid": (last(guid, 1, 0) or 0, last(guid, 2, 0) or 0),
                       "fields": sorted(dp) if dp else [], "ts": None, "ts3": None, "q": None, "vec": {},
                       "reason": None, "ts_wires": []}
                if dp:
                    rec["ts"] = last(dp, 2, 0)
                    rec["ts3"] = last(dp, 3, 0)
                    rec["ts_wires"] = [w for w, _v in dp.get(2, [])]
                    rec["reason"] = last(dp, 4, 0)
                    tr = pb_parse(last(dp, 1, 2) or b"")
                    if tr:
                        rot = last(tr, 2, 2)
                        q = floats(rot, 4) if rot is not None else None
                        rec["q"] = q if q and all(math.isfinite(x) for x in q) else None
                    for k in POSE_VECTOR_FIELDS:
                        v = last(dp, k, 2)
                        if v is not None:
                            vv = floats(v, 3)
                            if vv and all(math.isfinite(x) for x in vv):
                                rec["vec"][k] = vv
                poses.append(rec)
            elif cat == CAT_RENDER:
                pos = 0
                while len(msg) - pos >= 6:
                    rid = struct.unpack(">H", msg[pos:pos + 2])[0]
                    rlen = struct.unpack(">I", msg[pos + 2:pos + 6])[0]
                    if rlen > len(msg) - pos - 6:
                        render.append((t, from_glasses, rid, None, msg[pos:]))
                        break
                    rb = msg[pos + 6:pos + 6 + rlen]
                    render.append((t, from_glasses, rid, pb_parse(rb), rb))
                    pos += 6 + rlen
            continue
        if len(body) < 4:
            continue
        rid = struct.unpack(">I", body[:4])[0]
        pb = pb_parse(body[4:])
        is_request = bool(rid & 0x80000000)
        if is_request and not from_glasses:
            req = pb_parse(last(pb, 3, 2) or b"") if pb is not None else None
            requests[rid & 0x7FFFFFFF] = len(commands)
            cmd_counts[ftype] += 1
            cmd_values[ftype][req_text(req)] += 1
            commands.append({"t": t, "type": ftype, "req": req, "answer": None})
        elif not is_request and from_glasses:
            ans = pb_parse(last(pb, 4, 2) or b"") if pb is not None else None
            i = requests.get(rid & 0x7FFFFFFF)
            if i is not None and commands[i]["type"] == ftype and commands[i]["answer"] is None:
                commands[i]["answer"] = (t, ans)
        else:
            glasses_rpc[(ftype, "request" if is_request else "answer",
                         "from glasses" if from_glasses else "from host")] += 1

    p("== Control link commands (port %d), host -> glasses" % CONTROL_PORT)
    p("heartbeats: %s" % (dict(heartbeats) or "none"))
    if cmd_counts:
        p("by command:")
        for ftype, n in sorted(cmd_counts.items()):
            vals = "; ".join("%s x%d" % (v, c) for v, c in cmd_values[ftype].most_common(4))
            flag = "  <-- FORBIDDEN id seen" if ftype in FORBIDDEN else ""
            p("  %d %-20s x%-5d %s%s" % (ftype, NAMES.get(ftype, "?"), n, vals, flag))
        p("in order%s:" % ("" if all_commands else " (repeats of the same command and request folded)"))
        prev = None
        folded = 0
        for c in commands:
            sig = (c["type"], req_text(c["req"]))
            if not all_commands and sig == prev:
                folded += 1
                continue
            if folded:
                p("      ... repeated %d more times" % folded)
                folded = 0
            prev = sig
            ans = c["answer"]
            if ans:
                a = ans[1]
                if a is None:
                    ans_s = "-> answer not protobuf (%.0f ms)" % ((ans[0] - c["t"]) / 1e6)
                else:
                    rest = show_pb({k: v for k, v in a.items() if k != 1})
                    ans_s = "-> result %s value %s (%.0f ms)" % (last(a, 1, 0) or 0, rest or "none",
                                                                  (ans[0] - c["t"]) / 1e6)
            else:
                ans_s = "-> no answer"
            p("  %8.3f s  %d %-20s %s %s" % (rel(c["t"]), c["type"], NAMES.get(c["type"], "?"), req_text(c["req"]),
                                              ans_s))
        if folded:
            p("      ... repeated %d more times" % folded)
    else:
        p("no RPC commands from the host")
    if glasses_rpc:
        p("other RPC traffic: %s" % dict(glasses_rpc))
    p()

    p("== Device messages (0x2AF8) by direction, category, description")
    for (who, cat, desc), n in sorted(device.items(), key=lambda kv: -kv[1]):
        p("  %-7s category 0x%x %-40r x%d" % (who, cat, desc, n))
    if not device:
        p("  none")
    p()

    # -- the pose streams ---------------------------------------------------------------------------------------------
    host_poses = [r for r in poses if not r["from_glasses"]]
    p("== Perception messages sent to the glasses (host -> glasses), one stream per description/GUID/definition/type")
    if not host_poses:
        p("none")
    groups = defaultdict(list)
    for r in host_poses:
        groups[(r["desc"], r["guid"], r["definition"], r["type"])].append(r)
    for (desc, guid, definition, mtype), group in sorted(groups.items(), key=lambda kv: -len(kv[1])):
        p()
        p("-- %r, GUID 0x%x/%d, definition %d, type %d" % (desc, guid[0], guid[1], definition, mtype))
        analyse_pose_group(p, group, imu, clock, imu_ts_sorted, imu_by_ts, control_holes)
    glasses_poses = [r for r in poses if r["from_glasses"]]
    if glasses_poses:
        p()
        p("perception messages from the glasses: %d, descriptions %s" % (
            len(glasses_poses), dict(Counter(r["desc"] for r in glasses_poses))))
    p()

    if csv_path:
        import bisect
        arrivals = [x[0] for x in imu]
        try:
            f = open(csv_path, "w")
        except OSError as e:
            raise CaptureError("can't write %s: %s" % (csv_path, e.strerror or e))
        with f:
            f.write("capture_s,description,guid_high,guid_low,definition,type,stamp_ns,field3_ns,lead_vs_newest_ms,"
                    "lead_vs_now_ms,qx,qy,qz,qw")
            for k in POSE_VECTOR_FIELDS:
                f.write(",f%d_x,f%d_y,f%d_z" % (k, k, k))
            f.write("\n")
            for r in host_poses:
                ln = lw = ""
                if imu and r["ts"] is not None:
                    i = bisect.bisect_right(arrivals, r["t"]) - 1
                    if i >= 0:
                        ln = "%.3f" % ((r["ts"] - imu[i][1]) / 1e6)
                    gn = clock.glasses_now(r["t"])
                    if gn is not None:
                        lw = "%.3f" % ((r["ts"] - gn) / 1e6)
                q = r["q"] or ["", "", "", ""]
                f.write("%.6f,%s,%d,%d,%d,%d,%s,%s,%s,%s,%s" % (
                    rel(r["t"]), csv_text(r["desc"]), r["guid"][0], r["guid"][1], r["definition"], r["type"],
                    r["ts"] if r["ts"] is not None else "", r["ts3"] if r["ts3"] is not None else "", ln, lw,
                    ",".join(str(x) for x in q)))
                for k in POSE_VECTOR_FIELDS:
                    v = r["vec"].get(k)
                    f.write("," + (",".join(str(x) for x in v) if v else ",,"))
                f.write("\n")
        p("%d poses written to %s%s" % (len(host_poses), csv_path, "" if host_poses else " (none: header only)"))
        p()

    # -- render messages ----------------------------------------------------------------------------------------------
    p("== Render messages (device message category 32)")
    if not render:
        p("none")
    else:
        for (who, rid), n in sorted(Counter(("glasses" if g else "host", rid) for _t, g, rid, _pb, _b in render).items()):
            p("  %-7s %d %-18s x%d" % (who, rid, RENDER_NAMES.get(rid, "?"), n))
        shown = Counter()
        for t, g, rid, pb, raw in render:
            if shown[rid] < 2:
                shown[rid] += 1
                p("  e.g. %8.3f s %d: %s" % (rel(t), rid, show_pb(pb) if pb is not None else raw.hex()[:120]))
        infos = [(t, pb) for t, g, rid, pb, _b in render if rid == 102 and not g and pb is not None]
        if infos:
            p()
            ispan = (infos[-1][0] - infos[0][0]) / 1e9
            p("Frame info (102): %d messages%s (proto3 leaves zeros out, so 'absent' also means always 0)" % (
                len(infos), ", %.1f/s" % (len(infos) / ispan) if ispan > 0 else ""))
            for field, name in sorted(FRAME_INFO_FIELDS.items()):
                vals = [(t, last(pb, field)) for t, pb in infos if last(pb, field) is not None]
                if not vals:
                    p("  %2d %-16s absent (or always 0)" % (field, name))
                    continue
                if field == 11:
                    counts = Counter(len(pb.get(11, [])) for _t, pb in infos)
                    p("  %2d %-16s entries per message %s" % (field, name, dict(counts)))
                    continue
                nums = [(t, v) for t, v in vals if isinstance(v, int)]
                distinct = sorted(set(v for _t, v in nums))
                line = "  %2d %-16s on %d of %d messages" % (field, name, len(nums), len(infos))
                if len(distinct) <= 4:
                    line += ", all of %s" % [hex(x) if x > 1 << 32 else x for x in distinct]
                else:
                    steps = [b - a for (_ta, a), (_tb, b) in zip(nums, nums[1:])]
                    timelike = clock.ok() and distinct[0] > 1_000_000_000
                    if timelike:
                        line += ", step %s" % fmt_stats(stats(steps), unit="ms", scale=1e-6)
                        ahead = [(v - clock.glasses_now(t)) / 1e6 for t, v in nums]
                        line += "; vs the glasses' clock now: %s" % fmt_stats(stats(ahead))
                    else:
                        line += ", step %s" % fmt_stats(stats(steps), unit="", digits=0)
                p(line)
    p()
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("capture", help="pcap or pcapng file")
    ap.add_argument("--csv", help="write every pose sent to the glasses to this CSV file")
    ap.add_argument("--all-commands", action="store_true", help="list every command, not folding repeats")
    a = ap.parse_args(argv)
    try:
        return analyse(a.capture, a.csv, a.all_commands)
    except CaptureError as e:
        print("error: %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
