// Optional: your own CORS proxy for Feed Me, free on Cloudflare Workers.
//   1. dash.cloudflare.com → Workers & Pages → Create → "Hello World" worker → paste this file → Deploy
//   2. In Feed Me → Settings → CORS proxies, put this on the first line:
//        https://<your-worker>.<you>.workers.dev/?url={url}
// Set ALLOWED_ORIGIN to where you host Feed Me so strangers can't use your proxy.
const ALLOWED_ORIGIN = '*'; // e.g. 'https://paulgibeault.github.io'

export default {
  async fetch(request) {
    const cors = {
      'Access-Control-Allow-Origin': ALLOWED_ORIGIN,
      'Access-Control-Allow-Methods': 'GET, OPTIONS',
      'Access-Control-Allow-Headers': '*',
    };
    if (request.method === 'OPTIONS') return new Response(null, { headers: cors });
    const origin = request.headers.get('Origin');
    if (ALLOWED_ORIGIN !== '*' && origin && origin !== ALLOWED_ORIGIN) return new Response('Forbidden', { status: 403 });

    const target = new URL(request.url).searchParams.get('url');
    if (!target || !/^https?:\/\//i.test(target)) return new Response('Usage: ?url=https://example.com/feed.xml', { status: 400, headers: cors });

    const upstream = await fetch(target, {
      headers: {
        'User-Agent': 'Mozilla/5.0 (compatible; FeedMe/1.0; +RSS reader)',
        'Accept': 'application/rss+xml, application/atom+xml, application/feed+json, application/xml;q=0.9, text/xml;q=0.9, text/html;q=0.8, */*;q=0.5',
      },
      redirect: 'follow',
      cf: { cacheTtl: 300, cacheEverything: true },
    });
    const headers = new Headers(cors);
    headers.set('Content-Type', upstream.headers.get('Content-Type') || 'text/plain; charset=utf-8');
    headers.set('Cache-Control', 'public, max-age=300');
    return new Response(upstream.body, { status: upstream.status, headers });
  },
};
