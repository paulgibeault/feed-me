#!/usr/bin/env python3
"""Asserts the audio self-test's results (FeedMe/SelfTest.swift), read from its console log.

    python3 ios/scripts/check-selftest.py "$WORK/console.log" [--network]

selftest-sim.sh runs this after the `SELFTEST done` line; it can also be run on a saved log. Each step logs
`SELFTEST <step> page=<json> native=<Swift dictionary>` or `SELFTEST <step> <json>`. Exits non-zero if a step is
missing, a result is wrong, or any local step's output contains FAILED.

By default the run needs no internet (#46): the fetch and https steps use the self-test's own servers (feedme.localhost
answers https), and the app's no-internet mode must have been on; the addresses it refused are listed.
--network (NETWORK=1 selftest-sim.sh, the internet smoke test): the fetch-net and https-net steps on real sites (NPR,
the starter feeds, the old built-in http feeds, httpbin, httpforever, acast) are asserted too, except that one
third-party feed being down or rate-limiting (gamespot's 404, idahopress's 429) prints `WARN (network)` instead.
"""
import json
import re
import sys

log = open(sys.argv[1], errors='replace').read()
NETWORK = '--network' in sys.argv[2:]
bad, warn = [], []


def check(ok, what):
    if not ok:
        bad.append(what)


def net(ok, what):
    if not ok:
        warn.append(what)


def raw(step):
    m = re.search(r'SELFTEST ' + re.escape(step) + r' (.*)', log)
    return m.group(1) if m else None


def js(step):
    """A step logged as one JSON value."""
    r = raw(step)
    if r is None:
        return None
    try:
        return json.loads(r)
    except ValueError:
        return {'unparsed': r}


def player(step):
    """A player step: (page JSON, native state) or ({}, {}) when missing."""
    r = raw(step)
    if r is None:
        return {}, {}
    m = re.match(r'page=(\{.*\}) native=\[(.*)\]\s*$', r)
    if not m:
        return {'unparsed': r}, {}
    page = json.loads(m.group(1))
    # Swift's dictionary description: ["key": value, …]; keep the scalars we need
    native = {k: v for k, v in re.findall(r'"(\w+)": ("[^"]*"|[-\d.e]+|true|false)', m.group(2))}
    native = {k: (v.strip('"') if v.startswith('"') else v == 'true' if v in ('true', 'false') else float(v)) for k, v in native.items()}
    return page, native


STEPS = ['start', 'playing', 'paused-by-remote', 'resumed-by-remote', 'skipped-30', 'after-reload', 'ended', 'play-again',
         'sleep-timer', 'closed']
for s in STEPS + ['fetch', 'https', 'download', 'curate']:
    check(raw(s) is not None, f'{s}: step logged')
check(re.search(r'SELFTEST done', log), 'done: the self-test finished')
for s in STEPS + ['download', 'curate']:  # local steps: no FAILED anywhere
    r = raw(s)
    check(r is None or 'FAILED' not in r, f'{s}: reports FAILED: {(r or "")[:200]}')
# steps that log `SELFTEST <step> ok` or `SELFTEST <step> FAILED …` (#42 AVKit's buttons, #45 the widget)
for s in ['avkit-pause', 'avkit-play', 'widget-pause'] + ['handoff-' + x for x in (  # #45: Pocket Handoff, the session
        'setup', 'control-center', 'cycle1', 'cycle2', 'cycle3', 'interruption', 'webkit-took-session', 'airpods-out',
        'media-reset', 'web-pip-allowed', 'web-pip-frames', 'web-pip-unpaired-bg', 'web-pip-kept', 'web-pip-restore', 'web-pip-late')]:
    r = raw(s)
    check(r is not None and r.startswith('ok'), f'{s}: {(r or "not logged")[:200]}')

# downloading the episode first: it then plays from the file
d = js('download') or {}
check((d.get('episode') or {}).get('state') == 'done', f"download: the episode downloaded ({d.get('episode')})")
check(d.get('htmlPage') == 'Not an audio file' and d.get('htmlListed') == 0, 'download: a web page in place of audio is refused, not listed')
check(d.get('audioAsText') == 'done', 'download: audio served as text/plain is recognised and kept')

pl, pn = player('playing')
pr, prn = player('paused-by-remote')
rs, rsn = player('resumed-by-remote')
sk, _ = player('skipped-30')
ar, arn = player('after-reload')
en, enn = player('ended')
pa, _ = player('play-again')
sl, sln = player('sleep-timer')
cl, _ = player('closed')

check(pl.get('native') is True and pl.get('el') == 'NativeAudio', 'playing: native audio in use')
check(pl.get('id') == 'selftest' and pl.get('paused') is False and pl.get('btn') == 'Pause' and pl.get('mini') is True
      and pn.get('paused') is False and pl.get('t', 0) >= 2, f'playing: playing from 0:02, Pause shown ({pl})')
check(pn.get('local') is True, 'playing: from the downloaded file')
check(pr.get('paused') is True and pr.get('btn') == 'Play' and prn.get('paused') is True, 'paused-by-remote: the AirPods click paused it, page shows Play')
check(rs.get('paused') is False and rs.get('btn') == 'Pause' and rsn.get('paused') is False and rs.get('t', 0) >= pr.get('t', 1e9),
      'resumed-by-remote: resumed from where it paused')
check(sk.get('t', 0) >= rs.get('t', 1e9) + 25, f"skipped-30: moved on ~30 s ({rs.get('t')} -> {sk.get('t')})")
# the page's own storage must outlive the reload (feeds and the episode it was playing): when it doesn't, the steps
# below fail as a side effect. WebKit's tracking prevention deleted it once (WebViewController.keepDevPageStorage).
check('SELFTEST tracking-prevention off' in log,
      f"tracking-prevention: off for the served page ({raw('tracking-prevention') or 'not logged'})")
check(ar.get('ready') is True and ar.get('feeds', -1) == sk.get('feeds', -2) and ar.get('playingSetting') == 'selftest',
      f"after-reload: the page's storage was kept (feeds {sk.get('feeds')} -> {ar.get('feeds')}, "
      f"playing {sk.get('playingSetting')} -> {ar.get('playingSetting')}, ready {ar.get('ready')})")
check(ar.get('id') == 'selftest' and ar.get('paused') is False and ar.get('btn') == 'Pause' and arn.get('paused') is False,
      'after-reload: still playing after the page reloaded, Pause shown')
check(ar.get('t', 0) >= sk.get('t', 1e9), f"after-reload: position kept ({sk.get('t')} -> {ar.get('t')})")
check(en.get('done') is True and en.get('paused') is True and en.get('btn') == 'Play' and en.get('t', 0) >= (en.get('d') or 1e9) - 3,
      f'ended: played to the end, marked done ({en})')
check(en.get('dl') is None, 'ended: finishing removed the downloaded file')
check(pa.get('paused') is False and pa.get('t', 1e9) < 10, f"play-again: started over from the beginning (t={pa.get('t')})")
check(sl.get('paused') is True and sln.get('paused') is True, 'sleep-timer: the native sleep timer paused it')
check(cl.get('id') is None and cl.get('mini') is False, 'closed: the mini player closed')

c = js('curate') or {}
saved = c.get('saved') or {}
check(c.get('newest') == 'done' and c.get('older') is None, f"curate: auto-downloaded the newest episode only ({c.get('newest')}, {c.get('older')})")
check(saved.get('offline') is True and saved.get('pictures', 0) >= 1, f'curate: the teaser article saved in full with its picture ({saved})')
check(isinstance(c.get('pictureDisplays'), int) and c.get('pictureDisplays') > 0, f"curate: the saved picture displays ({c.get('pictureDisplays')})")
check(c.get('afterPlayed') is None and c.get('nextUnplayed') == 'done', 'curate: a played episode is cleared, the next unplayed one downloads')
check(c.get('testFilesLeft') == 0, 'curate: downloads whose episode is gone are removed')
check(c.get('overLimitStarted') is False, 'curate: nothing new starts over the space limit')

ONLY_HTTP = "This site only works over http, which the app doesn't allow"


def downloaded(v):
    """A download result 'state p [error]': finished, or under way (bytes arriving) over https."""
    m = re.match(r'(done|progress) ([\d.e-]+)', str(v))
    return bool(m) and (m.group(1) == 'done' or float(m.group(2)) > 0)


def fetch_and_https(fs, hs, check, site):
    """The fetch and https steps: the app's own fetch, a refresh, and http addresses asked for over https.
    `check` asserts; `site` is for results that hang on one third-party site (a warning with NETWORK=1)."""
    f = js(fs) or {}
    check(isinstance(f.get('feed'), dict) and f['feed'].get('app') is True and f['feed'].get('result', 0) > 0, f"{fs}: a feed through the app ({f.get('feed')})")
    check(isinstance(f.get('page'), dict) and f['page'].get('result') is True, f"{fs}: a page through the app ({f.get('page')})")
    check(f.get('missing') == 'HTTP 404', f"{fs}: a missing page is a 404 ({f.get('missing')})")
    site(not f.get('failed') and f.get('refreshed') == f.get('feeds') and f.get('feeds', 0) > 0, f"{fs}: refresh of every feed ({f.get('refreshed')} of {f.get('feeds')}; {f.get('failed')})")
    h = js(hs) or {}
    for u, v in (h.get('feeds') or {}).items():
        site('FAILED' not in v and not v.endswith(' 0 items'), f'{hs}: {u}: {v}')
    check(h.get('feeds'), f'{hs}: http feeds read')
    check(str(h.get('finalUrl', '')).startswith('https://'), f"{hs}: an http feed is fetched over https ({h.get('finalUrl')})")
    check(str(h.get('redirect', '')).startswith('200 https://'), f"{hs}: a redirect to http is followed over https ({h.get('redirect')})")
    check(str(h.get('httpPicture', '')).endswith('https://') and not str(h.get('httpPicture', '')).startswith('0 '), f"{hs}: an http picture loads over https ({h.get('httpPicture')})")
    check(str(h.get('picture', '')).startswith('feedme-img://'), f"{hs}: image.save over https ({h.get('picture')})")
    check(h.get('episodes') and all(str(e).startswith('loadedmetadata https://') for e in h['episodes']), f"{hs}: http episodes play over https ({h.get('episodes')})")
    check(downloaded(h.get('download')), f"{hs}: an http episode downloads over https ({h.get('download')})")
    check(h.get('httpOnly') == ONLY_HTTP, f"{hs}: an http-only site is refused plainly ({h.get('httpOnly')})")
    check(h.get('httpOnlyPage') == ONLY_HTTP, f"{hs}: …and the page's fetch says so ({h.get('httpOnlyPage')})")
    check(h.get('toHttps') == ['https://example.com/a.jpg', 'http://127.0.0.1:8/x', 'http://mac.local/x', 'http://localhost/x'],
          f"{hs}: toHttps upgrades internet addresses only ({h.get('toHttps')})")
    check(h.get('reader') == '<img src="https://httpbin.org/image/png" srcset="https://a.com/1.jpg 1x, http://192.168.1.2/2.jpg 2x"><video poster="https://b.org/p.jpg"></video>',
          f"{hs}: the reader's pictures go over https ({h.get('reader')})")
    check(ONLY_HTTP in str(h.get('episodeHttpOnly', '')), f"{hs}: an http-only episode says why it can't play ({h.get('episodeHttpOnly')})")


# the local servers: everything asserted
fetch_and_https('fetch', 'https', check, check)
f = js('fetch') or {}
check(f.get('articles', 0) >= 6, f"fetch: the self-test's feeds' articles stored ({f.get('articles')})")

if NETWORK:
    # the internet: asserted, but a third-party feed that is down or rate-limited (the old built-in http feeds, the
    # starter feeds) is a warning, not an app regression
    for s in ('fetch-net', 'https-net'):
        check(raw(s) is not None, f'{s}: step logged (NETWORK=1)')
    fetch_and_https('fetch-net', 'https-net', check, net)
else:
    # no-internet mode: on, and what the app tried to reach is listed (refused, as with no network)
    check('SELFTEST offline mode' in log, 'offline: the no-internet mode was on (FEEDME_OFFLINE=1)')
    check(raw('fetch-net') is None, 'offline: no internet steps ran')
    hosts = re.findall(r'SELFTEST offline-blocked (\S+)', log)
    print(f"offline: {len(hosts)} requests off this machine refused" + (f" ({', '.join(sorted(set(hosts)))})" if hosts else ''))

for w in warn:
    print('WARN (network) ' + w)
print('audio self-test checks: ' + ('all passed' if not bad else 'FAILED: ' + '; '.join(bad))
      + (f' ({len(warn)} network warnings)' if warn else ''))
sys.exit(1 if bad else 0)
