"""Serve only bundled assets and this project's two scene files on loopback."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import mimetypes
from pathlib import Path
import secrets
import shutil
import sys
import threading
from urllib.parse import urlsplit

assets, project = map(Path, sys.argv[1:3])
token = secrets.token_urlsafe(24)
files = {"": assets / "index.html", "viewer.js": assets / "viewer.js",
         "scene.json": project / "scene.json", "scene.ply": project / "scene.ply"}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        base = "/" + token + "/"
        url = urlsplit(self.path).path
        path = files.get(url[len(base):]) if url.startswith(base) else None
        if path is None or not path.is_file():
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", mimetypes.guess_type(path.name)[0] or "application/octet-stream")
        self.send_header("Content-Length", str(path.stat().st_size))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        try:
            with path.open("rb") as data:
                shutil.copyfileobj(data, self.wfile)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, *args):
        pass


with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    def stop_on_parent_exit():
        sys.stdin.buffer.read()
        server.shutdown()
    threading.Thread(target=stop_on_parent_exit, daemon=True).start()
    print(f"http://127.0.0.1:{server.server_port}/{token}/", flush=True)
    server.serve_forever()
