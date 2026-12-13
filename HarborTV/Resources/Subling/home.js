/* Subling — data for the home base (docs/HOME.md): daily activity, words by day, continue watching,
 * Anki numbers and the update check. Loaded before bg/background.js, which routes the messages.
 * Every storage write goes through SL.wordsSerial (background.js), so tabs never overwrite each other.
 * activity, recent and updateCheck live in storage.local only; they are not synced (docs/SYNC.md).
 */
(function (g) {
  const SL = (g.SL = g.SL || {});
  const api = SL.api;

  const DAY_MS = 86400000;
  const KEEP_DAYS = 400;
  const RECENT_MAX = 50;
  const THUMB_MAX = 48000;
  // recalled / forgot: review cards answered Good-or-better / Again (the true retention on Cards).
  const COUNTS = ['watch', 'lines', 'lookups', 'cards', 'known', 'learning', 'reviews', 'recalled', 'forgot'];
  const ADDABLE = { watch: 86400, lines: 100000, lookups: 100000, cards: 10000, known: 100000, learning: 100000, reviews: 100000, recalled: 100000, forgot: 100000 };

  const serial = (fn) => (SL.wordsSerial ? SL.wordsSerial(fn) : Promise.resolve().then(fn));
  const pad = (n) => String(n).padStart(2, '0');

  /** Local calendar day of a time (ms or Date) as YYYY-MM-DD. */
  function dayKey(t) {
    const d = t instanceof Date ? t : new Date(t == null ? Date.now() : t);
    return d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate());
  }

  /** The day before a YYYY-MM-DD day (local, safe across daylight-saving changes). */
  function prevDay(day) {
    const [y, m, d] = day.split('-').map(Number);
    return dayKey(new Date(y, m - 1, d - 1, 12));
  }

  /** The last n days ending with `today` (a YYYY-MM-DD), newest first. */
  function lastDays(n, today) {
    const out = [];
    let d = today || dayKey();
    for (let i = 0; i < n; i++) {
      out.push(d);
      d = prevDay(d);
    }
    return out;
  }

  const zero = () => Object.fromEntries(COUNTS.map((k) => [k, 0]));
  function addInto(into, from) {
    for (const k of COUNTS) into[k] += Number(from && from[k]) || 0;
    return into;
  }
  const active = (c) => !!c && COUNTS.some((k) => (Number(c[k]) || 0) > 0);

  /** Streak (consecutive active days ending today or yesterday) and best (longest run ever). */
  function streaks(activeDays, today) {
    const set = new Set(activeDays);
    today = today || dayKey();
    let streak = 0;
    let d = set.has(today) ? today : prevDay(today);
    while (set.has(d)) {
      streak++;
      d = prevDay(d);
    }
    let best = 0;
    for (const day of set) {
      // Count runs only from their first day, so each run is walked once.
      const next = (() => {
        const [y, m, dd] = day.split('-').map(Number);
        return dayKey(new Date(y, m - 1, dd + 1, 12));
      })();
      if (set.has(next)) continue; // not the newest day of its run
      let n = 0;
      let x = day;
      while (set.has(x)) {
        n++;
        x = prevDay(x);
      }
      if (n > best) best = n;
    }
    return { streak, best: Math.max(best, streak) };
  }

  /** Sum of one language (or all) for one stored day: { lang: counts } -> counts. */
  function dayTotal(byLang, lang) {
    const out = zero();
    if (!byLang || typeof byLang !== 'object') return out;
    if (lang) return addInto(out, byLang[lang]);
    for (const c of Object.values(byLang)) addInto(out, c);
    return out;
  }

  /** The activity.get answer, from the stored activity object (pure; tests use it). */
  function summarize(all, opts) {
    opts = opts || {};
    const today = opts.today || dayKey();
    const lang = opts.lang ? SL.normLang(opts.lang) : '';
    const n = Math.max(1, Math.min(KEEP_DAYS, Math.floor(Number(opts.days) || 371)));
    const days = {};
    const totals = {};
    for (const [day, byLang] of Object.entries(all || {})) {
      const c = dayTotal(byLang, lang);
      if (active(c)) totals[day] = c;
    }
    for (const d of lastDays(n, today)) if (totals[d]) days[d] = totals[d];
    const { streak, best } = streaks(Object.keys(totals), today);
    const week = zero();
    for (const d of lastDays(7, today)) addInto(week, totals[d]);
    return { days, streak, best, today: totals[today] ? Object.assign({}, totals[today]) : zero(), week };
  }

  /** Add counts to a day (pure): returns the new activity object, days older than KEEP_DAYS dropped. */
  function addTo(all, lang, add, now) {
    all = all && typeof all === 'object' ? all : {};
    const l = SL.normLang(lang || '') || 'und';
    const day = dayKey(now);
    let any = false;
    const row = Object.assign(zero(), (all[day] && all[day][l]) || {});
    for (const k of COUNTS) {
      const v = Number(add && add[k]);
      if (!isFinite(v) || v <= 0) continue;
      row[k] = (Number(row[k]) || 0) + Math.min(v, ADDABLE[k]);
      if (k === 'watch') row[k] = Math.round(row[k] * 10) / 10;
      any = true;
    }
    if (!any) return all;
    all[day] = Object.assign({}, all[day], { [l]: row });
    const oldest = dayKey((now == null ? Date.now() : +now) - KEEP_DAYS * DAY_MS);
    for (const d of Object.keys(all)) if (d < oldest) delete all[d];
    return all;
  }

  function addActivity(lang, add) {
    return serial(async () => {
      const all = (await api.storage.local.get('activity')).activity || {};
      const before = JSON.stringify(all);
      const next = addTo(all, lang, add, Date.now());
      if (JSON.stringify(next) !== before) await api.storage.local.set({ activity: next });
      return true;
    });
  }

  /** Takes counts back (an undone step): never below 0, today only. */
  function takeActivity(lang, sub) {
    return serial(async () => {
      const all = (await api.storage.local.get('activity')).activity || {};
      const l = SL.normLang(lang || '') || 'und';
      const row = all[dayKey(Date.now())] && all[dayKey(Date.now())][l];
      if (!row) return false;
      let any = false;
      for (const k of COUNTS) {
        const v = Number(sub && sub[k]);
        if (!isFinite(v) || v <= 0 || !row[k]) continue;
        row[k] = Math.max(0, row[k] - v);
        any = true;
      }
      if (any) await api.storage.local.set({ activity: all });
      return any;
    });
  }

  async function getActivity(opts) {
    const all = (await api.storage.local.get('activity')).activity || {};
    return summarize(all, opts);
  }

  // ---------- words by day ----------
  async function wordStats(opts) {
    opts = opts || {};
    const lang = SL.normLang(opts.lang || (await SL.getSettings()).targetLang || '');
    const got = await api.storage.local.get(['w:' + lang, 'wt:' + lang]);
    const words = got['w:' + lang] || {};
    const times = got['wt:' + lang] || {};
    let known = 0;
    let learning = 0;
    let ignored = 0;
    const byDay = {};
    for (const [w, st] of Object.entries(words)) {
      if (st === 2) known++;
      else if (st === 1) learning++;
      else if (st === 3) ignored++;
      else continue;
      const at = SL.own(times, w);
      if ((st === 1 || st === 2) && at) {
        const d = dayKey(at);
        const row = byDay[d] || (byDay[d] = { known: 0, learning: 0 });
        row[st === 2 ? 'known' : 'learning']++;
      }
    }
    return { lang, known, learning, ignored, total: known + learning + ignored, byDay };
  }

  // ---------- continue watching ----------
  /** A recent entry in its stored shape, or null (pure). */
  function cleanRecent(e, now) {
    if (!e || typeof e !== 'object') return null;
    const url = String(e.url || '');
    if (!/^https?:\/\//i.test(url) || url.length > 2000) return null;
    const num = (v) => {
      const n = Number(v);
      return isFinite(n) && n >= 0 ? Math.round(n * 10) / 10 : 0;
    };
    let thumb = typeof e.thumb === 'string' ? e.thumb : '';
    if (!(/^https:\/\/[^\s"'<>]{1,1000}$/i.test(thumb) || (/^data:image\/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$/.test(thumb) && thumb.length <= THUMB_MAX))) thumb = '';
    return {
      key: SL.videoKey(url),
      url,
      title: String(e.title || '').slice(0, 300),
      site: String(e.site || '').slice(0, 60),
      lang: e.lang ? SL.normLang(e.lang) : '',
      time: num(e.time),
      duration: num(e.duration),
      thumb,
      ...(e.used ? { used: true } : {}),
      ...(isFinite(Number(e.known)) && e.known !== null && e.known !== '' ? { known: Math.max(0, Math.min(100, Math.round(Number(e.known)))) } : {}),
      at: now == null ? Date.now() : now,
    };
  }

  /** Put an entry first, replacing that video's older one; at most RECENT_MAX (pure). */
  function pushRecent(list, entry) {
    const rest = (Array.isArray(list) ? list : []).filter((x) => x && x.key !== entry.key);
    // A new visit without a thumbnail or title keeps the ones seen before.
    const old = (Array.isArray(list) ? list : []).find((x) => x && x.key === entry.key);
    if (old) {
      if (!entry.thumb && old.thumb) entry.thumb = old.thumb;
      if (!entry.title && old.title) entry.title = old.title;
      if (!entry.duration && old.duration) entry.duration = old.duration;
      if (entry.known == null && old.known != null) entry.known = old.known;
    }
    return [entry].concat(rest).slice(0, RECENT_MAX);
  }

  async function readRecent() {
    const r = (await api.storage.local.get('recent')).recent;
    return Array.isArray(r) ? r : [];
  }

  function updateRecent(input) {
    return serial(async () => {
      const entry = cleanRecent(input, Date.now());
      if (!entry) throw new Error('Only videos on the web can be remembered.');
      // Only videos Subling was used on (a lookup, card, bookmark…), now or on an earlier visit;
      // entries from before this rule (every video played) are dropped as the list is written.
      const list = (await readRecent()).filter((x) => x && x.used);
      if (!entry.used && !list.some((x) => x.key === entry.key)) return false;
      entry.used = true;
      await api.storage.local.set({ recent: pushRecent(list, entry) });
      return true;
    });
  }

  /** Continue watching: the videos Subling was used on, newest first. */
  async function listRecent() {
    return (await readRecent()).filter((x) => x && x.used);
  }

  function removeRecent(key) {
    return serial(async () => {
      const list = await readRecent();
      const next = list.filter((x) => x && x.key !== key);
      if (next.length !== list.length) await api.storage.local.set({ recent: next });
      return true;
    });
  }

  // ---------- Anki numbers ----------
  const STATS_TTL = 60000;
  const statsCache = new Map(); // deck -> { at, data }
  const q = (s) => '"' + String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"';

  async function ankiStats(opts) {
    opts = opts || {};
    let deck = 'Subling';
    try {
      const s = await SL.getSettings();
      deck = SL.deckFor(s, opts.lang ? SL.normLang(opts.lang) : s.targetLang);
      const hit = statsCache.get(deck);
      if (hit && Date.now() - hit.at < STATS_TTL) return hit.data;
      const call = (a, p) => SL.anki.call(a, p, s);
      const [byDay, due, fresh, total, made] = await Promise.all([
        call('getNumCardsReviewedByDay'),
        call('findCards', { query: `deck:${q(deck)} is:due` }),
        call('findCards', { query: `deck:${q(deck)} is:new` }),
        call('findCards', { query: `deck:${q(deck)}` }),
        call('findNotes', { query: `note:${q(SL.anki.BUILTIN)}` }),
      ]);
      const reviewsByDay = {};
      for (const row of Array.isArray(byDay) ? byDay : []) {
        if (Array.isArray(row) && /^\d{4}-\d{2}-\d{2}$/.test(row[0]) && Number(row[1]) > 0) reviewsByDay[row[0]] = Number(row[1]);
      }
      const len = (x) => (Array.isArray(x) ? x.length : 0);
      const data = { ok: true, deck, due: len(due), new: len(fresh), total: len(total), madeBySubling: len(made), reviewsByDay };
      statsCache.set(deck, { at: Date.now(), data });
      return data;
    } catch (e) {
      return { ok: false, error: String((e && e.message) || e), deck, due: 0, new: 0, total: 0, madeBySubling: 0, reviewsByDay: {} };
    }
  }

  async function ankiReview(opts) {
    opts = opts || {};
    try {
      const s = await SL.getSettings();
      const deck = String(opts.deck || '').trim() || SL.deckFor(s, s.targetLang);
      await SL.anki.call('guiDeckReview', { name: deck }, s);
      statsCache.clear();
      return { ok: true };
    } catch (e) {
      return { ok: false, error: String((e && e.message) || e) };
    }
  }

  // ---------- update check ----------
  const RELEASES = 'https://api.github.com/repos/dynnx/subling/releases/latest';
  const RELEASES_PAGE = 'https://github.com/dynnx/subling/releases/latest';
  const CHECK_EVERY = 12 * 3600 * 1000;
  const RETRY_AFTER = 3600 * 1000; // after a failed check, unless forced

  /** Compare two versions like 2.1.0 / v2.10.0-beta.1: -1, 0 or 1 (pure). */
  function cmpVersion(a, b) {
    const parse = (v) => {
      const m = /^v?(\d+(?:\.\d+)*)(?:-([0-9A-Za-z.-]+))?/.exec(String(v || '').trim());
      if (!m) return { nums: [0], pre: null };
      return { nums: m[1].split('.').map(Number), pre: m[2] || null };
    };
    const x = parse(a);
    const y = parse(b);
    for (let i = 0; i < Math.max(x.nums.length, y.nums.length); i++) {
      const d = (x.nums[i] || 0) - (y.nums[i] || 0);
      if (d) return d > 0 ? 1 : -1;
    }
    if (x.pre === y.pre) return 0;
    if (!x.pre) return 1; // a release is newer than its pre-releases
    if (!y.pre) return -1;
    const xs = x.pre.split('.');
    const ys = y.pre.split('.');
    for (let i = 0; i < Math.max(xs.length, ys.length); i++) {
      if (xs[i] == null) return -1;
      if (ys[i] == null) return 1;
      const xn = /^\d+$/.test(xs[i]);
      const yn = /^\d+$/.test(ys[i]);
      if (xn && yn && +xs[i] !== +ys[i]) return +xs[i] > +ys[i] ? 1 : -1;
      if (xn !== yn) return xn ? -1 : 1;
      if (xs[i] !== ys[i]) return xs[i] > ys[i] ? 1 : -1;
    }
    return 0;
  }

  function currentVersion() {
    try {
      return api.runtime.getManifest().version;
    } catch {
      return '0.0.0';
    }
  }

  function answer(c) {
    const current = currentVersion();
    const latest = (c && c.latest) || null;
    return {
      current,
      latest,
      available: !!latest && cmpVersion(latest, current) > 0,
      url: (c && c.url) || RELEASES_PAGE,
      notes: (c && c.notes) || '',
      checkedAt: (c && c.checkedAt) || 0,
    };
  }

  async function getUpdates(opts) {
    opts = opts || {};
    const cached = (await api.storage.local.get('updateCheck')).updateCheck || null;
    const now = Date.now();
    if (!opts.force && cached) {
      if (cached.latest && now - (cached.checkedAt || 0) < CHECK_EVERY) return answer(cached);
      if (cached.failedAt && now - cached.failedAt < RETRY_AFTER) return answer(cached);
    }
    try {
      const res = await SL.net.fetchT(RELEASES, { headers: { Accept: 'application/vnd.github+json' }, credentials: 'omit', cache: 'no-store' }, 10000);
      if (!res.ok) throw new Error('HTTP ' + res.status);
      const j = await res.json();
      const tag = String((j && j.tag_name) || '').replace(/^v/i, '');
      if (!/^\d+(\.\d+)*/.test(tag)) throw new Error('No version in the latest release.');
      const html = String((j && j.html_url) || '');
      const fresh = {
        latest: tag,
        url: /^https:\/\/github\.com\//.test(html) ? html : RELEASES_PAGE,
        notes: String((j && j.body) || '').slice(0, 4000),
        checkedAt: now,
      };
      await serial(() => api.storage.local.set({ updateCheck: fresh }));
      return answer(fresh);
    } catch {
      // Offline or GitHub refused: the last good answer, or latest:null when there is none.
      const kept = Object.assign({}, cached || {}, { failedAt: now });
      await serial(() => api.storage.local.set({ updateCheck: kept })).catch(() => {});
      return answer(cached);
    }
  }

  SL.home = {
    COUNTS,
    RECENT_MAX,
    KEEP_DAYS,
    dayKey,
    prevDay,
    lastDays,
    streaks,
    summarize,
    addTo,
    addActivity,
    takeActivity,
    getActivity,
    wordStats,
    cleanRecent,
    pushRecent,
    readRecent,
    updateRecent,
    listRecent,
    removeRecent,
    ankiStats,
    ankiReview,
    cmpVersion,
    getUpdates,
    _clearAnkiCache: () => statsCache.clear(),
  };
})(typeof globalThis !== 'undefined' ? globalThis : self);
