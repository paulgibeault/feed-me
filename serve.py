#!/usr/bin/env python3
"""Serve Feed Me locally *and* act as its private feed proxy.

    python3 serve.py            # http://localhost:8080
    python3 serve.py 9000       # custom port
    python3 serve.py --lan      # also reachable from other devices on your network

Browsers can't read most RSS feeds directly (CORS), so the page calls ./proxy?url=…
on this server, which fetches the feed for it. Standard library only.
"""
import http.server, socketserver, sys, os, ssl, urllib.request, urllib.parse, urllib.error, gzip, zlib

# python.org builds on macOS ship without CA certs; fall back to certifi or the system bundle.
SSL_CTX = ssl.create_default_context()
try:
    import certifi; SSL_CTX.load_verify_locations(certifi.where())
except Exception:
    for pem in ('/etc/ssl/cert.pem', '/etc/ssl/certs/ca-certificates.crt'):
        if os.path.exists(pem):
            SSL_CTX.load_verify_locations(pem); break

ROOT = os.path.dirname(os.path.abspath(__file__))
args = [a for a in sys.argv[1:]]
LAN = '--lan' in args
PORT = int(next((a for a in args if a.isdigit()), 8080))
UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130 Safari/537.36 FeedMe/1.0'

class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **kw):
        super().__init__(*a, directory=ROOT, **kw)

    def log_message(self, fmt, *a):
        pass  # quiet

    def end_headers(self):
        if self.path.split('?')[0].endswith(('.html', '/', '.js', '.webmanifest')):
            self.send_header('Cache-Control', 'no-cache')
        super().end_headers()

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        if parsed.path.rstrip('/').endswith('/proxy'):
            return self.proxy(urllib.parse.parse_qs(parsed.query).get('url', [''])[0])
        if '/proxy/' in parsed.path:  # path form, same as the HA NGINX proxy: /proxy/https/host/path?query
            rest = self.path.split('/proxy/', 1)[1]
            scheme, _, target = rest.partition('/')
            return self.proxy(f'{scheme}://{target}' if scheme in ('http', 'https') else '')
        return super().do_GET()

    def proxy(self, target):
        # Guard against DNS-rebinding: only answer requests addressed to this machine by name.
        host = (self.headers.get('Host') or '').split(':')[0]
        if not LAN and host not in ('localhost', '127.0.0.1', '[::1]'):
            return self.send_error(403)
        if not target.startswith(('http://', 'https://')):
            return self.send_error(400, 'Usage: /proxy?url=https://example.com/feed.xml')
        req = urllib.request.Request(target, headers={
            'User-Agent': UA,
            'Accept': 'application/rss+xml, application/atom+xml, application/feed+json, application/xml;q=0.9, text/xml;q=0.9, text/html;q=0.8, */*;q=0.5',
            'Accept-Encoding': 'gzip, deflate',
        })
        try:
            with urllib.request.urlopen(req, timeout=20, context=SSL_CTX) as r:
                status, ctype, enc, body = r.status, r.headers.get('Content-Type', 'text/plain'), r.headers.get('Content-Encoding', ''), r.read(15_000_000)
        except urllib.error.HTTPError as e:
            status, ctype, enc, body = e.code, e.headers.get('Content-Type', 'text/plain'), e.headers.get('Content-Encoding', ''), e.read(1_000_000)
        except Exception as e:
            return self.send_error(502, str(e)[:200])
        try:
            if enc == 'gzip': body = gzip.decompress(body)
            elif enc == 'deflate': body = zlib.decompress(body)
        except Exception:
            pass
        self.send_response(status)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('X-FeedMe-Proxy', '1')
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)

class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

if __name__ == '__main__':
    bind = '0.0.0.0' if LAN else '127.0.0.1'
    with Server((bind, PORT), Handler) as s:
        print(f'Feed Me → http://localhost:{PORT}/' + ('  (also on your LAN)' if LAN else ''))
        try: s.serve_forever()
        except KeyboardInterrupt: pass
