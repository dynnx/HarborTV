/* Subling — background: routes messages from pages, popup and settings. */
if (typeof importScripts === 'function' && typeof window === 'undefined') {
  importScripts('../shared/langs.js', '../shared/settings.js', '../shared/srs.js', '../shared/transcripts.js', 'net.js', 'pinyin-data.js', 'pinyin.js', 'slang-data.js', 'slang.js', 'translate.js', 'dict.js', 'anki.js', 'cards.js', 'sync.js', 'home.js');
}

(function (g) {
  const SL = g.SL;
  const api = SL.api;

  // ---------- words (serialized so tabs never overwrite each other) ----------
  let chain = Promise.resolve();
  function serial(fn) {
    const p = chain.then(fn, fn);
    chain = p.catch(() => {});
    return p;
  }

  // w:<lang> = { word: status }; wt:<lang> = { word: ms of last change }, removals keep their time
  // (sync needs it to know which device changed a word last; see docs/SYNC.md). Both are written
  // in one set() so listeners can tell these writes from direct ones.
  // onMoved(n) is told how many words moved to `status` (the home base counts them per day).
  // explicit: the words (or true for all of them) whose change time is recorded even when the
  // status stays the same: a word set to New by hand that had no status of its own, to keep it out
  // of its word family's status.
  const KNOWN_IVL = 21; // days: a card this far out is mature (as Anki counts it)
  // Word maps are keyed by words: "constructor" or "toString" must find only their own entry.
  const own = (o, k) => SL.own(o, k);
  const hasOwn = (o, k) => SL.hasOwn(o, k);
  /** A mature card's word becomes Known, when it is New or Learning: { was, time } (its status and
   *  change time before, for Undo), else null. In the words' queue, so no change in between is lost. */
  function promoteKnown(lang, k) {
    return serial(async () => {
      const key = 'w:' + lang;
      const tkey = 'wt:' + lang;
      const got = await api.storage.local.get([key, tkey]);
      const cur = got[key] || {};
      const times = got[tkey] || {};
      const was = own(cur, k) || 0;
      if (was !== 0 && was !== 1) return null;
      const time = hasOwn(times, k) ? times[k] : null;
      cur[k] = 2;
      times[k] = Date.now();
      await api.storage.local.set({ [key]: cur, [tkey]: times });
      return { was, time };
    });
  }
  /** Undo: a word's status and change time exactly as they were (time null: none, so it follows
   *  its word family again). */
  function restoreWord(lang, k, status, time) {
    return serial(async () => {
      const key = 'w:' + lang;
      const tkey = 'wt:' + lang;
      const got = await api.storage.local.get([key, tkey]);
      const cur = got[key] || {};
      const times = got[tkey] || {};
      if (status) cur[k] = status;
      else delete cur[k];
      if (time == null) delete times[k];
      else times[k] = time;
      await api.storage.local.set({ [key]: cur, [tkey]: times });
    });
  }
  function setWords(lang, words, status, onMoved, explicit) {
    return serial(async () => {
      const l = SL.normLang(lang);
      const key = 'w:' + l;
      const tkey = 'wt:' + l;
      const got = await api.storage.local.get([key, tkey]);
      const cur = got[key] || {};
      const times = got[tkey] || {};
      const now = Date.now();
      let changed = false;
      let moved = 0;
      const ex = Array.isArray(explicit) ? new Set(explicit.map((w) => SL.normWord(w, lang))) : null;
      for (const w of words) {
        const k = SL.normWord(w, lang);
        if (!k || k === '__proto__') continue;
        const was = own(cur, k) || 0;
        if (!status) delete cur[k];
        else cur[k] = status;
        if (was !== (status || 0)) {
          times[k] = now;
          changed = true;
          moved++;
        } else if ((ex ? ex.has(k) : explicit === true) && !status && !hasOwn(times, k)) {
          times[k] = now;
          changed = true;
        }
      }
      if (changed) await api.storage.local.set({ [key]: cur, [tkey]: times });
      if (onMoved) onMoved(moved);
      return Object.keys(cur).length;
    });
  }
  SL.wordsSerial = serial;

  // ---------- word level ----------
  // The Words page's graph: the frequency list in the bands of SL.WORD_LEVELS, and how many words
  // of each you marked known or learning. Choosing a level marks nothing (SL.levelWords).
  async function levelBands(lang) {
    const L = SL.WORD_LEVELS;
    const top = await SL.dict.topWords(lang, L[L.length - 1]);
    const cur = (await api.storage.local.get('w:' + lang))['w:' + lang] || {};
    const bands = [];
    for (let i = 1; i < L.length && top.length > L[i - 1]; i++) {
      const slice = top.slice(L[i - 1], L[i]);
      let known = 0;
      let learning = 0;
      for (const w of slice) {
        if (own(cur, w) === 2) known++;
        else if (own(cur, w) === 1) learning++;
      }
      bands.push({ level: i, from: L[i - 1] + 1, to: L[i - 1] + slice.length, total: slice.length, known, learning });
    }
    return { lang, bands };
  }

  function addHistory(entry) {
    return serial(async () => {
      const h = (await api.storage.local.get('history')).history || [];
      const k = SL.normWord(entry.word, entry.lang);
      const next = [Object.assign({ at: Date.now() }, entry)].concat(h.filter((x) => !(SL.normWord(x.word, x.lang) === k && x.lang === entry.lang)));
      await api.storage.local.set({ history: next.slice(0, 500) });
    });
  }

  // ---------- bookmarks (saved subtitle lines; synced, see docs/SYNC.md) ----------
  // storage.local.bookmarks = { [id]: bookmark }, removals kept as tombstones { id, ts, deleted }
  // for 30 days so sync can carry them to other devices. Written only here, through serial().
  const BOOKMARKS_MAX = 5000; // live ones; the oldest beyond this become tombstones
  const BOOKMARK_THUMB_MAX = 48000; // local thumbnail data URL limit (the gist keeps ≤ SL.sync.THUMB_MAX)
  const KEEP_TOMBSTONES = 30 * 24 * 3600 * 1000;
  const JUMP_TTL = 2 * 60 * 1000;

  async function readBookmarks() {
    return (await api.storage.local.get('bookmarks')).bookmarks || {};
  }

  function liveSorted(all, key) {
    return Object.values(all)
      .filter((b) => b && !b.deleted && (!key || b.key === key))
      .sort((a, b) => b.ts - a.ts || (a.id < b.id ? -1 : 1));
  }

  /** Drop old tombstones and turn the oldest live bookmarks beyond the cap into tombstones. */
  function tidyBookmarks(all, now) {
    for (const [id, b] of Object.entries(all)) if (!b || (b.deleted && b.ts < now - KEEP_TOMBSTONES)) delete all[id];
    const live = liveSorted(all);
    for (const b of live.slice(BOOKMARKS_MAX)) all[b.id] = { id: b.id, ts: now, deleted: true };
    return all;
  }

  function addBookmark(input) {
    return serial(async () => {
      input = input || {};
      const url = String(input.url || '');
      if (!/^https?:\/\//i.test(url)) throw new Error('Only pages on the web can be bookmarked.');
      const time = Number(input.time);
      if (!isFinite(time) || time < 0) throw new Error('Bookmark needs a time in the video.');
      const key = SL.videoKey(url);
      const id = SL.hash(key + '|' + Math.round(time * 10));
      const all = await readBookmarks();
      const now = Date.now();
      const cur = all[id];
      const fresh = SL.sync.cleanBookmark(Object.assign({}, input, { id, ts: now, key, url, time, lang: input.lang ? SL.normLang(input.lang) : '' }), BOOKMARK_THUMB_MAX);
      if (!fresh) throw new Error('Could not save this bookmark.');
      if (cur && !cur.deleted) {
        // Same line again: keep it, only filling in what it was missing (thumbnail, translation).
        const fill = {};
        for (const k of ['thumb', 'translation', 'title', 'text']) if (!cur[k] && fresh[k]) fill[k] = fresh[k];
        if (!Object.keys(fill).length) return cur;
        all[id] = Object.assign({}, cur, fill, { ts: Math.max(now, cur.ts + 1) });
      } else {
        // A removed one comes back newer than its tombstone, so the removal doesn't win in sync.
        if (cur) fresh.ts = Math.max(now, cur.ts + 1);
        all[id] = fresh;
      }
      tidyBookmarks(all, now);
      await api.storage.local.set({ bookmarks: all });
      broadcastBookmarks([key]);
      return all[id];
    });
  }

  function removeBookmark(id) {
    return serial(async () => {
      const all = await readBookmarks();
      const cur = Object.prototype.hasOwnProperty.call(all, id) ? all[id] : null;
      if (!cur || cur.deleted) return true;
      const now = Date.now();
      all[id] = { id, ts: Math.max(now, cur.ts + 1), deleted: true };
      tidyBookmarks(all, now);
      await api.storage.local.set({ bookmarks: all });
      broadcastBookmarks([cur.key]);
      return true;
    });
  }

  /** Tell open players (tabs) and extension pages that a video's bookmarks changed. */
  async function broadcastBookmarks(keys) {
    const list = [...new Set((keys || []).filter(Boolean))];
    const msgs = list.length && list.length <= 20 ? list.map((key) => ({ type: 'bookmarks.changed', key })) : [{ type: 'bookmarks.changed', key: null }];
    try {
      const tabs = await api.tabs.query({});
      for (const t of tabs) {
        if (t.id == null || !/^https?:/i.test(t.url || '')) continue;
        const k = SL.videoKey(t.url);
        for (const m of msgs) if (!m.key || m.key === k) Promise.resolve(api.tabs.sendMessage(t.id, m)).catch(() => {});
      }
    } catch {}
    for (const m of msgs) Promise.resolve(api.runtime.sendMessage(m)).catch(() => {});
  }

  // Pending jumps: a bookmark opened in a new tab seeks there once the player is ready.
  // Kept in memory and in storage.session, so a service-worker restart in between doesn't lose it.
  const jumps = new Map(); // videoKey -> { time, at }
  const session = () => (api.storage && api.storage.session) || null;

  async function rememberJump(key, time) {
    const j = { time, at: Date.now() };
    jumps.set(key, j);
    const s = session();
    if (!s) return;
    try {
      const cur = (await s.get('pendingJumps')).pendingJumps || {};
      for (const [k, v] of Object.entries(cur)) if (!v || Date.now() - v.at > JUMP_TTL) delete cur[k];
      cur[key] = j;
      await s.set({ pendingJumps: cur });
    } catch {}
  }

  async function takeJump(url) {
    const key = SL.videoKey(String(url || ''));
    let j = jumps.get(key) || null;
    jumps.delete(key);
    const s = session();
    if (s) {
      try {
        const cur = (await s.get('pendingJumps')).pendingJumps || {};
        if (!j && cur[key]) j = cur[key];
        if (key in cur) {
          delete cur[key];
          await s.set({ pendingJumps: cur });
        }
      } catch {}
    }
    if (!j || Date.now() - j.at > JUMP_TTL) return null;
    return { time: j.time };
  }

  function bookmarkUrl(b) {
    if (!String(b.key || '').startsWith('yt:')) return b.url;
    try {
      const u = new URL(b.url);
      u.searchParams.set('t', Math.floor(b.time) + 's');
      return u.href;
    } catch {
      return b.url;
    }
  }

  async function openBookmark(id) {
    const all = await readBookmarks();
    const b = Object.prototype.hasOwnProperty.call(all, id) ? all[id] : null;
    if (!b || b.deleted || !b.url) throw new Error('This bookmark was removed.');
    return openVideoAt(b);
  }

  /** Show a video at a time: the tab already on it seeks, else a new tab opens and seeks once its
   *  player is ready (pending jump). b = { url, key?, time } — a bookmark or a recent entry. */
  async function openVideoAt(b) {
    // The address comes from synced or restored data: only a web page is opened.
    if (!/^https?:\/\//i.test(String(b.url || ''))) throw new Error('This video has no web address to go back to.');
    const key = b.key || SL.videoKey(b.url);
    const tabs = await api.tabs.query({});
    // Prefer the tab already showing the video in the current window, then any.
    const same = tabs.filter((t) => t.id != null && /^https?:/i.test(t.url || '') && SL.videoKey(t.url) === key);
    same.sort((x, y) => (y.active ? 1 : 0) - (x.active ? 1 : 0) || (y.lastAccessed || 0) - (x.lastAccessed || 0));
    const tab = same[0];
    if (tab) {
      await api.tabs.update(tab.id, { active: true });
      if (api.windows && api.windows.update && tab.windowId != null) {
        try {
          await api.windows.update(tab.windowId, { focused: true }); // not on iOS Safari
        } catch {}
      }
      let res = null;
      try {
        res = await api.tabs.sendMessage(tab.id, { type: 'seek', time: b.time });
      } catch {}
      if (res && res.ok) return { tabId: tab.id, reused: true };
      // No player in that tab yet (still loading, or opened before the extension): seek when there is.
      await rememberJump(key, b.time);
      return { tabId: tab.id, reused: true, pending: true };
    }
    await rememberJump(key, b.time);
    const t = await api.tabs.create({ url: bookmarkUrl(b), active: true });
    return { tabId: t && t.id, reused: false, pending: true };
  }

  // ---------- YouTube clips on the Cards page ----------
  // YouTube's player refuses to play without an http(s) referrer (error 153), and extension pages
  // send none. As YouTube asks of apps, name the app instead: only for embeds that Subling's own
  // pages open (initiator = this extension). Session rules: set again whenever the worker starts.
  const CLIP_RULE = 7101;
  async function clipReferrer() {
    const dnr = api.declarativeNetRequest;
    if (!dnr || !dnr.updateSessionRules || !api.runtime.id) return;
    try {
      await dnr.updateSessionRules({
        removeRuleIds: [CLIP_RULE],
        addRules: [
          {
            id: CLIP_RULE,
            priority: 1,
            action: { type: 'modifyHeaders', requestHeaders: [{ header: 'referer', operation: 'set', value: 'https://io.github.dynnx.subling/' }] },
            condition: { requestDomains: ['youtube-nocookie.com'], resourceTypes: ['sub_frame'], initiatorDomains: [api.runtime.id] },
          },
        ],
      });
    } catch {}
  }
  clipReferrer();

  // ---------- image and audio capture permission (Chrome) ----------
  // Chrome lets an extension record a tab (chrome.tabCapture) only after the user invoked it on that
  // tab: the toolbar button, or one of its keyboard commands. The grant lasts until the tab goes to
  // another site or closes. captureTabs in storage.session remembers tabs where it was confirmed.
  const captureSupported = () => !!(api.tabCapture && api.tabCapture.getMediaStreamId && api.offscreen);
  const CAPTURE_HINT = 'Press Alt+R (⌥R on a Mac), or click the Subling button and turn on “Allow capture”, to let Subling record this tab.';

  function streamIdFor(tabId) {
    return new Promise((resolve, reject) => {
      try {
        api.tabCapture.getMediaStreamId({ targetTabId: tabId }, (id) => {
          const err = api.runtime.lastError;
          if (!err && id) resolve(id);
          else reject(new Error((err && err.message) || 'Could not capture this tab.'));
        });
      } catch (e) {
        reject(e);
      }
    });
  }

  const notInvoked = (msg) => /not been invoked|activeTab|invoke|permission/i.test(String(msg || ''));
  // The tab is being recorded right now (a line's audio): Chrome refuses a second stream id, but the
  // grant is clearly there.
  const busyStream = (msg) => /active stream/i.test(String(msg || ''));

  async function captureTabs() {
    const s = session();
    if (!s) return { tabs: {}, origins: {} };
    try {
      const got = await s.get(['captureTabs', 'captureOrigins']);
      return { tabs: got.captureTabs || {}, origins: got.captureOrigins || {} };
    } catch {
      return { tabs: {}, origins: {} };
    }
  }

  let captureChain = Promise.resolve();
  function markCapture(tabId, url) {
    const p = captureChain.then(async () => {
      const s = session();
      if (!s) return;
      const { tabs, origins } = await captureTabs();
      if (url === false) {
        if (!(tabId in tabs) && !(tabId in origins)) return;
        delete tabs[tabId];
        delete origins[tabId];
      } else {
        tabs[tabId] = true;
        let origin = '';
        try {
          origin = new URL(url || '').origin;
        } catch {}
        origins[tabId] = origin;
      }
      await s.set({ captureTabs: tabs, captureOrigins: origins });
    });
    captureChain = p.catch(() => {});
    return p;
  }

  async function allowCapture(tabId) {
    if (!captureSupported()) return { ok: false, supported: false, error: 'Recording a tab is not available in this browser.' };
    tabId = Number(tabId);
    if (!isFinite(tabId)) return { ok: false, supported: true, error: 'No tab to allow.' };
    let tab = null;
    try {
      tab = await api.tabs.get(tabId);
    } catch {
      return { ok: false, supported: true, error: 'That tab is gone.' };
    }
    if (!/^https?:/i.test(tab.url || '')) return { ok: false, supported: true, error: 'Subling can only record web pages.' };
    try {
      await streamIdFor(tabId); // unused id; it expires by itself
    } catch (e) {
      const msg = String((e && e.message) || e);
      if (!busyStream(msg)) {
        // Only a missing invocation means the grant is gone; other errors leave the mark alone.
        if (notInvoked(msg)) await markCapture(tabId, false).catch(() => {});
        return { ok: false, supported: true, error: notInvoked(msg) ? 'Chrome needs you to click the Subling button or press Alt+R (⌥R on a Mac) on this tab first.' : msg };
      }
    }
    await markCapture(tabId, tab.url);
    return { ok: true, supported: true };
  }

  async function captureStatus(tabId) {
    if (!captureSupported()) return { supported: false, allowed: false };
    const { tabs } = await captureTabs();
    return { supported: true, allowed: !!tabs[Number(tabId)] };
  }

  if (api.tabs && api.tabs.onUpdated) {
    api.tabs.onUpdated.addListener((tabId, info) => {
      if (!info || !info.url || !captureSupported()) return;
      captureTabs().then(({ tabs, origins }) => {
        if (!tabs[tabId]) return;
        let origin = '';
        try {
          origin = new URL(info.url).origin;
        } catch {}
        if (origin !== origins[tabId]) return markCapture(tabId, false);
      }).catch(() => {});
    });
  }
  if (api.tabs && api.tabs.onRemoved) {
    api.tabs.onRemoved.addListener((tabId) => {
      markCapture(tabId, false).catch(() => {});
    });
  }

  async function toast(tabId, text, kind) {
    await Promise.resolve(api.tabs.sendMessage(tabId, { type: 'toast', text, kind })).catch(() => {});
  }

  // ---------- screenshots ----------
  async function capture(sender, rect, vw, maxW) {
    if (!sender.tab) throw new Error('Screenshots only work in a tab.');
    rect = rect || {};
    const dataUrl = await api.tabs.captureVisibleTab(sender.tab.windowId, { format: 'jpeg', quality: 92 });
    const blob = await (await fetch(dataUrl)).blob();
    const bmp = await createImageBitmap(blob);
    const scale = vw ? bmp.width / vw : 1;
    let sx = Math.max(0, Math.round(rect.x * scale));
    let sy = Math.max(0, Math.round(rect.y * scale));
    let sw = Math.min(bmp.width - sx, Math.round(rect.w * scale));
    let sh = Math.min(bmp.height - sy, Math.round(rect.h * scale));
    if (!(sw >= 10 && sh >= 10)) {
      sx = 0;
      sy = 0;
      sw = bmp.width;
      sh = bmp.height;
    }
    const outW = Math.min(maxW || 640, sw);
    const outH = Math.round((sh * outW) / sw);
    const canvas = new OffscreenCanvas(outW, outH);
    const ctx = canvas.getContext('2d');
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(bmp, sx, sy, sw, sh, 0, 0, outW, outH);
    bmp.close();
    const out = await canvas.convertToBlob({ type: 'image/jpeg', quality: 0.85 });
    return SL.net.blobToB64(out);
  }

  // ---------- offscreen document (Chrome): audio playback + tab audio capture ----------
  // Chrome allows one offscreen document and may close it by itself (one kept for audio goes after
  // 30 s of silence), so ask Chrome each time whether it is there, and create it only once at a time.
  const OFFSCREEN = 'offscreen/offscreen.html';
  let creatingOffscreen = null;
  async function hasOffscreen() {
    if (api.runtime.getContexts) {
      const url = api.runtime.getURL(OFFSCREEN);
      return (await api.runtime.getContexts({ contextTypes: ['OFFSCREEN_DOCUMENT'], documentUrls: [url] })).length > 0;
    }
    return api.offscreen.hasDocument ? !!(await api.offscreen.hasDocument()) : false;
  }
  async function ensureOffscreen() {
    if (!api.offscreen) return false;
    if (creatingOffscreen) return creatingOffscreen;
    if (await hasOffscreen()) return true;
    if (!creatingOffscreen) {
      creatingOffscreen = Promise.resolve()
        .then(() =>
          api.offscreen.createDocument({
            url: OFFSCREEN,
            reasons: ['AUDIO_PLAYBACK', 'USER_MEDIA', 'WORKERS'],
            justification: 'Play pronunciation audio, record a subtitle line from the tab for Anki cards, and write subtitles from a video\'s sound.',
          })
        )
        .then(
          () => true,
          (e) => {
            // Made in the meantime (another worker start, or a call that didn't see ours): fine.
            if (/single offscreen document/i.test(String((e && e.message) || e))) return true;
            throw e;
          }
        )
        .finally(() => {
          creatingOffscreen = null;
        });
    }
    return creatingOffscreen;
  }

  // Chrome's own translator lives in a page (offscreen/translate.js); bg/translate.js asks for it here.
  if (api.offscreen)
    SL.deviceCall = async (m) => {
      await ensureOffscreen();
      return api.runtime.sendMessage(Object.assign({}, m, { target: 'translator' }));
    };

  async function playAudio(b64, mime) {
    if (api.offscreen) {
      await ensureOffscreen();
      const res = await api.runtime.sendMessage({ target: 'offscreen', type: 'play', data: b64, mime });
      if (res && res.ok === false) throw new Error(res.error || 'Could not play the audio.');
      return res;
    }
    // Firefox background page can play audio itself.
    const a = new Audio(`data:${mime || 'audio/mpeg'};base64,${b64}`);
    await a.play();
    return { ok: true };
  }

  async function tabAudioStart(tabId) {
    if (!captureSupported()) throw new Error('Recording tab audio is not available in this browser.');
    await ensureOffscreen();
    // Chrome only lets an extension record a tab after the user invoked it there (the toolbar
    // button, Alt+R or another Subling command); in-page keys don't count. Always ask Chrome: a
    // grant from a command works even if it was never remembered in captureTabs.
    let streamId;
    try {
      streamId = await streamIdFor(tabId);
    } catch (e) {
      const msg = String((e && e.message) || e);
      if (notInvoked(msg)) {
        await markCapture(tabId, false).catch(() => {});
        throw new Error(CAPTURE_HINT);
      }
      throw new Error(busyStream(msg) ? 'Subling is already recording this tab.' : msg);
    }
    api.tabs.get(tabId).then((t) => markCapture(tabId, t.url), () => {});
    const res = await api.runtime.sendMessage({ target: 'offscreen', type: 'rec.start', streamId });
    if (!res || !res.ok) throw new Error((res && res.error) || 'Could not start recording.');
    return true;
  }

  async function tabAudioStop() {
    const res = await api.runtime.sendMessage({ target: 'offscreen', type: 'rec.stop' });
    if (!res || !res.ok) throw new Error((res && res.error) || 'Recording failed.');
    return res.data;
  }

  // ---------- fetching subtitle files for pages ----------
  // Cookies are sent only to Netflix's subtitle hosts, which need them; any other
  // page-supplied URL is fetched anonymously so pages can't read cross-origin as the user.
  const CRED_HOSTS = /(^|\.)(nflxvideo\.net|nflxso\.net|netflix\.com)$/i;
  /** This computer or the local network: localhost, 127/8, 10/8, 172.16/12, 192.168/16, 169.254/16,
   *  100.64/10, 0/8, ::1, fc00::/7, fe80::/10, IPv4-mapped IPv6, *.localhost, *.local, *.internal,
   *  and single-label names (router, intranet hosts). `host` is URL.hostname (already canonical:
   *  2130706433 and 0x7f.1 read as 127.0.0.1). */
  function privateHost(host) {
    let h = String(host || '').toLowerCase().replace(/\.$/, '');
    if (!h) return true;
    if (h.startsWith('[')) {
      h = h.slice(1, -1);
      const m4 = /^::ffff:(?:(\d+\.\d+\.\d+\.\d+)|([0-9a-f]{1,4}):([0-9a-f]{1,4}))$/.exec(h);
      if (m4) {
        if (m4[1]) return privateHost(m4[1]);
        const a = parseInt(m4[2], 16);
        const b = parseInt(m4[3], 16);
        return privateHost([a >> 8, a & 255, b >> 8, b & 255].join('.'));
      }
      return h === '::' || h === '::1' || /^f[cd][0-9a-f]{0,2}:/.test(h) || /^fe[89ab][0-9a-f]?:/.test(h);
    }
    const ip = /^(\d+)\.(\d+)\.(\d+)\.(\d+)$/.exec(h);
    if (ip) {
      const [a, b] = [+ip[1], +ip[2]];
      return a === 0 || a === 10 || a === 127 || (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 100 && b >= 64 && b <= 127) || a >= 224;
    }
    return !h.includes('.') || /\.(localhost|local|internal|lan|home|intranet|corp)$/.test(h);
  }
  SL.privateHost = privateHost;

  /** sender: the message's sender. A web page may have its subtitle files fetched from the open
   *  web, but not from this computer or the local network (AnkiConnect, a router's pages…) unless
   *  the page itself is served from there. */
  async function fetchText(url, sender) {
    let u;
    try {
      u = new URL(url);
    } catch {
      throw new Error('Bad URL');
    }
    if (u.protocol !== 'https:' && u.protocol !== 'http:') throw new Error('Only http(s) URLs can be fetched.');
    if (u.username || u.password) throw new Error('Addresses with a user name are not fetched.');
    if (fromWebPage(sender) && privateHost(u.hostname)) {
      let pageHost = '';
      try {
        pageHost = new URL(sender.url || (sender.tab && sender.tab.url) || '').hostname;
      } catch {}
      if (!pageHost || !privateHost(pageHost)) throw new Error('Subling does not fetch local-network addresses for a web page.');
    }
    const credentials = u.protocol === 'https:' && CRED_HOSTS.test(u.hostname) ? 'include' : 'omit';
    // A plain GET: no method, body or headers from the message (this is no proxy for pages).
    const res = await SL.net.fetchT(u.href, { credentials }, 20000);
    if (!res.ok) throw new Error('HTTP ' + res.status);
    return res.text();
  }

  // ---------- extension pages a page may open ('openPage') ----------
  const OPEN_PAGES = ['home/home.html', 'library/library.html', 'cards/cards.html', 'reader/reader.html', 'options/options.html'];
  /** runtime URL for a whitelisted page with an optional #hash, or '' for anything else. */
  function pageUrl(path) {
    const m = /^\/?([a-z]+\/[a-z]+\.html)(#[\w.~:/?=&%-]{0,200})?$/i.exec(String(path || ''));
    if (!m || !OPEN_PAGES.includes(m[1])) return '';
    return api.runtime.getURL(m[1] + (m[2] || ''));
  }
  SL.pageUrl = pageUrl;

  // Google writes long o as ō, which is おう (Tōkyō) or おお (Ōkī 大きい). Words led by these kanji
  // start with おお: spell it "oo" so the page's romaji → kana gives おおきい, not おうきい.
  // (content/kana.js toHiragana(romaji, word) does the same when it has the word.)
  const JA_OO = { 大: 'ō', 多: 'ō', 覆: 'ō', 仰: 'ō', 狼: 'ō', 遠: 'tō', 通: 'tō', 十: 'tō', 氷: 'kō', 凍: 'kō', 郡: 'kō', 頬: 'hō', 滞: 'todokō', 催: 'moyō' };
  function jaOo(romaji, word) {
    const head = JA_OO[String(word || '').charAt(0)];
    if (!head || !String(romaji).toLowerCase().startsWith(head)) return romaji;
    const lead = romaji.slice(0, head.length - 1);
    return lead + (romaji.charAt(head.length - 1) === 'Ō' ? 'Oo' : 'oo') + romaji.slice(head.length);
  }
  SL.jaOo = jaOo;

  // ---------- message router ----------
  let seenChain = Promise.resolve();
  const handlers = {
    async translate(m) {
      // Lines made from the sound: a sentence's lines so far, a part back for each (bg/translate.js).
      if (Array.isArray(m.lines)) return SL.translateLive(m);
      return SL.translate(m.text, m.sl, m.tl, { translit: m.translit });
    },
    async translateBatch(m) {
      return SL.translateBatch(m.lines || [], m.sl, m.tl);
    },
    /** Is Chrome's own translator there for these languages? { ready, sl, tl }: as Chrome spells them.
     *  got: its pack was just downloaded, from a click. */
    async pack(m) {
      if (m.got) await SL.chromeGotPack(m.sl, m.tl);
      const ready = await SL.deviceTranslate(['ok'], m.sl, m.tl, true).then(() => true, () => false);
      return { ready, sl: SL.chromeCode(m.sl), tl: SL.chromeCode(m.tl, true) };
    },
    /** What a slang or gaming word means: { word, gloss, plain?, note?, register? } | null. line: the line it is in. */
    async slang(m) {
      const S = await SL.getSettings();
      if (S.slang === false) return null;
      const r = SL.slang(String(m.word || '').slice(0, 80), m.lang, String(m.line || '').slice(0, 400));
      // The lists explain in English.
      if (r && !SL.sameLang(S.nativeLang, 'en')) r.gloss = (await SL.translate(r.gloss, 'en', S.nativeLang).catch(() => r)).text || r.gloss;
      return r;
    },
    async readings(m) {
      // Light mode: no readings at all (the content script skips them too).
      if ((await SL.getSettings()).renderMode === 'light') return [];
      const words = (m.words || []).slice(0, 40);
      // Chinese: from our own table (pinyin.js), at once; only what it lacks is asked for.
      const zh = /^zh-/.test(SL.normLang(m.lang)) && SL.pinyin;
      const out = words.map((w) => (zh ? SL.pinyin(w, true) : ''));
      if (out.every(Boolean)) return out;
      for (let i = 0; i < words.length; i += 4) {
        await Promise.all(
          words.slice(i, i + 4).map(async (w, j) => {
            if (out[i + j]) return;
            try {
              const r = (await SL.translate(w, m.lang, 'en', { translit: true, provider: 'google' })).translit || '';
              out[i + j] = SL.normLang(m.lang) === 'ja' ? jaOo(r, w) : r;
            } catch {}
          })
        );
      }
      return out;
    },
    async 'lookup.google'(m) {
      return SL.dict.googleWord(m.word, m.sl, m.tl);
    },
    async 'lookup.wiktionary'(m) {
      return SL.dict.wiktionary(m.word, m.lang);
    },
    async 'lookup.jisho'(m) {
      return SL.dict.jisho(m.word);
    },
    async 'examples.tatoeba'(m) {
      return SL.dict.tatoeba(m.word, m.lang, m.native);
    },
    async 'tts.play'(m) {
      const b64 = await SL.dict.ttsAudio(m.text, m.lang);
      await playAudio(b64, 'audio/mpeg');
      return true;
    },
    // Native speakers' recordings of a word (Wiktionary / Commons), and playing one.
    async 'lookup.audio'(m) {
      return SL.dict.nativeAudio(m.word, m.lang);
    },
    async 'audio.native'(m) {
      const a = await SL.dict.nativeAudioData(m.file);
      await playAudio(a.data, a.mime);
      return true;
    },
    async 'audio.play'(m) {
      await playAudio(m.data, m.mime);
      return true;
    },
    async fetchText(m, sender) {
      return fetchText(m.url, sender);
    },
    async 'words.set'(m) {
      let moved = 0;
      const n = await setWords(m.lang, m.words || [m.word], m.status, (k) => (moved = k), Array.isArray(m.explicit) ? m.explicit : !!m.explicit);
      // Counted for the home base: words moved to learning (1) or known (2) today.
      if (moved && (m.status === 1 || m.status === 2) && SL.home) {
        await SL.home.addActivity(m.lang, { [m.status === 2 ? 'known' : 'learning']: moved }).catch(() => {});
      }
      return n;
    },
    // Undo of a word a card marked Known: back as it was, and the day's count with it.
    async 'words.restore'(m) {
      const l = SL.normLang(m.lang);
      const k = SL.normWord(m.word, l);
      if (!l || !k) return false;
      await restoreWord(l, k, +m.status || 0, m.time == null ? null : +m.time);
      if (m.undoKnown && SL.home && SL.home.takeActivity) await SL.home.takeActivity(l, { known: 1 }).catch(() => {});
      return true;
    },
    // Word families: "form\tbase" lines for the language ('' without a list), for SL.familyResolver.
    async 'words.families'(m) {
      return { pairs: await SL.dict.families(m.lang) };
    },
    // "I already know the n most common words": marks them known, leaving every word that already
    // has a status (or was set back to New) alone. The words it marked can be undone once.
    async 'words.knowTop'(m) {
      const lang = SL.normLang(m.lang);
      const n = Math.max(0, Math.min(20000, Math.round(+m.n || 0)));
      // m.words: more words to mark known with these (the ones ticked in the level check)
      const extra = (Array.isArray(m.words) ? m.words : []).map((w) => SL.normWord(String(w || ''), lang)).filter(Boolean).slice(0, 500);
      if (!lang || (!n && !extra.length)) throw new Error('Choose how many words.');
      const top0 = n ? await SL.dict.topWords(lang, n) : [];
      if (n && !top0.length) throw new Error(`There is no word frequency list for ${SL.langName(lang)} (or it could not be downloaded).`);
      const top = [...new Set(top0.concat(extra))];
      const got = await api.storage.local.get(['w:' + lang, 'wt:' + lang, 'knowTopUndone']);
      const cur = got['w:' + lang] || {};
      const times = got['wt:' + lang] || {};
      // A word with a change time but no status was set back to New by hand: leave it New. Words
      // this step marked and then undid count as untouched.
      const undone = new Set(((got.knowTopUndone || {})[lang]) || []);
      const fresh = top.filter((w) => !hasOwn(cur, w) && (!hasOwn(times, w) || undone.has(w)));
      if (fresh.length) {
        await setWords(lang, fresh, 2);
        await api.storage.local.set({ knowTopUndo: { lang, words: fresh, at: Date.now() } });
      }
      return { added: fresh.length, checked: top.length };
    },
    // The word level: the graph's bands, and the most common words a level counts as known.
    async 'words.levelBands'(m) {
      const lang = SL.normLang(m.lang);
      const r = await levelBands(lang);
      // Words the old level check (or "the n most common") marked known, still undoable once.
      const u = (await api.storage.local.get('knowTopUndo')).knowTopUndo;
      r.undo = u && u.lang === lang && Array.isArray(u.words) ? u.words.length : 0;
      return r;
    },
    async 'words.top'(m) {
      const lang = SL.normLang(m.lang);
      const n = Math.max(0, Math.min(SL.WORD_LEVELS[SL.WORD_LEVELS.length - 1], Math.round(+m.n || 0)));
      return { words: n ? await SL.dict.topWords(lang, n) : [] };
    },
    async 'words.knowTop.undo'(m) {
      const u = (await api.storage.local.get('knowTopUndo')).knowTopUndo;
      if (!u || (m.lang && SL.normLang(m.lang) !== u.lang)) return { removed: 0 };
      // Only words still known from that step: anything changed since stays as it is.
      const cur = (await api.storage.local.get('w:' + u.lang))['w:' + u.lang] || {};
      const back = u.words.filter((w) => own(cur, w) === 2);
      if (back.length) await setWords(u.lang, back, 0);
      const undone = (await api.storage.local.get('knowTopUndone')).knowTopUndone || {};
      undone[u.lang] = [...new Set((undone[u.lang] || []).concat(back))].slice(-10000);
      await api.storage.local.set({ knowTopUndone: undone });
      await api.storage.local.remove('knowTopUndo');
      return { removed: back.length };
    },
    async 'history.add'(m) {
      await addHistory(m.entry);
      if (SL.home && m.entry) await SL.home.addActivity(m.entry.lang, { lookups: 1 }).catch(() => {});
      return true;
    },
    // The text of streams (shared/transcripts.js): pages add to it, only Subling's own pages remove.
    'transcript.save': (m) => SL.Transcripts.save(m),
    'transcript.last': (m) => SL.Transcripts.last(String(m.key || ''), SL.normLang(m.lang), m.live),
    'transcript.remove': (m) => SL.Transcripts.remove(m.id ? String(m.id) : ''),
    async capture(m, sender) {
      return capture(sender, m.rect, m.vw, m.maxW);
    },
    async 'tabAudio.start'(m, sender) {
      if (!sender.tab) throw new Error('Audio recording only works in a tab.');
      return tabAudioStart(sender.tab.id);
    },
    async 'tabAudio.stop'() {
      return tabAudioStop();
    },
    async 'anki.connect'() {
      return SL.anki.connect();
    },
    async 'anki.call'(m) {
      const allowed = ['deckNames', 'modelNames', 'modelFieldNames', 'version', 'guiBrowse', 'findNotes'];
      if (!allowed.includes(m.action)) throw new Error('Not allowed: ' + m.action);
      return SL.anki.call(m.action, m.params || {});
    },
    async 'anki.add'(m) {
      const note = m.note || {};
      const s = await SL.getSettings();
      // Subling keeps its own copy of every card (docs/CARDS.md), with Anki or without it.
      let card = null;
      try {
        card = await SL.cards.add(note);
      } catch {}
      let res = null;
      const use = s.ankiUse === false || s.ankiUse === 'off' ? 'off' : s.ankiUse === 'on' || s.ankiUse === true ? 'on' : 'auto';
      if (use !== 'off') {
        // 'auto' on a computer: send to Anki when it answers; never queue for an Anki this browser
        // has never reached (someone without Anki would collect cards for nothing).
        const phone = (await SL.sync.platform()) !== 'desktop';
        const seen = (await api.storage.local.get('ankiSeen')).ankiSeen;
        try {
          res = await SL.anki.add(note, { noQueue: use === 'auto' && !phone && !seen, cardId: card && card.id });
        } catch (e) {
          if (!card) throw e;
          res = { error: String(e.message || e), queueFull: e instanceof SL.anki.AnkiQueueFull || undefined };
        }
        if (res && res.noteId && !seen) api.storage.local.set({ ankiSeen: Date.now() }).catch(() => {});
      }
      updateBadge();
      // A card made (in Subling, sent to Anki, or queued while Anki is closed) counts for today.
      if ((card || (res && (res.noteId || res.queued))) && SL.home) await SL.home.addActivity(note.lang || '', { cards: 1 }).catch(() => {});
      return Object.assign({ cardId: card && card.id, saved: !!card }, res || {}, res && (res.noteId || res.queued) ? {} : { anki: false });
    },
    // ---------- Subling's own cards (docs/CARDS.md; bg/cards.js) ----------
    async 'cards.list'(m) {
      return SL.cards.list({ lang: m.lang });
    },
    async 'cards.get'(m) {
      return SL.cards.get(String(m.id || ''));
    },
    async 'cards.media'(m) {
      return SL.cards.getMedia(String(m.id || ''));
    },
    // The reminder, run now (tests).
    async 'remind.now'() {
      await remind();
      return true;
    },
    async 'cards.queue'(m) {
      // now: counts as they will be at that moment (the iPhone app's daily reminder asks ahead).
      const now = Number.isFinite(+m.now) && +m.now > 0 ? +m.now : undefined;
      return SL.cards.queue({ lang: m.lang, now });
    },
    async 'cards.summary'() {
      return SL.cards.summary();
    },
    async 'cards.grade'(m) {
      const res = await SL.cards.grade(String(m.id || ''), m.grade);
      // Remembered three weeks out: the card's word (still New or Learning) becomes Known, as
      // mature Anki cards do on import. known = { word, lang, was } so the page can undo it.
      try {
        const c = res.card;
        const st = SL.getSettings ? await SL.getSettings().catch(() => ({})) : {};
        if (st.cardsKnown !== false && c.word && c.lang && c.srs.state === 'review' && c.srs.ivl >= KNOWN_IVL && !(res.prev.srs.state === 'review' && res.prev.srs.ivl >= KNOWN_IVL)) {
          const l = SL.normLang(c.lang);
          const k = SL.normWord(c.word, l);
          const before = k ? await promoteKnown(l, k) : null;
          if (before) {
            if (SL.home) await SL.home.addActivity(l, { known: 1 }).catch(() => {});
            res.known = { word: k, lang: l, was: before.was, time: before.time };
          }
        }
      } catch {}
      return res;
    },
    async 'cards.update'(m) {
      const c = await SL.cards.update(String(m.id || ''), m.patch || {});
      // Undo of an answer (undone: the grade it took back): the day's counts go back too.
      const g = +m.undone;
      if (g >= 1 && g <= 4 && SL.home && SL.home.takeActivity) {
        const wasReview = m.patch && m.patch.srs && m.patch.srs.state === 'review';
        await SL.home.takeActivity(c.lang, wasReview ? { reviews: 1, recalled: g > 1 ? 1 : 0, forgot: g === 1 ? 1 : 0 } : { reviews: 1 }).catch(() => {});
      }
      return c;
    },
    // A backup file's cards (options page): merged with the ones here, never replacing them.
    async 'cards.restore'(m) {
      const n = await SL.cards.restore(m.deck && typeof m.deck === 'object' ? m.deck : {});
      updateBadge();
      return n;
    },
    async 'cards.remove'(m) {
      return SL.cards.remove(String(m.id || ''));
    },
    async 'cards.open'(m) {
      const c = await SL.cards.get(String(m.id || ''));
      if (!c || !c.url) throw new Error('This card has no video to go back to.');
      return openVideoAt({ url: c.url, key: c.key, time: Math.max(0, (c.time || 0) - (m.lead == null ? 1 : +m.lead || 0)) });
    },
    async 'cards.sendToAnki'(m) {
      const c = await SL.cards.get(String(m.id || ''));
      if (!c) throw new Error('This card was removed.');
      const media = (await SL.cards.getMedia(c.id)) || {};
      const res = await SL.anki.add({
        word: c.word, reading: c.reading, sentence: c.sentence, sentenceTranslation: c.sentenceTranslation,
        wordTranslation: c.wordTranslation, definition: c.definition, notes: c.notes, lang: c.lang,
        title: c.title, url: c.url, time: c.time, image: media.image || undefined, audio: media.audio || undefined,
      }, { cardId: c.id });
      if (res && res.noteId) api.storage.local.set({ ankiSeen: Date.now() }).catch(() => {});
      updateBadge();
      return res;
    },
    async 'anki.flush'() {
      const res = await SL.anki.flush();
      updateBadge();
      return res;
    },
    async 'anki.queue'() {
      return (await SL.anki.queue()).length;
    },
    async 'anki.exportQueue'() {
      return SL.anki.exportQueueTSV();
    },
    async 'anki.clearQueue'() {
      await SL.anki.clearQueue();
      updateBadge();
      return true;
    },
    async 'anki.importKnown'(m) {
      const res = await SL.anki.importKnown(m);
      // Only ever up: a young Anki card doesn't take a Known word back to Learning, and an import
      // never changes a word you ignore. Known wins over Learning for a word on both lists.
      const l = SL.normLang(m.lang);
      const cur = (await api.storage.local.get('w:' + l))['w:' + l] || {};
      const knownSet = new Set(res.known.map((w) => SL.normWord(w, l)));
      const known = [...knownSet].filter((k) => k && cur[k] !== 2 && cur[k] !== 3);
      const learning = [...new Set(res.learning.map((w) => SL.normWord(w, l)))].filter((k) => k && !cur[k] && !knownSet.has(k));
      if (learning.length) await setWords(l, learning, 1);
      if (known.length) await setWords(l, known, 2);
      return { known: known.length, learning: learning.length, notes: res.notes };
    },
    async 'bookmarks.add'(m) {
      return addBookmark(m.bookmark);
    },
    async 'bookmarks.remove'(m) {
      return removeBookmark(String(m.id || ''));
    },
    async 'bookmarks.list'(m) {
      return liveSorted(await readBookmarks(), m.key || null);
    },
    async 'bookmarks.open'(m) {
      return openBookmark(String(m.id || ''));
    },
    // ---------- home base (docs/HOME.md; bg/home.js) ----------
    // Words met in subtitles, counted per language: storage.local seen:<lang> = { key: [count, spelling, example] }.
    // The example (a line the word was met in) is kept once a word has been met twice, so one-offs cost nothing.
    async 'seen.add'(m) {
      const lang = SL.normLang(m.lang || '');
      if (!lang || !Array.isArray(m.words)) return false;
      const run = seenChain.then(async () => {
        const key = 'seen:' + lang;
        const cur = (await api.storage.local.get(key))[key] || {};
        for (const it of m.words.slice(0, 5000)) {
          if (!Array.isArray(it)) continue;
          const [k, t, n, line] = it;
          if (typeof k !== 'string' || !k || k.length > 60 || k === '__proto__') continue;
          const add = Math.max(1, Math.min(1000, n | 0));
          const sp = typeof t === 'string' && t.length <= 60 ? t : k;
          const e = own(cur, k);
          const ex = typeof line === 'string' ? line.slice(0, 200) : '';
          if (Array.isArray(e)) {
            e[0] = (e[0] | 0) + add;
            if (sp === sp.toLocaleLowerCase()) e[1] = sp;
            if (!e[2] && ex && e[0] >= 2) e[2] = ex;
          } else cur[k] = add >= 2 && ex ? [add, sp, ex] : [add, sp];
        }
        const keys = Object.keys(cur);
        if (keys.length > 30000) {
          keys.sort((a, b) => cur[a][0] - cur[b][0]);
          for (const k of keys.slice(0, keys.length - 25000)) delete cur[k];
        }
        await api.storage.local.set({ [key]: cur });
        return true;
      });
      seenChain = run.catch(() => {});
      return run;
    },
    /** One word's count in your subtitles: { n, spelling, example } or null. */
    async 'seen.get'(m) {
      const lang = SL.normLang(m.lang || '');
      const k = lang && m.word ? SL.normWord(String(m.word), lang) : '';
      if (!k) return null;
      await seenChain;
      const key = 'seen:' + lang;
      const e = own((await api.storage.local.get(key))[key], k);
      return Array.isArray(e) ? { n: e[0] | 0, spelling: e[1] || k, example: e[2] || '' } : null;
    },
    async 'activity.add'(m) {
      return SL.home.addActivity(m.lang, m);
    },
    async 'activity.get'(m) {
      return SL.home.getActivity({ days: m.days, lang: m.lang });
    },
    async 'stats.words'(m) {
      return SL.home.wordStats({ lang: m.lang });
    },
    async 'recent.update'(m) {
      return SL.home.updateRecent(m.entry);
    },
    async 'recent.list'() {
      return SL.home.listRecent();
    },
    async 'recent.remove'(m) {
      return SL.home.removeRecent(String(m.key || ''));
    },
    async 'recent.open'(m) {
      const key = String(m.key || '');
      const r = (await SL.home.readRecent()).find((x) => x && x.key === key);
      if (!r || !r.url) throw new Error('This video is no longer in the list.');
      return openVideoAt(r);
    },
    async 'anki.stats'(m) {
      return SL.home.ankiStats({ lang: m.lang });
    },
    async 'anki.review'(m) {
      return SL.home.ankiReview({ deck: m.deck });
    },
    async 'updates.get'(m) {
      return SL.home.getUpdates({ force: !!m.force });
    },
    async 'jump.take'(m, sender) {
      return takeJump(m.url || (sender.tab && sender.tab.url));
    },
    async 'capture.allow'(m, sender) {
      return allowCapture(m.tabId != null ? m.tabId : sender.tab && sender.tab.id);
    },
    /** Subtitles made from a video's sound (offscreen/ears.js): that page has to be there first. */
    async 'ears.open'() {
      return { ok: await ensureOffscreen() };
    },
    async 'capture.status'(m, sender) {
      // a web page asks about its own tab only
      return captureStatus(m.tabId != null && !fromWebPage(sender) ? m.tabId : sender.tab && sender.tab.id);
    },
    async 'sync.now'() {
      return SL.sync.now({ manual: true });
    },
    async 'sync.status'() {
      return SL.sync.status();
    },
    async 'sync.config.set'(m) {
      return SL.sync.setConfig({ token: m.token });
    },
    async 'sync.disconnect'() {
      return SL.sync.disconnect();
    },
    async 'sync.signin.start'() {
      return SL.sync.signinStart();
    },
    async 'sync.signin.poll'(m) {
      return SL.sync.signinPoll({ id: m.id });
    },
    async 'sync.signin.cancel'(m) {
      return SL.sync.signinCancel({ id: m.id });
    },
    async glosses(m) {
      return SL.glosses(Array.isArray(m.words) ? m.words : [], m.sl, m.tl);
    },
    // A word's other meanings, so the translation under it can be the one that fits the line.
    async glossAlts(m) {
      return SL.dict.glossAlts(Array.isArray(m.words) ? m.words : [], m.sl, m.tl);
    },
    async freq(m) {
      return SL.dict.freq(m.lang, Array.isArray(m.words) ? m.words : m.word ? [m.word] : []);
    },
    async gender(m) {
      const words = Array.isArray(m.words) ? m.words.slice() : [];
      if (typeof m.word === 'string' && m.word && !words.includes(m.word)) words.unshift(m.word);
      return SL.dict.gender(m.lang, words);
    },
    async openPage(m) {
      const url = pageUrl(m.path);
      if (!url) throw new Error('Not a Subling page: ' + String(m.path || '').slice(0, 60));
      const t = await api.tabs.create({ url });
      return { tabId: t && t.id };
    },
    async openOptions(m) {
      const url = api.runtime.getURL('options/options.html' + (m.hash ? '#' + m.hash : ''));
      await api.tabs.create({ url });
      return true;
    },
  };

  // What the content scripts on web pages ask for. A content script runs in the web page's own
  // process, which a hostile page may have taken over, so everything else (sync and its token,
  // Anki beyond the deck list, the card deck, every bookmark, history, settings of the capture
  // permission…) answers only Subling's own pages, the popup and the iPhone app.
  const FROM_WEB_PAGES = new Set([
    'translate', 'translateBatch', 'pack', 'slang', 'readings', 'lookup.google', 'lookup.wiktionary', 'lookup.jisho', 'examples.tatoeba',
    'tts.play', 'lookup.audio', 'audio.native', 'fetchText', 'words.set', 'words.families', 'words.top', 'history.add',
    'capture', 'tabAudio.start', 'tabAudio.stop', 'anki.call', 'anki.add', 'bookmarks.add', 'bookmarks.remove', 'bookmarks.list',
    'seen.add', 'seen.get', 'activity.add', 'activity.get', 'recent.update', 'jump.take', 'glosses', 'glossAlts', 'freq', 'gender',
    'openPage', 'openOptions', 'capture.status', 'ears.open',
    'transcript.save', 'transcript.last',
  ]);
  const ANKI_FROM_WEB_PAGES = ['deckNames'];
  /** A message from a content script on a web page (not one of Subling's own pages). */
  function fromWebPage(sender) {
    if (!sender) return false;
    const url = typeof sender.url === 'string' ? sender.url : '';
    const own = api.runtime.getURL('');
    if (url && own && url.startsWith(own)) return false;
    return !!(url || sender.tab);
  }
  SL.fromWebPage = fromWebPage;

  api.runtime.onMessage.addListener((msg, sender, sendResponse) => {
    if (!msg || msg.target === 'offscreen') return false;
    if (typeof msg.type !== 'string' || !Object.prototype.hasOwnProperty.call(handlers, msg.type)) return false;
    const h = handlers[msg.type];
    if (fromWebPage(sender) && (!FROM_WEB_PAGES.has(msg.type) || (msg.type === 'anki.call' && !ANKI_FROM_WEB_PAGES.includes(msg.action)))) {
      sendResponse({ ok: false, error: 'Not allowed from a web page: ' + msg.type });
      return false;
    }
    Promise.resolve()
      .then(() => h(msg, sender))
      .then((data) => sendResponse({ ok: true, data }))
      .catch((e) => sendResponse({ ok: false, error: String((e && e.message) || e) }));
    return true;
  });

  // ---------- badge: cards waiting for Anki (orange), else cards due for review (blue) ----------
  const plural = (n, one) => `${n} ${one}${n === 1 ? '' : 's'}`;
  async function updateBadge() {
    try {
      const name = (api.runtime.getManifest().action || {}).default_title || 'Subling';
      const n = (await SL.anki.queue()).length;
      if (n) {
        await api.action.setBadgeBackgroundColor({ color: '#ff9f0a' });
        await api.action.setBadgeText({ text: String(n) });
        await api.action.setTitle({ title: `${name} · ${plural(n, 'card')} waiting for Anki` });
        return;
      }
      const s = SL.getSettings ? await SL.getSettings() : {};
      let due = 0;
      if (s.badgeDue !== false && SL.cards) for (const x of Object.values(await SL.cards.summary())) due += +x.due || 0;
      await api.action.setBadgeBackgroundColor({ color: '#0a84ff' });
      await api.action.setBadgeText({ text: due ? (due > 999 ? '999+' : String(due)) : '' });
      await api.action.setTitle({ title: due ? `${name} · ${plural(due, 'card')} to review` : name });
    } catch {}
  }
  // Cards come due as time passes and change as they are studied or synced.
  let badgeT = 0;
  /** The languages picked as the learning language, and when: a stream in one of them is followed
   *  without asking (content/stream.js studies). On this device only. */
  async function noteLang(a, b) {
    const used = Object.assign({}, (await api.storage.local.get('langsUsed')).langsUsed);
    for (const l of [a, b]) if (l) used[SL.normLang(l)] = Date.now();
    await api.storage.local.set({ langsUsed: used });
  }
  api.storage.onChanged.addListener((changes, area) => {
    const ch = area === 'sync' && changes.settings;
    const lang = (o) => (o && o.targetLang) || SL.DEFAULTS.targetLang;
    if (ch && ch.oldValue && lang(ch.oldValue) !== lang(ch.newValue)) noteLang(lang(ch.oldValue), lang(ch.newValue)).catch(() => {});
    const st = area === 'sync' && changes.settings;
    const flip = st && ((st.oldValue || {}).badgeDue !== false) !== ((st.newValue || {}).badgeDue !== false);
    // deck: cards; ankiQueue: cards waiting for Anki (also emptied by a restore or "Clear all data").
    if ((area === 'local' && ('deck' in changes || 'ankiQueue' in changes)) || flip) {
      clearTimeout(badgeT);
      badgeT = setTimeout(updateBadge, 800);
    }
  });

  // ---------- daily card reminder (Cards page → Daily reminder) ----------
  // storage.local remindHour: 0 = off, else the hour (7–22) on this computer. A daily alarm at that
  // hour shows a notification with the cards due, if any, once a day; a click opens Cards. The
  // notifications permission is optional and asked for when the reminder is turned on.
  const REMIND = 'sl-remind';
  async function scheduleRemind() {
    if (!api.alarms) return;
    const h = +(await api.storage.local.get('remindHour')).remindHour || 0;
    const cur = await Promise.resolve(api.alarms.get(REMIND)).catch(() => null);
    if (!(h >= 1 && h <= 23)) {
      if (cur) await Promise.resolve(api.alarms.clear(REMIND)).catch(() => {});
      return;
    }
    // Already set for that hour: keep it. This runs each time the worker starts, and setting it
    // again a few seconds before it is due would move today's reminder to tomorrow. (After a
    // daylight-saving change the daily alarm is an hour off and is set again here.)
    if (cur && cur.periodInMinutes === 1440) {
      const d = new Date(cur.scheduledTime);
      if (d.getHours() === h && d.getMinutes() === 0) return;
    }
    const at = new Date();
    at.setHours(h, 0, 0, 0);
    if (at.getTime() <= Date.now() + 30e3) at.setDate(at.getDate() + 1);
    await api.alarms.create(REMIND, { when: at.getTime(), periodInMinutes: 1440 });
  }
  async function remind() {
    if (!api.notifications || !SL.cards) return;
    const today = SL.srs.studyDay(Date.now());
    const got = await api.storage.local.get(['remindHour', 'remindDay']);
    if (!+got.remindHour || got.remindDay === today) return; // off, or already reminded today
    const s = SL.getSettings ? await SL.getSettings() : {};
    const q = await SL.cards.queue({ lang: s.targetLang });
    const n = q.counts.due;
    if (!n) return;
    await api.storage.local.set({ remindDay: today });
    const lang = SL.langName ? SL.langName(s.targetLang) : '';
    api.notifications.create(REMIND, {
      type: 'basic',
      iconUrl: api.runtime.getURL('icons/icon-128.png'),
      title: 'Time for your cards',
      message: `${n} ${lang ? lang + ' ' : ''}${n === 1 ? 'card is' : 'cards are'} ready to review.`,
    });
  }
  if (api.alarms) {
    scheduleRemind().catch(() => {});
    api.alarms.onAlarm.addListener((a) => {
      if (a.name === REMIND) remind().catch(() => {});
    });
    api.storage.onChanged.addListener((changes, area) => {
      if (area === 'local' && 'remindHour' in changes) scheduleRemind().catch(() => {});
    });
  }
  // The notifications API appears once its optional permission is granted: hook its clicks then too.
  let clicksHooked = false;
  function hookClicks() {
    if (clicksHooked || !api.notifications || !api.notifications.onClicked) return;
    clicksHooked = true;
    api.notifications.onClicked.addListener((id) => {
      if (id !== REMIND) return;
      api.notifications.clear(id);
      api.tabs.create({ url: api.runtime.getURL('cards/cards.html') });
    });
  }
  hookClicks();
  if (api.permissions && api.permissions.onAdded) api.permissions.onAdded.addListener(hookClicks);

  // ---------- context menu, commands, install ----------
  function menus() {
    if (!api.contextMenus) return;
    api.contextMenus.removeAll(() => {
      api.contextMenus.create({ id: 'sl-lookup', title: 'Look up “%s” with Subling', contexts: ['selection'] });
      api.contextMenus.create({ id: 'sl-anki', title: 'Add “%s” as a card', contexts: ['selection'] });
      // Right-click on the toolbar button. Browsers without the 'action' context skip it.
      try {
        api.contextMenus.create({ id: 'sl-home', title: 'Open Subling home', contexts: ['action'] }, () => void api.runtime.lastError);
      } catch {}
    });
  }

  if (api.contextMenus) {
    api.contextMenus.onClicked.addListener((info, tab) => {
      if (info.menuItemId === 'sl-home') {
        Promise.resolve(api.tabs.create({ url: api.runtime.getURL('home/home.html') })).catch(() => {});
        return;
      }
      if (!tab || tab.id == null) return;
      const type = info.menuItemId === 'sl-anki' ? 'ctx.anki' : 'ctx.lookup';
      api.tabs.sendMessage(tab.id, { type, text: info.selectionText }, { frameId: info.frameId || 0 }).catch(() => {});
    });
  }

  if (api.commands) {
    api.commands.onCommand.addListener(async (command, tab) => {
      tab = tab || (await api.tabs.query({ active: true, currentWindow: true }))[0];
      if (!tab) return;
      if (command === 'allow-capture') {
        const r = await allowCapture(tab.id);
        await toast(tab.id, r.ok ? 'Image and audio capture allowed on this tab' : r.error, r.ok ? 'ok' : 'error');
        return;
      }
      // Any Subling command is also an invocation on this tab: confirm and remember the grant.
      if (captureSupported() && /^https?:/i.test(tab.url || '')) allowCapture(tab.id).catch(() => {});
      api.tabs.sendMessage(tab.id, { type: 'command', command }).catch(() => {});
    });
  }

  // After an install, an update or a reload, tabs that were already open still run the old copy
  // (cut off from the extension) or none at all. Add the current content scripts to them, so the
  // new version shows up without reloading the page; the old copy puts itself away (core.js).
  // The page-world script (inject.js) runs once per page: an old one keeps working and is kept.
  async function refreshOpenTabs() {
    if (!api.scripting || !api.scripting.executeScript || !api.tabs.query) return;
    const groups = (api.runtime.getManifest().content_scripts || []).filter((c) => c.js && c.js.length);
    let tabs = [];
    try {
      tabs = await api.tabs.query({ url: ['http://*/*', 'https://*/*'] });
    } catch {
      return;
    }
    for (const tab of tabs) {
      if (tab.discarded || !tab.id || tab.id < 0) continue;
      try {
        // Frames that already run this version (loaded after the update) are left alone: the
        // extension's world is shared, and running the files twice there would double everything.
        const probe = await api.scripting.executeScript({
          target: { tabId: tab.id, allFrames: true },
          func: () => !globalThis.__sublingContent,
          injectImmediately: true,
        });
        const frameIds = probe.filter((r) => r && r.result === true).map((r) => r.frameId);
        if (!frameIds.length) continue;
        for (const c of groups) {
          const ids = c.all_frames ? frameIds : frameIds.filter((f) => f === 0);
          if (!ids.length) continue;
          await api.scripting.executeScript({
            target: { tabId: tab.id, frameIds: ids },
            files: c.js,
            world: c.world === 'MAIN' ? 'MAIN' : 'ISOLATED',
            injectImmediately: true,
          });
        }
      } catch {
        // pages the extension may not touch (the web store, error pages), or a tab that closed
      }
    }
  }

  api.runtime.onInstalled.addListener((d) => {
    menus();
    updateBadge();
    if (d.reason === 'install') api.tabs.create({ url: api.runtime.getURL('options/options.html#welcome') });
    if (d.reason === 'install' || d.reason === 'update') refreshOpenTabs();
  });
  api.runtime.onStartup && api.runtime.onStartup.addListener(() => {
    menus();
    updateBadge();
  });

  // One-time settings migrations (settings.js) run on the first read anywhere; start them now.
  if (SL.migrateSettings) SL.migrateSettings();

  // Sync with the gist: on start, 30 s after a change, every 15 minutes (see bg/sync.js).
  SL.sync.install({ onCards: updateBadge, onBookmarks: broadcastBookmarks });

  // Unpacked installs only (Load unpacked from a folder): reload when a newer build lands in that
  // folder. scripts/build.mjs writes build.json with a new id each build; the id seen when the
  // extension loaded is kept in storage.session, which a reload clears. Store installs never do this.
  if (api.management && api.management.getSelf && api.alarms && api.storage.session) {
    const devCheck = async () => {
      try {
        const self = await api.management.getSelf();
        if (self.installType !== 'development') return false;
        const r = await fetch(api.runtime.getURL('build.json') + '?t=' + Date.now(), { cache: 'no-store' });
        if (!r.ok) return true;
        const { id } = await r.json();
        const { devBuild } = await api.storage.session.get('devBuild');
        if (!devBuild) await api.storage.session.set({ devBuild: id });
        else if (id && id !== devBuild) api.runtime.reload();
        return true;
      } catch (e) {
        return true;
      }
    };
    devCheck().then((dev) => {
      if (!dev) return;
      Promise.resolve(api.alarms.get('sl-dev-reload'))
        .then((a) => a || api.alarms.create('sl-dev-reload', { periodInMinutes: 0.5 }))
        .catch(() => {});
    });
    api.alarms.onAlarm.addListener((a) => {
      if (a.name === 'sl-dev-reload') devCheck();
    });
  }

  // Retry queued Anki cards every few minutes.
  if (api.alarms) {
    // Only create once: re-creating on every service-worker wake restarts the 5-minute period.
    Promise.resolve(api.alarms.get('sl-flush'))
      .then((a) => a || api.alarms.create('sl-flush', { periodInMinutes: 5 }))
      .catch(() => {});
    api.alarms.onAlarm.addListener(async (a) => {
      if (a.name !== 'sl-flush') return;
      if ((await SL.anki.queue()).length) await SL.anki.flush().catch(() => {});
      updateBadge();
    });
  }
})(typeof globalThis !== 'undefined' ? globalThis : self);
