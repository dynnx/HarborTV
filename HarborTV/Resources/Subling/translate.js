/* Subling — machine translation, free and without limits as far as we can make it.
 * Chain (each provider backs off on its own when it refuses us — captcha page, HTTP 429/403, a web
 * page where data was expected; see SL.net.block):
 *   1. Google's free endpoint (translate.googleapis.com, translate.google.com, clients5.google.com)
 *   2. Microsoft's free translator (Edge's token for api-edge.cognitive.microsofttranslator.com,
 *      else the Bing Translator web session) — also the batch and dictionary fallback
 *   3. the user's own DeepL / LibreTranslate, when configured
 *   4. Chrome's own translator, on this computer, when its language pack is there (see "Chrome")
 *   5. MyMemory (anonymous, ~5000 characters a day)
 * DeepL, LibreTranslate, Microsoft or MyMemory can be picked as the first choice instead.
 * Results carry `via`/`provider` (who answered) and, after a fallback, a short `note` the UI can
 * show quietly.
 * Lines made from the sound of a live video have their own way through (translateLive, at the end).
 */
(function (g) {
  const SL = (g.SL = g.SL || {});
  const { fetchT, getJSON, guardedJSON, LRU, decodeEntities, blocked, block, unblock, Blocked } = SL.net;
  const cache = new LRU(4000);

  const NAMES = { google: 'Google', microsoft: 'Microsoft', deepl: 'DeepL', libre: 'LibreTranslate', chrome: 'Chrome', mymemory: 'MyMemory' };

  function gcode(code) {
    const c = SL.normLang(code);
    if (c === 'he') return 'iw';
    if (c === 'fil') return 'tl';
    if (c === 'jv') return 'jw';
    return c || 'auto';
  }

  // ---------------------------------------------------------------- Google
  // The same free API on three hosts. They usually share one rate limit (per IP), but not
  // always, so each gets its own back-off and we only give up on Google when all refuse.
  const GOOGLE_HOSTS = [
    { name: 'google', base: 'https://translate.googleapis.com/translate_a/single?client=gtx&dj=1', post: true },
    { name: 'google.web', base: 'https://translate.google.com/translate_a/single?client=gtx&dj=1', post: true },
    { name: 'google.dict', base: 'https://clients5.google.com/translate_a/t?client=dict-chrome-ex', post: false, maxLen: 1500 },
  ];

  /** Normalise the answers of the three hosts to the gtx dj=1 shape: { sentences, dict, src, … }. */
  function gshape(j) {
    if (Array.isArray(j)) {
      // dict-chrome-ex: ["text"] or [["text","src"]] (one entry per q)
      const first = j[0];
      const text = typeof first === 'string' ? first : Array.isArray(first) ? first[0] : '';
      const src = Array.isArray(first) ? first[1] : '';
      return { sentences: [{ trans: String(text || '') }], src };
    }
    return j && typeof j === 'object' ? j : { sentences: [] };
  }

  const probing = {}; // host -> promise of the request finding out whether it answers
  const lastOk = {}; // host -> time of its last proper answer

  /** One Google request with host fallback. dt: data types (t, rm, bd, md, ex, ss).
   *  Throws Blocked('google') when every host is refusing us. */
  async function googleRequest(text, sl, tl, dt, opts = {}) {
    const lang = `&sl=${encodeURIComponent(sl ? gcode(sl) : 'auto')}&tl=${encodeURIComponent(gcode(tl))}&hl=${encodeURIComponent(gcode(tl))}`;
    const dts = dt.map((d) => '&dt=' + d).join('');
    // Short word lookups go as GET (cacheable); lines and batches as POST (no URL limit).
    const asGet = opts.get && text.length < 300;
    let firstErr = null;
    let tried = 0;
    for (const h of GOOGLE_HOSTS) {
      if (h.maxLen && text.length > h.maxLen) continue;
      // While a host's state is unknown (no answer lately), let one request find out first:
      // otherwise a card opening (word + sentence + readings) sends a burst to a host that
      // is about to tell us it is blocking.
      while (probing[h.name]) await probing[h.name];
      // claim the probe before any await, so concurrent callers see it
      let done = null;
      if (Date.now() - (lastOk[h.name] || 0) > 5 * 60 * 1000) probing[h.name] = new Promise((r) => (done = r));
      try {
        if (await blocked(h.name)) continue;
        tried++;
        const j =
          h.post && !asGet
            ? await guardedJSON(h.name, h.base + dts + '&ie=UTF-8&oe=UTF-8' + lang, {
                method: 'POST',
                headers: { 'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8' },
                body: 'q=' + encodeURIComponent(text),
              })
            : await guardedJSON(h.name, h.base + (h.post ? dts : '') + lang + '&q=' + encodeURIComponent(text));
        lastOk[h.name] = Date.now();
        await unblock(h.name);
        return Object.assign(gshape(j), { host: h.name });
      } catch (e) {
        delete lastOk[h.name];
        if (!firstErr || (firstErr.blocked && !e.blocked)) firstErr = e;
      } finally {
        if (done) {
          delete probing[h.name];
          done();
        }
      }
    }
    if (!tried || (firstErr && firstErr.blocked)) throw new Blocked('google', 'Google is limiting requests');
    throw firstErr;
  }

  async function google(text, sl, tl) {
    const j = await googleRequest(text, sl, tl, ['t', 'rm']);
    const sentences = j.sentences || [];
    const out = sentences.filter((s) => s.trans != null).map((s) => s.trans).join('');
    const tr = sentences.find((s) => s.src_translit);
    return { text: out, translit: tr ? tr.src_translit : '', src: j.src || sl, via: 'google', provider: 'google' };
  }

  // ---------------------------------------------------------------- DeepL / Libre
  function deeplLang(code, target) {
    const c = SL.normLang(code);
    if (c === 'zh-CN') return target ? 'ZH-HANS' : 'ZH';
    if (c === 'zh-TW') return target ? 'ZH-HANT' : 'ZH';
    if (target && c === 'en') return 'EN-US';
    if (target && c === 'pt') return 'PT-BR';
    if (c === 'no') return 'NB';
    if (c === 'he') return 'HE';
    return c.split('-')[0].toUpperCase();
  }

  async function deepl(texts, sl, tl, key, context) {
    const host = /:fx$/.test(key) ? 'api-free.deepl.com' : 'api.deepl.com';
    const body = { text: texts, target_lang: deeplLang(tl, true) };
    if (sl) body.source_lang = deeplLang(sl, false);
    if (context) body.context = context; // read, not translated (nor counted)
    const j = await getJSON(`https://${host}/v2/translate`, {
      method: 'POST',
      headers: { Authorization: 'DeepL-Auth-Key ' + key, 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    return (j.translations || []).map((t) => t.text);
  }

  function libreLang(code) {
    const c = SL.normLang(code);
    if (!c || c === 'auto') return 'auto';
    if (c === 'zh-CN') return 'zh';
    if (c === 'zh-TW') return 'zt'; // LibreTranslate's code for Traditional Chinese
    if (c === 'no') return 'nb';
    if (c === 'fil') return 'tl';
    return c.split('-')[0];
  }

  async function libre(texts, sl, tl, base, key) {
    const url = base.replace(/\/+$/, '') + '/translate';
    const body = { q: texts, source: sl ? libreLang(sl) : 'auto', target: libreLang(tl), format: 'text' };
    if (key) body.api_key = key;
    const j = await getJSON(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
    const t = j.translatedText;
    return Array.isArray(t) ? t : [t];
  }

  // ---------------------------------------------------------------- Microsoft
  // Two free ways in, same engine and answers:
  //  - Edge's built-in translator: GET edge.microsoft.com/translate/auth → a JWT (valid ~10 min) for
  //    the Translator v3 API (batches of up to 100 texts, dictionary lookups). Answered 404 here in
  //    Dec 2026; when it does, we stay away from it for a while and use:
  //  - the Bing Translator web page's session (IG, IID, key + token from the page, valid ~1 h):
  //    POST bing.com/ttranslatev3 (text; several lines joined by blank lines) and /tlookupv3
  //    (dictionary). Both answer the v3 JSON shapes.
  const MS_API = 'https://api-edge.cognitive.microsofttranslator.com';
  const MS_CODES = { 'zh-CN': 'zh-Hans', 'zh-TW': 'zh-Hant', no: 'nb', fil: 'fil', tl: 'fil', sr: 'sr-Cyrl', mn: 'mn-Cyrl', ku: 'kmr', hmn: 'mww', he: 'he', jv: 'jv' };
  const MS_BATCH_CHARS = 1000; // Bing web requests: characters per request
  const msCode = (code) => {
    const c = SL.normLang(code);
    if (!c || c === 'auto') return '';
    return MS_CODES[c] || c;
  };
  // Serbian is written in both scripts; Microsoft wants the source's: sr-Latn for Latin text.
  const msFrom = (code, texts) => {
    const c = msCode(code);
    return c === 'sr-Cyrl' && !texts.some((t) => /[\u0400-\u04ff]/.test(t)) ? 'sr-Latn' : c;
  };
  const JWT = /^[\w-]+\.[\w-]+\.[\w-]+$/;

  let edgeTok = null; // { jwt, at }
  let edgeTokP = null;
  async function edgeToken(force) {
    if (!force && edgeTok && Date.now() - edgeTok.at < 8 * 60 * 1000) return edgeTok.jwt;
    if (edgeTokP) return edgeTokP;
    edgeTokP = (async () => {
      if (await blocked('microsoft.edge')) throw new Blocked('microsoft.edge', 'Microsoft (Edge) token unavailable');
      const res = await fetchT('https://edge.microsoft.com/translate/auth', { credentials: 'omit', redirect: 'manual' }, 10000);
      const why = SL.net.refusal(res);
      const text = res.ok ? (await res.text()).trim() : '';
      if (why || !JWT.test(text)) {
        // gone (404) or refusing: try again in two hours, Bing's web session answers meanwhile
        await block('microsoft.edge', why || 'no token (HTTP ' + res.status + ')', why ? undefined : 2 * 3600 * 1000);
        throw new Blocked('microsoft.edge', 'Microsoft (Edge) token unavailable');
      }
      edgeTok = { jwt: text, at: Date.now() };
      return text;
    })();
    try {
      return await edgeTokP;
    } finally {
      edgeTokP = null;
    }
  }

  /** JSON from a Microsoft endpoint; refusals start a back-off for `microsoft`. */
  async function msJSON(res, host) {
    const why = SL.net.refusal(res);
    if (why) {
      await block('microsoft', why);
      throw new Blocked('microsoft', 'Microsoft is limiting requests');
    }
    const text = await res.text().catch(() => '');
    if (/^\s*</.test(text)) {
      await block('microsoft', 'answered with a web page instead of data');
      throw new Blocked('microsoft', 'Microsoft is limiting requests');
    }
    let j = null;
    try {
      j = JSON.parse(text);
    } catch {}
    if (j && j.ShowCaptcha) {
      await block('microsoft', 'captcha');
      throw new Blocked('microsoft', 'Microsoft is limiting requests');
    }
    if (!res.ok || !j) {
      const msg = (j && j.error && j.error.message) || 'HTTP ' + res.status + ' from ' + host;
      const err = new Error('Microsoft: ' + String(msg).slice(0, 120));
      err.status = res.status;
      throw err;
    }
    // Bing's web endpoints answer errors with HTTP 200: { statusCode: 400, errorMessage }
    if (!Array.isArray(j) && j.statusCode && j.statusCode !== 200) {
      if (j.statusCode === 429) {
        await block('microsoft', 'too many requests');
        throw new Blocked('microsoft', 'Microsoft is limiting requests');
      }
      const err = new Error('Microsoft: ' + String(j.errorMessage || 'error ' + j.statusCode).slice(0, 120));
      err.status = j.statusCode;
      throw err;
    }
    return j;
  }

  async function edgeCall(path, body) {
    for (let attempt = 0; ; attempt++) {
      const jwt = await edgeToken(attempt > 0);
      const res = await fetchT(
        MS_API + path,
        { method: 'POST', credentials: 'omit', redirect: 'manual', headers: { Authorization: 'Bearer ' + jwt, 'Content-Type': 'application/json' }, body: JSON.stringify(body) },
        15000
      );
      if (res.status === 401 && attempt === 0) {
        edgeTok = null; // expired: one fresh token, once
        continue;
      }
      return msJSON(res, 'api-edge.cognitive.microsofttranslator.com');
    }
  }

  let bing = null; // { IG, IID, key, token, exp, n }
  let bingP = null;
  async function bingSession(force) {
    if (!force && bing && Date.now() < bing.exp) return bing;
    if (bingP) return bingP;
    bingP = (async () => {
      const res = await fetchT('https://www.bing.com/translator', { credentials: 'omit', redirect: 'manual' }, 15000);
      const why = SL.net.refusal(res);
      if (why) {
        await block('microsoft', why);
        throw new Blocked('microsoft', 'Microsoft is limiting requests');
      }
      if (!res.ok) throw new Error('HTTP ' + res.status + ' from www.bing.com');
      const html = await res.text();
      const IG = (html.match(/IG:"([0-9A-Fa-f]+)"/) || [])[1];
      const IID = (html.match(/data-iid="([\w.]+)"/) || [])[1] || 'translator.5023';
      const m = html.match(/params_AbusePreventionHelper\s*=\s*\[\s*(\d+)\s*,\s*"([^"]+)"\s*,\s*(\d+)/);
      if (!IG || !m) {
        await block('microsoft', 'no translator session on the page');
        throw new Blocked('microsoft', 'Microsoft is limiting requests');
      }
      const ttl = Math.min(Number(m[3]) || 3600000, 3600000);
      bing = { IG, IID, key: m[1], token: m[2], exp: Date.now() + ttl - 60000, n: 0 };
      return bing;
    })();
    try {
      return await bingP;
    } finally {
      bingP = null;
    }
  }

  async function bingPost(path, params) {
    for (let attempt = 0; ; attempt++) {
      const ses = await bingSession(attempt > 0);
      const url = `https://www.bing.com/${path}?isVertical=1&IG=${ses.IG}&IID=${encodeURIComponent(ses.IID)}.${++ses.n}`;
      const body = new URLSearchParams(Object.assign({}, params, { token: ses.token, key: ses.key })).toString();
      const res = await fetchT(url, { method: 'POST', credentials: 'omit', redirect: 'manual', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body }, 15000);
      if ((res.status === 401 || res.status === 400) && attempt === 0) {
        bing = null; // session expired: a fresh one, once
        continue;
      }
      try {
        return await msJSON(res, 'www.bing.com');
      } catch (e) {
        if (!e.blocked && (e.status === 401 || e.status === 205) && attempt === 0) {
          bing = null;
          continue;
        }
        throw e;
      }
    }
  }

  const msText = (x) => (x && x.translations && x.translations[0] && x.translations[0].text) || '';
  const msSrc = (x) => (x && x.detectedLanguage && x.detectedLanguage.language ? SL.normLang(x.detectedLanguage.language) : '');

  /** Translate texts with Microsoft. Returns { texts: string[] (aligned), src }.
   *  opts.oneRequest: one Bing request at most (no line-by-line retry); missing lines are null.
   *  opts.together: the texts follow on from each other (Bing reads them as one; Edge each on its own).
   *  opts.numbered: short items (words) sent to Bing as a numbered list. */
  async function msTranslate(texts, sl, tl, opts = {}) {
    if (await blocked('microsoft')) throw new Blocked('microsoft', 'Microsoft is limiting requests');
    const from = msFrom(sl, texts.map((t) => String(t || '')));
    const to = msCode(tl);
    if (!to) throw new Error('Microsoft: no target language');
    const out = new Array(texts.length).fill(null);
    let src = '';
    if (!opts.together && !(await blocked('microsoft.edge'))) {
      try {
        // up to 100 texts and 50 000 characters a request
        for (let i = 0; i < texts.length; ) {
          let n = 0;
          let len = 0;
          while (i + n < texts.length && n < 100 && (n === 0 || len + texts[i + n].length < 45000)) len += texts[i + n++].length;
          const j = await edgeCall(`/translate?api-version=3.0${from ? '&from=' + encodeURIComponent(from) : ''}&to=${encodeURIComponent(to)}`, texts.slice(i, i + n).map((t) => ({ Text: t })));
          (j || []).forEach((x, k) => {
            out[i + k] = msText(x);
            src = src || msSrc(x);
          });
          i += n;
        }
        return { texts: out.map((t) => t || ''), src: src || sl };
      } catch (e) {
        if (e.blocked && e.provider === 'microsoft') throw e;
        // token gone or the API refused this one: the Bing web session below
      }
    }
    const one = async (t) => {
      const parts = t.length > MS_BATCH_CHARS ? pieces(t, MS_BATCH_CHARS) : [t];
      const res = [];
      for (const p of parts) {
        const j = await bingPost('ttranslatev3', { fromLang: from || 'auto-detect', to, text: p });
        res.push(msText(j && j[0]));
        src = src || msSrc(j && j[0]);
      }
      return res.join(' ');
    };
    // Lines joined by blank lines come back on their own lines (single newlines get merged).
    const groups = [];
    let cur = [];
    let len = 0;
    texts.forEach((t, i) => {
      const clean = String(t || '').replace(/\s*\n\s*/g, ' ').trim();
      if (cur.length && len + clean.length + 2 > MS_BATCH_CHARS) {
        groups.push(cur);
        cur = [];
        len = 0;
      }
      cur.push({ i, clean });
      len += clean.length + 2;
    });
    if (cur.length) groups.push(cur);
    for (const grp of groups) {
      if (opts.numbered && grp.length > 1) {
        // Word lists: joined lines get read as one sentence ("I have not seen him…"); a numbered
        // list comes back numbered, one item a line.
        const j = await bingPost('ttranslatev3', { fromLang: from || 'auto-detect', to, text: grp.map((x, k) => `${k + 1}. ${x.clean}`).join('\n') });
        src = src || msSrc(j && j[0]);
        for (const line of msText(j && j[0]).split('\n')) {
          const m = /^\s*(\d+)\s*[.)．、]\s*(.*)$/.exec(line);
          const x = m && grp[Number(m[1]) - 1];
          if (x && out[x.i] == null) out[x.i] = m[2].trim();
        }
        if (opts.oneRequest) continue;
        for (const x of grp) if (out[x.i] == null) out[x.i] = x.clean ? await one(x.clean) : '';
        continue;
      }
      if (grp.length === 1) {
        out[grp[0].i] = grp[0].clean ? await one(grp[0].clean) : '';
        continue;
      }
      const j = await bingPost('ttranslatev3', { fromLang: from || 'auto-detect', to, text: grp.map((x) => x.clean).join('\n\n') });
      src = src || msSrc(j && j[0]);
      // usually blank lines back, sometimes single newlines (lines themselves have none)
      const parts = msText(j && j[0]).split(/\s*\n+\s*/).filter((x) => x !== '');
      if (parts.length === grp.length) grp.forEach((x, k) => (out[x.i] = parts[k].trim()));
      else if (!opts.oneRequest) for (const x of grp) out[x.i] = x.clean ? await one(x.clean) : '';
    }
    return { texts: opts.oneRequest ? out : out.map((t) => t || ''), src: src || sl };
  }

  const MS_POS = { NOUN: 'noun', VERB: 'verb', ADJ: 'adjective', ADV: 'adverb', PRON: 'pronoun', PREP: 'preposition', CONJ: 'conjunction', DET: 'determiner', MODAL: 'verb', NUM: 'number' };

  /** Microsoft dictionary: [{ term, pos, confidence, back: [source words] }], most likely first.
   *  Only some language pairs have one (mostly to and from English); others answer []. */
  async function msLookup(word, sl, tl) {
    if (await blocked('microsoft')) throw new Blocked('microsoft', 'Microsoft is limiting requests');
    const from = msFrom(sl, [String(word || '')]);
    const to = msCode(tl);
    if (!from || !to || from === to) return [];
    let j = null;
    if (!(await blocked('microsoft.edge'))) {
      try {
        j = await edgeCall(`/dictionary/lookup?api-version=3.0&from=${encodeURIComponent(from)}&to=${encodeURIComponent(to)}`, [{ Text: word }]);
      } catch (e) {
        if (e.blocked && e.provider === 'microsoft') throw e;
      }
    }
    if (!j) j = await bingPost('tlookupv3', { from, to, text: word });
    const list = ((j && j[0] && j[0].translations) || []).map((t) => ({
      term: String(t.displayTarget || t.normalizedTarget || '').trim(),
      pos: MS_POS[String(t.posTag || '').toUpperCase()] || '',
      confidence: Number(t.confidence) || 0,
      back: (t.backTranslations || []).map((b) => b.displayText || b.normalizedText).filter(Boolean).slice(0, 6),
    }));
    return list.filter((t) => t.term).sort((a, b) => b.confidence - a.confidence);
  }

  // ---------------------------------------------------------------- Chrome
  // Chrome 138 and later translates on the computer itself: free, offline, a few milliseconds a
  // line, no limits. It lives in pages, not here: offscreen/translate.js answers. Each language needs
  // a pack (about 80 MB), downloaded only when the person asks: ui/pack-setup.js in the settings, or
  // pressing “Make subtitles” on a video (content/player.js). Asking Chrome for a translator can start
  // the download by itself, so which ones were asked for is kept (storage.local.chromePacks).
  const CHROME_CODES = { 'zh-CN': 'zh', 'zh-TW': 'zh', yue: 'zh', he: 'iw', nb: 'no', fil: 'fil' };
  const chromeCode = (code, target) => {
    const c = SL.normLang(code);
    return target && c === 'zh-TW' ? 'zh-Hant' : CHROME_CODES[c] || c.split('-')[0];
  };
  const chromeNot = new Map(); // pair -> don't ask again before
  class NotReady extends Error {}
  let packs = null; // { 'fr>en': 1 }: downloaded with the person's click
  async function hasPack(pair, got) {
    if (!packs) packs = ((await g.chrome.storage.local.get('chromePacks').catch(() => null)) || {}).chromePacks || {};
    if (got && !packs[pair]) {
      packs[pair] = 1;
      await g.chrome.storage.local.set({ chromePacks: packs }).catch(() => {});
    }
    return !!packs[pair];
  }

  /** Texts translated by Chrome on this computer; throws NotReady when it can't (no pack, another browser).
   *  now: ask even if it wasn't ready a moment ago. */
  async function device(texts, sl, tl, now) {
    const a = chromeCode(sl);
    const b = chromeCode(tl, true);
    const pair = a + '>' + b;
    if (!SL.deviceCall || !a || a === 'auto' || (!now && (chromeNot.get(pair) || 0) > Date.now())) throw new NotReady('Chrome’s translator isn’t ready');
    let timer;
    const late = new Promise((r) => (timer = setTimeout(() => r(null), 8000)));
    let res = null;
    try {
      res = await Promise.race([SL.deviceCall({ type: 'translate', texts, sl: a, tl: b, asked: await hasPack(pair) }), late]);
    } catch {}
    clearTimeout(timer);
    if (!res || !Array.isArray(res.texts) || res.texts.length !== texts.length) {
      // No pack yet: looked at again soon, it may be on its way. Never, for a language it doesn't know.
      chromeNot.set(pair, Date.now() + (res && res.no === 'unavailable' ? 6 * 3600 * 1000 : 10000));
      throw new NotReady('Chrome’s translator isn’t ready');
    }
    chromeNot.delete(pair);
    return res.texts;
  }

  // ---------------------------------------------------------------- MyMemory
  // Free and anonymous: ~5000 characters a day per IP, 500 bytes per request.
  function mmCode(code) {
    const c = SL.normLang(code);
    if (!c || c === 'auto') return 'autodetect';
    if (c === 'fil') return 'tl';
    return c;
  }

  /** Split text into pieces of at most `max` characters, at sentence ends or spaces. */
  function pieces(text, max) {
    const out = [];
    let rest = text;
    while (rest.length > max) {
      const cut = rest.slice(0, max);
      let at = Math.max(cut.lastIndexOf('. '), cut.lastIndexOf('? '), cut.lastIndexOf('! '), cut.lastIndexOf('。'), cut.lastIndexOf('\n'));
      if (at < max / 3) at = cut.lastIndexOf(' ');
      if (at < max / 3) at = max - 1;
      out.push(rest.slice(0, at + 1).trim());
      rest = rest.slice(at + 1);
    }
    if (rest.trim()) out.push(rest.trim());
    return out;
  }

  // MyMemory's answer is its best translation-memory hit, which can be junk: "()" for casas,
  // "The bathroom?" for "¿Dónde está el baño?", "Thank you." for "Las casas son grandes."
  // (misaligned public corpora), "Walk up" for a whole Malay sentence. Its machine translation
  // ("MT!") only comes back when no memory matches exactly. So: take an exact-segment MT
  // answer if there is one, else a memory hit we can trust; for a sentence with only
  // doubtful hits, ask once more with the first letter's case flipped, which gets the MT.
  const LETTERS = /\p{L}/u;
  const words = (t) => t.split(/\s+/).filter(Boolean).length;
  function mmPick(q, j) {
    const want = q.trim().toLowerCase();
    const def = decodeEntities((j.responseData && j.responseData.translatedText) || '').trim();
    let best = null;
    let bestScore = -Infinity;
    const n = words(q);
    const misfits = (t) => n >= 4 && (words(t) / n < 0.5 || words(t) / n > 2.5); // "Walk up" for a five-word sentence
    (j.matches || []).forEach((m, i) => {
      const t = decodeEntities(m.translation || '').trim();
      if (!t || !LETTERS.test(t) || String(m.segment || '').trim().toLowerCase() !== want) return;
      const mt = m['created-by'] === 'MT!';
      if (!mt && Number(m.match) < 0.95) return;
      const quality = Number(m.quality) || 0;
      const misfit = misfits(t);
      const doubtful = !mt && (quality === 0 || /Public_Corpora/i.test(m['created-by'] || '') || misfit);
      const score = (mt ? 1000 : 0) + (doubtful ? -500 : 0) + Math.min(Number(m['usage-count']) || 0, 20) * 3 + quality / 25 + (t === def ? 1 : 0) - i * 0.01;
      if (score > bestScore) {
        bestScore = score;
        best = { text: t, mt, doubtful, misfit: !mt && misfit };
      }
    });
    if (best) return best;
    return def && LETTERS.test(def) && !/^MYMEMORY WARNING/i.test(def) ? { text: def, mt: false, doubtful: true, misfit: misfits(def) } : null;
  }

  async function mmFetch(text, sl, tl) {
    const url = `https://api.mymemory.translated.net/get?q=${encodeURIComponent(text)}&langpair=${encodeURIComponent(mmCode(sl))}|${encodeURIComponent(mmCode(tl))}`;
    // MyMemory answers errors (bad language pair, quota) as JSON with HTTP 403/429; only the
    // quota or a 429 means "back off".
    const res = await fetchT(url, { credentials: 'omit' }, 15000);
    if (res.status === 429) {
      await block('mymemory', 'too many requests (HTTP 429)', 3600 * 1000);
      throw new Blocked('mymemory', 'MyMemory is limiting requests');
    }
    let j;
    try {
      j = await res.json();
    } catch {
      throw new Error('MyMemory: HTTP ' + res.status);
    }
    const details = String(j.responseDetails || '');
    if (j.quotaFinished || /QUOTA|ALL AVAILABLE FREE/i.test(details) || Number(j.responseStatus) === 429) {
      await block('mymemory', 'daily free limit reached', 6 * 3600 * 1000);
      throw new Blocked('mymemory', 'MyMemory’s free daily limit is used up');
    }
    if (/TWO DISTINCT LANGUAGES/i.test(details)) return { same: true };
    if (Number(j.responseStatus) !== 200) throw new Error('MyMemory: ' + (details || 'HTTP ' + j.responseStatus).slice(0, 120));
    return j;
  }

  async function mymemoryOne(text, sl, tl) {
    const j = await mmFetch(text, sl, tl);
    if (j.same) return { text, matches: [] };
    let pick = mmPick(text, j);
    if ((!pick || pick.doubtful) && /\s/.test(text.trim())) {
      const first = text.trim().charAt(0);
      const flipped = first === first.toUpperCase() ? first.toLowerCase() : first.toUpperCase();
      if (flipped !== first) {
        try {
          const variant = flipped + text.trim().slice(1);
          const j2 = await mmFetch(variant, sl, tl);
          const p2 = j2.same ? null : mmPick(variant, j2);
          if (p2 && (p2.mt || !p2.doubtful)) pick = p2;
        } catch (e) {
          if (e.blocked) throw e;
        }
      }
    }
    // a misaligned public-corpus hit, or one far too short/long, is worse than no answer
    if (!pick || pick.misfit || (pick.doubtful && words(text) >= 3 && isCorpusJunk(text, j))) {
      throw new Error('MyMemory has no translation for this');
    }
    return { text: pick.text, matches: j.matches || [], src: j.responseData && j.responseData.detectedLanguage };
  }

  /** The only answer for a sentence is a quality-0 public-corpus entry (known misalignments). */
  function isCorpusJunk(text, j) {
    const want = text.trim().toLowerCase();
    const exact = (j.matches || []).filter((m) => String(m.segment || '').trim().toLowerCase() === want);
    return exact.length > 0 && exact.every((m) => !(Number(m.quality) > 0) && /Public_Corpora/i.test(m['created-by'] || ''));
  }

  async function mymemoryFull(text, sl, tl) {
    if (await blocked('mymemory')) throw new Blocked('mymemory', 'MyMemory’s free daily limit is used up');
    const parts = pieces(text, 450);
    const res = [];
    for (const p of parts) res.push(await mymemoryOne(p, sl, tl));
    return { text: res.map((r) => r.text).join(' '), matches: res.length === 1 ? res[0].matches : [], src: (res[0] && res[0].src) || sl };
  }

  async function mymemory(text, sl, tl) {
    return (await mymemoryFull(text, sl, tl)).text;
  }

  // ---------------------------------------------------------------- local romanization
  // Used when Google (which gives romanization with translations) is unavailable.
  // Scripts with a simple, standard letter-for-letter scheme only.
  const CYR = {
    а: 'a', б: 'b', в: 'v', г: 'g', д: 'd', е: 'e', ё: 'yo', ж: 'zh', з: 'z', и: 'i', й: 'y', к: 'k', л: 'l', м: 'm',
    н: 'n', о: 'o', п: 'p', р: 'r', с: 's', т: 't', у: 'u', ф: 'f', х: 'kh', ц: 'ts', ч: 'ch', ш: 'sh', щ: 'shch',
    ъ: '', ы: 'y', ь: '', э: 'e', ю: 'yu', я: 'ya',
    // Kazakh, Kyrgyz, Tatar, Tajik, Mongolian, Bashkir extras
    ә: 'ä', ғ: 'gh', қ: 'q', ң: 'ng', ө: 'ö', ұ: 'u', ү: 'ü', һ: 'h', і: 'i', ҳ: 'h', ҷ: 'j', ӣ: 'i', ӯ: 'u', ҙ: 'z', ҫ: 's', ҡ: 'q', җ: 'zh',
  };
  const CYR_LANG = {
    uk: { г: 'h', ґ: 'g', е: 'e', є: 'ye', и: 'y', і: 'i', ї: 'yi', й: 'y', х: 'kh', щ: 'shch', ь: '', "'": '', '’': '' },
    be: { г: 'h', і: 'i', ў: 'w', ы: 'y', э: 'e', х: 'kh', ь: '', "'": '', '’': '' },
    bg: { ъ: 'a', щ: 'sht', х: 'h', ц: 'ts', ь: 'y', ю: 'yu', я: 'ya' },
    sr: { ђ: 'đ', ж: 'ž', ј: 'j', љ: 'lj', њ: 'nj', ћ: 'ć', ч: 'č', џ: 'dž', ш: 'š', х: 'h', ц: 'c', и: 'i', е: 'e' },
    mk: { ѓ: 'gj', ќ: 'kj', ѕ: 'dz', ј: 'j', љ: 'lj', њ: 'nj', џ: 'dž', ж: 'zh', ч: 'ch', ш: 'sh', ц: 'c', х: 'h' },
  };
  CYR_LANG.bs = CYR_LANG.sr;

  const GREEK_DI = { ου: 'ou', αυ: 'av', ευ: 'ev', ηυ: 'iv', γγ: 'ng', γκ: 'gk', γξ: 'nx', γχ: 'nch', μπ: 'mp', ντ: 'nt', τσ: 'ts', τζ: 'tz' };
  const GREEK = {
    α: 'a', β: 'v', γ: 'g', δ: 'd', ε: 'e', ζ: 'z', η: 'i', θ: 'th', ι: 'i', κ: 'k', λ: 'l', μ: 'm', ν: 'n', ξ: 'x', ο: 'o',
    π: 'p', ρ: 'r', σ: 's', ς: 's', τ: 't', υ: 'y', φ: 'f', χ: 'ch', ψ: 'ps', ω: 'o',
  };
  const GEORGIAN = {
    ა: 'a', ბ: 'b', გ: 'g', დ: 'd', ე: 'e', ვ: 'v', ზ: 'z', თ: 't', ი: 'i', კ: 'k’', ლ: 'l', მ: 'm', ნ: 'n', ო: 'o', პ: 'p’',
    ჟ: 'zh', რ: 'r', ს: 's', ტ: 't’', უ: 'u', ფ: 'p', ქ: 'k', ღ: 'gh', ყ: 'q’', შ: 'sh', ჩ: 'ch', ც: 'ts', ძ: 'dz', წ: 'ts’',
    ჭ: 'ch’', ხ: 'kh', ჯ: 'j', ჰ: 'h',
  };
  const ARMENIAN = {
    ա: 'a', բ: 'b', գ: 'g', դ: 'd', ե: 'e', զ: 'z', է: 'e', ը: 'ə', թ: 't’', ժ: 'zh', ի: 'i', լ: 'l', խ: 'kh', ծ: 'ts', կ: 'k',
    հ: 'h', ձ: 'dz', ղ: 'gh', ճ: 'ch', մ: 'm', յ: 'y', ն: 'n', շ: 'sh', ո: 'o', չ: 'ch’', պ: 'p', ջ: 'j', ռ: 'r', ս: 's',
    վ: 'v', տ: 't', ր: 'r', ց: 'ts’', ւ: 'v', փ: 'p’', ք: 'k’', օ: 'o', ֆ: 'f', և: 'ev',
  };

  // Korean: Revised Romanization, syllable by syllable, with liaison of a final consonant
  // into a following ㅇ (한국어 → hangugeo). Sound changes beyond that are not modelled.
  const KO_I = ['g', 'kk', 'n', 'd', 'tt', 'r', 'm', 'b', 'pp', 's', 'ss', '', 'j', 'jj', 'ch', 'k', 't', 'p', 'h'];
  const KO_V = ['a', 'ae', 'ya', 'yae', 'eo', 'e', 'yeo', 'ye', 'o', 'wa', 'wae', 'oe', 'yo', 'u', 'wo', 'we', 'wi', 'yu', 'eu', 'ui', 'i'];
  const KO_F = ['', 'k', 'k', 'k', 'n', 'n', 'n', 't', 'l', 'k', 'm', 'l', 'l', 'l', 'p', 'l', 'm', 'p', 'p', 't', 't', 'ng', 't', 't', 'k', 't', 'p', 't'];
  // final consonant carried over to the next syllable before ㅇ: [stays, moves]
  const KO_LINK = {
    1: ['', 'g'], 2: ['', 'kk'], 3: ['k', 's'], 4: ['', 'n'], 5: ['n', 'j'], 6: ['n', ''], 7: ['', 'd'], 8: ['', 'r'], 9: ['l', 'g'],
    10: ['l', 'm'], 11: ['l', 'b'], 12: ['l', 's'], 13: ['l', 't'], 14: ['l', 'p'], 15: ['l', ''], 16: ['', 'm'], 17: ['', 'b'],
    18: ['p', 's'], 19: ['', 's'], 20: ['', 'ss'], 22: ['', 'j'], 23: ['', 'ch'], 24: ['', 'k'], 25: ['', 't'], 26: ['', 'p'], 27: ['', ''],
  };
  function romanizeKo(text) {
    const syl = [...text];
    let out = '';
    let carry = null;
    for (let i = 0; i < syl.length; i++) {
      const c = syl[i].codePointAt(0) - 0xac00;
      if (c < 0 || c > 11171) {
        carry = null;
        out += syl[i];
        continue;
      }
      const ini = Math.floor(c / 588);
      const med = Math.floor((c % 588) / 28);
      const fin = c % 28;
      out += carry !== null ? carry : KO_I[ini];
      carry = null;
      out += KO_V[med];
      const next = syl[i + 1] ? syl[i + 1].codePointAt(0) - 0xac00 : -1;
      const nextIni = next >= 0 && next <= 11171 ? Math.floor(next / 588) : -1;
      if (fin && nextIni === 11 && KO_LINK[fin]) {
        out += KO_LINK[fin][0];
        carry = KO_LINK[fin][1];
      } else if (fin === 8 && nextIni === 5) out += 'l'; // ㄹㄹ → ll
      else out += KO_F[fin];
    }
    return out;
  }

  // Devanagari (Hindi, Marathi, Nepali): letters → plain Latin, with the usual deletion of
  // the inherent "a" at word end and between consonants (सबसे → sabse, घर → ghar).
  const DV_C = {
    क: 'k', ख: 'kh', ग: 'g', घ: 'gh', ङ: 'ng', च: 'ch', छ: 'chh', ज: 'j', झ: 'jh', ञ: 'ny', ट: 't', ठ: 'th', ड: 'd', ढ: 'dh',
    ण: 'n', त: 't', थ: 'th', द: 'd', ध: 'dh', न: 'n', प: 'p', फ: 'ph', ब: 'b', भ: 'bh', म: 'm', य: 'y', र: 'r', ल: 'l', ळ: 'l',
    व: 'v', श: 'sh', ष: 'sh', स: 's', ह: 'h', क़: 'q', ख़: 'kh', ग़: 'gh', ज़: 'z', ड़: 'r', ढ़: 'rh', फ़: 'f',
  };
  const DV_NUKTA = { क: 'q', ख: 'kh', ग: 'gh', ज: 'z', ड: 'r', ढ: 'rh', फ: 'f', य: 'y' };
  const DV_V = { अ: 'a', आ: 'aa', इ: 'i', ई: 'ee', उ: 'u', ऊ: 'oo', ऋ: 'ri', ए: 'e', ऐ: 'ai', ओ: 'o', औ: 'au', ऑ: 'o' };
  const DV_M = { 'ा': 'aa', 'ि': 'i', 'ी': 'ee', 'ु': 'u', 'ू': 'oo', 'ृ': 'ri', 'े': 'e', 'ै': 'ai', 'ो': 'o', 'ौ': 'au', 'ॉ': 'o' };
  function romanizeDevaWord(w) {
    // syllables: { c: consonant latin, v: vowel latin, inherent: bool, tail: '' }
    const ch = [...w];
    const syl = [];
    for (let i = 0; i < ch.length; i++) {
      const c = ch[i];
      if (DV_C[c] !== undefined) {
        let lat = DV_C[c];
        if (ch[i + 1] === '़') {
          lat = DV_NUKTA[c] || lat;
          i++;
        }
        const s = { c: lat, v: 'a', inherent: true, tail: '' };
        const nx = ch[i + 1];
        if (nx === '्') {
          s.v = '';
          s.inherent = false;
          i++;
        } else if (DV_M[nx] !== undefined) {
          s.v = DV_M[nx];
          s.inherent = false;
          i++;
        }
        syl.push(s);
      } else if (DV_V[c] !== undefined) syl.push({ c: '', v: DV_V[c], inherent: false, tail: '' });
      else if (c === 'ं' || c === 'ँ') {
        if (syl.length) syl[syl.length - 1].tail += 'n';
      } else if (c === 'ः') {
        if (syl.length) syl[syl.length - 1].tail += 'h';
      } else syl.push({ c: '', v: c, inherent: false, tail: '' });
    }
    // schwa deletion: word-final, then V C a C V from the right
    const last = syl[syl.length - 1];
    if (syl.length > 1 && last && last.inherent && !last.tail) last.v = '';
    for (let i = syl.length - 2; i >= 1; i--) {
      const s = syl[i];
      if (!s.inherent || s.tail) continue;
      const prev = syl[i - 1];
      const next = syl[i + 1];
      if (prev.v && next.c && next.v && syl[i + 1].v !== '') {
        s.v = '';
        i--;
      }
    }
    return syl.map((s) => s.c + s.v + s.tail).join('');
  }

  /** Romanize text in scripts we can do locally. Returns '' when we can't. */
  function romanize(text, lang) {
    const t = String(text || '').normalize('NFC');
    const code = SL.normLang(lang);
    const base = code.split('-')[0];
    if (/[가-힣]/.test(t)) return romanizeKo(t);
    if (base === 'zh') return SL.pinyin ? SL.pinyin(t) : '';
    if (/[Ѐ-ӿ]/.test(t)) {
      const extra = CYR_LANG[base] || {};
      return t
        .normalize('NFD')
        .replace(/[̀́]/g, '')
        .normalize('NFC')
        .replace(/[Ѐ-ӿ'’]/g, (c) => {
          const lc = c.toLowerCase();
          const r = extra[lc] !== undefined ? extra[lc] : CYR[lc] !== undefined ? CYR[lc] : c;
          return c !== lc && r ? r.charAt(0).toUpperCase() + r.slice(1) : r;
        });
    }
    if (/[Ͱ-Ͽἀ-῿]/.test(t)) {
      const plain = t.normalize('NFD').replace(/[̀-ͯ]/g, '').normalize('NFC');
      let out = '';
      const chars = [...plain];
      for (let i = 0; i < chars.length; i++) {
        const c = chars[i];
        const lc = c.toLowerCase();
        const di = GREEK_DI[lc + (chars[i + 1] || '').toLowerCase()];
        let r;
        if (di) {
          r = di;
          i++;
        } else r = GREEK[lc] !== undefined ? GREEK[lc] : c;
        out += c !== lc && r ? r.charAt(0).toUpperCase() + r.slice(1) : r;
      }
      return out;
    }
    if (/[Ⴀ-ჿ]/.test(t)) return t.replace(/[Ⴀ-ჿ]/g, (c) => (GEORGIAN[c] !== undefined ? GEORGIAN[c] : c));
    if (/[԰-֏]/.test(t)) {
      return t
        .replace(/[՛-՞]/g, '')
        .replace(/(^|[^Ա-և])([Եե])/g, (_, a, e) => a + (e === 'Ե' ? 'Ye' : 'ye'))
        .replace(/(^|[^Ա-և])([Ոո])(?![ւՒ])/g, (_, a, o) => a + (o === 'Ո' ? 'Vo' : 'vo'))
        .replace(/[Ոո][ւՒ]/g, (m) => (m[0] === 'Ո' ? 'U' : 'u'))
        .replace(/[Ա-և]/g, (c) => {
          const lc = c.toLowerCase();
          const r = ARMENIAN[lc] !== undefined ? ARMENIAN[lc] : c;
          return c !== lc && r ? r.charAt(0).toUpperCase() + r.slice(1) : r;
        });
    }
    if (/[ऀ-ॿ]/.test(t)) return t.replace(/[ऀ-ॿ]+/g, romanizeDevaWord);
    return '';
  }

  // ---------------------------------------------------------------- choosing a provider
  // Google, then Microsoft (both free, high quality, generous), then the user's own DeepL /
  // LibreTranslate (they set it up, so it beats MyMemory's 5000 characters a day), then MyMemory.
  function chainFor(s, provider) {
    const deeplOk = !!s.deeplKey;
    const libreOk = !!s.libreUrl;
    let chain;
    if (provider === 'deepl' && deeplOk) chain = ['deepl', 'google', 'microsoft', 'libre', 'mymemory'];
    else if (provider === 'libre' && libreOk) chain = ['libre', 'google', 'microsoft', 'deepl', 'mymemory'];
    else if (provider === 'microsoft') chain = ['microsoft', 'google', 'deepl', 'libre', 'mymemory'];
    else if (provider === 'mymemory') chain = ['mymemory', 'google', 'microsoft', 'deepl', 'libre', 'chrome'];
    else chain = ['google', 'microsoft', 'deepl', 'libre', 'chrome', 'mymemory'];
    return chain.filter((p) => (p === 'deepl' ? deeplOk : p === 'libre' ? libreOk : true));
  }

  async function runOne(p, text, sl, tl, s) {
    if (p === 'google') return google(text, sl, tl);
    if (p === 'microsoft') {
      const r = await msTranslate([text], sl, tl);
      if (!r.texts[0]) throw new Error('Microsoft has no translation for this');
      return { text: r.texts[0], translit: '', via: 'microsoft', provider: 'microsoft', src: r.src };
    }
    if (p === 'deepl') return { text: (await deepl([text], sl, tl, s.deeplKey))[0] || '', translit: '', via: 'deepl', provider: 'deepl' };
    if (p === 'libre') return { text: (await libre([text], sl, tl, s.libreUrl, s.libreKey))[0] || '', translit: '', via: 'libre', provider: 'libre' };
    if (p === 'chrome') {
      const plain = s.slang !== false && SL.slangPlain ? SL.slangPlain(text, sl) : text;
      return { text: (await device([plain], sl, tl))[0], translit: '', via: 'chrome', provider: 'chrome' };
    }
    const r = await mymemoryFull(text, sl, tl);
    return { text: r.text, translit: '', via: 'mymemory', provider: 'mymemory', src: r.src };
  }

  /** Short sentence for the UI after a fallback ("Google is limiting requests — using MyMemory"). */
  function noteFor(first, firstErr, used) {
    if (!firstErr || first === used) return '';
    const who = NAMES[first] || first;
    const why = firstErr.blocked ? `${who} is limiting requests` : `${who} isn’t answering`;
    return `${why} — using ${NAMES[used] || used}`;
  }

  /** Best error to show when every provider failed. */
  function finalError(errs) {
    // (Chrome not being ready says nothing about why the others refused)
    if (errs.some((e) => !(e instanceof NotReady))) errs = errs.filter((e) => !(e instanceof NotReady));
    const real = errs.find((e) => !e.blocked);
    if (errs.length && errs.every((e) => e.blocked)) {
      const err = new Error('Translation services are limiting requests. Try again in a few minutes.');
      err.blocked = true;
      return err;
    }
    return real || errs[0] || new Error('Translation unavailable');
  }

  /** Romanization without Google: local tables, or (single words) a dictionary reading. */
  async function fallbackTranslit(text, sl) {
    const local = romanize(text, sl);
    if (local) return local;
    const t = String(text || '').trim();
    if (SL.dict && SL.dict.reading && t.length <= 12 && !/\s/.test(t)) {
      try {
        return await SL.dict.reading(t, sl);
      } catch {}
    }
    return '';
  }

  /** Translate one string. Returns { text, translit, via, note? }. */
  async function translate(text, sl, tl, opts = {}) {
    text = String(text || '').trim();
    if (!text) return { text: '', translit: '' };
    const s = opts.settings || (await SL.getSettings());
    const provider = opts.provider || s.translator;

    // background "readings" asks Google for the romanization of single words. Don't spend
    // MyMemory quota on those: if Google refuses, answer from local tables / dictionaries.
    if (opts.translit && opts.provider === 'google') {
      const k2 = ['translit', sl, tl, text].join('\u0001');
      const hit2 = cache.get(k2);
      if (hit2) return hit2;
      let r = null;
      if (!(await googleAllBlocked())) {
        try {
          r = await google(text, sl, tl);
        } catch {}
      }
      if (!r) r = { text: '', translit: '', via: 'local' };
      if (!r.translit) r.translit = await fallbackTranslit(text, sl);
      return r.translit ? cache.set(k2, r) : r;
    }

    const ck = [provider, sl, tl, text].join('\u0001');
    const hit = cache.get(ck);
    if (hit && (!opts.translit || hit.translit || hit.translitTried)) return hit;

    let res = null;
    const errs = [];
    const chain = chainFor(s, provider);
    for (const p of chain) {
      try {
        res = await runOne(p, text, sl, tl, s);
        if (errs.length) res.note = noteFor(chain[0], errs[0], p);
        break;
      } catch (e) {
        errs.push(e);
      }
    }
    if (!res) throw finalError(errs);

    if (!res.translit && opts.translit) {
      if (res.via !== 'google' && !(await googleAllBlocked())) {
        try {
          res.translit = (await google(text, sl, tl)).translit;
        } catch {}
      }
      if (!res.translit) res.translit = await fallbackTranslit(text, sl);
      res.translitTried = true;
    }
    return cache.set(ck, res);
  }

  async function googleAllBlocked() {
    for (const h of GOOGLE_HOSTS) if (!(await blocked(h.name))) return false;
    return true;
  }

  /** Translate many short lines (subtitle cues) in few requests. Returns string[] aligned to input.
   *  When Google refuses us and no DeepL/LibreTranslate is configured, small batches go line by
   *  line through MyMemory; large ones throw, so the player stops prefetching and translates
   *  each line when it is shown (MyMemory's free quota is too small for whole tracks). */
  async function translateBatch(lines, sl, tl) {
    const s = await SL.getSettings();
    const provider = s.translator;
    const out = new Array(lines.length);
    const todo = [];
    lines.forEach((l, i) => {
      const clean = String(l || '').replace(/\s*\n\s*/g, ' ').trim();
      const hit = cache.get([provider, sl, tl, clean].join('\u0001'));
      if (!clean) out[i] = '';
      else if (hit) out[i] = hit.text;
      else todo.push({ i, clean });
    });
    if (!todo.length) return out;

    const put = (item, text, via) => {
      out[item.i] = text;
      cache.set([provider, sl, tl, item.clean].join('\u0001'), { text, translit: '', via });
    };
    const viaDeepl = async (items) => {
      for (let k = 0; k < items.length; k += 50) {
        const part = items.slice(k, k + 50);
        const res = await deepl(part.map((p) => p.clean), sl, tl, s.deeplKey);
        part.forEach((p, j) => put(p, res[j] || '', 'deepl'));
      }
    };
    const viaLibre = async (items) => {
      for (let k = 0; k < items.length; k += 40) {
        const part = items.slice(k, k + 40);
        const res = await libre(part.map((p) => p.clean), sl, tl, s.libreUrl, s.libreKey);
        part.forEach((p, j) => put(p, res[j] || '', 'libre'));
      }
    };

    if (provider === 'deepl' && s.deeplKey) {
      try {
        await viaDeepl(todo);
        return out;
      } catch {}
    }
    if (provider === 'libre' && s.libreUrl) {
      try {
        await viaLibre(todo);
        return out;
      } catch {}
    }
    let msTried = false;
    const viaMicrosoft = async (items) => {
      msTried = true;
      const res = await msTranslate(items.map((p) => p.clean), sl, tl);
      items.forEach((p, j) => {
        if (res.texts[j]) put(p, res.texts[j], 'microsoft');
      });
    };
    const viaChrome = async (items) => {
      const res = await device(items.map((p) => (s.slang !== false && SL.slangPlain ? SL.slangPlain(p.clean, sl) : p.clean)), sl, tl);
      items.forEach((p, j) => res[j] && put(p, res[j], 'chrome'));
    };
    if (provider === 'microsoft') {
      try {
        await viaMicrosoft(todo);
        if (todo.every((t) => out[t.i] !== undefined)) return out;
      } catch {}
    }

    // Google: join lines with newlines, ~3500 chars per request, then split back.
    const chunks = [];
    let cur = [];
    let len = 0;
    for (const t of todo) {
      if (len + t.clean.length > 3500 && cur.length) {
        chunks.push(cur);
        cur = [];
        len = 0;
      }
      cur.push(t);
      len += t.clean.length + 1;
    }
    if (cur.length) chunks.push(cur);

    let refused = false;
    const runChunk = async (chunk) => {
      if (refused) return;
      try {
        const res = await google(chunk.map((c) => c.clean).join('\n'), sl, tl);
        const parts = res.text.split('\n');
        if (parts.length === chunk.length) {
          chunk.forEach((c, j) => put(c, parts[j].trim(), 'google'));
          return;
        }
      } catch (e) {
        if (e.blocked) {
          refused = true;
          return;
        }
      }
      // Line count drifted: translate one by one (small concurrency).
      for (let j = 0; j < chunk.length && !refused; j += 4) {
        await Promise.all(
          chunk.slice(j, j + 4).map(async (c) => {
            try {
              put(c, (await google(c.clean, sl, tl)).text, 'google');
            } catch (e) {
              if (e.blocked) refused = true;
            }
          })
        );
      }
    };
    if (!(await googleAllBlocked())) {
      for (let k = 0; k < chunks.length && !refused; k += 3) await Promise.all(chunks.slice(k, k + 3).map(runChunk));
    } else refused = true;

    let left = todo.filter((t) => out[t.i] === undefined);
    if (!left.length) return out;
    // Google refused or dropped lines: Microsoft's free translator takes whole tracks too.
    if (!msTried) {
      try {
        await viaMicrosoft(left);
      } catch {}
      left = todo.filter((t) => out[t.i] === undefined);
      if (!left.length) return out;
    }
    if (s.deeplKey) {
      try {
        await viaDeepl(left);
        return out;
      } catch {}
    }
    if (s.libreUrl) {
      try {
        await viaLibre(left);
        return out;
      } catch {}
    }
    try {
      await viaChrome(left);
    } catch {}
    left = todo.filter((t) => out[t.i] === undefined);
    if (!left.length) return out;
    if (left.length <= 8 && !(await blocked('mymemory'))) {
      // one at a time, one retry: MyMemory drops parallel or bursty requests now and then
      for (const c of left) {
        for (let attempt = 0; attempt < 2 && out[c.i] === undefined; attempt++) {
          try {
            put(c, await mymemory(c.clean, sl, tl), 'mymemory');
          } catch (e) {
            if (e.blocked) break;
            if (/no translation/i.test(e.message)) {
              out[c.i] = ''; // MyMemory only had junk for this line; not cached, Google may be back later
              break;
            }
          }
        }
      }
      const still = left.filter((t) => out[t.i] === undefined);
      if (!still.length) return out;
    }
    if (refused) {
      const err = new Error('Google and Microsoft are limiting requests — lines are translated as they are shown');
      err.blocked = true;
      throw err;
    }
    left.forEach((t) => {
      if (out[t.i] === undefined) out[t.i] = '';
    });
    return out;
  }

  // ---------------------------------------------------------------- lines made from the sound
  // A live line is often a piece of a sentence (“parce qu'il”), full of slang, and there is a new one
  // every few seconds. So the page sends the sentence's lines so far together, and gets a part for
  // each. Who is asked was measured on 70 stream lines, French and Chinese: Microsoft (a language
  // model behind Bing) reads them best, Chrome's own translator is close once the slang is said in
  // plain words (SL.slangPlain), and never refuses. A translator with the person's own key goes first.

  /** So many requests at once, and so many a minute. */
  class Budget {
    constructor(max, perMinute, now = Date.now) {
      Object.assign(this, { max, rate: perMinute / 60000, now, n: max, at: now() });
    }
    left() {
      const t = this.now();
      this.n = Math.min(this.max, this.n + Math.max(0, t - this.at) * this.rate);
      this.at = t;
      return this.n;
    }
    take() {
      if (this.left() < 1) return false;
      this.n--;
      return true;
    }
    /** Milliseconds until the next one. */
    wait() {
      return this.left() >= 1 ? 0 : Math.ceil((1 - this.n) / this.rate);
    }
  }
  const liveBudget = new Budget(12, 24);
  const draftBudget = new Budget(4, 10);

  // Languages that say things in another order: a part under each line would be the wrong part.
  const OTHER_ORDER = /^(zh|yue|ja|ko|tr|hi|fa|ur|bn|ta|te|mn|az|kk|uz)\b/;
  const NO_SPACES = /^(ja|zh|yue|th|lo|km|my)\b/;
  // English words a line doesn't end on.
  const DANGLING = /^(a|an|the|to|of|in|on|at|for|with|and|or|but|if|that|which|who|because|my|your|his|her|our|their|is|are|was|were|i|he|she|we|they|it|you)$/i;
  const bare = (w) => w.toLowerCase().replace(/[^\p{L}\p{N}']+/gu, '');

  /**
   * A sentence's translation, cut into a part for each of its lines. alone: each line translated on
   * its own (may be missing): what its part should have in common with. null when no cut looks right.
   */
  function splitSentence(whole, lines, alone, tl) {
    if (lines.length < 2) return [whole];
    const dense = NO_SPACES.test(tl || '');
    const words = dense ? [...whole] : whole.split(/\s+/).filter(Boolean);
    const n = words.length;
    if (n < lines.length) return null;
    const total = lines.reduce((m, l) => m + l.length, 0) || 1;
    const bag = (t) => {
      const m = new Map();
      for (const w of dense ? [...(t || '')] : (t || '').split(/\s+/)) if (bare(w)) m.set(bare(w), (m.get(bare(w)) || 0) + 1);
      return m;
    };
    const first = bag(alone && alone[0]);
    const rest = bag(alone && alone.slice(1).join(' '));
    const common = (from, to, b) => {
      const left = new Map(b);
      let c = 0;
      for (let i = from; i < to; i++) {
        const k = bare(words[i]);
        if ((left.get(k) || 0) > 0) {
          c++;
          left.set(k, left.get(k) - 1);
        }
      }
      return c;
    };
    const share = lines[0].length / total;
    let best = -1;
    let top = -Infinity;
    let fit = 0;
    for (let k = 1; k <= n - (lines.length - 1); k++) {
      const c = alone ? (common(0, k, first) + common(k, n, rest)) / n : 0;
      const w = words[k - 1];
      let score = c * 1.5 - Math.abs(k / n - share) * (alone ? 1 : 2.5);
      if (/[,;:，、；：]$/.test(w)) score += 0.15;
      else if (!dense && DANGLING.test(bare(w))) score -= 0.12;
      if (score > top) {
        top = score;
        best = k;
        fit = c;
      }
    }
    if (alone && fit < 0.45) return null;
    const join = (a) => a.join(dense ? '' : ' ').trim();
    const tail = splitSentence(join(words.slice(best)), lines.slice(1), alone && alone.slice(1), tl);
    return tail && [join(words.slice(0, best)), ...tail];
  }

  /**
   * The lines of one sentence as far as it was said. { lines, before?: earlier lines, sl, tl, draft? }
   * → { parts: one for each line, via }. draft: the last line is still being said; then nobody is
   * asked who might refuse the finished lines for it: { parts: null, wait: ms } when there is no one.
   */
  async function translateLive({ lines, before, sl, tl, draft }) {
    lines = (Array.isArray(lines) ? lines : []).slice(-8).map((l) => String(l || '').replace(/\s+/g, ' ').trim());
    if (!lines.some(Boolean)) return { parts: lines.map(() => '') };
    const s = await SL.getSettings();
    const base = SL.normLang(sl).split('-')[0];
    const ck = ['live', s.translator, s.slang !== false, sl, tl, ...lines].join('\u0001');
    // (what a draft got is for drafts: the finished line may have a better service to ask)
    const dk = 'draft\u0001' + ck;
    const hit = cache.get(ck) || (draft && cache.get(dk));
    if (hit) return hit;
    const gap = NO_SPACES.test(base) ? '' : ' ';
    const together = OTHER_ORDER.test(base) || OTHER_ORDER.test(SL.normLang(tl));
    const plain = (a) => (s.slang !== false && SL.slangPlain ? a.map((l) => SL.slangPlain(l, sl)) : a);
    /** One translation for all → the parts. Too different an order: all of it under each line. */
    const spread = (whole, alone) => {
      if (lines.length < 2) return [whole];
      const parts = together ? null : splitSentence(whole, lines, alone, SL.normLang(tl));
      if (parts) return parts;
      return whole.length <= (NO_SPACES.test(SL.normLang(tl)) ? 80 : 180) ? lines.map(() => whole) : splitSentence(whole, lines, null, SL.normLang(tl)) || lines.map(() => whole);
    };

    const ways = {
      async chrome() {
        const a = plain(lines);
        const many = lines.length > 1;
        const r = await device(many ? [a.join(gap), ...(together ? [] : a)] : a, sl, tl);
        return spread(r[0], many && !together ? r.slice(1) : null);
      },
      async microsoft() {
        // (its model knows Chinese slang better as it is; French better in plain words)
        const a = base === 'zh' || base === 'yue' ? lines : plain(lines);
        const ask = together ? [a.join(gap)] : a;
        const ctx = (Array.isArray(before) ? before : []).slice(-2).map((l) => String(l || '').replace(/\s+/g, ' ').trim().slice(-160)).filter(Boolean);
        let r = (await msTranslate([...ctx, ...ask], sl, tl, { oneRequest: true, together: true })).texts;
        r = r.slice(ctx.length);
        // Lines that came back joined: the sentence once more, in one piece.
        if (r.some((x, i) => !x && ask[i])) {
          if (draft) throw new Error('Microsoft joined the lines');
          r = [(await msTranslate([a.join(gap)], sl, tl, { oneRequest: true, together: true })).texts[0]];
          if (!r[0]) throw new Error('Microsoft has no translation for this');
          return spread(r[0]);
        }
        return together ? spread(r[0]) : r;
      },
      async google() {
        const a = plain(lines);
        const ask = lines.length > 1 && !together ? [a.join(gap), ...a] : [a.join(gap)];
        const r = (await google(ask.join('\n'), sl, tl)).text.split('\n').map((x) => x.trim());
        return spread(r[0], r.length === ask.length && ask.length > 1 ? r.slice(1) : null);
      },
      async deepl() {
        return spread((await deepl([lines.join(gap)], sl, tl, s.deeplKey, (before || []).slice(-3).join(gap)))[0]);
      },
      async libre() {
        return spread((await libre([plain(lines).join(gap)], sl, tl, s.libreUrl, s.libreKey))[0]);
      },
      async mymemory() {
        return spread((await mymemoryFull(plain(lines).join(gap), sl, tl)).text);
      },
    };

    if (draft) {
      try {
        return cache.set(dk, { parts: await ways.chrome(), via: 'chrome' });
      } catch {}
      // Online only while another service is there for the finished lines, and well within its limits.
      if ((await googleAllBlocked()) || (await blocked('microsoft'))) return { parts: null, wait: 30000 };
      if (liveBudget.left() < 5 || !draftBudget.take()) return { parts: null, wait: Math.max(1500, draftBudget.wait()) };
      liveBudget.take();
      try {
        return cache.set(dk, { parts: await ways.microsoft(), via: 'microsoft' });
      } catch {
        return { parts: null, wait: 20000 };
      }
    }

    const own = { deepl: s.deeplKey, libre: s.libreUrl, mymemory: true }[s.translator] ? [s.translator] : [];
    const errs = [];
    for (const p of [...new Set([...own, 'microsoft', 'chrome', 'google', 'mymemory'])]) {
      if (p === 'microsoft' && !liveBudget.take()) {
        errs.push(new Blocked('microsoft', 'Microsoft has been asked enough for now'));
        continue;
      }
      try {
        const parts = await ways[p]();
        if (!parts.some(Boolean)) throw new Error('No translation');
        return cache.set(ck, { parts, via: p });
      } catch (e) {
        errs.push(e);
      }
    }
    throw finalError(errs);
  }

  /** A language code as a provider spells it ('zh-CN' → Microsoft 'zh-Hans', 'he' → Google 'iw', …). */
  function langCode(provider, code, target = true) {
    if (provider === 'google') return gcode(code);
    if (provider === 'microsoft') return msCode(code);
    if (provider === 'deepl') return deeplLang(code, target);
    if (provider === 'libre') return libreLang(code);
    if (provider === 'mymemory') return mmCode(code);
    return SL.normLang(code);
  }

  // ---------------------------------------------------------------- word glosses
  // Short translations shown above words in subtitles ("glosses" message). One request per call
  // at most to each of Google and Microsoft (words one per line), cached in memory and in
  // storage.local 'gl2:<sl>-<tl>' = { word: gloss } ('' = no useful gloss), newest last, ≤ 20 000.
  // ('gl:' held glosses asked in line order, some shifted onto the wrong word: dropped in 2.2.2.)
  const GL_MAX = 20000;
  const GL_ASK = 80; // new words per call
  const glMaps = new Map(); // pair -> Map(word -> gloss)
  const glLoading = new Map();
  const glDirty = new Set();
  let glTimer = null;

  function glArea() {
    return SL.api && SL.api.storage && SL.api.storage.local;
  }

  async function glMap(pair) {
    if (glMaps.has(pair)) return glMaps.get(pair);
    if (glLoading.has(pair)) return glLoading.get(pair);
    const p = (async () => {
      const m = new Map();
      try {
        const a = glArea();
        const got = a ? (await a.get('gl2:' + pair))['gl2:' + pair] : null;
        if (got && typeof got === 'object') for (const [k, v] of Object.entries(got)) if (typeof v === 'string') m.set(k, v);
        if (a && a.remove) a.remove('gl:' + pair).catch(() => {});
        // 2.68.0 cut the first word off expressions' translations (“kom op” → “on”): those are
        // asked again, once
        if (a && !(await a.get('glv:' + pair))['glv:' + pair]) {
          for (const k of [...m.keys()]) if (/\s/.test(k)) m.delete(k);
          // (the cleaned list first, then the mark: stopped in between, it is cleaned again)
          await a.set({ ['gl2:' + pair]: Object.fromEntries(m) });
          await a.set({ ['glv:' + pair]: 269 });
        }
        // 2.75.0 asks Microsoft first for slang Google reads literally (crevé “flattened”): those
        // kept from Google are asked again, once
        const mf = MS_FIRST[pair.split('-')[0]];
        // (and again for the expressions with an apostrophe, which 2.75.0 wrote without one)
        if (a && mf && !((await a.get('glf:' + pair))['glf:' + pair] >= 276)) {
          for (const k of [...m.keys()]) if (mf.has(straight(k)) || (pair.startsWith('fr-') && k === 'as')) m.delete(k);
          await a.set({ ['gl2:' + pair]: Object.fromEntries(m) });
          await a.set({ ['glf:' + pair]: 276 });
        }
      } catch {}
      glMaps.set(pair, m);
      return m;
    })();
    glLoading.set(pair, p);
    try {
      return await p;
    } finally {
      glLoading.delete(pair);
    }
  }

  function glSave(pair) {
    glDirty.add(pair);
    if (glTimer) return;
    glTimer = setTimeout(async () => {
      glTimer = null;
      const a = glArea();
      const pairs = [...glDirty];
      glDirty.clear();
      if (!a) return;
      for (const pr of pairs) {
        const m = glMaps.get(pr);
        if (!m) continue;
        while (m.size > GL_MAX) m.delete(m.keys().next().value);
        try {
          await a.set({ ['gl2:' + pr]: Object.fromEntries(m) });
        } catch {}
      }
    }, 1500);
  }

  /** Trim a translation to a gloss of at most three words; '' when it says nothing new. */
  /** A gloss without notes or loose ends: "you (object)" → "you", "what / what" → "what", never
   *  ending on "/" or "(" (also for glosses kept from before). */
  function tidyGloss(g) {
    g = String(g || '')
      .replace(/\s*\([^)]*\)/g, '')
      .replace(/\s*\[[^\]]*\]/g, '')
      .replace(/\s*\([^)]*$/, '');
    if (g.includes('/')) g = [...new Set(g.split(/\s*\/\s*/).map((x) => x.trim()).filter(Boolean))].join(' / ');
    return g.replace(/[\s/,;:–-]+(…?)$/, '$1').trim();
  }

  function shortGloss(t, word, tl) {
    let g0 = tidyGloss(String(t || '').replace(/\s+/g, ' ').trim()).replace(/^[\s"'“”«»¿¡(]+|[\s"'“”«».,;:!?。、！？)]+$/g, '');
    if (!g0) return '';
    if (g0.toLocaleLowerCase() === String(word).toLocaleLowerCase()) return '';
    // 1–3 words (an expression: up to 5); a short phrase one word longer stays whole ("give it to me")
    // (a Japanese, Chinese or Korean word of three or more characters is often a whole phrase: お疲れ様でした)
    const w = String(word).trim();
    const max = /\s/.test(w) || (/^[\u3040-\u30ff\u3400-\u9fff々ー\uac00-\ud7af]+$/u.test(w) && [...w].length >= 3) ? 5 : 3;
    // alternatives ("I feel like / I can't wait to") are kept whole or left out, never cut in half
    const alts = g0.split(' / ');
    const words = (x) => x.split(' ').length;
    if (alts.length > 1) {
      let n = words(alts[0]);
      let k = 1;
      while (k < alts.length && n + words(alts[k]) <= max) n += words(alts[k++]);
      g0 = alts.slice(0, k).join(' / ');
    }
    const parts = g0.split(' ');
    if (parts.length > max + 1 || (parts.length === max + 1 && g0.length > (max === 5 ? 30 : 20))) g0 = parts.slice(0, max).join(' ');
    const cap = max === 5 ? 36 : 28;
    if (g0.length > cap) g0 = g0.slice(0, cap - 1).replace(/\s+\S*$/, '') + '…';
    g0 = tidyGloss(g0);
    // "Dog" for a lower-case "perro" → "dog" (German nouns keep their capital)
    return lowerGloss(g0, word, tl);
  }

  // "Dog" for a lower-case "perro" → "dog", each meaning ("did / Done" → "did / done"); German
  // nouns keep their capital, and so does "I".
  // Words English always writes with a capital (日本 “Japan”, الله “God”, juin “June”): the
  // capital is part of the English word, not the source's.
  const KEEP_CAP = new Set(['God', 'Allah', 'Jesus', 'Christ', 'Buddha', 'Christmas', 'Easter', 'Ramadan', 'Eid', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday', 'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December', 'Japan', 'Japanese', 'China', 'Chinese', 'Korea', 'Korean', 'Taiwan', 'Hong', 'Kong', 'Tokyo', 'Osaka', 'Kyoto', 'Beijing', 'Shanghai', 'Seoul', 'Busan', 'India', 'Indian', 'Hindi', 'Arabic', 'Arab', 'Egypt', 'Saudi', 'Dubai', 'Iran', 'Persian', 'Turkey', 'Turkish', 'Russia', 'Russian', 'Thai', 'Thailand', 'Vietnam', 'Vietnamese', 'Indonesia', 'Indonesian', 'Israel', 'Hebrew', 'Greek', 'Greece', 'English', 'England', 'Britain', 'British', 'America', 'American', 'Europe', 'European', 'Africa', 'Asia', 'Asian', 'France', 'French', 'Germany', 'German', 'Spain', 'Spanish', 'Italy', 'Italian', 'Portugal', 'Portuguese', 'Brazil', 'Mexico', 'Canada', 'Australia', 'London', 'Paris', 'New', 'York', 'Mr', 'Mrs', 'Ms', 'Dr', 'Internet']);
  function lowerGloss(g, word, tl) {
    // English “I” is always a capital (a service sometimes answers “i”, “i'm”)
    if (SL.normLang(tl).split('-')[0] === 'en') g = String(g).replace(/(^|[\s/(])i(?=$|[\s'’/),])/g, '$1I');
    if (SL.normLang(tl).split('-')[0] === 'de' || word !== String(word).toLocaleLowerCase()) return g;
    // “May” the month only from a script without capitals (五月), not “may” the verb (puede)
    const caseless = !/[\p{Lu}\p{Ll}]/u.test(word);
    const keep = (w) => KEEP_CAP.has(w) && (w !== 'May' || caseless);
    return String(g)
      .split(' / ')
      .map((x) => (/^\p{Lu}\p{Ll}/u.test(x) && !keep(x.split(/[\s'’]/)[0]) ? x.charAt(0).toLocaleLowerCase() + x.slice(1) : x))
      .join(' / ');
  }

  /** { [SL.normWord(word, sl)]: gloss } for the words; words without one are left out until asked. */
  // Elided French words (l', d', j'…): alone, the services return nothing; their full form is asked.
  // Slang Google reads word for word (crevé “flattened”, ça me saoule “it makes me drunk”,
  // galère “galley”) and Microsoft knows: asked of Microsoft first.
  // (keys keep the apostrophe as typed: “j’ai capté” is the list's “j'ai capté”)
  const straight = (k) => String(k).replace(/[’ʼ]/g, "'");
  const MS_FIRST = {
    fr: new Set(['il bosse', 'tu bosses', 'relou', 'relous', 'bosse', 'bosses', 'bossé', 'bosser', 'saoule', 'saoules', 'soûle', 'capté', 'captes', 'pigé', 'piger', 'nul', 'nulle', 'chiant', 'chiante', 'ouf', 'chelou', 'crevé', 'crevée', 'crevés', 'galère', 'galérer', 'bourré', 'bourrée', 'zarbi', 'daron', 'darons', 'daronne', 'kif', 'kiffe', 'kiffes', 'kiffer', 'foutre', 'bled', 'teuf', 'ça me saoule', 'ça me soûle', 'tu me saoules', "j'ai capté", "t'as capté", 'on se casse', 'je me casse', 'casse toi', "j'ai pigé", "t'as pigé", "c'est relou", "c'est nul", "c'est ouf", "c'est la galère", 'quelle galère', 'je me casse la tête', 'il pleut des cordes']),
  };
  const ELIDED = {
    // (and “a”, has: alone it reads as the English article, so it is asked as “il a” and the
    // pronoun dropped from the answer)
    // (and “as”, have: alone it reads “ace”, so it is asked as “tu as”; bosse, works, alone “bump”)
    fr: { l: 'le', d: 'de', j: 'je', c: 'ce', m: 'me', t: 'te', s: 'se', qu: 'que', n: 'ne', a: 'il a', as: 'tu as', bosse: 'il bosse', bosses: 'tu bosses' },
    it: { l: 'lo', d: 'di', un: 'una', c: 'ci', dell: 'della', nell: 'nella', sull: 'sulla', all: 'alla', quell: 'quella' },
  };
  // Pinyin with its tone marks (zěnme, xiǎng): Chinese read out, not translated. (Vietnamese
  // writes some of these letters, so not for a Vietnamese gloss.)
  // A word made of pinyin syllables (initial, final, optional r), checked position by position:
  // a regex (?:initial?final)+ backtracks exponentially on a long word that is not pinyin.
  const PY_INIT = ['zh', 'ch', 'sh', ...'bpmfdtnlgkhjqxrzcsyw', ''];
  const PY_FINAL = 'iang iong uang ang eng ing ong ian iao uan uai ai ei ao ou an en in un ia ie ua uo ue er a o e i u v'.split(' ');
  function pinyinWord(w) {
    const ok = [true];
    for (let i = 0; i < w.length; i++) {
      if (!ok[i]) continue;
      for (const a of PY_INIT) {
        if (!w.startsWith(a, i)) continue;
        for (const f of PY_FINAL) {
          if (!w.startsWith(f, i + a.length)) continue;
          const e = i + a.length + f.length;
          ok[e] = true;
          if (w[e] === 'r') ok[e + 1] = true;
        }
      }
    }
    return !!ok[w.length];
  }
  function romanized(t, sl, tl) {
    if (SL.normLang(sl).split('-')[0] !== 'zh') return false;
    const base = SL.normLang(tl).split('-')[0];
    if (base === 'vi') return false;
    // macron and caron vowels are pinyin's alone; acute and grave too where the gloss language
    // writes none of them (English, German, Dutch…)
    const g = String(t || '').normalize('NFC');
    if (/[āēīōūǎěǐǒǔǚǖǘǜ]/u.test(g)) return true;
    if (['es', 'fr', 'pt', 'it', 'ca', 'pl', 'cs', 'sk', 'hu', 'ro', 'ga', 'is', 'nl', 'sv', 'da', 'no', 'nb'].includes(base)) return false;
    // acute and grave alone: pinyin only when there are two or more and every word is made of
    // pinyin syllables (“chídào”), so “café” or “fiancé” stay
    if ((g.match(/[áàéèíìóòúù]/gu) || []).length < 2) return false;
    const bare = g.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
    return bare.split(/[\s']+/).filter(Boolean).every(pinyinWord);
  }
  async function glosses(words, sl, tl) {
    sl = SL.normLang(sl);
    tl = SL.normLang(tl);
    const out = {};
    if (!sl || !tl || SL.sameLang(sl, tl) || !Array.isArray(words)) return out;
    const pair = sl + '-' + tl;
    const m = await glMap(pair);
    const el = ELIDED[sl.split('-')[0]] || {};
    const own = (k) => Object.prototype.hasOwnProperty.call(el, k); // (not “constructor”…)
    const q = (k) => (own(k) ? el[k] : k); // the text asked for a word
    const todo = [];
    for (const w of words.slice(0, 400)) {
      const k = SL.normWord(w, sl);
      if (!k || Object.prototype.hasOwnProperty.call(out, k) || todo.includes(k)) continue;
      // (an elided word kept empty before its full form was asked: ask again)
      if (m.has(k) && !(own(k) && m.get(k) === '') && !romanized(m.get(k), sl, tl)) {
        const v = lowerGloss(tidyGloss(m.get(k)), k, tl);
        m.delete(k); // most recently used last
        m.set(k, v);
        out[k] = v;
      } else if (todo.length < GL_ASK && /\p{L}/u.test(k)) todo.push(k);
    }
    if (!todo.length) return out;
    // Words in the order of the line read as a sentence, and the services then move meanings
    // between neighbours ("avant de commencer si" came back "before / starting / if / you").
    // In alphabetical order they are a list.
    // (Chinese in its alphabetical order is in pinyin order, and Microsoft then answers with the
    // pinyin, “nǐ zěnme le”: Chinese, Japanese and Korean go in character order.)
    const cjk = ['zh', 'ja', 'ko', 'yue'].includes(sl.split('-')[0]);
    const ask = [...new Set(todo.map(q))].sort((a, b) => (cjk ? (a < b ? -1 : a > b ? 1 : 0) : a.localeCompare(b, sl)));
    let got = null;
    if (!(await googleAllBlocked())) {
      try {
        const r = await google(ask.join('\n'), sl, tl);
        const parts = r.text.split('\n');
        // (a list that came back as its pinyin, “nǐ zěnme le”, is no translation: the next service)
        if (parts.length === ask.length && !(parts.filter((x) => romanized(x, sl, tl)).length * 2 > parts.length)) got = parts.map((x) => (romanized(x, sl, tl) ? null : x));
      } catch {}
    }
    // (slang Google reads word for word: Microsoft's answer first, Google's if it has none)
    const mf = MS_FIRST[sl.split('-')[0]];
    const held = got && mf ? got.slice() : null;
    if (held) ask.forEach((x, i) => mf.has(straight(x)) && (got[i] = null));
    // none (or some, read out as pinyin): those from Microsoft
    const left = got ? ask.filter((x, i) => got[i] == null) : ask;
    if (left.length && !(await blocked('microsoft'))) {
      try {
        const ms = (await msTranslate(left, sl, tl, { oneRequest: true, numbered: true })).texts;
        if (!got) got = ms;
        else left.forEach((x, i) => (got[ask.indexOf(x)] = ms[i]));
      } catch {}
    }
    if (held && got) held.forEach((x, i) => got[i] == null && (got[i] = x));
    if (!got) return out;
    const res = todo.map((k) => got[ask.indexOf(q(k))]);
    todo.forEach((k, i) => {
      if (res[i] == null || romanized(res[i], sl, tl)) return; // not answered: ask again another time
      // (asked with a pronoun before it, “il a” → “he has”: the pronoun's word goes)
      const ans = own(k) && / /.test(el[k]) && / /.test(String(res[i]).trim()) ? String(res[i]).trim().replace(/^\S+\s+/, '') : res[i];
      const gl = shortGloss(ans, k, tl); // (against the word itself: m' → "me" is news)
      m.set(k, gl);
      out[k] = gl;
    });
    glSave(pair);
    return out;
  }

  /** Which free services are currently refusing us: [{ provider, until, reason }]. */
  async function status() {
    const list = await SL.net.blockList();
    // Edge's token endpoint is an internal detail: Microsoft answers through Bing meanwhile.
    return Object.entries(list)
      .filter(([provider]) => provider !== 'microsoft.edge')
      .map(([provider, b]) => ({ provider, until: b.until, reason: b.reason }));
  }

  SL.translate = translate;
  SL.translateBatch = translateBatch;
  SL.translateStatus = status;
  SL.translateLive = translateLive;
  SL.splitSentence = splitSentence;
  SL.Budget = Budget;
  SL.deviceTranslate = device;
  SL.chromeCode = chromeCode;
  SL.chromeGotPack = (sl, tl) => hasPack(chromeCode(sl) + '>' + chromeCode(tl, true), true);
  SL.googleRequest = googleRequest;
  SL.googleAllBlocked = googleAllBlocked;
  SL.mymemory = mymemoryFull;
  SL.msTranslate = msTranslate;
  SL.msLookup = msLookup;
  SL._msReset = () => {
    edgeTok = null;
    bing = null;
    glMaps.clear();
  };
  SL.glosses = glosses;
  SL.langCode = langCode;
  SL.romanize = romanize;
  SL.gcode = gcode;
  SL.shortGloss = shortGloss;
  SL.tidyGloss = tidyGloss;
  SL.romanizedGloss = romanized;
})(typeof globalThis !== 'undefined' ? globalThis : self);
