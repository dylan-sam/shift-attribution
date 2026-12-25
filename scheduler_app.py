"""Launch the scheduler GUI in a browser, using a local Python MILP solver."""

from __future__ import annotations

import argparse
import json
import logging
import mimetypes
import webbrowser
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from scheduler import solve_json

ROOT = Path(__file__).resolve().parent
MAX_REQUEST_BYTES = 8 * 1024 * 1024

# Serve only the application and synthetic examples. In particular, this
# server does not expose arbitrary project paths, workbooks, or executables.
ASSETS = {
    "/": ROOT / "web/index.html",
    "/index.html": ROOT / "web/index.html",
    "/styles.css": ROOT / "web/styles.css",
    "/app.js": ROOT / "web/app.js",
    "/examples/community-clinic.json": ROOT / "examples/community-clinic.json",
    "/examples/support-rotation.json": ROOT / "examples/support-rotation.json",
    "/examples/festival.json": ROOT / "examples/festival.json",
}


class SchedulerHandler(BaseHTTPRequestHandler):
    """Keep project data on the loopback interface and out of server logs."""

    @property
    def host(self) -> str:
        return f"127.0.0.1:{self.server.server_port}"

    def log_message(self, format: str, *args: object) -> None:
        pass

    def _send(self, status: HTTPStatus, content: bytes, mime: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(content)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(content)

    def _problem(self, status: HTTPStatus, message: str) -> None:
        body = json.dumps({"status": "error", "message": message}).encode("utf-8")
        self._send(status, body, "application/json; charset=utf-8")

    def _check_origin(self) -> bool:
        # A loopback bind is necessary but not sufficient: accept this exact
        # Host, and reject browser requests originating from other sites.
        if (self.headers.get("Host") != self.host
                or self.headers.get("Origin") not in (None, f"http://{self.host}")):
            self._problem(HTTPStatus.FORBIDDEN, "Open the GUI using the address printed by the launcher.")
            return False
        return True

    def do_GET(self) -> None:
        if not self._check_origin():
            return
        path = ASSETS.get(self.path)
        if path is None:
            self._problem(HTTPStatus.NOT_FOUND, "File not found.")
            return
        try:
            content = path.read_bytes()
        except OSError:
            self._problem(HTTPStatus.NOT_FOUND, "An application file is missing.")
            return
        if path.suffix == ".html":
            content = content.replace(b'data-solver="browser"', b'data-solver="local"')
        mime = "text/javascript" if path.suffix == ".js" else mimetypes.guess_type(path)[0]
        self._send(HTTPStatus.OK, content, f"{mime or 'text/plain'}; charset=utf-8")

    def do_POST(self) -> None:
        if not self._check_origin():
            return
        if self.path != "/api/solve":
            self._problem(HTTPStatus.NOT_FOUND, "Endpoint not found.")
            return
        if self.headers.get_content_type() != "application/json":
            self._problem(HTTPStatus.UNSUPPORTED_MEDIA_TYPE, "Send the project as JSON.")
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            size = 0
        if size <= 0 or size > MAX_REQUEST_BYTES:
            self._problem(HTTPStatus.BAD_REQUEST, "The request must contain up to 8 MiB of JSON.")
            return
        try:
            request = self.rfile.read(size).decode("utf-8-sig")
        except UnicodeDecodeError:
            self._problem(HTTPStatus.BAD_REQUEST, "The project must be encoded as UTF-8.")
            return
        try:
            result = solve_json(request)
        except Exception:
            logging.exception("The Python solver failed.")
            self._problem(HTTPStatus.INTERNAL_SERVER_ERROR, "The solver failed. Check the terminal for details.")
            return
        self._send(HTTPStatus.OK, result.encode("utf-8"), "application/json; charset=utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=0, help="Loopback port (default: an available port).")
    parser.add_argument("--no-open", action="store_true", help="Print the GUI address without opening a tab.")
    args = parser.parse_args()
    if not 0 <= args.port <= 65535:
        parser.error("port must be between 0 and 65535")
    try:
        from scipy.optimize import milp  # Check the installation before starting the GUI.
    except ImportError:
        parser.exit(1, "Install the solver first with: python -m pip install -r requirements.txt\n")
    try:
        server = ThreadingHTTPServer(("127.0.0.1", args.port), SchedulerHandler)
    except OSError as error:
        parser.exit(1, f"Could not start the local GUI: {error}\n")

    with server:
        address = f"http://127.0.0.1:{server.server_port}/"
        print(f"Shift Planner is ready at {address} (Ctrl+C to stop).", flush=True)
        if not args.no_open:
            webbrowser.open(address)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
