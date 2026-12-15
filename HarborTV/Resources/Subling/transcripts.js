/* Subling — the text of streams: subtitles made from the sound (docs/MADE-SUBTITLES.md) are kept, with
 * their translations, so a stream can be read and searched after it is over (Library → History).
 * On this computer only: never synced, not in a backup file. The oldest go when there are too many.
 *
 * storage.local transcripts = [{ id, key, title, name, url, lang, native, live, at, end, n, size, from, parts }],
 * the newest first; tr:<id>:<part> = lines [[seconds from the start, length, text, translation], …],
 * PART a part, so a long stream rewrites only its last part. Written by the background alone
 * (messages transcript.*), from what the player's Scribe sends.
 */
(function (g) {
  const SL = (g.SL = g.SL || {});
  const PART = 300; // lines a part
  const KEEP = 20; // streams kept
  const MAX = 6e6; // characters kept in all
  const ONE = 3e6; // and of one stream: past it, its beginning goes
  const RESUME = 30 * 60000; // the same channel again within this: the same stream goes on

  const partKey = (id, i) => `tr:${id}:${i}`;

  /**
   * What to remove so that the list keeps within its limits: { list, gone: storage keys }. `active`:
   * the stream being written now, which is never removed whole, only its beginning when it is too long.
   */
  function prune(list, active, lim = {}) {
    const keep = lim.keep || KEEP;
    const max = lim.max || MAX;
    const one = lim.one || ONE;
    const gone = [];
    const out = [];
    let total = 0;
    const order = list.slice().sort((a, b) => (b.id === active) - (a.id === active) || b.end - a.end);
    for (const e0 of order) {
      const e = Object.assign({}, e0, { sizes: (e0.sizes || []).slice() });
      // (its last part always stays)
      while (e.from < e.parts - 1 && e.size > one) {
        gone.push(partKey(e.id, e.from));
        e.size -= e.sizes[e.from] || 0;
        e.sizes[e.from] = 0;
        e.from++;
      }
      if (e.id !== active && (out.length >= keep || total + e.size > max)) {
        for (let i = e.from; i < e.parts; i++) gone.push(partKey(e.id, i));
        continue;
      }
      total += e.size;
      out.push(e);
    }
    out.sort((a, b) => b.end - a.end);
    return { list: out, gone };
  }

  const local = () => SL.api.storage.local;
  const read = async () => {
    const l = (await local().get('transcripts')).transcripts;
    return Array.isArray(l) ? l.filter((e) => e && e.id) : [];
  };
  let chain = Promise.resolve();
  const serial = (fn) => {
    const p = chain.then(fn, fn);
    chain = p.catch(() => {});
    return p;
  };
  const str = (v, n) => String(v == null ? '' : v).slice(0, n);
  const num = (v) => (isFinite(+v) ? +v : 0);

  const Transcripts = {
    PART,
    list: read,

    /** Every line of a kept stream. */
    async lines(e) {
      const keys = [];
      for (let i = e.from || 0; i < e.parts; i++) keys.push(partKey(e.id, i));
      const got = keys.length ? await local().get(keys) : {};
      return keys.flatMap((k) => (Array.isArray(got[k]) ? got[k] : []));
    },

    /**
     * (background) Keep what is new: m = { id, meta, parts: { i: lines }, count: parts in all, again }.
     * Returns { gone: true } when the stream was removed from the list meanwhile (again: it was there).
     */
    save: (m) =>
      serial(async () => {
        const id = str(m.id, 40);
        if (!/^[\w-]+$/.test(id)) throw new Error('Not a transcript');
        const list = await read();
        const old = list.find((e) => e.id === id);
        if (!old && m.again) return { gone: true };
        const x = m.meta || {};
        const e = old || { id, from: 0, sizes: [] };
        Object.assign(e, {
          key: str(x.key, 300),
          title: str(x.title, 300),
          name: str(x.name, 100),
          url: /^https?:/.test(x.url || '') ? str(x.url, 500) : '',
          lang: str(x.lang, 12),
          native: str(x.native, 12),
          live: !!x.live,
          at: num(x.at),
          end: num(x.end),
          n: num(x.n),
          parts: Math.max(1, Math.min(2000, num(m.count))),
        });
        const put = {};
        for (const [i, lines] of Object.entries(m.parts || {})) {
          if (!/^\d+$/.test(i) || +i >= e.parts || +i < e.from || !Array.isArray(lines)) continue;
          const l = lines.slice(0, PART).map((r) => [num(r[0]), num(r[1]), str(r[2], 1000), str(r[3], 1500)]);
          put[partKey(id, i)] = l;
          e.sizes[+i] = l.reduce((s, r) => s + r[2].length + r[3].length + 20, 0);
        }
        for (let i = 0; i < e.parts; i++) e.sizes[i] = e.sizes[i] || 0;
        e.size = e.sizes.reduce((a, b) => a + b, 0);
        const p = prune(old ? list : [e, ...list], id);
        put.transcripts = p.list;
        for (const k of p.gone) delete put[k];
        await local().set(put);
        if (p.gone.length) await local().remove(p.gone);
        return { ok: true };
      }),

    /** (background) What may go on: the same stream a moment ago, or the same video whenever it was. */
    async last(key, lang, live) {
      const e = (await read()).find((x) => x.live === !!live && x.key === key && x.lang === lang && (!live || Date.now() - x.end < RESUME));
      return e ? { id: e.id, at: e.at, lines: await this.lines(e), from: e.from } : null;
    },

    /** (background) Remove one, or all of them (no id). */
    remove: (id) =>
      serial(async () => {
        const list = await read();
        const out = id ? list.filter((e) => e.id !== id) : [];
        const keys = list.filter((e) => !out.includes(e)).flatMap((e) => Array.from({ length: e.parts }, (_, i) => partKey(e.id, i)));
        await local().set({ transcripts: out });
        if (keys.length) await local().remove(keys);
        return true;
      }),

    /**
     * Lines as a file: 'srt', 'vtt' or 'txt', with the translations under the lines (tr: false
     * leaves them out). A line never runs into the next one.
     */
    file(lines, format, tr = true) {
      const L = lines.filter((l) => l[2]).sort((a, b) => a[0] - b[0]);
      const pad = (n, w = 2) => String(n).padStart(w, '0');
      const clock = (s, ms) => {
        const m = Math.max(0, Math.round(s * 1000));
        const hms = `${pad(Math.floor(m / 3600000))}:${pad(Math.floor(m / 60000) % 60)}:${pad(Math.floor(m / 1000) % 60)}`;
        return ms ? `${hms}${ms}${pad(m % 1000, 3)}` : hms;
      };
      // (a blank line would end the subtitle)
      const flat = (t) => String(t).replace(/\s*\n\s*/g, ' ').trim();
      const both = (l) => flat(l[2]) + (tr && l[3] ? '\n' + flat(l[3]) : '');
      if (format === 'txt') return L.map((l) => `[${clock(l[0])}] ${both(l).replace('\n', '\n           ')}`).join('\n') + '\n';
      const out = L.map((l, i) => {
        const next = L[i + 1];
        let end = l[0] + Math.max(0.5, l[1]);
        if (next && next[0] > l[0]) end = Math.min(end, next[0]);
        const sep = format === 'vtt' ? '.' : ',';
        const text = format === 'vtt' ? both(l).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;') : both(l);
        return `${format === 'vtt' ? '' : i + 1 + '\n'}${clock(l[0], sep)} --> ${clock(end, sep)}\n${text}\n`;
      });
      return (format === 'vtt' ? 'WEBVTT\n\n' : '') + out.join('\n');
    },
    /** A file name for it. */
    fileName: (title, lang, format) => (str(title, 200).replace(/[\\/:*?"<>|\s]+/g, ' ').trim().slice(0, 80) || 'subtitles') + '.' + (lang || 'xx') + '.' + format,
    prune,
  };

  /**
   * Writes down one track's lines while they are made. A live stream's own clock starts again after
   * a pause, so its lines are timed by the clock on the wall, from when the first was said.
   * o: { live, time: () => the video's time, text: (cue) => string, translation: (cue) => string,
   *      meta: () => ({ key, title, … }), send: (type, data) => Promise }
   */
  class Scribe {
    constructor(track, o) {
      Object.assign(this, o);
      this.track = track;
      this.rows = new Map(); // cue -> its line
      this.before = []; // lines from earlier (the page was loaded again)
      this.skip = new Set(); // cues of a transcript that was removed: not written again
      this.sent = []; // what each part looked like when it was last sent
      this.fresh();
    }
    fresh() {
      this.id = Date.now().toString(36) + Math.random().toString(36).slice(2, 7);
      this.at = 0;
      this.saved = false;
      this.sent = [];
    }

    /** New lines: note when they were said. */
    see() {
      const now = Date.now();
      const t = this.time();
      const c = this.track.cues;
      let prev = null;
      // (only the last ones can be new, or put in between)
      for (let i = Math.max(0, c.length - 40); i < c.length; i++) {
        const x = c[i];
        if (x.draft || this.skip.has(x)) continue;
        let r = this.rows.get(x);
        if (!r) {
          this.rows.set(x, (r = [0, 0, '', '']));
          const ago = t - x.start;
          const p = prev && this.rows.get(prev);
          r.w = !this.live ? 0 : ago >= 0 && ago < 120 ? now - ago * 1000 : p ? p.w + (x.start - prev.start) * 1000 : now;
        }
        prev = x;
      }
      if (this.live && !this.at && prev) this.at = Math.min(...[...this.rows.values()].map((r) => r.w));
      if (!this.at) this.at = now;
    }

    /** When a live line was said (ms), or 0. */
    said(cue) {
      const r = this.rows.get(cue);
      return (r && r.w) || 0;
    }

    /** The lines so far, in order. */
    lines() {
      this.see();
      let out = this.live ? this.before.slice() : [];
      for (const c of this.track.cues) {
        if (c.draft || !isFinite(c.end) || this.skip.has(c)) continue;
        let r = this.rows.get(c);
        if (!r) this.rows.set(c, (r = [0, 0, '', '']));
        const t = this.live ? ((r.w || this.at) - this.at) / 1000 : c.start;
        r[0] = Math.max(0, Math.round(t * 10) / 10);
        r[1] = Math.round((c.end - c.start) * 10) / 10;
        r[2] = this.text(c).replace(/\s*\n\s*/g, ' ').trim();
        r[3] = (this.translation(c) || r[3] || '').replace(/\s*\n\s*/g, ' ').trim();
        if (r[2]) out.push(r);
      }
      if (!this.live && this.before.length) {
        // A video listened to before: its older lines stay where it wasn't listened to again.
        let i = 0;
        const old = this.before.filter((r) => {
          while (i < out.length && out[i][0] + out[i][1] <= r[0]) i++;
          return !(out[i] && out[i][0] < r[0] + r[1]);
        });
        out = old.concat(out).sort((a, b) => a[0] - b[0]);
      }
      return out;
    }

    /** The same stream a moment ago (the page was loaded again): its lines come first. */
    async resume() {
      if (this.asked) return;
      this.asked = true;
      const m = this.meta();
      const r = await this.send('transcript.last', { key: m.key, lang: m.lang, live: this.live }).catch(() => null);
      // (one with its beginning dropped is too long to go on with)
      if (!r || this.saved || !r.lines.length || r.from) return;
      this.id = r.id;
      this.at = r.at;
      this.before = r.lines;
      this.saved = true;
    }

    /** Keep what is new. Called every now and then, and when the page goes. */
    async save() {
      if (this.busy || !this.track.cues.some((c) => !c.draft && !this.skip.has(c))) return false;
      this.busy = true;
      try {
        await this.resume();
        const all = this.lines();
        if (!all.length) return false;
        const count = Math.ceil(all.length / PART);
        const parts = {};
        const look = [];
        for (let i = 0; i < count; i++) {
          const l = all.slice(i * PART, (i + 1) * PART);
          // Changed since? (lengths are enough: a correction or a translation changes them, nearly always)
          look[i] = l.length + ':' + l.reduce((h, r) => (h * 31 + r[0] * 10 + r[2].length * 7 + r[3].length + (r[2].charCodeAt(r[2].length >> 1) || 0)) % 1e9, 7);
          if (look[i] !== this.sent[i]) parts[i] = l.map((r) => [r[0], r[1], r[2], r[3]]);
        }
        if (!Object.keys(parts).length && this.saved) return true;
        const last = all[all.length - 1];
        const meta = Object.assign(this.meta(), { live: this.live, at: this.at, n: all.length, end: this.live ? this.at + (last[0] + last[1]) * 1000 : Date.now() });
        const r = await this.send('transcript.save', { id: this.id, meta, parts, count, again: this.saved });
        if (r && r.gone) {
          // Removed from the list while it was being written: what comes now is a new one.
          for (const c of this.track.cues) if (!c.draft) this.skip.add(c);
          this.before = [];
          this.rows.clear();
          this.fresh();
          return false;
        }
        this.saved = true;
        this.sent = look;
        return true;
      } catch {
        return false;
      } finally {
        this.busy = false;
      }
    }
  }

  SL.Transcripts = Transcripts;
  SL.Scribe = Scribe;
})(typeof globalThis !== 'undefined' ? globalThis : self);
