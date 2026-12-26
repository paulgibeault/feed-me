'use strict';

/* ---------- feed & episode pairing (Website ↔ Podcast ↔ YouTube) ---------- */
const PAIR = { byId: new Map(), dirty: true, syncing: false, modal: null, run: 0, busy: false, cache: new Map(), cands: new Map() };
const VYT_KEY = 'feedme.vyt';
const LINKS = {
  dirty: true,
  size: -1,
  equiv: new Map(),      // id -> { art, vid, pod }
  refs: new Map(),       // id -> { discussedIn: id[], mentions: id[] }
  vytList: [],           // derived virtual video items, newest first
  vytById: new Map(),    // 'vyt:<vid>' -> virtual video item
  vytByVid: new Map(),   // '<vid>' -> virtual video item
  vytCache: null,        // lazy localStorage cache
  vytFailed: new Set(),  // video IDs whose oEmbed failed this session
};
const vytItemById = LINKS.vytById;
const invalidatePairs = () => { PAIR.dirty = true; LINKS.dirty = true; invalidateFacts(); };
// What each feed's articles carry, from one pass over them, kept until they change (FF, above; a different article
// count also drops it, for articles that came or went some other way). The one rule for what kind a feed is:
// YouTube if its address is a YouTube feed or any article has a YouTube video; else a podcast if any article has
// audio that isn't a video file (mediaVideo); else a site. A feed of video files only is a site, as it always was for
// pairing, Shows and Prioritize. `art`: the first audio episode's picture; `arts`: picture → { n, d } over its episodes
// and videos; `last`: its newest article's date.
function feedMedia() {
  if (FF.map && FF.size === S.articles.size) return FF.map;
  const m = new Map();
  for (const a of S.articles.values()) {
    let p = m.get(a.feedId);
    if (!p) m.set(a.feedId, p = { video: false, audio: false, audioCount: 0, nonAudioCount: 0, audioWordsSum: 0, art: '', last: 0, arts: new Map() });
    if (a.video) p.video = true;
    else if (a.audio && !a.mediaVideo) {
      p.audio = true;
      p.audioCount++;
      p.audioWordsSum += Math.max(a.words || 0, a.fullWords || 0);
      p.art ||= a.image || '';
    } else if (!a.mediaVideo) {
      p.nonAudioCount++;
    }
    p.last = Math.max(p.last, a.date || 0);
    if (a.image && (a.audio || a.video)) { const e = p.arts.get(a.image) || { n: 0, d: 0 }; e.n++; e.d = Math.max(e.d, a.date || 0); p.arts.set(a.image, e); }
  }
  FF.map = m; FF.size = S.articles.size;
  return m;
}
const ytUrl = f => YT_FEED_RE.test(f?.url || '');
const isYtFeed = f => !!f && !f.home && (ytUrl(f) || !!feedMedia().get(f.id)?.video);
const isPodFeed = f => !!f && !f.home && !isYtFeed(f) && !!feedMedia().get(f.id)?.audio;
const isShowFeed = f => isYtFeed(f) || isPodFeed(f);
const isDedicatedPodFeed = f => {
  if (!isPodFeed(f)) return false;
  if (f.podcast === true || /podcast/i.test(f.url || '') || f.folder === 'Podcasts') return true;
  const p = feedMedia().get(f.id);
  return !!p && p.nonAudioCount === 0 && p.audioCount > 0 && (p.audioWordsSum / p.audioCount) < 250;
};
const isNarratedArticle = a => !!(
  a && a.audio && !a.mediaVideo && !a.video && !a.virtVideo
  && ((a.words || 0) >= 250 || (a.fullWords || 0) >= 250)
  && !isDedicatedPodFeed(S.feedMap.get(a.feedId))
);
const itemKind = a => {
  if (!a) return 'article';
  if (a.video || a.mediaVideo || a.virtVideo) return 'video';
  if (a.audio && !a.mediaVideo && !isNarratedArticle(a)) return 'audio';
  return 'article';
};
const pairedFeed = f => {
  const o = f?.pair ? S.feedMap.get(f.pair) : null;
  return o && o.pair === f.id ? o : null;
};
const SHARED_PLATFORMS = new Set([
  'youtube.com', 'youtu.be', 'substack.com', 'medium.com', 'blogspot.com', 'wordpress.com',
  'github.io', 'apple.com', 'npr.org', 'bbc.co.uk', 'nytimes.com', 'simplecast.com',
  'megaphone.fm', 'anchor.fm', 'libsyn.com', 'feedburner.com',
  'transistor.fm', 'buzzsprout.com', 'podbean.com', 'spreaker.com', 'acast.com', 'spotify.com',
  'soundcloud.com', 'patreon.com', 'ghost.io', 'beehiiv.com', 'buttondown.com', 'buttondown.email',
]);
const TWO_LEVEL_TLDS = new Set(['co.uk', 'org.uk', 'ac.uk', 'gov.uk', 'com.au', 'net.au', 'org.au', 'co.nz', 'co.jp', 'com.br', 'co.za', 'co.in']);
function rootDomain(u) {
  let h = host(u || '').toLowerCase();
  if (!h) return '';
  h = h.replace(/^m\./, '');
  if (h === 'bbc.com') h = 'bbc.co.uk';
  const parts = h.split('.').filter(Boolean);
  if (parts.length < 2) return '';
  const last2 = parts.slice(-2).join('.');
  const root = parts.length >= 3 && TWO_LEVEL_TLDS.has(last2) ? parts.slice(-3).join('.') : last2;
  if (SHARED_PLATFORMS.has(root) || SHARED_PLATFORMS.has(h)) return '';
  return root;
}
const feedRootDomain = f => f ? (rootDomain(f.siteUrl || '') || rootDomain(f.url || '')) : '';
const pairStopWords = new Set(['the', 'and', 'for', 'with', 'from', 'that', 'this', 'your', 'about', 'into', 'episode', 'podcast', 'podcasts', 'show', 'full', 'video', 'videos', 'official', 'clip', 'clips', 'channel', 'audio', 'feed']);
function normTitleTokens(title, strip = '') {
  let s = String(title || '').toLowerCase();
  if (strip) {
    const st = String(strip).toLowerCase().replace(/[^\p{L}\p{N}\s]+/gu, ' ').trim();
    if (st.length >= 3) s = s.split(st).join(' ');
  }
  s = s.replace(/\b(ep\.?|episode)\s*#?\d+\b/gi, ' ').replace(/[^\p{L}\p{N}\s]+/gu, ' ');
  return new Set(s.split(/\s+/).filter(w => w.length >= 2 && !pairStopWords.has(w)));
}
function extractEpNum(title) {
  const m = /(?:^|[\s([|#\-–—])(?:ep\.?|episode|#)\s*0*(\d{1,5})\b/i.exec(String(title || ''));
  return m ? m[1] : '';
}
function tokenSim(a, b) {
  if (!a.size || !b.size) return 0;
  let inter = 0;
  for (const w of a) if (b.has(w)) inter++;
  if (!inter) return 0;
  return (2 * inter) / (a.size + b.size); // Dice similarity
}
// Detects bulk-dated backfill mirror feeds (e.g. Podagen stamping dozens of older videos minutes apart)
// while avoiding false positives on legitimate daily news feeds or one-off season drops.
function isBackfillFeed(podItems) {
  const dates = podItems.map(p => p.date || 0).filter(d => d > 0).sort((a, b) => b - a);
  if (dates.length < 10) return false;
  // 10+ episodes stamped within 2 hours is unmistakable bulk backfilling
  for (let i = 0; i + 9 < dates.length; i++) {
    if (dates[i] - dates[i + 9] <= 7200e3) return true;
  }
  // Or >=40% of the feed (and >=10 episodes) bunched into a single 24h window
  const minCluster = Math.max(10, Math.ceil(dates.length * 0.4));
  for (let i = 0; i + minCluster - 1 < dates.length; i++) {
    if (dates[i] - dates[i + minCluster - 1] <= 864e5) return true;
  }
  return false;
}
function matchPairEpisodes(ytItems, podItems, ytFeed, podFeed) {
  const matched = new Map(); // ytId -> podId
  const usedYt = new Set(), usedPod = new Set();
  const manual = S.settings.epPairs || {};
  const podById = new Map(podItems.map(p => [p.id, p]));
  const ytByVid = new Map(ytItems.map(y => [y.video, y]));
  const backfill = isBackfillFeed(podItems);

  // Tier 0: explicit manual links ('' means explicitly unlinked)
  for (const y of ytItems) {
    if (!Object.prototype.hasOwnProperty.call(manual, y.id)) continue;
    const pid = manual[y.id];
    usedYt.add(y.id);
    if (pid && podById.has(pid) && !usedPod.has(pid)) {
      matched.set(y.id, pid); usedPod.add(pid);
    }
  }
  // Tier 1: direct YouTube video URL/ID inside podcast show notes or link
  const ytRe = /(?:youtube(?:-nocookie)?\.com\/(?:watch\?[^\s"'<>]*v=|embed\/|shorts\/|live\/)|youtu\.be\/)([\w-]{11})/gi;
  for (const p of podItems) {
    if (usedPod.has(p.id)) continue;
    const hay = `${p.link || ''} ${p.html || ''} ${p.text || ''}`;
    let m; ytRe.lastIndex = 0;
    while ((m = ytRe.exec(hay))) {
      const y = ytByVid.get(m[1]);
      if (y && !usedYt.has(y.id)) { matched.set(y.id, p.id); usedYt.add(y.id); usedPod.add(p.id); break; }
    }
  }
  // Tier 2 & 3: episode number + date proximity, or normalized title similarity + date/duration proximity
  const yMeta = ytItems.filter(y => !usedYt.has(y.id)).map(y => ({ a: y, ep: extractEpNum(y.title), tok: normTitleTokens(y.title, ytFeed.title) }));
  const pMeta = podItems.filter(p => !usedPod.has(p.id)).map(p => ({ a: p, ep: extractEpNum(p.title), tok: normTitleTokens(p.title, podFeed.title) }));
  const cands = [];
  for (const y of yMeta) {
    for (const p of pMeta) {
      const hasDates = (y.a.date || 0) > 0 && (p.a.date || 0) > 0;
      const days = hasDates ? Math.abs(y.a.date - p.a.date) / 864e5 : Infinity;
      const durDiff = (y.a.dur > 60 && p.a.dur > 60) ? Math.abs(y.a.dur - p.a.dur) / Math.max(y.a.dur, p.a.dur) : -1;
      let score = 0;
      if (y.ep && p.ep && y.ep === p.ep && (backfill || days <= 10)) {
        if (backfill) {
          const sim = tokenSim(y.tok, p.tok);
          if (sim >= 0.2 || (durDiff >= 0 && durDiff <= 0.25)) score = 0.78 + sim * 0.14;
        } else {
          score = 0.92 - days * 0.01;
        }
      } else if (backfill) {
        const sim = tokenSim(y.tok, p.tok);
        if (sim >= 0.65) {
          score = sim * 0.82;
          if (durDiff >= 0) { if (durDiff <= 0.15) score += 0.08; else if (durDiff >= 0.5) score -= 0.18; }
        }
      } else if (days <= 7) {
        const sim = tokenSim(y.tok, p.tok);
        if (sim >= 0.45) {
          score = sim * 0.78 + (days <= 2 ? 0.14 : (7 - days) / 7 * 0.08);
          if (durDiff >= 0) { if (durDiff <= 0.15) score += 0.08; else if (durDiff >= 0.5) score -= 0.18; }
        }
      }
      if (score >= 0.52) cands.push({ y: y.a.id, p: p.a.id, score });
    }
  }
  cands.sort((a, b) => b.score - a.score);
  for (const c of cands) {
    if (usedYt.has(c.y) || usedPod.has(c.p)) continue;
    matched.set(c.y, c.p); usedYt.add(c.y); usedPod.add(c.p);
  }
  return matched;
}
function ensurePairs() {
  if (!PAIR.dirty) return;
  PAIR.dirty = false;
  PAIR.byId.clear();
  const seen = new Set();
  const byFeed = new Map();
  for (const a of S.articles.values()) {
    const l = byFeed.get(a.feedId); l ? l.push(a) : byFeed.set(a.feedId, [a]);
  }
  for (const f of S.feeds) {
    if (!f.pair || seen.has(f.id)) continue;
    const o = S.feedMap.get(f.pair);
    if (!o || o.pair !== f.id) continue;
    seen.add(f.id); seen.add(o.id);
    const ytFeed = isYtFeed(f) ? f : isYtFeed(o) ? o : null;
    const podFeed = ytFeed === f ? o : ytFeed === o ? f : null;
    if (!ytFeed || !podFeed) continue;
    const ytItems = (byFeed.get(ytFeed.id) || []).filter(a => a.video);
    const podItems = (byFeed.get(podFeed.id) || []).filter(a => a.audio && !a.mediaVideo);
    if (!ytItems.length || !podItems.length) continue;
    for (const [yid, pid] of matchPairEpisodes(ytItems, podItems, ytFeed, podFeed)) {
      PAIR.byId.set(yid, pid);
      PAIR.byId.set(pid, yid);
    }
  }
}
function loadVytCache() {
  if (LINKS.vytCache) return LINKS.vytCache;
  try {
    const raw = lsGet(VYT_KEY, {});
    LINKS.vytCache = isObj(raw) ? raw : {};
  } catch { LINKS.vytCache = {}; }
  return LINKS.vytCache;
}
function saveVirtVideo(v) {
  if (!v) return;
  const vid = ytValid(v.video || String(v.id || '').replace(/^vyt:/, ''));
  if (!vid) return;
  const cache = loadVytCache();
  const prev = cache[vid] || {};
  const entry = {
    read: !!(v.read ?? prev.read),
    done: !!(v.done ?? prev.done),
    pos: Math.max(0, Math.floor(Number.isFinite(v.pos) ? v.pos : (prev.pos || 0))),
    dur: Math.max(0, Math.floor(Number.isFinite(v.dur) ? v.dur : (prev.dur || 0))),
    title: typeof v.title === 'string' && v.title ? v.title : (prev.title || ''),
    author: typeof v.author === 'string' ? v.author : (prev.author || ''),
    at: Date.now(),
    ...(prev.oembedAt ? { oembedAt: prev.oembedAt } : {}),
  };
  cache[vid] = entry;
  const keys = Object.keys(cache);
  if (keys.length > 400) {
    keys.sort((a, b) => (cache[b]?.at || 0) - (cache[a]?.at || 0));
    for (const k of keys.slice(400)) delete cache[k];
  }
  lsSet(VYT_KEY, cache);
  const live = LINKS.vytByVid.get(vid);
  if (live && live !== v) {
    live.read = entry.read; live.done = entry.done; live.pos = entry.pos; live.dur = entry.dur;
    if (entry.title) live.title = entry.title;
    if (entry.author) live.author = entry.author;
  }
}
function ensureLinks() {
  if (!LINKS.dirty && LINKS.size === S.articles.size) return;
  ensurePairs();
  LINKS.dirty = false;
  LINKS.size = S.articles.size;
  LINKS.equiv.clear();
  LINKS.refs.clear();
  LINKS.vytList = [];
  LINKS.vytById.clear();
  LINKS.vytByVid.clear();

  // Pass 1: classify items and build O(1) lookup indexes
  const byFeed = new Map();
  const kindMap = new Map();
  const byCanonLink = new Map();
  const byVidId = new Map();
  const byPodLink = new Map();
  const byPodAudio = new Map();
  const pushMap = (m, k, v) => { let l = m.get(k); if (!l) m.set(k, l = []); l.push(v); };

  for (const a of S.articles.values()) {
    if (a.home) continue;
    const f = S.feedMap.get(a.feedId);
    const kind = itemKind(a);
    kindMap.set(a.id, kind);
    pushMap(byFeed, a.feedId, a);
    if (!f) continue;
    if (kind === 'article') {
      const lc = linkCanon(a.link, f);
      if (lc) pushMap(byCanonLink, lc, a);
    } else if (kind === 'video' && a.video && !a.virtVideo) {
      if (!byVidId.has(a.video)) byVidId.set(a.video, a);
    } else if (kind === 'audio') {
      const lc = linkCanon(a.link, f);
      if (lc) pushMap(byPodLink, lc, a);
      if (/^https?:\/\//i.test(a.audio || '')) pushMap(byPodAudio, canonUrl(a.audio), a);
    }
  }

  // Tier 1: Equivalents ({ art, vid, pod })
  const equivGroups = LINKS.equiv;
  const roleOf = a => {
    const k = kindMap.get(a.id);
    if (k === 'video' && a.video && !a.virtVideo) return 'vid';
    if (k === 'audio') return 'pod';
    return 'art';
  };
  const linkEquiv = (a, b) => {
    if (!a || !b || a.id === b.id) return;
    const ra = roleOf(a), rb = roleOf(b);
    if (ra === rb) return;
    let ga = equivGroups.get(a.id), gb = equivGroups.get(b.id);
    if (ga && ga === gb) return;
    if (!ga && !gb) {
      const g = { art: null, vid: null, pod: null };
      g[ra] = a.id; g[rb] = b.id;
      equivGroups.set(a.id, g); equivGroups.set(b.id, g);
      return;
    }
    if (ga && !gb) {
      if (ga[rb]) return;
      ga[rb] = b.id; equivGroups.set(b.id, ga);
      return;
    }
    if (!ga && gb) {
      if (gb[ra]) return;
      gb[ra] = a.id; equivGroups.set(a.id, gb);
      return;
    }
    // Merge gb into ga only if no conflicting slots
    for (const slot of ['art', 'vid', 'pod']) {
      if (ga[slot] && gb[slot] && ga[slot] !== gb[slot]) return;
    }
    for (const slot of ['art', 'vid', 'pod']) {
      if (gb[slot] && !ga[slot]) { ga[slot] = gb[slot]; equivGroups.set(gb[slot], ga); }
      else if (gb[slot]) equivGroups.set(gb[slot], ga);
    }
  };

  // Seed Tier 1 from ensurePairs() (vid <-> pod)
  const seededPairs = new Set();
  for (const [id, pid] of PAIR.byId) {
    if (seededPairs.has(id) || seededPairs.has(pid)) continue;
    const a = S.articles.get(id), b = S.articles.get(pid);
    if (a && b) { linkEquiv(a, b); seededPairs.add(id); seededPairs.add(pid); }
  }

  // Match companion site feeds (explicit sitePair OR non-platform rootDomain)
  const siteFeeds = S.feeds.filter(f => !f.home && !isShowFeed(f));
  if (siteFeeds.length) {
    const siteById = new Map(siteFeeds.map(f => [f.id, f]));
    const sitesByDom = new Map();
    for (const sf of siteFeeds) {
      const dom = feedRootDomain(sf);
      if (dom) pushMap(sitesByDom, dom, sf);
    }
    const pairKeys = new Set();
    const pairsToMatch = [];
    const addSiteMedia = (sf, mf) => {
      if (!sf || !mf || sf.id === mf.id) return;
      const key = sf.id + '|' + mf.id;
      if (pairKeys.has(key)) return;
      pairKeys.add(key);
      pairsToMatch.push([sf, mf]);
    };
    for (const mf of S.feeds) {
      if (mf.home || !isShowFeed(mf)) continue;
      const pf = pairedFeed(mf);
      const explicitId = mf.sitePair || pf?.sitePair || '';
      if (explicitId) addSiteMedia(siteById.get(explicitId), mf);
      const dom = feedRootDomain(mf) || feedRootDomain(pf);
      if (dom && sitesByDom.has(dom)) {
        for (const sf of sitesByDom.get(dom)) addSiteMedia(sf, mf);
      }
    }
    for (const [sf, mf] of pairsToMatch) {
      const siteArts = (byFeed.get(sf.id) || []).filter(a => kindMap.get(a.id) === 'article');
      const mediaItems = (byFeed.get(mf.id) || []).filter(a => {
        const k = kindMap.get(a.id);
        return (k === 'video' && a.video && !a.virtVideo) || k === 'audio';
      });
      if (!siteArts.length || !mediaItems.length) continue;
      siteArts.sort((a, b) => (a.date || 0) - (b.date || 0));
      const sDates = siteArts.map(a => a.date || 0);
      const sByLink = new Map(), sByEmbed = new Map(), sByEp = new Map();
      const sTokCache = new Map();
      const sTokOf = a => { let t = sTokCache.get(a.id); if (!t) sTokCache.set(a.id, t = normTitleTokens(a.title, sf.title)); return t; };
      for (const art of siteArts) {
        const lc = linkCanon(art.link, sf);
        if (lc && !sByLink.has(lc)) sByLink.set(lc, art);
        for (const vid of itemEmbedVids(art).embeds) pushMap(sByEmbed, vid, art);
        const ep = extractEpNum(art.title);
        if (ep) pushMap(sByEp, ep, art);
      }
      const lowerBound = val => {
        let lo = 0, hi = sDates.length;
        while (lo < hi) { const mid = (lo + hi) >> 1; if (sDates[mid] < val) lo = mid + 1; else hi = mid; }
        return lo;
      };
      const cands = [];
      const seenPair = new Set();
      const addCand = (m, s, score) => {
        const k = m.id + '|' + s.id;
        if (seenPair.has(k)) return;
        seenPair.add(k);
        cands.push({ m, s, score });
      };
      for (const med of mediaItems) {
        const mlc = linkCanon(med.link, mf);
        if (mlc) {
          const hit = sByLink.get(mlc);
          if (hit) addCand(med, hit, 1.0);
        }
        if (med.video && sByEmbed.has(med.video)) {
          for (const hit of sByEmbed.get(med.video)) addCand(med, hit, 0.98);
        }
        const mEp = extractEpNum(med.title);
        const mDate = med.date || 0;
        if (mEp && mDate > 0 && sByEp.has(mEp)) {
          for (const hit of sByEp.get(mEp)) {
            if ((hit.date || 0) <= 0) continue;
            const days = Math.abs(hit.date - mDate) / 864e5;
            if (days <= 10) addCand(med, hit, 0.90 - days * 0.01);
          }
        }
        if (mDate > 0) {
          let mTok = null;
          const start = lowerBound(mDate - 7 * 864e5);
          for (let i = start; i < siteArts.length; i++) {
            const hit = siteArts[i], hDate = sDates[i];
            if (hDate <= 0) continue;
            if (hDate > mDate + 7 * 864e5) break;
            mTok ||= normTitleTokens(med.title, mf.title);
            const sim = tokenSim(sTokOf(hit), mTok);
            if (sim >= 0.62) {
              const days = Math.abs(hDate - mDate) / 864e5;
              addCand(med, hit, sim * 0.80 - days * 0.005);
            }
          }
        }
      }
      cands.sort((a, b) => b.score - a.score);
      const usedM = new Set(), usedS = new Set();
      for (const c of cands) {
        if (usedM.has(c.m.id) || usedS.has(c.s.id)) continue;
        usedM.add(c.m.id); usedS.add(c.s.id);
        linkEquiv(c.m, c.s);
      }
    }
  }

  // Tier 2: References ({ discussedIn, mentions })
  const refDiscussed = new Map(), refMentions = new Map();
  const addSet = (m, k, v) => { let s = m.get(k); if (!s) m.set(k, s = new Set()); s.add(v); };
  const isSameEquivOrDup = (a, b) => {
    if (a.id === b.id) return true;
    const ga = equivGroups.get(a.id);
    if (ga && (ga.art === b.id || ga.vid === b.id || ga.pod === b.id)) return true;
    const da = dupKey(a);
    return !!(da && da === dupKey(b));
  };

  for (const a of S.articles.values()) {
    if (a.home || !S.feedMap.has(a.feedId)) continue;
    const kind = kindMap.get(a.id);
    if (kind === 'audio' || kind === 'video') {
      const links = itemCanonLinks(a);
      for (let i = 0; i < links.length; i++) {
        const hits = byCanonLink.get(links[i]);
        if (!hits) continue;
        for (const art of hits) {
          if (isSameEquivOrDup(a, art)) continue;
          addSet(refMentions, a.id, art.id);
          addSet(refDiscussed, art.id, a.id);
        }
      }
    } else {
      const ev = itemEmbedVids(a);
      const allVids = ev.links.length ? ev.embeds.concat(ev.links) : ev.embeds;
      for (let i = 0; i < allVids.length; i++) {
        const v = byVidId.get(allVids[i]);
        if (!v || isSameEquivOrDup(a, v)) continue;
        addSet(refDiscussed, a.id, v.id);
        addSet(refMentions, v.id, a.id);
      }
      const links = itemCanonLinks(a);
      for (let i = 0; i < links.length; i++) {
        const cl = links[i];
        const ph = byPodLink.get(cl);
        if (ph) for (const p of ph) {
          if (isSameEquivOrDup(a, p)) continue;
          addSet(refDiscussed, a.id, p.id);
          addSet(refMentions, p.id, a.id);
        }
        const pa = byPodAudio.get(cl);
        if (pa) for (const p of pa) {
          if (isSameEquivOrDup(a, p)) continue;
          addSet(refDiscussed, a.id, p.id);
          addSet(refMentions, p.id, a.id);
        }
      }
    }
  }
  const sortIdsDesc = set => {
    if (!set || !set.size) return [];
    const arr = [...set];
    if (arr.length > 1) arr.sort((x, y) => (S.articles.get(y)?.date || 0) - (S.articles.get(x)?.date || 0));
    return arr;
  };
  const allRefIds = new Set([...refDiscussed.keys(), ...refMentions.keys()]);
  for (const id of allRefIds) {
    LINKS.refs.set(id, {
      discussedIn: sortIdsDesc(refDiscussed.get(id)),
      mentions: sortIdsDesc(refMentions.get(id)),
    });
  }

  // Tier 3: Unsubscribed article YouTube videos
  const cache = loadVytCache();
  const subArts = [];
  for (const a of S.articles.values()) {
    if (a.home || !S.feedMap.has(a.feedId)) continue;
    if (kindMap.get(a.id) === 'article') subArts.push(a);
  }
  subArts.sort((a, b) => (b.date || 0) - (a.date || 0));
  for (const a of subArts) {
    const ev = itemEmbedVids(a);
    const cands = ev.links.length <= 3 ? (ev.links.length ? ev.embeds.concat(ev.links) : ev.embeds) : ev.embeds;
    if (!cands.length) continue;
    for (const vid of cands) {
      if (!ytValid(vid) || byVidId.has(vid)) continue;
      let existing = LINKS.vytByVid.get(vid);
      if (existing) {
        if (!existing.sourceIds.includes(a.id)) existing.sourceIds.push(a.id);
        continue;
      }
      const saved = cache[vid] || {};
      const v = {
        id: 'vyt:' + vid,
        virtVideo: true,
        video: vid,
        feedId: a.feedId,
        viaFeedId: a.feedId,
        sourceIds: [a.id],
        title: saved.title || a.title,
        author: saved.author || '',
        date: a.date || 0,
        image: 'https://i.ytimg.com/vi/' + vid + '/hqdefault.jpg',
        link: 'https://www.youtube.com/watch?v=' + vid,
        html: a.html || '',
        text: a.text || '',
        words: a.words || 0,
        read: !!saved.read,
        done: !!saved.done,
        pos: saved.pos || 0,
        dur: saved.dur || 0,
        starred: false,
      };
      LINKS.vytByVid.set(vid, v);
      LINKS.vytById.set(v.id, v);
      LINKS.vytList.push(v);
    }
  }
}
function equivOf(a) {
  if (!a) return { art: null, vid: null, pod: null };
  ensureLinks();
  const g = LINKS.equiv.get(a.id);
  if (g) {
    return {
      art: g.art ? S.articles.get(g.art) || null : null,
      vid: g.vid ? S.articles.get(g.vid) || null : null,
      pod: g.pod ? S.articles.get(g.pod) || null : null,
    };
  }
  if (a.virtVideo) return { art: null, vid: a, pod: null };
  const k = itemKind(a);
  return {
    art: k === 'article' ? a : null,
    vid: k === 'video' && a.video ? a : null,
    pod: k === 'audio' ? a : null,
  };
}
function refsOf(a) {
  if (!a) return { discussedIn: [], mentions: [] };
  ensureLinks();
  const r = LINKS.refs.get(a.id);
  if (!r) return { discussedIn: [], mentions: [] };
  return {
    discussedIn: r.discussedIn.map(id => S.articles.get(id)).filter(Boolean),
    mentions: r.mentions.map(id => S.articles.get(id)).filter(Boolean),
  };
}
function articleVideos() {
  ensureLinks();
  return LINKS.vytList;
}
function getVirtVideo(id) {
  if (!id || typeof id !== 'string') return null;
  ensureLinks();
  if (LINKS.vytById.has(id)) return LINKS.vytById.get(id);
  if (!id.startsWith('vyt:')) return LINKS.vytById.get('vyt:' + id) || null;
  return null;
}
const getItem = id => id ? (S.articles.get(id) || (String(id).startsWith('vyt:') ? getVirtVideo(id) : null)) : null;

let vytEnrichActive = 0;
const vytEnrichQueue = [];
function enrichVirtVideos(vids, onUpdate) {
  if (!Array.isArray(vids) || !vids.length) return;
  if (navigator.onLine === false || (!APP_FETCH && !WEB_PAGE)) return;
  const cache = loadVytCache();
  for (const item of vids) {
    const v = typeof item === 'string' ? getVirtVideo(item) : item;
    if (!v || !v.virtVideo) continue;
    const vid = ytValid(v.video);
    if (!vid || LINKS.vytFailed.has(vid)) continue;
    if (cache[vid]?.author || (cache[vid]?.title && cache[vid].title !== v.title)) continue;
    if (cache[vid]?.oembedAt && Date.now() - cache[vid].oembedAt < 7 * 864e5) continue;
    if (vytEnrichQueue.some(j => j.vid === vid)) continue;
    vytEnrichQueue.push({ vid, v, onUpdate });
  }
  const pump = () => {
    while (vytEnrichActive < 3 && vytEnrichQueue.length) {
      const job = vytEnrichQueue.shift();
      vytEnrichActive++;
      (async () => {
        try {
          const url = `https://www.youtube.com/oembed?url=${encodeURIComponent('https://www.youtube.com/watch?v=' + job.vid)}&format=json`;
          const data = await fetchText(url, t => JSON.parse(t));
          const title = typeof data?.title === 'string' ? data.title.trim() : '';
          const author = typeof data?.author_name === 'string' ? data.author_name.trim() : '';
          if (!title && !author) { LINKS.vytFailed.add(job.vid); return; }
          const live = LINKS.vytByVid.get(job.vid) || job.v;
          if (title) live.title = title;
          if (author) live.author = author;
          saveVirtVideo(live);
          const c = loadVytCache();
          if (c[job.vid]) { c[job.vid].oembedAt = Date.now(); lsSet(VYT_KEY, c); }
          job.onUpdate?.(live);
        } catch {
          LINKS.vytFailed.add(job.vid);
        } finally {
          vytEnrichActive--;
          pump();
        }
      })();
    }
  };
  pump();
}

function pairedArticle(a) {
  if (!a) return null;
  ensurePairs();
  const pid = PAIR.byId.get(a.id);
  return pid ? S.articles.get(pid) || null : null;
}
function pairRole(a) {
  if (!a) return { vid: null, pod: null, art: null };
  if (a.virtVideo && a.video) return { vid: a, pod: null, art: null };
  const partner = pairedArticle(a);
  const eq = equivOf(a);
  if (a.video && !a.virtVideo) return { vid: a, pod: partner?.audio && !partner.mediaVideo ? partner : null, art: eq.art };
  if (a.audio && !a.mediaVideo) return { vid: partner?.video ? partner : null, pod: a, art: eq.art };
  return { vid: null, pod: null, art: eq.art };
}
function epOffset(vidId, feedId) {
  if (vidId && S.settings.epOffsets && Number.isFinite(S.settings.epOffsets[vidId])) return S.settings.epOffsets[vidId];
  if (feedId && S.settings.feedOffsets && Number.isFinite(S.settings.feedOffsets[feedId])) return S.settings.feedOffsets[feedId];
  return 0;
}
function setEpOffset(vidId, feedId, secs) {
  const v = Math.max(-600, Math.min(600, Math.round(secs)));
  S.settings.epOffsets ||= {}; S.settings.feedOffsets ||= {};
  if (vidId) {
    if (v === 0) delete S.settings.epOffsets[vidId]; else S.settings.epOffsets[vidId] = v;
    const keys = Object.keys(S.settings.epOffsets);
    if (keys.length > 200) keys.slice(0, keys.length - 160).forEach(k => delete S.settings.epOffsets[k]);
  }
  if (feedId) { if (v === 0) delete S.settings.feedOffsets[feedId]; else S.settings.feedOffsets[feedId] = v; }
  saveSettings();
  doctorSync(true);
  updateVideoUI();
}
function syncPairedState(a, { pos, done, read } = {}) {
  syncDupRead(a, read);
  if (!a || PAIR.syncing) return;
  const eq = equivOf(a);
  const partner = pairedArticle(a);
  const targets = new Set();
  if (read !== undefined) {
    if (eq.art && eq.art.id !== a.id) targets.add(eq.art);
    if (eq.vid && eq.vid.id !== a.id) targets.add(eq.vid);
    if (eq.pod && eq.pod.id !== a.id) targets.add(eq.pod);
  }
  if (partner && partner.id !== a.id) targets.add(partner);
  if (!targets.size) return;
  PAIR.syncing = true;
  try {
    for (const target of targets) {
      let dirty = false;
      if (read !== undefined && !!target.read !== !!read) { target.read = !!read; dirty = true; }
      if (partner && target.id === partner.id) {
        if (done !== undefined && !!target.done !== !!done) {
          target.done = !!done;
          if (done) target.pos = 0;
          dirty = true;
        }
        if (pos !== undefined && !target.done) {
          const { vid } = pairRole(a);
          const off = epOffset(vid?.id, vid?.feedId);
          const mapped = Math.max(0, Math.floor(a.video ? pos + off : pos - off));
          if (mapped > 0 && mapped !== target.pos) { target.pos = mapped; dirty = true; }
        }
      }
      if (dirty) { markDirty(target); updateItem(target); }
    }
  } finally { PAIR.syncing = false; }
}
function pairFeeds(idA, idB) {
  const a = S.feedMap.get(idA), b = S.feedMap.get(idB);
  if (!a || !b || a.id === b.id) return;
  const now = Date.now();
  if (a.pair && a.pair !== b.id) { const old = S.feedMap.get(a.pair); if (old) { old.pair = ''; old.pat = old.at = now; } }
  if (b.pair && b.pair !== a.id) { const old = S.feedMap.get(b.pair); if (old) { old.pair = ''; old.pat = old.at = now; } }
  a.pair = b.id; b.pair = a.id; a.pat = b.pat = a.at = b.at = now;
  if (a.sitePair && !b.sitePair) { b.sitePair = a.sitePair; b.ft = { ...b.ft, sitePair: now }; }
  else if (b.sitePair && !a.sitePair) { a.sitePair = b.sitePair; a.ft = { ...a.ft, sitePair: now }; }
  invalidatePairs(); saveFeeds(); syncSoon(); render(); doctorSync(true);
  haptic('success');
  toast(`Paired ${a.title} with ${b.title}`);
}
function unpairFeed(id) {
  const a = S.feedMap.get(id); if (!a || !a.pair) return;
  const now = Date.now(), b = S.feedMap.get(a.pair);
  a.pair = ''; a.pat = a.at = now;
  if (b && b.pair === a.id) { b.pair = ''; b.pat = b.at = now; }
  invalidatePairs(); saveFeeds(); syncSoon(); render(); doctorSync(true);
  toast(`Unpaired ${a.title}`);
}
function pairSiteFeed(mediaFeedId, siteFeedId) {
  const mf = S.feedMap.get(mediaFeedId), sf = S.feedMap.get(siteFeedId);
  if (!mf || !sf || mf.id === sf.id || mf.home || sf.home) return;
  if (isShowFeed(sf) || !isShowFeed(mf)) return;
  const now = Date.now();
  mf.sitePair = sf.id;
  mf.ft = { ...mf.ft, sitePair: now };
  mf.at = now;
  const partner = pairedFeed(mf);
  if (partner && isShowFeed(partner)) {
    partner.sitePair = sf.id;
    partner.ft = { ...partner.ft, sitePair: now };
    partner.at = now;
  }
  invalidatePairs(); saveFeeds(); syncSoon(); render(); doctorSync(true);
  haptic('success');
  toast(`Linked ${sf.title} with ${mf.title}`);
}
function unpairSiteFeed(feedId) {
  const f = S.feedMap.get(feedId);
  if (!f || f.home) return;
  const now = Date.now();
  let changed = false;
  if (isShowFeed(f)) {
    if (f.sitePair) { delete f.sitePair; f.ft = { ...f.ft, sitePair: now }; f.at = now; changed = true; }
    const partner = pairedFeed(f);
    if (partner && partner.sitePair) { delete partner.sitePair; partner.ft = { ...partner.ft, sitePair: now }; partner.at = now; changed = true; }
  } else {
    for (const x of S.feeds) {
      if (x.sitePair === f.id) { delete x.sitePair; x.ft = { ...x.ft, sitePair: now }; x.at = now; changed = true; }
    }
  }
  if (!changed) return;
  invalidatePairs(); saveFeeds(); syncSoon(); render(); doctorSync(true);
  toast(isShowFeed(f) ? `Unlinked website from ${f.title}` : `Unlinked companion website for ${f.title}`);
}
function creatorGroup(feedOrId) {
  const f = typeof feedOrId === 'string' ? S.feedMap.get(feedOrId) : feedOrId;
  if (!f || f.home) return { site: null, pod: null, yt: null };
  if (isYtFeed(f)) {
    const p = pairedFeed(f), pod = p && isPodFeed(p) ? p : null;
    const sid = f.sitePair || pod?.sitePair || '';
    const s = sid ? S.feedMap.get(sid) : null;
    return { site: s && !isShowFeed(s) && !s.home ? s : null, pod, yt: f };
  }
  if (isPodFeed(f)) {
    const p = pairedFeed(f), yt = p && isYtFeed(p) ? p : null;
    const sid = f.sitePair || yt?.sitePair || '';
    const s = sid ? S.feedMap.get(sid) : null;
    return { site: s && !isShowFeed(s) && !s.home ? s : null, pod: f, yt };
  }
  let pod = null, yt = null;
  for (const x of S.feeds) {
    if (x.sitePair !== f.id) continue;
    if (!yt && isYtFeed(x)) yt = x;
    else if (!pod && isPodFeed(x)) pod = x;
    if (yt && pod) break;
  }
  if (pod && !yt) { const p = pairedFeed(pod); if (p && isYtFeed(p)) yt = p; }
  if (yt && !pod) { const p = pairedFeed(yt); if (p && isPodFeed(p)) pod = p; }
  return { site: f, pod, yt };
}
function setManualEpPair(vidId, podId) {
  S.settings.epPairs ||= {};
  if (podId) {
    for (const [k, v] of Object.entries(S.settings.epPairs)) if (k !== vidId && v === podId) delete S.settings.epPairs[k];
  }
  if (podId === undefined) delete S.settings.epPairs[vidId];
  else S.settings.epPairs[vidId] = podId;
  const keys = Object.keys(S.settings.epPairs);
  if (keys.length > 200) keys.slice(0, keys.length - 160).forEach(k => delete S.settings.epPairs[k]);
  saveSettings(); invalidatePairs(); render(); doctorSync(true);
}
function suggestedPairs() {
  const dismissed = new Set(S.settings.pairDismissed || []);
  const yts = S.feeds.filter(f => !f.pair && isYtFeed(f));
  const pods = S.feeds.filter(f => !f.pair && isPodFeed(f));
  if (!yts.length || !pods.length) return [];
  const byFeed = new Map();
  for (const a of S.articles.values()) {
    const l = byFeed.get(a.feedId); l ? l.push(a) : byFeed.set(a.feedId, [a]);
  }
  const ytMeta = yts.map(f => ({
    f,
    cid: (/channel_id=(UC[\w-]{22})/.exec(f.url) || [])[1] || '',
    tok: normTitleTokens(f.title),
    arts: (byFeed.get(f.id) || []).filter(a => a.video).sort((a, b) => (b.date || 0) - (a.date || 0)).slice(0, 20),
  }));
  const all = [];
  for (const p of pods) {
    const pTok = normTitleTokens(p.title);
    const pArts = (byFeed.get(p.id) || []).filter(a => a.audio && !a.mediaVideo).sort((a, b) => (b.date || 0) - (a.date || 0)).slice(0, 25);
    const pHay = pArts.slice(0, 10).map(a => `${a.link || ''} ${a.html || ''}`).join(' ');
    for (const ym of ytMeta) {
      const y = ym.f, key = [y.id, p.id].sort().join('|');
      if (dismissed.has(key)) continue;
      let score = tokenSim(pTok, ym.tok);
      // For single-token overlap by title alone, require both stripped titles to be that exact token (avoids "Tech News" vs "Tech Podcast")
      if (score > 0 && score < 0.95) {
        let inter = 0; for (const w of pTok) if (ym.tok.has(w)) inter++;
        if (inter < 2 && !(pTok.size === 1 && ym.tok.size === 1)) score = 0;
      }
      if (ym.cid && pHay.includes(ym.cid)) score = Math.max(score, 0.98);
      const ov = pairVerifyEpisodes(ym.arts, pArts, y.title, p.title);
      if (ov.total >= 2) score = Math.max(score, 0.99);
      else if (ov.total === 1 && (ov.direct >= 1 || score >= 0.4)) score = Math.max(score, 0.85);
      if (score >= 0.65) all.push({ yt: y, pod: p, score, key, matched: ov.total });
    }
  }
  all.sort((a, b) => b.score - a.score || b.matched - a.matched);
  const usedYt = new Set(), usedPod = new Set(), out = [];
  for (const x of all) {
    if (usedYt.has(x.yt.id) || usedPod.has(x.pod.id)) continue;
    usedYt.add(x.yt.id); usedPod.add(x.pod.id); out.push(x);
  }
  return out;
}

/* ---------- automatic pairing candidate discovery & verification ---------- */
const PAIR_YT_RESERVED = new Set([
  'watch', 'shorts', 'live', 'embed', 'v', 'playlist', 'results', 'feed', 'feeds', 'channel',
  'c', 'user', 'gaming', 'music', 'premium', 'tv', 'kids', 'about', 'creators', 'ads',
  'howyoutubeworks', 'intl', 't', 'redirect', 'account', 'clip', 'post', 'hashtag', 'podcasts',
  'courses', 'iframe_api', 'player_api', 'oembed', 'subscribe_widget', 'attribution_link',
  'watch_videos', 'signin', 'studio',
]);
const pairStripInvis = s => String(s || '').replace(/[\u200b-\u200f\u2060\ufeff]/g, '');
const pairDecodeAmp = s => String(s || '').replace(/&amp;/gi, '&');
const pairInitial = s => [...(String(s || '?').trim() || '?')][0] || '?';
function pairNormFeedUrl(u) {
  const s = String(u || '').trim();
  try {
    const x = new URL(s);
    if (x.protocol === 'http:') x.protocol = 'https:';
    if ((x.protocol === 'https:' && x.port === '443') || (x.protocol === 'http:' && x.port === '80')) x.port = '';
    x.hostname = x.hostname.toLowerCase();
    return x.href.replace(/\/+$/, '');
  } catch { return s.replace(/\/+$/, ''); }
}
function pairTrimParsed(parsed) {
  if (!parsed) return null;
  const all = parsed.items || [];
  const items = [...all].sort((a, b) => (b.date || 0) - (a.date || 0)).slice(0, 40);
  return { title: parsed.title || '', link: parsed.link || '', desc: '', author: parsed.author || '', art: parsed.art || '', items, trimmed: all.length > items.length };
}
function pairCacheSet(key, items) {
  PAIR.cache.delete(key);
  PAIR.cache.set(key, { at: Date.now(), items });
  while (PAIR.cache.size > 10) PAIR.cache.delete(PAIR.cache.keys().next().value);
}

async function pairMapLimit(items, limit, fn) {
  const out = new Array(items.length);
  let i = 0;
  const worker = async () => {
    while (i < items.length) {
      const idx = i++;
      try { out[idx] = await fn(items[idx], idx); } catch { out[idx] = null; }
    }
  };
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
  return out;
}

// Stricter episode overlap used during candidate discovery so podcasts that link to other creators'
// YouTube videos (e.g. tech discussion shows) don't produce false-positive direct matches.
function pairVerifyEpisodes(ytItems, podItems, ytTitle, podTitle) {
  const nonShorts = ytItems.filter(y => y.video && !isShort(y));
  const ytByVid = new Map(nonShorts.map(y => [y.video, y]));
  const usedYt = new Set(), usedPod = new Set();
  let direct = 0, epNum = 0, titleHits = 0;
  const ytRe = /(?:youtube(?:-nocookie)?\.com\/(?:watch\?[^\s"'<>]*v=|embed\/|shorts\/|live\/)|youtu\.be\/)([\w-]{11})/gi;
  for (let pi = 0; pi < podItems.length; pi++) {
    const p = podItems[pi];
    const hay = `${p.link || ''} ${p.html || ''} ${p.text || ''}`;
    const pTok = normTitleTokens(p.title, podTitle), pEp = extractEpNum(p.title);
    let m; ytRe.lastIndex = 0;
    while ((m = ytRe.exec(hay))) {
      const y = ytByVid.get(m[1]);
      if (!y || usedYt.has(y.video) || usedPod.has(pi)) continue;
      const yTok = normTitleTokens(y.title, ytTitle), yEp = extractEpNum(y.title);
      const hasDates = (y.date || 0) > 0 && (p.date || 0) > 0;
      const days = hasDates ? Math.abs(y.date - p.date) / 864e5 : Infinity;
      const sim = tokenSim(yTok, pTok);
      if ((yEp && pEp && yEp === pEp) || (days <= 14 && sim >= 0.25) || sim >= 0.45) {
        usedYt.add(y.video); usedPod.add(pi); direct++; break;
      }
    }
  }
  const yMeta = nonShorts.filter(y => !usedYt.has(y.video)).map(y => ({ y, ep: extractEpNum(y.title), tok: normTitleTokens(y.title, ytTitle) }));
  const pMeta = podItems.map((p, pi) => ({ p, pi, ep: extractEpNum(p.title), tok: normTitleTokens(p.title, podTitle) })).filter(x => !usedPod.has(x.pi));
  const backfill = isBackfillFeed(podItems);
  const cands = [];
  for (const ym of yMeta) {
    for (const pm of pMeta) {
      const hasDates = (ym.y.date || 0) > 0 && (pm.p.date || 0) > 0;
      const days = hasDates ? Math.abs(ym.y.date - pm.p.date) / 864e5 : Infinity;
      let score = 0, kind = '';
      if (ym.ep && pm.ep && ym.ep === pm.ep && (backfill || days <= 10)) {
        if (backfill) {
          const sim = tokenSim(ym.tok, pm.tok);
          if (sim >= 0.2) { score = 0.78 + sim * 0.14; kind = 'ep'; }
        } else {
          score = 0.92 - days * 0.01; kind = 'ep';
        }
      } else if (backfill) {
        const sim = tokenSim(ym.tok, pm.tok);
        if (sim >= 0.65) { score = sim * 0.82; kind = 'title'; }
      } else if (days <= 7) {
        const sim = tokenSim(ym.tok, pm.tok);
        if (sim >= 0.45) { score = sim * 0.78 + (days <= 2 ? 0.14 : (7 - days) / 7 * 0.08); kind = 'title'; }
      }
      if (score >= 0.52) cands.push({ score, kind, vid: ym.y.video, pi: pm.pi });
    }
  }
  cands.sort((a, b) => b.score - a.score);
  for (const c of cands) {
    if (usedYt.has(c.vid) || usedPod.has(c.pi)) continue;
    usedYt.add(c.vid); usedPod.add(c.pi);
    if (c.kind === 'ep') epNum++; else titleHits++;
  }
  return { total: direct + epNum + titleHits, direct, epNum, titleHits, ytTotal: nonShorts.length };
}

function pairExtractYtLinks(raw) {
  const text = pairDecodeAmp(pairStripInvis(raw));
  const channels = new Set(), videos = new Set();
  const explicitRe = /https?:\/\/(?:www\.|m\.|music\.)?youtube\.com\/(channel\/UC[\w-]{22}|@[\w.-]+|c\/[\w.-]+|user\/[\w.-]+)/gi;
  let m;
  while ((m = explicitRe.exec(text))) {
    channels.add('https://www.youtube.com/' + m[1].replace(/[.,);\]/"']+$/, ''));
  }
  const vanityRe = /https?:\/\/(?:www\.|m\.)?youtube\.com\/([a-z0-9_-]{3,50})(?=[/?#"'\s<>)]|$)/gi;
  while ((m = vanityRe.exec(text))) {
    const slug = m[1].replace(/[.,);\]]+$/, '');
    if (slug && !PAIR_YT_RESERVED.has(slug.toLowerCase())) channels.add('https://www.youtube.com/' + slug);
  }
  const vidRe = /(?:youtube(?:-nocookie)?\.com\/(?:watch\?[^\s"'<>]*v=|embed\/|shorts\/|live\/)|youtu\.be\/)([\w-]{11})/gi;
  while ((m = vidRe.exec(text))) videos.add(m[1]);
  return { channels: [...channels], videos: [...videos] };
}

async function pairItunesSearch(term, entity = 'podcast', limit = 10) {
  const url = `https://itunes.apple.com/search?media=podcast&entity=${encodeURIComponent(entity)}&term=${encodeURIComponent(term)}&limit=${limit}`;
  const result = await fetchText(url, t => JSON.parse(t));
  return Array.isArray(result?.results) ? result.results : [];
}
async function pairItunesLookup(id) {
  const result = await fetchText(`https://itunes.apple.com/lookup?id=${encodeURIComponent(id)}&entity=podcast`, t => JSON.parse(t));
  return Array.isArray(result?.results) ? result.results.find(r => r.feedUrl) || null : null;
}
async function pairYtOembed(videoId) {
  const url = `https://www.youtube.com/oembed?url=${encodeURIComponent('https://www.youtube.com/watch?v=' + videoId)}&format=json`;
  const result = await fetchText(url, t => JSON.parse(t));
  const au = toHttps(safeUrl(result?.author_url || ''));
  return /^https?:\/\/(?:www\.|m\.)?youtube\.com\//i.test(au) ? au : '';
}

// App-Store-safe channel resolution: direct UC id (channel or Atom feed), video URL via official oEmbed,
// else standard <link rel="alternate"> feed autodiscovery.
async function pairResolveYtChannel(rawUrl, depth = 0) {
  if (depth > 1) return null;
  const url = toHttps(safeUrl(rawUrl));
  if (!url || !/^https?:\/\/(?:(?:www|m|music)\.)?(?:youtube\.com|youtu\.be)\//i.test(url)) return null;
  const direct = /(?:\/channel\/|[?&]channel_id=)(UC[\w-]{22})/.exec(url);
  if (direct) return { channelId: direct[1], feedUrl: ytFeedUrl(direct[1]) };
  const vid = ytId(url);
  if (vid) {
    const au = await pairYtOembed(vid).catch(() => '');
    return au ? pairResolveYtChannel(au, depth + 1) : null;
  }
  const html = await fetchText(url);
  const links = (html.match(/<link\b[^>]*>/gi) || []).join('');
  const feed = $$('link[rel~="alternate"][href]', new DOMParser().parseFromString(links, 'text/html'))
    .map(l => absUrl(l.getAttribute('href'), url))
    .find(x => YT_CHANNEL_FEED_RE.test(x));
  if (feed) {
    const cid = YT_CHANNEL_FEED_RE.exec(feed)[1];
    return { channelId: cid, feedUrl: ytFeedUrl(cid) };
  }
  return null;
}

// Fallback for Podcast -> YouTube when show notes and homepage don't link to YouTube:
// queries Wikidata's public MediaWiki Action API (CC0, keyless, CORS: *) for property P2397 (YouTube channel ID).
async function pairWikidataYt(title, author = '') {
  const queries = [];
  const pushQ = q => { q = String(q || '').replace(/\s+/g, ' ').trim(); if (q.length >= 2 && !queries.includes(q)) queries.push(q); };
  const shortTitle = String(title || '').split(/\s+(?:with|w\/|hosted by)\s+|\s*[:|–—]\s*/i)[0].trim();
  pushQ(title);
  if (shortTitle && shortTitle.toLowerCase() !== String(title || '').trim().toLowerCase()) {
    pushQ(shortTitle + ' podcast');
    pushQ(shortTitle);
  } else if (!/podcast/i.test(title || '')) {
    pushQ(title + ' podcast');
  }
  if (author && author.toLowerCase() !== String(title || '').toLowerCase()) pushQ(author);
  const entityIds = new Set();
  await pairMapLimit(queries.slice(0, 3), 3, async q => {
    const u = `https://www.wikidata.org/w/api.php?action=wbsearchentities&language=en&format=json&origin=*&limit=4&search=${encodeURIComponent(q)}`;
    const result = await fetchText(u, t => JSON.parse(t));
    for (const h of result?.search || []) if (/^Q\d+$/.test(h.id || '')) entityIds.add(h.id);
  });
  const ids = [...entityIds].slice(0, 8);
  if (!ids.length) return [];
  const u2 = `https://www.wikidata.org/w/api.php?action=wbgetentities&ids=${encodeURIComponent(ids.join('|'))}&props=claims&format=json&origin=*`;
  const result = await fetchText(u2, t => JSON.parse(t));
  const cids = new Set();
  for (const ent of Object.values(result?.entities || {})) {
    for (const c of ent?.claims?.P2397 || []) {
      const v = c?.mainsnak?.datavalue?.value;
      if (/^UC[\w-]{22}$/.test(v || '')) cids.add(v);
    }
  }
  return [...cids];
}

function pairExistingFeedFor(kind, feedUrl, channelId = '') {
  if (kind === 'youtube' && channelId) {
    const byCh = S.feeds.find(f => ytChan(f) === channelId);
    if (byCh) return byCh;
  }
  const norm = pairNormFeedUrl(feedUrl);
  return S.feeds.find(f => pairNormFeedUrl(f.url) === norm) || null;
}

function pairReasonText(c) {
  if (c.tier === 'verified') {
    if (c.epMatches >= 2) return c.ytTotal ? `${c.epMatches} of ${c.ytTotal} recent videos match` : `${c.epMatches} recent episodes match`;
    if (c.creatorLinked) return 'Linked by creator · episode verified';
    if (c.direct >= 1) return 'Linked in show notes · verified';
    return 'Recent episode verified';
  }
  if (c.tier === 'likely') {
    if (c.epMatches === 1 && c.ytTotal >= 2) return `1 of ${c.ytTotal} recent videos match`;
    if (c.creatorLinked) return 'Linked in creator descriptions';
    if (c.chIdHit && c.epMatches === 0 && c.ytTotal > 0) return 'Links to channel · newest videos not yet in feed';
    if (c.boilerEps >= 3) return `Linked in ${c.boilerEps} episode descriptions`;
    if (c.exactArtist && c.trackCount) return `Same creator · ${c.trackCount} episodes`;
    if (c.epMatches === 1) return '1 recent episode matches';
    return 'Matches show metadata';
  }
  const bits = [];
  if (c.trackCount) bits.push(`${c.trackCount} episodes`);
  if (c.feedUrl) bits.push(host(c.feedUrl));
  return bits.join(' · ');
}

const pairItunesArt = r => r?.artworkUrl100 || r?.artworkUrl160 || r?.artworkUrl600 || '';

// Strict feed MIME matcher: excludes text/xml+oembed, application/xhtml+xml, application/opensearchdescription+xml
const FEED_MIME_RE = /^(?:application\/(?:rss|atom|rdf)\+xml|application\/feed\+json|application\/json|(?:application|text)\/xml)(?:\s*;|$)/i;

async function fetchOrDiscoverFeed(url, { publicOnly = false } = {}) {
  if (publicOnly && !isPublicWebUrl(url)) throw new Error('Blocked non-public address');
  const text = await fetchText(url);
  try { return { url, parsed: parseFeed(text, url) }; } catch {}
  const doc = new DOMParser().parseFromString(text, 'text/html');
  let cands = $$('link[rel~="alternate"]', doc)
    .filter(l => FEED_MIME_RE.test((l.getAttribute('type') || '').trim()) && l.getAttribute('href'))
    .map(l => absUrl(l.getAttribute('href'), url));
  if (!cands.length) cands = ['/feed', '/rss', '/feed.xml', '/rss.xml', '/atom.xml'].map(p => absUrl(p, url));
  for (const c of [...new Set(cands)]) {
    if (!safeUrl(c) || (publicOnly && !isPublicWebUrl(c))) continue;
    try { return { url: c, parsed: await fetchText(c, t => parseFeed(t, c)) }; } catch {}
  }
  throw new Error("Couldn't find a feed at that address");
}

// The two pairing searches (a podcast for a YouTube channel, a channel for a podcast) share their setup: the feed's
// newest articles of one kind and its title's words (pairSearchSetup), candidates collected by key from several
// sources (pairCollector), and the tiers the results are sorted by (pairByTier).
const PAIR_TIER = { verified: 3, likely: 2, search: 1, reject: 0 };
function pairSearchSetup(feed, pred, n) {
  const items = [...S.articles.values()].filter(a => a.feedId === feed.id && pred(a)).sort((a, b) => (b.date || 0) - (a.date || 0)).slice(0, n);
  return { items, toks: normTitleTokens(feed.title) };
}
// candidates by key: the first add makes the entry (make()); each add notes its source in the entry's sources
function pairCollector() {
  const m = new Map();
  return {
    all: () => [...m.values()],
    add(key, make, source) {
      let c = m.get(key);
      if (!c) m.set(key, c = { ...make(), sources: new Set() });
      if (source) c.sources.add(source);
      return c;
    },
  };
}
const pairByTier = (cands, then) => cands.sort((a, b) => (PAIR_TIER[b.tier] || 0) - (PAIR_TIER[a.tier] || 0) || then(a, b));

async function discoverPodcastCandidates(ytFeed, { query = '', onProgress } = {}) {
  const { items: ytItems, toks: ytToks } = pairSearchSetup(ytFeed, a => a.video, 20);
  const nonShorts = ytItems.filter(a => !isShort(a));
  const chId = ytChan(ytFeed) || '';
  const ytLower = (ytFeed.title || '').trim().toLowerCase();
  const raw = pairCollector(); // normFeedUrl -> cand

  const addRaw = (feedUrl, { name = '', artist = '', trackCount = 0, art = '', rank = 99, source = '', allowLocal = false } = {}) => {
    const clean = safeUrl(toHttps(pairDecodeAmp(feedUrl)));
    if (!clean || (!allowLocal && !isPublicWebUrl(clean))) return;
    const c = raw.add(pairNormFeedUrl(clean), () => ({ feedUrl: clean, name, artist, trackCount: 0, art: '', bestRank: 99 }), source);
    if (name && !c.name) c.name = name;
    if (artist && !c.artist) c.artist = artist;
    if (art && !c.art) c.art = safeUrl(toHttps(art));
    c.trackCount = Math.max(c.trackCount, Number(trackCount) || 0);
    c.bestRank = Math.min(c.bestRank, rank);
  };

  const manual = query.trim();
  // Match explicit URLs or domain/path strings like "atp.fm" or "feeds.example.com/show" (not titles like "20/20" or "Dr.Death")
  const isUrlQuery = manual && (/^https?:\/\//i.test(manual) || (/^[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}(?:[/:?#]|$)/i.test(manual) && !/\s/.test(manual)));

  if (isUrlQuery) {
    onProgress?.('Checking feed address…');
    let u = /^https?:\/\//i.test(manual) ? manual : 'https://' + manual.replace(/^\/+/, '');
    u = (await resolveSpecial(u)) || u;
    addRaw(u, { rank: 0, source: 'manual-url', allowLocal: true });
  } else if (manual) {
    onProgress?.(`Searching podcasts for “${manual}”…`);
    const rows = await pairItunesSearch(manual, 'podcast', 10).catch(() => []);
    rows.forEach((r, i) => addRaw(r.feedUrl, { name: r.collectionName, artist: r.artistName, trackCount: r.trackCount, art: pairItunesArt(r), rank: i, source: 'manual-search' }));
  } else {
    onProgress?.('Searching podcast directories…');
    // 1. Scan already-downloaded YouTube descriptions for Apple Podcasts links, RSS feeds, or vanity domains
    const appleIds = new Set(), rssUrls = new Set(), vanityQueries = [];
    const appleRe = /https?:\/\/(?:podcasts|itunes)\.apple\.com\/[^\s"'<>]*?\/id(\d+)/gi;
    const rssRe = /https?:\/\/(?:feeds\.[\w.-]+|rss\.[\w.-]+|anchor\.fm\/s\/[\w-]+\/podcast\/rss|[\w.-]+\/(?:feed|rss|podcast\.xml|feed\.xml)(?:[/?#]|$))[^\s"'<>]*/gi;
    const vanityRe = /https?:\/\/(?:apple|podcasts?)\.([a-z0-9-]+)\.(?:com|fm|co|io|net|org)/gi;
    for (const it of ytItems) {
      const d = pairDecodeAmp(pairStripInvis(`${it.html || ''} ${it.text || ''}`));
      let m;
      appleRe.lastIndex = 0; while ((m = appleRe.exec(d))) appleIds.add(m[1]);
      rssRe.lastIndex = 0; while ((m = rssRe.exec(d))) rssUrls.add(m[0].replace(/[.,);\]]+$/, ''));
      vanityRe.lastIndex = 0; while ((m = vanityRe.exec(d))) {
        const dom = m[1].toLowerCase();
        if (dom && !['apple', 'google', 'spotify'].includes(dom) && !vanityQueries.includes(dom)) vanityQueries.push(dom);
      }
    }
    for (const ru of [...rssUrls].slice(0, 3)) addRaw(ru, { rank: 0, source: 'yt-desc-rss' });

    // Pick up to 2 recent non-short video titles (preferring ones mentioning podcast/Apple/Spotify)
    const epQueries = [];
    const epPool = [...nonShorts].sort((a, b) => {
      const ha = /\b(podcast|apple podcasts|spotify)\b/i.test(`${a.html || ''} ${a.text || ''}`) ? 1 : 0;
      const hb = /\b(podcast|apple podcasts|spotify)\b/i.test(`${b.html || ''} ${b.text || ''}`) ? 1 : 0;
      return hb - ha || (b.title || '').length - (a.title || '').length;
    });
    for (const v of epPool) {
      let q = String(v.title || '').replace(/\s*[|–—].*$/, '').trim();
      if (q.length < 10) q = String(v.title || '').trim();
      q = q.slice(0, 75);
      if (q && !epQueries.includes(q)) epQueries.push(q);
      if (epQueries.length >= 2) break;
    }

    const tasks = [
      ...[...appleIds].slice(0, 3).map(id => () => pairItunesLookup(id).then(r => r && addRaw(r.feedUrl, { name: r.collectionName, artist: r.artistName, trackCount: r.trackCount, art: pairItunesArt(r), rank: 0, source: 'yt-desc-apple' }))),
      () => pairItunesSearch(ytFeed.title, 'podcast', 10).then(rows => rows.forEach((r, i) => addRaw(r.feedUrl, { name: r.collectionName, artist: r.artistName, trackCount: r.trackCount, art: pairItunesArt(r), rank: i, source: 'itunes-show' }))),
      ...vanityQueries.slice(0, 1).map(vq => () => pairItunesSearch(vq, 'podcast', 5).then(rows => rows.forEach((r, i) => addRaw(r.feedUrl, { name: r.collectionName, artist: r.artistName, trackCount: r.trackCount, art: pairItunesArt(r), rank: i, source: 'itunes-vanity' })))),
      ...epQueries.map(eq => () => pairItunesSearch(eq, 'podcastEpisode', 5).then(rows => rows.forEach((r, i) => addRaw(r.feedUrl, { name: r.collectionName, artist: r.artistName, trackCount: r.trackCount, art: pairItunesArt(r), rank: i, source: 'itunes-ep' })))),
    ];
    await pairMapLimit(tasks, 5, fn => fn());
  }

  const allCands = raw.all();
  if (!allCands.length) return [];

  const preRank = c => {
    let s = 0;
    if (c.sources.has('manual-url') || c.sources.has('yt-desc-apple') || c.sources.has('yt-desc-rss')) s += 120;
    if (c.sources.has('itunes-vanity')) s += 40;
    if (c.sources.has('itunes-show') || c.sources.has('manual-search')) s += Math.max(5, 45 - c.bestRank * 8);
    if (c.sources.has('itunes-ep')) s += 35;
    s += tokenSim(ytToks, normTitleTokens(c.name)) * 25;
    s += tokenSim(ytToks, normTitleTokens(c.artist)) * 30;
    if (c.artist && c.artist.trim().toLowerCase() === ytLower) s += 25;
    if (c.trackCount >= 50) s += 18; else if (c.trackCount >= 15) s += 10;
    return s;
  };
  allCands.sort((a, b) => preRank(b) - preRank(a));

  const toVerify = allCands.slice(0, 5);
  onProgress?.(`Verifying ${toVerify.length} candidate${toVerify.length === 1 ? '' : 's'} against recent videos…`);

  const verifiedMap = new Map();
  await pairMapLimit(toVerify, 5, async c => {
    let feedUrl = c.feedUrl, parsed;
    if (c.sources.has('manual-url')) ({ url: feedUrl, parsed } = await fetchOrDiscoverFeed(c.feedUrl));
    else parsed = await fetchText(c.feedUrl, t => parseFeed(t, c.feedUrl));
    const podItems = (parsed?.items || []).filter(i => i.audio && !i.mediaVideo).sort((a, b) => (b.date || 0) - (a.date || 0)).slice(0, 35);
    if (!podItems.length) return;
    const ov = pairVerifyEpisodes(ytItems, podItems, ytFeed.title, parsed.title || c.name);
    const podHay = `${parsed.link || ''} ${parsed.desc || ''} ` + podItems.slice(0, 10).map(i => i.html || '').join(' ');
    const chIdHit = !!(chId && podHay.includes(chId));
    const title = parsed.title || c.name || host(feedUrl);
    const author = parsed.author || c.artist || '';
    const nameSim = tokenSim(ytToks, normTitleTokens(title));
    const artistSim = tokenSim(ytToks, normTitleTokens(author));
    const exactArtist = !!(author && author.trim().toLowerCase() === ytLower);
    const creatorLinked = c.sources.has('yt-desc-apple') || c.sources.has('yt-desc-rss');
    const fromShow = c.sources.has('itunes-show');
    let tier = 'reject';
    if (ov.total >= 2 || ov.direct >= 1 || (creatorLinked && ov.total >= 1) || (chIdHit && ov.total >= 1 && ov.ytTotal <= 3)) tier = 'verified';
    else if (ov.total === 1 && (nameSim >= 0.4 || artistSim >= 0.5 || fromShow)) tier = 'likely';
    else if (chIdHit) tier = 'likely';
    else if (exactArtist && c.bestRank === 0 && c.trackCount >= 20 && fromShow) tier = 'likely';
    else if (creatorLinked) tier = 'likely';
    else if (manual) tier = 'search';
    if (tier === 'reject') return;

    // Detect unofficial YouTube-to-RSS mirrors (e.g. third-party scraper with direct YT links only,
    // different artist, and far fewer episodes than the real creator-linked feed)
    const mirrorPenalty = (ov.direct > 0 && ov.direct === ov.total && !creatorLinked && !exactArtist) ? 1 : 0;
    const existing = pairExistingFeedFor('podcast', feedUrl);
    verifiedMap.set(pairNormFeedUrl(feedUrl), {
      kind: 'podcast', feedUrl, title, author, art: safeUrl(toHttps(c.art || parsed.art || '')),
      siteUrl: parsed.link || '', trackCount: Math.max(c.trackCount, parsed.items.length),
      tier, epMatches: ov.total, ytTotal: ov.ytTotal, direct: ov.direct, chIdHit,
      creatorLinked, exactArtist, mirrorPenalty, bestRank: c.bestRank,
      existingFeedId: existing?.id || '', parsed: pairTrimParsed(parsed),
    });
  });

  // In manual search mode, include unverified remaining iTunes hits below verified ones so the user can always pick.
  const out = [...verifiedMap.values()];
  if (manual && !isUrlQuery) {
    for (const c of allCands) {
      const k = pairNormFeedUrl(c.feedUrl);
      if (verifiedMap.has(k)) continue;
      const existing = pairExistingFeedFor('podcast', c.feedUrl);
      out.push({
        kind: 'podcast', feedUrl: c.feedUrl, title: c.name || host(c.feedUrl), author: c.artist || '',
        art: safeUrl(toHttps(c.art || '')), siteUrl: '', trackCount: c.trackCount, tier: 'search',
        epMatches: 0, ytTotal: nonShorts.length, direct: 0, chIdHit: false, creatorLinked: false,
        exactArtist: false, mirrorPenalty: 0, bestRank: c.bestRank,
        existingFeedId: existing?.id || '', parsed: null,
      });
    }
  }

  pairByTier(out, (a, b) =>
    Number(b.creatorLinked) - Number(a.creatorLinked)
    || a.mirrorPenalty - b.mirrorPenalty
    || Number(b.exactArtist) - Number(a.exactArtist)
    || b.epMatches - a.epMatches
    || Number(b.trackCount >= 50) - Number(a.trackCount >= 50)
    || a.bestRank - b.bestRank
  );
  return out.slice(0, manual ? 10 : 5);
}

async function discoverYoutubeCandidates(podFeed, { query = '', onProgress } = {}) {
  const { items: podItems, toks: podToks } = pairSearchSetup(podFeed, a => a.audio && !a.mediaVideo, 25);
  const podAuthor = podItems.find(a => a.author)?.author || '';
  const authorToks = normTitleTokens(podAuthor);

  const chanHits = pairCollector(); // lowerUrl -> { url, sources: Set, epCount }
  const vidHits = new Map();  // vid -> { vid, src, epCount }
  const addCh = (u, src, epInc = 0) => {
    const clean = safeUrl(toHttps(u));
    if (!clean) return;
    chanHits.add(clean.toLowerCase(), () => ({ url: clean, epCount: 0 }), src).epCount += epInc;
  };
  const addVid = (vid, src, epInc = 0) => {
    if (!vid) return;
    let e = vidHits.get(vid);
    if (!e) { e = { vid, src, epCount: 0 }; vidHits.set(vid, e); }
    e.epCount += epInc;
  };

  const manual = query.trim();
  const resolvedByCid = new Map();
  const pendingByCid = new Map(); // channelId -> Promise (dedupes concurrent fetches for same channel!)

  const scoreYtTier = ({ ov, showSim, sources, epCount, forceInclude }) => {
    const boilerplate = epCount >= 3 || sources.has('rss-channel') || sources.has('homepage') || sources.has('oembed(homepage)');
    if (ov.total >= 2 || (ov.total >= 1 && (boilerplate || showSim >= 0.4 || sources.has('wikidata')))) return 'verified';
    if (boilerplate && showSim >= 0.4) return 'likely';
    if (epCount >= 4 && (sources.has('rss-ep-notes') || sources.has('oembed(rss-ep-notes)'))) return 'likely';
    if (sources.has('wikidata') && showSim >= 0.5) return 'likely';
    if (forceInclude) return 'search';
    return 'reject';
  };

  const verifyChannel = async ({ channelId, feedUrl, sources, epCount = 0, img = '', handle = '', forceInclude = false }) => {
    if (!channelId || !/^UC[\w-]{22}$/.test(channelId)) return;
    const cleanImg = safeUrl(toHttps(img));
    const inflight = pendingByCid.get(channelId);
    if (inflight) await inflight;
    const prev = resolvedByCid.get(channelId);
    if (prev) {
      sources.forEach(s => prev.sources.add(s));
      prev.boilerEps = Math.max(prev.boilerEps, epCount);
      if (cleanImg && !prev.art) prev.art = cleanImg;
      if (handle && prev.author === 'YouTube') prev.author = handle;
      const nextTier = scoreYtTier({ ov: prev._ov, showSim: prev.showSim, sources: prev.sources, epCount: prev.boilerEps, forceInclude: forceInclude || prev.tier === 'search' });
      if ((PAIR_TIER[nextTier] || 0) > (PAIR_TIER[prev.tier] || 0)) prev.tier = nextTier;
      return;
    }
    const p = (async () => {
      const parsed = await fetchText(feedUrl, t => parseFeed(t, feedUrl));
      const ytItems = (parsed?.items || []).filter(i => i.video);
      if (!ytItems.length && !forceInclude) return;
      const ytTitle = parsed.title || handle || 'YouTube channel';
      const ov = pairVerifyEpisodes(ytItems, podItems, ytTitle, podFeed.title);
      const showSim = Math.max(tokenSim(podToks, normTitleTokens(ytTitle)), tokenSim(authorToks, normTitleTokens(ytTitle)));
      const srcSet = new Set(sources);
      const tier = scoreYtTier({ ov, showSim, sources: srcSet, epCount, forceInclude });
      if (tier === 'reject') return;
      const existing = pairExistingFeedFor('youtube', feedUrl, channelId);
      resolvedByCid.set(channelId, {
        kind: 'youtube', channelId, feedUrl, title: ytTitle, author: handle || parsed.author || 'YouTube',
        art: cleanImg, siteUrl: 'https://www.youtube.com/channel/' + channelId,
        trackCount: ytItems.length, tier, epMatches: ov.total, ytTotal: ov.ytTotal, direct: ov.direct,
        boilerEps: epCount, showSim, sources: srcSet, _ov: ov,
        existingFeedId: existing?.id || '', parsed: pairTrimParsed(parsed),
      });
    })().finally(() => pendingByCid.delete(channelId));
    pendingByCid.set(channelId, p);
    await p;
  };

  if (manual) {
    const handleMatch = /^@([\w.-]{2,50})$/.exec(manual);
    const ytUrlMatch = /^(?:https?:\/\/)?(?:(?:www|m|music)\.)?(?:youtube\.com|youtu\.be)\//i.test(manual);
    if (handleMatch || ytUrlMatch) {
      onProgress?.('Resolving YouTube channel…');
      const target = handleMatch ? 'https://www.youtube.com/' + manual : (/^https?:\/\//i.test(manual) ? manual : 'https://' + manual);
      const r = await pairResolveYtChannel(target).catch(() => null);
      if (r) await verifyChannel({ ...r, sources: new Set(['manual']), forceInclude: true });
    } else {
      onProgress?.(`Searching for “${manual}”…`);
      const cids = await pairWikidataYt(manual, '').catch(() => []);
      await pairMapLimit(cids.slice(0, 4), 4, cid => verifyChannel({
        channelId: cid, feedUrl: ytFeedUrl(cid), sources: new Set(['wikidata']), forceInclude: true,
      }));
    }
  } else {
    onProgress?.('Scanning show notes and website for YouTube links…');
    // 1. Scan podcast metadata & episode show notes (count boilerplate repetition across episodes)
    const chLinks = pairExtractYtLinks(podFeed.siteUrl || '');
    chLinks.channels.forEach(c => addCh(c, 'rss-channel'));
    chLinks.videos.forEach(v => addVid(v, 'rss-channel'));
    for (const it of podItems.slice(0, 15)) {
      const { channels, videos } = pairExtractYtLinks(`${it.link || ''} ${it.html || ''} ${it.text || ''}`);
      for (const c of new Set(channels)) addCh(c, 'rss-ep-notes', 1);
      for (const v of new Set(videos.slice(0, 2))) addVid(v, 'rss-ep-notes', 1);
    }

    // 2. Scan the show's own first-party homepage (public hosts only) concurrently with oEmbed on RSS video links
    const site = safeUrl(toHttps(podFeed.siteUrl || ''));
    const homeTask = (site && isPublicWebUrl(site) && !/^https?:\/\/(?:(?:www|m|music)\.)?(?:youtube\.com|youtu\.be)\//i.test(site))
      ? fetchText(site).then(html => {
          const { channels, videos } = pairExtractYtLinks(html.slice(0, 500000));
          channels.forEach(c => addCh(c, 'homepage'));
          videos.slice(0, 3).forEach(v => addVid(v, 'homepage'));
        }).catch(() => {})
      : Promise.resolve();
    const initialVids = [...vidHits.values()].slice(0, 4);
    const oembedTask = pairMapLimit(initialVids, 4, async ({ vid, src, epCount }) => {
      const au = await pairYtOembed(vid);
      if (au) addCh(au, `oembed(${src})`, epCount);
    });
    await Promise.all([homeTask, oembedTask]);

    // Resolve any newly discovered homepage video IDs via oEmbed (up to 2)
    const homeVids = [...vidHits.values()].filter(v => v.src === 'homepage' && !initialVids.includes(v)).slice(0, 2);
    if (homeVids.length) {
      await pairMapLimit(homeVids, 2, async ({ vid, src }) => {
        const au = await pairYtOembed(vid);
        if (au) addCh(au, `oembed(${src})`);
      });
    }

    const rankedChs = chanHits.all().sort((a, b) =>
      Number(b.sources.has('rss-channel') || b.sources.has('homepage')) - Number(a.sources.has('rss-channel') || a.sources.has('homepage'))
      || b.epCount - a.epCount
      || b.sources.size - a.sources.size
    ).slice(0, 6);

    if (rankedChs.length) {
      onProgress?.(`Checking ${rankedChs.length} YouTube channel${rankedChs.length === 1 ? '' : 's'}…`);
      await pairMapLimit(rankedChs, 4, async c => {
        const r = await pairResolveYtChannel(c.url);
        if (r) await verifyChannel({ ...r, sources: c.sources, epCount: c.epCount });
      });
    }

    // 4. Fallback when first-party signals didn't yield a verified match: Wikidata Action API
    const hasVerified = [...resolvedByCid.values()].some(x => x.tier === 'verified');
    if (!hasVerified) {
      onProgress?.('Checking public show directory…');
      const cids = await pairWikidataYt(podFeed.title, podAuthor).catch(() => []);
      await pairMapLimit(cids.slice(0, 4), 4, cid => verifyChannel({ channelId: cid, feedUrl: ytFeedUrl(cid), sources: new Set(['wikidata']) }));
    }
  }

  return pairByTier([...resolvedByCid.values()], (a, b) => b.epMatches - a.epMatches || b.showSim - a.showSim || b.boilerEps - a.boilerEps)
    .slice(0, manual ? 8 : 5);
}

async function subscribeAndPair(sourceFeedId, cand, expectedRun = null) {
  const src0 = S.feedMap.get(sourceFeedId); if (!src0 || !cand) return false;
  const existing0 = pairExistingFeedFor(cand.kind, cand.feedUrl, cand.channelId);
  if (existing0) {
    pairFeeds(src0.id, existing0.id);
    return true;
  }
  const url = safeUrl(toHttps(cand.feedUrl));
  if (!url) throw new Error('Invalid feed address');
  const parsed = cand.parsed || await fetchText(url, t => parseFeed(t, url));
  // Re-validate after any await: user may have cancelled/closed dialog, deleted source feed, or subscribed concurrently
  if (expectedRun !== null && expectedRun !== PAIR.run) return false;
  const src = S.feedMap.get(sourceFeedId); if (!src) return false;
  const existing = pairExistingFeedFor(cand.kind, url, cand.channelId) || S.feedMap.get(hash(url));
  if (existing) {
    pairFeeds(src.id, existing.id);
    return true;
  }
  const feed = {
    id: hash(url), url,
    title: parsed.title || cand.title || host(url),
    siteUrl: safeUrl(cand.siteUrl || parsed.link || '') || (cand.channelId ? 'https://www.youtube.com/channel/' + cand.channelId : new URL(url).origin),
    folder: cand.kind === 'podcast' ? 'Podcasts' : 'YouTube',
    lastFetched: parsed.trimmed ? 0 : Date.now(), error: '',
  };
  S.feeds.push(feed);
  saveFeeds();
  mergeItems(feed, parsed.items || []);
  flush();
  pairFeeds(src.id, feed.id);
  if (parsed.trimmed) {
    refreshAll([feed], { quiet: true }).then(() => { updateVideoUI(); doctorSync(true); }).catch(() => {});
  }
  return true;
}

function dismissPairSuggestion(key) {
  S.settings.pairDismissed = [...new Set([...(S.settings.pairDismissed || []), key])].slice(-100);
  saveSettings();
}
function handoffEnabledFor(vid) {
  return !!S.settings.pocketHandoff && !!vid && !YTW.sessionHandoffOff.has(vid.id);
}
function toggleSessionHandoff(vid) {
  if (!vid) return;
  if (!S.settings.pocketHandoff) {
    S.settings.pocketHandoff = true; saveSettings(); YTW.sessionHandoffOff.delete(vid.id);
  } else if (YTW.sessionHandoffOff.has(vid.id)) {
    YTW.sessionHandoffOff.delete(vid.id);
  } else {
    YTW.sessionHandoffOff.add(vid.id);
  }
  haptic('selection');
  doctorSync(true);
  updateVideoUI();
}
function doctorNote(tag, detail) {
  if (nativeHas('doctor')) native.call('doctor.note', { tag, detail }).catch(() => {});
}
function doctorSync(force = false) {
  if (!nativeHas('doctor')) return;
  const now = Date.now();
  if (!force && now - YTW.lastDocSync < 900) return;
  YTW.lastDocSync = now;
  const sel = getItem(S.selectedId);
  const { vid, pod } = pairRole(sel);
  const el = vid ? $('#rbody .post > .player iframe[data-ytw]') : null;
  const f = el ? [...YTW.frames.values()].find(x => x.el === el) || null : null;
  const ytPlaying = !!(vid && f && (f.state === 1 || f.state === 3));
  const ytTime = vid ? ytPos(vid, f) : 0;
  const ytDurVal = vid ? ytDur(vid, f) : 0;
  const podFeed = pod ? S.feedMap.get(pod.feedId) : null;
  const readerOnPaired = !!(vid && pod && (!isPhone() || document.body.classList.contains('reading')));
  native.call('doctor.sync', {
    ytArticleId: vid?.id || '',
    ytVideoId: vid?.video || '',
    ytPlaying,
    ytTime,
    ytDur: ytDurVal,
    pairedAudioId: pod?.id || '',
    pairedAudioUrl: pod?.audio ? epUrl(pod.audio) : '',
    pairedTitle: pod?.title || vid?.title || '',
    pairedShow: podFeed?.title || '',
    pairedArt: pod?.image || podFeed?.image || '',
    rate: typeof speedForFeed === 'function' ? speedForFeed(pod?.feedId) : (S.settings.speed || 1),
    syncOffset: vid ? epOffset(vid.id, vid.feedId) : 0,
    handoffEnabled: handoffEnabledFor(vid),
    autoResumeVideo: !!S.settings.autoResumeVideo,
    readerOnPaired,
  }).catch(() => {});
  if (vid && pod && typeof syncNativeAudioQueue === 'function') syncNativeAudioQueue();
}
function ytDoctorStart() {
  if (YTW.doctorTimer) return;
  YTW.doctorTimer = setInterval(ytDoctorTick, 2000);
}
function ytDoctorStop() {
  if (YTW.doctorTimer) { clearInterval(YTW.doctorTimer); YTW.doctorTimer = 0; }
}
function ytDoctorTick() {
  if (document.hidden || navigator.onLine === false) return;
  const { a, el, f } = ytCurrent();
  if (!a || !el || !f || (f.state !== 1 && f.state !== 3)) { ytDoctorStop(); return; }
  const now = Date.now(), t = ytPos(a, f);
  if (f.state === 1 && (YTW.lastProgT < 0 || Math.abs(t - YTW.lastProgT) >= 0.4)) {
    YTW.lastProgT = t; YTW.lastProgAt = now; YTW.stallTries = 0;
    return;
  }
  if (!YTW.lastProgAt) { YTW.lastProgAt = now; YTW.lastProgT = t; return; }
  if (now - YTW.lastProgAt < 8500) return;
  if (YTW.stallTries >= 2) { ytDoctorStop(); doctorNote('yt-stall', `gave-up at ${Math.floor(t)}s`); return; }
  YTW.stallTries++;
  YTW.lastProgAt = now;
  if (YTW.stallTries === 1) {
    doctorNote('yt-recover', `attempt 1 seek+play at ${Math.floor(t)}s`);
    ytPost(el, 'seek', { t });
    ytPost(el, 'play');
  } else {
    doctorNote('yt-recover', `attempt 2 reload iframe at ${Math.floor(t)}s`);
    el.dataset.ready = '';
    el.src = ytWrapUrl(a.video, t, true);
  }
}
function renderPairSubscribed(f, excludeIds = null) {
  const yt = isYtFeed(f);
  const cands = S.feeds.filter(x => x.id !== f.id && (yt ? isPodFeed(x) : isYtFeed(x)) && (!excludeIds || x.id === f.pair || !excludeIds.has(x.id)));
  const fTok = normTitleTokens(f.title);
  const scored = cands.map(c => {
    const on = f.pair === c.id;
    const sim = tokenSim(fTok, normTitleTokens(c.title));
    return { c, on, sim };
  }).sort((a, b) => Number(b.on) - Number(a.on) || b.sim - a.sim || (a.c.title || '').localeCompare(b.c.title || ''));
  $('#pair-sub-wrap').hidden = !scored.length;
  $('#pair-sub-h').hidden = !scored.length;
  $('#pair-sub-h').textContent = yt ? 'Your subscribed podcasts' : 'Your subscribed YouTube channels';
  $('#pair-list').innerHTML = scored.map(({ c, on, sim }) => {
    const other = c.pair && c.pair !== f.id ? S.feedMap.get(c.pair) : null;
    const meta = on ? 'Currently paired' : other ? 'Paired with ' + esc(other.title) : (sim >= 0.65 ? 'Likely match · ' : '') + esc(host(c.url));
    return `<li><button type="button" class="pair-item${on ? ' on' : ''}" data-pick="${esc(c.id)}"${on ? ' disabled' : ''}>${favicon(c)}<span class="pt"><b>${esc(c.title)}</b><small>${meta}</small></span>${on ? ic('check') : ''}</button></li>`;
  }).join('');
}

function renderPairFound(f, cands, statusText, { manual = false, loading = false, idle = false } = {}) {
  PAIR.cands = new Map();
  $('#pair-status').textContent = statusText || '';
  const retry = $('#pair-retry');
  retry.hidden = loading;
  retry.textContent = idle ? 'Find matches' : manual ? 'Show auto matches' : 'Search again';
  $('#pair-auto-h').textContent = manual ? 'Search results' : 'Likely matches';
  const list = $('#pair-found');
  const shownIds = new Set();
  if (!cands.length) {
    list.innerHTML = '';
    if (!idle) renderPairSubscribed(f);
    return;
  }
  list.innerHTML = cands.map((c, idx) => {
    const key = String(idx);
    PAIR.cands.set(key, c);
    const existing = pairExistingFeedFor(c.kind, c.feedUrl, c.channelId);
    if (existing) shownIds.add(existing.id);
    const pairedHere = !!(existing && f.pair === existing.id);
    const letter = esc(pairInitial(c.title));
    const isYt = c.kind === 'youtube';
    const art = c.art
      ? `<img class="pair-art${isYt ? ' yt' : ''}" data-l="${letter}" src="${esc(c.art)}" alt="" loading="lazy" referrerpolicy="no-referrer">`
      : `<span class="pair-art-l${isYt ? ' yt' : ''}" aria-hidden="true">${letter}</span>`;
    const badge = c.tier === 'verified'
      ? '<span class="pair-badge ver">Verified</span>'
      : c.tier === 'likely'
      ? '<span class="pair-badge lik">Likely</span>'
      : '';
    const why = pairReasonText(c);
    const btnCls = pairedHere ? 'btn done' : (c.tier === 'verified' || c.tier === 'likely' ? 'btn primary' : 'btn');
    const btnLbl = pairedHere ? `${ic('check')}Paired` : existing ? 'Pair' : 'Subscribe & Pair';
    const ariaLbl = pairedHere ? `${c.title}, already paired` : existing ? `Pair with ${c.title}` : `Subscribe and pair with ${c.title}`;
    return `<li class="pair-cand">${art}<span class="pt"><b>${esc(c.title)}</b>${c.author ? `<small>${esc(c.author)}</small>` : ''}<span class="pair-why">${badge}${why ? `<span>${esc(why)}</span>` : ''}</span></span><button type="button" class="${btnCls}" data-pcand="${key}" aria-label="${esc(ariaLbl)}"${pairedHere ? ' disabled' : ''}>${btnLbl}</button></li>`;
  }).join('');
  renderPairSubscribed(f, shownIds);
}

async function runPairDiscovery(f, { query = '', fresh = false } = {}) {
  const run = ++PAIR.run;
  const yt = isYtFeed(f);
  const manual = query.trim();
  const cacheKey = f.id;
  if (!manual && !fresh) {
    const hit = PAIR.cache.get(cacheKey);
    if (hit && Date.now() - hit.at < 30 * 60e3) {
      const msg = hit.items.length ? '' : `No strong ${yt ? 'podcast' : 'YouTube'} match found automatically. Search by name or paste a link above.`;
      renderPairFound(f, hit.items, msg, { manual: false, loading: false });
      return;
    }
  }
  renderPairFound(f, [], manual ? 'Searching…' : `Finding matching ${yt ? 'podcast' : 'YouTube channel'}…`, { manual: !!manual, loading: true });
  const onProgress = msg => { if (run === PAIR.run) $('#pair-status').textContent = msg; };
  try {
    const items = yt
      ? await discoverPodcastCandidates(f, { query: manual, onProgress })
      : await discoverYoutubeCandidates(f, { query: manual, onProgress });
    if (run !== PAIR.run) return;
    const hasSrcItems = [...S.articles.values()].some(a => a.feedId === f.id);
    if (!manual && (items.length || hasSrcItems)) pairCacheSet(cacheKey, items);
    const emptyMsg = manual
      ? (yt ? `No podcasts found for “${manual}”. Try another term or paste an RSS / Apple Podcasts link.`
        : `No YouTube channel found for “${manual}”. Paste a channel address like youtube.com/@name or @handle.`)
      : `No strong ${yt ? 'podcast' : 'YouTube'} match found automatically. Search by name or paste a link above.`;
    renderPairFound(f, items, items.length ? '' : emptyMsg, { manual: !!manual, loading: false });
    if (items.length) announce(`Found ${items.length} ${items.length === 1 ? 'match' : 'matches'} for ${f.title}.`);
  } catch (e) {
    if (run !== PAIR.run) return;
    renderPairFound(f, [], e.message || "Couldn't search right now.", { manual: !!manual, loading: false });
  }
}

function setPairBusy(busy) {
  PAIR.busy = busy;
  for (const el of $$('#pair-found button, #pair-list button, #pair-go, #pair-retry, #pair-add, #pair-clear')) {
    if (busy) { el.dataset.wasDis = el.disabled ? '1' : ''; el.disabled = true; }
    else { el.disabled = el.dataset.wasDis === '1'; delete el.dataset.wasDis; }
  }
}

function ensurePairSiteWrap() {
  let w = $('#pair-site-wrap');
  if (w) return w;
  const sub = $('#pair-sub-wrap');
  if (!sub) return null;
  w = document.createElement('div');
  w.id = 'pair-site-wrap';
  w.hidden = true;
  w.innerHTML = `<div class="pair-sec-row"><h3 class="pair-sec" id="pair-site-h">Companion website / newsletter</h3><button type="button" class="linkbtn" id="pair-site-clear" hidden>Unlink site</button></div><ul class="pair-list" id="pair-site-list" aria-labelledby="pair-site-h"></ul>`;
  sub.after(w);
  w.addEventListener('click', e => {
    if (PAIR.busy || !PAIR.modal || PAIR.modal.mode !== 'feed') return;
    if (e.target.closest('#pair-site-clear')) {
      $('#dlg-pair').close();
      unpairSiteFeed(PAIR.modal.feedId);
      if ($('#dlg-manage').open) renderManage();
      return;
    }
    const b = e.target.closest('[data-spick]');
    if (!b || b.disabled) return;
    $('#dlg-pair').close();
    pairSiteFeed(PAIR.modal.feedId, b.dataset.spick);
    if ($('#dlg-manage').open) renderManage();
  });
  return w;
}

function renderPairSiteList(f) {
  const wrap = ensurePairSiteWrap();
  if (!wrap) return;
  const sites = S.feeds.filter(x => !x.home && x.id !== f.id && !isShowFeed(x));
  if (!sites.length) { wrap.hidden = true; return; }
  const curId = f.sitePair || pairedFeed(f)?.sitePair || '';
  const fDom = feedRootDomain(f) || feedRootDomain(pairedFeed(f));
  const fTok = normTitleTokens(f.title);
  const scored = sites.map(c => ({
    c,
    on: curId === c.id,
    sameDom: !!(fDom && feedRootDomain(c) === fDom),
    sim: tokenSim(fTok, normTitleTokens(c.title)),
  })).sort((a, b) => Number(b.on) - Number(a.on) || Number(b.sameDom) - Number(a.sameDom) || b.sim - a.sim || (a.c.title || '').localeCompare(b.c.title || ''));
  wrap.hidden = false;
  $('#pair-site-clear').hidden = !curId;
  $('#pair-site-list').innerHTML = scored.map(({ c, on, sameDom, sim }) => {
    const meta = on ? 'Currently linked' : sameDom ? 'Same domain · ' + esc(host(c.siteUrl || c.url)) : (sim >= 0.65 ? 'Likely match · ' : '') + esc(host(c.siteUrl || c.url));
    return `<li><button type="button" class="pair-item${on ? ' on' : ''}" data-spick="${esc(c.id)}"${on ? ' disabled' : ''}>${favicon(c)}<span class="pt"><b>${esc(c.title)}</b><small>${meta}</small></span>${on ? ic('check') : ''}</button></li>`;
  }).join('');
}

function openPairDialog(feedId) {
  const f = S.feedMap.get(feedId); if (!f || f.home) return; // (Home has no show to pair)
  PAIR.busy = false;
  if (!isShowFeed(f)) {
    PAIR.run++;
    PAIR.modal = { mode: 'site', feedId: f.id };
    const media = S.feeds.filter(x => !x.home && x.id !== f.id && isShowFeed(x));
    const g = creatorGroup(f);
    const anyLinked = S.feeds.some(x => x.sitePair === f.id);
    const fDom = feedRootDomain(f);
    const fTok = normTitleTokens(f.title);
    const scored = media.map(c => {
      const on = c.sitePair === f.id || pairedFeed(c)?.sitePair === f.id;
      const sameDom = !!(fDom && feedRootDomain(c) === fDom);
      const sim = tokenSim(fTok, normTitleTokens(c.title));
      return { c, on, sameDom, sim };
    }).sort((a, b) => Number(b.on) - Number(a.on) || Number(b.sameDom) - Number(a.sameDom) || b.sim - a.sim || (a.c.title || '').localeCompare(b.c.title || ''));
    $('#pair-title').textContent = 'Pair with podcast / YouTube';
    $('#pair-intro').textContent = `Link ${f.title} with its companion podcast or YouTube channel to connect matching articles and episodes.`;
    $('#pair-form').hidden = true;
    $('#pair-auto-wrap').hidden = true;
    const sw = ensurePairSiteWrap();
    if (sw) sw.hidden = true;
    $('#pair-sub-wrap').hidden = false;
    $('#pair-sub-h').hidden = false;
    $('#pair-sub-h').textContent = 'Your subscribed podcasts & YouTube channels';
    $('#pair-list').innerHTML = scored.length ? scored.map(({ c, on, sameDom }) => {
      const kindLbl = isYtFeed(c) ? 'YouTube' : 'Podcast';
      const otherSite = !on && c.sitePair ? S.feedMap.get(c.sitePair) : null;
      const meta = on ? `Currently paired · ${kindLbl}` : otherSite ? `Linked with ${esc(otherSite.title)} · ${kindLbl}` : `${kindLbl}${sameDom ? ' · Same domain' : ' · ' + esc(host(c.url))}`;
      return `<li><button type="button" class="pair-item${on ? ' on' : ''}" data-pick="${esc(c.id)}"${on ? ' disabled' : ''}>${favicon(c)}<span class="pt"><b>${esc(c.title)}</b><small>${meta}</small></span>${on ? ic('check') : ''}</button></li>`;
    }).join('') : '<li class="hint" style="padding:12px 4px">Subscribe to a podcast or YouTube channel first to pair it with this site.</li>';
    $('#pair-add').hidden = false;
    $('#pair-clear').hidden = !(anyLinked || g.pod || g.yt);
    $('#pair-clear').textContent = 'Unpair site';
    $('#dlg-pair').showModal();
    return;
  }
  const yt = isYtFeed(f);
  PAIR.modal = { mode: 'feed', feedId: f.id };
  $('#pair-title').textContent = yt ? `Pair podcast with ${f.title}` : `Pair YouTube with ${f.title}`;
  $('#pair-intro').textContent = yt
    ? 'Find the matching podcast RSS feed for Pocket Handoff when you lock your phone.'
    : 'Find the matching YouTube channel to watch on screen and hand off to audio when locked.';
  const form = $('#pair-form'), q = $('#pair-q');
  form.hidden = false;
  q.value = '';
  q.placeholder = yt
    ? 'Search podcasts or paste RSS / Apple link'
    : 'Search show name or paste youtube.com/@channel';
  $('#pair-auto-wrap').hidden = false;
  renderPairSubscribed(f);
  renderPairSiteList(f);
  $('#pair-add').hidden = false;
  $('#pair-clear').hidden = !f.pair;
  $('#pair-clear').textContent = 'Unpair show';
  $('#dlg-pair').showModal();
  if (f.pair) {
    const hit = PAIR.cache.get(f.id);
    if (hit && Date.now() - hit.at < 30 * 60e3 && hit.items.length) {
      renderPairFound(f, hit.items, '', { manual: false, loading: false });
    } else {
      renderPairFound(f, [], 'Already paired. Tap “Find matches” or search above to look for another show.', { idle: true });
    }
  } else {
    runPairDiscovery(f);
  }
}
function openEpLinkDialog(articleId) {
  const a = S.articles.get(articleId); if (!a) return;
  const f = S.feedMap.get(a.feedId), pf = pairedFeed(f); if (!pf) return;
  const isVid = !!a.video;
  const curPartner = pairedArticle(a);
  const cands = [...S.articles.values()]
    .filter(x => x.feedId === pf.id && (isVid ? (x.audio && !x.mediaVideo) : !!x.video))
    .sort((x, y) => Math.abs((x.date || 0) - (a.date || 0)) - Math.abs((y.date || 0) - (a.date || 0)))
    .slice(0, 12);
  PAIR.run++;
  PAIR.modal = { mode: 'ep', articleId: a.id, isVid };
  $('#pair-title').textContent = isVid ? 'Link podcast episode' : 'Link YouTube video';
  $('#pair-intro').textContent = `Pick the matching episode from ${pf.title} for “${a.title}”.`;
  $('#pair-form').hidden = true;
  $('#pair-auto-wrap').hidden = true;
  const sw = $('#pair-site-wrap');
  if (sw) sw.hidden = true;
  $('#pair-sub-wrap').hidden = false;
  $('#pair-sub-h').hidden = true;
  $('#pair-list').innerHTML = cands.length ? cands.map(c => {
    const on = curPartner?.id === c.id;
    return `<li><button type="button" class="pair-item${on ? ' on' : ''}" data-pick="${esc(c.id)}"><span class="pt"><b>${esc(c.title)}</b><small>${esc(shortDate(c.date))}${c.dur ? ' · ' + fmtDur(c.dur) : ''}</small></span>${on ? ic('check') : ''}</button></li>`;
  }).join('') : `<li class="hint" style="padding:12px 4px">No episodes found in ${esc(pf.title)} yet. Try refreshing.</li>`;
  $('#pair-add').hidden = true;
  $('#pair-clear').hidden = !curPartner;
  $('#pair-clear').textContent = 'Unlink episode';
  $('#dlg-pair').showModal();
}
let lastDoctorSnap = null;
async function refreshDoctorDialog() {
  if (!nativeHas('doctor')) return;
  const snap = await native.call('doctor.log').catch(() => null);
  if (!snap) return;
  lastDoctorSnap = snap;
  const c = snap.checkpoint || {};
  $('#doc-summary').innerHTML = [
    ['Engine', c.engine || 'none'],
    ['Intent', c.intent || 'paused'],
    ['Net', c.net || 'unknown'],
    ['Route', c.route || 'none'],
    ['Handoff', c.handoffActive ? 'active' : c.handoffEnabled ? 'armed' : 'off'],
    ['Recoveries', String(c.recoveries || 0)],
  ].map(([k, v]) => `<span class="doc-pill">${esc(k)}: <b>${esc(v)}</b></span>`).join('');
  const evs = Array.isArray(snap.events) ? snap.events : [];
  $('#doc-log').innerHTML = evs.length
    ? evs.map(e => `<li><span class="dt">${esc(e.time || '')}</span><span class="dg">${esc(e.tag || '')}</span><span class="dd">${esc(e.detail || '')}</span></li>`).join('')
    : '<li><span class="dd">No events recorded yet.</span></li>';
}
async function openDoctorDialog() {
  await refreshDoctorDialog();
  $('#dlg-doctor').showModal();
}

// a player page that never says it's there (offline, blocked) or a video YouTube won't play: the picture link instead
function ytFallback(el) {
  if (!el?.isConnected) return;
  const { pod } = pairRole(getItem(S.selectedId));
  if (pod && !navigator.onLine) { renderReader(); return; } // offline with paired podcast → show audio player
  const tmp = document.createElement('div'); tmp.innerHTML = ytLink(el.dataset.ytw);
  (el.closest('.player') || el).replaceWith(tmp.firstChild);
  updateVideoUI();
}
function ytWatch(root) {
  for (const el of root.querySelectorAll('iframe[data-ytw]')) {
    if (el.dataset.watched === '1') continue;
    el.dataset.watched = '1';
    if (!navigator.onLine) { ytFallback(el); continue; }
    const check = () => { if (el.isConnected && !el.dataset.ready) ytFallback(el); };
    el.addEventListener('load', () => setTimeout(check, 4000)); // something loaded, but not our page (an error)
    // nothing loaded (a frame that can't connect never fires load); an embed in an article loads once it's near view
    if (el.getAttribute('loading') !== 'lazy') setTimeout(check, 15000);
    else { const io = new IntersectionObserver(es => { if (es.some(x => x.isIntersecting)) { io.disconnect(); setTimeout(check, 15000); } }); io.observe(el); }
  }
}
function ytYield(on) {
  on = !!on;
  if (YTW.yielded === on) return;
  YTW.yielded = on;
  if (NATIVE) native.call('audio.yield', { active: on }).catch(() => {});
}
function ytPost(el, cmd, extra = {}) {
  const w = el?.contentWindow; if (!w) return;
  if (el.dataset.ytw && YT_WRAP_ORIGIN) w.postMessage({ feedme: 'yt', cmd, ...extra }, YT_WRAP_ORIGIN);
}
function ytSend(cmd, extra = {}) {
  let sent = 0;
  for (const [w, f] of YTW.frames) {
    if (!f.el.isConnected) { YTW.frames.delete(w); continue; }
    ytPost(f.el, cmd, extra); sent++;
  }
  if (!sent) {
    const el = $('#rbody .post > .player iframe[data-ytw]');
    if (el) ytPost(el, cmd, extra);
  }
}
function ytCurrent() {
  const { vid, pod } = pairRole(getItem(S.selectedId));
  if (!vid) return { a: null, pod: null, el: null, f: null };
  const el = $('#rbody .post > .player iframe[data-ytw]');
  const f = el ? [...YTW.frames.values()].find(x => x.el === el) || null : null;
  return { a: vid, pod, el, f };
}
const ytPos = (a, f) => (f && Number.isFinite(f.t) && (f.t > 0 || f.state === 1 || f.state === 2) ? f.t : (a?.pos || 0));
const ytDur = (a, f) => (f && f.d > 0 ? f.d : (a?.dur || 0));
function ytSavePos(a = getItem(S.selectedId), force = false) {
  const { vid } = pairRole(a);
  if (!vid) return;
  const el = $('#rbody .post > .player iframe[data-ytw]');
  const selVid = pairRole(getItem(S.selectedId)).vid;
  const f = el && vid.id === selVid?.id ? [...YTW.frames.values()].find(x => x.el === el) : null;
  if (!f) return;
  const now = Date.now();
  if (!force && now - (f.lastSave || 0) < 5000) return;
  f.lastSave = now;
  let dirty = false;
  if (f.d > 0 && Math.abs((vid.dur || 0) - f.d) > 3) { vid.dur = Math.round(f.d); dirty = true; }
  const t = Math.floor(f.t || 0);
  if (t > 0 && t !== vid.pos && !vid.done) { vid.pos = t; dirty = true; }
  if (dirty) {
    if (vid.virtVideo) saveVirtVideo(vid);
    else { markDirty(vid); syncPairedState(vid, { pos: t }); if (force) flush(); }
  }
}
function ytNextItem(id = S.selectedId) {
  if (typeof HUBS !== 'undefined') {
    const qIds = HUBS.videoQueueIds(id);
    for (const qid of qIds) {
      if (qid === id) continue;
      const it = getItem(qid);
      if (it && !it.done && (it.video || it.mediaVideo || pairRole(it).vid)) return it;
    }
  }
  const q = tvQueueFrom(id);
  if (q.length > 1) return getItem(q[1]);
  const i = S.list.indexOf(id);
  if (i >= 0) {
    for (let j = i + 1; j < S.list.length; j++) { const x = getItem(S.list[j]); if (x?.video || pairRole(x).vid) return x; }
  }
  return nextIn(1, id, true) || nextIn(1, id);
}
function ytClearReuse() {
  if (YTW.reuseTimer) { clearTimeout(YTW.reuseTimer); YTW.reuseTimer = 0; }
  YTW.reuseTarget = '';
  YTW.reuseFrame = null;
}
function ytRenderCountdown() {
  const c = YTW.countdown;
  const body = $('#rbody'); if (!body) return;
  const existing = $('.vnext-bar', body);
  if (!c || c.forId !== S.selectedId) { existing?.remove(); return; }
  const html = `<div class="vnext-bar" role="status" aria-live="polite">
    <span class="vnext-txt">Up next in <b>${c.left}s</b>: ${esc(c.title)}</span>
    <div class="vnext-acts">
      <button type="button" class="btn primary" data-act="vnextnow">Play now</button>
      <button type="button" class="btn" data-act="vnextcancel">Cancel</button>
    </div>
  </div>`;
  if (existing) { existing.outerHTML = html; return; }
  const vbar = $('.vbar', body);
  if (vbar) vbar.insertAdjacentHTML('afterbegin', html);
  else $('.post > .player', body)?.insertAdjacentHTML('afterend', html);
}
function ytCancelCountdown() {
  if (!YTW.countdown) return;
  if (YTW.countdown.timer) clearInterval(YTW.countdown.timer);
  YTW.countdown = null;
  ytRenderCountdown();
}
function ytStartCountdown(nx, forId = S.selectedId) {
  if (!nx) return;
  ytCancelCountdown();
  const c = YTW.countdown = { targetId: nx.id, title: nx.title || 'Next video', left: 5, forId, timer: 0 };
  ytRenderCountdown();
  c.timer = setInterval(() => {
    if (YTW.countdown !== c) return;
    if (c.forId !== S.selectedId || document.hidden) { ytCancelCountdown(); return; }
    c.left--;
    if (c.left <= 0) {
      const target = getItem(c.targetId);
      ytCancelCountdown();
      if (target) ytAdvance(true, target);
      return;
    }
    ytRenderCountdown();
  }, 1000);
}
function ytPlayNow() {
  const target = YTW.countdown ? getItem(YTW.countdown.targetId) : null;
  ytCancelCountdown();
  ytAdvance(true, target);
}
function ytToggle() {
  ytCancelCountdown();
  const { a, el, f } = ytCurrent(); if (!a || !el) return;
  haptic('selection');
  if (f && (f.state === 1 || f.state === 3)) {
    ytPost(el, 'pause');
    f.state = 2;
    ytDoctorStop();
    ytSavePos(a, true);
    doctorSync(true);
    updateVideoUI();
    return;
  }
  if (P.el && !P.el.paused) P.el.pause();
  ytYield(true);
  if (a.done || (f && f.state === 0)) {
    a.done = false; a.pos = 0;
    if (a.virtVideo) saveVirtVideo(a); else { markDirty(a); syncPairedState(a, { done: false, pos: 0 }); }
    ytSeek(0, true); return;
  }
  if ((!f || f.state == null || f.state === -1 || f.state === 5) && (a.pos || 0) >= 5) { ytSeek(a.pos, true); return; }
  ytPost(el, 'play');
  YTW.lastProgAt = Date.now(); YTW.lastProgT = ytPos(a, f); YTW.stallTries = 0;
  ytDoctorStart();
  doctorSync(true);
  updateVideoUI();
}
function ytSeek(t, play = false, { skipAudioPause = false } = {}) {
  ytCancelCountdown();
  const { a, el, f } = ytCurrent(); if (!a || !el) return;
  const d = ytDur(a, f);
  t = Math.max(0, d ? Math.min(Math.max(0, d - 2), t) : t);
  if (f) { f.t = t; f.endedNotified = false; }
  a.pos = Math.floor(t); a.done = false;
  if (a.virtVideo) saveVirtVideo(a);
  else { markDirty(a); syncPairedState(a, { pos: a.pos, done: false }); }
  if (play) {
    if (!skipAudioPause && P.el && !P.el.paused) P.el.pause();
    if (skipAudioPause) YTW.yielded = true; else ytYield(true);
  }
  ytPost(el, 'seek', { t });
  if (play) { ytPost(el, 'play'); YTW.lastProgAt = Date.now(); YTW.lastProgT = t; YTW.stallTries = 0; ytDoctorStart(); }
  doctorSync(true);
  updateVideoUI();
}
function ytSkip(dt) {
  const { a, pod, el, f } = ytCurrent(); if (!a || !el) return;
  const d = ytDur(a, f), cur = ytPos(a, f);
  const target = Math.max(0, d ? Math.min(Math.max(0, d - 3), cur + dt) : cur + dt);
  const actual = target - cur;
  haptic('light');
  ytSeek(target);
  if (pod && actual !== 0) noteHandoffShift(a, -actual);
}
function noteHandoffShift(vid, deltaAudioMinusVideo) {
  const r = YTW.handoffReturn;
  if (!r || r.vidId !== vid.id || Date.now() - r.at > 15000) return;
  r.delta += Math.round(deltaAudioMinusVideo);
  r.at = Date.now();
  if (!r.delta) return;
  const nextOff = Math.max(-600, Math.min(600, epOffset(vid.id, vid.feedId) + r.delta));
  const sign = nextOff >= 0 ? '+' : '−';
  toast(`Audio alignment ${sign}${Math.abs(nextOff)}s?`, 'Save', () => {
    setEpOffset(vid.id, vid.feedId, nextOff);
    YTW.handoffReturn = null;
    toast(`Saved audio offset (${sign}${Math.abs(nextOff)}s)`);
  });
}
function ytAdSkip() {
  const { a, pod, el, f } = ytCurrent(); if (!a || !el) return;
  if (YTW.run && YTW.run.aid !== a.id) YTW.run = null;
  const cur = ytPos(a, f), d = ytDur(a, f);
  const r = YTW.run || (YTW.run = { aid: a.id, from: cur, n: 0 });
  const target = d ? Math.min(Math.max(0, d - 5), cur + AD_STEP) : cur + AD_STEP;
  const moved = Math.max(0, Math.round(target - cur));
  if (moved > 0) { r.n += moved; ytSeek(target); if (pod) noteHandoffShift(a, -moved); }
  clearTimeout(YTW.runTimer);
  YTW.runTimer = setTimeout(() => { YTW.run = null; updateVideoUI(); }, 30e3);
  haptic('light');
  updateVideoUI();
}
function ytAdUndo() {
  const r = YTW.run; if (!r) return;
  YTW.run = null; clearTimeout(YTW.runTimer);
  haptic('light');
  ytSeek(r.from);
}
function ytAdvance(autoplay = false, target = null) {
  ytCancelCountdown();
  const { a, el, f } = ytCurrent();
  const wasPlaying = autoplay || f?.state === 1 || f?.state === 3;
  if (a) {
    ytSavePos(a, true);
    if (!a.read) {
      a.read = true;
      if (a.virtVideo) saveVirtVideo(a);
      else { markDirty(a); syncPairedState(a, { read: true }); }
      updateItem(a); scheduleNavOnly();
    }
  }
  YTW.run = null; clearTimeout(YTW.runTimer);
  const nx = target || ytNextItem(S.selectedId);
  if (!nx) { ytSend('pause'); ytDoctorStop(); toast('No more videos in this list'); return; }
  const nxVid = pairRole(nx).vid;
  const reuse = !!(nxVid?.video && YT_WRAP && el?.isConnected && el.dataset.ready === '1' && wasPlaying && navigator.onLine !== false);
  if (reuse) {
    ytClearReuse();
    const start = !nxVid.done && (nxVid.pos || 0) >= 5 ? Math.floor(nxVid.pos) : 0;
    YTW.reuseFrame = { el, targetVid: nxVid.video, start };
    YTW.autoplayNext = '';
    ytDoctorStop();
  } else {
    ytClearReuse();
    ytSend('pause');
    ytDoctorStop();
    if (nxVid && wasPlaying) YTW.autoplayNext = nxVid.id;
  }
  haptic('selection');
  selectArticle(nx.id);
}
function ytOpenApp(a = getItem(S.selectedId), { queue = false } = {}) {
  ytCancelCountdown();
  const { vid } = pairRole(a);
  if (!vid) return;
  const { a: curVid, f } = ytCurrent();
  const t = vid.id === curVid?.id ? ytPos(vid, f) : (vid.pos || 0);
  ytSavePos(vid, true);
  ytSend('pause');
  ytDoctorStop();
  ytYield(false);
  doctorSync(true);
  haptic('light');
  let url;
  if (queue) {
    const ids = tvQueueFrom(a.id).map(id => pairRole(getItem(id)).vid?.video).filter(Boolean).slice(0, 50);
    url = ids.length > 1 ? 'https://www.youtube.com/watch_videos?video_ids=' + ids.map(encodeURIComponent).join(',') : ytWatchUrl(vid.video, t);
  } else {
    url = ytWatchUrl(vid.video, t);
  }
  if (nativeHas('openApp')) {
    native.call('openApp', { url }, { timeout: 0 }).catch(() => window.open(url, '_blank', 'noopener'));
  } else {
    window.open(url, '_blank', 'noopener');
  }
}
function ytHandleState(f, state, t, d) {
  const prev = f.state;
  // the video's states in the first seconds after Pocket Handoff gives it the audio back, timed from the page getting
  // that word: where the ~6 s first return goes (#45)
  const back = YTW.handoffReturn;
  if (back?.t0 && state !== prev && Date.now() - back.t0 < 20000) doctorNote('yt', `return state=${state} +${Date.now() - back.t0}ms`);
  if (Number.isFinite(t)) f.t = t;
  if (Number.isFinite(d) && d > 0) f.d = d;
  // While Pocket Handoff owns background audio, never let a late YouTube playing/buffering event reclaim audio.
  if (YTW.bgHandoff && (state === 1 || state === 3)) {
    f.state = 2;
    ytSend('pause');
    return;
  }
  if (state === 1 && prev !== 1) {
    if (P.el && !P.el.paused) P.el.pause(); // one thing playing at a time
    ytYield(true);
    f.endedNotified = false;
    YTW.lastProgAt = Date.now(); YTW.lastProgT = f.t; YTW.stallTries = 0;
    clearTimeout(YTW.handoffRetryTimer); YTW.handoffRetryTimer = 0;
    clearTimeout(YTW.handoffVerifyTimer); YTW.handoffVerifyTimer = 0;
    ytDoctorStart();
  } else if (state === 2 || state === 0) {
    ytDoctorStop();
  }
  f.state = state;
  const { vid: a } = pairRole(getItem(S.selectedId));
  if (!a || !f.el.closest('.post > .player')) return;
  if (state === 1 && prev !== 1 && typeof HUBS !== 'undefined') HUBS.onPlayStart(a.id);
  if (state === 1) { ytSavePos(a, false); doctorSync(prev !== 1); }
  else if (state === 2) { ytSavePos(a, true); doctorSync(true); }
  else if (state === 3) { doctorSync(prev !== 3); }
  else if (state === 0) {
    a.done = true; a.pos = 0;
    if (!a.read) { a.read = true; scheduleNavOnly(); }
    if (a.virtVideo) { saveVirtVideo(a); }
    else {
      markDirty(a); syncPairedState(a, { done: true, read: true }); flush();
      if (typeof HUBS !== 'undefined') HUBS.onPlayFinish(a.id);
    }
    updateItem(a); ytYield(false); doctorSync(true);
    if (!f.endedNotified) {
      f.endedNotified = true;
      if (typeof NP !== 'undefined' && NP.sleepMins === 'end') {
        NP.sleepMins = 0; NP.sleepAt = 0; clearInterval(NP.sleepTimer); NP.sleepTimer = 0;
        if (NATIVE) native.call('audio.sleep', { secs: 0, endOfTrack: false }).catch(() => {});
        npSync(); updateVideoUI();
        if (typeof syncNativeAudioQueue === 'function') syncNativeAudioQueue();
        if ($('#dlg-queue')?.open && typeof renderQueueDialog === 'function') renderQueueDialog();
        toast('Sleep timer: stopped at end of video');
      } else if (S.settings.autoplayNext !== false) {
        const nx = ytNextItem(S.selectedId);
        if (nx) ytStartCountdown(nx, S.selectedId);
      } else {
        const nx = ytNextItem(S.selectedId);
        if (nx) toast('Video finished', 'Play next', () => ytAdvance(true, nx));
      }
    }
  }
  updateVideoUI();
}
function updateVideoUI() {
  const bar = $('#rbody .vbar'); if (!bar) return;
  const { a, pod, el, f } = ytCurrent(); if (!a) return;
  const ctl = $('.vctl', bar); if (ctl) ctl.hidden = !el;
  const t = ytPos(a, f), d = ytDur(a, f) || (pod?.dur || 0);
  vbarLabels(bar, { a, pod, t, d, on: !!(f && (f.state === 1 || f.state === 3)), f });
  miniDup();
}
// listen to our player page (yt.html)
addEventListener('message', e => {
  if (!e.source) return;
  if (YT_WRAP && e.origin === YT_WRAP_ORIGIN && e.data?.feedme === 'yt') {
    const el = [...document.querySelectorAll('iframe[data-ytw]')].find(f => f.contentWindow === e.source);
    if (!el) return;
    const m = e.data;
    let f = YTW.frames.get(e.source);
    if (!f || f.el !== el) YTW.frames.set(e.source, f = { el, state: null, t: 0, d: 0, error: 0, lastSave: 0, endedNotified: false });
    if (m.type === 'ready') { el.dataset.ready = '1'; updateVideoUI(); }
    else if (m.type === 'loaded') {
      if (m.v && el.dataset.ytw === m.v) {
        el.dataset.ready = '1';
        if (YTW.reuseTimer && (!YTW.reuseTarget || YTW.reuseTarget === m.v)) {
          clearTimeout(YTW.reuseTimer); YTW.reuseTimer = 0; YTW.reuseTarget = '';
        }
        f.state = 3; f.endedNotified = false;
        updateVideoUI();
      }
    }
    else if (m.type === 'error') { f.error = Number(m.code) || -1; ytFallback(el); }
    else if (m.type === 'state') ytHandleState(f, m.state, m.t, m.d);
  }
});
