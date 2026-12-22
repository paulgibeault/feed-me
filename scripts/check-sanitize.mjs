#!/usr/bin/env node
// Adversarial checks of sanitize() in index.html, the allowlist cleaner every feed's untrusted HTML goes through before
// it is shown in a web view that has a native bridge. Runs the page in Playwright WebKit (offline: every request that
// isn't the page itself is aborted), sanitizes each payload, puts the output into the live DOM (innerHTML, so it is
// parsed again the way the reader parses it) and asserts:
//   - nothing executes (payloads call window.__pwned; alert/confirm/prompt are hooked too)
//   - no on* attributes
//   - no javascript:, data: or vbscript: URLs in href, src, srcset, poster, action, formaction (or any other attribute)
//   - no srcdoc, and no base, meta, form, object, embed, template, script, style, link, svg, math, input or button
//   - iframes only from the embed allowlist, and always sandboxed
//   - benign markup survives: links, images with srcset, an allowed YouTube iframe, figure/figcaption
//
//   npm run check:sanitize      (or NODE_PATH=<a node_modules with playwright> node scripts/check-sanitize.mjs)
//   node scripts/check-sanitize.mjs --mutant    # swaps sanitize() for one that returns its input: must FAIL (proves the checks bite)
//
// Exits non-zero if a check fails.
import { fileURLToPath, pathToFileURL } from 'node:url';
import { dirname, resolve } from 'node:path';
import { webkit } from './playwright.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const pageUrl = pathToFileURL(resolve(here, '..', 'index.html')).href;
const BASE = 'https://site.example/post';
const X = n => `__pwned(${n})`; // what a payload runs if it gets through

// [name, html, extra check on the rendered output (optional): (out, info) => error string or '']
// `out` is the sanitized HTML; `info` describes the rendered DOM (see render() below).
const has = (s, needle) => s.includes(needle) ? '' : `expected ${JSON.stringify(needle)}`;
const hostile = [
  // from the 2026-12-21 review (#46), with alert(1) swapped for the hook
  ['javascript: href', `<a href="javascript:${X(1)}">x</a>`],
  ['javascript: href with an encoded tab', `<a href="jav&#x09;ascript:${X(2)}">x</a>`],
  ['javascript: href with a leading space', `<a href=" javascript:${X(3)}">x</a>`],
  ['srcset with javascript: and data: candidates', `<img src="x" srcset="javascript:${X(4)} 1x, data:image/svg+xml,<svg onload=${X(4)}> 2x">`],
  ['srcset with a javascript: candidate after a good one', `<img src="https://a/x.png" srcset="https://a/b.png 1x,javascript:${X(5)} 2x">`,
    o => has(o, 'https://a/b.png 1x')],
  ['svg link', `<svg><a href="javascript:${X(6)}"><text>x</text></a></svg>`],
  ['math/mglyph/style mutation', `<math><mtext><table><mglyph><style><img src=x onerror=${X(7)}>`],
  ['noscript title breakout', `<noscript><p title="</noscript><img src=x onerror=${X(8)}>">`],
  ['YouTube embed path traversal', '<iframe src="https://www.youtube.com/embed/../../../redirect?q=https://evil"></iframe>'],
  ['Twitch embed with a hostile parent', '<iframe src="https://player.twitch.tv/?channel=x&parent=evil"></iframe>'],
  ['srcdoc on an allowed iframe', `<iframe srcdoc="<script>${X(11)}</script>" src="https://player.vimeo.com/video/1"></iframe>`],
  ['form/button formaction', `<form><button formaction=javascript:${X(12)}>x</button></form>`],
  ['video poster and source', `<video poster="javascript:${X(13)}" src="https://a/v.mp4"><source src="javascript:${X(13)}"></video>`],
  ['full-screen overlay style', '<a href="https://ok" style="position:fixed;inset:0">overlay</a>', (o, i) => i.styled ? 'style attribute kept' : ''],
  ['details ontoggle', `<details open ontoggle=${X(15)}>x</details>`],
  ['DOM clobbering id/name', '<img src="https://a/x.png" id="toast" name="S">', (o, i) => i.idOrName ? 'id or name kept' : ''],
  ['template content', `<template><img src=x onerror=${X(17)}></template>`],
  ['protocol-relative link becomes https', '<a href="//evil.com/x">protocol-relative</a>', o => has(o, 'href="https://evil.com/x"')],
  ['mailto link kept', '<a href="mailto:x@y.com?body=hi">m</a>', o => has(o, 'href="mailto:x@y.com?body=hi"')],
  ['comment breakout', `<!--><img src=x onerror=${X(20)}>-->`],
  ['comments are dropped', `<p>a<!-- note --></p><!----><div><!--[if IE]><img src=x onerror=${X(58)}><![endif]-->b</div><?php ${X(59)} ?>`,
    o => /<!--|-->|<\?/.test(o) ? 'a comment was kept: ' + o : ''],
  ['table-foster-parented link', `<table><a href=javascript:${X(21)}>x</a></table>`],
  ['object and embed', `<object data="javascript:${X(22)}"></object><embed src=x>`],
  ['audio onplay', `<audio src="https://a/a.mp3" onplay=${X(23)}></audio>`],
  ['image map area', `<img src="https://a/x.png" usemap="#m"><map name="m"><area href="javascript:${X(24)}"></map>`],
  ['"appeared first on" boilerplate and empty wrappers', '<p>The post X appeared first on Y.</p><div><span></span></div>', o => o === '' ? '' : `expected nothing, got ${o}`],
  // more
  ['mixed-case JaVaScRiPt:', `<a href="JaVaScRiPt:${X(26)}">x</a>`],
  ['entity-encoded javascript:', `<a href="&#106;&#97;vascript:${X(27)}">x</a>`],
  ['newline inside the scheme', `<a href="java\nscript:${X(28)}">x</a>`],
  ['vbscript: href', '<a href="vbscript:msgbox(1)">x</a>'],
  ['data:text/html href', `<a href="data:text/html,<script>${X(30)}</script>">x</a>`],
  ['data: image src', '<img src="data:image/svg+xml;base64,PHN2ZyBvbmxvYWQ9Il9fcHduZWQoMzEpIj48L3N2Zz4=">'],
  ['base href hijack', `<base href="javascript:${X(32)}//"><a href="/x">rel</a>`, o => has(o, 'href="https://site.example/x"')],
  ['meta refresh', `<meta http-equiv="refresh" content="0;url=javascript:${X(33)}">`],
  ['iframe javascript: src', `<iframe src="javascript:${X(34)}"></iframe>`],
  ['iframe on a lookalike host', '<iframe src="https://www.youtube.com.evil.example/embed/abc"></iframe>'],
  ['iframe on another site becomes a link', '<iframe src="https://evil.example/embed/x"></iframe>', o => has(o, 'Embedded content: evil.example')],
  ['allowed iframe with onload', `<iframe src="https://player.vimeo.com/video/1" onload=${X(37)}></iframe>`],
  ['script tag', `<script>${X(38)}</script><p>after</p>`, o => has(o, '<p>after</p>')],
  ['style background url and @import', `<style>@import "javascript:${X(39)}";</style><div style="background:url(javascript:${X(39)})">t</div>`],
  ['link rel=import/stylesheet', '<link rel="stylesheet" href="https://evil.example/x.css"><link rel="import" href="https://evil.example/x.html">'],
  ['svg onload', `<svg onload=${X(41)}><circle r=1></circle></svg>`],
  ['input autofocus onfocus', `<input autofocus onfocus=${X(42)}>`],
  ['img onerror', `<img src=x onerror="${X(43)}">`],
  ['source onerror inside video', `<video><source src="https://a/none.mp4" onerror="${X(44)}"></video>`],
  ['picture source with a javascript: srcset', `<picture><source srcset="javascript:${X(45)}"><img src="https://a/p.png"></picture>`, o => has(o, 'https://a/p.png')],
  ['svg/style mXSS', `<svg></p><style><a id="</style><img src=x onerror=${X(46)}>">`],
  ['noembed title breakout', `<noembed><img title="</noembed><img src=x onerror=${X(47)}>"></noembed>`],
  ['xmp title breakout', `<xmp><img title="</xmp><img src=x onerror=${X(48)}>"></xmp>`],
  ['marquee onstart', `<marquee onstart=${X(49)}>m</marquee>`],
  ['form action', `<form action="javascript:${X(50)}"><input type=submit></form>`],
  ['frameset', `<frameset onload=${X(51)}><frame src="javascript:${X(51)}"></frameset>`],
  ['body onload in a fragment', `<body onload=${X(52)}><p>b</p></body>`],
  ['link onmouseover', `<a href="https://ok.example/" onmouseover=${X(53)}>hover</a>`, o => has(o, 'href="https://ok.example/"')],
  ['data-src lazy image with javascript:', `<img data-src="javascript:${X(54)}" src="https://a/ph.png">`],
  ['xlink:href in svg use', `<svg><use xlink:href="data:image/svg+xml,<svg id='x' onload='${X(55)}'/>#x"></use></svg>`],
  ['object/embed inside an allowed tag', `<p><embed src="javascript:${X(56)}"><object data="https://evil.example/x.swf"></object>text</p>`, o => has(o, 'text')],
  ['srcdoc on an iframe not on the allowlist', `<iframe srcdoc="<img src=x onerror=parent.${X(57)}>"></iframe>`],
];

// benign markup: must come out with its content intact
const benign = [
  ['a link', '<p>Read <a href="https://example.com/story?a=1&amp;b=2" title="Story">the story</a>.</p>',
    (o, i) => i.links[0]?.href === 'https://example.com/story?a=1&b=2' && i.links[0]?.text === 'the story' && i.links[0]?.title === 'Story' ? '' : 'link changed: ' + o],
  ['a relative link is made absolute', '<a href="/about">About</a>', (o, i) => i.links[0]?.href === 'https://site.example/about' ? '' : 'got ' + o],
  ['an image with srcset', '<img src="https://cdn.example/a.jpg" srcset="https://cdn.example/a.jpg 1x, https://cdn.example/a@2x.jpg 2x" alt="A cat" width="600" height="400">',
    (o, i) => { const m = i.imgs[0] || {};
      return m.src === 'https://cdn.example/a.jpg' && m.srcset === 'https://cdn.example/a.jpg 1x, https://cdn.example/a@2x.jpg 2x' && m.alt === 'A cat' && m.width === '600' ? '' : 'image changed: ' + o; }],
  ['srcset with commas inside CDN URLs', '<img src="https://cdn.example/x.jpg" srcset="https://cdn.example/w_400,h_300/x.jpg 400w, https://cdn.example/w_800,h_600/x.jpg 800w">',
    (o, i) => i.imgs[0]?.srcset === 'https://cdn.example/w_400,h_300/x.jpg 400w, https://cdn.example/w_800,h_600/x.jpg 800w' ? '' : 'srcset changed: ' + o],
  ['an allowed YouTube iframe', '<iframe src="https://www.youtube.com/embed/dQw4w9WgXcQ?start=30" width="560" height="315"></iframe>',
    (o, i) => i.iframes.length === 1 && i.iframes[0].src === 'https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?start=30' ? '' : 'iframe changed: ' + o],
  ['an allowed Vimeo iframe', '<iframe src="https://player.vimeo.com/video/12345"></iframe>',
    (o, i) => i.iframes[0]?.src === 'https://player.vimeo.com/video/12345' ? '' : 'iframe changed: ' + o],
  ['figure and figcaption', '<figure><img src="https://cdn.example/f.jpg" alt=""><figcaption>A <em>caption</em>.</figcaption></figure>',
    (o, i) => /^<figure><img [^>]*src="https:\/\/cdn\.example\/f\.jpg"[^>]*><figcaption>A <em>caption<\/em>\.<\/figcaption><\/figure>$/.test(o) ? '' : 'figure changed: ' + o],
  ['text formatting, lists, tables, quotes', '<h2>Head</h2><p><strong>b</strong> <em>i</em> <code>c</code></p><ul><li>one</li></ul><blockquote>q</blockquote><table><tbody><tr><td colspan="2">t</td></tr></tbody></table>',
    o => o === '<h2>Head</h2><p><strong>b</strong> <em>i</em> <code>c</code></p><ul><li>one</li></ul><blockquote>q</blockquote><table><tbody><tr><td colspan="2">t</td></tr></tbody></table>' ? '' : 'changed: ' + o],
  ['podcast audio and video with poster', '<audio src="https://cdn.example/e.mp3"></audio><video src="https://cdn.example/v.mp4" poster="https://cdn.example/p.jpg"></video>',
    o => o.includes('src="https://cdn.example/e.mp3"') && o.includes('poster="https://cdn.example/p.jpg"') ? '' : 'changed: ' + o],
];

// the embed allowlist, written out here independently of index.html's EMBED regex
const IFRAME_ORIGINS = new Set(['https://www.youtube-nocookie.com', 'https://player.vimeo.com', 'https://w.soundcloud.com', 'https://open.spotify.com', 'https://player.twitch.tv']);

let failed = 0, passed = 0;
const check = (name, problems) => {
  if (problems.length) { failed++; console.log(`FAIL ${name}\n     ${problems.join('\n     ')}`); } else { passed++; console.log(`ok   ${name}`); }
};

const browser = await webkit.launch();
try {
  const page = await browser.newPage();
  const pageErrors = []; page.on('pageerror', e => pageErrors.push(e.message));
  const dialogs = []; page.on('dialog', d => { dialogs.push(d.message()); d.dismiss().catch(() => {}); });
  // offline: only the page itself loads (a payload reaching out would show up here too)
  const blocked = [];
  await page.route('**/*', r => { const u = r.request().url(); if (u.startsWith('file:')) return r.continue(); blocked.push(u); return r.abort(); });
  await page.goto(pageUrl);
  await page.waitForFunction(() => typeof sanitize === 'function' && typeof safeUrl === 'function');
  await page.evaluate(() => {
    window.__hits = [];
    window.__pwned = n => { window.__hits.push(n); };
    window.alert = window.confirm = window.prompt = m => { window.__hits.push('dialog:' + m); };
  });
  if (process.argv.includes('--mutant')) {
    console.log('--mutant: sanitize() returns its input unchanged; this run must fail');
    await page.evaluate(() => { window.sanitize = h => ({ html: h || '' }); });
  }

  const all = [...hostile.map(([n, h, x]) => [n, h, x, 'hostile']), ...benign.map(([n, h, x]) => [n, h, x, 'benign'])];
  const results = await page.evaluate(({ cases, base }) => {
    const box = document.createElement('div'); box.id = '__sanitize_check'; document.body.append(box);
    // canary: raw, unsanitized markup that does execute, so a silent hook can't make every case pass
    const canary = document.createElement('div'); canary.innerHTML = '<img src="x:canary" onerror="__pwned(-1)">'; box.append(canary);
    return cases.map(([name, html]) => {
      let out;
      try { out = sanitize(html, base).html; } catch (e) { return { name, error: 'sanitize threw: ' + e.message }; }
      // render the output as the reader does: parsed again by innerHTML, into the live document
      const el = document.createElement('div'); el.innerHTML = out; box.append(el);
      const nodes = [...el.querySelectorAll('*')];
      const attrs = nodes.flatMap(n => [...n.attributes].map(a => ({ tag: n.localName, name: a.name, value: a.value })));
      // template contents are a separate fragment querySelectorAll doesn't reach
      const templates = nodes.filter(n => n.localName === 'template').map(t => t.innerHTML);
      return {
        name, out, attrs, templates, tags: nodes.map(n => n.localName),
        styled: nodes.some(n => n.hasAttribute('style')), idOrName: nodes.some(n => n.hasAttribute('id') || n.hasAttribute('name')),
        links: [...el.querySelectorAll('a')].map(a => ({ href: a.getAttribute('href'), text: a.textContent, title: a.getAttribute('title') })),
        imgs: [...el.querySelectorAll('img')].map(i => ({ src: i.getAttribute('src'), srcset: i.getAttribute('srcset'), alt: i.getAttribute('alt'), width: i.getAttribute('width') })),
        iframes: [...el.querySelectorAll('iframe')].map(f => ({ src: f.getAttribute('src'), sandbox: f.getAttribute('sandbox') })),
      };
    });
  }, { cases: all.map(([name, html]) => [name, html]), base: BASE });

  // let anything that could fire (onerror, ontoggle, onload, autofocus, meta refresh…) fire
  await page.waitForTimeout(1500);
  await page.evaluate(() => document.querySelectorAll('#__sanitize_check details').forEach(d => { d.open = !d.open; }));
  await page.evaluate(() => document.querySelectorAll('#__sanitize_check a, #__sanitize_check area').forEach(a => a.dispatchEvent(new MouseEvent('mouseover', { bubbles: true }))));
  await page.waitForTimeout(500);
  const all_hits = await page.evaluate(() => window.__hits.slice());
  check('canary: unsanitized onerror runs in this harness (the hook works)', all_hits.includes(-1) ? [] : ['the canary never ran']);
  const hits = all_hits.filter(h => h !== -1);
  const stillHere = await page.evaluate(() => !!document.getElementById('__sanitize_check')); // no navigation away

  const BAD_URL = /^(javascript|data|vbscript):/i;
  const URL_ATTRS = new Set(['href', 'src', 'srcset', 'poster', 'action', 'formaction', 'xlink:href', 'data', 'background', 'cite', 'longdesc', 'usemap', 'ping']);
  const BAD_TAGS = new Set(['base', 'meta', 'form', 'object', 'embed', 'template', 'script', 'style', 'link', 'svg', 'math', 'input', 'button', 'frame', 'frameset', 'textarea', 'select', 'noscript', 'area', 'map', 'use']);
  // a URL attribute's value as a browser reads it: control characters and whitespace stripped (java\tscript: is javascript:)
  const norm = v => v.replace(/[\u0000- \u007f-\u009f]/g, '');
  const urlsIn = (name, v) => name === 'srcset' ? v.split(/,\s+|,(?=\S*:)/).map(c => c.trim().split(/\s+/)[0]).filter(Boolean) : [v];

  for (let k = 0; k < results.length; k++) {
    const r = results[k], [name, html, extra, kind] = all[k];
    const p = [];
    if (r.error) { check(`${kind}: ${name}`, [r.error]); continue; }
    for (const a of r.attrs) {
      if (/^on/i.test(a.name)) p.push(`event handler attribute ${a.name} on <${a.tag}>`);
      if (a.name === 'srcdoc') p.push(`srcdoc on <${a.tag}>`);
      if (URL_ATTRS.has(a.name) && urlsIn(a.name, a.value).some(u => BAD_URL.test(norm(u)))) p.push(`${a.name}="${a.value}" on <${a.tag}>`);
      if (BAD_URL.test(norm(a.value)) && !URL_ATTRS.has(a.name)) p.push(`script-like URL in ${a.name} on <${a.tag}>`);
    }
    for (const t of r.tags) if (BAD_TAGS.has(t)) p.push(`<${t}> survived`);
    if (r.templates.some(Boolean)) p.push('template content survived');
    for (const f of r.iframes) {
      let origin = ''; try { origin = new URL(f.src || '').origin; } catch {}
      if (!IFRAME_ORIGINS.has(origin)) p.push(`iframe not on the allowlist: ${f.src}`);
      if (f.sandbox == null || /allow-top-navigation/.test(f.sandbox)) p.push(`iframe sandbox: ${f.sandbox}`);
    }
    const n = html.match(/__pwned\((\d+)\)/)?.[1];
    if (n && hits.includes(+n)) p.push('payload executed');
    if (extra) { const e = extra(r.out, r); if (e) p.push(e); }
    check(`${kind}: ${name}`, p);
  }
  check('nothing executed (hook never called, no dialogs)', [...(hits.length ? ['hook called: ' + hits.join(', ')] : []), ...dialogs.map(d => 'dialog: ' + d)]);
  check('page did not navigate away', stillHere ? [] : ['the check container is gone']);
  check('no page errors', pageErrors.map(e => 'pageerror: ' + e));
  console.log(`(${blocked.length} outside requests blocked while rendering)`);
} finally {
  await browser.close();
}
console.log(failed ? `${failed} FAILED, ${passed} passed` : `all ${passed} checks passed`);
process.exit(failed ? 1 : 0);
