/* HarborTV: the browser parts Subling's background code needs, for a bare JavaScriptCore context.
 * The other files in this folder are Subling 2.81.0's own, unchanged (MIT, see LICENSE).
 * `__native` comes from Swift (SublingEngine.swift): fetch, timer, storage, segments, done, log. */
(function (G) {
  'use strict';
  const N = G.__native;
  G.self = G;
  G.navigator = { language: N.language(), userAgent: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15' };
  const say = (...a) => N.log(a.map((x) => (x && x.stack ? x.message + '\n' + x.stack : typeof x === 'string' ? x : JSON.stringify(x))).join(' '));
  G.console = { log() {}, info() {}, debug() {}, warn: say, error: say };

  // ---------------------------------------------------------------- timers
  let nextTimer = 0;
  const timers = new Map();
  const arm = (f, ms, args, every) => {
    const id = ++nextTimer;
    timers.set(id, { f, args, every: every ? Math.max(10, +ms || 0) : 0 });
    N.timer(id, Math.max(0, +ms || 0));
    return id;
  };
  G.setTimeout = (f, ms, ...args) => arm(f, ms, args, false);
  G.setInterval = (f, ms, ...args) => arm(f, ms, args, true);
  G.clearTimeout = G.clearInterval = (id) => void timers.delete(id);

  // ---------------------------------------------------------------- text
  G.TextEncoder = class {
    encode(s) {
      const bin = unescape(encodeURIComponent(String(s == null ? '' : s).toWellFormed()));
      const out = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
      return out;
    }
  };
  const A = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  G.btoa = (s) => {
    s = String(s);
    const out = [];
    for (let i = 0; i < s.length; i += 3) {
      const a = s.charCodeAt(i), b = s.charCodeAt(i + 1), c = s.charCodeAt(i + 2);
      out.push(A[a >> 2], A[((a & 3) << 4) | (b >> 4)], i + 1 < s.length ? A[((b & 15) << 2) | (c >> 6)] : '=', i + 2 < s.length ? A[c & 63] : '=');
    }
    return out.join('');
  };
  const bytesOf = (b64) => {
    const clean = b64.replace(/[^A-Za-z0-9+/]/g, '');
    const out = new Uint8Array(Math.floor((clean.length * 3) / 4));
    let n = 0, bits = 0, have = 0;
    for (let i = 0; i < clean.length; i++) {
      bits = (bits << 6) | A.indexOf(clean[i]);
      have += 6;
      if (have >= 8) {
        have -= 8;
        out[n++] = (bits >> have) & 255;
      }
    }
    return out.subarray(0, n);
  };

  // Words of Chinese, Japanese, Thai…: for a JavaScriptCore without Intl.Segmenter, Apple's own word breaks.
  if (typeof Intl === 'undefined' || !Intl.Segmenter) {
    const Segmenter = class {
      constructor(locale, o) {
        this.locale = String([].concat(locale)[0] || 'en');
        this.granularity = (o && o.granularity) || 'grapheme';
      }
      segment(text) {
        const input = String(text);
        const ends = JSON.parse(N.segments(input, this.locale, this.granularity));
        const out = [];
        for (let i = 0, at = 0; i < ends.length; at = ends[i], i += 2) {
          const s = { segment: input.slice(at, ends[i]), index: at, input };
          if (this.granularity === 'word') s.isWordLike = !!ends[i + 1];
          out.push(s);
        }
        return out;
      }
    };
    if (typeof Intl === 'undefined') G.Intl = { Segmenter };
    else Intl.Segmenter = Segmenter;
  }

  G.URLSearchParams = class {
    constructor(init) {
      this.list = [];
      if (typeof init === 'string') {
        for (const p of init.replace(/^\?/, '').split('&')) {
          if (!p) continue;
          const i = p.indexOf('=');
          const dec = (x) => { try { return decodeURIComponent(x.replace(/\+/g, ' ')); } catch { return x; } };
          this.list.push([dec(i < 0 ? p : p.slice(0, i)), i < 0 ? '' : dec(p.slice(i + 1))]);
        }
      } else if (Array.isArray(init)) for (const [k, v] of init) this.append(k, v);
      else if (init) for (const k of Object.keys(init)) this.append(k, init[k]);
    }
    append(k, v) { this.list.push([String(k), String(v)]); }
    get(k) { const e = this.list.find((x) => x[0] === k); return e ? e[1] : null; }
    getAll(k) { return this.list.filter((x) => x[0] === k).map((x) => x[1]); }
    has(k) { return this.list.some((x) => x[0] === k); }
    delete(k) { this.list = this.list.filter((x) => x[0] !== k); }
    set(k, v) { this.delete(k); this.append(k, v); }
    toString() {
      const enc = (x) => encodeURIComponent(x).replace(/%20/g, '+').replace(/[!'()~]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase());
      return this.list.map(([k, v]) => enc(k) + '=' + enc(v)).join('&');
    }
  };
  G.URL = class {
    constructor(text, base) {
      let m = /^([a-z][a-z0-9+.-]*:)\/\/([^/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/i.exec(String(text));
      if (!m && base) m = /^([a-z][a-z0-9+.-]*:)\/\/([^/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/i.exec(new G.URL(base).origin + (String(text)[0] === '/' ? '' : '/') + text);
      if (!m) throw new TypeError('Invalid URL: ' + text);
      this.protocol = m[1].toLowerCase();
      this.host = m[2].replace(/^.*@/, '').toLowerCase();
      this.hostname = this.host.replace(/:\d+$/, '');
      this.port = (/:(\d+)$/.exec(this.host) || [])[1] || '';
      this.pathname = m[3] || '/';
      this.search = m[4] || '';
      this.hash = m[5] || '';
      this.origin = this.protocol + '//' + this.host;
      this.searchParams = new G.URLSearchParams(this.search);
    }
    get href() { return this.origin + this.pathname + this.search + this.hash; }
    toString() { return this.href; }
  };

  // ---------------------------------------------------------------- fetch
  G.AbortController = class {
    constructor() {
      const ls = new Set();
      this.signal = { aborted: false, addEventListener: (_, f) => ls.add(f), removeEventListener: (_, f) => ls.delete(f) };
      this.abort = () => {
        if (this.signal.aborted) return;
        this.signal.aborted = true;
        for (const f of [...ls]) f();
      };
    }
  };
  const abortError = () => Object.assign(new Error('Aborted'), { name: 'AbortError' });
  let nextFetch = 0;
  const fetches = new Map();
  G.fetch = (url, opts = {}) =>
    new Promise((resolve, reject) => {
      const sig = opts.signal;
      if (sig && sig.aborted) return reject(abortError());
      const id = ++nextFetch;
      const stop = () => {
        if (!fetches.delete(id)) return;
        N.abort(id);
        reject(abortError());
      };
      fetches.set(id, { resolve, reject, end: () => sig && sig.removeEventListener('abort', stop) });
      if (sig) sig.addEventListener('abort', stop);
      const headers = {};
      for (const k of Object.keys(opts.headers || {})) headers[k] = String(opts.headers[k]);
      N.fetch(id, JSON.stringify({ url: String(url), method: opts.method || 'GET', headers, body: opts.body == null ? null : String(opts.body), redirect: opts.redirect || 'follow' }));
    });

  // ---------------------------------------------------------------- chrome.*
  const event = () => {
    const ls = new Set();
    return { addListener: (f) => void ls.add(f), removeListener: (f) => void ls.delete(f), hasListener: (f) => ls.has(f), fire: (...a) => [...ls].map((f) => f(...a)) };
  };
  const changed = event();
  const session = new Map();
  const area = (name) => {
    const raw = name === 'session' ? { get: (k) => session.get(k), set: (k, v) => session.set(k, v), del: (k) => session.delete(k), keys: () => [...session.keys()] }
      : { get: (k) => { const v = N.load(name, k); return v == null ? undefined : v; }, set: (k, v) => N.save(name, k, v), del: (k) => N.remove(name, k), keys: () => JSON.parse(N.keys(name)) };
    const tell = (changes) => { if (Object.keys(changes).length) changed.fire(changes, name); };
    return {
      async get(keys) {
        const defaults = keys && typeof keys === 'object' && !Array.isArray(keys) ? keys : null;
        const list = keys == null ? raw.keys() : defaults ? Object.keys(keys) : [].concat(keys);
        const out = {};
        for (const k of list) {
          const v = raw.get(k);
          if (v !== undefined) out[k] = JSON.parse(v);
          else if (defaults && defaults[k] !== undefined) out[k] = defaults[k];
        }
        return out;
      },
      async set(items) {
        const changes = {};
        for (const k of Object.keys(items || {})) {
          if (items[k] === undefined) continue;
          const now = JSON.stringify(items[k]);
          const was = raw.get(k);
          if (was === now) continue;
          raw.set(k, now);
          // Read only by the listener that asks: a word list can be big.
          changes[k] = { get oldValue() { return was === undefined ? undefined : JSON.parse(was); }, get newValue() { return JSON.parse(now); } };
        }
        tell(changes);
      },
      async remove(keys) {
        const changes = {};
        for (const k of [].concat(keys)) if (raw.get(k) !== undefined) { raw.del(k); changes[k] = {}; }
        tell(changes);
      },
      async getKeys() { return raw.keys(); },
    };
  };

  // Only sync's own alarms (every 15 minutes, and half a minute after a change). The rest of Subling's are for
  // reminders, Anki and browser installs, which are not here.
  const ring = event();
  const alarms = new Map();
  const alarm = {
    onAlarm: ring,
    async get(name) { const a = alarms.get(name); return a && { name, scheduledTime: a.at }; },
    async clear(name) {
      const a = alarms.get(name);
      if (a) G.clearTimeout(a.timer);
      return alarms.delete(name);
    },
    async create(name, o) {
      if (!/^sl-sync/.test(name)) return;
      await alarm.clear(name);
      const every = (o.periodInMinutes || 0) * 60000;
      const set = (ms) => alarms.set(name, { at: Date.now() + ms, timer: G.setTimeout(() => {
        if (every) set(every); else alarms.delete(name);
        ring.fire({ name });
      }, ms) });
      set(o.when ? Math.max(0, o.when - Date.now()) : (o.delayInMinutes || 0) * 60000 || every);
    },
  };
  const messages = event();
  G.chrome = {
    storage: { local: area('local'), sync: area('sync'), session: area('session'), onChanged: changed },
    runtime: { id: 'harbortv', onMessage: messages, onInstalled: event(), onStartup: event(), getURL: (p) => 'harbortv://subling/' + (p || ''), getManifest: () => ({ version: '2.81.0' }), sendMessage: (m) => dispatch(m) },
    tabs: { onRemoved: event(), onUpdated: event(), async query() { return []; }, async create() {}, async get() { throw new Error('There are no tabs on Apple TV.'); }, async sendMessage() {} },
    alarms: alarm,
    action: { async setBadgeText() {}, async setBadgeBackgroundColor() {}, async setTitle() {} },
  };
  const dispatch = (m) =>
    new Promise((resolve) => {
      if (!messages.fire(m, { url: 'harbortv://subling/' }, resolve).some(Boolean)) resolve({ ok: false, error: 'Unknown message: ' + m.type });
    });

  // What is left out on Apple TV: Anki (a program on a computer). Cards a phone left in the sync file for Anki stay
  // there for a computer.
  const SL = (G.SL = G.SL || {});
  const none = async () => { throw new Error('Not available on Apple TV.'); };
  SL.anki = { queue: async () => [], flush: async () => ({}), add: async () => ({ offline: true }), call: none, connect: none, AnkiQueueFull: class extends Error {} };

  // ---------------------------------------------------------------- called from Swift
  G.__sl = {
    fire(id) {
      const t = timers.get(id);
      if (!t) return;
      if (t.every) N.timer(id, t.every);
      else timers.delete(id);
      t.f(...t.args);
    },
    fetched(id, json, text, b64) {
      const f = fetches.get(id);
      if (!f) return;
      fetches.delete(id);
      f.end();
      const r = JSON.parse(json);
      if (r.error) return f.reject(new TypeError(r.error));
      const bytes = () => (b64 != null ? bytesOf(b64) : new G.TextEncoder().encode(text || ''));
      f.resolve({
        ok: r.status >= 200 && r.status < 300, status: r.status, url: r.url, type: 'basic',
        headers: { get: (k) => { const v = r.headers[String(k).toLowerCase()]; return v === undefined ? null : v; } },
        async text() { return text == null ? '' : text; },
        async json() { return JSON.parse(text); },
        async arrayBuffer() { return bytes().slice().buffer; },
        async blob() { return { arrayBuffer: async () => bytes().slice().buffer }; },
      });
    },
    call(id, json) {
      const m = JSON.parse(json);
      const own = G.SL.tv && G.SL.tv[m.type];
      const run = own ? Promise.resolve().then(() => own(m)).then((data) => ({ ok: true, data }), (e) => ({ ok: false, error: String((e && e.message) || e) })) : dispatch(m);
      run.then((r) => N.done(id, !!r.ok, r.ok ? JSON.stringify(r.data === undefined ? null : r.data) : String(r.error || 'Request failed')));
    },
  };
})(globalThis);
