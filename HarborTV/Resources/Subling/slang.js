/* Subling — slang and gaming words a dictionary doesn't have, or gives another meaning for.
 * The lists are in slang-data.js; a language's list is read the first time it is needed.
 *   SL.slang(word, lang, line?)  the word card's line. With the line it is in, an expression around
 *                                the word wins over the word (“dingue” in “c'est une dingue”).
 *   SL.slangIn(text, lang)       the slang in a line
 *   SL.slangPlain(text, lang)    the line with its slang said in plain words, for a translator
 */
(function (g) {
  const SL = (g.SL = g.SL || {});

  const DENSE = /^(zh|ja|yue)/;
  const HAN = /^\p{Script=Han}$/u;
  // Plain words are only put in where that was measured to help the translators.
  const PLAIN = /^(fr|zh)/;
  // What may follow a Korean word inside the same written word.
  const KO_TAIL = /^(이|가|은|는|을|를|에|도|만|야|아|이야|이다|이네|임|의|로|으로|랑|이랑|하고|까지|부터|들|님|요|이요|네|죠|지|다|냐|라|이라|라고|인데|ㅋ+|ㅎ+|ㅠ+)$/;
  // Somebody is being spoken to: “mais gros, …”, “merci le sang”.
  const CALL = /(^|[,.!?…:;«“"-]\s*|(^|[^\p{L}])(mais|non|nan|ouais|oui|si|wesh|wsh|bah|ben|oh|ah|eh|hé|hey|vas-y|allez|merci|salut|bonjour|bonsoir|coucou|plus|désolé|sérieux|franchement|putain|bravo|tranquille|t'inquiète|là|toi|et|ok|yo)\s+)$/iu;
  const CALLED = /^\s*($|[,.!?…:;»”"])/u;

  const norm = (s) =>
    String(s || '')
      .normalize('NFC')
      .toLowerCase()
      .replace(/[’ʼ‘`´]/g, "'")
      .replace(/\s+/g, ' ')
      .trim();

  const lists = new Map();

  /** base language → { forms: Map(normal form → [entry, …]), atoms: the longest expression, in words (or characters) } */
  function list(lang) {
    const base = lang.split('-')[0] === 'yue' ? 'zh' : lang.split('-')[0];
    if (lists.has(base)) return lists.get(base);
    const data = (SL.SLANG_DATA || {})[base];
    const dense = DENSE.test(base);
    let l = null;
    if (data) {
      l = { forms: new Map(), atoms: 1 };
      for (const line of data.split('\n')) {
        const eq = line.indexOf(' = ');
        if (eq < 0) continue;
        const marks = /^[!?@]*/.exec(line)[0];
        const forms = line.slice(marks.length, eq).split(',').map((x) => x.trim()).filter(Boolean);
        const [gl, pl, note] = line.slice(eq + 3).split('|').map((x) => x.trim());
        const glosses = gl.split(/\s*;;\s*/);
        const plains = pl ? pl.split(',').map((x) => x.trim()) : [];
        forms.forEach((f, i) => {
          // Chinese: “简/繁”, each with the plain words in its own script.
          const two = base === 'zh' ? f.split('/') : [f];
          const plain = (plains.length > 1 ? plains[i] : plains[0]) || '';
          const p2 = base === 'zh' ? plain.split('/') : [plain];
          two.forEach((form, k) => {
            const e = {
              word: form,
              gloss: glosses.length > 1 ? glosses[i] : glosses[0],
              plain: two.length > 1 ? p2[k] || p2[0] : p2[0],
              plainHant: p2[1] || p2[0],
              both: two.length < 2, // written the same in both scripts
              note: note || '',
              vulgar: marks.includes('!'),
              card: marks.includes('?') || (dense && [...form].length < 2),
              call: marks.includes('@'),
            };
            const key = norm(form);
            const same = l.forms.get(key);
            if (same) same.push(e);
            else l.forms.set(key, [e]);
            l.atoms = Math.max(l.atoms, dense ? [...form].length : (form.match(/[\p{L}\p{N}]+/gu) || []).length);
          });
        });
      }
    }
    lists.set(base, l);
    return l;
  }

  const said = (e, lang) => (e.both && /^(zh-TW|zh-Hant|zh-HK|yue)/i.test(lang) ? e.plainHant : e.plain);
  const out = (e, lang) => {
    const r = { word: e.word, gloss: e.gloss };
    const p = said(e, lang);
    if (p && norm(p) !== norm(e.word)) r.plain = p;
    if (e.note) r.note = e.note;
    if (e.vulgar) r.register = 'vulgar';
    return r;
  };

  /** The slang in a line, from left to right, the longest first: [{ e, at, end, key }]. card: the card-only ones too. */
  function find(text, lang, card) {
    const l = list(lang);
    const res = [];
    if (!l || !text) return res;
    const pick = (key, at, end) => {
      const es = l.forms.get(key);
      if (!es) return null;
      return es.find((e) => (card || !e.card) && (!e.call || (CALL.test(norm(text.slice(0, at)) + (/\s$/.test(text.slice(0, at)) ? ' ' : '')) && CALLED.test(text.slice(end))))) || null;
    };
    if (DENSE.test(lang)) {
      const low = text.toLowerCase();
      if (low.length !== text.length) return res;
      for (let i = 0; i < text.length; ) {
        let hit = null;
        for (let n = Math.min(l.atoms, text.length - i); n > 0 && !hit; n--) {
          const key = low.slice(i, i + n);
          if (!l.forms.has(key)) continue;
          // “666” is not part of a longer number, “nb” not of a longer word.
          if (/^[a-z0-9]/.test(key) && i && /[a-z0-9]/.test(low[i - 1])) continue;
          if (/[a-z0-9]$/.test(key) && /[a-z0-9]/.test(low[i + n] || '')) continue;
          const e = pick(key, i, i + n);
          if (e) hit = { e, at: i, end: i + n, key };
        }
        if (hit) res.push(hit);
        i = hit ? hit.end : i + 1;
      }
      return res;
    }
    const at = [...text.matchAll(/[\p{L}\p{N}]+/gu)].map((m) => [m.index, m.index + m[0].length]);
    const ko = /^ko/.test(lang);
    for (let i = 0; i < at.length; ) {
      let hit = null;
      for (let n = Math.min(l.atoms, at.length - i); n > 0 && !hit; n--) {
        const a = at[i][0];
        const z = at[i + n - 1][1];
        const raw = text.slice(a, z);
        if (/[^\p{L}\p{N}\s'’ʼ-]/u.test(raw)) continue; // not across a comma or a full stop
        let key = norm(raw);
        let end = z;
        if (ko && !l.forms.has(key)) {
          for (let k = 1; k <= 3 && k < key.length - 1; k++) {
            if (l.forms.has(key.slice(0, -k)) && KO_TAIL.test(key.slice(-k))) {
              key = key.slice(0, -k);
              end = z - k;
              break;
            }
          }
        }
        const e = pick(key, a, end);
        if (e) hit = { e, at: a, end, key, n };
      }
      if (hit) res.push(hit);
      i += hit ? hit.n : 1;
    }
    return res;
  }

  /** The word as it is in the list, else without its ending (a plural, a feminine). */
  function lookup(word, lang) {
    const l = list(lang);
    const w = norm(word);
    if (!l || !w) return null;
    const best = (k) => {
      const es = l.forms.get(k);
      return es ? es.find((e) => !e.call) || es[0] : null;
    };
    const hit = best(w);
    if (hit || DENSE.test(lang) || w.length < 4) return hit;
    const base = lang.split('-')[0];
    if (base === 'ko') {
      for (let k = 1; k <= 3 && k < w.length - 1; k++) if (KO_TAIL.test(w.slice(-k)) && best(w.slice(0, -k))) return best(w.slice(0, -k));
      return null;
    }
    const cut = { fr: /(es|s|x|e)$/, es: /(es|s)$/, pt: /(es|s)$/, de: /(en|er|es|em|e|s)$/ }[base];
    const m = cut && cut.exec(w);
    for (let k = m ? m[0].length : 0; k > 0; k--) if (best(w.slice(0, -k))) return best(w.slice(0, -k));
    return null;
  }

  /** { word, gloss, plain?, note?, register? } | null */
  SL.slang = (word, lang, line) => {
    lang = SL.normLang ? SL.normLang(lang) : String(lang || '');
    const w = norm(word);
    if (!w) return null;
    if (line) {
      const around = find(String(line), lang, true).filter((h) => h.key.length > w.length && (DENSE.test(lang) ? h.key.includes(w) : ` ${h.key.replace(/['-]/g, ' ')} `.includes(` ${w.replace(/['-]/g, ' ')} `)));
      // (“frère” in “vas-y frère”: the expression; but not a small word in it, “y”, “la”, “une”)
      if (around.length && (w.length > 3 || (DENSE.test(lang) && HAN.test(w[0])) || !lookup(word, lang))) if (w.length > 2 || DENSE.test(lang)) return out(around[0].e, lang);
    }
    const e = lookup(word, lang);
    return e ? out(e, lang) : null;
  };

  /** Slang in a line: [{ word, gloss, plain?, … }] */
  SL.slangIn = (text, lang) => {
    lang = SL.normLang ? SL.normLang(lang) : String(lang || '');
    return find(String(text || ''), lang, false).map((h) => out(h.e, lang));
  };

  SL.slangPlain = (text, lang) => {
    lang = SL.normLang ? SL.normLang(lang) : String(lang || '');
    text = String(text || '');
    if (!PLAIN.test(lang)) return text;
    let res = '';
    let last = 0;
    for (const h of find(text, lang, false)) {
      let p = said(h.e, lang);
      const was = text.slice(h.at, h.end);
      if (!p || norm(p) === norm(was)) continue;
      const c = was.charAt(0);
      if (c !== c.toLowerCase()) p = p.charAt(0).toUpperCase() + p.slice(1);
      res += text.slice(last, h.at) + p;
      last = h.end;
    }
    return res + text.slice(last);
  };
})(typeof globalThis !== 'undefined' ? globalThis : self);
