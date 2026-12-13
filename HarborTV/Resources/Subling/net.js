/* Subling — network helpers for the background context. */
(function (g) {
  const SL = (g.SL = g.SL || {});

  async function fetchT(url, opts = {}, ms = 12000) {
    const ctl = new AbortController();
    const timer = setTimeout(() => ctl.abort(), ms);
    try {
      const res = await fetch(url, Object.assign({ signal: ctl.signal }, opts));
      return res;
    } catch (e) {
      if (e && e.name === 'AbortError') throw new Error('Timed out: ' + new URL(url).host);
      throw e;
    } finally {
      clearTimeout(timer);
    }
  }

  async function getJSON(url, opts, ms) {
    const res = await fetchT(url, opts, ms);
    if (!res.ok) throw new Error(`HTTP ${res.status} from ${new URL(url).host}`);
    return res.json();
  }

  function bufToB64(buf) {
    const bytes = new Uint8Array(buf);
    let s = '';
    const CH = 0x8000;
    for (let i = 0; i < bytes.length; i += CH) s += String.fromCharCode.apply(null, bytes.subarray(i, i + CH));
    return btoa(s);
  }

  async function blobToB64(blob) {
    return bufToB64(await blob.arrayBuffer());
  }

  // Tiny LRU cache with TTL, kept in memory for the life of the worker.
  class LRU {
    constructor(max = 500, ttl = 6 * 3600 * 1000) {
      this.max = max;
      this.ttl = ttl;
      this.m = new Map();
    }
    get(k) {
      const v = this.m.get(k);
      if (!v) return undefined;
      if (Date.now() - v.t > this.ttl) {
        this.m.delete(k);
        return undefined;
      }
      this.m.delete(k);
      this.m.set(k, v);
      return v.v;
    }
    set(k, v) {
      this.m.set(k, { v, t: Date.now() });
      if (this.m.size > this.max) this.m.delete(this.m.keys().next().value);
      return v;
    }
  }

  function stripHtml(html) {
    return String(html || '')
      .replace(/<style[\s\S]*?<\/style>/gi, '')
      .replace(/<br\s*\/?>/gi, '\n')
      .replace(/<[^>]+>/g, '')
      .replace(/&nbsp;/g, ' ')
      .replace(/&amp;/g, '&')
      .replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>')
      .replace(/&quot;/g, '"')
      .replace(/&#0?39;/g, "'")
      .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(+n))
      .replace(/[ \t]+/g, ' ')
      .trim();
  }

  // ---------- provider back-off ----------
  // When a free service starts refusing us (Google's "unusual traffic" page, HTTP 429/403,
  // a quota message), we stay away from it for a while instead of retrying on every word:
  // 10 minutes, then 20, 40 … up to 2 hours while it keeps refusing. Kept in storage.session
  // so a restarted service worker remembers it.
  const BLOCK_KEY = 'netBlocks';
  const BASE_MS = 10 * 60 * 1000;
  const MAX_MS = 2 * 3600 * 1000;
  let blocks = null;

  function area() {
    const api = g.chrome || g.browser;
    const st = api && api.storage;
    return st ? st.session || st.local || null : null;
  }

  async function loadBlocks() {
    if (blocks) return blocks;
    blocks = {};
    try {
      const a = area();
      if (a) {
        const r = await a.get(BLOCK_KEY);
        if (r && r[BLOCK_KEY] && typeof r[BLOCK_KEY] === 'object') blocks = Object.assign({}, r[BLOCK_KEY], blocks);
      }
    } catch {}
    return blocks;
  }

  function saveBlocks() {
    try {
      const a = area();
      if (a) Promise.resolve(a.set({ [BLOCK_KEY]: blocks })).catch(() => {});
    } catch {}
  }

  /** The active block for a provider ({ until, strikes, reason }) or null. */
  async function blocked(name) {
    const b = (await loadBlocks())[name];
    return b && b.until > Date.now() ? b : null;
  }

  /** Stay away from `name` for a while; the pause doubles while it keeps refusing. */
  async function block(name, reason, ms) {
    await loadBlocks();
    const prev = blocks[name];
    const strikes = prev && Date.now() - prev.at < MAX_MS * 3 ? prev.strikes + 1 : 1;
    const wait = Math.min(MAX_MS, ms || BASE_MS * Math.pow(2, strikes - 1));
    blocks[name] = { until: Date.now() + wait, strikes, at: Date.now(), reason: String(reason || '') };
    saveBlocks();
    return blocks[name];
  }

  /** A provider answered properly again: forget its strikes. */
  async function unblock(name) {
    await loadBlocks();
    if (blocks[name]) {
      delete blocks[name];
      saveBlocks();
    }
  }

  /** All active blocks, for status displays: { name: { until, reason } }. */
  async function blockList() {
    const all = await loadBlocks();
    const out = {};
    for (const [k, v] of Object.entries(all)) if (v.until > Date.now()) out[k] = { until: v.until, reason: v.reason };
    return out;
  }

  /** Error thrown when a provider refuses us (rate limit, captcha page, quota). */
  class Blocked extends Error {
    constructor(provider, reason) {
      super(reason || provider + ' is limiting requests');
      this.name = 'Blocked';
      this.blocked = true;
      this.provider = provider;
    }
  }

  /** Does this response mean "you are being rate-limited / shown a captcha"?
   *  Handles fetch with redirect:'manual' (opaqueredirect in browsers, 3xx in Node),
   *  a followed redirect to /sorry/, 429/403, and HTML where JSON was expected. */
  function refusal(res) {
    if (!res) return '';
    if (res.type === 'opaqueredirect') return 'redirected to a captcha page';
    const loc = (res.headers && res.headers.get && res.headers.get('location')) || '';
    if (/\/sorry\//.test(loc) || /\/sorry\//.test(res.url || '')) return 'redirected to a captcha page';
    if (res.status >= 300 && res.status < 400) return 'unexpected redirect (HTTP ' + res.status + ')';
    if (res.status === 429) return 'too many requests (HTTP 429)';
    if (res.status === 403) return 'refused (HTTP 403)';
    return '';
  }

  /** Fetch JSON from a free endpoint that may block us. Throws Blocked (and starts a
   *  back-off for `name`) on a refusal; throws a plain Error on other failures. */
  async function guardedJSON(name, url, opts, ms) {
    const res = await fetchT(url, Object.assign({ redirect: 'manual', credentials: 'omit' }, opts || {}), ms);
    let why = refusal(res);
    if (!why && res.ok) {
      const text = await res.text();
      const ct = (res.headers.get('content-type') || '').toLowerCase();
      if (/^\s*</.test(text) || (/html/.test(ct) && !/json/.test(ct))) why = 'answered with a web page instead of data';
      else {
        try {
          return JSON.parse(text);
        } catch {
          throw new Error('Bad response from ' + new URL(url).host);
        }
      }
    }
    if (why) {
      await block(name, why);
      throw new Blocked(name, why);
    }
    if (res.status === 503) {
      // Google's captcha page sometimes comes as a 503.
      const t = await res.text().catch(() => '');
      if (/sorry|unusual traffic|captcha/i.test(t)) {
        await block(name, 'captcha page');
        throw new Blocked(name, 'captcha page');
      }
    }
    throw new Error(`HTTP ${res.status} from ${new URL(url).host}`);
  }

  function decodeEntities(s) {
    return String(s || '')
      .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(+n))
      .replace(/&#x([0-9a-f]+);/gi, (_, n) => String.fromCodePoint(parseInt(n, 16)))
      .replace(/&quot;/g, '"')
      .replace(/&apos;/g, "'")
      .replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>')
      .replace(/&nbsp;/g, ' ')
      .replace(/&amp;/g, '&');
  }

  SL.net = { fetchT, getJSON, guardedJSON, refusal, bufToB64, blobToB64, LRU, stripHtml, decodeEntities, blocked, block, unblock, blockList, Blocked };
})(typeof globalThis !== 'undefined' ? globalThis : self);
