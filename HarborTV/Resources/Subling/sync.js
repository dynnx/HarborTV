/* Subling — sync of word lists, settings, bookmarks and phone-made cards between browsers and the iPhone app.
 * Storage is a secret GitHub Gist in the user's own account. See docs/SYNC.md.
 *
 * Pure parts (merge, canon, portable, …) have no browser dependencies and are unit-tested.
 * The runtime part needs SL.api (chrome/browser), SL.getSettings/SL.setSettings and SL.anki.
 */
(function (g) {
  const SL = (g.SL = g.SL || {});
  SL.sync = SL.sync || {};

  const FORMAT = 'subling-sync';
  const VERSION = 1;
  const FILE = 'subling-sync.json';
  const DESC = 'Subling sync';
  const NATIVE_APP = 'io.github.dynnx.subling';
  const DAY = 24 * 3600 * 1000;
  const KEEP_CARDS = 30 * DAY;
  const KEEP_TOMBSTONES = 30 * DAY; // removed bookmarks
  const THUMB_MAX = 16384; // bookmark thumbnail data URL, characters (≈ 12 KB of JPEG); bigger ones don't sync
  // All thumbnails in the gist together, characters. The newest bookmarks keep theirs; older ones
  // travel without (each device keeps its own). Keeps the gist well under GitHub's 10 MB API read limit.
  const THUMBS_TOTAL = 3000000;
  const GH = 'https://api.github.com';

  // Settings that travel between devices: languages, subtitle display, play modes, colours,
  // translation mode, lookup options, Anki deck names and card options, every shortcut, page theme.
  // Never tokens, URLs, keys, or things tied to one device (TTS voice, tab-audio capture, Anki note
  // type and field mapping, renderMode — light mode is chosen for a slow machine or a phone, not for
  // the person).
  // Not 'toolbar': the owner removed the bar over the video (2026-12-07, "remove this bar"), and an
  // older device's synced 'auto'/'always' must not bring it back. It stays a per-device option.
  const PORTABLE = [
    'targetLang', 'nativeLang', 'theme', 'accent',
    'subsEnabled', 'translationMode', 'translationSource', 'showRomanization', 'showReadings',
    'subtitleScale', 'subtitleBottom', 'subtitleX', 'hideNativeSubs', 'autoPause', 'pauseOnHover', 'colorWords',
    'highlightStyle', 'colorNew', 'colorLearning', 'showComprehension', 'hideSubsUntilHover',
    'cornerButton', 'playMode', 'customMode', 'skipSilence', 'stripBrackets', 'hideTarget', 'hideSecondary',
    'secondaryScale', 'secondaryDelay', 'subShade', 'subShadeOpacity', 'wordGlosses', 'glossPosition', 'wordFamilies', 'genderColors', 'arrowKeys',
    'lookupTrigger', 'hoverLookup', 'hoverLookupUnknownOnly', 'pauseOnLookup', 'resumeAfterLookup',
    'autoLookupOnPause', 'unpauseAfter',
    'dictGoogle', 'dictWiktionary', 'dictJisho', 'exTatoeba', 'exGoogle',
    'exHistory', 'translator', 'ttsOnLookup', 'ttsRate', 'externalLinks',
    'pageLookup', 'pageLookupKey', 'pageHighlight',
    'ankiDeck', 'ankiDeckByLang', 'ankiWordCard', 'ankiTags', 'ankiScreenshot', 'ankiAudio', 'cardsNoRewind', 'ankiWordAudio',
    'ankiAudioPad', 'ankiAudioPadStart', 'ankiAudioPadEnd', 'ankiAllowDuplicates', 'ankiImageWidth', 'markLearningOnAdd',
    'cardsNewPerDay', 'cardsAutoplay', 'cardsKnown', 'cardsFront', 'cardsRetain', 'badgeDue',
    'keyPrev', 'keyReplay', 'keyNext', 'keyAutoPause', 'keyTranslation', 'keyTranscript', 'keyAddLine',
    'keyKnownLine', 'keySubs', 'keyBookmark', 'keyCreator', 'keyTarget', 'keyCopy', 'keyNextUnknown',
    'keyPlayMode', 'keySeek', 'keyLoop', 'keySlow', 'keyDictate', 'keyShadow', 'loopGap', 'slowRate', 'goalMinutes', 'videoRecap',
    // Subtitles made from the sound: not what listens, the sites or the delay, which go with the device.
    'madeAutoLang', 'madeHints', 'madeLines', 'madeDraftTranslation', 'madeVoices', 'madeFixes', 'slang',
  ];

  // ======================================================================= pure helpers

  function emptyDoc() {
    return { format: FORMAT, version: VERSION, updated: 0, words: {}, settings: null, cards: [], sentCards: {}, bookmarks: {} };
  }

  const num = (v) => (typeof v === 'number' && isFinite(v) ? v : 0);
  const str = (v, max) => (typeof v === 'string' ? v.slice(0, max) : '');
  // Words, ids and languages come from the gist, backups and storage: "constructor" or "toString" is
  // a word like any other, so look them up as own properties only (never Object.prototype's), and
  // never use "__proto__" as a key (assigning it would replace the map's prototype).
  const hasOwn = (o, k) => o != null && Object.prototype.hasOwnProperty.call(o, k);
  const own = (o, k) => (hasOwn(o, k) ? o[k] : undefined);
  const okKey = (k) => typeof k === 'string' && k !== '' && k !== '__proto__';

  /**
   * A bookmark (saved subtitle line) in its stored and synced shape, or null if it can't be read.
   * A removal is a tombstone { id, ts, deleted: true }. `thumbMax` limits the thumbnail data URL
   * (the gist gets THUMB_MAX; local storage keeps a little more).
   */
  function cleanBookmark(b, thumbMax) {
    if (!b || typeof b !== 'object' || typeof b.id !== 'string' || !b.id || b.id.length > 64) return null;
    const ts = num(b.ts);
    if (b.deleted) return { id: b.id, ts, deleted: true };
    const url = str(b.url, 2048);
    if (!/^https?:\/\//i.test(url)) return null;
    const time = Math.max(0, num(b.time));
    const out = {
      id: b.id,
      ts,
      key: str(b.key, 2048) || (SL.videoKey ? SL.videoKey(url) : url),
      url,
      title: str(b.title, 300),
      site: str(b.site, 40),
      time: Math.round(time * 1000) / 1000,
      end: Math.round(Math.max(time, num(b.end)) * 1000) / 1000,
      text: str(b.text, 1000),
      translation: str(b.translation, 1000),
      lang: str(b.lang, 16),
    };
    const thumb = str(b.thumb, 1 << 20);
    if (/^data:image\/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$/.test(thumb) && thumb.length <= (thumbMax || THUMB_MAX)) out.thumb = thumb;
    return out;
  }

  /** Which of two bookmark entries wins: larger ts; on a tie a removal, then the larger JSON (stable). */
  function pickBookmark(a, b) {
    if (!a) return b;
    if (!b) return a;
    if (a.ts !== b.ts) return a.ts > b.ts ? a : b;
    if (!!a.deleted !== !!b.deleted) return a.deleted ? a : b;
    return stable(a) >= stable(b) ? a : b;
  }

  /** Leave thumbnails out of all but the newest bookmarks once THUMBS_TOTAL characters are used. */
  function thumbBudget(map, total) {
    let left = total == null ? THUMBS_TOTAL : total;
    const live = Object.values(map).filter((b) => b && !b.deleted && b.thumb);
    live.sort((a, b) => b.ts - a.ts || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
    for (const b of live) {
      if (b.thumb.length <= left) {
        left -= b.thumb.length;
        continue;
      }
      const c = Object.assign({}, b);
      delete c.thumb;
      map[b.id] = c;
    }
    return map;
  }

  /** Merge two { id: bookmark } maps (already clean); tombstones older than 30 days are dropped. */
  function mergeBookmarks(a, b, now) {
    const out = {};
    const cutoff = (now || Date.now()) - KEEP_TOMBSTONES;
    for (const id of new Set([...Object.keys(a || {}), ...Object.keys(b || {})])) {
      const e = pickBookmark(own(a, id), own(b, id));
      if (!e || (e.deleted && e.ts < cutoff)) continue;
      out[id] = e;
    }
    return out;
  }

  function validStatus(s) {
    s = Math.round(num(s));
    return s >= 0 && s <= 3 ? s : 0;
  }

  /** Bring any parsed document into the version-1 shape, dropping what can't be read. */
  function normalize(doc) {
    const out = emptyDoc();
    if (!doc || typeof doc !== 'object') return out;
    out.updated = num(doc.updated);
    if (doc.words && typeof doc.words === 'object') {
      for (const [lang, m] of Object.entries(doc.words)) {
        if (!okKey(lang) || !m || typeof m !== 'object') continue;
        const o = {};
        for (const [w, e] of Object.entries(m)) {
          if (!okKey(w) || !Array.isArray(e)) continue;
          o[w] = [validStatus(e[0]), num(e[1])];
        }
        if (Object.keys(o).length) out.words[lang] = o;
      }
    }
    if (doc.settings && typeof doc.settings === 'object' && !Array.isArray(doc.settings)) {
      out.settings = Object.assign({}, doc.settings, { _ts: num(doc.settings._ts) });
    }
    if (Array.isArray(doc.cards)) out.cards = doc.cards.filter((c) => c && typeof c === 'object' && typeof c.id === 'string' && c.id);
    if (doc.sentCards && typeof doc.sentCards === 'object') {
      for (const [id, ts] of Object.entries(doc.sentCards)) if (okKey(id)) out.sentCards[id] = num(ts);
    }
    if (doc.bookmarks && typeof doc.bookmarks === 'object' && !Array.isArray(doc.bookmarks)) {
      for (const [id, b] of Object.entries(doc.bookmarks)) {
        const c = okKey(id) ? cleanBookmark(b) : null;
        if (c && c.id === id) out.bookmarks[id] = c;
      }
    }
    // Subling's own cards (bg/cards.js): text and schedule, no media.
    // Left out when empty, so a gist without cards reads as before.
    if (doc.deck && typeof doc.deck === 'object' && !Array.isArray(doc.deck) && SL.cards) {
      const deck = {};
      for (const [id, c] of Object.entries(doc.deck)) {
        const x = okKey(id) ? SL.cards.clean(c) : null;
        if (x && x.id === id) deck[id] = x;
      }
      if (Object.keys(deck).length) out.deck = deck;
    }
    return out;
  }

  /** Which of two word entries wins: larger ts, then higher status. */
  function pickWord(a, b) {
    if (!a) return b;
    if (!b) return a;
    if (a[1] !== b[1]) return a[1] > b[1] ? a : b;
    return a[0] >= b[0] ? a : b;
  }

  /**
   * Merge two documents. `local` and `remote` are normalised docs. Symmetric except one thing:
   * settings with equal _ts keep the remote copy, so a fresh device adopts what is already shared.
   */
  function merge(local, remote, now) {
    local = normalize(local);
    remote = normalize(remote);
    now = now || Date.now();
    const out = emptyDoc();
    out.updated = Math.max(local.updated, remote.updated);

    for (const lang of new Set([...Object.keys(local.words), ...Object.keys(remote.words)])) {
      const a = own(local.words, lang) || {};
      const b = own(remote.words, lang) || {};
      const o = {};
      for (const w of new Set([...Object.keys(a), ...Object.keys(b)])) {
        const e = pickWord(own(a, w), own(b, w));
        o[w] = [e[0], e[1]];
      }
      out.words[lang] = o;
    }

    const ls = local.settings;
    const rs = remote.settings;
    if (ls && rs) out.settings = ls._ts > rs._ts ? Object.assign({}, rs, ls) : Object.assign({}, rs);
    else out.settings = ls || rs ? Object.assign({}, ls || rs) : null;

    const cutoff = now - KEEP_CARDS;
    for (const src of [remote.sentCards, local.sentCards]) {
      for (const [id, ts] of Object.entries(src)) {
        if (ts < cutoff) continue;
        out.sentCards[id] = Math.max(own(out.sentCards, id) || 0, ts);
      }
    }
    const seen = new Set();
    for (const c of [...remote.cards, ...local.cards]) {
      if (seen.has(c.id) || hasOwn(out.sentCards, c.id)) continue;
      if (num(c.ts) && num(c.ts) < cutoff) continue;
      seen.add(c.id);
      out.cards.push(c);
    }
    out.cards.sort((x, y) => num(x.ts) - num(y.ts) || (x.id < y.id ? -1 : x.id > y.id ? 1 : 0));
    out.bookmarks = thumbBudget(mergeBookmarks(local.bookmarks, remote.bookmarks, now));
    const deck = SL.cards ? SL.cards.mergeMaps(local.deck, remote.deck, now) : {};
    if (Object.keys(deck).length) out.deck = deck;
    return out;
  }

  /** Stable JSON (sorted object keys), for comparing documents. */
  function stable(v) {
    if (Array.isArray(v)) return '[' + v.map(stable).join(',') + ']';
    if (v && typeof v === 'object') {
      return '{' + Object.keys(v).sort().filter((k) => v[k] !== undefined).map((k) => JSON.stringify(k) + ':' + stable(v[k])).join(',') + '}';
    }
    return JSON.stringify(v === undefined ? null : v);
  }

  /** Comparable form of a document: everything but `updated`, with empty languages dropped. */
  function canon(doc) {
    const d = normalize(doc);
    delete d.updated;
    return stable(d);
  }

  /** The shareable subset of a settings object (values only for keys Subling knows). */
  function portable(settings, defaults) {
    const D = defaults || SL.DEFAULTS || {};
    const out = {};
    for (const k of PORTABLE) {
      if (!(k in D)) continue;
      out[k] = settings && k in settings ? settings[k] : D[k];
    }
    return out;
  }

  /** Remote settings → a patch safe to hand to SL.setSettings (known keys, same type as default). */
  function settingsPatch(remote, defaults) {
    const D = defaults || SL.DEFAULTS || {};
    const patch = {};
    if (!remote) return patch;
    for (const k of PORTABLE) {
      if (!(k in D) || !(k in remote)) continue;
      const v = remote[k];
      const d = D[k];
      // null defaults (ankiAudioPadStart/End: "use ankiAudioPad") take null or a number
      if (d === null ? !(v === null || (typeof v === 'number' && isFinite(v))) : typeof v !== typeof d) continue;
      if (d && typeof d === 'object' && (Array.isArray(d) !== Array.isArray(v) || v === null)) continue;
      // an object setting (customMode) keeps its known keys with the default's value types
      if (d && typeof d === 'object' && !Array.isArray(d) && Object.keys(d).length) {
        const o = {};
        for (const [ok, ov] of Object.entries(d)) o[ok] = ok in v && typeof v[ok] === typeof ov ? v[ok] : ov;
        patch[k] = o;
        continue;
      }
      patch[k] = v;
    }
    return patch;
  }

  /** storage.local items ({ 'w:es': {…}, 'wt:es': {…} }) → doc.words. */
  function wordsFromStorage(items) {
    const words = {};
    for (const key of Object.keys(items || {})) {
      const m = /^wt?:(.+)$/.exec(key);
      if (!m) continue;
      const lang = m[1];
      if (!okKey(lang) || hasOwn(words, lang)) continue;
      const w = items['w:' + lang] || {};
      const t = items['wt:' + lang] || {};
      const o = {};
      for (const k of new Set([...Object.keys(w), ...Object.keys(t)])) {
        if (okKey(k)) o[k] = [validStatus(own(w, k) || 0), num(own(t, k))];
      }
      if (Object.keys(o).length) words[lang] = o;
    }
    return words;
  }

  /** doc.words[lang] → { w, wt } as stored in storage.local. */
  function wordsToStorage(entries) {
    const w = {};
    const wt = {};
    for (const [k, e] of Object.entries(entries || {})) {
      if (!okKey(k) || !Array.isArray(e)) continue;
      if (e[0]) w[k] = e[0];
      wt[k] = e[1];
    }
    return { w, wt };
  }

  function countWords(words) {
    let n = 0;
    for (const m of Object.values(words || {})) for (const e of Object.values(m)) if (e[0]) n++;
    return n;
  }

  /** Words whose entry differs between two doc.words maps; status changes counted separately. */
  function diffWords(from, to) {
    let entries = 0;
    let statuses = 0;
    const langs = new Set();
    for (const lang of new Set([...Object.keys(from || {}), ...Object.keys(to || {})])) {
      const a = own(from, lang) || {};
      const b = own(to, lang) || {};
      for (const w of new Set([...Object.keys(a), ...Object.keys(b)])) {
        const x = own(a, w) || [0, 0];
        const y = own(b, w) || [0, 0];
        if (x[0] !== y[0] || x[1] !== y[1]) {
          entries++;
          langs.add(lang);
          if (x[0] !== y[0]) statuses++;
        }
      }
    }
    return { entries, statuses, langs: [...langs] };
  }

  function cardId(payload) {
    const s = [payload.word, payload.sentence, payload.url, payload.time, payload.queuedAt].join('|');
    return (SL.hash(s) + SL.hash(s + '#') + num(payload.queuedAt).toString(36)).slice(0, 24);
  }

  function platform() {
    const nav = g.navigator || {};
    const ua = String(nav.userAgent || '');
    const ipad = /iPad/.test(ua) || (/Macintosh/.test(ua) && num(nav.maxTouchPoints) > 1);
    if (/iPhone/.test(ua)) return 'iphone';
    if (ipad) return 'ipad';
    return 'desktop';
  }
  // A service worker has no navigator.maxTouchPoints, and iPadOS Safari sends a Mac user agent by
  // default, so the user agent alone can't tell an iPad from a Mac there. Safari's
  // runtime.getPlatformInfo() says "ios" on both iPhone and iPad.
  let osInfo = null;
  async function detectPlatform() {
    const p = platform();
    if (p !== 'desktop') return p;
    const r = SL.api && SL.api.runtime;
    if (osInfo == null && r && typeof r.getPlatformInfo === 'function') {
      try {
        osInfo = String(((await r.getPlatformInfo()) || {}).os || '');
      } catch {
        osInfo = '';
      }
    }
    if (/^(ios|ipados)$/i.test(osInfo)) return /iPhone/.test(String((g.navigator || {}).userAgent || '')) ? 'iphone' : 'ipad';
    return p;
  }
  const isSafari = () => /Safari\//.test(String((g.navigator || {}).userAgent || '')) && !/Chrom(e|ium)\/|Edg\/|Firefox\//.test(String((g.navigator || {}).userAgent || ''));

  // ======================================================================= GitHub client

  class SyncError extends Error {
    constructor(message, extra) {
      super(message);
      Object.assign(this, extra || {});
    }
  }

  function friendlyNetError(e) {
    const m = String((e && e.message) || e);
    if (/timed out/i.test(m)) return new SyncError('GitHub did not answer in time. Subling will try again later.', { offline: true });
    return new SyncError("Can't reach GitHub. Check your internet connection.", { offline: true });
  }

  async function gh(token, method, path, body) {
    let res;
    try {
      const fetchT = SL.net && SL.net.fetchT ? SL.net.fetchT : (u, o) => fetch(u, o);
      res = await fetchT(
        path.startsWith('http') ? path : GH + path,
        {
          method,
          cache: 'no-store',
          credentials: 'omit',
          headers: Object.assign(
            {
              Authorization: 'Bearer ' + token,
              Accept: 'application/vnd.github+json',
              'X-GitHub-Api-Version': '2022-11-28',
            },
            body ? { 'Content-Type': 'application/json' } : {}
          ),
          body: body ? JSON.stringify(body) : undefined,
        },
        30000
      );
    } catch (e) {
      throw friendlyNetError(e);
    }
    if (res.ok) {
      const text = await res.text();
      return { res, data: text ? JSON.parse(text) : null };
    }
    let msg = '';
    try {
      msg = String((await res.json()).message || '');
    } catch {}
    const h = (k) => (res.headers && res.headers.get ? res.headers.get(k) : null);
    const remaining = h('x-ratelimit-remaining');
    if (res.status === 429 || (res.status === 403 && (remaining === '0' || /rate limit/i.test(msg)))) {
      let wait = 60000;
      const after = num(+h('retry-after'));
      const reset = num(+h('x-ratelimit-reset'));
      if (after) wait = after * 1000;
      else if (reset && remaining === '0') wait = Math.max(5000, reset * 1000 - Date.now());
      throw new SyncError(`GitHub asked Subling to slow down. Sync will try again in ${Math.max(1, Math.round(wait / 60000))} min.`, { status: res.status, retryAfter: wait, rateLimited: true });
    }
    if (res.status === 401) throw new SyncError("GitHub didn't accept this token. It may have expired or been revoked; create a new one.", { status: 401, badToken: true });
    if (res.status === 403) throw new SyncError('This token is not allowed to use gists. Give it the Gists permission (Read and write), or the gist scope on a classic token.', { status: 403, noPermission: true });
    if (res.status === 404) throw new SyncError('Not found on GitHub.', { status: 404 });
    if (res.status >= 500) throw new SyncError(`GitHub is having trouble right now (HTTP ${res.status}). Subling will try again later.`, { status: res.status, offline: true });
    throw new SyncError(`GitHub said: ${msg || 'HTTP ' + res.status}`, { status: res.status });
  }

  async function ghUser(token) {
    const { res, data } = await gh(token, 'GET', '/user');
    const scopes = res.headers && res.headers.get ? res.headers.get('x-oauth-scopes') : null;
    // Classic tokens list their scopes; fine-grained tokens send no header (checked when the gist is used).
    if (scopes != null && scopes !== '' && !/(^|[\s,])gist([\s,]|$)/.test(scopes)) {
      throw new SyncError('This token does not have the gist scope. Create a token with Gists: Read and write.', { noPermission: true });
    }
    return { login: data && data.login };
  }

  /** Newest gist that has subling-sync.json, or null. */
  async function findGist(token) {
    let best = null;
    for (let page = 1; page <= 30; page++) {
      const { data } = await gh(token, 'GET', `/gists?per_page=100&page=${page}`);
      const list = Array.isArray(data) ? data : [];
      for (const gist of list) {
        if (!gist || !gist.files || !gist.files[FILE]) continue;
        const t = Date.parse(gist.updated_at || gist.created_at || 0) || 0;
        if (!best || t > best.t) best = { id: gist.id, t, url: gist.html_url };
      }
      if (list.length < 100) break;
    }
    return best;
  }

  async function createGist(token, doc) {
    let data;
    try {
      ({ data } = await gh(token, 'POST', '/gists', {
        description: DESC,
        public: false,
        files: { [FILE]: { content: JSON.stringify(doc) } },
      }));
    } catch (e) {
      // Fine-grained tokens without the Gists permission get a 404 here.
      if (e.status === 404) throw new SyncError('This token is not allowed to create gists. Give it the Gists permission (Read and write), or the gist scope on a classic token.', { status: 404, noPermission: true });
      throw e;
    }
    return { id: data.id, url: data.html_url };
  }

  async function readGist(token, id) {
    const { data } = await gh(token, 'GET', '/gists/' + encodeURIComponent(id));
    const f = data && data.files && data.files[FILE];
    if (!f) return { doc: null, url: data && data.html_url, missingFile: true };
    let text = f.content;
    if (f.truncated || typeof text !== 'string') {
      // Big files come back cut short; the raw URL has the whole thing. Secret gist raw URLs
      // work without the token, so it isn't sent to another host.
      let r;
      try {
        const fetchT = SL.net && SL.net.fetchT ? SL.net.fetchT : (u, o) => fetch(u, o);
        r = await fetchT(f.raw_url, { cache: 'no-store', credentials: 'omit' }, 60000);
      } catch (e) {
        throw friendlyNetError(e);
      }
      if (!r.ok) throw new SyncError(`Could not read the sync file from GitHub (HTTP ${r.status}).`, { status: r.status });
      text = await r.text();
    }
    let doc = null;
    try {
      doc = JSON.parse(text || 'null');
    } catch {
      throw new SyncError('The sync file on GitHub is damaged. Fix or delete the "Subling sync" gist, then sync again.');
    }
    if (doc && doc.format && doc.format !== FORMAT) throw new SyncError('The sync gist holds something that is not a Subling sync file.');
    if (doc && num(doc.version) > VERSION) throw new SyncError('The sync file was written by a newer Subling. Update Subling on this device.');
    return { doc, url: data.html_url };
  }

  async function writeGist(token, id, doc) {
    await gh(token, 'PATCH', '/gists/' + encodeURIComponent(id), { files: { [FILE]: { content: JSON.stringify(doc) } } });
  }

  // ======================================================================= runtime

  const api = () => SL.api;
  const local = () => api().storage.local;
  // Word writes go through background.js's chain so a pull never races a click in a tab.
  const wordsSerial = (fn) => (SL.wordsSerial ? SL.wordsSerial(fn) : fn());

  async function getConfig() {
    return (await local().get('syncConfig')).syncConfig || null;
  }
  async function getState() {
    return (await local().get('syncState')).syncState || {};
  }
  async function patchState(p) {
    const s = Object.assign(await getState(), p);
    await local().set({ syncState: s });
    return s;
  }

  async function allWordItems() {
    const st = local();
    let keys = null;
    if (typeof st.getKeys === 'function') {
      try {
        keys = (await st.getKeys()).filter((k) => /^wt?:/.test(k));
      } catch {}
    }
    if (keys) return keys.length ? st.get(keys) : {};
    const all = await st.get(null);
    const out = {};
    for (const k of Object.keys(all)) if (/^wt?:/.test(k)) out[k] = all[k];
    return out;
  }

  async function localSettingsDoc() {
    const S = await SL.getSettings();
    const { syncSettingsTs } = await local().get('syncSettingsTs');
    return Object.assign(portable(S), { _ts: num(syncSettingsTs) });
  }

  // Settings writes that sync itself makes are not "changes on this device".
  let settingsGuard = null;

  async function applySettings(remote) {
    const patch = settingsPatch(remote);
    const cur = portable(await SL.getSettings());
    const changed = Object.keys(patch).some((k) => stable(patch[k]) !== stable(cur[k]));
    await local().set({ syncSettingsTs: num(remote._ts) });
    if (!changed) return false;
    settingsGuard = stable(portable(Object.assign({}, cur, patch)));
    await SL.setSettings(patch);
    return true;
  }

  // Images on cards made on the phone: at most 480 px wide JPEG.
  async function shrinkImage(b64) {
    if (!b64) return '';
    try {
      const bin = atob(b64);
      const bytes = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
      const bmp = await createImageBitmap(new Blob([bytes], { type: 'image/jpeg' }));
      const w = Math.min(480, bmp.width);
      const h = Math.max(1, Math.round((bmp.height * w) / bmp.width));
      const canvas = new OffscreenCanvas(w, h);
      const ctx = canvas.getContext('2d');
      ctx.drawImage(bmp, 0, 0, w, h);
      if (bmp.close) bmp.close();
      const blob = await canvas.convertToBlob({ type: 'image/jpeg', quality: 0.8 });
      return SL.net.blobToB64(blob);
    } catch {
      // Can't resize here: keep small images, drop big ones rather than bloat the gist.
      return b64.length <= 120000 ? b64 : '';
    }
  }

  async function queueToCards(queue, from) {
    const out = [];
    for (const q of queue) {
      // A card queued without its media (a long queue) takes its picture from Subling's copy.
      const p = SL.anki && SL.anki.withMedia ? await SL.anki.withMedia(q) : q;
      const note = Object.assign({}, p);
      const ts = num(p.queuedAt);
      const id = cardId(p);
      delete note.queuedAt;
      delete note.audio;
      if (note.image) note.image = await shrinkImage(note.image);
      if (!note.image) delete note.image;
      out.push({ id, ts: ts || Date.now(), from, note });
    }
    return out;
  }

  /** How this browser uses Anki (settings.ankiUse, docs/CARDS.md): 'off', 'on', or 'auto' with
   *  whether it has ever reached Anki. */
  async function ankiUse() {
    const s = SL.getSettings ? await SL.getSettings().catch(() => ({})) : {};
    const use = s.ankiUse === false || s.ankiUse === 'off' ? 'off' : s.ankiUse === 'on' || s.ankiUse === true ? 'on' : 'auto';
    return { use, seen: !!(await local().get('ankiSeen')).ankiSeen };
  }

  /** Desktop: hand cards made on the phone to Anki (or to this browser's Anki queue). A browser
   *  that doesn't use Anki leaves them in the gist for one that does: with Anki off, or on 'auto'
   *  before it ever reached Anki and while Anki doesn't answer (nothing is queued for it). */
  async function relayCards(doc, hooks) {
    let sent = 0;
    const errors = [];
    const keep = [];
    const { use, seen } = await ankiUse();
    if (use === 'off') return { sent, errors };
    let offline = false;
    for (const c of doc.cards) {
      if (c.id in doc.sentCards) continue;
      if (offline) {
        keep.push(c);
        continue;
      }
      try {
        const r = await SL.anki.add(Object.assign({}, c.note || {}), { noQueue: use === 'auto' && !seen });
        if (r && r.offline) {
          offline = true;
          keep.push(c);
          continue;
        }
        if (r && r.noteId && !seen) await local().set({ ankiSeen: Date.now() });
        doc.sentCards[c.id] = Date.now();
        sent++;
      } catch (e) {
        const m = String((e && e.message) || e);
        if (/duplicate/i.test(m)) {
          doc.sentCards[c.id] = Date.now();
        } else {
          errors.push(m);
          keep.push(c);
        }
      }
    }
    doc.cards = keep;
    if (sent && hooks && hooks.onCards) hooks.onCards();
    return { sent, errors };
  }

  async function nativeConfig() {
    const r = api().runtime;
    if (!isSafari() || !r || typeof r.sendNativeMessage !== 'function') return null;
    try {
      const res = await r.sendNativeMessage(NATIVE_APP, { type: 'sync.config' });
      if (res && typeof res.token === 'string' && res.token) return { token: res.token, gistId: res.gistId || null };
    } catch {}
    return null;
  }

  async function ensureConfig() {
    let cfg = await getConfig();
    if (cfg && cfg.token) return cfg;
    // Disconnected on purpose: don't take the token from the app again (Safari).
    if (cfg && cfg.off) return null;
    const n = await nativeConfig();
    if (n) {
      cfg = { token: n.token, gistId: n.gistId, auto: true, fromApp: true };
      await local().set({ syncConfig: cfg });
      return cfg;
    }
    return null;
  }

  let hooks = {};
  let running = null;

  /** One full sync: read → merge → apply here → write back if changed. Serialized. */
  function syncNow(opts) {
    if (running) return running;
    running = doSync(opts || {}).finally(() => (running = null));
    return running;
  }

  async function doSync(opts) {
    const cfg = await ensureConfig();
    if (!cfg) throw new SyncError('Sync is not set up. Paste a GitHub token in Subling settings → Sync.');
    const st = await getState();
    if (opts.auto && st.retryAt && Date.now() < st.retryAt) return { ok: false, skipped: true };
    // A token GitHub refused stays refused: no more tries on its own until the person signs in again.
    if (opts.auto && st.signinAgain) return { ok: false, skipped: true };
    try {
      const res = await syncWith(cfg, opts);
      await patchState({ lastSync: Date.now(), lastError: null, signinAgain: false, retryAt: 0, failures: 0, words: res.words, gistUrl: res.gistUrl || st.gistUrl || null });
      return { ok: true, pulled: res.pulled, pushed: res.pushed, cards: res.cards, words: res.words, bookmarks: res.bookmarks, deck: res.deck };
    } catch (e) {
      const failures = num(st.failures) + 1;
      let retryAt = 0;
      if (e.retryAfter) retryAt = Date.now() + e.retryAfter;
      else if (e.offline) retryAt = Date.now() + Math.min(60, 2 ** Math.min(failures, 6)) * 60000;
      // Turned off, or signed in again, while this was on its way: its trouble is no longer theirs.
      const cur = await getConfig();
      if (!cur || cur.token !== cfg.token) throw e;
      await patchState({ lastError: String(e.message || e), lastErrorAt: Date.now(), signinAgain: !!(e.badToken || e.noPermission), retryAt, failures });
      throw e;
    }
  }

  async function syncWith(cfg, opts) {
    const token = cfg.token;
    const plat = await detectPlatform();

    // ---- local snapshot
    const localDoc = emptyDoc();
    localDoc.words = wordsFromStorage(await allWordItems());
    localDoc.settings = await localSettingsDoc();
    const localBookmarks = (await local().get('bookmarks')).bookmarks || {};
    localDoc.bookmarks = normalize({ bookmarks: localBookmarks }).bookmarks;
    if (SL.cards) localDoc.deck = await SL.cards.forSync();
    // Settings changed here while the background was asleep (no change event seen): stamp them now.
    const st = await getState();
    if (st.settingsSnap && snapChanged(st.settingsSnap, portable(localDoc.settings)) && localDoc.settings._ts <= num(st.lastSync)) {
      localDoc.settings._ts = Date.now();
      await local().set({ syncSettingsTs: localDoc.settings._ts });
    }
    let relayed = [];
    if (plat !== 'desktop' && SL.anki && SL.anki.queue) {
      const q = await SL.anki.queue();
      if (q.length) {
        relayed = await queueToCards(q, plat);
        localDoc.cards = relayed;
      }
    }

    // ---- remote
    let gistId = cfg.gistId;
    let gistUrl = null;
    let remote = null;
    if (gistId) {
      try {
        const r = await readGist(token, gistId);
        remote = r.doc;
        gistUrl = r.url;
        if (r.missingFile) gistId = null;
      } catch (e) {
        if (e.status !== 404) throw e;
        gistId = null; // deleted: look again below
      }
    }
    if (!gistId) {
      const found = await findGist(token);
      if (found) {
        gistId = found.id;
        const r = await readGist(token, gistId);
        remote = r.doc;
        gistUrl = r.url || found.url;
      }
    }
    const remoteN = normalize(remote);
    // First sync on this device (or after Disconnect): take the settings already shared instead of
    // pushing this browser's (its _ts may be fresh from onboarding). Words still merge as usual.
    if (!num(st.lastSync) && remoteN.settings) localDoc.settings._ts = 0;

    // ---- merge
    const merged = merge(localDoc, remoteN);
    let cardsOut = relayed.length;
    let cardErrors = [];
    if (plat === 'desktop' && merged.cards.length && SL.anki && SL.anki.add) {
      const r = await relayCards(merged, hooks);
      cardsOut = r.sent;
      cardErrors = r.errors;
    }

    // ---- apply here
    const pulled = await applyWords(localDoc.words, merged.words);
    const bookmarks = await applyBookmarks(merged.bookmarks);
    const deck = SL.cards ? await SL.cards.applySync(merged.deck || {}) : 0;
    if (merged.settings && stable(merged.settings) !== stable(localDoc.settings)) {
      if (!localDoc.settings || merged.settings._ts >= localDoc.settings._ts) await applySettings(merged.settings);
    }

    // ---- write back
    const pushed = diffWords(remoteN.words, merged.words).entries;
    merged.updated = Date.now();
    if (!gistId) {
      const c = await createGist(token, merged);
      gistId = c.id;
      gistUrl = c.url;
    } else if (canon(merged) !== canon(remoteN)) {
      await writeGist(token, gistId, merged);
    }
    if (gistId !== cfg.gistId) {
      const cur = (await getConfig()) || cfg;
      if (cur.token === token) await local().set({ syncConfig: Object.assign({}, cur, { gistId }) });
    }

    // ---- phone: the cards are safely in the gist now; take exactly those out of the local queue
    // (a card queued while this sync ran stays for the next one)
    if (relayed.length && SL.anki && SL.anki.takeQueue) {
      await SL.anki.takeQueue(new Set(relayed.map((c) => c.id)), cardId);
      if (hooks.onCards) hooks.onCards();
    }

    await patchState({ settingsSnap: stable(portable(await localSettingsDoc())) });
    if (cardErrors.length && opts.manual) {
      throw new SyncError('Words synced, but some cards from your phone could not go to Anki: ' + cardErrors[0]);
    }
    return { pulled, pushed, cards: cardsOut, words: countWords(merged.words), bookmarks, deck, gistUrl };
  }

  /**
   * Write merged bookmarks into storage.local where the merge picked another entry than the one
   * stored (newer ts, or a removal), and drop expired tombstones. Entries that won locally stay as
   * they are (a local thumbnail too big for the gist is kept). Returns how many changed here.
   */
  async function applyBookmarks(merged) {
    return wordsSerial(async () => {
      const cur = (await local().get('bookmarks')).bookmarks || {};
      const next = Object.assign({}, cur);
      const keys = new Set();
      let changes = 0;
      const now = Date.now();
      for (const [id, m] of Object.entries(merged || {})) {
        const c = own(cur, id);
        // Merge again with what is stored now: a bookmark added during the sync is kept.
        if (c && pickBookmark(cleanBookmark(c, 1 << 20) || null, m) !== m) continue;
        if (c && c.ts === m.ts && !!c.deleted === !!m.deleted) continue;
        next[id] = m;
        changes++;
        if (m.key) keys.add(m.key);
        if (c && c.key) keys.add(c.key);
      }
      for (const [id, c] of Object.entries(cur)) {
        if (c && c.deleted && num(c.ts) < now - KEEP_TOMBSTONES) delete next[id];
      }
      if (stable(next) === stable(cur)) return 0;
      bookmarksWritten = stable(next);
      await local().set({ bookmarks: next });
      if (keys.size && hooks.onBookmarks) {
        try {
          hooks.onBookmarks([...keys]);
        } catch {}
      }
      return changes;
    });
  }
  let bookmarksWritten = null;

  /**
   * Did the portable settings change since the snapshot taken after the last sync? Only keys the
   * snapshot has are compared, so adding a key to PORTABLE in an update doesn't count as a change.
   */
  function snapChanged(snap, now) {
    let old;
    try {
      old = JSON.parse(snap);
    } catch {
      return snap !== stable(now);
    }
    if (!old || typeof old !== 'object') return true;
    // Keys that left PORTABLE (e.g. 'toolbar') aren't a local change.
    return Object.keys(old).some((k) => PORTABLE.includes(k) && stable(old[k]) !== stable(now[k]));
  }

  /** Write merged words into storage.local for every language that changed. Returns status changes. */
  async function applyWords(before, merged) {
    const d = diffWords(before, merged);
    if (!d.langs.length) return 0;
    return wordsSerial(async () => {
      const keys = d.langs.flatMap((l) => ['w:' + l, 'wt:' + l]);
      const cur = wordsFromStorage(await local().get(keys));
      const set = {};
      let changes = 0;
      for (const lang of d.langs) {
        // Merge again with what is stored now: a word clicked during the sync is kept.
        const m = own(merge({ words: { [lang]: own(cur, lang) || {} } }, { words: { [lang]: own(merged, lang) || {} } }).words, lang) || {};
        changes += diffWords({ [lang]: own(cur, lang) || {} }, { [lang]: m }).statuses;
        const { w, wt } = wordsToStorage(m);
        set['w:' + lang] = w;
        set['wt:' + lang] = wt;
        written.set('w:' + lang, stable(w));
        written.set('wt:' + lang, stable(wt));
      }
      await local().set(set);
      return changes;
    });
  }

  async function setConfig({ token }) {
    token = String(token || '').trim();
    if (!token) throw new SyncError('Paste a GitHub token first.');
    if (/\s/.test(token)) throw new SyncError("That doesn't look like a GitHub token.");
    const { login } = await ghUser(token);
    const prev = await getConfig();
    const keepGist = prev && prev.login === login ? prev.gistId : null;
    if (running) await running.catch(() => {}); // a sync with the old settings must not answer for this one
    await local().set({ syncConfig: { token, gistId: keepGist || null, auto: true, login } });
    await patchState({ lastError: null, signinAgain: false, retryAt: 0, failures: 0 });
    try {
      const r = await syncNow({ manual: true });
      return Object.assign({ login }, r);
    } catch (e) {
      // Don't stay half-connected with a token that can't reach the gist.
      if (e.badToken || e.noPermission) await local().remove('syncConfig');
      throw e;
    }
  }

  // ---------- Sign in with GitHub (OAuth device flow) ----------
  // GitHub's own "enter this code" sign-in: nothing to create or paste. It needs Subling's GitHub
  // OAuth App (github.com/settings/developers, with "Enable Device Flow" on); a device-flow client ID
  // is public by design and there is no client secret. Without one, Sync offers the token only.
  // The token it gives is an ordinary OAuth token with the gist scope; it goes through setConfig like
  // a pasted one.
  const GITHUB_CLIENT_ID = 'Ov23liOZdZ74VE2P3Jab';
  const LOGIN = 'https://github.com/login';
  const signins = new Map(); // id → { device, until, interval }

  async function ghLogin(path, params) {
    let res;
    try {
      const fetchT = SL.net && SL.net.fetchT ? SL.net.fetchT : (u, o) => fetch(u, o);
      res = await fetchT(
        LOGIN + path,
        {
          method: 'POST',
          cache: 'no-store',
          credentials: 'omit',
          headers: { Accept: 'application/json', 'Content-Type': 'application/x-www-form-urlencoded' },
          body: new URLSearchParams(params).toString(),
        },
        30000
      );
    } catch (e) {
      throw friendlyNetError(e);
    }
    let data = null;
    try {
      data = await res.json();
    } catch {}
    if (!data || (!res.ok && !data.error)) throw new SyncError(`GitHub said: HTTP ${res.status}`, { status: res.status });
    return data;
  }

  function signinAvailable() {
    return !!SL.sync.CLIENT_ID;
  }

  /** Starts a sign-in: the code to enter on GitHub, and where. The page then calls signinPoll. */
  async function signinStart() {
    const clientId = SL.sync.CLIENT_ID;
    if (!clientId) throw new SyncError('Sign in with GitHub is not set up in this build. Use a token instead.');
    const d = await ghLogin('/device/code', { client_id: clientId, scope: 'gist' });
    if (d.error || !d.device_code || !d.user_code) {
      throw new SyncError(d.error === 'device_flow_disabled' ? 'Sign in with GitHub is turned off for this app on GitHub. Use a token instead.' : `GitHub said: ${d.error_description || d.error || 'no code'}`);
    }
    const now = Date.now();
    for (const [k, v] of signins) if (v.until < now) signins.delete(k);
    const id = now.toString(36) + Math.random().toString(36).slice(2, 10);
    const interval = Math.max(5, +d.interval || 5);
    const expiresIn = +d.expires_in || 900;
    signins.set(id, { device: d.device_code, until: now + expiresIn * 1000, interval });
    const url = /^https:\/\/github\.com\//.test(d.verification_uri || '') ? d.verification_uri : 'https://github.com/login/device';
    return { id, code: d.user_code, url, interval, expiresIn };
  }

  /** One check: { pending, interval } until the person enters the code, then connects and syncs. */
  async function signinPoll({ id }) {
    const p = signins.get(id);
    const ended = (text) => {
      signins.delete(id);
      return new SyncError(text, { ended: true });
    };
    if (!p) throw ended('This sign-in has ended. Choose Sign in with GitHub again.');
    if (Date.now() > p.until) throw ended('The code expired. Choose Sign in with GitHub again.');
    const d = await ghLogin('/oauth/access_token', {
      client_id: SL.sync.CLIENT_ID,
      device_code: p.device,
      grant_type: 'urn:ietf:params:oauth:grant-type:device_code',
    });
    if (d.access_token) {
      signins.delete(id);
      return Object.assign({ done: true }, await setConfig({ token: d.access_token }));
    }
    if (d.error === 'authorization_pending') return { pending: true, interval: p.interval };
    if (d.error === 'slow_down') {
      p.interval = Math.max(p.interval + 5, +d.interval || 0);
      return { pending: true, interval: p.interval };
    }
    if (d.error === 'expired_token') throw ended('The code expired. Choose Sign in with GitHub again.');
    if (d.error === 'access_denied') throw ended('Sign-in was cancelled on GitHub.');
    throw ended(`GitHub said: ${d.error_description || d.error || 'no answer'}`);
  }

  function signinCancel({ id }) {
    signins.delete(id);
    return true;
  }

  async function disconnect() {
    // Keep a marker so Safari doesn't fetch the token from the app again on the next sync.
    await local().set({ syncConfig: { off: true }, syncState: {} });
    return true;
  }

  async function status() {
    const cfg = await getConfig();
    const st = await getState();
    return {
      connected: !!(cfg && cfg.token),
      fromApp: !!(cfg && cfg.fromApp),
      login: (cfg && cfg.login) || null,
      gistId: (cfg && cfg.gistId) || null,
      gistUrl: st.gistUrl || (cfg && cfg.gistId ? 'https://gist.github.com/' + cfg.gistId : null),
      lastSync: st.lastSync || 0,
      lastError: st.lastError || null,
      signinAgain: !!(st.signinAgain && cfg && cfg.token),
      retryAt: st.retryAt || 0,
      words: st.words || 0,
      busy: !!running,
      signin: signinAvailable(),
      platform: await detectPlatform(),
    };
  }

  // ---------- automatic sync ----------
  const ALARM = 'sl-sync';
  const ALARM_SOON = 'sl-sync-soon';

  function soon() {
    const a = api().alarms;
    if (!a) return;
    // Re-creating the one-shot alarm pushes it back: a 30-second debounce that survives the worker sleeping.
    Promise.resolve(getConfig()).then((cfg) => {
      if (cfg && cfg.token && cfg.auto !== false) a.create(ALARM_SOON, { when: Date.now() + 30000 });
    }).catch(() => {});
  }

  function auto() {
    return syncNow({ auto: true }).catch(() => {});
  }

  /**
   * Wire listeners. Called once by background.js at top level (so events wake the worker).
   * h.onCards: called after cards were moved (badge refresh).
   * h.onBookmarks(keys): called after a sync changed bookmarks here (videoKeys touched).
   */
  function install(h) {
    hooks = h || {};
    const A = api();

    A.storage.onChanged.addListener((changes, area) => {
      if (area === 'local') {
        let wordChange = false;
        const stampLangs = [];
        for (const key of Object.keys(changes)) {
          const m = /^w:(.+)$/.exec(key);
          if (!m) continue;
          wordChange = true;
          // setWords and sync write w: and wt: together; anything else (a restore, "Clear this
          // language") changed w: alone and needs its times recorded here.
          if (!changes['wt:' + m[1]]) stampLangs.push([m[1], changes[key].oldValue || {}, changes[key].newValue || {}]);
        }
        if (stampLangs.length) stampWords(stampLangs);
        if (wordChange && !fromSync(changes)) soon();
        if (changes.bookmarks) {
          const mine = bookmarksWritten != null && bookmarksWritten === stable(changes.bookmarks.newValue || {});
          bookmarksWritten = null;
          if (!mine) soon();
        }
        // A card made, answered or edited here (not one sync just wrote) goes out soon.
        if (changes.deck && !(SL.cards && SL.cards.fromSync(changes.deck.newValue))) soon();
      } else if (area === 'sync' && changes.settings) {
        const D = SL.DEFAULTS || {};
        const before = stable(portable(Object.assign({}, D, changes.settings.oldValue || {})));
        const after = stable(portable(Object.assign({}, D, changes.settings.newValue || {})));
        if (before === after) return;
        if (settingsGuard && after === settingsGuard) {
          settingsGuard = null;
          return;
        }
        local().set({ syncSettingsTs: Date.now() }).then(soon, () => {});
      }
    });

    if (A.alarms) {
      Promise.resolve(A.alarms.get(ALARM))
        .then((a) => a || A.alarms.create(ALARM, { periodInMinutes: 15 }))
        .catch(() => {});
      A.alarms.onAlarm.addListener((a) => {
        if (a.name === ALARM || a.name === ALARM_SOON) auto();
      });
    }
    A.runtime.onStartup && A.runtime.onStartup.addListener(auto);
    A.runtime.onInstalled && A.runtime.onInstalled.addListener(auto);
  }

  // Keys sync itself just wrote ({ 'w:es': stable(value) }), so they don't schedule another sync.
  const written = new Map();
  function fromSync(changes) {
    const keys = Object.keys(changes).filter((k) => /^wt?:/.test(k));
    if (!keys.length) return false;
    const mine = keys.every((k) => written.get(k) === stable(changes[k].newValue || {}));
    if (mine) keys.forEach((k) => written.delete(k));
    return mine;
  }

  function stampWords(list) {
    return wordsSerial(async () => {
      const set = {};
      const now = Date.now();
      for (const [lang, oldV, newV] of list) {
        const key = 'wt:' + lang;
        const wt = (await local().get(key))[key] || {};
        let n = 0;
        for (const k of new Set([...Object.keys(oldV), ...Object.keys(newV)])) {
          if ((own(oldV, k) || 0) !== (own(newV, k) || 0)) {
            wt[k] = now;
            n++;
          }
        }
        if (n) set[key] = wt;
      }
      if (Object.keys(set).length) await local().set(set);
    }).catch(() => {});
  }

  Object.assign(SL.sync, {
    FILE, DESC, FORMAT, VERSION, PORTABLE, KEEP_CARDS, KEEP_TOMBSTONES, THUMB_MAX, THUMBS_TOTAL,
    emptyDoc, normalize, merge, canon, stable, portable, settingsPatch,
    cleanBookmark, pickBookmark, mergeBookmarks, thumbBudget, snapChanged,
    wordsFromStorage, wordsToStorage, countWords, diffWords, cardId, platform,
    now: syncNow, status, setConfig, disconnect, soon, install, SyncError,
    CLIENT_ID: GITHUB_CLIENT_ID, signinStart, signinPoll, signinCancel,
    _gh: { ghUser, findGist, createGist, readGist, writeGist },
  });
})(typeof globalThis !== 'undefined' ? globalThis : self);
