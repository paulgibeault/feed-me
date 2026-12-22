#!/usr/bin/env python3
"""Static file server with HTTP Range support (AVPlayer needs it to seek). Usage: range_serve.py DIR PORT [BIND]
(BIND defaults to 127.0.0.1; pass 0.0.0.0 to reach it from an iPhone on the LAN)"""
import http.server, os, re, sys

ROOT, PORT = sys.argv[1], int(sys.argv[2])
BIND = sys.argv[3] if len(sys.argv) > 3 else '127.0.0.1'

class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k): super().__init__(*a, directory=ROOT, **k)
    def log_message(self, *a): pass
    def send_head(self):
        if self.path.startswith('/nolen/'):  # the file with no Content-Length: its size is known only as it arrives
            path = self.translate_path(self.path[6:])
            if not os.path.isfile(path): return super().send_head()
            self.send_response(200)
            self.send_header('Content-Type', self.guess_type(path))
            self.send_header('Connection', 'close')
            self.end_headers()
            self.close_connection = True
            return open(path, 'rb')
        path = self.translate_path(self.path)
        m = re.match(r'bytes=(\d*)-(\d*)', self.headers.get('Range', ''))
        if not m or not os.path.isfile(path): return super().send_head()
        size = os.path.getsize(path)
        start = int(m[1]) if m[1] else size - int(m[2])
        end = min(int(m[2]), size - 1) if m[1] and m[2] else size - 1
        f = open(path, 'rb'); f.seek(start)
        self.send_response(206)
        self.send_header('Content-Type', self.guess_type(path))
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Content-Range', f'bytes {start}-{end}/{size}')
        self.send_header('Content-Length', str(end - start + 1))
        self.end_headers()
        self.remaining = end - start + 1
        return f
    def copyfile(self, src, dst):
        n = getattr(self, 'remaining', None)
        if n is None: return super().copyfile(src, dst)
        while n > 0:
            b = src.read(min(65536, n))
            if not b: break
            dst.write(b); n -= len(b)

http.server.ThreadingHTTPServer((BIND, PORT), H).serve_forever()
