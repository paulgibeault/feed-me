#!/usr/bin/env python3
"""Serve Feed Me locally *and* act as its private feed proxy.

    python3 serve.py            # http://localhost:8080
    python3 serve.py 9000       # custom port
    python3 serve.py --lan      # also reachable from other devices on your network

Browsers can't read most RSS feeds directly (CORS), so the page calls ./proxy?url=…
on this server, which fetches the feed for it. Standard library only.
"""
import http.server, socketserver, sys, os, ssl, socket, ipaddress, urllib.request, urllib.parse, urllib.error, zlib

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

MAX_BYTES = 15_000_000

def check_public_url(target):
    u = urllib.parse.urlsplit(target)
    if u.scheme not in ('http', 'https') or not u.hostname or u.username or u.password:
        raise ValueError('Only public http(s) URLs are allowed')
    host = u.hostname.rstrip('.').lower()
    if host == 'localhost' or host.endswith(('.local', '.internal', '.arpa', '.localhost')):
        raise ValueError('Local addresses are not allowed')
    try:
        infos = socket.getaddrinfo(host, u.port or (443 if u.scheme == 'https' else 80), type=socket.SOCK_STREAM)
    except OSError as e:
        raise ValueError(f'DNS lookup failed: {e}') from e
    if not infos:
        raise ValueError('No address found')
    for _, _, _, _, sockaddr in infos:
        ip = ipaddress.ip_address(sockaddr[0])
        if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_multicast or ip.is_reserved or ip.is_unspecified:
            raise ValueError('Private or local network addresses are not allowed')
    return target

class SafeRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        resolved = urllib.parse.urljoin(req.full_url, newurl)
        check_public_url(resolved)
        return super().redirect_request(req, fp, code, msg, headers, resolved)

OPENER = urllib.request.build_opener(SafeRedirect(), urllib.request.HTTPSHandler(context=SSL_CTX))

def read_limited(resp, limit=MAX_BYTES):
    data = resp.read(limit + 1)
    if len(data) > limit:
        raise ValueError('Response too large')
    enc = (resp.headers.get('Content-Encoding') or '').lower().strip()
    if enc in ('gzip', 'x-gzip'):
        d = zlib.decompressobj(16 + zlib.MAX_WBITS)
        out = d.decompress(data, limit + 1) + d.flush(limit + 1)
        if len(out) > limit or d.unconsumed_tail:
            raise ValueError('Response too large')
        return out
    if enc == 'deflate':
        d = zlib.decompressobj()
        out = d.decompress(data, limit + 1) + d.flush(limit + 1)
        if len(out) > limit or d.unconsumed_tail:
            raise ValueError('Response too large')
        return out
    return data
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
        try:
            check_public_url(target)
        except ValueError as e:
            return self.send_error(400, str(e))
        req = urllib.request.Request(target, headers={
            'User-Agent': UA,
            'Accept': 'application/rss+xml, application/atom+xml, application/feed+json, application/xml;q=0.9, text/xml;q=0.9, text/html;q=0.8, */*;q=0.5',
            'Accept-Encoding': 'gzip, deflate',
        })
        try:
            with OPENER.open(req, timeout=20) as r:
                status, body = r.status, read_limited(r)
        except urllib.error.HTTPError as e:
            try:
                status, body = e.code, read_limited(e, 1_000_000)
            except ValueError:
                status, body = e.code, b''
        except ValueError as e:
            return self.send_error(400, str(e)[:200])
        except Exception as e:
            return self.send_error(502, str(e)[:200])
        # Always sandboxed plain text: proxied responses share localhost's origin with Feed Me.
        self.send_response(status)
        self.send_header('Content-Type', 'text/plain; charset=utf-8')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Content-Security-Policy', "sandbox; default-src 'none'")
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
