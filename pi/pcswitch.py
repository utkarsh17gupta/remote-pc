#!/usr/bin/env python3
import argparse
import base64
import getpass
import hashlib
import hmac
import http.cookies
import json
import os
import re
import secrets
import select
import socket
import struct
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

CONFIG_PATH = "/etc/pcswitch/config.json"
STATE_DIR = "/var/lib/pcswitch"
SESSION_SECONDS = 12 * 3600
MAX_BODY = 4096
MAX_FAILURES = 5
LOCKOUT_SECONDS = 300
PC_SEEN_SECONDS = 20       # The Windows agent calls every 5 seconds.
UBUNTU_SEEN_SECONDS = 45   # The Ubuntu wrapper calls every 15 seconds.
STARTING_SECONDS = 240
STOPPING_SECONDS = 120
OFF_MODES = ("shutdown", "hibernate")
QUICK_ACTIONS = ("volume_up", "volume_down", "mute", "play", "lock", "close_windows")
QUICK_WAIT_SECONDS = 20    # How long the Pi holds the desktop helper's call open.
QUICK_SEEN_SECONDS = 30
QUICK_REPLY_SECONDS = 4
VNC_PORT = 5900
MAX_FRAME = 1 << 20        # The browser only sends taps, keys and clipboard text.
PING_SECONDS = 20
STATIC_TYPES = {".js": "text/javascript; charset=utf-8", ".txt": "text/plain; charset=utf-8"}


def hash_password(password, salt=None):
    salt = salt or secrets.token_bytes(16)
    digest = hashlib.scrypt(password.encode(), salt=salt, n=2**14, r=8, p=1)
    return f"{salt.hex()}${digest.hex()}"


def check_password(password, stored):
    salt = bytes.fromhex(stored.split("$")[0])
    return hmac.compare_digest(hash_password(password, salt), stored)


def sign(key, path, body):
    return hmac.new(key.encode(), path.encode() + b"\n" + body, hashlib.sha256).hexdigest()


def screen_password(key):
    """The PC works out the same password from the same key, so it is never sent to it."""
    digest = hmac.new(key.encode(), b"screen", hashlib.sha256).digest()
    return base64.b64encode(digest, b"xy").decode()[:8]  # VNC reads only 8 characters.


def send_magic_packet(mac, broadcasts, port=9):
    packet = b"\xff" * 6 + bytes.fromhex(mac.replace(":", "")) * 16
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        for attempt in range(3):
            for address in broadcasts:
                sock.sendto(packet, (address, port))
            if attempt < 2:
                time.sleep(0.3)


def press_power_button(pin, seconds=0.5):
    from gpiozero import OutputDevice  # Only needed for the wired option.
    with OutputDevice(pin, active_high=True, initial_value=False) as button:
        button.on()
        time.sleep(seconds)
        button.off()


def normalize_mac(text):
    digits = re.sub(r"[^0-9a-f]", "", text.lower())
    if len(digits) != 12:
        raise ValueError("a MAC address has 12 hex digits")
    return ":".join(digits[i:i + 2] for i in range(0, 12, 2))


class SwitchError(Exception):
    pass


class Switch:
    def __init__(self, config, state_dir=STATE_DIR, clock=time.monotonic):
        self.config = config
        self.clock = clock
        self.lock = threading.Lock()
        self.mac_file = Path(state_dir) / "mac"
        self.mac = self.mac_file.read_text().strip() if self.mac_file.exists() else ""
        self.pc_seen = self.ubuntu_seen = self.on_pressed = self.off_pressed = None
        self.claude = 0
        self.pending = None
        self.pc_address = None
        self.pc_sent = 0

    def _within(self, moment, seconds):
        return moment is not None and self.clock() - moment < seconds

    def _phase(self):
        online = self._within(self.pc_seen, PC_SEEN_SECONDS)
        if online:
            return "stopping" if self._within(self.off_pressed, STOPPING_SECONDS) else "on"
        if self._within(self.on_pressed, STARTING_SECONDS):
            return "starting"
        return "no_answer" if self.on_pressed is not None else "off"

    def status(self):
        with self.lock:
            phase = self._phase()
            ubuntu = phase == "on" and self._within(self.ubuntu_seen, UBUNTU_SEEN_SECONDS)
            return {"phase": phase, "ubuntu": ubuntu,
                    "claude": self.claude if ubuntu else 0,
                    "known": self.config["power_method"] == "gpio" or bool(self.mac)}

    def turn_on(self):
        with self.lock:
            phase = self._phase()
            if phase in ("on", "stopping"):
                raise SwitchError("The PC is already on.")
            if phase == "starting" and self.config["power_method"] == "gpio":
                # A second button press would switch a booting PC off again.
                raise SwitchError("The PC is already starting.")
            if self.config["power_method"] == "wol" and not self.mac:
                raise SwitchError("The PC has not connected to the Pi yet. Finish the Windows setup first.")
            previous = self.on_pressed
            self.on_pressed = self.clock()
            self.off_pressed = self.pending = None
        try:
            if self.config["power_method"] == "gpio":
                press_power_button(self.config["gpio_pin"])
            else:
                send_magic_packet(self.mac, self.config["broadcasts"])
        except Exception as error:
            with self.lock:
                self.on_pressed = previous
            print(f"turn on failed: {error!r}", file=sys.stderr, flush=True)
            raise SwitchError(f"The Pi could not send the power signal: {error}") from error

    def turn_off(self):
        with self.lock:
            if self._phase() != "on":
                raise SwitchError("The PC is not connected, so it can't be turned off from here.")
            self.pending = self.config["off_mode"]
            self.off_pressed = self.clock()

    def screen_address(self):
        with self.lock:
            if self._phase() != "on":
                raise SwitchError("The PC is not on.")
            if not self.pc_address:
                raise SwitchError("The screen is not set up on the PC yet.")
            return self.pc_address

    def pc_poll(self, mac, address=None, sent=0):
        with self.lock:
            self.pc_seen = self.clock()
            # Only a newer message may move the address. Otherwise someone on the home network
            # could replay an old one from their own device and be shown what is typed.
            if sent > self.pc_sent:
                self.pc_sent = sent
                self.pc_address = address
            self.on_pressed = None
            if mac and mac != self.mac:
                self.mac_file.write_text(mac + "\n")
                self.mac = mac
            # A command left from an earlier press must not hit a PC that just booted.
            command = self.pending if self._within(self.off_pressed, STOPPING_SECONDS) else None
            self.pending = None
            return command or "none"

    def ubuntu_beat(self, claude):
        with self.lock:
            self.ubuntu_seen = self.clock()
            self.claude = claude


class QuickControls:
    def __init__(self, clock=time.monotonic):
        self.clock = clock
        self.changed = threading.Condition()
        self.seen = None
        self.queue = []
        self.next_id = 1
        self.done = 0
        self.state = {}
        self.error = ""
        self.caller = 0

    def _ready(self):
        return self.seen is not None and self.clock() - self.seen < QUICK_SEEN_SECONDS

    def status(self):
        with self.changed:
            return {"ready": True, **self.state} if self._ready() else {"ready": False}

    def press(self, action):
        if action not in QUICK_ACTIONS:
            raise SwitchError("Unknown button.")
        with self.changed:
            if not self._ready():
                raise SwitchError("This works once you are signed in to Windows.")
            number, self.next_id = self.next_id, self.next_id + 1
            self.queue.append((number, action))
            self.changed.notify_all()
            if not self.changed.wait_for(lambda: self.done >= number, QUICK_REPLY_SECONDS):
                # Dropped, so that it can't happen later when nobody expects it.
                self.queue = [item for item in self.queue if item[0] != number]
                raise SwitchError("The PC did not answer. Try again.")
            if self.error:
                raise SwitchError(f"Windows refused: {self.error}")
            return {"ready": True, **self.state}

    def next_press(self, done, state, error=""):
        with self.changed:
            self.seen = self.clock()
            self.state = state
            self.error = error
            self.caller += 1
            mine = self.caller
            self.done = max(self.done, min(done, self.next_id - 1))
            self.changed.notify_all()
            # Only the latest call may take a press. An older one may be a dropped connection.
            self.changed.wait_for(lambda: self.queue or self.caller != mine, QUICK_WAIT_SECONDS)
            if self.caller != mine or not self.queue:
                return self.done, "none"
            self.seen = self.clock()
            return self.queue.pop(0)


class Sessions:
    def __init__(self, password_hash, clock=time.monotonic):
        self.password_hash = password_hash
        self.clock = clock
        self.lock = threading.Lock()
        self.tokens = {}
        self.failures = 0
        self.locked_until = 0.0

    def login(self, password):
        # The lock is held while hashing, so guesses can't be run in parallel.
        with self.lock:
            now = self.clock()
            if now < self.locked_until:
                raise SwitchError("Too many wrong passwords. Wait 5 minutes and try again.")
            if not check_password(password, self.password_hash):
                self.failures += 1
                if self.failures >= MAX_FAILURES:
                    self.failures = 0
                    self.locked_until = now + LOCKOUT_SECONDS
                raise SwitchError("Wrong password.")
            self.failures = 0
            self.tokens = {t: end for t, end in self.tokens.items() if end > now}
            token = secrets.token_urlsafe(32)
            self.tokens[token] = now + SESSION_SECONDS
            return token

    def valid(self, token):
        with self.lock:
            return self.tokens.get(token, 0) > self.clock()

    def logout(self, token):
        with self.lock:
            self.tokens.pop(token, None)


class WebSocket:
    """The server side of a WebSocket (RFC 6455), as much of it as noVNC needs."""

    def __init__(self, sock):
        self.sock = sock
        self.buffer = b""

    @staticmethod
    def accept_key(key):
        digest = hashlib.sha1(key.encode() + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest()
        return base64.b64encode(digest).decode()

    def send(self, data, opcode=2):
        size = len(data)
        if size < 126:
            head = struct.pack("!BB", 0x80 | opcode, size)
        elif size < 65536:
            head = struct.pack("!BBH", 0x80 | opcode, 126, size)
        else:
            head = struct.pack("!BBQ", 0x80 | opcode, 127, size)
        self.sock.sendall(head + data)

    def receive(self):
        chunk = self.sock.recv(65536)
        if not chunk:
            return None
        self.buffer += chunk
        out = []
        while (frame := self._next_frame()) is not None:
            opcode, data = frame
            if opcode == 8:
                return None
            if opcode == 9:
                self.send(data, 10)
            elif opcode in (0, 2):
                out.append(data)
        return b"".join(out)

    def _next_frame(self):
        data = self.buffer
        if len(data) < 2:
            return None
        size, start = data[1] & 0x7F, 2
        if size > 125:
            width = 2 if size == 126 else 8
            if len(data) < 2 + width:
                return None
            size, start = int.from_bytes(data[2:2 + width], "big"), 2 + width
        if size > MAX_FRAME or not data[1] & 0x80:  # Browsers always mask.
            raise ConnectionError("bad WebSocket frame")
        end = start + 4 + size
        if len(data) < end:
            return None
        mask = (data[start:start + 4] * (size // 4 + 1))[:size]
        body = int.from_bytes(data[start + 4:end], "big") ^ int.from_bytes(mask, "big")
        self.buffer = data[end:]
        return data[0] & 0x0F, body.to_bytes(size, "big")


def relay(browser, pc, allowed):
    last_ping = time.monotonic()
    while allowed():
        ready, _, _ = select.select([browser.sock, pc], [], [], 2)
        if pc in ready:
            data = pc.recv(65536)
            if not data:
                return
            browser.send(data)
        if browser.sock in ready:
            data = browser.receive()
            if data is None:
                return
            pc.sendall(data)
        if time.monotonic() - last_ping > PING_SECONDS:
            last_ping = time.monotonic()
            browser.send(b"", 9)


class BaseHandler(BaseHTTPRequestHandler):
    timeout = 10
    server_version = "pcswitch"
    sys_version = ""

    def log_message(self, *args):
        pass

    def body(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            return None
        return self.rfile.read(length) if 0 <= length <= MAX_BODY else None

    def send(self, code, data, content_type="application/json", headers=()):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        for name, value in headers:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)

    def send_json(self, code, value, headers=()):
        self.send(code, json.dumps(value).encode(), headers=headers)


def make_web_handler(switch, sessions, quick, key="", vnc_port=VNC_PORT):
    here = Path(__file__).resolve().parent
    page = (here / "page.html").read_bytes()
    screen = (here / "screen.html").read_bytes()
    novnc = here / "novnc"

    class WebHandler(BaseHandler):
        def token(self):
            cookie = http.cookies.SimpleCookie()
            try:
                cookie.load(self.headers.get("Cookie", ""))
            except http.cookies.CookieError:
                return ""
            return cookie["session"].value if "session" in cookie else ""

        def do_GET(self):
            if self.path == "/":
                return self.send(200, page, "text/html; charset=utf-8", [
                    ("Content-Security-Policy",
                     "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; "
                     "connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")])
            if self.path == "/api/status":
                if not sessions.valid(self.token()):
                    return self.send_json(401, {"error": "Enter your password."})
                return self.send_json(200, self.page_status())
            if self.path == "/screen":
                # Safari doesn't count wss:// as 'self', so this address is named.
                host = re.sub(r"[^A-Za-z0-9.:-]", "", self.headers.get("Host", ""))
                return self.send(200, screen, "text/html; charset=utf-8", [
                    ("Content-Security-Policy",
                     "default-src 'none'; style-src 'unsafe-inline'; script-src 'self' 'unsafe-inline'; "
                     f"img-src data: blob:; connect-src 'self' wss://{host}; "
                     "frame-ancestors 'none'; base-uri 'none'; form-action 'none'")])
            if self.path == "/api/screen":
                return self.stream()
            if self.path.startswith("/novnc/"):
                file = (here / self.path[1:]).resolve()
                if file.is_relative_to(novnc) and file.is_file() and file.suffix in STATIC_TYPES:
                    return self.send(200, file.read_bytes(), STATIC_TYPES[file.suffix])
            self.send_json(404, {"error": "Not found."})

        def stream(self):
            self.close_connection = True
            token = self.token()
            origin = urlsplit(self.headers.get("Origin", "")).netloc
            if not sessions.valid(token):
                return self.send_json(401, {"error": "Enter your password."})
            if not origin or origin != self.headers.get("Host"):
                return self.send_json(403, {"error": "Refused."})
            ws_key = self.headers.get("Sec-WebSocket-Key")
            if self.headers.get("Upgrade", "").lower() != "websocket" or not ws_key:
                return self.send_json(400, {"error": "Refused."})
            try:
                pc = socket.create_connection((switch.screen_address(), vnc_port), timeout=5)
            except (SwitchError, OSError) as error:
                return self.send_json(502, {"error": str(error)})
            with pc:
                self.protocol_version = "HTTP/1.1"
                self.send_response(101)
                self.send_header("Upgrade", "websocket")
                self.send_header("Connection", "Upgrade")
                self.send_header("Sec-WebSocket-Accept", WebSocket.accept_key(ws_key))
                self.end_headers()
                for sock in (pc, self.connection):
                    sock.settimeout(30)
                    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                browser = WebSocket(self.connection)
                print("screen opened", flush=True)
                try:
                    relay(browser, pc, lambda: sessions.valid(token))
                    browser.send(b"", 8)
                except OSError:
                    pass  # The phone or the PC dropped off.
                print("screen closed", flush=True)

        def do_POST(self):
            # Browsers don't let another site add this header to a request.
            if self.headers.get("X-Pcswitch") != "1":
                return self.send_json(403, {"error": "Refused."})
            body = self.body()
            if body is None:
                return self.send_json(413, {"error": "Too large."})
            try:
                if self.path == "/api/login":
                    return self.login(body)
                if not sessions.valid(self.token()):
                    return self.send_json(401, {"error": "Enter your password."})
                if self.path == "/api/screen-password":
                    switch.screen_address()  # Says why, if there is no screen to show.
                    return self.send_json(200, {"password": screen_password(key)})
                if self.path == "/api/quick":
                    return self.quick(body)
                if self.path == "/api/on":
                    switch.turn_on()
                elif self.path == "/api/off":
                    switch.turn_off()
                elif self.path == "/api/logout":
                    sessions.logout(self.token())
                    return self.send_json(200, {})
                else:
                    return self.send_json(404, {"error": "Not found."})
                print(f"{self.path} accepted", flush=True)
                self.send_json(200, self.page_status())
            except SwitchError as error:
                self.send_json(409, {"error": str(error)})

        def page_status(self):
            return {**switch.status(), "quick": quick.status()}

        def quick(self, body):
            try:
                action = json.loads(body)["action"]
            except (ValueError, KeyError, TypeError):
                return self.send_json(400, {"error": "Unknown button."})
            self.send_json(200, {"quick": quick.press(action)})

        def login(self, body):
            try:
                password = json.loads(body)["password"]
                if not isinstance(password, str):
                    raise ValueError
            except (ValueError, KeyError, TypeError):
                return self.send_json(400, {"error": "Enter your password."})
            token = sessions.login(password)
            self.send_json(200, self.page_status(), [
                ("Set-Cookie", f"session={token}; Path=/; Max-Age={SESSION_SECONDS}; "
                               "HttpOnly; Secure; SameSite=Strict")])

    return WebHandler


def make_pc_handler(switch, quick, key):
    class PcHandler(BaseHandler):
        def do_POST(self):
            body = self.body()
            given = self.headers.get("X-Signature", "")
            if body is None or not hmac.compare_digest(
                    given.encode("latin-1", "replace"), sign(key, self.path, body).encode()):
                return self.send_json(403, {"error": "Bad signature."})
            try:
                message = json.loads(body)
                if self.path == "/pc/poll":
                    mac = normalize_mac(message["mac"]) if message.get("mac") else ""
                    # The PC checks its own nonce, so an old answer can't be replayed to it.
                    reply = {"command": switch.pc_poll(
                                 mac, self.client_address[0], int(message.get("sent", 0))), "nonce": str(message["nonce"])}
                elif self.path == "/pc/quick":
                    state = {"volume": int(message["volume"]), "muted": bool(message["muted"])}
                    number, action = quick.next_press(
                        int(message["done"]), state, str(message.get("error", ""))[:200])
                    reply = {"id": number, "action": action, "nonce": str(message["nonce"])}
                elif self.path == "/pc/ubuntu":
                    switch.ubuntu_beat(int(message["claude"]))
                    reply = {}
                else:
                    return self.send_json(404, {"error": "Not found."})
            except (ValueError, KeyError, TypeError, AttributeError):
                return self.send_json(400, {"error": "Bad message."})
            data = json.dumps(reply).encode()
            self.send(200, data, headers=[("X-Signature", sign(key, self.path, data))])

    return PcHandler


def load_config(path):
    config = json.loads(Path(path).read_text())
    config.setdefault("power_method", "wol")
    config.setdefault("off_mode", "shutdown")
    config.setdefault("broadcasts", ["255.255.255.255"])
    config.setdefault("gpio_pin", 17)
    config.setdefault("web_port", 8080)
    config.setdefault("pc_port", 8081)
    if config["power_method"] not in ("wol", "gpio"):
        sys.exit("power_method must be wol or gpio")
    if config["off_mode"] not in OFF_MODES:
        sys.exit("off_mode must be shutdown or hibernate")
    return config


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", default=CONFIG_PATH)
    parser.add_argument("--state-dir", default=os.environ.get("STATE_DIRECTORY", STATE_DIR))
    parser.add_argument("--hash-password", action="store_true",
                        help="ask for a password and print its hash")
    args = parser.parse_args()
    if args.hash_password:
        while True:
            first = getpass.getpass("New password (10+ characters): ")
            if len(first) < 10:
                print("Too short.", file=sys.stderr)
            elif first != getpass.getpass("Same again: "):
                print("They don't match.", file=sys.stderr)
            else:
                return print(hash_password(first))

    config = load_config(args.config)
    switch = Switch(config, args.state_dir)
    quick = QuickControls()
    web = ThreadingHTTPServer(("127.0.0.1", config["web_port"]),
                              make_web_handler(switch, Sessions(config["password_hash"]), quick, config["key"]))
    pc = ThreadingHTTPServer(("0.0.0.0", config["pc_port"]), make_pc_handler(switch, quick, config["key"]))
    threading.Thread(target=pc.serve_forever, daemon=True).start()
    print("pcswitch is running", flush=True)
    web.serve_forever()


if __name__ == "__main__":
    main()
