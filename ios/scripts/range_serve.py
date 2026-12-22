#!/usr/bin/env python3
"""Static file server with HTTP Range support (AVPlayer needs it to seek).
Usage: range_serve.py DIR PORT [BIND] [--tls=PEM]
(BIND defaults to 127.0.0.1; pass 0.0.0.0 to reach it from an iPhone on the LAN)
  --tls=PEM   also speak https on the same port (PEM: certificate and key): a connection that opens with a TLS
              handshake gets TLS, any other plain http. The self-test serves https://feedme.localhost:PORT this way, so
              the app's http-to-https upgrade can be checked with no internet (selftest-sim.sh).
  /redirect?to=URL   answers 302 to URL; /nolen/<file> serves a file with no Content-Length"""
import http.server, os, re, socket, ssl, sys, urllib.parse

args = [a for a in sys.argv[1:] if not a.startswith('--')]
ROOT, PORT = args[0], int(args[1])
BIND = args[2] if len(args) > 2 else '127.0.0.1'
TLS = None
for a in sys.argv[1:]:
    if a.startswith('--tls='):
        TLS = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        TLS.load_cert_chain(a[6:])

class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k): super().__init__(*a, directory=ROOT, **k)
    def log_message(self, *a): pass
    def send_head(self):
        if self.path.startswith('/redirect?'):
            to = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query).get('to', [''])[0]
            self.send_response(302)
            self.send_header('Location', to)
            self.send_header('Content-Length', '0')
            self.end_headers()
            return None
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

class Server(http.server.ThreadingHTTPServer):
    def handle_error(self, request, client_address):
        if not isinstance(sys.exc_info()[1], (ConnectionError, ssl.SSLError, TimeoutError)):  # a client that went away: quiet
            super().handle_error(request, client_address)

    def finish_request(self, request, client_address):
        if TLS:  # TLS or plain http, by the first byte (a TLS handshake record starts with 0x16)
            request.settimeout(10)
            try:
                if request.recv(1, socket.MSG_PEEK) == b'\x16':
                    request = TLS.wrap_socket(request, server_side=True)
            except (OSError, ssl.SSLError):
                return
            request.settimeout(None)
        try:
            self.RequestHandlerClass(request, client_address, self)
        finally:
            if isinstance(request, ssl.SSLSocket):
                request.close()


Server((BIND, PORT), H).serve_forever()
