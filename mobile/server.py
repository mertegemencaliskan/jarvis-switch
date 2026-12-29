"""Serve the Jarvis App: Chat, Switch and Operator on one phone page.

Actions on this Mac answer the owner's Tailscale login alone.
"""

import argparse
from http import HTTPStatus
from http.cookies import CookieError, SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import hmac
import ipaddress
import json
import mimetypes
import os
import pathlib
import re
import socket
import subprocess
import sys
import threading
import time
from urllib.parse import parse_qsl, quote, unquote, urlsplit

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from assistant import Assistant, Refused  # noqa: E402


_TAILSCALE_CLI = (
    "/usr/local/bin/tailscale",
    "/opt/homebrew/bin/tailscale",
    "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
)
_TAILSCALE_NAME_CACHE = {"ts": 0.0, "name": None}
_TAILSCALE_LOCK = threading.Lock()
PIECE = 8 * 1024 * 1024   # files arrive in pieces of this size, so there is no limit but the free space


def tailscale_dns_name():
    """The live Tailscale (MagicDNS) name this node is reached by, or None (30s TTL cache).

    The private route is served under the tailnet name, not the LAN mDNS name, so the saved address
    must come from here. A DNS name always carries a trailing dot; strip it so it matches the Host
    header a browser or proxy sends. Returns None when tailscale is unavailable, so callers fall back
    to the LAN name. launchd starts this service with a minimal PATH, so the binary is looked up by
    absolute path instead of trusting PATH.
    """
    now = time.monotonic()
    with _TAILSCALE_LOCK:
        cached = _TAILSCALE_NAME_CACHE
        if cached["ts"] and now - cached["ts"] < 30.0:
            return cached["name"]
        name = None
        for binary in _TAILSCALE_CLI:
            try:
                result = subprocess.run(
                    [binary, "status", "--json"], capture_output=True, text=True, timeout=3,
                )
            except (subprocess.TimeoutExpired, OSError):
                continue
            if result.returncode != 0:
                continue
            try:
                data = json.loads(result.stdout)
            except ValueError:
                continue
            if not isinstance(data, dict) or not isinstance(data.get("Self"), dict):
                continue
            candidate = data["Self"].get("DNSName")
            if isinstance(candidate, str) and re.fullmatch(r"[A-Za-z0-9.-]+[.]ts[.]net[.]?", candidate, re.I):
                name = candidate.rstrip(".").lower()
                break
        _TAILSCALE_NAME_CACHE["ts"] = now
        _TAILSCALE_NAME_CACHE["name"] = name
        return name


def host_allowlist(hosts, port=None):
    """Lowercase, de-duplicated Host allowlist for the listeners, with or without an explicit port.

    Browsers and proxies may send the Host header with or without the port, so both forms are allowed.
    """
    allowed = set()
    for host in hosts:
        if not host:
            continue
        name = str(host).strip().lower()
        if not name:
            continue
        allowed.add(name)
        if port:
            allowed.add(f"{name}:{port}")
    return allowed


LAN_NETWORKS = tuple(map(ipaddress.ip_network, ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")))
ASSETS = {
    "/": ("index.html", "text/html; charset=utf-8"),
    **{f"/{name}.js": (f"{name}.js", "text/javascript; charset=utf-8") for name in ("app", "switch", "voice", "call", "chat", "operator")},
    "/manifest.webmanifest": ("manifest.webmanifest", "application/manifest+json"),
    "/styles.css": ("styles.css", "text/css; charset=utf-8"),
    "/icon.png": ("icons/app.png", "image/png"),
}
ACTING = ("/api/chat", "/api/operator/", "/api/switch", "/api/pause", "/api/todo")
SWITCH_CONFIG = pathlib.Path.home() / ".config/jarvis-switch/config.json"
switch_lock, pause_lock, pause_state = threading.Lock(), threading.Lock(), {"busy": None, "result": None}
def start_pause(body, monitor):
    req = json.loads(body); action = req.get("action") if isinstance(req, dict) and set(req) == {"action"} else None
    cfg = json.loads(SWITCH_CONFIG.read_text()) if action in ("light", "deep", "restore") else {}; argv = (cfg.get("offload") or {}).get(action)
    if not isinstance(argv, list) or not argv or not all(isinstance(a, str) for a in argv): raise ValueError
    busy = f"Resuming {str(cfg.get('name') or 'Jarvis').strip() or 'Jarvis'}…" if action == "restore" else f"Pausing ({action})…"
    with pause_lock:
        if pause_state["busy"]: raise Refused(pause_state["busy"])
        pause_state.update(busy=busy, result=None)
    cmd = [monitor.command[0] if monitor and isinstance(getattr(monitor, "command", None), (list, tuple)) else str(pathlib.Path(__file__).resolve().parent / "JarvisSwitch.app/Contents/MacOS/JarvisSwitch"), "--pause", action]
    def run():
        try: r = subprocess.run(cmd, capture_output=True, text=True, timeout=910); text = (json.loads(r.stdout).get("text") if r.stdout.strip().startswith("{") else None) or ("Done." if r.returncode == 0 else "Pause command failed.")
        except (OSError, subprocess.SubprocessError, ValueError): text = "Pause command failed."
        with pause_lock: pause_state.update(busy=None, result=text)
        monitor and monitor.set_pause(None, text)
    monitor and monitor.set_pause(busy); threading.Thread(target=run, name="jarvis-pause", daemon=True).start(); return {"ok": True, "busy": busy}


def change_switch(body, monitor):
    request = json.loads(body)
    key, state = request["id"], request["state"]
    if not isinstance(key, str) or not key or state not in ("on", "off"):
        raise ValueError
    if not switch_lock.acquire(blocking=False):
        raise Refused("A switch is already changing.")
    try:
        config = json.loads(SWITCH_CONFIG.read_text())["switches"]

        def command(name):
            args = config[name]
            if not isinstance(args, list) or not args or not all(isinstance(a, str) for a in args):
                raise ValueError
            return [str(pathlib.Path(a).expanduser()) if a.startswith("~/") else a for a in args]

        result = subprocess.run(command("status"), capture_output=True, timeout=3, check=True)
        rows = json.loads(result.stdout)["switches"]
        if not any(row["id"] == key and isinstance(row["on"], bool) for row in rows):
            raise ValueError
        try:
            result = subprocess.run(command("set") + [key, state], capture_output=True, timeout=22)
        finally:
            monitor.refresh_switches()
        if result.returncode:
            try:
                message = json.loads(result.stdout or result.stderr)["error"].splitlines()[0][:200]
            except (ValueError, KeyError, AttributeError, IndexError, TypeError):
                message = "Switch command failed."
            raise Refused(message)
        return {"ok": True}
    finally:
        switch_lock.release()

todo_lock, APP_CONFIG = threading.Lock(), pathlib.Path(__file__).resolve().parent / "app.json"
def todo(method, path, body):
    """The to-do list in Horizon: a Markdown file ("## Area", "- [ ] text · **who**"), read fresh every time. A finished point that was
    seen moves to a second file and can come back. A line may carry <!-- job:name -->; "live" is a JSON file {"name": "Working now"}."""
    config = json.loads(APP_CONFIG.read_text()).get("todo") if APP_CONFIG.exists() else None
    if not config: return {"areas": []}
    file, seen = (pathlib.Path(config[k]).expanduser().resolve() for k in ("file", "seen"))
    key = lambda line: hashlib.sha256(line.encode()).hexdigest()[:12]
    if method == "POST":
        request = json.loads(body); wanted = request["id"]
        if path not in ("/api/todo/seen", "/api/todo/back") or not isinstance(wanted, str): raise ValueError
        with todo_lock:
            lines, gone, area = file.read_text().split("\n"), seen.read_text().split("\n") if seen.exists() else ["# Seen and finished", ""], ""
            source = lines if path.endswith("seen") else gone
            for at, line in enumerate(source):
                if line.startswith("## "): area = line
                if line.startswith("- [x] ") and key(line) == wanted: break
            else: raise Refused("This point has changed. Look again.")
            target = gone if source is lines else lines
            if area not in target: target += [area]
            target.insert(target.index(area) + 1, source.pop(at))
            for place, text in ((seen, gone), (file, lines)) if source is lines else ((file, lines), (seen, gone)):   # written to its new place first: never lost
                fresh = place.with_name(place.name + ".new"); fresh.write_text("\n".join(text)); os.chmod(fresh, 0o600); os.replace(fresh, place)
        return {"ok": True}
    if path != "/api/todo": return None
    live, areas = {}, []
    try:
        place = pathlib.Path(config["live"]).expanduser()
        if time.time() - place.stat().st_mtime < 2400: live = json.loads(place.read_text())
    except (KeyError, OSError, ValueError): pass
    for line in file.read_text().split("\n"):
        if line.startswith("## "): areas.append({"title": line[3:].split(" (")[0], "items": []})
        found = re.match(r"- \[([ x])\] (.*)", line)
        if not found or not areas: continue
        job, text = re.search(r"<!-- job:(\w+) -->", line), re.sub(r"\s*<!--.*?-->", "", found[2]).replace("`", "")
        text, _, who = text.rpartition(" · **") if text.endswith("**") else (text, "", "")
        areas[-1]["items"].append({"id": key(line), "text": text, "who": who.rstrip("*").replace("_", " "), "done": found[1] == "x", "live": live.get(job[1], "") if job and found[1] == " " else ""})
    return {"areas": [a for a in areas if a["items"]]}


COOKIE = "jarvis_view"


class Monitor:
    """All viewers share a collector, which stops when the page is closed."""

    def __init__(self, command):
        self.command = command
        self.lock = threading.Lock()
        self.thread = None
        self.requested_at = 0.0
        self.sample = None
        self.sample_at = 0.0
        self.worker, self.pause, self.pause_at = None, None, 0.0

    def refresh_switches(self, line=b"\n"):
        with self.lock:
            if self.worker:
                try:
                    self.worker.stdin.write(line)
                    self.worker.stdin.flush()
                except OSError:
                    pass
    def set_pause(self, busy, result=None): p = {"busy": busy, "result": result}; self.pause, self.pause_at = (p if (busy or result) else None), time.monotonic(); self.refresh_switches((json.dumps(p) + "\n").encode())

    def current(self):
        with self.lock:
            now = time.monotonic()
            self.requested_at = now
            if self.thread is None:
                self.thread = threading.Thread(target=self.collect, name="jarvis-collector", daemon=True)
                self.thread.start()
            if now - self.sample_at < 3:
                return self.sample
            return None

    def collect(self):
        worker = None
        try:
            worker = subprocess.Popen(self.command, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
            with self.lock:
                self.worker = worker; saved = self.pause if self.pause and (self.pause["busy"] or time.monotonic() - self.pause_at < 600) else None
            if saved: worker.stdin.write((json.dumps(saved) + "\n").encode()); worker.stdin.flush()
            for line in worker.stdout:
                with self.lock:
                    now = time.monotonic()
                    if now - self.requested_at > 15:
                        break
                    if line.startswith(b"{"):
                        self.sample, self.sample_at = line, now
        finally:
            with self.lock:
                self.worker = None
            if worker is not None:
                worker.stdin.close()
                if worker.poll() is None:
                    worker.terminate()
                    try:
                        worker.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        worker.kill()
                        worker.wait()
                worker.stdout.close()
            with self.lock:
                self.thread = None
                self.sample = None


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "JarvisSwitch"
    sys_version = ""

    def log_message(self, format, *args):
        pass

    def send_body(self, status, body=b"", content_type="text/plain; charset=utf-8", session=False, policy=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header(
            "Content-Security-Policy",
            policy or "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; manifest-src 'self'; "
            "connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'",
        )
        if session:
            self.send_header("Set-Cookie", f"{COOKIE}={self.server.token}; HttpOnly; SameSite=Strict; Path=/; Max-Age=31536000")
        self.end_headers()
        if body:
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def known(self):
        host = self.headers.get("Host", "").strip().lower()
        login = self.server.tailnet_login
        return host in self.server.allowed_hosts and (not login or self.headers.get("Tailscale-User-Login") == login)

    def same_page(self):
        """Only our own page may act: no other website, and no simple form, can send this header."""
        host = self.headers.get("Host", "").strip().lower()
        origin = self.headers.get("Origin", "").lower()
        return (self.headers.get("X-Jarvis-App") == "1" and self.headers.get("Sec-Fetch-Site", "same-origin") == "same-origin"
                and origin in (f"http://{host}", f"https://{host}"))

    def answer(self, status, value):
        self.send_body(status, json.dumps(value, ensure_ascii=False).encode(), "application/json; charset=utf-8")

    def act(self, method, body=b""):
        if not self.server.tailnet_login or self.server.assistant is None:
            self.answer(HTTPStatus.FORBIDDEN, {"error": "Open the app through Tailscale to use this page."})
            return
        parts = urlsplit(self.path)
        try:
            if parts.path in ("/api/switch", "/api/pause"):
                if method != "POST": self.send_body(HTTPStatus.METHOD_NOT_ALLOWED); return
                value = (change_switch if parts.path == "/api/switch" else start_pause)(body, self.server.monitor)
            elif parts.path.startswith("/api/todo"):
                value = todo(method, parts.path, body)
            else:
                value = self.server.assistant.handle(method, parts.path, dict(parse_qsl(parts.query)), body,
                                                     self.headers.get("Content-Type", "application/json"))
        except Refused as reason:
            self.answer(HTTPStatus.CONFLICT, {"error": str(reason)})
        except (ValueError, KeyError, TypeError, AttributeError):
            self.answer(HTTPStatus.BAD_REQUEST, {"error": "That request was not understood."})
        except (OSError, subprocess.SubprocessError):
            self.answer(HTTPStatus.BAD_GATEWAY, {"error": "Jarvis is not answering right now."})
        else:
            self.answer(HTTPStatus.OK if value is not None else HTTPStatus.NOT_FOUND, value)

    def hand_over(self, look):
        """A file of the conversation, straight from the disk. Interrupted downloads may carry on (Range)."""
        chat = self.server.assistant.chat if self.server.tailnet_login and self.server.assistant else None
        if chat is None or self.headers.get("Sec-Fetch-Site", "same-origin") not in ("same-origin", "none"):
            self.send_body(HTTPStatus.FORBIDDEN)
            return
        query = dict(parse_qsl(urlsplit(self.path).query))
        try:
            path = chat.files.find(query.get("session"), query.get("side"), query.get("name"))
            if look:
                self.send_body(HTTPStatus.OK, chat.files.look(path).read_bytes(), "image/png")
                return
            source = path.open("rb")
        except (Refused, OSError, subprocess.SubprocessError):
            self.send_body(HTTPStatus.NOT_FOUND)
            return
        with source:
            size = path.stat().st_size
            first, last, wanted = 0, size - 1, re.fullmatch(r"bytes=(\d*)-(\d*)", self.headers.get("Range", ""))
            if wanted and any(wanted.groups()):
                if wanted[1]:
                    first, last = int(wanted[1]), min(int(wanted[2] or last), last)
                else:
                    first = max(0, size - int(wanted[2]))
                if first > last:
                    self.send_body(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                    return
            else:
                wanted = None
            self.send_response(HTTPStatus.PARTIAL_CONTENT if wanted else HTTPStatus.OK)
            self.send_header("Content-Type", mimetypes.guess_type(path.name)[0] or "application/octet-stream")
            self.send_header("Content-Length", str(last - first + 1))
            self.send_header("Content-Disposition", "attachment; filename*=UTF-8''" + quote(path.name, safe=""))
            self.send_header("Accept-Ranges", "bytes")
            if wanted:
                self.send_header("Content-Range", f"bytes {first}-{last}/{size}")
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Content-Security-Policy", "default-src 'none'")
            self.end_headers()
            source.seek(first)
            left = last - first + 1
            try:
                while left:
                    data = source.read(min(1 << 20, left))
                    if not data:
                        break
                    self.wfile.write(data)
                    left -= len(data)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def call(self):
        """A voice call: checked here, then passed byte for byte to the voice server on this Mac."""
        self.close_connection = True
        host = self.headers.get("Host", "").strip().lower()
        voice = self.server.assistant.voice if self.server.tailnet_login and self.server.assistant else None
        key = self.headers.get("Sec-WebSocket-Key", "")
        if self.headers.get("Origin", "").lower() not in (f"http://{host}", f"https://{host}") or not re.fullmatch(r"[A-Za-z0-9+/=]{24}", key):
            self.send_body(HTTPStatus.FORBIDDEN)
            return
        if voice is None:
            self.send_body(HTTPStatus.NOT_FOUND)
            return
        try:
            other = socket.create_connection(voice[:2], timeout=5)
        except OSError:
            self.send_body(HTTPStatus.BAD_GATEWAY)
            return
        other.sendall((f"GET {voice[2]} HTTP/1.1\r\nHost: {voice[0]}:{voice[1]}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                       f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        for side in (other, self.connection):
            side.settimeout(None)
            side.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

        def end():
            for side in (other, self.connection):
                try:
                    side.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

        def listen():
            try:
                while True:
                    data = other.recv(65536)
                    if not data:
                        break
                    self.connection.sendall(data)
            except OSError:
                pass
            end()
        back = threading.Thread(target=listen, name="jarvis-call", daemon=True)
        back.start()
        try:
            while True:
                data = self.rfile.read1(65536)
                if not data:
                    break
                other.sendall(data)
        except OSError:
            pass
        end()
        back.join(5)
        other.close()

    def own_page(self, path):
        """Your own private web pages in the folder `pages` beside this file: /pages/<name>/. Only through Tailscale."""
        root = (self.server.assets.parent / "pages").resolve()
        file = (root / unquote(path[len("/pages/"):]) / ("index.html" if path.endswith("/") else "")).resolve()
        if not self.server.tailnet_login or not file.is_relative_to(root) or not file.is_file():
            self.send_body(HTTPStatus.NOT_FOUND)
            return
        self.send_body(HTTPStatus.OK, file.read_bytes(), mimetypes.guess_type(file.name)[0] or "application/octet-stream",
                       policy="default-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'")

    def page_note(self, body):
        """A note from one of your pages: kept on this Mac, one line each. It can start nothing."""
        host = self.headers.get("Host", "").strip().lower()
        try:
            note = json.loads(body)
        except ValueError:
            note = None
        if not self.server.tailnet_login or self.headers.get("Origin", "").lower() != f"https://{host}" or not isinstance(note, dict):
            self.send_body(HTTPStatus.FORBIDDEN)
            return
        with open(self.server.assets.parent / "pages" / "notes.jsonl", "a", encoding="utf-8") as notes:
            notes.write(json.dumps({**note, "at": int(time.time())}, ensure_ascii=False) + "\n")
        self.answer(HTTPStatus.OK, {"ok": True})

    def do_POST(self):
        self.close_connection = True
        size = self.headers.get("Content-Length", "")
        if self.path == "/api/feedback" and self.known() and size.isdigit() and int(size) <= 100_000:
            self.page_note(self.rfile.read(int(size)))
            return
        if not self.known() or not self.same_page():
            self.send_body(HTTPStatus.FORBIDDEN)
        elif not self.path.startswith(ACTING):
            self.send_body(HTTPStatus.NOT_FOUND)
        elif not size.isdigit() or int(size) > (PIECE if self.path.startswith("/api/chat/upload?") else 1_000_000):
            self.send_body(HTTPStatus.REQUEST_ENTITY_TOO_LARGE)
        else:
            length = int(size)
            body = self.rfile.read(length)
            if len(body) != length:
                self.send_body(HTTPStatus.BAD_REQUEST)
                return
            self.act("POST", body)

    def do_GET(self):
        if not self.known():
            self.send_body(HTTPStatus.FORBIDDEN)
            return

        path = urlsplit(self.path).path
        if path == "/api/voice":
            self.call()
            return
        if path in ("/api/chat/file", "/api/chat/look"):
            self.hand_over(path.endswith("look"))
            return
        if path.startswith(ACTING):
            self.act("GET")
            return
        if path == "/api/status":
            self.send_status()
            return
        if path.startswith("/pages/"):
            self.own_page(path)
            return
        asset = ASSETS.get(path)
        if re.fullmatch(r"/icons/[a-z0-9_]+\.png", path):
            asset = (path[1:], "image/png")
        if asset is None:
            self.send_body(HTTPStatus.NOT_FOUND)
            return
        name, content_type = asset
        try:
            body = (self.server.assets / name).read_bytes()
        except FileNotFoundError:
            self.send_body(HTTPStatus.NOT_FOUND)
        else:
            self.send_body(HTTPStatus.OK, body, content_type)

    def _authorize(self):
        token = self.server.token.encode("ascii")
        header = self.headers.get("Authorization", "").encode("latin1")
        authorized_link = hmac.compare_digest(header, b"Bearer " + token)
        try:
            cookie = SimpleCookie(self.headers.get("Cookie", "")).get(COOKIE)
        except CookieError:
            cookie = None
        authorized_session = cookie is not None and hmac.compare_digest(cookie.value.encode("latin1"), token)
        ok = self.server.tailnet_login or authorized_link or authorized_session
        set_session = authorized_link and not authorized_session and not self.server.tailnet_login
        return ok, set_session

    def send_status(self):
        ok, set_session = self._authorize()
        if not ok:
            self.send_body(HTTPStatus.UNAUTHORIZED)
            return
        body = self.server.monitor.current()
        self.send_body(
            HTTPStatus.OK if body is not None else HTTPStatus.ACCEPTED,
            body if body is not None else b"{}",
            "application/json",
            session=set_session,
        )


class Server(ThreadingHTTPServer):
    timeout = 0.5
    request_queue_size = 32
    tailnet_login = None
    assistant = None

    def handle_error(self, request, client_address):
        exc = sys.exc_info()[1]
        if isinstance(exc, (ConnectionResetError, BrokenPipeError, TimeoutError)):
            return
        super().handle_error(request, client_address)

    def verify_request(self, request, client_address):
        request.settimeout(5)
        if self.tailnet_login:
            return ipaddress.ip_address(client_address[0]).is_loopback
        return any(ipaddress.ip_address(client_address[0]) in network for network in LAN_NETWORKS)


def lan_address(interface):
    # ipconfig can hang while Wi-Fi changes networks; treat that as "no address yet" instead of crashing.
    try:
        result = subprocess.run(
            ["/usr/sbin/ipconfig", "getifaddr", interface], capture_output=True, text=True, timeout=3,
        )
        address = result.stdout.strip()
        if result.returncode == 0 and any(ipaddress.ip_address(address) in network for network in LAN_NETWORKS):
            return address
    except (subprocess.TimeoutExpired, OSError, ValueError):
        pass
    return None


def start_tailnet_listener(path, token, assets, monitor, assistant=None):
    settings = json.loads(path.read_bytes())
    host = settings["host"]
    port = settings.get("port")
    hosts = {host}
    tailnet_name = tailscale_dns_name()
    if tailnet_name:
        hosts.add(tailnet_name)
    login = settings["login"]
    if not isinstance(login, str) or not login.strip():
        raise ValueError("Private viewer identity required")
    server = Server(("127.0.0.1", port), Handler)
    ports = [80, 443, *settings.get("ports", [])]
    server.allowed_hosts = set().union(*(host_allowlist(hosts, port) for port in ports))
    server.assistant = assistant
    server.tailnet_login = login
    server.token, server.assets, server.monitor = token, assets, monitor
    threading.Thread(target=server.serve_forever, name="jarvis-tailnet", daemon=True).start()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--interface", required=True)
    parser.add_argument("--hostname", required=True)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--cron-db", required=True)
    parser.add_argument("--session-db", required=True)
    parser.add_argument("--metrics-dir", default=None, help="Optional assistant root containing logs/run_metrics.jsonl")
    args = parser.parse_args()

    root = pathlib.Path(__file__).resolve().parent
    token = (root / "viewer_key").read_text().strip()
    if not re.fullmatch(r"[A-Za-z0-9_-]{43}", token):
        raise SystemExit("Invalid companion viewer key")
    monitor = Monitor([
        str(root / "JarvisSwitch.app/Contents/MacOS/JarvisSwitch"), "--companion-stream",
        "--cron-db", args.cron_db, "--session-db", args.session_db,
        *(["--metrics-dir", args.metrics_dir] if args.metrics_dir else []),
    ])
    tailnet = root / "tailnet.json"
    if tailnet.exists():
        start_tailnet_listener(tailnet, token, root / "web", monitor, Assistant(root))
    while True:
        address = lan_address(args.interface)
        if address is None:
            time.sleep(5)
            continue
        with Server((address, args.port), Handler) as server:
            server.allowed_hosts = {f"{h.lower()}:{args.port}" for h in (address, args.hostname)}
            server.token, server.assets, server.monitor = token, root / "web", monitor
            check_at = time.monotonic() + 10
            while True:
                server.handle_request()
                if time.monotonic() >= check_at:
                    if lan_address(args.interface) != address:
                        break
                    check_at = time.monotonic() + 10


if __name__ == "__main__":
    main()
