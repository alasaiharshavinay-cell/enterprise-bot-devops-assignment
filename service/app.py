"""Small HTTP service for the local kind demo. No third-party packages."""
import json
import os
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


def setting(name):
    # Environment variables are fixed at container startup. A mounted
    # ConfigMap can change later, so open its files again on each request.
    value = os.getenv(name, "")
    config_dir = os.getenv("CONFIG_DIR")
    if config_dir:
        try:
            return (Path(config_dir) / name).read_text(encoding="utf-8")
        except FileNotFoundError:
            pass  # A missing file leaves the environment value in effect.
    return value


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.partition("?")[0]
        if path == "/healthz":
            self.send_json(200, {"status": "ok"})
        elif path == "/":
            self.send_json(200, {
                "app": setting("APP_NAME"),
                "version": setting("VERSION"),
                "pod": socket.gethostname(),
            })
        else:
            self.send_json(404, {"error": "not found"})

    def send_json(self, status, data):
        body = json.dumps(data).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
