#!/usr/bin/env node
// Checks the modes, hubs, 3-tier interlinking, timely ranking, and persistent Up Next / sit-back autoplay
// experience (#90, #91, #92, #93, #94) in WebKit (390×844 mobile viewport), with zero internet dependency:
//   1. Top mode lens (Articles · Audio · Video · All), universal scoping, auto-mode switch, safe mark-all-read
//   2. Capability classification (pure articles, dedicated podcasts incl. 1-item empty-body, YouTube, mp4, narrated)
//   3. 3-tier interlinking (Tier-1 3-way equiv & sync v2, Tier-2 refs, Tier-3 virtual YouTube videos & oEmbed)
//   4. Timely ranking (cadence, superseded daily exclusion, priority & affinity boost, duration chips)
//   5. Persistent Up Next queue & sit-back Auto-Play Next (migration, #dlg-queue a11y/dt-ax, per-show speed,
//      end-of-show sleep, video countdown & iframe reuse/fallback, native bridge payloads, curate, sendSnapshot)
//
//   npm run check:hubs
//
// Exits non-zero if a check fails.
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

import { webkit } from './playwright.mjs';
const here = dirname(fileURLToPath(import.meta.url)), root = resolve(here, '..');

const PORT = 8261 + Math.floor(Math.random() * 29);
const ORIGIN = `http://127.0.0.1:${PORT}`;
const server = spawn('python3', [join(root, 'ios/scripts/range_serve.py'), root, String(PORT)], { stdio: 'ignore' });
let failed = 0;
const check = (name, ok, extra = '') => {
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}${extra ? ' — ' + extra : ''}`);
  if (!ok) failed++;
};

const YT_STUB_HTML = `<!doctype html><meta charset="utf-8"><title>yt-stub</title><script>
window.__cmds = [];
addEventListener('message', e => {
  const m = e.data;
  if (!m || m.feedme !== 'yt') return;
  window.__cmds.push(m);
  if (m.cmd === 'load' && !location.pathname.includes('noload')) {
    parent.postMessage({ feedme: 'yt', type: 'loaded', v: m.v }, '*');
  }
});
parent.postMessage({ feedme: 'yt', type: 'ready' }, '*');
</script>`;

try {
  await new Promise(r => setTimeout(r, 700));
  const browser = await webkit.launch();
  const opts = { viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, deviceScaleFactor: 3 };
  const open = async ({ url = `${ORIGIN}/index.html`, init = null, extraRoute = null } = {}) => {
    const ctx = await browser.newContext(opts);
    const page = await ctx.newPage();
    const errors = [];
    page.on('pageerror', e => errors.push(e.message));
    await ctx.route('**/*', route => {
      const reqUrl = route.request().url();
      if (extraRoute && extraRoute(route, reqUrl)) return;
      if (reqUrl.startsWith(ORIGIN + '/') || reqUrl.startsWith('file://') || reqUrl.startsWith('data:') || reqUrl.startsWith('blob:')) {
        return route.continue();
      }
      return route.abort();
    });
    if (init) await page.addInitScript(init);
    await page.goto(url);
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    return { ctx, page, errors };
  };

  // =========================================================================
  // 1. Top mode lens (Articles · Audio · Video · All)
  // =========================================================================
  {
    const { ctx, page, errors } = await open();
    const init = await page.evaluate(() => {
      localStorage.setItem('feedme.picked', '1');
      return { defaultMode: S.mode, settingsMode: S.settings.mode };
    });
    check('mode lens: default mode is articles', init.defaultMode === 'articles' && init.settingsMode === 'articles', JSON.stringify(init));

    const r1 = await page.evaluate(() => {
      const now = Date.now(), h = 36e5;
      S.feeds = [
        { id: 'site1', url: 'https://news.example/rss.xml', title: 'Daily News', siteUrl: 'https://news.example/', folder: 'Mix', error: '' },
        { id: 'pod1', url: 'https://pod.example/podcast.xml', title: 'Tech Pod', siteUrl: 'https://pod.example/', folder: 'Podcasts', error: '' },
        { id: 'pod2', url: 'https://mixpod.example/feed.xml', title: 'Mix Pod', siteUrl: 'https://mixpod.example/', folder: 'Mix', error: '' },
        { id: 'yt1', url: 'https://www.youtube.com/feeds/videos.xml?channel_id=UC0000000000000000000001', title: 'Demo Channel', siteUrl: 'https://www.youtube.com/channel/UC0000000000000000000001', folder: 'Mix', error: '' },
      ];
      buildFeedMap();
      S.articles.clear(); invalidateDups(); invalidatePairs();
      const add = (o) => {
        const a = {
          author: '', raw: '', html: '<p>Short body.</p>', text: 'Short body.', words: 2,
          image: '', read: false, starred: false, added: now, lastSeen: now,
          video: '', audio: '', dur: 0, ...o,
        };
        S.articles.set(a.id, a);
        return a;
      };
      add({ id: 'site1:a1', feedId: 'site1', title: 'Art Recent', link: 'https://news.example/a1', date: now - 2 * h, starred: true });
      add({ id: 'site1:a2', feedId: 'site1', title: 'Art Old', link: 'https://news.example/a2', date: now - 48 * h });
      add({ id: 'site1:a3', feedId: 'site1', title: 'Art Read', link: 'https://news.example/a3', date: now - 3 * h, read: true, starred: true });
      add({ id: 'pod1:p1', feedId: 'pod1', title: 'Pod Solo', link: 'https://pod.example/p1', date: now - 1 * h, audio: 'https://cdn.pod.example/1.mp3', dur: 900, starred: true });
      add({ id: 'pod2:p1', feedId: 'pod2', title: 'Mix Pod Ep', link: 'https://mixpod.example/p1', date: now - 4 * h, audio: 'https://cdn.mixpod.example/1.mp3', dur: 1500 });
      add({ id: 'yt1:v1', feedId: 'yt1', title: 'Demo Vid 1', link: 'https://www.youtube.com/watch?v=vid00000001', date: now - 2 * h, video: 'vid00000001', dur: 600, starred: true });
      add({ id: 'yt1:v2', feedId: 'yt1', title: 'Demo Vid Old', link: 'https://www.youtube.com/watch?v=vid00000002', date: now - 60 * h, video: 'vid00000002', dur: 600 });
      // Narrated essay inside site1 (counts in Articles AND Audio)
      const longTxt = 'word '.repeat(270).trim();
      add({ id: 'site1:n1', feedId: 'site1', title: 'Narrated Essay', link: 'https://news.example/n1', date: now - 1 * h, html: `<p>${longTxt}</p>`, text: longTxt.slice(0, 400), words: 270, audio: 'https://cdn.news.example/n1.mp3', dur: 1000 });
      invalidatePairs();
      S.settings.filter = 'unread';
      setView({ type: 'all' });
      const tabs = $$('#mode-bar [data-mode]').map(b => ({ mode: b.dataset.mode, pressed: b.getAttribute('aria-pressed'), n: b.querySelector('.mode-n')?.textContent || '0' }));
      const mcAll = modeCountsForScope({ type: 'all' });
      const mcToday = modeCountsForScope({ type: 'today' });
      const mcStar = modeCountsForScope({ type: 'starred' });
      const mcMix = modeCountsForScope({ type: 'folder', name: 'Mix' });
      // Check standalone sidebar rows retired
      const legacyRows = $$('#nav [data-view="shows"], #nav [data-view="videos"], #nav [data-view="podcasts"], #nav [data-view="audio"], #nav [data-view="video"]').length;
      // Scope lens inside Folder (Mix), Today, Starred
      setView({ type: 'folder', name: 'Mix' });
      setMode('audio');
      const mixAudioIds = visibleArticles().map(a => a.id).sort();
      setView({ type: 'today' });
      setMode('video');
      const todayVideoIds = visibleArticles().map(a => a.id).sort();
      setView({ type: 'starred' });
      setMode('articles');
      const starArtIds = visibleArticles().map(a => a.id).sort();
      setMode('audio');
      const starAudIds = visibleArticles().map(a => a.id).sort();
      setMode('video');
      const starVidIds = visibleArticles().map(a => a.id).sort();
      // Auto-mode switch on opening single-kind folder (Podcasts)
      setMode('articles');
      setView({ type: 'folder', name: 'Podcasts' });
      const podFolderMode = S.mode;
      // setView legacy mappings + appIntent mappings
      setView({ type: 'audio' }); const svAudio = [S.view.type, S.mode];
      setView({ type: 'video' }); const svVideo = [S.view.type, S.mode];
      setView({ type: 'shows' }); const svShows = [S.view.type, S.mode];
      setView({ type: 'articles' }); const svArts = [S.view.type, S.mode];
      appIntent({ action: 'open', view: 'podcasts' }); const aiPod = [S.view.type, S.mode];
      appIntent({ action: 'open', view: 'video' }); const aiVid = [S.view.type, S.mode];
      appIntent({ action: 'open', view: 'shows' }); const aiShows = [S.view.type, S.mode];
      appIntent({ action: 'open', view: 'articles' }); const aiArts = [S.view.type, S.mode];
      // Persist mode = 'video' across reload
      setMode('video');
      saveFeeds();
      return { tabs, mcAll, mcToday, mcStar, mcMix, legacyRows, mixAudioIds, todayVideoIds, starArtIds, starAudIds, starVidIds, podFolderMode, svAudio, svVideo, svShows, svArts, aiPod, aiVid, aiShows, aiArts };
    });

    check('mode lens: tab counts match scope in All (articles/audio/video/all)',
      r1.mcAll.articles === 3 && r1.mcAll.audio === 3 && r1.mcAll.video === 2 && r1.mcAll.all === 7 && r1.tabs.length === 4,
      JSON.stringify({ mcAll: r1.mcAll, tabs: r1.tabs }));
    check('mode lens: universal scoping counts match in Today, Starred, and Folder',
      r1.mcToday.articles === 2 && r1.mcToday.audio === 3 && r1.mcToday.video === 1 && r1.mcToday.all === 5
      && r1.mcStar.articles === 2 && r1.mcStar.audio === 1 && r1.mcStar.video === 1 && r1.mcStar.all === 4
      && r1.mcMix.articles === 3 && r1.mcMix.audio === 2 && r1.mcMix.video === 2 && r1.mcMix.all === 6,
      JSON.stringify({ today: r1.mcToday, star: r1.mcStar, mix: r1.mcMix }));
    check('mode lens: visibleArticles scoped in Folder, Last 24 hours, and Starred',
      r1.mixAudioIds.join() === 'pod2:p1,site1:n1' && r1.todayVideoIds.join() === 'yt1:v1'
      && r1.starArtIds.join() === 'site1:a1,site1:a3' && r1.starAudIds.join() === 'pod1:p1' && r1.starVidIds.join() === 'yt1:v1',
      JSON.stringify({ mixAudioIds: r1.mixAudioIds, todayVideoIds: r1.todayVideoIds, starArtIds: r1.starArtIds, starAudIds: r1.starAudIds, starVidIds: r1.starVidIds }));
    check('mode lens: opening single-kind Podcasts folder switches mode to audio', r1.podFolderMode === 'audio', r1.podFolderMode);
    check('mode lens: standalone sidebar Shows/Videos/Podcasts rows retired', r1.legacyRows === 0, `${r1.legacyRows} legacy rows`);
    check('mode lens: setView & appIntent map audio/video/shows/podcasts/articles cleanly',
      r1.svAudio.join(':') === 'all:audio' && r1.svVideo.join(':') === 'all:video' && r1.svShows.join(':') === 'all:audio' && r1.svArts.join(':') === 'all:articles'
      && r1.aiPod.join(':') === 'all:audio' && r1.aiVid.join(':') === 'all:video' && r1.aiShows.join(':') === 'all:audio' && r1.aiArts.join(':') === 'all:articles',
      JSON.stringify({ sv: [r1.svAudio, r1.svVideo, r1.svShows, r1.svArts], ai: [r1.aiPod, r1.aiVid, r1.aiShows, r1.aiArts] }));

    // Persistence across reload
    await page.reload();
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    const persistedMode = await page.evaluate(() => S.mode);
    check('mode lens: mode persists across reload', persistedMode === 'video', persistedMode);

    // Auto-mode switch on single-feed subscribe (podcast -> audio, YouTube -> video, site -> articles)
    const subModes = await page.evaluate(async () => {
      S.feeds = []; S.articles.clear(); buildFeedMap(); invalidatePairs();
      setView({ type: 'all' });
      const runSub = async (url, parsed, folder = '') => {
        S.mode = S.settings.mode = 'articles';
        if (parsed.items?.[0]?.video) S.mode = S.settings.mode = 'articles';
        if (!parsed.items?.[0]?.audio && !parsed.items?.[0]?.video) S.mode = S.settings.mode = 'video';
        S.view = { type: 'all' };
        ADD.pv = { found: { url, parsed } };
        $('#add-folder').value = folder;
        $('#add-preview').innerHTML = '<button id="add-sub" type="button">Subscribe</button>';
        await subscribeFromPreview();
        return S.mode;
      };
      const podMode = await runSub('https://newpod.example/rss.xml', {
        title: 'New Pod', link: 'https://newpod.example/', items: [
          { guid: 'p1', title: 'Ep 1', link: 'https://newpod.example/1', date: Date.now(), html: '', audio: 'https://newpod.example/1.mp3', dur: 600 },
        ],
      });
      S.view = { type: 'all' };
      const ytMode = await runSub('https://www.youtube.com/feeds/videos.xml?channel_id=UC0000000000000000000009', {
        title: 'New YT', link: 'https://www.youtube.com/channel/UC0000000000000000000009', items: [
          { guid: 'v1', title: 'Vid 1', link: 'https://www.youtube.com/watch?v=newvid00001', date: Date.now(), html: '', video: 'newvid00001' },
        ],
      });
      S.view = { type: 'all' };
      const siteMode = await runSub('https://newsite.example/feed.xml', {
        title: 'New Site', link: 'https://newsite.example/', items: [
          { guid: 's1', title: 'Post 1', link: 'https://newsite.example/1', date: Date.now(), html: '<p>Hello world</p>' },
        ],
      });
      return { podMode, ytMode, siteMode };
    });
    check('mode lens: auto-mode switch on single-feed subscribe (pod→audio, yt→video, site→articles)',
      subModes.podMode === 'audio' && subModes.ytMode === 'video' && subModes.siteMode === 'articles',
      JSON.stringify(subModes));

    // Safe Mark all as read in All mode protects Audio/Video via #dlg-confirm + "Mark shows too" toast action
    const mar = await page.evaluate(async () => {
      const now = Date.now();
      S.feeds = [
        { id: 'ms', url: 'https://ms.example/rss', title: 'MS', folder: '', error: '' },
        { id: 'mp', url: 'https://mp.example/podcast.xml', title: 'MP', folder: '', error: '' },
        { id: 'my', url: 'https://www.youtube.com/feeds/videos.xml?channel_id=UC0000000000000000000002', title: 'MY', folder: '', error: '' },
      ];
      buildFeedMap(); S.articles.clear(); invalidateDups(); invalidatePairs();
      S.articles.set('ms:1', { id: 'ms:1', feedId: 'ms', title: 'Article 1', link: 'https://ms.example/1', date: now, html: '<p>a</p>', text: 'a', words: 1, read: false, added: now, lastSeen: now });
      S.articles.set('mp:1', { id: 'mp:1', feedId: 'mp', title: 'Episode 1', link: 'https://mp.example/1', date: now - 1000, audio: 'https://mp.example/1.mp3', dur: 600, html: '', text: '', words: 0, read: false, added: now, lastSeen: now });
      S.articles.set('my:1', { id: 'my:1', feedId: 'my', title: 'Video 1', link: 'https://www.youtube.com/watch?v=marvid00001', video: 'marvid00001', dur: 300, html: '', text: '', words: 0, read: false, added: now, lastSeen: now });
      S.settings.filter = 'unread';
      setView({ type: 'all' });
      setMode('all');
      SEEN.add('ms:1'); SEEN.add('mp:1'); SEEN.add('my:1');
      // First test cancel: nothing marked read
      const pCancel = markAllRead();
      await new Promise(r => setTimeout(r, 30));
      const dlgOpen1 = $('#dlg-confirm').open;
      const title1 = $('#cf-title').textContent;
      const body1 = $('#cf-body').textContent;
      $('#cf-cancel').click();
      await pCancel;
      const afterCancel = ['ms:1', 'mp:1', 'my:1'].map(id => S.articles.get(id).read);
      // Now confirm: article marked read, shows kept unread, toast offers "Mark shows too"
      const pOk = markAllRead();
      await new Promise(r => setTimeout(r, 30));
      $('#cf-ok').click();
      await pOk;
      await new Promise(r => setTimeout(r, 30));
      const afterOk = ['ms:1', 'mp:1', 'my:1'].map(id => S.articles.get(id).read);
      const toastBtn = $('#toast button');
      const toastAct = toastBtn?.textContent || '';
      toastBtn?.click();
      await new Promise(r => setTimeout(r, 30));
      const afterShowsToo = ['ms:1', 'mp:1', 'my:1'].map(id => S.articles.get(id).read);
      return { dlgOpen1, title1, body1, afterCancel, afterOk, toastAct, afterShowsToo };
    });
    check('mode lens: Mark all as read in All mode confirms via #dlg-confirm, protects shows, offers "Mark shows too"',
      mar.dlgOpen1 && /1 article/.test(mar.title1) && /2 episodes and videos/.test(mar.body1)
      && mar.afterCancel.join() === 'false,false,false'
      && mar.afterOk.join() === 'true,false,false'
      && mar.toastAct === 'Mark shows too'
      && mar.afterShowsToo.join() === 'true,true,true',
      JSON.stringify(mar));
    check('no page errors (area 1: mode lens)', errors.length === 0, errors.join(' | '));
    await ctx.close();
  }

  // =========================================================================
  // 2. Capability classification
  // =========================================================================
  {
    const { ctx, page, errors } = await open();
    const r = await page.evaluate(() => {
      const now = Date.now();
      const longText = 'essay '.repeat(260).trim();
      const siteF = { id: 'c_site', url: 'https://blog.example/rss.xml', title: 'Blog', siteUrl: 'https://blog.example/', folder: '', error: '' };
      const podEmptyF = { id: 'c_pod1', url: 'https://show.example/rss.xml', title: 'Tiny Pod', siteUrl: 'https://show.example/', folder: '', error: '' };
      const ytF = { id: 'c_yt', url: 'https://www.youtube.com/feeds/videos.xml?channel_id=UC0000000000000000000003', title: 'YT', siteUrl: 'https://www.youtube.com/channel/UC0000000000000000000003', folder: '', error: '' };
      const mp4F = { id: 'c_mp4', url: 'https://clip.example/feed.xml', title: 'MP4 Feed', siteUrl: 'https://clip.example/', folder: '', error: '' };
      S.feeds = [siteF, podEmptyF, ytF, mp4F]; buildFeedMap();
      S.articles.clear(); invalidateDups(); invalidatePairs();
      // Parse a direct .mp4 enclosure RSS
      const mp4Parsed = parseFeed(`<?xml version="1.0"?><rss version="2.0"><channel><title>MP4 Feed</title><link>https://clip.example/</link><item><title>Direct Clip</title><link>https://clip.example/1</link><guid>m1</guid><enclosure url="https://clip.example/video.mp4" type="video/mp4" length="12345"/></item></channel></rss>`, mp4F.url);
      mergeItems(mp4F, mp4Parsed.items);
      const mp4Art = [...S.articles.values()].find(a => a.feedId === 'c_mp4');
      // Pure article & narrated essay on siteF
      const pure = { id: 'c_site:pure', feedId: 'c_site', title: 'Pure Essay', link: 'https://blog.example/pure', date: now, html: '<p>hello</p>', text: 'hello', words: 120, read: false, added: now, lastSeen: now };
      const narr = { id: 'c_site:narr', feedId: 'c_site', title: 'Narrated Essay', link: 'https://blog.example/narr', date: now - 1000, html: `<p>${longText}</p>`, text: longText.slice(0, 400), words: 260, audio: 'https://blog.example/narr.mp3', dur: 1200, read: false, added: now, lastSeen: now };
      // 1-item empty-body podcast feed
      const pod1 = { id: 'c_pod1:ep', feedId: 'c_pod1', title: 'Ep 1', link: 'https://show.example/1', date: now, html: '', text: '', words: 0, audio: 'https://show.example/1.mp3', dur: 1800, read: false, added: now, lastSeen: now };
      // YouTube video item
      const yt1 = { id: 'c_yt:v1', feedId: 'c_yt', title: 'YT Vid', link: 'https://www.youtube.com/watch?v=capvid00001', date: now, html: '', text: '', words: 0, video: 'capvid00001', dur: 500, read: false, added: now, lastSeen: now };
      [pure, narr, pod1, yt1].forEach(a => S.articles.set(a.id, a));
      invalidatePairs();
      // Open narrated essay in reader and verify inline Listen bar
      S.settings.filter = 'unread';
      selectArticle(narr.id);
      const narrBarText = $('#rbody .il-narr')?.textContent?.replace(/\s+/g, ' ').trim() || '';
      narr.read = false; // restore unread so filter checks below see it
      // Check Narrated filter chip in Audio mode
      setView({ type: 'all' });
      setMode('audio');
      const hasNarrChip = !!$('#list [data-act="afilter"][data-af="narrated"]');
      S.audioFilter = 'narrated';
      renderList();
      const narrRows = visibleArticles().map(a => a.id);
      // Narrated essay also appears in Articles mode
      setMode('articles');
      const artIds = visibleArticles().map(a => a.id).sort();
      return {
        pureKind: itemKind(pure),
        podDedicated: isDedicatedPodFeed(podEmptyF),
        podKind: itemKind(pod1),
        ytFeed: isYtFeed(ytF),
        ytKind: itemKind(yt1),
        mp4MediaVideo: !!mp4Art?.mediaVideo,
        mp4Kind: itemKind(mp4Art),
        narrFlag: isNarratedArticle(narr),
        narrKind: itemKind(narr),
        narrInAudio: inMode(narr, 'audio'),
        narrInArticles: inMode(narr, 'articles'),
        narrBarText,
        hasNarrChip,
        narrRows,
        artIds,
      };
    });
    check('classification: pure article, 1-item empty-body podcast, YouTube, direct .mp4 mediaVideo',
      r.pureKind === 'article' && r.podDedicated && r.podKind === 'audio' && r.ytFeed && r.ytKind === 'video' && r.mp4MediaVideo && r.mp4Kind === 'video',
      JSON.stringify(r));
    check('classification: narrated essay (>=250w + audio on site) stays in Articles with Listen bar AND appears under Narrated in Audio',
      r.narrFlag && r.narrKind === 'article' && r.narrInArticles && r.narrInAudio
      && /Listen/.test(r.narrBarText) && /Add to Walk/.test(r.narrBarText)
      && r.hasNarrChip && r.narrRows.join() === 'c_site:narr' && r.artIds.includes('c_site:narr'),
      JSON.stringify({ narrBarText: r.narrBarText, hasNarrChip: r.hasNarrChip, narrRows: r.narrRows, artIds: r.artIds }));
    check('no page errors (area 2: classification)', errors.length === 0, errors.join(' | '));
    await ctx.close();
  }

  // =========================================================================
  // 3. 3-tier interlinking (Tier 1, Tier 2, Tier 3)
  // =========================================================================
  {
    const { ctx, page, errors } = await open();
    const r = await page.evaluate(() => {
      const now = Date.now();
      // Feed setup:
      // - Tier 1 creator group: siteA + podA + ytA (sitePair + pair)
      // - Tier 2 independent news article & show discussing it + referencing unrelated article
      // - Tier 3 unsubscribed YouTube videos in articles (embed, <=3 linkpost, Shorts, >=4 link dump)
      const siteA = { id: 'siteA', url: 'https://creator.example/rss', title: 'Creator Site', siteUrl: 'https://creator.example/', folder: '', error: '', at: 100 };
      const podA = { id: 'podA', url: 'https://creator.example/podcast.xml', title: 'Creator Pod', siteUrl: 'https://creator.example/pod', folder: '', pair: 'ytA', sitePair: 'siteA', error: '', at: 100, pat: 100, ft: { sitePair: 100 } };
      const ytA = { id: 'ytA', url: 'https://www.youtube.com/feeds/videos.xml?channel_id=UC1111111111111111111111', title: 'Creator YT', siteUrl: 'https://www.youtube.com/channel/UC1111111111111111111111', folder: '', pair: 'podA', sitePair: 'siteA', error: '', at: 100, pat: 100, ft: { sitePair: 100 } };
      const newsB = { id: 'newsB', url: 'https://indep.example/rss', title: 'Indep News', siteUrl: 'https://indep.example/', folder: '', error: '', at: 100 };
      const podB = { id: 'podB', url: 'https://otherpod.example/podcast.xml', title: 'Other Pod', siteUrl: 'https://otherpod.example/', folder: '', error: '', at: 100 };
      const linkF = { id: 'linkF', url: 'https://links.example/rss', title: 'Link Blog', siteUrl: 'https://links.example/', folder: 'Curated', error: '', at: 100 };
      S.feeds = [siteA, podA, ytA, newsB, podB, linkF]; buildFeedMap();
      S.articles.clear(); invalidateDups(); invalidatePairs();
      const mk = o => ({ author: '', raw: '', html: '', text: '', words: 20, image: '', read: false, starred: false, added: now, lastSeen: now, video: '', audio: '', dur: 0, ...o });
      // Tier 1: matching episode #42 across all 3
      const t1Art = mk({ id: 'siteA:42', feedId: 'siteA', title: 'Episode 42: Deep Dive', link: 'https://creator.example/ep-42', date: now - 36e5, html: '<p>Full writeup here.</p>', words: 100 });
      const t1Pod = mk({ id: 'podA:42', feedId: 'podA', title: 'Episode 42: Deep Dive', link: 'https://creator.example/ep-42', date: now - 35e5, audio: 'https://cdn.creator.example/42.mp3', dur: 1800, html: '<p>Show notes</p>' });
      const t1Vid = mk({ id: 'ytA:42', feedId: 'ytA', title: 'Episode 42: Deep Dive', link: 'https://www.youtube.com/watch?v=tier1vid042', date: now - 34e5, video: 'tier1vid042', dur: 1800 });
      // Tier 2: newsB article referenced by podB show notes (independent read state)
      const t2Art = mk({ id: 'newsB:story', feedId: 'newsB', title: 'Breaking Chip Story', link: 'https://indep.example/chips', date: now - 5 * 36e5, html: '<p>Chip details.</p>' });
      const t2Pod = mk({ id: 'podB:ep', feedId: 'podB', title: 'Weekly Roundup', link: 'https://otherpod.example/r1', date: now - 4 * 36e5, audio: 'https://cdn.otherpod.example/r1.mp3', dur: 900, html: '<p>Discussing <a href="https://indep.example/chips?utm_source=pod">this chip story</a>.</p>' });
      // Tier 2: article linking directly to unrelated podB / ytA video -> Featured on chip
      const t2Art2 = mk({ id: 'newsB:watch', feedId: 'newsB', title: 'Great Explainer', link: 'https://indep.example/explainer', date: now - 6 * 36e5, html: '<p><a href="https://www.youtube.com/watch?v=tier1vid042">Watch this</a></p>' });
      // Tier 3: embed + 2-link post (included) + Short (excluded) + 4-link dump (excluded)
      const t3Embed = mk({ id: 'linkF:emb', feedId: 'linkF', title: 'Cool Embed Post', link: 'https://links.example/emb', date: now - 2 * 36e5, html: '<iframe src="https://www.youtube-nocookie.com/embed/vytEmbed001"></iframe><p>Watch</p>' });
      const t3Two = mk({ id: 'linkF:two', feedId: 'linkF', title: 'Two Good Videos', link: 'https://links.example/two', date: now - 3 * 36e5, html: '<p><a href="https://www.youtube.com/watch?v=vytLink0001">One</a> and <a href="https://youtu.be/vytLink0002">Two</a> and <a href="https://www.youtube.com/shorts/vytShort001">Short</a></p>' });
      const t3Dump = mk({ id: 'linkF:dump', feedId: 'linkF', title: 'Weekly Link Dump', link: 'https://links.example/dump', date: now - 4 * 36e5, html: '<p><a href="https://www.youtube.com/watch?v=vytDump0001">1</a> <a href="https://www.youtube.com/watch?v=vytDump0002">2</a> <a href="https://www.youtube.com/watch?v=vytDump0003">3</a> <a href="https://www.youtube.com/watch?v=vytDump0004">4</a></p>' });
      [t1Art, t1Pod, t1Vid, t2Art, t2Pod, t2Art2, t3Embed, t3Two, t3Dump].forEach(a => S.articles.set(a.id, a));
      invalidatePairs(); ensureLinks();

      // Tier 1: creatorGroup & Read · Watch · Listen switcher
      const cg = creatorGroup(siteA);
      selectArticle(t1Art.id);
      const swLabels = $$('#rbody .il-sw').map(b => b.textContent.replace(/\s+/g, ' ').trim());
      t1Art.read = t1Pod.read = t1Vid.read = false; // restore unread before testing All-mode dedup & mode scoping
      // Tier 1 dedup scoped to All mode only
      S.settings.filter = 'unread';
      setView({ type: 'all' });
      setMode('all');
      const allIds = visibleArticles().map(a => a.id);
      setMode('articles');
      const artModeIds = visibleArticles().map(a => a.id);
      setMode('audio');
      const audModeIds = visibleArticles().map(a => a.id);
      setMode('video');
      const vidModeIds = visibleArticles().map(a => a.id);

      // Synced read across { art, vid, pod }, pos/done strictly between vid <-> pod
      t1Vid.pos = 120; syncPairedState(t1Vid, { pos: 120 });
      const podPos = t1Pod.pos, artPos = t1Art.pos || 0;
      t1Pod.done = true; syncPairedState(t1Pod, { done: true });
      const vidDone = !!t1Vid.done, artDone = !!t1Art.done;
      t1Art.read = true; syncPairedState(t1Art, { read: true });
      const readAfterArt = [t1Art.read, t1Pod.read, t1Vid.read];
      t1Vid.read = false; syncPairedState(t1Vid, { read: false });
      const readAfterVidUnread = [t1Art.read, t1Pod.read, t1Vid.read];

      // Tier 2: chips on Articles, card on Audio/Video, independent read state
      selectArticle(t2Art.id);
      const discussedChip = $('#rbody .il-chip')?.textContent?.trim() || '';
      selectArticle(t2Art2.id);
      const featuredChip = $('#rbody .il-chip')?.textContent?.trim() || '';
      selectArticle(t2Pod.id);
      const relCardHead = $('#rbody .il-card-h')?.textContent?.trim() || '';
      t2Pod.read = false; t2Art.read = false; // reset markOnOpen before verifying read independence
      t2Art.read = true; syncPairedState(t2Art, { read: true });
      const t2PodStillUnread = !t2Pod.read;

      // Tier 3: articleVideos() filtering & UI
      const vytIds = articleVideos().map(v => v.id).sort();
      setView({ type: 'all' }); setMode('video');
      S.videoFilter = 'articles';
      renderList();
      const fromArtDom = $$('#list .item').map(el => el.dataset.id).sort();
      const hasViaBadge = /Via Link Blog/.test($('#list').textContent);
      // Open vyt:vytEmbed001 -> star disabled, Via banner shown, progress/read persist in feedme.vyt
      selectArticle('vyt:vytEmbed001');
      const starDisabled = $('#btn-star').disabled;
      const viaBanner = $('#rbody .il-via-btn')?.textContent?.trim() || '';
      const ve = getItem('vyt:vytEmbed001');
      ve.pos = 77; ve.read = true; saveVirtVideo(ve);
      const vytStored = JSON.parse(localStorage.getItem('feedme.vyt') || '{}');

      // SYNC_V === 2 & mergeSync / inFeed roundtrip (drops dangling/self/invalid sitePair)
      const ms = mergeSync({
        v: 2,
        feeds: [
          { id: 'siteA', url: siteA.url, title: siteA.title, siteUrl: siteA.siteUrl, sitePair: 'podA', at: 200, ft: { sitePair: 200 } }, // invalid: site holds sitePair & target is media
          { id: 'podA', url: podA.url, title: podA.title, siteUrl: podA.siteUrl, pair: 'ytA', sitePair: 'siteA', at: 200, pat: 200, ft: { sitePair: 200 } },
          { id: 'ytA', url: ytA.url, title: ytA.title, siteUrl: ytA.siteUrl, pair: 'ytA', sitePair: 'missingId', at: 200, pat: 200, ft: { sitePair: 200 } }, // self pair + dangling sitePair
          { id: 'podB', url: podB.url, title: podB.title, siteUrl: podB.siteUrl, sitePair: 'podB', at: 200, ft: { sitePair: 200 } }, // self sitePair
        ],
        gone: {},
      });
      const byId = Object.fromEntries(ms.feeds.map(f => [f.id, f]));
      const badInFeed = inFeed({ id: 'x', url: 'https://x.example', sitePair: 12345 });
      return {
        cgIds: [cg.site?.id, cg.pod?.id, cg.yt?.id],
        swLabels,
        allHasT1: ['siteA:42', 'podA:42', 'ytA:42'].filter(id => allIds.includes(id)),
        artHasT1: artModeIds.includes('siteA:42'),
        audHasT1: audModeIds.includes('podA:42'),
        vidHasT1: vidModeIds.includes('ytA:42'),
        podPos, artPos, vidDone, artDone, readAfterArt, readAfterVidUnread,
        discussedChip, featuredChip, relCardHead, t2PodStillUnread,
        vytIds, fromArtDom, hasViaBadge, starDisabled, viaBanner, vytStored: vytStored.vytEmbed001,
        syncV: SYNC_V, msV: ms.v,
        keptPodSitePair: byId.podA?.sitePair,
        droppedSiteOwn: byId.siteA?.sitePair,
        droppedDangling: byId.ytA?.sitePair,
        droppedSelfPair: byId.ytA?.pair,
        droppedSelfSitePair: byId.podB?.sitePair,
        badInFeedSitePair: badInFeed?.sitePair,
      };
    });

    check('Tier 1: 3-way creator group & Read · Watch · Listen switcher',
      r.cgIds.join() === 'siteA,podA,ytA' && r.swLabels.length === 3
      && /^Read/.test(r.swLabels[0]) && /^Watch/.test(r.swLabels[1]) && /^Listen/.test(r.swLabels[2]),
      JSON.stringify({ cgIds: r.cgIds, swLabels: r.swLabels }));
    check('Tier 1: dedup scoped to All mode only (vid wins in All; each mode keeps its own)',
      r.allHasT1.join() === 'ytA:42' && r.artHasT1 && r.audHasT1 && r.vidHasT1,
      JSON.stringify({ allHasT1: r.allHasT1, art: r.artHasT1, aud: r.audHasT1, vid: r.vidHasT1 }));
    check('Tier 1: read syncs across {art,vid,pod}; pos/done sync strictly vid↔pod',
      r.podPos === 120 && r.artPos === 0 && r.vidDone === true && r.artDone === false
      && r.readAfterArt.join() === 'true,true,true' && r.readAfterVidUnread.join() === 'false,false,false',
      JSON.stringify(r));
    check('Tier 2: Discussed on / Featured on chips & Related in your feeds (N) card; read state independent',
      /Discussed on Other Pod/.test(r.discussedChip) && /Featured on Creator YT/.test(r.featuredChip)
      && r.relCardHead === 'Related in your feeds (1)' && r.t2PodStillUnread === true,
      JSON.stringify({ discussedChip: r.discussedChip, featuredChip: r.featuredChip, relCardHead: r.relCardHead, t2PodStillUnread: r.t2PodStillUnread }));
    check('Tier 3: embed & <=3 linkpost included, Shorts & >=4 dump excluded, Via badge & From Articles chip',
      r.vytIds.join() === 'vyt:vytEmbed001,vyt:vytLink0001,vyt:vytLink0002'
      && r.fromArtDom.join() === r.vytIds.join() && r.hasViaBadge && r.starDisabled && /Via Link Blog/.test(r.viaBanner)
      && r.vytStored?.pos === 77 && r.vytStored?.read === true,
      JSON.stringify({ vytIds: r.vytIds, fromArtDom: r.fromArtDom, hasViaBadge: r.hasViaBadge, starDisabled: r.starDisabled, viaBanner: r.viaBanner, vytStored: r.vytStored }));
    check('Tier 1 sync: SYNC_V === 2; mergeSync/inFeed keeps valid sitePair & drops dangling/self/invalid',
      r.syncV === 2 && r.msV === 2 && r.keptPodSitePair === 'siteA'
      && !r.droppedSiteOwn && !r.droppedDangling && !r.droppedSelfPair && !r.droppedSelfSitePair && r.badInFeedSitePair === '',
      JSON.stringify({ syncV: r.syncV, msV: r.msV, keptPodSitePair: r.keptPodSitePair, droppedSiteOwn: r.droppedSiteOwn, droppedDangling: r.droppedDangling, droppedSelfPair: r.droppedSelfPair, droppedSelfSitePair: r.droppedSelfSitePair, badInFeedSitePair: r.badInFeedSitePair }));

    // Tier 3 persistence across reload + stubbed enrichVirtVideos oEmbed update
    const { ctx: ctx2, page: page2, errors: err2 } = await open({
      init: () => {
        localStorage.setItem('feedme.picked', '1');
        localStorage.setItem('feedme.vyt', JSON.stringify({
          vytOemb0001: { read: true, done: false, pos: 45, dur: 0, title: '', author: '', at: Date.now() },
        }));
        window.native = {
          caps: ['auth', 'fetch'],
          on() {},
          async call(m, a) {
            if (m === 'fetch' && String(a?.url || '').includes('youtube.com/oembed')) {
              return { status: 200, url: a.url, text: JSON.stringify({ title: 'Real oEmbed Title', author_name: 'Real Channel' }) };
            }
            return {};
          },
        };
      },
    });
    const r3b = await page2.evaluate(async () => {
      const now = Date.now();
      S.feeds = [{ id: 'lf2', url: 'https://lf2.example/rss', title: 'LF2', folder: '', error: '' }];
      buildFeedMap(); S.articles.clear(); invalidatePairs();
      S.articles.set('lf2:1', { id: 'lf2:1', feedId: 'lf2', title: 'Original Post', link: 'https://lf2.example/1', date: now, html: '<iframe src="https://www.youtube-nocookie.com/embed/vytOemb0001"></iframe>', text: '', words: 5, read: false, added: now, lastSeen: now });
      invalidatePairs(); ensureLinks();
      const v0 = getItem('vyt:vytOemb0001');
      const before = { pos: v0?.pos, read: v0?.read };
      await new Promise(resolve => {
        enrichVirtVideos([v0], () => resolve());
        setTimeout(resolve, 1500);
      });
      const v1 = getItem('vyt:vytOemb0001');
      const stored = JSON.parse(localStorage.getItem('feedme.vyt') || '{}').vytOemb0001;
      return { before, title: v1?.title, author: v1?.author, storedTitle: stored?.title, storedAuthor: stored?.author };
    });
    check('Tier 3: vyt:* persists across reload and enrichVirtVideos updates via stubbed oEmbed',
      r3b.before.pos === 45 && r3b.before.read === true
      && r3b.title === 'Real oEmbed Title' && r3b.author === 'Real Channel'
      && r3b.storedTitle === 'Real oEmbed Title' && r3b.storedAuthor === 'Real Channel',
      JSON.stringify(r3b));
    check('no page errors (area 3: interlinking)', errors.length === 0 && err2.length === 0, [...errors, ...err2].join(' | '));
    await ctx2.close();
    await ctx.close();
  }

  // =========================================================================
  // 4. Timely ranking
  // =========================================================================
  {
    const { ctx, page, errors } = await open();
    const r = await page.evaluate(() => {
      const now = Date.now(), h = 36e5, d = 864e5;
      S.feeds = [
        { id: 'daily', url: 'https://daily.example/podcast.xml', title: 'Daily Brief', folder: 'Podcasts', error: '' },
        { id: 'weekly', url: 'https://weekly.example/podcast.xml', title: 'Weekly Show', folder: 'Podcasts', error: '' },
        { id: 'epi', url: 'https://epi.example/podcast.xml', title: 'Episodic Show', folder: 'Podcasts', error: '' },
        { id: 'prio', url: 'https://prio.example/podcast.xml', title: 'Priority Show', folder: 'Podcasts', priority: true, error: '' },
        { id: 'aff', url: 'https://aff.example/podcast.xml', title: 'Affinity Show', folder: 'Podcasts', error: '' },
      ];
      buildFeedMap(); S.articles.clear(); invalidatePairs(); localStorage.removeItem('feedme.affinity'); affinityCache = null;
      const ep = (feedId, n, ageMs, dur = 1800) => {
        const a = { id: `${feedId}:${n}`, feedId, title: `${feedId} Ep ${n}`, link: `https://${feedId}.example/${n}`, date: now - ageMs, audio: `https://${feedId}.example/${n}.mp3`, dur, html: '', text: '', words: 0, read: false, done: false, pos: 0, added: now, lastSeen: now };
        S.articles.set(a.id, a); return a;
      };
      // Daily: 4 items 1 day apart (newest + 3 superseded)
      ep('daily', 1, 2 * h, 900);
      ep('daily', 2, 26 * h, 900);
      ep('daily', 3, 50 * h, 900);
      ep('daily', 4, 74 * h, 900);
      // Weekly: 3 items 7 days apart
      ep('weekly', 1, 10 * h, 2100);
      ep('weekly', 2, 7 * d + 10 * h, 2100);
      ep('weekly', 3, 14 * d + 10 * h, 2100);
      // Episodic: 3 items 25 days apart
      ep('epi', 1, 10 * h, 3600);
      ep('epi', 2, 25 * d, 3600);
      ep('epi', 3, 50 * d, 3600);
      // Priority (+35 exact on same feed cadence) vs Affinity vs Weekly baseline
      const prioEp = ep('prio', 1, 10 * h, 1800);
      ep('prio', 2, 7 * d + 10 * h, 1800);
      ep('prio', 3, 14 * d + 10 * h, 1800);
      const affEp = ep('aff', 1, 10 * h, 1800);
      const wkEp = S.articles.get('weekly:1');
      invalidatePairs();
      const basePrio = timelyScore(prioEp, now), baseWk = timelyScore(wkEp, now), baseAffBefore = timelyScore(affEp, now);
      for (let i = 0; i < 5; i++) recordAffinity('aff', 'finish');
      const baseAffAfter = timelyScore(affEp, now);

      const cad = { daily: feedCadence('daily'), weekly: feedCadence('weekly'), epi: feedCadence('epi') };
      const sup1 = isSupersededDaily(S.articles.get('daily:1'), now);
      const sup2 = isSupersededDaily(S.articles.get('daily:2'), now);
      const walkIds = walkQueueEpisodes({ type: 'all' }).map(a => a.id);

      setView({ type: 'all' }); setMode('audio'); S.settings.filter = 'unread';
      const streamHasSuperseded = visibleArticles().some(a => a.id === 'daily:2');
      // Duration chips (<20m = short, 20–45m = walk, 45m+ = long)
      S.audioFilter = 'short'; renderList(); const shortIds = visibleArticles().map(a => a.id).sort();
      S.audioFilter = 'walk'; renderList(); const walkDurIds = visibleArticles().map(a => a.id).sort();
      S.audioFilter = 'long'; renderList(); const longIds = visibleArticles().map(a => a.id).sort();
      S.audioFilter = 'all';
      return {
        cad, sup1, sup2,
        prioDelta: Math.round(basePrio - baseWk),
        affDelta: Math.round(baseAffAfter - baseAffBefore),
        walkHasDaily1: walkIds.includes('daily:1'),
        walkHasDaily2: walkIds.includes('daily:2'),
        walkFirst: walkIds[0],
        streamHasSuperseded,
        shortAllDaily: shortIds.length > 0 && shortIds.every(id => id.startsWith('daily:')),
        walkDurMatch: walkDurIds.includes('weekly:1') && walkDurIds.includes('prio:1') && !walkDurIds.includes('daily:1') && !walkDurIds.includes('epi:1'),
        longMatch: longIds.every(id => id.startsWith('epi:')) && longIds.length === 3,
      };
    });
    check('timely ranking: feedCadence detects daily vs weekly vs episodic',
      r.cad.daily === 'daily' && r.cad.weekly === 'weekly' && r.cad.epi === 'episodic', JSON.stringify(r.cad));
    check('timely ranking: superseded daily excluded from Walk Picks but kept in stream',
      !r.sup1 && r.sup2 && r.walkHasDaily1 && !r.walkHasDaily2 && r.streamHasSuperseded, JSON.stringify(r));
    check('timely ranking: priority (+35) & recordAffinity boost score',
      r.prioDelta === 35 && r.affDelta > 10 && r.walkFirst === 'prio:1',
      JSON.stringify({ prioDelta: r.prioDelta, affDelta: r.affDelta, walkFirst: r.walkFirst }));
    check('timely ranking: audio duration chips (<20m, 20–45m, 45m+)',
      r.shortAllDaily && r.walkDurMatch && r.longMatch,
      JSON.stringify({ shortAllDaily: r.shortAllDaily, walkDurMatch: r.walkDurMatch, longMatch: r.longMatch }));
    check('no page errors (area 4: timely ranking)', errors.length === 0, errors.join(' | '));
    await ctx.close();
  }

  // =========================================================================
  // 5. Persistent Up Next queue & sit-back Auto-Play Next
  // =========================================================================
  {
    const { ctx, page, errors } = await open({
      init: () => {
        localStorage.setItem('feedme.picked', '1');
        // Legacy feedme.upnext migration seed
        localStorage.setItem('feedme.upnext', JSON.stringify([
          { id: 'qp:leg', kind: 'audio' },
          { id: 'qv:leg', kind: 'video' },
        ]));
        window.__calls = [];
        window.__listeners = {};
        window.native = {
          caps: ['auth', 'fetch', 'audio', 'queue', 'doctor', 'download', 'intents', 'video'],
          on(ev, fn) { window.__listeners[ev] = fn; },
          async call(m, a) {
            window.__calls.push({ m, a: a === undefined ? null : JSON.parse(JSON.stringify(a)) });
            if (m === 'net') return { online: true, unmetered: true };
            if (m === 'download.all') return { done: [], running: [] };
            if (m === 'download.start') return { ok: true };
            if (m === 'audio.state') return { gen: -1, key: '', t: 0, d: 0, paused: true, finished: [] };
            if (m === 'audio.play') return true;
            if (m === 'audio.load') return { gen: 1 };
            if (m === 'intents.ready') return [];
            return true;
          },
        };
      },
    });

    const r5 = await page.evaluate(async () => {
      const now = Date.now(), h = 36e5;
      const longEssay = 'narrated '.repeat(270).trim();
      S.feeds = [
        { id: 'qp', url: 'https://qp.example/podcast.xml', title: 'Queue Pod', folder: 'Podcasts', error: '' },
        { id: 'qp2', url: 'https://qp2.example/podcast.xml', title: 'Fast Pod', folder: 'Podcasts', error: '' },
        { id: 'qs', url: 'https://qs.example/rss.xml', title: 'Essay Site', siteUrl: 'https://qs.example/', folder: '', error: '' },
        { id: 'qv', url: 'https://www.youtube.com/feeds/videos.xml?channel_id=UC2222222222222222222222', title: 'Queue YT', siteUrl: 'https://www.youtube.com/channel/UC2222222222222222222222', folder: '', pair: 'qp', error: '' },
      ];
      S.feedMap = null; buildFeedMap();
      S.feedMap.get('qp').pair = 'qv';
      S.articles.clear(); invalidatePairs();
      const mkPod = (id, feedId, title, ageH, dur = 1800) => {
        const a = { id, feedId, title, link: `https://${feedId}.example/${id}`, date: now - ageH * h, audio: `https://${feedId}.example/${id}.mp3`, dur, html: '', text: '', words: 0, read: false, done: false, pos: 0, added: now, lastSeen: now };
        S.articles.set(id, a); return a;
      };
      mkPod('qp:leg', 'qp', 'Legacy Ep', 5);
      mkPod('qp:1', 'qp', 'First Ep', 1);
      mkPod('qp:2', 'qp', 'Second Ep', 2);
      mkPod('qp2:1', 'qp2', 'Fast Ep', 3);
      // Narrated essay
      S.articles.set('qs:n1', { id: 'qs:n1', feedId: 'qs', title: 'Narrated Long Read', link: 'https://qs.example/n1', date: now - 10 * h, html: `<p>${longEssay}</p>`, text: longEssay.slice(0, 400), words: 270, audio: 'https://qs.example/n1.mp3', dur: 1200, read: false, done: false, pos: 0, added: now, lastSeen: now });
      // Paired YouTube videos
      S.articles.set('qv:leg', { id: 'qv:leg', feedId: 'qv', title: 'Legacy Vid', link: 'https://www.youtube.com/watch?v=qvid0000001', date: now - 2 * h, video: 'qvid0000001', dur: 1800, html: '', text: '', words: 0, read: false, done: false, pos: 0, added: now, lastSeen: now });
      S.articles.set('qv:1', { id: 'qv:1', feedId: 'qv', title: 'First Ep', link: 'https://www.youtube.com/watch?v=qvid0000002', date: now - 1 * h, video: 'qvid0000002', dur: 1800, html: '', text: '', words: 0, read: false, done: false, pos: 0, added: now, lastSeen: now });
      invalidatePairs();

      // 1) Migration from feedme.upnext -> feedme.queue
      const migrated = HUBS.loadQueue();
      const legacyGone = localStorage.getItem('feedme.upnext') === null;
      const migOk = migrated.audioManual.includes('qp:leg') && migrated.videoManual.includes('qv:leg') && legacyGone;

      // 2) Start Walk populates context queue + manual + Play Next pins at front
      setView({ type: 'all' }); setMode('audio');
      hubStartWalk();
      const afterWalk = { ...HUBS.orderedQueue('audio', P.id) };
      HUBS.addNext('qs:n1', 'audio'); // pin narrated essay at front!
      const afterPin = HUBS.orderedQueue('audio', P.id).manual[0];

      // 3) #dlg-queue hit targets (>=44x44pt), reorder, remove, reset, clear & .dt-ax wrapping
      openQueueDialog('audio');
      await new Promise(r => setTimeout(r, 40));
      const hitRects = $$('#dlg-queue .q-play, #dlg-queue .q-btn').map(el => {
        const b = el.getBoundingClientRect();
        return { cls: el.className, w: Math.round(b.width), h: Math.round(b.height) };
      });
      const all44 = hitRects.length > 0 && hitRects.every(x => x.w >= 44 && x.h >= 44);
      // Reorder: move qp:leg up before qs:n1
      const beforeMove = HUBS.orderedQueue('audio', P.id).all.slice(0, 3);
      HUBS.moveInQueue('qp:leg', -1, 'audio', P.id);
      const afterMove = HUBS.orderedQueue('audio', P.id).all.slice(0, 3);
      // Remove qp:leg
      HUBS.removeFromQueue('qp:leg', 'audio');
      const afterRemoveHas = HUBS.orderedQueue('audio', P.id).all.includes('qp:leg');
      // Check .dt-ax wrapping rules
      document.documentElement.classList.add('dt-ax');
      document.documentElement.style.setProperty('--fa', '16px');
      document.documentElement.style.setProperty('--fc', '6px');
      document.documentElement.style.setProperty('--sc', '1.3');
      renderQueueDialog();
      const dtAxStyles = {
        rowWrap: getComputedStyle($('#dlg-queue .q-row')).flexWrap,
        optsWrap: getComputedStyle($('#dlg-queue .q-opts')).flexWrap,
        footWrap: getComputedStyle($('#dlg-queue .q-foot')).flexWrap,
        metaWhiteSpace: getComputedStyle($('#dlg-queue .q-meta small')).whiteSpace,
      };
      document.documentElement.classList.remove('dt-ax');
      document.documentElement.style.setProperty('--fa', '0px');
      document.documentElement.style.setProperty('--fc', '0px');
      document.documentElement.style.setProperty('--sc', '1');
      // Reset & Clear
      HUBS.resetQueueToTimely('audio');
      const resetCtxLen = HUBS.orderedQueue('audio', P.id).context.length;
      HUBS.clearQueue('audio');
      const clearedLen = HUBS.orderedQueue('audio', P.id).all.length;
      $('#dlg-queue').close();

      // Re-seed manual narrated essay + walk context for curate, snapshot, queue reload
      HUBS.addNext('qs:n1', 'audio');
      HUBS.setContext('audio', ['qp:1', 'qp:2', 'qp2:1'], '');

      // 4) Per-show playback speed (showSpeeds) across queue transitions
      S.settings.showSpeeds = { qp: 1.5, qp2: 1.25 };
      saveSettings();
      playEpisode('qp:1', { autoplay: true });
      const rate1 = P.el.playbackRate;
      playEpisode('qp2:1', { autoplay: true });
      const rate2 = P.el.playbackRate;

      // 5) airpodsNext -> audio.remoteNext
      setSetting('airpodsNext', true);
      const remoteNextCall = window.__calls.filter(c => c.m === 'audio.remoteNext').at(-1)?.a;

      // 6) "End of current show" sleep timer (SLEEPS includes 'end') halting audio & video auto-advance
      const hasEndSleep = SLEEPS.includes('end');
      NP.sleepMins = 'end';
      const sleepIdx = SLEEPS.indexOf('end');
      // Trigger cycleSleep from previous item to inspect audio.sleep payload
      NP.sleepMins = SLEEPS[sleepIdx - 1];
      cycleSleep();
      const sleepPayload = window.__calls.filter(c => c.m === 'audio.sleep').at(-1)?.a;
      // Verify audio finishEpisode halts when NP.sleepMins === 'end'
      const curAudId = P.id;
      finishEpisode({});
      const audioHaltedBySleep = P.id === curAudId && NP.sleepMins === 0;
      // Verify video ytHandleState(0) halts when NP.sleepMins === 'end'
      NP.sleepMins = 'end';
      selectArticle('qv:1');
      const fakeFrame = { el: $('#rbody .post > .player') || document.createElement('div'), state: 1, t: 100, d: 100, error: 0, lastSave: 0, endedNotified: false };
      if (!fakeFrame.el.closest('.post > .player')) {
        const post = document.createElement('div'); post.className = 'post';
        const pl = document.createElement('div'); pl.className = 'player';
        post.append(pl); pl.append(fakeFrame.el);
      }
      ytHandleState(fakeFrame, 0, 100, 100);
      const videoHaltedBySleep = NP.sleepMins === 0 && !YTW.countdown;

      // 7) NativeAudio._state intercepting advanced / finished / sleepStopped despite gen === -1
      P.el._gen = 99;
      P.el._src = 'https://qp2.example/qp2:1.mp3';
      P.id = 'qp2:1';
      P.el._state({ type: 'advanced', id: 'qp:2', gen: -1, t: 12, d: 1800, paused: false, rate: 1.5, finished: ['qp2:1'] });
      const afterAdv = { pid: P.id, gen: P.el._gen, rate: P.el._rate, qp2Done: !!S.articles.get('qp2:1').done };
      const ackCall = window.__calls.filter(c => c.m === 'audio.ackFinished').at(-1)?.a;
      // sleepStopped despite ended on matching gen
      NP.sleepMins = 'end';
      P.el._state({ type: 'ended', gen: -1, t: 1800, d: 1800, paused: true, sleepStopped: true, finishedId: 'qp:2' });
      const sleepClearedByNative = NP.sleepMins === 0 && P.id === 'qp:2';

      // 8) Pocket Handoff paired video queue payload
      P.el.paused = true;
      S.articles.get('qv:1').done = false;
      S.articles.get('qp:1').done = false;
      S.articles.get('qp:1').read = false;
      S.articles.get('qv:leg').done = false;
      S.selectedId = 'qv:1';
      document.body.classList.add('reading');
      lastNativeQueueJson = '';
      syncNativeAudioQueue();
      const handoffQueueCall = window.__calls.filter(c => c.m === 'audio.queue').at(-1)?.a;

      // 9) curate() prioritizes manual queue (including narrated essay) & walk queue before generic dlAuto slots
      S.settings.dlAuto = 1;
      S.settings.dlMaxGB = 10;
      S.settings.dlKeepDays = 30;
      S.settings.dlWifi = false;
      dlReady = true;
      DL.clear(); dlSkip.clear();
      // Ensure qs:n1 (narrated essay) is manual, qp:1 unplayed newest, qp:2 unfinished for reload check
      S.articles.get('qp:2').done = false;
      HUBS.clearQueue('audio');
      HUBS.addNext('qs:n1', 'audio');
      HUBS.setContext('audio', ['qp:2'], '');
      window.__calls = [];
      await curate();
      const dlOrder = window.__calls.filter(c => c.m === 'download.start').map(c => c.a?.key);

      // 10) sendSnapshot() exports walk queue latest/next, per-show rate, and timely widgetShows
      window.__calls = [];
      snapLast = '';
      sendSnapshot();
      const snap = window.__calls.filter(c => c.m === 'widget.snapshot').at(-1)?.a;

      return {
        migOk, legacyGone,
        afterWalkManualLen: afterWalk.manual.length,
        afterWalkCtxLen: afterWalk.context.length,
        afterPin,
        all44,
        beforeMove, afterMove, afterRemoveHas,
        dtAxStyles,
        resetCtxLen, clearedLen,
        rate1, rate2,
        remoteNextCall,
        hasEndSleep, sleepPayload, audioHaltedBySleep, videoHaltedBySleep,
        afterAdv, ackCall, sleepClearedByNative,
        handoffQueueCall,
        dlOrder,
        snap,
      };
    });

    check('queue: migrates feedme.upnext -> feedme.queue', r5.migOk && r5.legacyGone, JSON.stringify({ migOk: r5.migOk, legacyGone: r5.legacyGone }));
    check('queue: Start Walk populates context queue & + Play Next pins at front',
      r5.afterWalkCtxLen >= 1 && r5.afterPin === 'qs:n1', JSON.stringify({ ctx: r5.afterWalkCtxLen, pin: r5.afterPin }));
    check('queue: #dlg-queue reorder/remove/reset/clear & >=44×44 hit regions & .dt-ax wrapping',
      r5.all44 && r5.beforeMove[0] === 'qs:n1' && r5.afterMove[0] === 'qp:leg' && !r5.afterRemoveHas
      && r5.resetCtxLen >= 1 && r5.clearedLen === 0
      && r5.dtAxStyles.rowWrap === 'wrap' && r5.dtAxStyles.optsWrap === 'wrap' && r5.dtAxStyles.footWrap === 'wrap' && r5.dtAxStyles.metaWhiteSpace === 'normal',
      JSON.stringify({ all44: r5.all44, beforeMove: r5.beforeMove, afterMove: r5.afterMove, resetCtxLen: r5.resetCtxLen, clearedLen: r5.clearedLen, dtAxStyles: r5.dtAxStyles }));
    check('autoplay: per-show playback speed (showSpeeds) applied across queue transitions',
      r5.rate1 === 1.5 && r5.rate2 === 1.25, `${r5.rate1} -> ${r5.rate2}`);
    check('sleep: SLEEPS includes "end", sends endOfTrack:true, halts audio & video auto-advance',
      r5.hasEndSleep && r5.sleepPayload?.endOfTrack === true && r5.audioHaltedBySleep && r5.videoHaltedBySleep,
      JSON.stringify({ hasEndSleep: r5.hasEndSleep, sleepPayload: r5.sleepPayload, audio: r5.audioHaltedBySleep, video: r5.videoHaltedBySleep }));
    check('bridge: audio.remoteNext, audio.ackFinished, NativeAudio._state advanced/finished/sleepStopped despite gen === -1',
      r5.remoteNextCall?.enabled === true
      && r5.afterAdv.pid === 'qp:2' && r5.afterAdv.gen === -1 && r5.afterAdv.rate === 1.5 && r5.afterAdv.qp2Done
      && r5.ackCall?.ids?.includes('qp2:1') && r5.sleepClearedByNative,
      JSON.stringify({ remoteNextCall: r5.remoteNextCall, afterAdv: r5.afterAdv, ackCall: r5.ackCall, sleepClearedByNative: r5.sleepClearedByNative }));
    check('bridge: Pocket Handoff paired video sends paired audio queue payload',
      Array.isArray(r5.handoffQueueCall?.items) && r5.handoffQueueCall.items[0]?.ytVideoId === 'qvid0000002' && r5.handoffQueueCall.items[0]?.id === 'qp:1',
      JSON.stringify(r5.handoffQueueCall?.items?.slice(0, 2)));
    check('curate(): prioritizes manual queue (incl. narrated essay) & walk queue before generic dlAuto',
      r5.dlOrder[0] === 'qs:n1' && r5.dlOrder.includes('qp:1'),
      JSON.stringify(r5.dlOrder));
    check('sendSnapshot(): exports walk queue latest/next, per-show rate, and timely widgetShows',
      r5.snap?.latest?.id === 'qs:n1' && !!r5.snap?.next?.id && r5.snap?.rate === 1 && Array.isArray(r5.snap?.shows) && r5.snap.shows.length >= 1,
      JSON.stringify({ latest: r5.snap?.latest?.id, next: r5.snap?.next?.id, rate: r5.snap?.rate, shows: r5.snap?.shows?.length }));

    // Reload to verify feedme.queue persists across reload
    await page.reload();
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    const persistedQueue = await page.evaluate(() => HUBS.loadQueue());
    check('queue: feedme.queue persists across reload',
      persistedQueue.audioManual.includes('qs:n1') && persistedQueue.audioContext.includes('qp:2'),
      JSON.stringify(persistedQueue));
    check('no page errors (area 5a: queue/bridge/curate/snapshot)', errors.length === 0, errors.join(' | '));
    await ctx.close();
  }

  // =========================================================================
  // 5b. Video 5s countdown + live iframe reuse + loaded/1500ms fallback
  // =========================================================================
  {
    const openYtMode = async (mode) => {
      const ytStubUrl = mode === 'noload' ? `${ORIGIN}/yt-stub-noload.html` : `${ORIGIN}/yt-stub.html`;
      const ctx = await browser.newContext(opts);
      const page = await ctx.newPage();
      const errors = [];
      page.on('pageerror', e => errors.push(e.message));
      await ctx.route('**/*', route => {
        const reqUrl = route.request().url();
        if (reqUrl.startsWith(`${ORIGIN}/yt-stub`)) {
          return route.fulfill({ status: 200, contentType: 'text/html', body: YT_STUB_HTML });
        }
        if (reqUrl.startsWith('file://') || reqUrl.startsWith('data:') || reqUrl.startsWith('blob:')) return route.continue();
        return route.abort();
      });
      await page.addInitScript(({ wrapUrl }) => {
        localStorage.setItem('feedme.picked', '1');
        window.native = {
          caps: ['auth', 'fetch', 'audio', 'queue', 'doctor', 'intents', 'video'],
          ytWrapper: wrapUrl,
          on() {},
          async call() { return true; },
        };
      }, { wrapUrl: ytStubUrl });
      await page.goto(`file://${join(root, 'index.html')}`);
      await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
      return { ctx, page, errors };
    };

    // Case A: loaded arrives -> clears fallback timer, same iframe node reused, src unchanged
    {
      const { ctx, page, errors } = await openYtMode('ok');
      const r = await page.evaluate(async () => {
        const now = Date.now();
        S.feeds = [{ id: 'ytr', url: 'https://www.youtube.com/feeds/videos.xml?channel_id=UC3333333333333333333333', title: 'YTR', siteUrl: 'https://www.youtube.com/channel/UC3333333333333333333333', folder: '', error: '' }];
        buildFeedMap(); S.articles.clear(); invalidatePairs();
        S.articles.set('ytr:1', { id: 'ytr:1', feedId: 'ytr', title: 'Video One', link: 'https://www.youtube.com/watch?v=reuseVid001', date: now, video: 'reuseVid001', dur: 300, html: '', text: '', words: 0, read: false, done: false, pos: 0, added: now, lastSeen: now });
        S.articles.set('ytr:2', { id: 'ytr:2', feedId: 'ytr', title: 'Video Two', link: 'https://www.youtube.com/watch?v=reuseVid002', date: now - 1000, video: 'reuseVid002', dur: 300, html: '', text: '', words: 0, read: false, done: false, pos: 0, added: now, lastSeen: now });
        invalidatePairs();
        setView({ type: 'all' }); setMode('video');
        selectArticle('ytr:1');
        // Wait for iframe ready postMessage
        for (let i = 0; i < 40; i++) {
          const el = $('#rbody .post > .player iframe[data-ytw]');
          if (el?.dataset.ready === '1') break;
          await new Promise(r => setTimeout(r, 50));
        }
        const iframe1 = $('#rbody .post > .player iframe[data-ytw]');
        const src1 = iframe1?.src || '';
        const ready1 = iframe1?.dataset.ready;
        // Countdown start + cancel check
        ytStartCountdown(S.articles.get('ytr:2'), 'ytr:1');
        const cdBar = $('.vnext-bar')?.textContent?.replace(/\s+/g, ' ').trim() || '';
        ytCancelCountdown();
        const cdGone = !$('.vnext-bar');
        // Live iframe reuse on ytAdvance
        ytAdvance(true, S.articles.get('ytr:2'));
        await new Promise(r => setTimeout(r, 150));
        const iframe2 = $('#rbody .post > .player iframe[data-ytw]');
        const sameNode = !!iframe1 && iframe1 === iframe2;
        const timerCleared = YTW.reuseTimer === 0;
        const readyAfterLoaded = iframe2?.dataset.ready === '1';
        await new Promise(r => setTimeout(r, 1600));
        const srcAfter1600 = iframe2?.src || '';
        return { ready1, cdBar, cdGone, sameNode, timerCleared, readyAfterLoaded, srcUnchanged: src1 === srcAfter1600, sel: S.selectedId, ytw: iframe2?.dataset.ytw };
      });
      check('video: 5s countdown shows and cancels cleanly', /Up next in 5s/.test(r.cdBar) && r.cdGone, JSON.stringify({ cdBar: r.cdBar, cdGone: r.cdGone }));
      check('video: ytAdvance reuses live iframe & {type:loaded} clears 1500ms fallback timer',
        r.ready1 === '1' && r.sameNode && r.timerCleared && r.readyAfterLoaded && r.srcUnchanged && r.sel === 'ytr:2' && r.ytw === 'reuseVid002',
        JSON.stringify(r));
      check('no page errors (area 5b: yt reuse loaded)', errors.length === 0, errors.join(' | '));
      await ctx.close();
    }

    // Case B: loaded never arrives -> 1500ms fallback rewrites iframe.src to next video
    {
      const { ctx, page, errors } = await openYtMode('noload');
      const r = await page.evaluate(async () => {
        const now = Date.now();
        S.feeds = [{ id: 'ytf', url: 'https://www.youtube.com/feeds/videos.xml?channel_id=UC4444444444444444444444', title: 'YTF', siteUrl: 'https://www.youtube.com/channel/UC4444444444444444444444', folder: '', error: '' }];
        buildFeedMap(); S.articles.clear(); invalidatePairs();
        S.articles.set('ytf:1', { id: 'ytf:1', feedId: 'ytf', title: 'Video One', link: 'https://www.youtube.com/watch?v=fbVid000001', date: now, video: 'fbVid000001', dur: 300, html: '', text: '', words: 0, read: false, done: false, pos: 0, added: now, lastSeen: now });
        S.articles.set('ytf:2', { id: 'ytf:2', feedId: 'ytf', title: 'Video Two', link: 'https://www.youtube.com/watch?v=fbVid000002', date: now - 1000, video: 'fbVid000002', dur: 300, html: '', text: '', words: 0, read: false, done: false, pos: 0, added: now, lastSeen: now });
        invalidatePairs();
        setView({ type: 'all' }); setMode('video');
        selectArticle('ytf:1');
        for (let i = 0; i < 40; i++) {
          const el = $('#rbody .post > .player iframe[data-ytw]');
          if (el?.dataset.ready === '1') break;
          await new Promise(r => setTimeout(r, 50));
        }
        const iframe1 = $('#rbody .post > .player iframe[data-ytw]');
        ytAdvance(true, S.articles.get('ytf:2'));
        await new Promise(r => setTimeout(r, 150));
        const timerArmed = YTW.reuseTimer !== 0;
        const srcImmediate = iframe1?.src || '';
        await new Promise(r => setTimeout(r, 1650));
        const srcAfterFallback = iframe1?.src || '';
        return { timerArmed, srcImmediate, srcAfterFallback };
      });
      check('video: when loaded never arrives, 1500ms fallback updates iframe.src to next video',
        r.timerArmed && /fbVid000001/.test(r.srcImmediate) && /fbVid000002/.test(r.srcAfterFallback) && /autoplay=1/.test(r.srcAfterFallback),
        JSON.stringify(r));
      check('no page errors (area 5b: yt fallback)', errors.length === 0, errors.join(' | '));
      await ctx.close();
    }
  }

  await browser.close();
} catch (e) { console.error(e); failed++; }
finally { server.kill(); }
console.log(failed ? `${failed} check(s) failed` : 'all checks passed');
process.exit(failed ? 1 : 0);
