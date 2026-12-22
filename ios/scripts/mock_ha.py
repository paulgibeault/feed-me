#!/usr/bin/env python3
"""A tiny stand-in for Home Assistant's auth and WebSocket APIs, for the app's sign-in self-test (authtest-sim.sh) and
the sync test (scripts/check-sync.mjs).

Serves, on plain http:
  GET  /auth/providers             what the app checks before connecting
  GET  /auth/authorize             no sign-in form: checks the client_id page declares the redirect (as HA's indieauth.py
                                   does: first 10 kB, <link rel="redirect_uri">), then redirects to it with a code. If it
                                   doesn't, the page stays open saying "Invalid redirect URI" (real HA shows its login
                                   form and says so after the password), so the sheet ends only when it is cancelled
  POST /auth/login_flow            as in HA: checks only the client_id's form, never the redirect (that comes after the
                                   password), so it answers every candidate with the same login form
  DELETE /auth/login_flow/<id>     "Flow aborted"
  GET  /local/feed-me/             the HA-local client_id page (a copy of site/index.html): declares the feedme:// redirect
  POST /auth/token                 authorization_code (with PKCE) and refresh_token grants; refresh needs the token's
                                   own client_id, as in HA
  POST /auth/revoke
  GET  /api/websocket              auth, auth/current_user, frontend/get|set_user_data, get|set_system_data,
                                   get_states (the people), get_services, todo/item/list, call_service
  POST /api/config/config_entries/flow[/<id>]   bearer-checked REST, admins only, as in HA: the Local To-do config flow
                                   that makes the Home feed's list (todo.home_feed)

The Home feed (#67): todo.home_feed is a Local To-do list (missing until an admin's Feed Me makes it, or a reset
gives it), which every user may read and write, as in HA: todo/item/list, and call_service todo.add_item,
update_item and remove_item (item: a uid or a summary, or a list of them for remove_item). The people are person
entities (get_states), each with a user id and device trackers; notify.mobile_app_<tracker> exists for the owner's
and Ben's phones only (Sam's tracker has no notify service; the guest has no account). Every call_service is in the
call log (/mock/state "calls": user, domain, service, data, target); a notify service that doesn't exist is an error.
  GET  /mock/state                 what happened, for the test to check
  GET  /mock/refresh?fail=STATUS   refresh_token grants answer STATUS with a plain-text body, as HA's IP ban or a proxy
                                   does (no invalid_grant); empty: they work again. Leaves the log alone (#59, G9).
  GET  /mock/keys?user=U[&key=K]   a user's user data keys with their sizes in bytes; with key, that key's value
  GET  /mock/config?offline=1|0    offline=1: like an HA firewalled from the internet, it can't fetch any client_id page
                                   but its own (/local/feed-me/); clears the log. Also takes the sync test's switches
                                   (scripts/check-sync.mjs), each optional; an empty value turns one off:
         max_msg=BYTES             the cap on one WebSocket message from the page (default 4 MiB, as HA; 0: none). Over
                                   it the socket closes with 1009 ("message too big"), as HA does. HA counts it after
                                   decompression; this mock speaks no permessage-deflate, so the frame is the message.
                                   As in HA, frontend/set_user_data has no size check of its own.
         down=1|USER_ID            1: every WebSocket is closed at once and new ones are refused (HA unreachable); a
                                   user id: that user's sockets are closed at once, and again as soon as they sign in
         drop=1                    closes the WebSockets open now (once; new ones work)
         drop_on=TYPE              closes the socket, unanswered, when a command of this type arrives (until cleared)
         hang=all|USER_ID          all: WebSocket upgrades get no answer; a user id: that user's commands get no answer
         delay=TYPE:MS[,...]       answers commands of this type MS milliseconds late
         fail=TYPE[,TYPE]          answers commands of these types with an error
  POST /mock/reset                 forgets every switch, the log and the counts. Body (JSON, optional):
                                   {"users": {USER_ID: feed_me doc or null}, "system": doc or null, "todo": [items] or
                                   null}; users not named go back to their start (the owner's profile has one feed, the
                                   others are empty); without "todo" the Home feed's list is missing

Users: the owner u1 ("Test Person", admin; every token from the sign-in flow is theirs), Ben u2 and Sam u3 (neither
is an admin), each with their own user data. As in HA, frontend/set_system_data needs an admin and
frontend/get_system_data doesn't. The fixed access tokens tok-u1, tok-u2 and tok-u3 never expire, for
tests that skip the sign-in flow.

Usage: mock_ha.py PORT [--expires-in SECONDS] [--max-msg BYTES]
A refresh token "legacy-rt" exists from the start, issued to client_id http://127.0.0.1:PORT/ (the web app's own
sign-in, as the migration copies it over).
"""
import base64, hashlib, json, secrets, socket, struct, sys, threading, time, urllib.request
from html.parser import HTMLParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlencode, urlparse

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8323
EXPIRES = int(sys.argv[sys.argv.index('--expires-in') + 1]) if '--expires-in' in sys.argv else 1800
MAX_MSG = int(sys.argv[sys.argv.index('--max-msg') + 1]) if '--max-msg' in sys.argv else 4 * 1024 * 1024
ME = f'http://127.0.0.1:{PORT}'
lock = threading.Lock()
USERS = {
    'u1': {'id': 'u1', 'name': 'Test Person', 'is_admin': True},  # the owner
    'u2': {'id': 'u2', 'name': 'Ben', 'is_admin': False},
    'u3': {'id': 'u3', 'name': 'Sam', 'is_admin': False},
}
FIXED = {'tok-' + u: u for u in USERS}  # test tokens: never expire
HOME = 'todo.home_feed'
PEOPLE = [  # person entities, as get_states has them
    {'entity_id': 'person.test_person', 'state': 'home', 'attributes': {
        'friendly_name': 'Test Person', 'user_id': 'u1', 'device_trackers': ['device_tracker.test_phone'], 'id': 'test_person'}},
    {'entity_id': 'person.ben', 'state': 'home', 'attributes': {
        'friendly_name': 'Ben', 'user_id': 'u2', 'device_trackers': ['device_tracker.bens_iphone'], 'id': 'ben'}},
    {'entity_id': 'person.sam', 'state': 'not_home', 'attributes': {
        'friendly_name': 'Sam', 'user_id': 'u3', 'device_trackers': ['device_tracker.sams_tablet'], 'id': 'sam'}},
    {'entity_id': 'person.guest', 'state': 'unknown', 'attributes': {'friendly_name': 'Guest', 'device_trackers': [], 'id': 'guest'}},
]
NOTIFY = {'mobile_app_test_phone', 'mobile_app_bens_iphone', 'persistent_notification'}


def conf0():
    return {'max_msg': MAX_MSG, 'down': '', 'drop_on': '', 'hang': '', 'delay': {}, 'fail': set()}


def seed():
    return {'u1': {'feed_me': {'v': 1, 'at': 1, 'gone': {}, 'stars': {}, 'feeds': [
        {'id': 'mockfeed', 'url': ME + '/feed.xml', 'title': 'Mock HA feed', 'folder': '', 'siteUrl': '', 'at': 1}]}},
        'u2': {}, 'u3': {}}


S = {
    'log': [],
    'codes': {},  # code -> {client_id, challenge}
    'refresh': {'legacy-rt': {'client_id': ME + '/', 'revoked': False}},
    'access': {},  # token -> (expiry, user id)
    'users': seed(),  # user id -> {key: value}
    'system_data': {},
    'todo': None,  # the Home feed's items, or None: no list yet
    'calls': [],  # every call_service: {user, domain, service, data, target}
    'offline': False,
    'flows': set(),
    'conf': conf0(),
    'socks': set(),  # the open WebSockets' handlers
    'counts': {},  # 'USER_ID TYPE' -> commands received
    'refresh_fail': 0,  # /mock/refresh: the status refresh_token grants get, 0: none
}


def log(*a):
    with lock:
        S['log'].append(' '.join(str(x) for x in a))


class Links(HTMLParser):
    def __init__(self):
        super().__init__(); self.found = []

    def handle_starttag(self, tag, attrs):
        d = dict(attrs)
        if tag == 'link' and d.get('rel') == 'redirect_uri' and d.get('href'):
            self.found.append(d['href'])


def redirect_ok(client_id, redirect_uri):
    c, r = urlparse(client_id), urlparse(redirect_uri)
    if c.scheme == r.scheme and c.netloc == r.netloc:
        return True
    if S['offline'] and not client_id.startswith(ME + '/'):
        log('client_id fetch failed (offline)', client_id)
        return False
    try:
        with urllib.request.urlopen(client_id, timeout=5) as resp:
            body = resp.read(10240)
    except Exception as e:
        log('client_id fetch failed', client_id, e)
        return False
    p = Links(); p.feed(body.decode(errors='replace'))
    return redirect_uri in p.found


def new_access(user='u1'):
    t = 'at-' + secrets.token_urlsafe(12)
    S['access'][t] = (time.time() + EXPIRES, user)
    return t


def user_of(token):
    """The user id a valid access token belongs to, else None."""
    if token in FIXED: return FIXED[token]
    exp, user = S['access'].get(token, (0, None))
    return user if exp > time.time() else None


def valid(token):
    return user_of(token) is not None


def kill(h):
    try: h.connection.shutdown(socket.SHUT_RDWR)
    except OSError: pass


def configure(q):
    """The sync test's switches (see the top of this file)."""
    c = S['conf']
    if 'max_msg' in q: c['max_msg'] = int(q['max_msg']) if q['max_msg'] else MAX_MSG
    if 'down' in q: c['down'] = q['down']
    for k in ('drop_on', 'hang'):
        if k in q: c[k] = q[k]
    if 'delay' in q: c['delay'] = {t: int(ms) for t, ms in (x.rsplit(':', 1) for x in q['delay'].split(',') if x)}
    if 'fail' in q: c['fail'] = {x for x in q['fail'].split(',') if x}
    for h in list(S['socks']):
        if c['down'] in ('1', getattr(h, 'user', None)) or q.get('drop') == '1': kill(h)
    return {**c, 'fail': sorted(c['fail'])}


class H(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *a):
        pass

    def send(self, code, body=b'', ctype='application/json', headers=()):
        if not isinstance(body, bytes):
            body = json.dumps(body).encode()
        self.send_response(code)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(body)))
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def form(self):
        n = int(self.headers.get('Content-Length') or 0)
        raw = self.rfile.read(n).decode()
        return raw, {k: v[0] for k, v in parse_qs(raw).items()}

    def bearer(self):
        a = self.headers.get('Authorization', '')
        return a[7:] if a.startswith('Bearer ') else ''

    def do_GET(self):
        u = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        if u.path == '/auth/providers':
            return self.send(200, {'providers': [{'name': 'Home Assistant Local', 'id': None, 'type': 'homeassistant'}]})
        if u.path == '/auth/authorize':
            cid, ru = q.get('client_id', ''), q.get('redirect_uri', '')
            if not redirect_ok(cid, ru):
                log('authorize refused', cid, ru)
                return self.send(200, b'<!doctype html><title>Home Assistant</title><p>Invalid redirect URI</p>', 'text/html')
            code = secrets.token_urlsafe(8)
            S['codes'][code] = {'client_id': cid, 'challenge': q.get('code_challenge')}
            log('authorize', cid, ru, 'pkce' if q.get('code_challenge') else 'no-pkce')
            return self.send(302, b'', 'text/plain', [('Location', ru + '?' + urlencode({'code': code, 'state': q.get('state', '')}))])
        if u.path == '/api/websocket' and self.headers.get('Upgrade', '').lower() == 'websocket':
            return self.websocket()
        if u.path == '/local/feed-me/':
            return self.send(200, b'<!doctype html><html><head><title>Feed Me</title>'
                             b'<link rel="redirect_uri" href="feedme://auth-callback"></head><body></body></html>', 'text/html')
        if u.path == '/mock/config':
            with lock:
                if 'offline' in q: S['offline'] = q['offline'] == '1'
                S['log'] = []
                conf = configure({k: v[0] for k, v in parse_qs(u.query, keep_blank_values=True).items()})
            return self.send(200, {'offline': S['offline'], **conf})
        if u.path == '/mock/refresh':
            with lock: S['refresh_fail'] = int(q.get('fail') or 0)
            return self.send(200, {'refresh_fail': S['refresh_fail']})
        if u.path == '/mock/state':
            with lock:
                return self.send(200, {'log': S['log'], 'user_data': S['users']['u1'],
                                       'users': {u: d.get('feed_me') for u, d in S['users'].items()},
                                       'system_data': S['system_data'], 'counts': S['counts'], 'open': len(S['socks']),
                                       'todo': S['todo'], 'calls': S['calls'],
                                       'revoked': [k for k, v in S['refresh'].items() if v['revoked']]})
        if u.path == '/mock/keys':  # one user's user data keys and their JSON sizes in bytes (?user=u1); ?key=K: that value
            with lock:
                d = S['users'].get(q.get('user', 'u1'), {})
                if 'key' in q: return self.send(200, {'value': d.get(q['key'])})
                return self.send(200, {k: len(json.dumps(v, separators=(',', ':')).encode()) for k, v in d.items()})
        if u.path == '/feed.xml':
            return self.send(200, b'<?xml version="1.0"?><rss version="2.0"><channel><title>Mock HA feed</title>'
                             b'<item><title>Hello from the mock</title><link>http://example.com/1</link><guid>m1</guid></item></channel></rss>',
                             'application/rss+xml')
        self.send(404, {'message': 'Not found'})

    def do_POST(self):
        u = urlparse(self.path)
        if u.path == '/mock/reset':
            n = int(self.headers.get('Content-Length') or 0)
            d = json.loads(self.rfile.read(n) or b'{}')
            with lock:
                for h in list(S['socks']): kill(h)
                S['conf'], S['log'], S['counts'], S['users'], S['calls'] = conf0(), [], {}, seed(), []
                S['todo'] = [dict(it) for it in d['todo']] if isinstance(d.get('todo'), list) else None
                for uid, v in (d.get('users') or {}).items():
                    S['users'][uid] = {} if v is None else {'feed_me': v}
                S['system_data'] = {'feed_me': d['system']} if d.get('system') else {}
            return self.send(200, {'ok': True})
        if u.path == '/auth/token':
            _, f = self.form()
            g = f.get('grant_type')
            if g == 'authorization_code':
                e = S['codes'].pop(f.get('code', ''), None)
                if not e or e['client_id'] != f.get('client_id'):
                    log('token code refused'); return self.send(400, {'error': 'invalid_request'})
                if e['challenge']:
                    v = f.get('code_verifier', '')
                    if base64.urlsafe_b64encode(hashlib.sha256(v.encode()).digest()).rstrip(b'=').decode() != e['challenge']:
                        log('token pkce refused'); return self.send(400, {'error': 'invalid_grant', 'error_description': 'Invalid code verifier'})
                rt = 'rt-' + secrets.token_urlsafe(12)
                S['refresh'][rt] = {'client_id': e['client_id'], 'revoked': False}
                log('token code', e['client_id'], 'pkce-ok' if e['challenge'] else 'no-pkce')
                return self.send(200, {'access_token': new_access(), 'refresh_token': rt, 'expires_in': EXPIRES, 'token_type': 'Bearer'})
            if g == 'refresh_token':
                if S['refresh_fail']:
                    log('token refresh refused with', S['refresh_fail'], '(plain text)')
                    return self.send(S['refresh_fail'], b'403: Forbidden', 'text/plain')
                r = S['refresh'].get(f.get('refresh_token', ''))
                if not r or r['revoked']:
                    log('token refresh refused (unknown or revoked)'); return self.send(400, {'error': 'invalid_grant'})
                if r['client_id'] != f.get('client_id'):
                    log('token refresh refused: client_id', f.get('client_id'), '!=', r['client_id']); return self.send(400, {'error': 'invalid_request'})
                log('token refresh', f.get('client_id'))
                return self.send(200, {'access_token': new_access(), 'expires_in': EXPIRES, 'token_type': 'Bearer'})
            return self.send(400, {'error': 'unsupported_grant_type'})
        if u.path == '/auth/login_flow':
            n = int(self.headers.get('Content-Length') or 0)
            d = json.loads(self.rfile.read(n) or b'{}')
            if not urlparse(d.get('client_id', '')).scheme.startswith('http'):
                return self.send(400, {'message': 'Invalid client id'})
            fid = secrets.token_hex(16); S['flows'].add(fid)
            log('login_flow', d.get('client_id'))
            return self.send(200, {'type': 'form', 'flow_id': fid, 'handler': d.get('handler'), 'step_id': 'init', 'errors': {},
                                   'data_schema': [{'type': 'string', 'name': 'username', 'required': True},
                                                   {'type': 'string', 'name': 'password', 'required': True}]})
        if u.path == '/auth/revoke':
            _, f = self.form()
            r = S['refresh'].get(f.get('token', ''))
            if r: r['revoked'] = True
            log('revoke', f.get('token', '')[:9])
            return self.send(200, b'', 'text/plain')
        if u.path.startswith('/api/'):
            n = int(self.headers.get('Content-Length') or 0)
            body = json.loads(self.rfile.read(n) or b'null')
            who = user_of(self.bearer())
            if not who:
                log('api 401', u.path); return self.send(401, {'message': 'Unauthorized'})
            log('api', u.path, json.dumps(body))
            if u.path.startswith('/api/config/') and not USERS[who]['is_admin']:  # HA: config flows are admin-only
                log('api 401 (not an admin)', who, u.path); return self.send(401, {'message': 'Unauthorized'})
            if u.path == '/api/config/config_entries/flow':
                if (body or {}).get('handler') != 'local_todo': return self.send(400, {'message': 'Invalid handler specified'})
                return self.send(200, {'flow_id': 'f1', 'type': 'form', 'step_id': 'user'})
            if u.path == '/api/config/config_entries/flow/f1':
                if (body or {}).get('todo_list_name') == 'Home Feed' and S['todo'] is None:
                    S['todo'] = []
                return self.send(200, {'type': 'create_entry', 'title': (body or {}).get('todo_list_name')})
        self.send(404, {'message': 'Not found'})

    def do_DELETE(self):
        u = urlparse(self.path)
        if u.path.startswith('/auth/login_flow/'):
            fid = u.path.rsplit('/', 1)[1]
            if fid in S['flows']:
                S['flows'].discard(fid); return self.send(200, {'message': 'Flow aborted'})
            return self.send(404, {'message': 'Invalid flow specified'})
        self.send(404, {'message': 'Not found'})

    # --- WebSocket (text frames only) ---
    def websocket(self):
        if S['conf']['down'] == '1':
            log('ws refused (down)'); return self.send(503, {'message': 'Unavailable'})
        while S['conf']['hang'] == 'all':  # no answer, like an HA that stopped responding
            time.sleep(0.05)
        key = self.headers['Sec-WebSocket-Key']
        acc = base64.b64encode(hashlib.sha1((key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').encode()).digest()).decode()
        self.send_response(101)
        self.send_header('Upgrade', 'websocket'); self.send_header('Connection', 'Upgrade')
        self.send_header('Sec-WebSocket-Accept', acc)
        self.end_headers()
        self.close_connection = True
        log('ws open, origin', self.headers.get('Origin'))
        with lock: S['socks'].add(self)
        try:
            self.ws_session()
        except OSError:
            pass
        finally:
            with lock: S['socks'].discard(self)

    def ws_session(self):
        self.ws_send({'type': 'auth_required', 'ha_version': 'mock'})
        user = None
        while True:
            m = self.ws_recv()
            if m is None:
                return
            if not user:
                user = m.get('type') == 'auth' and user_of(m.get('access_token', ''))
                if user and S['conf']['down'] == user:
                    log('ws closed (down for', user + ')'); return
                if user:
                    self.user = user
                    self.ws_send({'type': 'auth_ok', 'ha_version': 'mock'})
                else:
                    log('ws auth_invalid'); self.ws_send({'type': 'auth_invalid', 'message': 'Invalid access token'}); return
                continue
            t, i = m.get('type'), m.get('id')
            ok = lambda r=None: self.ws_send({'id': i, 'type': 'result', 'success': True, 'result': r})
            no = lambda code, msg: self.ws_send({'id': i, 'type': 'result', 'success': False, 'error': {'code': code, 'message': msg}})
            log('ws', t, m.get('key', ''))
            c, me = S['conf'], USERS[user]
            with lock:
                k = f'{user} {t}'; S['counts'][k] = S['counts'].get(k, 0) + 1
            if c['hang'] == user:
                continue
            if t and t == c['drop_on']:
                log('ws dropped on', t); return
            if t in c['delay']:
                time.sleep(c['delay'][t] / 1000)
            if t in c['fail']:
                no('home_assistant_error', 'Mock failure'); continue
            data = S['users'][user]
            with lock:
                if t == 'auth/current_user': ok(me)
                elif t == 'frontend/get_user_data': ok({'value': data.get(m.get('key'))})
                elif t == 'frontend/set_user_data': data[m.get('key')] = m.get('value'); ok()
                elif t == 'frontend/get_system_data': ok({'value': S['system_data'].get(m.get('key'))})
                elif t == 'frontend/set_system_data':
                    if not me['is_admin']: no('unauthorized', 'Unauthorized')
                    else: S['system_data'][m.get('key')] = m.get('value'); ok()
                elif t == 'todo/item/list':
                    if m.get('entity_id') == HOME and S['todo'] is not None: ok({'items': [dict(it) for it in S['todo']]})
                    else: no('not_found', 'Entity not found')
                elif t == 'get_states':
                    st = [dict(p) for p in PEOPLE]
                    if S['todo'] is not None: st.append({'entity_id': HOME, 'state': str(len(S['todo'])), 'attributes': {'friendly_name': 'Home Feed'}})
                    ok(st)
                elif t == 'get_services':
                    ok({'notify': {n: {} for n in sorted(NOTIFY)}, 'todo': {k: {} for k in ('add_item', 'update_item', 'remove_item')}, 'light': {'turn_on': {}}})
                elif t == 'call_service':
                    self.service(user, m, ok, no)
                else: self.ws_send({'id': i, 'type': 'result', 'success': False, 'error': {'code': 'unknown_command', 'message': 'Unknown command'}})

    def service(self, user, m, ok, no):
        dom, svc, data, target = m.get('domain'), m.get('service'), m.get('service_data') or {}, m.get('target') or {}
        S['calls'].append({'user': user, 'domain': dom, 'service': svc, 'data': data, 'target': target})
        if dom == 'notify':
            return ok({}) if svc in NOTIFY else no('service_not_found', f'Service {dom}.{svc} not found.')
        if dom != 'todo':
            return ok({})
        ents = target.get('entity_id')
        if (ents if isinstance(ents, str) else (ents or [None])[0]) != HOME or S['todo'] is None:
            return no('not_found', 'Entity not found')
        items = S['todo']
        find = lambda k: next((it for it in items if it['uid'] == k or it['summary'] == k), None)
        if svc == 'add_item':
            items.append({'uid': secrets.token_hex(8), 'summary': data.get('item', ''), 'status': 'needs_action',
                          **({'description': data['description']} if data.get('description') else {})})
        elif svc == 'update_item':
            it = find(data.get('item'))
            if not it: return no('service_validation_error', 'Unable to find to-do list item')
            if 'rename' in data: it['summary'] = data['rename']
            if 'description' in data: it['description'] = data['description']
            if data.get('status'): it['status'] = data['status']
        elif svc == 'remove_item':
            keys = data.get('item'); keys = keys if isinstance(keys, list) else [keys]
            gone = [find(k) for k in keys]
            if not all(gone): return no('service_validation_error', 'Unable to find to-do list item')
            S['todo'] = [it for it in items if it not in gone]
        else:
            return no('service_not_found', f'Service {dom}.{svc} not found.')
        ok({})

    def ws_recv(self):
        try:
            h = self.rfile.read(2)
            if len(h) < 2: return None
            op, n = h[0] & 0x0f, h[1] & 0x7f
            if n == 126: n = struct.unpack('>H', self.rfile.read(2))[0]
            elif n == 127: n = struct.unpack('>Q', self.rfile.read(8))[0]
            if S['conf']['max_msg'] and n > S['conf']['max_msg']:  # as aiohttp: close 1009, "message too big"
                log('ws message too big', n)
                self.wfile.write(bytes([0x88, 2]) + struct.pack('>H', 1009)); self.wfile.flush()
                return None
            mask = self.rfile.read(4) if h[1] & 0x80 else b'\0\0\0\0'
            raw = self.rfile.read(n)  # unmasked as one big integer: megabyte messages (#58's star buckets) stay quick
            data = (int.from_bytes(raw, 'big') ^ int.from_bytes((mask * (n // 4 + 1))[:n], 'big')).to_bytes(n, 'big') if n else b''
            if op == 8: return None
            if op != 1: return {}
            return json.loads(data)
        except (OSError, ValueError):
            return None

    def ws_send(self, obj):
        d = json.dumps(obj).encode()
        h = bytes([0x81]) + (bytes([len(d)]) if len(d) < 126 else bytes([126]) + struct.pack('>H', len(d)) if len(d) < 65536 else bytes([127]) + struct.pack('>Q', len(d)))
        self.wfile.write(h + d); self.wfile.flush()


if __name__ == '__main__':
    ThreadingHTTPServer.daemon_threads = True
    ThreadingHTTPServer(('127.0.0.1', PORT), H).serve_forever()
