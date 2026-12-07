"""Fake OpenAI-compatible model server for the dispatch tests (stdlib only, Python 3.9+).

GET  anything -> 200 (the /models health check); GET /api/v1/models answers $FAKE_MODELS when set
     (LM Studio's native model list: loaded instances with context_length and parallel).
POST anything -> body read, 400 (what LM Studio answers a POST to /models).
With FAKE=stall, a POST body over 100 KB is never read nor answered: the failure seen
2026-11-29, when a stale route sent puck's traffic to ops through the router and large
uploads hung while small requests still worked.

Prints the port it listens on, then serves until killed.
"""
import http.server
import os
import time


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        native = os.environ.get("FAKE_MODELS")
        if native and self.path.startswith("/api/v1/models"):
            self.wfile.write(native.encode())
            return
        self.wfile.write(b'{"data":[]}')

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        if os.environ.get("FAKE") == "stall" and n > 100_000:
            time.sleep(60)
            return
        self.rfile.read(n)
        self.send_response(400)
        self.end_headers()


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
