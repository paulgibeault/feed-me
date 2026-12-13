#!/usr/bin/env python3
"""Checks site/ before publishing: every page's tags are balanced, every link to a page of the site or an anchor
(#id, page.html#id) resolves, the support page keeps Home Assistant's redirect_uri link, and no page has an email
address. Prints the outside links for a look. Exits non-zero on a problem.
Usage: scripts/check-site.py"""
import html.parser, os, re, sys

SITE = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'site')
VOID = {'meta', 'link', 'br', 'img', 'input', 'hr', 'source', 'area', 'base', 'col', 'embed', 'param', 'track', 'wbr'}
SVG_EMPTY = {'path', 'circle', 'rect', 'stop'}


class Page(html.parser.HTMLParser):
    def __init__(self):
        super().__init__(); self.stack, self.ids, self.links, self.errors = [], set(), [], []

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if 'id' in a: self.ids.add(a['id'])
        if tag == 'a' and a.get('href') is not None: self.links.append(a['href'])
        if tag not in VOID: self.stack.append((tag, self.getpos()[0]))

    def handle_startendtag(self, tag, attrs):
        a = dict(attrs)
        if 'id' in a: self.ids.add(a['id'])

    def handle_endtag(self, tag):
        if tag in VOID: return
        if self.stack and self.stack[-1][0] == tag: self.stack.pop()
        else: self.errors.append(f'line {self.getpos()[0]}: </{tag}> closes {self.stack[-1] if self.stack else "nothing"}')


pages, problems, outside = {}, [], set()
for f in sorted(os.listdir(SITE)):
    if not f.endswith('.html'): continue
    text = open(os.path.join(SITE, f), encoding='utf-8').read()
    p = Page(); p.feed(text); p.close()
    pages[f] = (p, text)
    problems += [f'{f}: {e}' for e in p.errors]
    problems += [f'{f}: <{t}> from line {n} never closed' for t, n in p.stack if t not in SVG_EMPTY]
    for m in re.finditer(r'[\w.+-]+@[\w-]+\.[\w.]+', re.sub(r'<script[\s\S]*?</script>', '', text)):
        problems.append(f'{f}: email address {m.group(0)}')
for f, (p, text) in pages.items():
    for href in p.links:
        if re.match(r'(https?:|mailto:)', href): outside.add(href); continue
        page, _, anchor = href.partition('#')
        target = f if page == '' else 'index.html' if page in ('./', '.') else page
        if target not in pages: problems.append(f'{f}: link to missing page {href}'); continue
        if anchor and anchor not in pages[target][0].ids: problems.append(f'{f}: link to missing anchor {href}')
if '<link rel="redirect_uri" href="feedme://auth-callback">' not in pages['index.html'][1][:600]:
    problems.append('index.html: the redirect_uri link is missing or not near the top (Home Assistant reads the first 10 kB)')
print('pages:', ', '.join(pages))
print('outside links:', *sorted(outside), sep='\n  ')
print('site checks: ' + ('all passed' if not problems else 'FAILED\n  ' + '\n  '.join(problems)))
sys.exit(1 if problems else 0)
