// Optional: your own CORS proxy for Feed Me, free on Cloudflare Workers.
//   1. dash.cloudflare.com → Workers & Pages → Create → "Hello World" worker → paste this file → Deploy
//   2. Set ALLOWED_ORIGIN below to the exact origin where you host Feed Me (required, so strangers can't abuse your worker).
//   3. In Feed Me → Settings → CORS proxies, put this on the first line:
//        https://<your-worker>.<you>.workers.dev/?url={url}
const ALLOWED_ORIGIN = 'https://YOUR-HOST.example'; // e.g. 'https://paulgibeault.github.io'
const MAX_BYTES = 15 * 1024 * 1024;
const PUBLIC_HOST = /^[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$/i;
const LOCAL_SUFFIX = /\.(local|lan|internal|intranet|home|arpa|localhost|localdomain|hassio|corp|hass\.io|nip\.io|sslip\.io|xip\.io|localtest\.me|lvh\.me)$/i;

export default {
  async fetch(request) {
    const cors = {
      'Access-Control-Allow-Origin': ALLOWED_ORIGIN,
      'Access-Control-Allow-Methods': 'GET, OPTIONS',
      'Vary': 'Origin',
    };
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
    if (request.method !== 'GET') return new Response('Method Not Allowed', { status: 405, headers: cors });

    const origin = request.headers.get('Origin');
    if (ALLOWED_ORIGIN === 'https://YOUR-HOST.example') {
      return new Response('Set ALLOWED_ORIGIN in proxy-worker.js before deploying', { status: 500 });
    }
    if (ALLOWED_ORIGIN !== '*' && origin !== ALLOWED_ORIGIN) {
      return new Response('Forbidden', { status: 403 });
    }

    const raw = new URL(request.url).searchParams.get('url') || '';
    let u;
    try { u = new URL(raw); } catch { return new Response('Usage: ?url=https://example.com/feed.xml', { status: 400, headers: cors }); }
    if ((u.protocol !== 'http:' && u.protocol !== 'https:') || u.username || u.password || u.port
        || !PUBLIC_HOST.test(u.hostname) || LOCAL_SUFFIX.test(u.hostname)) {
      return new Response('Only public http(s) URLs are allowed', { status: 400, headers: cors });
    }

    const upstream = await fetch(u.href, {
      headers: {
        'User-Agent': 'Mozilla/5.0 (compatible; FeedMe/1.0; +RSS reader)',
        'Accept': 'application/rss+xml, application/atom+xml, application/feed+json, application/xml;q=0.9, text/xml;q=0.9, text/html;q=0.8, */*;q=0.5',
      },
      redirect: 'follow',
      cf: { cacheTtl: 300, cacheEverything: true },
    });
    const len = Number(upstream.headers.get('Content-Length') || 0);
    if (len > MAX_BYTES) return new Response('Response too large', { status: 413, headers: cors });
    const buf = await upstream.arrayBuffer();
    if (buf.byteLength > MAX_BYTES) return new Response('Response too large', { status: 413, headers: cors });

    const headers = new Headers(cors);
    headers.set('Content-Type', 'text/plain; charset=utf-8');
    headers.set('X-Content-Type-Options', 'nosniff');
    headers.set('Content-Security-Policy', "sandbox; default-src 'none'");
    headers.set('Cache-Control', 'private, max-age=300');
    return new Response(buf, { status: upstream.status, headers });
  },
};
