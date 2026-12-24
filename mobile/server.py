"""Serve a local, read-only Jarvis Switch companion."""

import argparse
from http import HTTPStatus
from http.cookies import CookieError, SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hmac
import ipaddress
import json
import pathlib
import re
import subprocess
import sys
import threading
import time
from urllib.parse import urlsplit


_TAILSCALE_CLI = (
    "/usr/local/bin/tailscale",
    "/opt/homebrew/bin/tailscale",
    "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
)
_TAILSCALE_NAME_CACHE = {"ts": 0.0, "name": None}
_TAILSCALE_LOCK = threading.Lock()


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
    "/app.js": ("app.js", "text/javascript; charset=utf-8"),
    "/styles.css": ("styles.css", "text/css; charset=utf-8"),
    "/icon.png": ("icons/app.png", "image/png"),
}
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
            worker = subprocess.Popen(self.command, stdout=subprocess.PIPE)
            for line in worker.stdout:
                with self.lock:
                    now = time.monotonic()
                    if now - self.requested_at > 15:
                        break
                    if line.startswith(b"{"):
                        self.sample, self.sample_at = line, now
        finally:
            if worker is not None:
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

    def send_body(self, status, body=b"", content_type="text/plain; charset=utf-8", session=False):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; "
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

    def do_GET(self):
        host = self.headers.get("Host", "").strip().lower()
        if host not in self.server.allowed_hosts:
            self.send_body(HTTPStatus.FORBIDDEN)
            return
        if self.server.tailnet_login and self.headers.get("Tailscale-User-Login") != self.server.tailnet_login:
            self.send_body(HTTPStatus.FORBIDDEN)
            return

        path = urlsplit(self.path).path
        if path == "/api/status":
            self.send_status()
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


def start_tailnet_listener(path, token, assets, monitor):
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
    server.allowed_hosts = host_allowlist(hosts, 80) | host_allowlist(hosts, 443)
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
        start_tailnet_listener(tailnet, token, root / "web", monitor)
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
