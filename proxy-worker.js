// Optional: your own CORS proxy for Feed Me, free on Cloudflare Workers.
//   1. dash.cloudflare.com → Workers & Pages → Create → "Hello World" worker → paste this file → Deploy
//   2. Set ALLOWED_ORIGIN below to the exact origin where you host Feed Me (required, so strangers can't abuse your worker).
//   3. In Feed Me → Settings → CORS proxies, put this on the first line:
//        https://<your-worker>.<you>.workers.dev/?url={url}
const ALLOWED_ORIGIN = 'https://YOUR-HOST.example'; // e.g. 'https://paulgibeault.github.io'
const MAX_BYTES = 15 * 1024 * 1024;
const MAX_REDIRECTS = 8;
const PUBLIC_HOST = /^[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$/i;
const LOCAL_SUFFIX = /\.(local|lan|internal|intranet|home|arpa|localhost|localdomain|hassio|corp|hass\.io|nip\.io|sslip\.io|xip\.io|localtest\.me|lvh\.me)$/i;

function parsePublicUrl(raw, base) {
  let u;
  try { u = base ? new URL(raw, base) : new URL(raw); } catch { return null; }
  if ((u.protocol !== 'http:' && u.protocol !== 'https:') || u.username || u.password || u.port
      || !PUBLIC_HOST.test(u.hostname) || LOCAL_SUFFIX.test(u.hostname)) return null;
  return u;
}

async function readLimited(body, limit) {
  if (!body) return new Uint8Array(0);
  const reader = body.getReader();
  const chunks = [];
  let total = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > limit) { await reader.cancel(); return null; }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const out = new Uint8Array(total);
  let off = 0;
  for (const c of chunks) { out.set(c, off); off += c.byteLength; }
  return out;
}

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
    if (!raw) return new Response('Usage: ?url=https://example.com/feed.xml', { status: 400, headers: cors });
    let cur = parsePublicUrl(raw);
    if (!cur) return new Response('Only public http(s) URLs are allowed', { status: 400, headers: cors });

    let upstream;
    for (let hops = 0; ; hops++) {
      upstream = await fetch(cur.href, {
        headers: {
          'User-Agent': 'Mozilla/5.0 (compatible; FeedMe/1.0; +RSS reader)',
          'Accept': 'application/rss+xml, application/atom+xml, application/feed+json, application/xml;q=0.9, text/xml;q=0.9, text/html;q=0.8, */*;q=0.5',
        },
        redirect: 'manual',
        cf: { cacheTtl: 300, cacheEverything: true },
      });
      if (upstream.status >= 300 && upstream.status < 400) {
        const loc = upstream.headers.get('Location');
        if (!loc) break;
        if (hops >= MAX_REDIRECTS) return new Response('Too many redirects', { status: 502, headers: cors });
        const next = parsePublicUrl(loc, cur.href);
        if (!next) return new Response('Redirect target not allowed', { status: 502, headers: cors });
        cur = next;
        continue;
      }
      break;
    }

    const len = Number(upstream.headers.get('Content-Length') || 0);
    if (len > MAX_BYTES) return new Response('Response too large', { status: 413, headers: cors });
    const buf = await readLimited(upstream.body, MAX_BYTES);
    if (!buf) return new Response('Response too large', { status: 413, headers: cors });

    const headers = new Headers(cors);
    headers.set('Content-Type', 'text/plain; charset=utf-8');
    headers.set('X-Content-Type-Options', 'nosniff');
    headers.set('Content-Security-Policy', "sandbox; default-src 'none'");
    headers.set('Cache-Control', 'private, max-age=300');
    return new Response(buf, { status: upstream.status, headers });
  },
};
