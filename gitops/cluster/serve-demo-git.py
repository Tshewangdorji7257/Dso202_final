"""Read-only smart HTTP endpoint for the local Argo CD demo."""
import os
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit


class GitHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        self.serve_git("/hostel-gitops.git/info/refs", "service=git-upload-pack")

    def do_POST(self):
        self.serve_git("/hostel-gitops.git/git-upload-pack", "")

    def serve_git(self, path, query):
        target = urlsplit(self.path)
        if target.path != path or target.query != query:
            self.send_error(404)
            return
        length = int(self.headers.get("Content-Length", "0"))
        if not 0 <= length <= 5 * 1024 * 1024:
            self.send_error(413)
            return
        environment = {
            **os.environ,
            "GIT_PROJECT_ROOT": sys.argv[2],
            "GIT_HTTP_EXPORT_ALL": "1",
            "REQUEST_METHOD": self.command,
            "PATH_INFO": path,
            "QUERY_STRING": query,
            "CONTENT_LENGTH": str(length),
            "CONTENT_TYPE": self.headers.get("Content-Type", ""),
            "HTTP_GIT_PROTOCOL": self.headers.get("Git-Protocol", ""),
        }
        output = subprocess.run(
            ["git", "http-backend"], input=self.rfile.read(length), env=environment,
            stdout=subprocess.PIPE, timeout=90, check=False,
        ).stdout
        headers, separator, body = output.partition(b"\r\n\r\n")
        if not separator:
            self.send_error(502)
            return
        entries = [line.decode().split(": ", 1) for line in headers.split(b"\r\n")]
        status = next((int(value.split()[0]) for key, value in entries if key.lower() == "status"), 200)
        self.send_response(status)
        for key, value in entries:
            if key.lower() != "status":
                self.send_header(key, value)
        self.end_headers()
        self.wfile.write(body)


with ThreadingHTTPServer((sys.argv[1], 0), GitHandler) as server:
    Path(sys.argv[3]).write_text(str(server.server_port))
    server.serve_forever()
