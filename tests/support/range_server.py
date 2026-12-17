"""Static file server with HTTP Range support and an optional per-file byte cap
(to simulate interrupted downloads). Usage: range_server.py <dir> <port> [cap_bytes]"""
import os, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
root, port = sys.argv[1], int(sys.argv[2])
cap = int(sys.argv[3]) if len(sys.argv) > 3 else None
used = [False]  # the cap applies to the first full-file request only
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        path, _, mode = self.path.partition("?")
        p = os.path.join(root, path.lstrip("/"))
        if not os.path.isfile(p): self.send_error(404); return
        data = open(p, "rb").read(); start = 0
        r = None if mode == "ignore-range" else self.headers.get("Range")
        if r: start = int(r.split("=")[1].split("-")[0])
        body = data[start:]
        self.send_response(206 if r else 200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if cap is not None and not used[0] and start == 0 and len(body) > cap:
            used[0] = True
            self.wfile.write(body[:cap]); self.wfile.flush(); self.connection.close(); return
        self.wfile.write(body)
HTTPServer(("127.0.0.1", port), H).serve_forever()
