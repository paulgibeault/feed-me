'use strict';

/* ---------- mode lens, timely ranking, Audio/Video hubs, persistent Up Next queue & 3-tier interlink UI ---------- */

const MODES = ['articles', 'audio', 'video', 'all'];
const MODE_LABELS = { articles: 'Articles', audio: 'Audio', video: 'Video', all: 'All' };
const AFFINITY_KEY = 'feedme.affinity';
const UPNEXT_KEY = 'feedme.upnext';
const QUEUE_KEY = 'feedme.queue';
const MODE_SCOPE_TYPES = new Set(['all', 'today', 'starred', 'folder']);

const validMode = m => MODES.includes(m) ? m : 'articles';
const modeScopeActive = (v = S.view) => MODE_SCOPE_TYPES.has(v?.type);
const audioHubActive = (v = S.view) => modeScopeActive(v) && S.mode === 'audio';
const videoHubActive = (v = S.view) => modeScopeActive(v) && S.mode === 'video';

/* ---------- local completion affinity ---------- */
let affinityCache = null;
function loadAffinity() {
  if (affinityCache) return affinityCache;
  try {
    const raw = lsGet(AFFINITY_KEY, {});
    affinityCache = isObj(raw) ? raw : {};
  } catch { affinityCache = {}; }
  return affinityCache;
}
function saveAffinity() {
  if (!affinityCache) return;
  const keys = Object.keys(affinityCache);
  if (keys.length > 300) {
    keys.sort((a, b) => (affinityCache[b]?.lastAt || 0) - (affinityCache[a]?.lastAt || 0));
    for (const k of keys.slice(300)) delete affinityCache[k];
  }
  lsSet(AFFINITY_KEY, affinityCache);
}
function recordAffinity(feedId, type) {
  if (!feedId || (typeof HOME !== 'undefined' && feedId === HOME.id)) return;
  const map = loadAffinity();
  const prev = isObj(map[feedId]) ? map[feedId] : { starts: 0, finishes: 0, lastAt: 0 };
  const entry = {
    starts: Math.max(0, Number(prev.starts) || 0),
    finishes: Math.max(0, Number(prev.finishes) || 0),
    lastAt: Date.now(),
  };
  if (type === 'start') entry.starts++;
  else if (type === 'finish') { entry.finishes++; if (entry.starts < entry.finishes) entry.starts = entry.finishes; }
  else return;
  map[feedId] = entry;
  saveAffinity();
}

/* ---------- per-show speed & persistent session Up Next queue ---------- */
function speedForFeed(feedId) {
  const map = S.settings?.showSpeeds;
  if (feedId && isObj(map)) {
    const v = Number(map[feedId]);
    if (Number.isFinite(v) && v > 0) return v;
  }
  const g = Number(S.settings?.speed);
  return Number.isFinite(g) && g > 0 ? g : 1;
}

const isPlayableAudioItem = a => !!(a && a.audio && !a.done && (!a.mediaVideo || (typeof NATIVE !== 'undefined' && !!NATIVE)));
const isPlayableVideoItem = a => !!(a && !a.done && (itemKind(a) === 'video' || !!(typeof pairRole === 'function' && pairRole(a).vid)));
const emptyQueue = () => ({ audioManual: [], audioContext: [], videoManual: [], videoContext: [] });
const cleanIdList = arr => [...new Set((Array.isArray(arr) ? arr : []).filter(x => typeof x === 'string' && x))].slice(0, 100);
const queueKeysFor = kind => kind === 'video' ? ['videoManual', 'videoContext'] : ['audioManual', 'audioContext'];

let lastNativeQueueJson = '';
function syncNativeAudioQueue() {
  if (!nativeHas('queue')) return;
  const sel = typeof S !== 'undefined' ? getItem(S.selectedId) : null;
  const prSel = sel && typeof pairRole === 'function' ? pairRole(sel) : { vid: null, pod: null };
  const readerOpen = !isPhone() || document.body.classList.contains('reading');
  const handoffMode = !!(prSel.vid && prSel.pod && prSel.pod.audio && !playing() && readerOpen);
  const items = [];
  const seen = new Set();
  const pushAudio = (a, overrideVid = null) => {
    if (!a || !a.audio || seen.has(a.id) || items.length >= 30) return;
    if (overrideVid && !a.audio) return;
    seen.add(a.id);
    const f = S.feedMap.get(a.feedId);
    const pr = typeof pairRole === 'function' ? pairRole(a) : { vid: null, pod: null };
    const vid = overrideVid || pr.vid || null;
    items.push({
      id: a.id,
      url: epUrl(a.audio),
      title: a.title || '',
      show: f?.title || '',
      art: a.image || f?.image || '',
      at: a.pos || 0,
      rate: speedForFeed(a.feedId),
      video: !!a.mediaVideo,
      ytArticleId: vid?.id || '',
      ytVideoId: vid?.video || '',
      syncOffset: vid ? epOffset(vid.id, vid.feedId) : 0,
    });
  };
  if (handoffMode) {
    pushAudio(prSel.pod, prSel.vid);
    for (const vidId of HUBS.orderedQueue('video', S.selectedId).all) {
      const v = getItem(vidId);
      const vp = v && typeof pairRole === 'function' ? pairRole(v) : { vid: null, pod: null };
      if (vp.vid && vp.pod?.audio && !vp.pod.done) pushAudio(vp.pod, vp.vid);
      if (items.length >= 30) break;
    }
    for (const aid of HUBS.orderedQueue('audio', P.id).all) {
      pushAudio(getItem(aid));
      if (items.length >= 30) break;
    }
  } else {
    for (const aid of HUBS.orderedQueue('audio', P.id).all) {
      const a = getItem(aid);
      if (isPlayableAudioItem(a)) pushAudio(a);
      if (items.length >= 30) break;
    }
  }
  const payload = {
    items,
    autoplay: S.settings?.autoplayNext !== false,
    sleepAtEnd: typeof NP !== 'undefined' && NP.sleepMins === 'end',
  };
  const json = JSON.stringify(payload);
  if (json === lastNativeQueueJson) return;
  lastNativeQueueJson = json;
  native.call('audio.queue', payload).catch(() => { lastNativeQueueJson = ''; });
}
function syncRemoteNext() {
  if (!nativeHas('queue')) return;
  native.call('audio.remoteNext', { enabled: !!S.settings?.airpodsNext }).catch(() => {});
}

const HUBS = {
  queue: null,          // { audioManual, audioContext, videoManual, videoContext }
  queueKind: 'audio',   // active tab/kind shown in #dlg-queue
  session: null,        // { kind, ids, at } active walk/watch session
  _sessionJustStarted: '',
  subBusy: new Set(),   // video IDs currently resolving channel subscription

  loadQueue() {
    if (this.queue) return this.queue;
    let raw = null;
    try { raw = lsGet(QUEUE_KEY, null); } catch { raw = null; }
    if (isObj(raw)) {
      this.queue = {
        audioManual: cleanIdList(raw.audioManual),
        audioContext: cleanIdList(raw.audioContext),
        videoManual: cleanIdList(raw.videoManual),
        videoContext: cleanIdList(raw.videoContext),
      };
      return this.queue;
    }
    const q = emptyQueue();
    let legacy = [];
    try { legacy = lsGet(UPNEXT_KEY, []); } catch { legacy = []; }
    if (Array.isArray(legacy) && legacy.length) {
      for (const x of legacy) {
        if (!x || typeof x.id !== 'string' || !x.id) continue;
        const arr = x.kind === 'video' ? q.videoManual : q.audioManual;
        if (!arr.includes(x.id)) arr.push(x.id);
      }
      q.audioManual = cleanIdList(q.audioManual);
      q.videoManual = cleanIdList(q.videoManual);
    }
    this.queue = q;
    lsSet(QUEUE_KEY, this.queue);
    try { localStorage.removeItem(UPNEXT_KEY); } catch {}
    return this.queue;
  },
  saveQueue() {
    if (!this.queue) return;
    this.queue.audioManual = cleanIdList(this.queue.audioManual);
    this.queue.audioContext = cleanIdList(this.queue.audioContext);
    this.queue.videoManual = cleanIdList(this.queue.videoManual);
    this.queue.videoContext = cleanIdList(this.queue.videoContext);
    lsSet(QUEUE_KEY, this.queue);
    syncNativeAudioQueue();
  },
  refreshQueueUI() {
    if (modeScopeActive() && (S.mode === 'audio' || S.mode === 'video')) renderList();
    if ($('#rbody .il-narr')) hubUpdateNarrUI();
    if ($('#dlg-queue')?.open) renderQueueDialog();
    if (typeof NP !== 'undefined' && NP.open && typeof npSync === 'function') npSync();
  },
  isQueued(id, kind = '') {
    if (!id) return false;
    const q = this.loadQueue();
    if (kind === 'audio') return q.audioManual.includes(id);
    if (kind === 'video') return q.videoManual.includes(id);
    return q.audioManual.includes(id) || q.videoManual.includes(id);
  },
  orderedQueue(kind = 'audio', currentId = (kind === 'audio' ? P.id : S.selectedId)) {
    const q = this.loadQueue();
    const [mk, ck] = queueKeysFor(kind);
    const valid = kind === 'video' ? isPlayableVideoItem : isPlayableAudioItem;
    const seen = new Set();
    if (currentId) seen.add(currentId);
    const filterList = list => {
      const out = [];
      for (const id of list) {
        if (seen.has(id)) continue;
        const a = getItem(id);
        if (!valid(a)) continue;
        seen.add(id);
        out.push(id);
      }
      return out;
    };
    const manual = filterList(q[mk]);
    const context = filterList(q[ck]);
    return { manual, context, all: [...manual, ...context] };
  },
  addNext(id, kind = '') {
    const a = getItem(id);
    if (!a) return false;
    const k = kind === 'video' ? 'video' : kind === 'audio' ? 'audio' : (itemKind(a) === 'video' ? 'video' : 'audio');
    const q = this.loadQueue();
    const [mk, ck] = queueKeysFor(k);
    const idx = q[mk].indexOf(id);
    if (idx >= 0) {
      if (idx > 0) {
        q[mk].splice(idx, 1);
        q[mk].unshift(id);
        this.saveQueue();
        this.refreshQueueUI();
      }
      haptic('selection');
      toast('Already in Up Next');
      return true;
    }
    q[ck] = q[ck].filter(x => x !== id);
    q[mk].unshift(id);
    this.saveQueue();
    haptic('light');
    this.refreshQueueUI();
    toast('Added to Up Next');
    return true;
  },
  removeFromQueue(id, kind = '') {
    if (!id) return false;
    const q = this.loadQueue();
    const keys = kind === 'audio' || kind === 'video' ? queueKeysFor(kind) : ['audioManual', 'audioContext', 'videoManual', 'videoContext'];
    let changed = false;
    for (const key of keys) {
      const next = q[key].filter(x => x !== id);
      if (next.length !== q[key].length) { q[key] = next; changed = true; }
    }
    if (changed) {
      this.saveQueue();
      this.refreshQueueUI();
    }
    return changed;
  },
  moveInQueue(id, dir, kind = 'audio', currentId = (kind === 'audio' ? P.id : S.selectedId)) {
    const step = dir < 0 ? -1 : 1;
    const q = this.loadQueue();
    const [mk, ck] = queueKeysFor(kind);
    const ord = this.orderedQueue(kind, currentId);
    const manual = [...ord.manual];
    const context = [...ord.context];
    const mi = manual.indexOf(id);
    const ci = context.indexOf(id);
    if (mi >= 0) {
      if (step < 0) {
        if (mi === 0) return false;
        [manual[mi - 1], manual[mi]] = [manual[mi], manual[mi - 1]];
      } else if (mi + 1 < manual.length) {
        [manual[mi], manual[mi + 1]] = [manual[mi + 1], manual[mi]];
      } else if (context.length) {
        manual.splice(mi, 1);
        context.unshift(id);
      } else return false;
    } else if (ci >= 0) {
      if (step < 0) {
        if (ci > 0) [context[ci - 1], context[ci]] = [context[ci], context[ci - 1]];
        else { context.splice(0, 1); manual.push(id); }
      } else if (ci + 1 < context.length) {
        [context[ci], context[ci + 1]] = [context[ci + 1], context[ci]];
      } else return false;
    } else return false;
    q[mk] = manual;
    q[ck] = context;
    this.saveQueue();
    haptic('selection');
    this.refreshQueueUI();
    return true;
  },
  setContext(kind, items, currentId = '') {
    const q = this.loadQueue();
    const [mk, ck] = queueKeysFor(kind);
    const manualSet = new Set(q[mk]);
    const valid = kind === 'video' ? isPlayableVideoItem : isPlayableAudioItem;
    const out = [], seen = new Set();
    if (currentId) seen.add(currentId);
    for (const x of Array.isArray(items) ? items : []) {
      const id = typeof x === 'string' ? x : x?.id;
      if (!id || seen.has(id) || manualSet.has(id)) continue;
      const a = getItem(id);
      if (!valid(a)) continue;
      seen.add(id);
      out.push(id);
    }
    q[ck] = out;
    this.saveQueue();
    return out;
  },
  startSession(kind, items) {
    const k = kind === 'video' ? 'video' : 'audio';
    const ids = (Array.isArray(items) ? items : []).map(x => typeof x === 'string' ? x : x?.id).filter(Boolean);
    this.session = { kind: k, ids, at: Date.now() };
    this._sessionJustStarted = k;
    this.setContext(k, ids, ids[0] || '');
    this.refreshQueueUI();
    return this.session;
  },
  syncContextOnPlay(id, kind = 'audio') {
    if (!id) return;
    const q = this.loadQueue();
    const [mk, ck] = queueKeysFor(kind);
    if (this._sessionJustStarted === kind && this.session?.ids?.[0] === id) {
      this._sessionJustStarted = '';
      if (q[mk].includes(id)) { q[mk] = q[mk].filter(x => x !== id); this.saveQueue(); }
      return;
    }
    this._sessionJustStarted = '';
    if (q[mk].includes(id) || q[ck].includes(id)) {
      q[mk] = q[mk].filter(x => x !== id);
      q[ck] = q[ck].filter(x => x !== id);
      this.saveQueue();
      return;
    }
    let pool = [];
    if (kind === 'video') {
      if (videoHubActive()) {
        const c = hubVideoCandidates(S.view);
        pool = [...(c.hero ? [c.hero] : []), ...c.picks];
      } else {
        const i = S.list.indexOf(id);
        const tail = i >= 0 ? S.list.slice(i + 1) : S.list;
        pool = tail.map(x => getItem(x)).filter(isPlayableVideoItem);
      }
    } else {
      if (audioHubActive()) pool = walkQueueEpisodes(S.view);
      else {
        const i = S.list.indexOf(id);
        const tail = i >= 0 ? S.list.slice(i + 1) : S.list;
        pool = tail.map(x => getItem(x)).filter(isPlayableAudioItem);
        if (!pool.length) pool = walkQueueEpisodes(S.view);
      }
    }
    this.setContext(kind, pool, id);
  },
  resetQueueToTimely(kind = this.queueKind || 'audio') {
    const k = kind === 'video' ? 'video' : 'audio';
    const curId = k === 'video' ? S.selectedId : P.id;
    const items = k === 'video'
      ? (() => { const c = hubVideoCandidates(S.view); return [...(c.hero ? [c.hero] : []), ...c.picks]; })()
      : walkQueueEpisodes(S.view);
    this.setContext(k, items, curId);
    haptic('selection');
    this.refreshQueueUI();
    toast('Queue reset to timely picks');
  },
  clearQueue(kind = this.queueKind || 'audio') {
    const k = kind === 'video' ? 'video' : 'audio';
    const q = this.loadQueue();
    const [mk, ck] = queueKeysFor(k);
    q[mk] = [];
    q[ck] = [];
    this.saveQueue();
    haptic('light');
    this.refreshQueueUI();
    toast('Queue cleared');
  },
  audioQueueIds(currentIdOrScope = P.id) {
    if (isObj(currentIdOrScope)) {
      const manual = this.orderedQueue('audio', '').manual;
      const auto = walkQueueEpisodes(currentIdOrScope).map(a => a.id);
      return [...new Set([...manual, ...auto])];
    }
    return this.orderedQueue('audio', currentIdOrScope).all;
  },
  videoQueueIds(currentIdOrScope = S.selectedId) {
    if (isObj(currentIdOrScope)) {
      const manual = this.orderedQueue('video', '').manual;
      const c = hubVideoCandidates(currentIdOrScope);
      const auto = [...(c.hero ? [c.hero] : []), ...c.picks].map(a => a.id);
      return [...new Set([...manual, ...auto])];
    }
    return this.orderedQueue('video', currentIdOrScope).all;
  },
  onPlayStart(id) {
    const a = getItem(id);
    if (!a) return;
    if (!a.virtVideo) recordAffinity(a.feedId, 'start');
    const k = itemKind(a) === 'video' ? 'video' : 'audio';
    this.syncContextOnPlay(id, k);
  },
  onPlayFinish(id) {
    const a = getItem(id);
    if (a && !a.virtVideo) recordAffinity(a.feedId, 'finish');
    this.removeFromQueue(id);
  },
};

/* ---------- Up Next Queue Drawer ---------- */
function qSleepLabel() {
  if (typeof NP === 'undefined') return 'Sleep';
  if (NP.sleepMins === 'end') return 'End of show';
  const left = NP.sleepAt ? Math.max(1, Math.ceil((NP.sleepAt - Date.now()) / 60e3)) : 0;
  return left ? `${left} min` : 'Sleep';
}
function openQueueDialog(kind = 'audio') {
  const dlg = $('#dlg-queue'); if (!dlg) return;
  HUBS.queueKind = kind === 'video' ? 'video' : 'audio';
  renderQueueDialog();
  if (!dlg.open) dlg.showModal();
}
function renderQueueDialog() {
  const dlg = $('#dlg-queue'); if (!dlg) return;
  const kind = HUBS.queueKind === 'video' ? 'video' : 'audio';
  const curId = kind === 'video' ? S.selectedId : P.id;
  const cur = getItem(curId);
  const titleEl = $('#q-title');
  if (titleEl) titleEl.textContent = kind === 'video' ? 'Video Up Next' : 'Up Next';
  const nowEl = $('#q-now');
  if (nowEl) {
    if (cur) {
      const f = S.feedMap.get(cur.virtVideo ? cur.viaFeedId : cur.feedId);
      const art = cur.image || (cur.video ? `https://i.ytimg.com/vi/${encodeURIComponent(cur.video)}/hqdefault.jpg` : showArt(f));
      const sp = kind === 'audio' ? ` · ${speedForFeed(cur.feedId)}×` : '';
      nowEl.innerHTML = `<div class="q-now-card">
        ${art ? `<img class="q-now-art" src="${esc(art)}" alt="" referrerpolicy="no-referrer">` : `<span class="q-now-art q-art-l">${ic(kind === 'video' ? 'play' : 'headphones')}</span>`}
        <div class="q-now-t"><span class="q-kicker">Now ${kind === 'video' ? 'watching' : 'playing'}${esc(sp)}</span><b>${esc(cur.title)}</b><small>${esc(f?.title || '')}</small></div>
      </div>`;
    } else {
      nowEl.innerHTML = '';
    }
  }
  const ap = $('#q-autoplay');
  if (ap) ap.checked = S.settings?.autoplayNext !== false;
  const sl = $('#q-sleep');
  if (sl) {
    const lbl = qSleepLabel();
    const on = lbl !== 'Sleep';
    sl.innerHTML = `${ic('moon')}<span>${esc(lbl === 'Sleep' ? 'Sleep: off' : `Sleep: ${lbl}`)}</span>`;
    sl.classList.toggle('on', on);
    sl.setAttribute('aria-label', on ? `Sleep timer, ${lbl}` : 'Sleep timer, off');
  }
  const listEl = $('#q-list');
  if (!listEl) return;
  const ord = HUBS.orderedQueue(kind, curId);
  const manualSet = new Set(ord.manual);
  if (!ord.all.length) {
    listEl.innerHTML = `<li class="q-empty">Nothing queued yet. Tap + on any ${kind === 'video' ? 'video' : 'episode'} or reset to timely picks.</li>`;
    return;
  }
  listEl.innerHTML = ord.all.map((id, i) => {
    const a = getItem(id); if (!a) return '';
    const f = S.feedMap.get(a.virtVideo ? a.viaFeedId : a.feedId);
    const isManual = manualSet.has(id);
    const sub = [f?.title || '', a.dur ? shortDur(a.dur) : '', isManual ? '' : 'Up next'].filter(Boolean).join(' · ');
    const badge = isManual ? `<span class="q-pin">Pinned</span>` : '';
    const first = i === 0, last = i === ord.all.length - 1;
    return `<li class="q-row${isManual ? ' pin' : ''}" data-qid="${esc(id)}">
      <button type="button" class="q-play" data-qact="play" data-aid="${esc(id)}" aria-label="${esc('Play ' + a.title)}">${ic('play', 'fill')}</button>
      <div class="q-meta"><b>${esc(a.title)}</b><small>${badge}${esc(sub)}</small></div>
      <div class="q-acts">
        <button type="button" class="iconbtn q-btn" data-qact="up" data-aid="${esc(id)}" aria-label="${esc('Move up: ' + a.title)}"${first ? ' disabled' : ''}>${ic('up')}</button>
        <button type="button" class="iconbtn q-btn" data-qact="down" data-aid="${esc(id)}" aria-label="${esc('Move down: ' + a.title)}"${last ? ' disabled' : ''}>${ic('down')}</button>
        <button type="button" class="iconbtn q-btn" data-qact="remove" data-aid="${esc(id)}" aria-label="${esc('Remove from queue: ' + a.title)}">${ic('x')}</button>
      </div>
    </li>`;
  }).join('');
}

/* ---------- cadence & timely ranking engine ---------- */
const CAD_CACHE = { ref: null, size: -1, byFeed: new Map(), newest: new Map() };
function ensureCadenceCache() {
  const ref = feedMedia();
  if (CAD_CACHE.ref === ref && CAD_CACHE.size === S.articles.size) return CAD_CACHE;
  CAD_CACHE.ref = ref;
  CAD_CACHE.size = S.articles.size;
  CAD_CACHE.byFeed = new Map();
  CAD_CACHE.newest = new Map();
  const datesByFeed = new Map();
  for (const a of S.articles.values()) {
    if (a.home || !a.feedId) continue;
    const d = a.date || 0;
    if (d > 0) {
      let arr = datesByFeed.get(a.feedId);
      if (!arr) datesByFeed.set(a.feedId, arr = []);
      arr.push(d);
    }
    const k = a.feedId + '|' + itemKind(a);
    const prev = CAD_CACHE.newest.get(k) || 0;
    if (d > prev) CAD_CACHE.newest.set(k, d);
  }
  for (const [fid, dates] of datesByFeed) {
    dates.sort((a, b) => b - a);
    const recent = dates.slice(0, 10);
    if (recent.length < 2) { CAD_CACHE.byFeed.set(fid, 'episodic'); continue; }
    const gaps = [];
    for (let i = 0; i + 1 < recent.length; i++) {
      const gap = recent[i] - recent[i + 1];
      if (gap > 0) gaps.push(gap);
    }
    if (!gaps.length) { CAD_CACHE.byFeed.set(fid, 'episodic'); continue; }
    gaps.sort((a, b) => a - b);
    const mid = gaps.length >> 1;
    const median = gaps.length % 2 ? gaps[mid] : (gaps[mid - 1] + gaps[mid]) / 2;
    const cad = median <= 38 * 36e5 ? 'daily'
      : median <= 4.5 * 864e5 ? 'frequent'
      : median <= 10 * 864e5 ? 'weekly'
      : 'episodic';
    CAD_CACHE.byFeed.set(fid, cad);
  }
  return CAD_CACHE;
}
function feedCadence(feedId) {
  if (!feedId) return 'episodic';
  return ensureCadenceCache().byFeed.get(feedId) || 'episodic';
}
const cadenceLabel = cad => cad === 'daily' ? 'Daily' : cad === 'frequent' ? 'Frequent' : cad === 'weekly' ? 'Weekly' : 'Episodic';
function isSupersededDaily(a, now = Date.now()) {
  if (!a || a.virtVideo || (a.pos || 0) > 0 || !a.feedId) return false;
  const cache = ensureCadenceCache();
  if ((cache.byFeed.get(a.feedId) || 'episodic') !== 'daily') return false;
  const d = a.date || 0;
  if (now - d > 36 * 36e5) return true;
  const newest = cache.newest.get(a.feedId + '|' + itemKind(a)) || 0;
  return newest > d;
}
const HALF_LIFE_H = { daily: 14, frequent: 48, weekly: 120, episodic: 240 };
function timelyScore(a, now = Date.now()) {
  if (!a) return 0;
  const cad = a.virtVideo ? 'weekly' : feedCadence(a.feedId);
  const halfLife = HALF_LIFE_H[cad] || 120;
  const ageHours = Math.max(0, (now - (a.date || now)) / 36e5);
  const fresh = 60 * Math.pow(0.5, ageHours / halfLife);
  const prio = !a.virtVideo && isPrio(a) ? 35 : 0;
  let aff = 0;
  if (!a.virtVideo && a.feedId) {
    const e = loadAffinity()[a.feedId];
    if (e && (e.starts > 0 || e.finishes > 0)) {
      const ratio = Math.min(1, e.finishes / Math.max(1, e.starts));
      const vol = Math.min(1, e.starts / 5);
      aff = Math.min(18, ratio * 12 + vol * 6);
    }
  }
  const offline = !a.virtVideo && typeof DL !== 'undefined' && DL.get(a.id)?.state === 'done' ? 6 : 0;
  return fresh + prio + aff + offline;
}
function timelyRankItems(items, { kind = '', limit = 0, now = Date.now() } = {}) {
  const scored = [];
  for (const a of items || []) {
    if (!a || a.done) continue;
    if (kind === 'audio' && !(itemKind(a) === 'audio' || isNarratedArticle(a))) continue;
    if (kind === 'video' && itemKind(a) !== 'video') continue;
    if (kind === 'articles' && itemKind(a) !== 'article') continue;
    if (isSupersededDaily(a, now)) continue;
    scored.push({ a, s: timelyScore(a, now) });
  }
  scored.sort((x, y) => (y.s - x.s) || ((y.a.date || 0) - (x.a.date || 0)) || (x.a.id < y.a.id ? -1 : x.a.id > y.a.id ? 1 : 0));
  const out = scored.map(x => x.a);
  return limit > 0 ? out.slice(0, limit) : out;
}

/* ---------- mode classification, scoping & auto-transitions ---------- */
function inMode(a, mode = S.mode) {
  if (!a) return false;
  if (mode === 'all') return true;
  const k = itemKind(a);
  if (mode === 'articles') return k === 'article';
  if (mode === 'audio') return k === 'audio' || isNarratedArticle(a);
  if (mode === 'video') return k === 'video';
  return true;
}
function vytInScope(v, scope = S.view) {
  if (!v || !v.virtVideo) return false;
  if (scope.type === 'all') return true;
  if (scope.type === 'today') return (v.date || 0) >= Date.now() - 864e5;
  if (scope.type === 'folder') return (S.feedMap.get(v.viaFeedId)?.folder || '') === scope.name;
  return false;
}
function hubAudioDurMatch(a, bucket = S.audioFilter) {
  if (!a || bucket === 'all') return true;
  if (bucket === 'narrated') return isNarratedArticle(a);
  const d = a.dur || 0;
  if (bucket === 'short') return d > 0 && d < 1200;
  if (bucket === 'walk') return d >= 1200 && d <= 2700;
  if (bucket === 'long') return d > 2700;
  return true;
}
function hubVideoSrcMatch(a, src = S.videoFilter) {
  if (!a || src === 'all') return true;
  if (src === 'channels') return !a.virtVideo;
  if (src === 'articles') return !!a.virtVideo;
  return true;
}
function scopePred(v = S.view) {
  const dayAgo = Date.now() - 864e5;
  return a => {
    const f = S.feedMap.get(a.feedId);
    if (!f && !(v.type === 'starred' && a.starred)) return false;
    if (v.type === 'starred') return !!a.starred;
    if (v.type === 'folder') return (f.folder || '') === v.name;
    if (v.type === 'today') return (a.date || 0) >= dayAgo;
    if (v.type === 'feed') return a.feedId === v.id;
    return true;
  };
}
function modeCountsForScope(v = S.view) {
  ensureLinks();
  const inScope = scopePred(v);
  const starMode = v.type === 'starred';
  const match = a => inScope(a) && (starMode ? !!a.starred : !a.read);
  const predShadow = v.type === 'today' ? o => (o.date || 0) >= Date.now() - 864e5
    : v.type === 'folder' ? o => (S.feedMap.get(o.feedId)?.folder || '') === v.name
    : undefined;
  let articles = 0, audio = 0, video = 0, all = 0, narrated = 0, hasNarrated = false;
  for (const a of S.articles.values()) {
    if (!inScope(a)) continue;
    const isNarr = isNarratedArticle(a);
    if (isNarr) hasNarrated = true;
    if (starMode ? !a.starred : a.read) continue;
    const k = itemKind(a);
    const shadow = !starMode && crossShadow(a, predShadow);
    if (k === 'article' && !shadow) {
      articles++;
      if (isNarr) { audio++; narrated++; }
    } else if (k === 'audio' && !shadow) {
      audio++;
    } else if (k === 'video' && !shadow) {
      video++;
    }
    // Tier-1 dedup for `all` count: vid beats pod beats art when partner also matches in scope
    if (!shadow) {
      const eq = equivOf(a);
      const vidOk = eq.vid && eq.vid.id !== a.id && match(eq.vid);
      const podOk = eq.pod && eq.pod.id !== a.id && match(eq.pod);
      if (k === 'audio' && vidOk) continue;
      if (k === 'article' && (vidOk || podOk)) continue;
      all++;
    }
  }
  if (!starMode && ['all', 'today', 'folder'].includes(v.type)) {
    for (const vt of articleVideos()) {
      if (vt.read || !vytInScope(vt, v)) continue;
      video++;
      all++;
    }
  }
  return { articles, audio, video, all, narrated, hasNarrated };
}
function autoModeForFeed(feed) {
  if (!feed) return 'articles';
  return isYtFeed(feed) ? 'video' : isPodFeed(feed) ? 'audio' : 'articles';
}
function autoModeForFolder(name) {
  const counts = { articles: 0, audio: 0, video: 0 };
  for (const a of S.articles.values()) {
    const f = S.feedMap.get(a.feedId);
    if (!f || (f.folder || '') !== name) continue;
    const k = itemKind(a);
    if (k === 'video') counts.video++;
    else if (k === 'audio') counts.audio++;
    else counts.articles++;
  }
  if (counts.video === 0) {
    const folderView = { type: 'folder', name };
    for (const vt of articleVideos()) {
      if (vytInScope(vt, folderView)) counts.video++;
    }
  }
  const hasCur = S.mode === 'all' ? (counts.articles + counts.audio + counts.video) > 0 : (counts[S.mode] || 0) > 0;
  if (hasCur) return S.mode;
  const active = ['articles', 'audio', 'video'].filter(m => counts[m] > 0);
  if (active.length === 1) return active[0];
  if (active.length > 1) return 'all';
  return S.mode;
}
function setMode(m, { keepShow = false } = {}) {
  m = validMode(m);
  S.mode = S.settings.mode = m;
  S.sticky.clear();
  S.collapsedGroups.clear();
  if (!keepShow) S.hubShow = '';
  S.listLimit = 200;
  saveSettings();
  renderNav();
  renderList({ top: true });
  savePlace();
  const active = $(`#mode-bar [data-mode="${m}"]`);
  if (active) active.scrollIntoView({ block: 'nearest', inline: 'nearest' });
}
function renderModeBar() {
  const bar = $('#mode-bar');
  if (!bar) return;
  const show = modeScopeActive();
  bar.hidden = !show;
  if (!show) return;
  const mc = modeCountsForScope();
  const html = MODES.map(m => {
    const on = S.mode === m;
    const n = mc[m] || 0;
    const lbl = MODE_LABELS[m];
    const badge = n ? `<span class="mode-n">${n > 999 ? '999+' : n}</span>` : '';
    const spoken = n ? `${lbl}, ${n} ${S.view.type === 'starred' ? 'starred' : 'unread'}` : lbl;
    return `<button type="button" class="mode-tab${on ? ' on' : ''}" data-mode="${m}" aria-pressed="${on}" aria-label="${esc(spoken)}"><span class="mode-lbl">${lbl}</span>${badge}</button>`;
  }).join('');
  patchHTML(bar, html);
}

/* ---------- Walk Hub (Audio) helpers & renderer ---------- */
function hubAudioScopeItems(scope = S.view) {
  const inScope = scopePred(scope);
  const out = [];
  for (const a of S.articles.values()) {
    if (!inScope(a)) continue;
    if (itemKind(a) === 'audio' || isNarratedArticle(a)) out.push(a);
  }
  return out;
}
function walkQueueEpisodes(scope = S.view, { ignoreFilters = false } = {}) {
  const all = hubAudioScopeItems(scope).filter(a => !a.done);
  const filtered = ignoreFilters ? all : all.filter(a => {
    if (S.hubShow && a.feedId !== S.hubShow) return false;
    return hubAudioDurMatch(a, S.audioFilter);
  });
  const cont = filtered.filter(a => (a.pos || 0) > 0 && !a.done)
    .sort((a, b) => ((b.id === P.id) - (a.id === P.id)) || ((b.date || 0) - (a.date || 0)));
  const contSet = new Set(cont.map(a => a.id));
  const picks = timelyRankItems(filtered.filter(a => !contSet.has(a.id) && !a.read), { kind: 'audio' });
  return [...cont, ...picks];
}
function hubStartWalk() {
  const items = walkQueueEpisodes(S.view);
  const first = items[0];
  if (!first) { toast('No unplayed episodes match this filter'); return; }
  HUBS.startSession('audio', items);
  playEpisode(first.id, { autoplay: true });
  if (isPhone()) npShow();
}
function hubAudioShows(scopeItems) {
  const map = new Map();
  for (const a of scopeItems) {
    const f = S.feedMap.get(a.feedId);
    if (!f) continue;
    let e = map.get(f.id);
    if (!e) map.set(f.id, e = { f, unread: 0, narr: 0 });
    if (!a.read) e.unread++;
    if (isNarratedArticle(a)) e.narr++;
  }
  return [...map.values()].sort((x, y) => (!!y.f.priority - !!x.f.priority) || (y.unread - x.unread) || (x.f.title || '').localeCompare(y.f.title || ''));
}
function showAvatarInner(f, art) {
  const letter = esc((f?.title || '?').trim()[0] || '?');
  if (art) return `<img class="hub-av-img" src="${esc(art)}" data-l="${letter}" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer">`;
  return `<span class="hub-av-l" aria-hidden="true">${letter}</span>`;
}
function audioHubHtml(scopeItems, streamItems) {
  const shows = hubAudioShows(scopeItems);
  const narrTotal = scopeItems.filter(a => isNarratedArticle(a) && (S.settings.filter === 'all' || S.view.type === 'starred' || !a.read)).length;
  const parts = [];

  // 1. Show-avatar filter strip
  if (shows.length) {
    const allOn = !S.hubShow;
    const stripBtns = `<button type="button" class="hub-av${allOn ? ' on' : ''}" data-act="hubshow" data-fid="" aria-pressed="${allOn}" aria-label="All shows"><span class="hub-av-pic all">${ic('headphones')}</span><span class="hub-av-t">All shows</span></button>`
      + shows.map(({ f, unread }) => {
        const on = S.hubShow === f.id;
        const art = showArt(f);
        const badge = unread ? `<span class="hub-av-b" aria-hidden="true">${unread > 99 ? '99+' : unread}</span>` : '';
        const lbl = [f.title, unread ? `${unread} unread` : ''].filter(Boolean).join(', ');
        return `<button type="button" class="hub-av${on ? ' on' : ''}" data-act="hubshow" data-fid="${esc(f.id)}" aria-pressed="${on}" aria-label="${esc(lbl)}"><span class="hub-av-pic">${showAvatarInner(f, art)}${badge}</span><span class="hub-av-t">${esc(f.title)}</span></button>`;
      }).join('');
    parts.push(`<li class="hub-sec" data-hub="ashows"><div class="hub-strip" role="group" aria-label="Filter by show">${stripBtns}</div></li>`);
  }

  // 2. Duration & Narrated filter chips
  const chips = [['all', 'All'], ['short', '<20m'], ['walk', '20–45m'], ['long', '45m+']];
  if (narrTotal > 0 || S.audioFilter === 'narrated') chips.push(['narrated', 'Narrated']);
  const chipBtns = chips.map(([k, lbl]) => {
    const on = S.audioFilter === k;
    return `<button type="button" class="hub-chip${on ? ' on' : ''}" data-act="afilter" data-af="${k}" aria-pressed="${on}">${lbl}</button>`;
  }).join('');
  parts.push(`<li class="hub-sec" data-hub="achips"><div class="hub-chips" role="group" aria-label="Filter by length">${chipBtns}</div></li>`);

  // 3. Walk Deck (Continue Listening + For Your Walk)
  const matchingAll = scopeItems.filter(a => (!S.hubShow || a.feedId === S.hubShow) && hubAudioDurMatch(a, S.audioFilter));
  const cont = matchingAll.filter(a => (a.pos || 0) > 0 && !a.done)
    .sort((a, b) => ((b.id === P.id) - (a.id === P.id)) || ((b.date || 0) - (a.date || 0)))[0] || null;
  const pickPool = matchingAll.filter(a => !a.done && !a.read && (!cont || a.id !== cont.id));
  const picks = timelyRankItems(pickPool, { kind: 'audio', limit: 4 });

  if (cont || picks.length) {
    let deck = '';
    if (cont) {
      const f = S.feedMap.get(cont.feedId);
      const pct = cont.dur > 0 ? Math.min(100, Math.round((cont.pos / cont.dur) * 100)) : 0;
      const rem = cont.dur > 0 ? `${shortDur(Math.max(0, cont.dur - cont.pos))} left` : fmtTime(cont.pos);
      const art = cont.image || showArt(f);
      deck += `<div class="hub-card hub-cont">
        <div class="hub-cont-row">
          <button type="button" class="hub-cont-info" data-act="openitem" data-aid="${esc(cont.id)}" aria-label="${esc(`Continue listening: ${cont.title}, ${f?.title || ''}, ${rem}`)}">
            ${art ? `<img class="hub-art" src="${esc(art)}" alt="" loading="lazy" referrerpolicy="no-referrer">` : `<span class="hub-art hub-art-l">${ic('headphones')}</span>`}
            <span class="hub-meta">
              <span class="hub-kicker">Continue listening</span>
              <b class="hub-title">${esc(cont.title)}</b>
              <span class="hub-sub">${esc(f?.title || '')}${rem ? ' · ' + esc(rem) : ''}</span>
              <span class="hub-prog" aria-hidden="true"><i style="width:${pct}%"></i></span>
            </span>
          </button>
          <button type="button" class="btn primary hub-resume" data-act="playrow" data-aid="${esc(cont.id)}" aria-label="${esc('Resume: ' + cont.title)}">${ic('play', 'fill')}<span>Resume</span></button>
        </div>
      </div>`;
    }
    if (picks.length) {
      const pickRows = picks.map(a => {
        const f = S.feedMap.get(a.feedId);
        const queued = HUBS.isQueued(a.id);
        const dlDone = typeof DL !== 'undefined' && DL.get(a.id)?.state === 'done';
        const cad = feedCadence(a.feedId);
        const tags = [f?.title || '', a.dur ? shortDur(a.dur) : '', dlDone ? 'Downloaded' : cad === 'daily' ? 'Daily' : isNarratedArticle(a) ? 'Narrated' : ''].filter(Boolean).join(' · ');
        const art = a.image || showArt(f);
        return `<div class="hub-pick">
          <button type="button" class="hub-pick-info" data-act="openitem" data-aid="${esc(a.id)}" aria-label="${esc([a.title, tags].filter(Boolean).join(', '))}">
            ${art ? `<img class="hub-pick-art" src="${esc(art)}" alt="" loading="lazy" referrerpolicy="no-referrer">` : `<span class="hub-pick-art hub-art-l">${ic('headphones')}</span>`}
            <span class="hub-pick-t"><b>${esc(a.title)}</b><small>${esc(tags)}</small></span>
          </button>
          <div class="hub-pick-acts">
            <button type="button" class="iact" data-act="playrow" data-aid="${esc(a.id)}" aria-label="${esc('Play now: ' + a.title)}">${ic('play', 'fill')}</button>
            <button type="button" class="iact${queued ? ' on' : ''}" data-act="qnext" data-aid="${esc(a.id)}" data-kind="audio" aria-pressed="${queued}" aria-label="${esc((queued ? 'In Up Next: ' : 'Play next: ') + a.title)}">${ic(queued ? 'check' : 'plus')}</button>
          </div>
        </div>`;
      }).join('');
      deck += `<div class="hub-card hub-walk">
        <div class="hub-walk-h">
          <h2 class="hub-h">For your walk</h2>
          <button type="button" class="btn primary hub-start" data-act="startwalk">${ic('play', 'fill')}<span>Start Walk</span></button>
        </div>
        <div class="hub-picks">${pickRows}</div>
      </div>`;
    }
    parts.push(`<li class="hub-sec" data-hub="awalk"><div class="hub-deck">${deck}</div></li>`);
  }

  return parts.join('');
}

/* ---------- Watch Hub (Video) helpers & renderer ---------- */
function hubVideoCandidates(scope = S.view) {
  const inScope = scopePred(scope);
  const sub = [];
  for (const a of S.articles.values()) {
    if (!inScope(a) || itemKind(a) !== 'video') continue;
    sub.push(a);
  }
  const virt = ['all', 'today', 'folder'].includes(scope.type)
    ? articleVideos().filter(v => vytInScope(v, scope))
    : [];
  const all = [...sub, ...virt];
  const filtered = all.filter(a => {
    if (S.hubShow && (a.virtVideo || a.feedId !== S.hubShow)) return false;
    return hubVideoSrcMatch(a, S.videoFilter);
  });
  const cont = filtered.filter(a => (a.pos || 0) >= 5 && !a.done)
    .sort((a, b) => (b.date || 0) - (a.date || 0))[0] || null;
  const pickPool = filtered.filter(a => !a.done && !a.read && (!cont || a.id !== cont.id));
  const picks = timelyRankItems(pickPool, { kind: 'video' });
  const hero = cont || picks[0] || null;
  const heroIsCont = !!cont;
  const restPicks = hero && !heroIsCont ? picks.slice(1) : picks;
  return { sub, virt, all, filtered, hero, heroIsCont, picks: restPicks };
}
function hubVideoChannels(subItems) {
  const map = new Map();
  for (const a of subItems) {
    const f = S.feedMap.get(a.feedId);
    if (!f) continue;
    let e = map.get(f.id);
    if (!e) map.set(f.id, e = { f, unread: 0 });
    if (!a.read) e.unread++;
  }
  return [...map.values()].sort((x, y) => (!!y.f.priority - !!x.f.priority) || (y.unread - x.unread) || (x.f.title || '').localeCompare(y.f.title || ''));
}
function videoHubHtml(cands) {
  const { sub, virt, hero, heroIsCont } = cands;
  const channels = hubVideoChannels(sub);
  const parts = [];

  if (virt.length && navigator.onLine !== false) {
    enrichVirtVideos(virt.slice(0, 12), () => { if (S.mode === 'video' && modeScopeActive()) scheduleRender(); });
  }

  // 1. Channel avatar strip
  if (channels.length) {
    const allOn = !S.hubShow;
    const stripBtns = `<button type="button" class="hub-av${allOn ? ' on' : ''}" data-act="hubshow" data-fid="" aria-pressed="${allOn}" aria-label="All channels"><span class="hub-av-pic all yt">${ic('play', 'fill')}</span><span class="hub-av-t">All channels</span></button>`
      + channels.map(({ f, unread }) => {
        const on = S.hubShow === f.id;
        const art = showArt(f);
        const badge = unread ? `<span class="hub-av-b" aria-hidden="true">${unread > 99 ? '99+' : unread}</span>` : '';
        const lbl = [f.title, unread ? `${unread} unread` : ''].filter(Boolean).join(', ');
        return `<button type="button" class="hub-av${on ? ' on' : ''}" data-act="hubshow" data-fid="${esc(f.id)}" aria-pressed="${on}" aria-label="${esc(lbl)}"><span class="hub-av-pic yt">${showAvatarInner(f, art)}${badge}</span><span class="hub-av-t">${esc(f.title)}</span></button>`;
      }).join('');
    parts.push(`<li class="hub-sec" data-hub="vchans"><div class="hub-strip" role="group" aria-label="Filter by channel">${stripBtns}</div></li>`);
  }

  // 2. Source filter chips
  if (virt.length || S.videoFilter !== 'all') {
    const chips = [['all', 'All'], ['channels', 'Channels'], ['articles', 'From Articles']];
    const chipBtns = chips.map(([k, lbl]) => {
      const on = S.videoFilter === k;
      return `<button type="button" class="hub-chip${on ? ' on' : ''}" data-act="vfilter" data-vf="${k}" aria-pressed="${on}">${lbl}</button>`;
    }).join('');
    parts.push(`<li class="hub-sec" data-hub="vchips"><div class="hub-chips" role="group" aria-label="Filter by source">${chipBtns}</div></li>`);
  }

  // 3. Featured 16:9 Hero Card
  if (hero) {
    const f = S.feedMap.get(hero.virtVideo ? hero.viaFeedId : hero.feedId);
    const kicker = hero.virtVideo ? `Via ${f?.title || 'article'}` : (f?.title || '');
    const eq = equivOf(hero);
    const hasPod = !hero.virtVideo && !!(eq.pod || pairRole(hero).pod);
    const queued = HUBS.isQueued(hero.id);
    const durTxt = hero.pos >= 5 && hero.dur > 0 ? `${shortDur(Math.max(0, hero.dur - hero.pos))} left` : hero.dur ? shortDur(hero.dur) : hero.pos >= 5 ? fmtTime(hero.pos) : '';
    const thumb = hero.image || (hero.video ? `https://i.ytimg.com/vi/${encodeURIComponent(hero.video)}/hqdefault.jpg` : '');
    const pct = hero.pos >= 5 && hero.dur > 0 ? Math.min(100, Math.round((hero.pos / hero.dur) * 100)) : 0;
    parts.push(`<li class="hub-sec" data-hub="vhero">
      <div class="hub-vhero">
        <button type="button" class="hub-vhero-media" data-act="watchhero" data-aid="${esc(hero.id)}" aria-label="${esc(`${heroIsCont ? 'Continue watching: ' : 'Watch: '}${hero.title}`)}">
          ${thumb ? `<img src="${esc(thumb)}" alt="" loading="lazy" referrerpolicy="no-referrer">` : `<span class="hub-vhero-blank">${ic('play', 'fill')}</span>`}
          ${durTxt ? `<span class="hub-dur">${esc(durTxt)}</span>` : ''}
          ${pct ? `<span class="hub-prog abs" aria-hidden="true"><i style="width:${pct}%"></i></span>` : ''}
        </button>
        <div class="hub-vhero-body">
          <div class="hub-vhero-meta">
            <span class="hub-kicker">${heroIsCont ? 'Continue watching · ' : ''}${esc(kicker)}</span>
            ${hasPod ? `<span class="hub-pill">${ic('headphones')}Audio</span>` : ''}
          </div>
          <h2 class="hub-vhero-t">${esc(hero.title)}</h2>
          <div class="hub-vhero-acts">
            <button type="button" class="btn primary" data-act="watchhero" data-aid="${esc(hero.id)}">${ic('play', 'fill')}<span>${heroIsCont ? 'Resume' : 'Watch'}</span></button>
            <button type="button" class="btn${queued ? ' on' : ''}" data-act="qnext" data-aid="${esc(hero.id)}" data-kind="video" aria-pressed="${queued}">${ic(queued ? 'check' : 'plus')}<span>${queued ? 'Queued' : 'Up Next'}</span></button>
          </div>
        </div>
      </div>
    </li>`);
  }

  // 4. Horizontal Up Next Queue Strip (next 6)
  const qIds = HUBS.videoQueueIds(S.view).filter(id => !hero || id !== hero.id).slice(0, 6);
  const qItems = qIds.map(id => getItem(id)).filter(Boolean);
  if (qItems.length) {
    const cards = qItems.map(v => {
      const f = S.feedMap.get(v.virtVideo ? v.viaFeedId : v.feedId);
      const thumb = v.image || (v.video ? `https://i.ytimg.com/vi/${encodeURIComponent(v.video)}/hqdefault.jpg` : '');
      const dur = v.dur ? shortDur(v.dur) : '';
      const src = v.virtVideo ? `Via ${f?.title || 'article'}` : (f?.title || '');
      return `<button type="button" class="hub-vq-card" data-act="openitem" data-aid="${esc(v.id)}" aria-label="${esc([v.title, src, dur].filter(Boolean).join(', '))}">
        <span class="hub-vq-media">
          ${thumb ? `<img src="${esc(thumb)}" alt="" loading="lazy" referrerpolicy="no-referrer">` : `<span class="hub-vhero-blank">${ic('play', 'fill')}</span>`}
          ${dur ? `<span class="hub-dur">${esc(dur)}</span>` : ''}
        </span>
        <span class="hub-vq-t">${esc(v.title)}</span>
        <span class="hub-vq-s">${esc(src)}</span>
      </button>`;
    }).join('');
    parts.push(`<li class="hub-sec" data-hub="vqueue"><h2 class="hub-h hub-qh">Up Next</h2><div class="hub-queue" role="group" aria-label="Up Next videos">${cards}</div></li>`);
  }

  return parts.join('');
}

/* ---------- 3-Tier Interlink UI (Reader) ---------- */
function hubEquivBarHtml(a) {
  if (!a || a.virtVideo) return '';
  const eq = equivOf(a);
  const slots = [];
  if (eq.art) slots.push({ slot: 'art', item: eq.art, icon: 'doc', label: 'Read' });
  if (eq.vid) slots.push({ slot: 'vid', item: eq.vid, icon: 'play', label: 'Watch' });
  if (eq.pod) slots.push({ slot: 'pod', item: eq.pod, icon: 'headphones', label: 'Listen' });
  if (slots.length < 2) return '';
  const btns = slots.map(s => {
    const cur = s.item.id === a.id;
    const dur = (s.slot === 'pod' || s.slot === 'vid') && s.item.dur ? ` (${shortDur(s.item.dur)})` : '';
    return `<button type="button" class="il-sw${cur ? ' on' : ''}" data-act="switchequiv" data-aid="${esc(s.item.id)}" data-slot="${s.slot}"${cur ? ' aria-current="true"' : ''}>${ic(s.icon, s.icon === 'play' ? 'fill' : '')}<span>${s.label}${dur}</span></button>`;
  }).join('');
  return `<div class="il-switch" role="group" aria-label="Available formats">${btns}</div>`;
}
function hubNarratedBarHtml(a) {
  if (!isNarratedArticle(a) || !a.audio) return '';
  const dur = a.dur ? ` (${shortDur(a.dur)})` : '';
  const queued = HUBS.isQueued(a.id);
  const isPlaying = P.id === a.id && playing();
  return `<div class="il-narr" data-aid="${esc(a.id)}" role="group" aria-label="Narrated audio">
    <button type="button" class="btn primary" data-act="listenart" data-aid="${esc(a.id)}">${ic(isPlaying ? 'pause' : 'headphones', isPlaying ? 'fill' : '')}<span>${isPlaying ? 'Pause' : `Listen${dur}`}</span></button>
    <button type="button" class="btn${queued ? ' on' : ''}" data-act="qnext" data-aid="${esc(a.id)}" data-kind="audio" aria-pressed="${queued}">${ic(queued ? 'check' : 'plus')}<span>${queued ? 'In Walk Queue' : 'Add to Walk'}</span></button>
  </div>`;
}
function hubUpdateNarrUI() {
  const el = $('#rbody .il-narr'); if (!el) return;
  const a = getItem(el.dataset.aid); if (!a) return;
  const lb = $('[data-act=listenart]', el);
  if (lb) {
    const isPlaying = P.id === a.id && playing();
    const dur = a.dur ? ` (${shortDur(a.dur)})` : '';
    lb.innerHTML = `${ic(isPlaying ? 'pause' : 'headphones', isPlaying ? 'fill' : '')}<span>${isPlaying ? 'Pause' : `Listen${dur}`}</span>`;
  }
  const qb = $('[data-act=qnext]', el);
  if (qb) {
    const queued = HUBS.isQueued(a.id);
    qb.classList.toggle('on', queued);
    qb.setAttribute('aria-pressed', String(queued));
    qb.innerHTML = `${ic(queued ? 'check' : 'plus')}<span>${queued ? 'In Walk Queue' : 'Add to Walk'}</span>`;
  }
}
function hubRefsArtHtml(a) {
  if (!a || a.virtVideo || itemKind(a) !== 'article') return '';
  const refs = refsOf(a).discussedIn;
  if (!refs.length) return '';
  const chips = refs.slice(0, 6).map(r => {
    const f = S.feedMap.get(r.feedId);
    const isVid = itemKind(r) === 'video';
    const verb = isVid ? 'Featured on' : 'Discussed on';
    return `<button type="button" class="il-chip" data-act="openitem" data-aid="${esc(r.id)}" aria-label="${esc(`${verb} ${f?.title || ''}: ${r.title}`)}">${ic(isVid ? 'play' : 'headphones', isVid ? 'fill' : '')}<span>${verb} ${esc(f?.title || r.title)}</span></button>`;
  }).join('');
  return `<div class="il-chips" role="group" aria-label="Related shows">${chips}</div>`;
}
function hubRefsTopHtml(a) {
  if (!a || a.virtVideo) return '';
  const k = itemKind(a);
  if (k !== 'audio' && k !== 'video') return '';
  const mentions = refsOf(a).mentions;
  if (!mentions.length) return '';
  const rows = mentions.slice(0, 8).map(m => {
    const f = S.feedMap.get(m.feedId);
    return `<button type="button" class="il-ref" data-act="openitem" data-aid="${esc(m.id)}">${favicon(f)}<span class="il-ref-t"><b>${esc(m.title)}</b><small>${esc(f?.title || '')}</small></span>${ic('chev')}</button>`;
  }).join('');
  return `<section class="il-card" aria-label="Related in your feeds"><h2 class="il-card-h">Related in your feeds (${mentions.length})</h2><div class="il-refs">${rows}</div></section>`;
}
function hubVirtBannerHtml(a) {
  if (!a || !a.virtVideo) return '';
  const srcId = a.sourceIds?.[0] || '';
  const srcArt = srcId ? S.articles.get(srcId) : null;
  const viaFeed = S.feedMap.get(a.viaFeedId);
  const busy = HUBS.subBusy.has(a.video);
  const viaBtn = srcArt
    ? `<button type="button" class="il-via-btn" data-act="openitem" data-aid="${esc(srcArt.id)}">${ic('doc')}<span>Via ${esc(viaFeed?.title || 'feed')}: ${esc(srcArt.title)}</span>${ic('chev')}</button>`
    : '';
  const subBtn = `<button type="button" class="btn primary il-sub" data-act="subchan" data-vid="${esc(a.video)}" data-url="${esc(a.link)}"${busy ? ' disabled' : ''}>${ic(busy ? 'refresh' : 'plus')}<span>${busy ? 'Finding channel…' : 'Subscribe to channel'}</span></button>`;
  return `<div class="il-via">${viaBtn}<div class="il-via-acts">${subBtn}</div></div>`;
}
async function hubSubscribeChannel(btn) {
  const vid = btn?.dataset.vid || '';
  const url = btn?.dataset.url || (vid ? `https://www.youtube.com/watch?v=${vid}` : '');
  if (!url || HUBS.subBusy.has(vid)) return;
  HUBS.subBusy.add(vid);
  btn.disabled = true;
  btn.innerHTML = `${ic('refresh', 'spin')}<span>Finding channel…</span>`;
  try {
    const ch = await pairResolveYtChannel(url);
    if (!ch?.feedUrl) throw new Error("Couldn't resolve YouTube channel");
    if (alreadySubscribed(ch.feedUrl)) {
      toast('Already subscribed to that channel');
      return;
    }
    const parsed = await fetchText(ch.feedUrl, t => parseFeed(t, ch.feedUrl));
    const { feed, n } = subscribeFound({ url: ch.feedUrl, parsed }, 'Videos');
    if (S.view.type !== 'feed' && S.mode !== 'all') S.mode = S.settings.mode = 'video';
    saveSettings();
    render();
    haptic('success');
    toast(`Subscribed to ${feed.title} · ${n} video${n === 1 ? '' : 's'}`);
  } catch (e) {
    toast(e?.message || "Couldn't subscribe right now");
    openAdd(url, { folder: 'Videos' });
  } finally {
    HUBS.subBusy.delete(vid);
    if (btn.isConnected) {
      btn.disabled = false;
      btn.innerHTML = `${ic('plus')}<span>Subscribe to channel</span>`;
    }
  }
}
