"""Answer as GitHub's API does, from the files of a fixture: /repos/o/r/releases from repos/o/r/releases.json.

What is no JSON is there as .txt. A request that starts something is answered by the file of the ref in it.

It ends by itself, so that no scenario has to look for it.
"""

from __future__ import annotations

import functools
import http.server
import json
import pathlib
import signal
import sys
import urllib.parse


class Answer(http.server.BaseHTTPRequestHandler):
    """One answer to one request."""

    def __init__(self, folder: pathlib.Path, *arguments: object) -> None:
        """Remember where the answers are."""
        self.folder = folder
        super().__init__(*arguments)

    def do_GET(self) -> None:
        """Send the file of the path."""
        self.answer(urllib.parse.urlsplit(self.path).path.strip("/"))

    def do_POST(self) -> None:
        """Send the file of the path and of the ref that is to be started."""
        asked = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.answer(f"{urllib.parse.urlsplit(self.path).path.strip('/')}/{asked['ref']}")

    def answer(self, name: str) -> None:
        """Send the file of this name, or that there is none."""
        text = self.folder / f"{name}.txt"
        file = text if text.is_file() else self.folder / f"{name}.json"
        body = file.read_bytes() if file.is_file() else b"{}"
        self.send_response(200 if file.is_file() else 404)
        self.send_header("Content-Type", "text/plain" if file is text else "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


signal.alarm(120)
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), functools.partial(Answer, pathlib.Path(sys.argv[1]))).serve_forever()
