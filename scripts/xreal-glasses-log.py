#!/usr/bin/env python3
"""Show XREAL One-family glasses' own log while another app drives them, from a Mac on their USB link.

Made to see the glasses' display rate while some app runs host render. Their compositor writes a status line about
every 1000 frames (`space:1 scene:1 plane:0 percep:100 ... fps:59_90 ...`). Read in Pocket XR's tests (not confirmed
by XREAL): the first fps number is the frames coming in, the second the rate the glasses run their display at. Their
brightness lines seem to say the same in another form (`oled_resolution:3 key 0:90:0`, the 90 going with fps _90).

What it sends, and nothing else (the same two commands Pocket XR for iOS sends, ControlWire.swift):

- 10280 (net log) = 1 once, on a control connection of its own to 169.254.2.1:52999; the glasses' modules then connect
  back to this computer on TCP 51989 and write their log as lines of text;
- the control link's heartbeat (10000) every 50 ms while it runs, as Pocket XR does, so the connection stays up;
- 10280 empty (net log off) when you stop it with Ctrl-C. The net log is the glasses' own setting, not this
  connection's: if the app you watch also uses the glasses' log (Pocket XR's host render does), this turns it off for
  that app too, and that app turning it off ends this script's log. --leave-on skips the off.

It never sends any other command, and refuses to build one (SENDABLE below).

Run it while the glasses are plugged in, then start the app you want to watch:

    python3 scripts/xreal-glasses-log.py [--out ~/Desktop/glasses-log.txt] [--all] [--interface en5]

By default it prints the lines that matter for host render (status lines, scene mode and perception switches,
brightness, errors) and, at the end, every display rate seen. --all prints every line. --out saves every line,
whatever is printed. --interface ties the connection to the glasses' network interface (System Settings > Network, or
`ifconfig`: the one with a 169.254.2.x address) when the Mac has more than one 169.254 address. Only the standard
library is used, so macOS's own Python runs it.
"""

import argparse
import re
import socket
import struct
import sys
import threading
import time
from collections import Counter

CONTROL_PORT = 52999
LOG_PORT = 51989
HEARTBEAT = 10000
NET_LOG = 10280
SENDABLE = {HEARTBEAT, NET_LOG}
IP_BOUND_IF = 25  # macOS <netinet/in.h>
MAX_LOG_CONNECTIONS = 8

KEEP = re.compile(
    r"scene_mode changed|not_shown|space:\d+ scene|Warp error|invalid scene|unsupported|unexpected metadata|"
    r"metadata_internal|metadata_size|change glasses mode|perception_type|Switch perception|pose_error|SetPoseGuid|"
    r"LSR|oled_resolution|recenter",
    re.IGNORECASE,
)
STATUS_FPS = re.compile(r"\bfps:(\d+)_(\d+)")
OLED = re.compile(r"oled_resolution:(\d+) key \d+:(\d+):")

print_lock = threading.Lock()


def say(text):
    with print_lock:
        print(text, flush=True)


def varint(v):
    out = bytearray()
    while True:
        b = v & 0x7F
        v >>= 7
        out.append(b | 0x80 if v else b)
        if not v:
            return bytes(out)


def frame(kind, body):
    if kind not in SENDABLE:
        raise ValueError(f"refusing to send command {kind}")
    return struct.pack(">HI", kind, len(body)) + body


def heartbeat_frame():
    body = bytearray(33)
    body[0] = 1
    body[1:9] = struct.pack("<Q", time.monotonic_ns())
    return frame(HEARTBEAT, bytes(body))


def net_log_frame(rpc_id, on):
    request = (varint(1 << 3) + varint(1)) if on else b""  # proto3: "off" is an empty request
    pb = varint(3 << 3 | 2) + varint(len(request)) + request
    return frame(NET_LOG, struct.pack(">I", rpc_id) + pb)


def pb_fields(pb):
    """field -> list of (wire, value) for a protobuf, or None if malformed (varints whole, bytes as bytes)."""
    out = {}
    i = 0

    def rv():
        nonlocal i
        v, shift = 0, 0
        while True:
            if i >= len(pb):
                raise ValueError
            c = pb[i]
            i += 1
            v |= (c & 0x7F) << shift
            if not c & 0x80:
                return v
            shift += 7

    try:
        while i < len(pb):
            key = rv()
            field, wire = key >> 3, key & 7
            if wire == 0:
                value = rv()
            elif wire == 2:
                n = rv()
                if i + n > len(pb):
                    return None
                value = pb[i:i + n]
                i += n
            elif wire == 5:
                if i + 4 > len(pb):
                    return None
                value = pb[i:i + 4]
                i += 4
            elif wire == 1:
                if i + 8 > len(pb):
                    return None
                value = pb[i:i + 8]
                i += 8
            else:
                return None
            out.setdefault(field, []).append((wire, value))
    except ValueError:
        return None
    return out


def result_of(pb):
    """The answer's result (field 4 -> field 1, the last of each, as Pocket XR reads it; absent means 0, done),
    or 'unreadable'."""
    top = pb_fields(pb)
    if top is None:
        return "unreadable"
    if 4 not in top:
        return 0  # no answer field: done, as Pocket XR reads it
    if top[4][-1][0] != 2:
        return "unreadable"
    inner = pb_fields(top[4][-1][1])
    if inner is None:
        return "unreadable"
    if 1 not in inner:
        return 0
    wire, v = inner[1][-1]
    if wire != 0:
        return "unreadable"
    return v - (1 << 64) if v >= 1 << 63 else v


class Control:
    """One control connection: sends heartbeats, reads and drops what comes back, notes RPC answers by id."""

    def __init__(self, glasses, interface):
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        if interface:
            s.setsockopt(socket.IPPROTO_IP, IP_BOUND_IF, socket.if_nametoindex(interface))
        s.settimeout(5)
        s.connect((glasses, CONTROL_PORT))
        s.settimeout(2)  # a send that can't go out in 2 s fails instead of hanging; reads time out and go on
        self.sock = s
        self.local = s.getsockname()[0]
        self.lock = threading.Lock()
        self.answers = {}
        self.closed = False
        self.counter = 0
        threading.Thread(target=self._beat, daemon=True).start()
        threading.Thread(target=self._read, daemon=True).start()

    def send(self, data):
        if not self.lock.acquire(timeout=3):
            raise OSError("control link busy")
        try:
            self.sock.sendall(data)
        except BaseException:
            # A send that failed or timed out may have put part of a frame on the link; nothing more may follow it,
            # or the glasses would read the next frame's bytes out of step.
            self.closed = True
            try:
                self.sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            raise
        finally:
            self.lock.release()

    def _beat(self):
        while not self.closed:
            try:
                self.send(heartbeat_frame())
            except OSError:
                self.closed = True
                return
            time.sleep(0.05)

    def _read(self):
        buf = b""
        while not self.closed:
            try:
                chunk = self.sock.recv(65536)
            except socket.timeout:
                continue
            except OSError:
                break
            if not chunk:
                break
            buf += chunk
            while len(buf) >= 6:
                kind, length = struct.unpack(">HI", buf[:6])
                if length > 1 << 20:  # out of step: move on a byte, as Pocket XR's framer does
                    buf = buf[1:]
                    continue
                if len(buf) < 6 + length:
                    break
                body, buf = buf[6:6 + length], buf[6 + length:]
                if kind == NET_LOG and len(body) >= 4:
                    rpc_id = struct.unpack(">I", body[:4])[0]
                    if rpc_id & 0x80000000:
                        continue  # a request from the glasses, not an answer
                    self.answers[rpc_id] = result_of(body[4:])
        self.closed = True

    def net_log(self, on, wait=3.0):
        """Sends net log on or off; the answer's result, None for no answer, or 'not sent: ...'."""
        self.counter += 1
        rpc_id = (self.counter & 0x7FFFFFFF) | 0x80000000
        try:
            self.send(net_log_frame(rpc_id, on))
        except OSError as e:
            return f"not sent: {e}"
        key = rpc_id & 0x7FFFFFFF
        end = time.time() + wait
        while time.time() < end and not self.closed:
            if key in self.answers:
                return self.answers[key]
            time.sleep(0.02)
        return self.answers.get(key)

    def close(self):
        self.closed = True
        try:
            self.sock.close()
        except OSError:
            pass


def describe(answer):
    if answer is None:
        return "no answer"
    if isinstance(answer, str):
        return answer
    return f"result {answer}" + (" (done)" if answer == 0 else " (refused?)")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--glasses", default="169.254.2.1", help="the glasses' address (default 169.254.2.1)")
    ap.add_argument("--interface", help="the glasses' network interface, e.g. en5 (when the Mac has several 169.254 addresses)")
    ap.add_argument("--out", help="save every log line to this file")
    ap.add_argument("--all", action="store_true", help="print every line, not only the ones that matter")
    ap.add_argument("--leave-on", action="store_true", help="don't turn the glasses' log off at the end")
    args = ap.parse_args()

    if args.interface and sys.platform != "darwin":
        sys.exit("--interface works on macOS only")
    out = open(args.out, "a", encoding="utf-8") if args.out else None
    try:
        glasses = socket.gethostbyname(args.glasses)
    except OSError as e:
        sys.exit(f"can't resolve {args.glasses}: {e}")
    try:
        control = Control(glasses, args.interface)
    except OSError as e:
        sys.exit(f"can't reach the glasses' control link at {glasses}:{CONTROL_PORT}: {e}"
                 + ("" if args.interface else " (try --interface with the glasses' interface)"))
    local = control.local
    say(f"control link open from {local}")
    if not local.startswith("169.254."):
        say(f"warning: {local} isn't a 169.254 address; the glasses may not connect their log back to it")

    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)  # no SO_REUSEADDR: never take another listener's port
    try:
        server.bind((local, LOG_PORT))
        server.listen(8)
    except OSError as e:
        control.close()
        server.close()
        sys.exit(f"can't listen on {local}:{LOG_PORT}: {e} (is Pocket XR, another log tool or another copy running?)")
    say(f"listening for the glasses' log on {local}:{LOG_PORT}")

    rates = Counter()
    panels = Counter()
    start = time.time()
    lock = threading.Lock()
    conns = []
    state = {"connected": 0, "stopping": False}

    def show(conn_id, line):
        t = time.time() - start
        with lock:
            if state["stopping"]:
                return
            if out:
                out.write(f"{t:8.2f} [{conn_id}] {line}\n")
                out.flush()
            s = STATUS_FPS.search(line)
            if s:
                rates[f"fps:{s.group(1)}_{s.group(2)} ({s.group(1)} frames in, display {s.group(2)} Hz)"] += 1
            m = OLED.search(line)
            if m:
                panels[f"oled_resolution:{m.group(1)}, {m.group(2)}"] += 1
        if args.all or KEEP.search(line):
            tag = f"   <== {s.group(1)} frames in, display {s.group(2)} Hz" if s else ""
            say(f"{t:8.2f} [{conn_id}] {line[-260:]}{tag}")

    def reader(conn, conn_id):
        buf = b""
        lines = 0
        with conn:
            while True:
                try:
                    chunk = conn.recv(16384)
                except OSError:
                    break
                if not chunk:
                    break
                buf += chunk
                while b"\n" in buf:
                    raw, buf = buf.split(b"\n", 1)
                    line = raw.decode("utf-8", "replace").strip()
                    lines += 1
                    if line:
                        show(conn_id, line)
                if len(buf) > 1 << 16:
                    buf = b""
        if not state["stopping"]:
            say(f"{time.time() - start:8.2f} [{conn_id}] log connection closed after {lines} lines"
                " (the glasses' log was turned off, maybe by the app you're watching)")

    def acceptor():
        n = 0
        while True:
            try:
                conn, who = server.accept()
            except OSError:
                return
            with lock:
                live = [c for c in conns if c.fileno() >= 0]
                conns[:] = live
                take = who[0] == glasses and len(live) < MAX_LOG_CONNECTIONS and not state["stopping"]
                if take:
                    conns.append(conn)
                    state["connected"] += 1
            if not take:
                conn.close()
                continue
            n += 1
            say(f"{time.time() - start:8.2f} [{n}] the glasses connected their log")
            threading.Thread(target=reader, args=(conn, n), daemon=True).start()

    threading.Thread(target=acceptor, daemon=True).start()

    sent_on = False
    try:
        sent_on = True  # from here on, the off goes out at the end whatever happens (as Pocket XR does)
        answer = control.net_log(True)
        say(f"net log on (10280 = 1): {describe(answer)}")
        say("now start the app you want to watch; Ctrl-C to stop\n")
        hinted = False
        while not control.closed:
            time.sleep(0.2)
            if not hinted and time.time() - start > 6 and state["connected"] == 0:
                hinted = True
                say("no log connection from the glasses yet: if macOS asked whether python3 may accept incoming "
                    "connections, allow it (System Settings > Network > Firewall)")
        say("the control link closed (glasses unplugged?)")
    except KeyboardInterrupt:
        say("")
    finally:
        try:
            if sent_on and not args.leave_on and not control.closed:
                say(f"net log off (10280, empty): {describe(control.net_log(False))}")
            elif sent_on and args.leave_on:
                say("net log left on (--leave-on)")
            elif sent_on:
                say("net log not turned off: the control link had closed (re-plugging the glasses resets it)")
        except KeyboardInterrupt:
            say("stopped while turning the net log off")
        control.close()
        server.close()
        with lock:
            state["stopping"] = True
            for c in conns:
                try:
                    c.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
            if out:
                out.close()
            rate_list = rates.most_common()
            panel_list = panels.most_common()
        say("\nDisplay rates seen in the glasses' status lines:")
        for k, v in rate_list or [("none (no status line came)", 0)]:
            say(f"  {k}: {v} line(s)")
        say("Brightness lines (oled_resolution, rate):")
        for k, v in panel_list or [("none", 0)]:
            say(f"  {k}: {v} line(s)")


if __name__ == "__main__":
    main()
