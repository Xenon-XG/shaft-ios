"""Open the two widget URLs through CoreSimulator when requested by XCTest."""
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

device, port_file = sys.argv[1:]


class WidgetHandoff(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path not in ("/rankings", "/recommendations"):
            self.send_error(404)
            return
        url = "pixshaft://browse" + self.path
        print(f"Opening {url} on {device}", flush=True)
        try:
            subprocess.run(["xcrun", "simctl", "openurl", device, url], check=True, timeout=20)
        except (OSError, subprocess.SubprocessError) as error:
            self.send_error(502, str(error))
            return
        self.send_response(204)
        self.end_headers()


with HTTPServer(("127.0.0.1", 0), WidgetHandoff) as server:
    Path(port_file).write_text(str(server.server_port), encoding="ascii")
    server.serve_forever()
