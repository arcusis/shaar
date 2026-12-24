# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The loopback web site with the test pages, and what those pages report."""

from __future__ import annotations

from collections.abc import Iterable
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import socketserver
import threading
import time
from urllib.parse import parse_qs, urlsplit


ROOT = Path(__file__).resolve().parents[2]
PAGES = ROOT / "Tests/RealWindowTests/pages"
TYPES = {".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".webm": "video/webm",
         ".css": "text/css; charset=utf-8", ".png": "image/png", ".pdf": "application/pdf", ".mp4": "video/mp4",
         ".m4a": "audio/mp4"}
DOWNLOAD_NAME = "real-window-download.bin"
DOWNLOAD_NAMES = (DOWNLOAD_NAME, "harbour notes.txt")
DOWNLOAD = b"Shaar real window download\n" * 4096
UNFINISHED_NAME = "real-window-unfinished.bin"
UNFINISHED_SECONDS = 180


def named_download(text: str) -> bytes:
    """The file that /download?name=<name>&text=<text> sends."""
    return f"{text}\n".encode() * 4096


def byte_range(header: str | None, size: int) -> tuple[int, int] | None:
    match = re.fullmatch(r"bytes=(\d+)-(\d*)", header or "")
    if not match or int(match[1]) >= size:
        return None
    return int(match[1]), min(int(match[2] or size - 1), size - 1)


def listed(text: str | None, names: Iterable[str]) -> str | None:
    """The name in the list that equals this text of a request. Only the list's own names go into a header."""
    return next((name for name in names if name == text), None)


def in_page_order(events: list[dict]) -> list[dict]:
    """Reports in the order the page made them; two requests can overtake each other on the way."""
    return sorted(events, key=lambda item: item.get("at", 0))


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server: Site

    def query(self) -> dict[str, str]:
        return {key: values[-1] for key, values in parse_qs(urlsplit(self.path).query).items()}

    def do_POST(self) -> None:
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length)
        if urlsplit(self.path).path == "/upload":
            self.server.receive_upload(self.query(), body)
        else:
            self.server.receive(json.loads(body))
        self.respond(b"")

    def do_GET(self) -> None:
        path = urlsplit(self.path).path
        if path == "/download":
            query = self.query()
            name = listed(query.get("name", DOWNLOAD_NAME), DOWNLOAD_NAMES)
            if not name:
                self.send_error(400)
                return
            body = named_download(query["text"]) if "text" in query else DOWNLOAD
            self.respond(body, "application/octet-stream",
                         {"Content-Disposition": f'attachment; filename="{name}"'})
            return
        if path == "/unfinished-download":
            self.send_half()
            return
        file = PAGES / Path(path).name
        if not file.is_file():
            self.send_error(404)
            return
        self.respond(file.read_bytes(), TYPES.get(file.suffix, "application/octet-stream"))

    def respond(self, body: bytes, content_type: str = "text/plain", headers: dict | None = None) -> None:
        part = byte_range(self.headers.get("Range"), len(body)) if self.command == "GET" else None
        self.send_response(206 if part else 200)
        if part:
            self.send_header("Content-Range", f"bytes {part[0]}-{part[1]}/{len(body)}")
            body = body[part[0]:part[1] + 1]
        for name, value in {"Content-Type": content_type, "Content-Length": str(len(body)),
                            "Accept-Ranges": "bytes", "Cache-Control": "no-store", **(headers or {})}.items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def send_half(self) -> None:
        """A download that is still running whenever the test looks at it."""
        self.send_response(200)
        for name, value in {"Content-Type": "application/octet-stream", "Content-Length": str(2 * len(DOWNLOAD)),
                            "Content-Disposition": f'attachment; filename="{UNFINISHED_NAME}"'}.items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(DOWNLOAD)
        self.wfile.flush()
        time.sleep(UNFINISHED_SECONDS)

    def log_message(self, format: str, *arguments: object) -> None:
        pass


class Site(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address: str = "127.0.0.1", handler: type[Handler] = Handler) -> None:
        super().__init__((address, 0), handler)
        self.reports: list[dict] = []
        self.uploads: list[dict] = []
        self.changed = threading.Condition()
        threading.Thread(target=self.serve_forever, daemon=True).start()

    def server_bind(self) -> None:
        """Without HTTPServer's host name lookup, which makes macOS ask about the local network."""
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]

    @property
    def origin(self) -> str:
        return f"http://127.0.0.1:{self.server_port}"

    @property
    def other_origin(self) -> str:
        """The same server under a name that Chromium treats as another site."""
        return f"http://localhost:{self.server_port}"

    def handle_error(self, request: object, client_address: object) -> None:
        pass  # A page that closes mid-request is normal here.

    def reset(self) -> None:
        """Clears recorded traffic and restores the default request handler between scenarios."""
        with self.changed:
            self.reports.clear()
            self.uploads.clear()
            self.RequestHandlerClass = Handler
            self.changed.notify_all()

    def receive(self, message: dict) -> None:
        with self.changed:
            self.reports.append({**message, "received": time.monotonic()})
            self.changed.notify_all()

    def receive_upload(self, query: dict[str, str], body: bytes) -> None:
        with self.changed:
            self.uploads.append({**query, "size": len(body), "sha256": hashlib.sha256(body).hexdigest(),
                                 "received": time.monotonic()})
            self.changed.notify_all()

    def events(self, page: str, event: str | None = None, since: float = 0) -> list[dict]:
        with self.changed:
            found = [item for item in self.reports if item["page"] == page and item["received"] >= since
                     and event in (None, item["event"])]
        return in_page_order(found)

    def latest(self, event: str, since: float = 0) -> dict[str, float]:
        """Every page that reported this event, and when it did so last."""
        with self.changed:
            return {item["page"]: item["received"] for item in self.reports
                    if item["event"] == event and item["received"] >= since}

    def wait(self, page: str, event: str, since: float = 0, timeout: float = 10) -> dict | None:
        """The first matching report, or None when it did not arrive in time."""
        deadline = time.monotonic() + timeout
        with self.changed:
            while True:
                found = self.events(page, event, since)
                remaining = deadline - time.monotonic()
                if found or remaining <= 0:
                    return found[0] if found else None
                self.changed.wait(min(remaining, 0.25))

    def state(self, page: str, timeout: float = 5) -> dict | None:
        """What the page reports from now on, or None when it has stopped reporting."""
        fresh = self.wait(page, "state", since=time.monotonic(), timeout=timeout)
        return fresh and fresh["state"]
