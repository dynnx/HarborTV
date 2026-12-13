/* Subling — Subling's own cards (docs/CARDS.md): a copy of every card you make, with its picture,
 * audio and the video moment, reviewed on a schedule (shared/srs.js). Anki still gets the card
 * when it is set up; these live in Subling either way and sync between devices (no media).
 *
 * storage.local.deck = { [id]: card } — written only here, one change at a time (serial).
 * A card's schedule (srs, intro, suspended) and its text (everything else) each carry the time they
 * last changed (srsAt, editAt), so sync keeps an answer from one device and an edit from another.
 * IndexedDB subling/media: id → { image: 'data:image/jpeg;base64,…'|null, audio: { data, ext }|null }
 * (storage.local['cm:<id>'] holds the image alone where IndexedDB is missing).
 */
(function (g) {
  const SL = (g.SL = g.SL || {});
  const api = () => SL.api;
  const DAY = 864e5;
  const KEEP_TOMBSTONES = 30 * DAY;
  const MAX_CARDS = 20000;
  const LEARN_AHEAD = 20 * 60e3; // learning cards due this soon are shown now (as Anki does)
  const LIM = { title: 300, text: 1000, word: 200, def: 2000, notes: 1000, url: 2000 };

  const num = (v) => (Number.isFinite(+v) ? +v : 0);
  /** A map's own entry only ("constructor" and the like are not cards), never "__proto__". */
  const own = (o, k) => (o != null && k !== '__proto__' && Object.prototype.hasOwnProperty.call(o, k) ? o[k] : undefined);
  const str = (v, max) => (typeof v === 'string' ? v : v == null ? '' : String(v)).slice(0, max);

  /** HTML (a dictionary definition) to plain text with line breaks. */
  function plain(html) {
    return String(html || '')
      .replace(/<(br|\/p|\/li|\/div|\/h\d|\/tr)\b[^>]*>/gi, '\n')
      .replace(/<li\b[^>]*>/gi, '• ')
      .replace(/<[^>]+>/g, '')
      .replace(/&nbsp;/g, ' ')
      .replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>')
      .replace(/&quot;/g, '"')
      .replace(/&#39;|&apos;/g, "'")
      .replace(/&amp;/g, '&')
      .replace(/[ \t]+\n/g, '\n')
      .replace(/\n{3,}/g, '\n\n')
      .trim();
  }

  /** Same card made twice (same word, line and moment) is one card. */
  function cardId(c) {
    const key = c.key || (c.url ? SL.videoKey(c.url) : '');
    const x = [SL.normLang(c.lang || ''), String(c.word || '').toLocaleLowerCase(), String(c.sentence || '').trim(), key, Math.round(num(c.time) * 10)].join('|');
    return (SL.hash(x) + SL.hash(x + '#')).slice(0, 20);
  }

  /** A card in its stored and synced shape, or null if it can't be read. */
  function clean(c) {
    if (!c || typeof c !== 'object' || typeof c.id !== 'string' || !c.id || c.id.length > 64) return null;
    const updated = num(c.updated) || num(c.ts);
    if (c.deleted) return { id: c.id, updated, deleted: true };
    const sentence = str(c.sentence, LIM.text);
    const word = str(c.word, LIM.word);
    if (!sentence && !word) return null;
    let url = str(c.url, LIM.url);
    if (url && !/^https?:\/\//i.test(url)) url = '';
    const out = {
      id: c.id,
      ts: num(c.ts) || updated,
      updated,
      lang: SL.normLang(str(c.lang, 20)) || '',
      word,
      reading: str(c.reading, LIM.word),
      sentence,
      sentenceTranslation: str(c.sentenceTranslation, LIM.text),
      wordTranslation: str(c.wordTranslation, LIM.word * 2),
      definition: str(c.definition, LIM.def),
      notes: str(c.notes, LIM.notes),
      title: str(c.title, LIM.title),
      url,
      key: str(c.key, 300) || (url ? SL.videoKey(url) : ''),
      site: str(c.site, 40),
      time: c.time == null || !Number.isFinite(+c.time) ? null : Math.max(0, +c.time),
      end: c.end == null || !Number.isFinite(+c.end) ? null : Math.max(0, +c.end),
      media: { image: !!(c.media && c.media.image), audio: !!(c.media && c.media.audio) },
      intro: /^\d{4}-\d\d-\d\d$/.test(c.intro || '') ? c.intro : '',
      suspended: !!c.suspended,
      srs: SL.srs.clean(c.srs),
      // Older copies of Subling keep neither: both parts changed when the card did.
      srsAt: num(c.srsAt) || updated,
      editAt: num(c.editAt) || updated,
    };
    return out;
  }

  /** Which of two entries wins as a whole: newer `updated`; on a tie a removal, then the larger JSON (stable). */
  function pick(a, b) {
    if (!a) return b || null;
    if (!b) return a;
    if (a.updated !== b.updated) return a.updated > b.updated ? a : b;
    if (!!a.deleted !== !!b.deleted) return a.deleted ? a : b;
    const sa = JSON.stringify(sortKeys(a));
    const sb = JSON.stringify(sortKeys(b));
    return sa >= sb ? a : b;
  }
  function sortKeys(v) {
    if (Array.isArray(v)) return v.map(sortKeys);
    if (v && typeof v === 'object') return Object.fromEntries(Object.keys(v).sort().map((k) => [k, sortKeys(v[k])]));
    return v;
  }

  // The two parts of a card that change on their own: answering it, and editing it.
  const SRS_KEYS = ['srs', 'intro', 'suspended'];
  const PART = { srsAt: SRS_KEYS, editAt: null }; // editAt: every other field
  function partOf(c, at) {
    const keys = PART[at] || Object.keys(c).filter((k) => !SRS_KEYS.includes(k) && !(k in PART) && k !== 'updated');
    return JSON.stringify(sortKeys(Object.fromEntries(keys.map((k) => [k, c[k]]))));
  }
  function newerPart(a, b, at) {
    if (a[at] !== b[at]) return a[at] > b[at] ? a : b;
    const pa = partOf(a, at);
    const pb = partOf(b, at);
    return pa === pb ? pick(a, b) : pa > pb ? a : b;
  }
  /** Two copies of a card (cleaned): a removal against a change goes by `updated` as a whole; two
   *  live copies keep the newer schedule and the newer text, wherever each was made. A copy put
   *  together from both is newer than either, so older copies of Subling (which take the newer
   *  entry whole) take it too. */
  function mergeCard(a, b) {
    if (!a || !b || a.deleted || b.deleted) return pick(a, b);
    const s = newerPart(a, b, 'srsAt');
    const t = newerPart(a, b, 'editAt');
    if (s === t) return s;
    const out = Object.assign({}, t);
    for (const k of SRS_KEYS) out[k] = s[k];
    out.srsAt = s.srsAt;
    out.updated = Math.max(a.updated, b.updated) + 1;
    return out;
  }

  /** Merge two { id: card } maps (raw); tombstones older than 30 days are dropped. */
  function mergeMaps(a, b, now = Date.now()) {
    const out = {};
    for (const id of new Set([...Object.keys(a || {}), ...Object.keys(b || {})])) {
      const e = mergeCard(clean(own(a, id)), clean(own(b, id)));
      if (!e || e.id !== id) continue;
      if (e.deleted && e.updated < now - KEEP_TOMBSTONES) continue;
      out[id] = e;
    }
    return out;
  }

  // ---------------------------------------------------------------- storage
  let chain = Promise.resolve();
  function serial(fn) {
    const p = chain.then(fn, fn);
    chain = p.catch(() => {});
    return p;
  }
  async function read() {
    return (await api().storage.local.get('deck')).deck || {};
  }
  let syncWritten = null; // what applySync last wrote, so sync doesn't schedule itself again
  async function write(all, bySync) {
    syncWritten = bySync ? JSON.stringify(all) : null;
    await api().storage.local.set({ deck: all });
  }
  function changed(ids) {
    const m = { type: 'cards.changed', ids: ids || null };
    try {
      Promise.resolve(api().runtime.sendMessage(m)).catch(() => {});
    } catch {}
  }

  // ---- media (IndexedDB 'media', opened by bg/dict.js as SL.idb)
  async function mediaDb() {
    return SL.idb ? SL.idb() : null;
  }
  async function putMedia(id, m) {
    const db = await mediaDb();
    if (db) {
      return new Promise((resolve) => {
        try {
          const tx = db.transaction('media', 'readwrite');
          tx.objectStore('media').put(m, id);
          tx.oncomplete = () => resolve(true);
          tx.onerror = () => resolve(false);
        } catch {
          resolve(false);
        }
      });
    }
    // No IndexedDB: keep a small picture only.
    if (m.image && m.image.length <= 120000) await api().storage.local.set({ ['cm:' + id]: { image: m.image, audio: null } });
    return true;
  }
  async function getMedia(id) {
    const db = await mediaDb();
    if (db) {
      const r = await new Promise((resolve) => {
        try {
          const q = db.transaction('media', 'readonly').objectStore('media').get(id);
          q.onsuccess = () => resolve(q.result || null);
          q.onerror = () => resolve(null);
        } catch {
          resolve(null);
        }
      });
      if (r) return Object.assign({}, r, { image: imageUrl(r.image) || null });
    }
    return (await api().storage.local.get('cm:' + id))['cm:' + id] || null;
  }
  async function dropMedia(id) {
    const db = await mediaDb();
    if (db) {
      await new Promise((resolve) => {
        try {
          const tx = db.transaction('media', 'readwrite');
          tx.objectStore('media').delete(id);
          tx.oncomplete = tx.onerror = () => resolve();
        } catch {
          resolve();
        }
      });
    }
    try {
      await api().storage.local.remove('cm:' + id);
    } catch {}
  }

  // ---------------------------------------------------------------- cards
  /** A card from an anki.add note payload (content/card.js, player.js, library.js). */
  function fromNote(p, now = Date.now()) {
    const lang = SL.normLang(p.lang || '');
    const url = /^https?:\/\//i.test(p.url || '') ? String(p.url) : '';
    const c = {
      lang,
      word: String(p.word || '').trim(),
      reading: p.reading || '',
      sentence: String(p.sentence || '').replace(/\s+/g, ' ').trim(),
      sentenceTranslation: p.sentenceTranslation || '',
      wordTranslation: p.wordTranslation || '',
      definition: p.definitionHtml ? plain(p.definitionHtml) : plain(p.definition || ''),
      notes: p.notes || '',
      title: p.title || '',
      url,
      key: url ? SL.videoKey(url) : '',
      site: p.site || siteOf(url),
      time: p.time == null || !isFinite(p.time) ? null : +p.time,
      end: p.end == null || !isFinite(p.end) ? null : +p.end,
      ts: now,
      updated: now,
      media: { image: !!p.image, audio: !!(p.audio && p.audio.data) },
      srs: SL.srs.fresh(),
    };
    c.id = cardId(c);
    return c;
  }
  function siteOf(url) {
    try {
      const h = new URL(url).hostname.replace(/^www\.|^m\./, '');
      if (!h.includes('.') || /^[\d.]+$|^\[/.test(h)) return ''; // localhost, an IP address
      return h.split('.').slice(-2, -1)[0] || h;
    } catch {
      return '';
    }
  }
  /** Screenshots come as bare base64 JPEG (content/player.js); keep a data URL. */
  function imageUrl(v) {
    if (!v || typeof v !== 'string') return '';
    return /^data:image\//.test(v) ? v : /^[A-Za-z0-9+/=\s]+$/.test(v.slice(0, 200)) ? 'data:image/jpeg;base64,' + v : '';
  }

  /** Save a card made from a note. The same card made again keeps its schedule and gets the new
   *  text and media. Returns the stored card. */
  function add(payload) {
    return serial(async () => {
      const now = Date.now();
      const c = fromNote(payload || {}, now);
      if (!c.sentence && !c.word) throw new Error('Nothing to save on this card.');
      const all = await read();
      const old = clean(all[c.id]);
      c.srsAt = c.editAt = now;
      if (old && !old.deleted) {
        c.ts = old.ts;
        c.srs = old.srs;
        c.intro = old.intro;
        c.suspended = old.suspended;
        c.srsAt = old.srsAt;
        c.updated = c.editAt = Math.max(now, old.updated + 1);
        // Keep what the old card had and this one lacks.
        for (const k of ['sentenceTranslation', 'wordTranslation', 'definition', 'reading', 'notes', 'title']) if (!c[k] && old[k]) c[k] = old[k];
        c.media = { image: c.media.image || old.media.image, audio: c.media.audio || old.media.audio };
      }
      const stored = clean(c);
      all[c.id] = stored;
      trim(all, now);
      await write(all);
      if (payload.image || (payload.audio && payload.audio.data)) {
        const prev = old && !old.deleted ? (await getMedia(c.id)) || {} : {};
        await putMedia(c.id, {
          image: imageUrl(payload.image) || prev.image || null,
          audio: payload.audio && payload.audio.data ? { data: payload.audio.data, ext: payload.audio.ext || 'webm' } : prev.audio || null,
        });
      }
      changed([c.id]);
      return stored;
    });
  }

  function trim(all, now) {
    for (const [id, c] of Object.entries(all)) if (c && c.deleted && num(c.updated) < now - KEEP_TOMBSTONES) delete all[id];
    const live = Object.values(all).filter((c) => c && !c.deleted);
    if (live.length <= MAX_CARDS) return;
    live.sort((a, b) => a.ts - b.ts);
    for (const c of live.slice(0, live.length - MAX_CARDS)) all[c.id] = { id: c.id, updated: now, deleted: true };
  }

  async function list(opts = {}) {
    const all = await read();
    const lang = opts.lang ? SL.normLang(opts.lang) : '';
    const out = [];
    for (const raw of Object.values(all)) {
      const c = clean(raw);
      if (!c || c.deleted || (lang && c.lang !== lang)) continue;
      out.push(c);
    }
    return out.sort((a, b) => b.ts - a.ts || (a.id < b.id ? -1 : 1));
  }

  async function get(id) {
    const c = clean((await read())[id]);
    return c && !c.deleted ? c : null;
  }

  /** Change a card. patch may hold text fields, suspended, or srs (a whole schedule, e.g. Undo). */
  function update(id, patch) {
    return serial(async () => {
      const all = await read();
      const c = clean(all[id]);
      if (!c || c.deleted) throw new Error('This card was removed.');
      const p = patch || {};
      const before = { text: partOf(c, 'editAt'), srs: partOf(c, 'srsAt') };
      for (const k of ['word', 'reading', 'sentence', 'sentenceTranslation', 'wordTranslation', 'definition', 'notes']) if (typeof p[k] === 'string') c[k] = p[k];
      if (typeof p.suspended === 'boolean') c.suspended = p.suspended;
      if (p.srs) c.srs = SL.srs.clean(p.srs);
      if ('intro' in p) c.intro = typeof p.intro === 'string' ? p.intro : '';
      if (p.reset) {
        c.srs = SL.srs.fresh();
        c.intro = '';
      }
      c.updated = Math.max(Date.now(), c.updated + 1);
      if (partOf(c, 'editAt') !== before.text) c.editAt = c.updated;
      if (partOf(c, 'srsAt') !== before.srs) c.srsAt = c.updated;
      const stored = clean(c);
      if (!stored) throw new Error('A card needs a word or a sentence.');
      all[id] = stored;
      await write(all);
      changed([id]);
      return stored;
    });
  }

  /** A card forgotten this many times is paused as hard to remember (then again every 4 more). */
  const LEECH = 8;
  /** Answer a card in review. Returns { card, prev, leech } (prev = what Undo puts back; leech: the
   *  card was just paused because it keeps being forgotten). */
  function grade(id, gradeN, now = Date.now()) {
    return serial(async () => {
      const all = await read();
      const c = clean(all[id]);
      if (!c || c.deleted) throw new Error('This card was removed.');
      const prev = { srs: c.srs, intro: c.intro, suspended: c.suspended };
      if (c.srs.state === 'new' && !c.intro) c.intro = SL.srs.studyDay(now);
      const st = SL.getSettings ? await SL.getSettings().catch(() => ({})) : {};
      c.srs = SL.srs.next(c.srs, gradeN, now, { retain: st.cardsRetain, id });
      const lapsed = c.srs.lapses > prev.srs.lapses;
      const leech = lapsed && c.srs.lapses >= LEECH && (c.srs.lapses - LEECH) % 4 === 0 && st.cardsLeech !== false;
      if (leech) c.suspended = true;
      c.updated = c.srsAt = Math.max(now, c.updated + 1);
      all[id] = clean(c);
      await write(all);
      if (SL.home && SL.home.addActivity) SL.home.addActivity(c.lang, prev.srs.state === 'review' ? { reviews: 1, recalled: gradeN > 1 ? 1 : 0, forgot: gradeN === 1 ? 1 : 0 } : { reviews: 1 }).catch(() => {});
      changed([id]);
      return { card: all[id], prev, leech };
    });
  }

  function remove(id) {
    return serial(async () => {
      const all = await read();
      if (!all[id] || all[id].deleted) return false;
      all[id] = { id, updated: Math.max(Date.now(), num(all[id].updated) + 1), deleted: true };
      await write(all);
      await dropMedia(id);
      changed([id]);
      return true;
    });
  }

  /** What to study now for a language: { learning, review, fresh } ids in order, and counts. */
  async function queue(opts = {}) {
    const now = opts.now || Date.now();
    const s = opts.settings || (SL.getSettings ? await SL.getSettings() : {});
    const lang = SL.normLang(opts.lang || s.targetLang || '');
    const newLimit = Math.max(0, Math.round(num(s.cardsNewPerDay != null ? s.cardsNewPerDay : 20)));
    const today = SL.srs.studyDay(now);
    const end = SL.srs.dayEnd(now);
    const cards = (await list({ lang })).filter((c) => !c.suspended);
    const learning = [];
    const review = [];
    const fresh = [];
    let newToday = 0;
    let nextDue = 0;
    for (const c of cards) {
      if (c.intro === today) newToday++;
      const st = c.srs.state;
      if (st === 'new') fresh.push(c);
      else if (st === 'learning' || st === 'relearning') {
        if (c.srs.due <= now + LEARN_AHEAD) learning.push(c);
        else nextDue = nextDue ? Math.min(nextDue, c.srs.due) : c.srs.due;
      } else if (c.srs.due < end) review.push(c);
      else nextDue = nextDue ? Math.min(nextDue, c.srs.due) : c.srs.due;
    }
    learning.sort((a, b) => a.srs.due - b.srs.due);
    review.sort((a, b) => a.srs.due - b.srs.due || a.ts - b.ts);
    fresh.sort((a, b) => a.ts - b.ts); // oldest first, as made
    const newLeft = Math.max(0, newLimit - newToday);
    const freshToday = fresh.slice(0, newLeft);
    return {
      lang,
      today,
      learning: learning.map((c) => c.id),
      review: review.map((c) => c.id),
      fresh: freshToday.map((c) => c.id),
      counts: {
        total: cards.length,
        learning: learning.length,
        review: review.length,
        fresh: freshToday.length,
        newTotal: fresh.length,
        newToday,
        newLimit,
        due: learning.length + review.length + freshToday.length,
      },
      nextDue: fresh.length > freshToday.length ? Math.min(nextDue || end, end) : nextDue,
    };
  }

  /** Counts for every language with cards: { lang: { total, due } } (home base, iPhone tab). */
  async function summary() {
    const s = SL.getSettings ? await SL.getSettings() : {};
    const langs = [...new Set((await list()).map((c) => c.lang))];
    const out = {};
    for (const l of langs) {
      const q = await queue({ lang: l, settings: s });
      out[l] = { total: q.counts.total, due: q.counts.due, nextDue: q.nextDue };
    }
    return out;
  }

  // ---- sync (bg/sync.js): the stored map in, the merged map back
  async function forSync() {
    const all = await read();
    const out = {};
    for (const [id, raw] of Object.entries(all)) {
      const c = clean(raw);
      if (c && c.id === id) out[id] = c;
    }
    return out;
  }
  /** Write a merged map where it differs from what is stored now (a card answered during the sync
   *  stays, because the merge runs again against the stored copy). Returns how many changed here. */
  function applySync(merged) {
    return serial(async () => {
      const cur = await read();
      const next = Object.assign({}, cur);
      const ids = [];
      for (const [id, raw] of Object.entries(merged || {})) {
        const c = clean(own(cur, id));
        const w = mergeCard(c, clean(raw));
        if (!w || w === c || (c && JSON.stringify(sortKeys(w)) === JSON.stringify(sortKeys(c)))) continue;
        next[id] = w;
        ids.push(id);
        if (w.deleted) await dropMedia(id);
      }
      const now = Date.now();
      for (const [id, c] of Object.entries(cur)) if (c && c.deleted && num(c.updated) < now - KEEP_TOMBSTONES) delete next[id];
      if (!ids.length && Object.keys(next).length === Object.keys(cur).length) return 0;
      await write(next, true);
      if (ids.length) changed(ids);
      return ids.length;
    });
  }
  /** Cards from a backup file: a card not here (or removed here) comes back, newer than its removal
   *  so sync brings it back everywhere; a card here too keeps the newer schedule and the newer
   *  text of the two. Nothing here is removed. Returns how many changed. */
  function restore(map) {
    return serial(async () => {
      const cur = await read();
      const now = Date.now();
      const ids = [];
      for (const [id, raw] of Object.entries(map || {})) {
        const b = clean(raw);
        if (!b || b.id !== id || b.deleted) continue;
        const c = clean(cur[id]);
        const w = !c || c.deleted ? Object.assign({}, b, { updated: Math.max(now, c ? c.updated + 1 : 0) }) : mergeCard(c, b);
        if (c && JSON.stringify(sortKeys(w)) === JSON.stringify(sortKeys(c))) continue;
        cur[id] = w;
        ids.push(id);
      }
      if (!ids.length) return 0;
      trim(cur, now);
      await write(cur);
      changed(ids);
      return ids.length;
    });
  }

  /** Was this storage change written by applySync (so it needs no sync of its own)? */
  function fromSync(newValue) {
    const mine = syncWritten != null && syncWritten === JSON.stringify(newValue || {});
    syncWritten = null;
    return mine;
  }

  /** Ids of cards whose video moment is on YouTube: the id for an embedded clip. */
  function youtubeId(c) {
    const k = String((c && c.key) || '');
    return k.startsWith('yt:') ? k.slice(3) : '';
  }

  SL.cards = {
    KEEP_TOMBSTONES, LEARN_AHEAD,
    plain, cardId, clean, pick, mergeCard, mergeMaps, fromNote,
    add, list, get, update, grade, remove, queue, summary, LEECH,
    getMedia, putMedia, dropMedia,
    forSync, applySync, fromSync, restore, youtubeId,
  };
})(typeof globalThis !== 'undefined' ? globalThis : self);
