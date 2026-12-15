/* Subling — dictionaries, example sentences, pronunciation audio, word frequency and gender.
 * Sources: Google Translate dictionary data, Microsoft's dictionary (when Google refuses us),
 * English Wiktionary, Jisho (Japanese), Tatoeba, MyMemory as the last resort; frequency ranks
 * from hermitdave/FrequencyWords (OpenSubtitles 2018, CC BY-SA 4.0); grammatical gender from
 * English Wiktionary's headword lines.
 */
(function (g) {
  const SL = (g.SL = g.SL || {});
  const { fetchT, getJSON, LRU, stripHtml, bufToB64, decodeEntities, blocked, block, Blocked } = SL.net;
  const cache = new LRU(800);
  const shortCache = new LRU(200, 5 * 60 * 1000);

  /** keep: don't remember an empty answer (the source may only have refused this time). */
  async function cached(key, fn, keep) {
    const hit = cache.get(key);
    if (hit !== undefined) return hit;
    const v = await fn();
    return keep && !v ? v : cache.set(key, v);
  }

  // The card's headline is Google's own translation of the word ('t', the most common meaning:
  // perro → "dog"); the dictionary ('bd') follows, each part of speech's terms by score and the
  // parts of speech by their best score, so a rare sense never leads.
  function parseGoogleWord(j, sl) {
    const sentences = j.sentences || [];
    const tr = sentences.find((s) => s.src_translit);
    const groups = (j.dict || []).map((d) => {
      const entries = (d.entry || []).slice().sort((a, b) => (b.score || 0) - (a.score || 0));
      return {
        pos: d.pos || '',
        terms: (entries.length ? entries.map((e) => e.word) : d.terms || []).filter(Boolean).slice(0, 8),
        base: d.base_form || '',
        top: entries.length ? entries[0].score || 0 : 0,
      };
    });
    let translation = sentences.filter((s) => s.trans != null).map((s) => s.trans).join('').trim();
    const lead = translation.toLowerCase();
    // the group that has the headline term first, then by best score
    const has = (g0) => g0.terms.some((t) => String(t).toLowerCase() === lead);
    const dict = groups
      .map((g0, i) => ({ g0, i }))
      .sort((a, b) => (has(b.g0) ? 1 : 0) - (has(a.g0) ? 1 : 0) || b.g0.top - a.g0.top || a.i - b.i)
      .map(({ g0 }) => ({ pos: g0.pos, terms: g0.terms, base: g0.base }));
    if (!translation && dict[0] && dict[0].terms[0]) translation = dict[0].terms[0];
    const defs = (j.definitions || []).map((d) => ({
      pos: d.pos || '',
      entries: (d.entry || []).slice(0, 4).map((e) => ({ gloss: e.gloss || '', example: e.example || '' })),
    }));
    const examples = ((j.examples && j.examples.example) || []).slice(0, 5).map((e) => stripHtml(e.text));
    const synonyms = (j.synsets || [])
      .flatMap((s) => (s.entry || []).flatMap((e) => e.synonym || []))
      .slice(0, 8);
    const base = (dict.find((d) => d.base) || {}).base || '';
    return { translation, translit: tr ? tr.src_translit : '', dict, defs, examples, synonyms, base, src: j.src || sl, via: 'google', provider: 'google' };
  }

  // Wiktionary glosses like "plural of casa", "first-person singular present indicative of tener".
  const FORM_OF = /\b(form|inflection|plural|singular|participle|gerund|tense|person|imperative|infinitive|indicative|subjunctive|feminine|masculine|neuter|comparative|superlative|diminutive|conjugation|genitive|dative|accusative|nominative|instrumental|locative|vocative|alternative|spelling|romanization|contraction|clipping|abbreviation)\b/i;
  function baseFromWiki(w, word) {
    for (const p of (w && w.entries) || []) {
      for (const d of p.defs) {
        if (!FORM_OF.test(d.text)) continue;
        const m = d.text.match(/\bof\s+([\p{L}\p{M}'’-]+(?:\s[\p{L}\p{M}'’-]+)?)\s*(?:[:;,.(]|$)/u);
        if (m && m[1] && m[1].toLowerCase() !== String(word).toLowerCase()) return m[1].replace(/\s+$/, '');
      }
    }
    return '';
  }

  /** Text without its (parenthesised (even nested)) asides. */
  function dropParens(t) {
    let prev;
    do {
      prev = t;
      t = t.replace(/\([^()]*\)/g, '');
    } while (t !== prev);
    return t.replace(/[()]/g, '');
  }

  /** Short gloss from the first ordinary Wiktionary sense: "house, building". The first sense is
   *  the main one; a long first sense is cut to its head ("dog (any member of … (…), …)" → "dog")
   *  rather than skipped, which used to put a rare sense first (perro → "clothes peg"). */
  function wikiGloss(w) {
    for (const p of (w && w.entries) || []) {
      for (const def of p.defs) {
        if (FORM_OF.test(def.text) && /\bof\b/.test(def.text)) continue;
        let t = dropParens(def.text).split(/[;:]/)[0].replace(/\s+/g, ' ').trim().replace(/[.,]$/, '').replace(/\s+,/g, ',');
        if (t.length > 60) t = t.split(',')[0].trim();
        if (t && t.length <= 60) return t;
      }
    }
    return '';
  }

  /** Word lookup without Google: MyMemory translation (+ its alternatives), base form and,
   *  if MyMemory is out too, the first English Wiktionary sense as the gloss. */
  async function fallbackWord(word, sl, tl, googleErr) {
    const [mm, wiki] = await Promise.all([
      SL.mymemory(word, sl, tl).catch((e) => ({ err: e })),
      wiktionary(word, sl).catch(() => ({ entries: [] })),
    ]);
    const base = baseFromWiki(wiki, word);
    let translit = '';
    try {
      translit = SL.romanize(word, sl) || (await reading(word, sl));
    } catch {}
    const g0 = googleErr && googleErr.blocked ? 'Google is limiting requests' : 'Google isn’t answering';
    // For English, a dictionary sense beats a translation-memory hit for single words
    // (MyMemory answers дом with "Bul.", घर with "Homepage"). Inflected forms ("plural of
    // casa") keep MyMemory's wording.
    const gloss = SL.normLang(tl) === 'en' && !/\s/.test(String(word).trim()) ? wikiGloss(wiki) : '';
    if (!mm.err && mm.text) {
      const main = gloss || mm.text.trim();
      const seen = new Set([main.toLowerCase(), String(word).toLowerCase()]);
      const alts = [];
      const want = String(word).trim().toLowerCase();
      for (const m of mm.matches || []) {
        const t = decodeEntities(m.translation || '').trim();
        // only clean hits for exactly this word (translation memories are noisy)
        if (!t || t.length > 40 || !/\p{L}/u.test(t) || /[.!?”"»)]$/.test(t) || seen.has(t.toLowerCase())) continue;
        if (Number(m.quality || 0) < 50 || Number(m.match || 0) < 0.95 || (m.segment && String(m.segment).trim().toLowerCase() !== want)) continue;
        seen.add(t.toLowerCase());
        alts.push(t);
        if (alts.length >= 6) break;
      }
      if (gloss && !seen.has(mm.text.trim().toLowerCase()) && /\p{L}/u.test(mm.text)) alts.unshift(mm.text.trim());
      return {
        translation: main,
        translit,
        dict: alts.length ? [{ pos: '', terms: alts.slice(0, 6), base }] : [],
        defs: [],
        examples: [],
        synonyms: [],
        base,
        src: sl,
        via: gloss ? 'wiktionary' : 'mymemory',
        provider: gloss ? 'wiktionary' : 'mymemory',
        note: `${g0} — using ${gloss ? 'Wiktionary and MyMemory' : 'MyMemory'}`,
      };
    }
    const first = wiki.entries && wiki.entries[0] && wiki.entries[0].defs[0];
    if (first && SL.normLang(tl) === 'en') {
      return {
        translation: first.text.length > 90 ? first.text.slice(0, 88) + '…' : first.text,
        translit,
        dict: [],
        defs: [],
        examples: [],
        synonyms: [],
        base,
        src: sl,
        via: 'wiktionary',
        provider: 'wiktionary',
        note: `${g0} — showing Wiktionary`,
      };
    }
    const errs = [googleErr, mm.err].filter(Boolean);
    if (errs.length && errs.every((e) => e.blocked)) {
      const e = new Error('Translation services are limiting requests. Try again in a few minutes.');
      e.blocked = true;
      throw e;
    }
    throw (mm.err && !mm.err.blocked ? mm.err : googleErr) || new Error('Translation unavailable');
  }

  /** Word lookup through Microsoft: its translation as the headline, its dictionary (by part of
   *  speech, most likely first) after it, base form from Wiktionary. */
  async function microsoftWord(word, sl, tl, googleErr) {
    const [tr, look, wiki] = await Promise.all([
      SL.msTranslate([word], sl, tl),
      SL.msLookup(word, sl, tl).catch((e) => {
        if (e.blocked) throw e;
        return [];
      }),
      wiktionary(word, sl).catch(() => ({ entries: [] })),
    ]);
    let translation = String(tr.texts[0] || '').trim();
    const same = (a, b) => String(a).toLocaleLowerCase() === String(b).toLocaleLowerCase();
    if ((!translation || same(translation, word)) && look[0]) translation = look[0].term;
    if (!translation) throw new Error('Microsoft has no translation for this');
    const base = baseFromWiki(wiki, word);
    const groups = new Map();
    for (const t of look) {
      if (!groups.has(t.pos)) groups.set(t.pos, []);
      const list = groups.get(t.pos);
      if (!list.some((x) => same(x, t.term))) list.push(t.term);
    }
    const has = (terms) => terms.some((t) => same(t, translation));
    const dict = [...groups.entries()]
      .sort((a, b) => (has(b[1]) ? 1 : 0) - (has(a[1]) ? 1 : 0))
      .map(([pos, terms]) => ({ pos, terms: terms.slice(0, 8), base }));
    let translit = '';
    try {
      translit = SL.romanize(word, sl) || (await reading(word, sl));
    } catch {}
    const g0 = googleErr && googleErr.blocked ? 'Google is limiting requests' : 'Google isn’t answering';
    return { translation, translit, dict, defs: [], examples: [], synonyms: [], base, src: tr.src || sl, via: 'microsoft', provider: 'microsoft', note: `${g0} — using Microsoft` };
  }

  /** Google: word translations by part of speech, base form, transliteration,
   *  monolingual definitions and example phrases. Falls back to MyMemory + Wiktionary
   *  (result has via/note) when Google refuses us. */
  async function googleWord(word, sl, tl) {
    const key = ['g', word, sl, tl].join('|');
    const hit = cache.get(key) || shortCache.get(key);
    if (hit !== undefined) return hit;
    let gErr = null;
    if (!(await SL.googleAllBlocked())) {
      try {
        const j = await SL.googleRequest(word, sl, tl, ['t', 'bd', 'rm', 'md', 'ex', 'ss'], { get: true });
        return cache.set(key, parseGoogleWord(j, sl));
      } catch (e) {
        gErr = e;
      }
    } else gErr = new Blocked('google', 'Google is limiting requests');
    // Fallback results are not cached for long: Google may be back in a few minutes.
    let fb = null;
    if (!(await blocked('microsoft'))) {
      try {
        fb = await microsoftWord(word, sl, tl, gErr);
      } catch {}
    }
    if (!fb) fb = await fallbackWord(word, sl, tl, gErr);
    shortCache.set(key, fb);
    return fb;
  }

  function wikiParse(list) {
    return list
      .map((p) => ({
        pos: p.partOfSpeech || '',
        defs: (p.definitions || [])
          .map((d) => ({
            text: stripHtml(d.definition),
            examples: (d.parsedExamples || [])
              .slice(0, 2)
              .map((e) => ({ text: stripHtml(e.example), translation: stripHtml(e.translation || '') }))
              .concat(!(d.parsedExamples || []).length ? (d.examples || []).slice(0, 2).map((e) => ({ text: stripHtml(e), translation: '' })) : []),
          }))
          // (“inflection of aller:” lists its forms in one definition, and Wiktionary sends each
          // of them again as its own: shown once)
          .filter((d, i, a) => d.text && !a.slice(0, i).some((e) => e.text.includes('\n') && e.text.split('\n').includes(d.text)))
          .slice(0, 6),
      }))
      .filter((p) => p.defs.length);
  }

  /** Raw wikitext of an English Wiktionary page ('' when missing). */
  function wikitext(page) {
    return cached(['wt', page].join('|'), async () => {
      const j = await getJSON(
        `https://en.wiktionary.org/w/api.php?action=parse&page=${encodeURIComponent(page)}&prop=wikitext&format=json&formatversion=2&redirects=1&origin=*`,
        { headers: { Accept: 'application/json' } }
      );
      return (j.parse && j.parse.wikitext) || '';
    }).catch(() => ''); // refused or offline: not kept, so it is asked again
  }

  // Simplified Chinese pages are usually soft redirects to the traditional one: {{zh-see|學習}}.
  async function zhSee(word) {
    const m = (await wikitext(word)).match(/\{\{zh-see\|([^|}]+)/);
    return m ? m[1].trim() : '';
  }

  /** English Wiktionary definitions for the word in the given language. */
  function wiktionary(word, lang, depth = 0) {
    const key = SL.wiktionaryKey(lang);
    const names = SL.wiktionaryNames ? SL.wiktionaryNames(lang) : [SL.langName(lang)];
    return cached(['w', word, key].join('|'), async () => {
      const tries = [word];
      const lower = word.toLowerCase();
      if (lower !== word) tries.push(lower);
      const cap = lower.charAt(0).toUpperCase() + lower.slice(1);
      if (cap !== word && cap !== lower) tries.push(cap);
      for (const w of tries) {
        let j;
        try {
          j = await getJSON(`https://en.wiktionary.org/api/rest_v1/page/definition/${encodeURIComponent(w)}?redirect=true`, {
            headers: { Accept: 'application/json' },
          });
        } catch {
          continue;
        }
        let list = j[key];
        if (!list && key === 'zh') list = j['cmn'] || j['yue'];
        // Smaller languages (and Norwegian) come grouped under "other" with their full name.
        if (!list && Array.isArray(j.other)) {
          const hits = j.other.filter((x) => names.includes(x.language));
          if (hits.length) list = hits;
        }
        if (!list) continue;
        const entries = wikiParse(list);
        if (entries.length) return { word: w, entries, url: `https://en.wiktionary.org/wiki/${encodeURIComponent(w)}#${encodeURIComponent((names[0] || '').replace(/ /g, '_'))}` };
      }
      if (key === 'zh' && !depth) {
        const see = await zhSee(word);
        if (see && see !== word) {
          const r = await wiktionary(see, lang, 1);
          if (r.entries.length) return r;
        }
      }
      return { word, entries: [] };
    });
  }

  // ---------- readings (furigana, pinyin, romanization) without Google ----------
  const KANJI = /[㐀-鿿豈-﫿々]/;
  const isKana = (c) => /[ぁ-ヿ]/.test(c);
  const toHira = (s) => s.replace(/[ァ-ヶ]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 0x60));

  /** Reading of an inflected Japanese token from its dictionary entry:
   *  食べました + 食べる/たべる → たべました. '' if they don't line up. */
  function jaReadingFromDict(token, dictWord, dictReading) {
    if (!dictWord || !dictReading) return '';
    if (token === dictWord) return toHira(dictReading);
    // longest common prefix that ends where the dictionary form's okurigana begins
    const w = [...dictWord];
    const r = [...toHira(dictReading)];
    // strip the kana tail of the dictionary form from its reading
    let tailW = 0;
    while (tailW < w.length && isKana(w[w.length - 1 - tailW]) && toHira(w[w.length - 1 - tailW]) === r[r.length - 1 - tailW]) tailW++;
    const stemW = w.slice(0, w.length - tailW).join('');
    const stemR = r.slice(0, r.length - tailW).join('');
    if (!stemW || !token.startsWith(stemW)) return '';
    const rest = token.slice(stemW.length);
    if (KANJI.test(rest)) return '';
    return stemR + toHira(rest);
  }

  async function jaReading(word) {
    if (!KANJI.test(word)) return '';
    const res = await jisho(word);
    for (const d of res) {
      if (d.word === word && d.reading) return toHira(d.reading);
    }
    for (const d of res.slice(0, 2)) {
      const r = jaReadingFromDict(word, d.word, d.reading);
      if (r) return r;
    }
    return '';
  }

  async function zhReading(word, lang) {
    const field = SL.normLang(lang) === 'yue' ? 'c' : 'm';
    const re = new RegExp('\\|' + field + '=([^|\\n}]+)');
    let text = await wikitext(word);
    const see = text.match(/\{\{zh-see\|([^|}]+)/);
    if (see) text = await wikitext(see[1].trim());
    const m = text.match(re);
    if (!m) return '';
    const r = m[1].split(/[,;]/)[0].trim();
    // Wiktionary writes 一 and 不 as themselves in pinyin (一dìng), to show their changing tone.
    return field === 'm' ? r.replace(/一/g, 'yī').replace(/不/g, 'bù') : r;
  }

  /** Reading / romanization of one word from free dictionaries and local tables:
   *  Japanese → hiragana (Jisho), Chinese → pinyin, Cantonese → Jyutping (Wiktionary),
   *  Korean, Cyrillic, Greek, Georgian, Armenian, Devanagari → Latin (local). */
  function reading(word, lang) {
    const code = SL.normLang(lang);
    word = String(word || '').trim();
    if (!word) return Promise.resolve('');
    const own = /^zh-/.test(code) && SL.pinyin ? SL.pinyin(word, true) : '';
    if (own) return Promise.resolve(own);
    return cached(['r', word, code].join('|'), async () => {
      if (code === 'ja') return jaReading(word);
      if (/^(zh-CN|zh-TW|yue)$/.test(code)) return zhReading(word, code);
      return SL.romanize ? SL.romanize(word, code) : '';
    }, true);
  }

  /** Jisho.org (Japanese): readings, meanings, JLPT level, common-word flag. */
  function jisho(word) {
    return cached(['j', word].join('|'), async () => {
      const j = await getJSON(`https://jisho.org/api/v1/search/words?keyword=${encodeURIComponent(word)}`);
      return (j.data || []).slice(0, 4).map((d) => ({
        word: (d.japanese[0] && (d.japanese[0].word || d.japanese[0].reading)) || word,
        reading: (d.japanese[0] && d.japanese[0].reading) || '',
        others: d.japanese.slice(1, 4).map((x) => [x.word, x.reading].filter(Boolean).join(' / ')),
        common: !!d.is_common,
        jlpt: (d.jlpt || []).map((x) => x.replace('jlpt-', '').toUpperCase()),
        senses: (d.senses || []).slice(0, 5).map((s) => ({ pos: (s.parts_of_speech || []).join(', '), defs: s.english_definitions || [] })),
      }));
    });
  }

  /** Tatoeba example sentences with translations into the native language. */
  function tatoeba(word, lang, native) {
    const from = SL.langInfo(lang).t3;
    const to = SL.langInfo(native).t3;
    if (!from) return Promise.resolve([]);
    return cached(['t', word, from, to].join('|'), async () => {
      const flat = (tr) => (Array.isArray(tr) ? tr.flat(3) : []).filter((x) => x && x.text);
      try {
        const url = `https://api.tatoeba.org/unstable/sentences?lang=${from}&q=${encodeURIComponent(word)}&sort=relevance&limit=10${to ? `&trans:lang=${to}` : ''}`;
        const j = await getJSON(url, {}, 14000);
        const rows = (j.data || []).map((s) => {
          const tr = flat(s.translations).filter((t) => !to || t.lang === to);
          const best = tr.find((t) => t.is_direct) || tr[0];
          return { text: s.text, translation: best ? best.text : '', id: s.id };
        });
        if (rows.length) return rows.filter((r) => r.text.length < 160).slice(0, 8);
      } catch {}
      const url = `https://tatoeba.org/en/api_v0/search?from=${from}&query=${encodeURIComponent(word)}&orphans=no&unapproved=no&sort=relevance${to ? `&to=${to}` : ''}`;
      const j = await getJSON(url, {}, 14000);
      return (j.results || [])
        .map((s) => {
          const tr = flat(s.translations).filter((t) => !to || t.lang === to);
          return { text: s.text, translation: tr[0] ? tr[0].text : '', id: s.id };
        })
        .filter((r) => r.text.length < 160)
        .slice(0, 8);
    });
  }

  // Languages Google has no voice for (HTTP 400), remembered for this session.
  const noVoice = new Set();

  /** Text-to-speech MP3 from Google Translate's voice. Returns base64. Throws quickly when
   *  Google is refusing us or has no voice for the language (the page then uses the
   *  browser's own speech synthesis). */
  function ttsAudio(text, lang) {
    text = String(text || '').slice(0, 190);
    const tl = SL.gcode(lang);
    return cached(['a', text, lang].join('|'), async () => {
      if (noVoice.has(tl)) throw new Error('No Google voice for ' + SL.langName(lang));
      if (await blocked('google.tts')) throw new Blocked('google.tts', 'Google is limiting requests');
      const url = `https://translate.google.com/translate_tts?ie=UTF-8&client=tw-ob&tl=${encodeURIComponent(tl)}&q=${encodeURIComponent(text)}`;
      const res = await fetchT(url, { redirect: 'manual', credentials: 'omit' });
      const why = SL.net.refusal(res);
      if (why) {
        await block('google.tts', why);
        throw new Blocked('google.tts', 'Google is limiting requests');
      }
      if (res.status === 400 || res.status === 404) {
        noVoice.add(tl);
        throw new Error('No Google voice for ' + SL.langName(lang));
      }
      if (!res.ok) throw new Error('Pronunciation audio unavailable (HTTP ' + res.status + ')');
      const ct = res.headers.get('content-type') || '';
      if (/html/i.test(ct)) {
        await block('google.tts', 'answered with a web page');
        throw new Blocked('google.tts', 'Google is limiting requests');
      }
      return bufToB64(await res.arrayBuffer());
    });
  }

  // ---------- native speakers' recordings (Wiktionary → Wikimedia Commons) ----------
  // English Wiktionary lists recordings of real speakers in each language's section: {{audio|fr|
  // Fr-chien.ogg|a=France}}, or inside a pronunciation template (<audio:LL-Q1321 (spa)-X-perro.wav
  // <a:Spain>>). Most come from Lingua Libre. Commons keeps an MP3 copy of each, which every
  // browser (and the iPhone) plays.
  const AUDIO_EXT = /\.(?:ogg|oga|wav|mp3|flac|opus)$/i;

  /** The recordings in the section of one language: [{ file, accent }], the word's own first. */
  function audioFiles(wt, names, word) {
    const lines = String(wt || '').split('\n');
    const head = (l) => (l.match(/^==\s*([^=].*?)\s*==\s*$/) || [])[1];
    const start = lines.findIndex((l) => names.includes(head(l)));
    if (start < 0) return [];
    let end = lines.length;
    for (let i = start + 1; i < lines.length; i++) if (head(lines[i]) !== undefined) {
      end = i;
      break;
    }
    const sec = lines.slice(start + 1, end).join('\n');
    const out = [];
    const seen = new Set();
    const re = /([^|=<>{}[\]\n:]+?\.(?:ogg|oga|wav|mp3|flac|opus))\s*(?=[|<>}\n]|$)/gi;
    let m;
    while ((m = re.exec(sec))) {
      const file = m[1].trim().replace(/^(?:File|Image)\s*:/i, '');
      if (!AUDIO_EXT.test(file) || seen.has(file)) continue;
      seen.add(file);
      // the accent: a=… in {{audio}}, or <a:…> after the file in a pronunciation template
      const rest = sec.slice(re.lastIndex, re.lastIndex + 200).replace(/\[\[(?:[^|\]]*\|)?([^\]]*)\]\]/g, '$1');
      const am = rest.match(/^\s*(?:\|[^|}]*?)*?\|\s*a\s*=\s*([^|}]+)/) || rest.match(/^\s*<a:([^>]+(?:>>[^<>]*)*?)>/);
      const accent = am
        ? am[1].replace(/<<|>>/g, '').replace(/\s+/g, ' ').replace(/[\s,;]+$/, '').trim()
        : '';
      out.push({ file, accent: accent.length <= 40 ? accent : '' });
    }
    // the word itself before phrases that contain it ("une maison")
    const own = (f) => new RegExp('(^|[-_ ])' + word.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '\\d*\\.[a-z0-9]+$', 'i').test(f);
    return out.sort((a, b) => own(b.file) - own(a.file)).slice(0, 6);
  }

  /** MD5 of a string's UTF-8 bytes, as hex (Commons files are stored under md5(name)). */
  function md5(str) {
    const b = new TextEncoder().encode(str);
    const n = ((b.length + 8) >> 6) + 1;
    const w = new Uint32Array(n * 16);
    for (let i = 0; i < b.length; i++) w[i >> 2] |= b[i] << ((i % 4) * 8);
    w[b.length >> 2] |= 0x80 << ((b.length % 4) * 8);
    w[n * 16 - 2] = (b.length * 8) >>> 0;
    w[n * 16 - 1] = Math.floor(b.length / 0x20000000);
    const S = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21];
    const K = new Uint32Array(64).map((_, i) => Math.floor(Math.abs(Math.sin(i + 1)) * 2 ** 32));
    let [a0, b0, c0, d0] = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476];
    for (let o = 0; o < w.length; o += 16) {
      let [A, B, C, D] = [a0, b0, c0, d0];
      for (let i = 0; i < 64; i++) {
        const r = i >> 4;
        let F, gI;
        if (r === 0) (F = (B & C) | (~B & D)), (gI = i);
        else if (r === 1) (F = (D & B) | (~D & C)), (gI = (5 * i + 1) % 16);
        else if (r === 2) (F = B ^ C ^ D), (gI = (3 * i + 5) % 16);
        else (F = C ^ (B | ~D)), (gI = (7 * i) % 16);
        const t = D;
        D = C;
        C = B;
        const x = (A + F + K[i] + w[o + gI]) >>> 0;
        const sh = S[r * 4 + (i % 4)];
        B = (B + ((x << sh) | (x >>> (32 - sh)))) >>> 0;
        A = t;
      }
      a0 = (a0 + A) >>> 0;
      b0 = (b0 + B) >>> 0;
      c0 = (c0 + C) >>> 0;
      d0 = (d0 + D) >>> 0;
    }
    return [a0, b0, c0, d0].map((v) => [0, 8, 16, 24].map((s) => ((v >>> s) & 255).toString(16).padStart(2, '0')).join('')).join('');
  }

  /** Where Commons serves a file: { mp3 (its MP3 copy), orig }. */
  function commonsUrls(file) {
    const name = String(file).trim().replace(/ /g, '_');
    const n = name.charAt(0).toUpperCase() + name.slice(1);
    const h = md5(n);
    const enc = encodeURIComponent(n);
    const base = 'https://upload.wikimedia.org/wikipedia/commons/';
    const orig = `${base}${h[0]}/${h.slice(0, 2)}/${enc}`;
    return { orig, mp3: /\.mp3$/i.test(n) ? orig : `${base}transcoded/${h[0]}/${h.slice(0, 2)}/${enc}/${enc}.mp3` };
  }

  /** Native speakers' recordings of a word: [{ file, accent }] ([] when Wiktionary has none). */
  function nativeAudio(word, lang) {
    word = String(word || '').trim();
    const names = SL.wiktionaryNames ? SL.wiktionaryNames(lang) : [SL.langName(lang)];
    if (!word || word.length > 60) return Promise.resolve([]);
    return cached(['na', word, names[0]].join('|'), async () => {
      const tries = [word];
      if (word.toLowerCase() !== word) tries.push(word.toLowerCase());
      for (const w of tries) {
        const list = audioFiles(await wikitext(w), names, w);
        if (list.length) return list;
      }
      return [];
    });
  }

  /** One recording's sound: { data (base64), mime }. Its MP3 copy, else the file itself. */
  const audioBytes = new LRU(30);
  async function nativeAudioData(file) {
    const hit = audioBytes.get(file);
    if (hit) return hit;
    const u = commonsUrls(file);
    const tries = [[u.mp3, 'audio/mpeg']];
    if (u.orig !== u.mp3) tries.push([u.orig, /\.wav$/i.test(file) ? 'audio/wav' : /\.flac$/i.test(file) ? 'audio/flac' : 'audio/ogg']);
    let last = null;
    for (const [url, mime] of tries) {
      try {
        const res = await fetchT(url, { credentials: 'omit' }, 15000);
        if (!res.ok) throw new Error('HTTP ' + res.status);
        const buf = await res.arrayBuffer();
        if (buf.byteLength < 200) throw new Error('empty file');
        return audioBytes.set(file, { data: bufToB64(buf), mime });
      } catch (e) {
        last = e;
      }
    }
    throw new Error('The recording is unavailable (' + ((last && last.message) || 'no answer') + ')');
  }

  // ---------- word frequency (hermitdave/FrequencyWords, OpenSubtitles 2018, CC BY-SA 4.0) ----------
  // One list of the 50 000 most frequent words per language, downloaded on first use (~0.5 MB),
  // kept as one newline-separated string of words in rank order: IndexedDB 'subling' / store 'freq'
  // (storage.local 'fq:<lang>' where IndexedDB is missing), and a Map in memory.
  const FREQ_BASE = 'https://raw.githubusercontent.com/hermitdave/FrequencyWords/master/content/2018/';
  const FREQ_CODES = {
    af: 'af', ar: 'ar', bg: 'bg', bn: 'bn', bs: 'bs', ca: 'ca', cs: 'cs', da: 'da', de: 'de', el: 'el', en: 'en', eo: 'eo',
    es: 'es', et: 'et', eu: 'eu', fa: 'fa', fi: 'fi', fr: 'fr', gl: 'gl', he: 'he', hi: 'hi', hr: 'hr', hu: 'hu', hy: 'hy',
    id: 'id', is: 'is', it: 'it', ja: 'ja', ka: 'ka', kk: 'kk', ko: 'ko', lt: 'lt', lv: 'lv', mk: 'mk', ml: 'ml', ms: 'ms',
    nl: 'nl', no: 'no', pl: 'pl', pt: 'pt_br', ro: 'ro', ru: 'ru', si: 'si', sk: 'sk', sl: 'sl', sq: 'sq', sr: 'sr', sv: 'sv',
    ta: 'ta', te: 'te', th: 'th', fil: 'tl', tl: 'tl', tr: 'tr', uk: 'uk', ur: 'ur', vi: 'vi', 'zh-CN': 'zh_cn', 'zh-TW': 'zh_tw',
  };
  // Languages with a smaller corpus have no 50k file, only the full list (all under ~0.6 MB; checked
  // against the repo's folders 2026-12-07). parseFreq keeps the first 50 000 words either way.
  const FREQ_FULL_ONLY = new Set(['af', 'eo', 'hi', 'hy', 'ja', 'kk', 'si', 'ta', 'te', 'tl', 'ur']);
  const freqUrl = (code) => {
    const c = FREQ_CODES[SL.normLang(code)];
    if (!c) return '';
    return FREQ_BASE + c + '/' + c + (FREQ_FULL_ONLY.has(c) ? '_full.txt' : '_50k.txt');
  };

  /** "word count" lines → words in rank order (normalised, letters only, first time each). */
  function parseFreq(text, lang, max = 50000) {
    const out = [];
    const seen = new Set();
    for (const line of String(text || '').split('\n')) {
      const t = line.trim();
      if (!t) continue;
      const at = t.lastIndexOf(' ');
      const w = SL.normWord(at > 0 && /^\d+$/.test(t.slice(at + 1)) ? t.slice(0, at) : t, lang);
      if (!w || !/\p{L}/u.test(w) || seen.has(w)) continue;
      seen.add(w);
      out.push(w);
      if (out.length >= max) break;
    }
    return out;
  }

  let idbP = null;
  function idb() {
    if (idbP) return idbP;
    idbP = new Promise((resolve) => {
      try {
        if (!g.indexedDB) return resolve(null);
        // v2 (2.3.0) adds 'media': pictures and audio of Subling's own cards (bg/cards.js).
        const req = g.indexedDB.open('subling', 2);
        req.onupgradeneeded = () => {
          for (const name of ['freq', 'media']) if (!req.result.objectStoreNames.contains(name)) req.result.createObjectStore(name);
        };
        req.onsuccess = () => resolve(req.result);
        req.onerror = () => resolve(null);
        req.onblocked = () => resolve(null);
      } catch {
        resolve(null);
      }
    });
    return idbP;
  }

  async function freqRead(code) {
    const db = await idb();
    if (db) {
      return new Promise((resolve) => {
        try {
          const r = db.transaction('freq', 'readonly').objectStore('freq').get(code);
          r.onsuccess = () => resolve(typeof r.result === 'string' ? r.result : '');
          r.onerror = () => resolve('');
        } catch {
          resolve('');
        }
      });
    }
    const a = SL.api && SL.api.storage && SL.api.storage.local;
    if (!a) return '';
    const got = await a.get('fq:' + code);
    return typeof got['fq:' + code] === 'string' ? got['fq:' + code] : '';
  }

  async function freqWrite(code, list) {
    const db = await idb();
    if (db) {
      return new Promise((resolve) => {
        try {
          const tx = db.transaction('freq', 'readwrite');
          tx.objectStore('freq').put(list, code);
          tx.oncomplete = () => resolve(true);
          tx.onerror = () => resolve(false);
        } catch {
          resolve(false);
        }
      });
    }
    const a = SL.api && SL.api.storage && SL.api.storage.local;
    if (a) await a.set({ ['fq:' + code]: list });
    return true;
  }

  const freqMaps = new Map(); // lang -> Map(word -> rank)
  const freqLoading = new Map();
  const freqFailed = new Map(); // lang -> time of the failed download (retry after an hour)

  /** Map word → rank (1 = most frequent) for a language, or null (no list / not reachable). */
  async function freqMap(lang) {
    const code = SL.normLang(lang);
    const url = freqUrl(code);
    if (!url) return null;
    if (freqMaps.has(code)) return freqMaps.get(code);
    if (freqLoading.has(code)) return freqLoading.get(code);
    if (Date.now() - (freqFailed.get(code) || 0) < 3600 * 1000) return null;
    const p = (async () => {
      let list = await freqRead(code).catch(() => '');
      if (!list) {
        const res = await fetchT(url, { credentials: 'omit' }, 45000);
        if (!res.ok) throw new Error('HTTP ' + res.status + ' from raw.githubusercontent.com');
        list = parseFreq(await res.text(), code).join('\n');
        if (!list) throw new Error('Empty frequency list');
        await freqWrite(code, list).catch(() => {});
      }
      const m = new Map();
      list.split('\n').forEach((w, i) => {
        if (w && !m.has(w)) m.set(w, i + 1);
      });
      freqMaps.set(code, m);
      return m;
    })();
    freqLoading.set(code, p);
    try {
      return await p;
    } catch {
      freqFailed.set(code, Date.now());
      return null;
    } finally {
      freqLoading.delete(code);
    }
  }

  /** { ranks: { [word]: rank | null } } — null: not among the list's words (rare). A language
   *  without a list (or one we can't download right now) answers { ranks: {}, unavailable: true }. */
  async function freq(lang, words) {
    const m = await freqMap(lang);
    if (!m) return { ranks: {}, unavailable: true };
    const code = SL.normLang(lang);
    const ranks = {};
    for (const w of (Array.isArray(words) ? words : [words]).slice(0, 2000)) {
      if (typeof w !== 'string' || !w) continue;
      let k = SL.normWord(w, code);
      // Serbian lists are in Latin script; subtitles are often Cyrillic.
      if (code === 'sr' && /[Ѐ-ӿ]/.test(k) && SL.romanize) k = SL.romanize(k, 'sr');
      const r = m.get(k) || (k.includes("'") ? m.get(k.replace(/'/g, '’')) : undefined) || null;
      ranks[w] = r;
      if (k !== w) ranks[k] = r;
    }
    return { ranks };
  }

  // ---------- grammatical gender (English Wiktionary headword lines) ----------
  // The Parsoid HTML of the word's page (rest_v1/page/html) has, in each language's section, the
  // noun's headword line: <span class="headword-line">…<span class="gender"><abbr title="feminine
  // gender">f</abbr></span>…. Asked lazily, at most GD_ASK new words per call, cached in memory and
  // in storage.local 'gd:<lang>' = { word: 'm'|'f'|'n'|'c'|'m/f'|'' } ('' = none known), ≤ 20 000.
  const GENDER_LANGS = {
    es: ['Spanish'], fr: ['French'], it: ['Italian'], pt: ['Portuguese'], de: ['German'], ca: ['Catalan'], ro: ['Romanian'],
    nl: ['Dutch'], sv: ['Swedish'], da: ['Danish'], no: ['Norwegian_Bokmål', 'Norwegian_Nynorsk', 'Norwegian'],
  };
  const GD_ASK = 10;
  const GD_MAX = 20000;
  const GENDER_ABBR = { masculine: 'm', feminine: 'f', neuter: 'n', common: 'c' };
  const WIKI_HEADERS = { Accept: 'text/html', 'Api-User-Agent': 'Subling/1.0 (https://github.com/dynnx/subling; language-learning browser extension)' };

  /** Gender of the noun in the given language's section of a Wiktionary page's HTML:
   *  'm' | 'f' | 'n' | 'c' | 'm/f' (either), or '' when the section has no noun with one. */
  function genderFromHtml(html, lang) {
    const ids = GENDER_LANGS[SL.normLang(lang)] || [];
    html = String(html || '');
    for (const id of ids) {
      const at = html.search(new RegExp('<h2[^>]*\\bid="' + id.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '"'));
      if (at < 0) continue;
      const end = html.indexOf('<h2', at + 4);
      const sec = html.slice(at, end < 0 ? html.length : end);
      // split into parts of speech at the sub-headings; nouns first
      const heads = [...sec.matchAll(/<h[3-6][^>]*\bid="([^"]+)"/g)].map((m) => ({ id: m[1], at: m.index }));
      for (let i = 0; i < heads.length; i++) {
        if (!/^(Noun|Proper_noun)(_\d+)?$/.test(heads[i].id)) continue;
        const part = sec.slice(heads[i].at, i + 1 < heads.length ? heads[i + 1].at : sec.length);
        const g0 = headGender(part);
        if (g0) return g0;
      }
    }
    return '';
  }

  /** The lemma a noun form points to ("plural of Haus" → 'Haus'), from the language's section, or ''. */
  function formOfFromHtml(html, lang) {
    const ids = GENDER_LANGS[SL.normLang(lang)] || [];
    html = String(html || '');
    for (const id of ids) {
      const at = html.search(new RegExp('<h2[^>]*\\bid="' + id.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '"'));
      if (at < 0) continue;
      const end = html.indexOf('<h2', at + 4);
      const sec = html.slice(at, end < 0 ? html.length : end);
      const noun = sec.search(/<h[3-6][^>]*\bid="(Noun|Proper_noun)(_\d+)?"/);
      if (noun < 0) continue;
      const def = sec.slice(noun).match(/class="form-of-definition[^"]*"[\s\S]*?<\/li>/);
      const m = def && def[0].match(new RegExp('href="\\./([^"#?]+)#' + id + '"'));
      if (m) {
        try {
          return decodeURIComponent(m[1]).replace(/_/g, ' ');
        } catch {
          return '';
        }
      }
    }
    return '';
  }

  /** Genders on the first headword line of a part (before any parenthesis: those are other forms). */
  function headGender(part) {
    const m = part.match(/class="headword-line"[^>]*>([\s\S]*?)<\/p>/);
    if (!m) return '';
    const text = m[1]
      .replace(/<abbr[^>]*title="(masculine|feminine|neuter|common)[^"]*"[^>]*>[\s\S]*?<\/abbr>/g, (_, x) => ' ⟦' + GENDER_ABBR[x] + '⟧ ')
      .replace(/<[^>]+>/g, '');
    const head = text.split('(')[0];
    const found = [...head.matchAll(/⟦([mfnc])⟧/g)].map((x) => x[1]);
    const uniq = [...new Set(found)];
    if (!uniq.length) return '';
    if (uniq.length === 1) return uniq[0];
    if (uniq.includes('m') && uniq.includes('f') && uniq.length === 2) return 'm/f';
    return uniq[0];
  }

  const gdMaps = new Map(); // lang -> Map(word -> gender)
  const gdLoading = new Map();
  const gdDirty = new Set();
  let gdTimer = null;

  async function gdMap(lang) {
    if (gdMaps.has(lang)) return gdMaps.get(lang);
    if (gdLoading.has(lang)) return gdLoading.get(lang);
    const p = (async () => {
      const m = new Map();
      try {
        const a = SL.api && SL.api.storage && SL.api.storage.local;
        const got = a ? (await a.get('gd:' + lang))['gd:' + lang] : null;
        if (got && typeof got === 'object') for (const [k, v] of Object.entries(got)) if (typeof v === 'string') m.set(k, v);
      } catch {}
      gdMaps.set(lang, m);
      return m;
    })();
    gdLoading.set(lang, p);
    try {
      return await p;
    } finally {
      gdLoading.delete(lang);
    }
  }

  function gdSave(lang) {
    gdDirty.add(lang);
    if (gdTimer) return;
    gdTimer = setTimeout(async () => {
      gdTimer = null;
      const a = SL.api && SL.api.storage && SL.api.storage.local;
      const langs = [...gdDirty];
      gdDirty.clear();
      if (!a) return;
      for (const l of langs) {
        const m = gdMaps.get(l);
        if (!m) continue;
        while (m.size > GD_MAX) m.delete(m.keys().next().value);
        try {
          await a.set({ ['gd:' + l]: Object.fromEntries(m) });
        } catch {}
      }
    }, 1500);
  }

  /** Gender of one word from Wiktionary: the gender string, '' when none, null when unreachable. */
  async function wikiGender(word, lang, depth = 0) {
    if (await blocked('wiktionary')) return null;
    const tries = [];
    const cap = word.charAt(0).toLocaleUpperCase() + word.slice(1);
    if (lang === 'de' && !depth) tries.push(cap, word); // German nouns are written with a capital
    else tries.push(word);
    for (const w of [...new Set(tries)]) {
      let res;
      try {
        res = await fetchT(`https://en.wiktionary.org/api/rest_v1/page/html/${encodeURIComponent(w)}?redirect=false`, { credentials: 'omit', headers: WIKI_HEADERS }, 15000);
      } catch {
        return null;
      }
      if (res.status === 429) {
        await block('wiktionary', 'too many requests (HTTP 429)');
        return null;
      }
      if (res.status === 404) continue;
      if (!res.ok) return null;
      const html = await res.text();
      const g0 = genderFromHtml(html, lang);
      if (g0) return g0;
      // an inflected form ("Häuser", plural of Haus): the lemma's gender, one more request
      const lemma = formOfFromHtml(html, lang);
      if (lemma && lemma !== w && !depth) return wikiGender(lemma, lang, 1);
    }
    return '';
  }

  /** { [word]: 'm'|'f'|'n'|'c'|'m/f'|null } for nouns in languages with gender. Words not looked up
   *  yet (beyond GD_ASK new ones a call, or Wiktionary unreachable) are left out; ask again later. */
  async function gender(lang, words) {
    const code = SL.normLang(lang);
    const out = {};
    if (!GENDER_LANGS[code]) {
      for (const w of words) if (typeof w === 'string' && w) out[w] = null;
      return out;
    }
    const m = await gdMap(code);
    const todo = [];
    for (const w of words.slice(0, 400)) {
      if (typeof w !== 'string' || !w) continue;
      const k = SL.normWord(w, code);
      if (!k || !/\p{L}/u.test(k)) {
        out[w] = null;
        continue;
      }
      if (m.has(k)) {
        const v = m.get(k);
        m.delete(k);
        m.set(k, v);
        out[w] = v || null;
        if (k !== w) out[k] = v || null;
      } else if (!todo.some((t) => t.k === k) && todo.length < GD_ASK) todo.push({ w, k });
    }
    let changed = false;
    // two at a time: Wikimedia answers bursts with 429
    for (let i = 0; i < todo.length; i += 2) {
      await Promise.all(
        todo.slice(i, i + 2).map(async ({ w, k }) => {
          const g0 = await wikiGender(k, code);
          if (g0 === null) return;
          m.set(k, g0);
          changed = true;
          out[w] = g0 || null;
          if (k !== w) out[k] = g0 || null;
        })
      );
    }
    if (changed) gdSave(code);
    return out;
  }

  /** The n most frequent words of a language, most frequent first ([] without a list). */
  async function topWords(lang, n) {
    const m = await freqMap(lang).catch(() => null);
    if (!m) return [];
    const out = [];
    for (const w of m.keys()) {
      if (out.length >= n) break;
      out.push(w);
    }
    return out;
  }

  // ---------- word families (michmech/lemmatization-lists, ODbL 1.0) ----------
  // "base<TAB>form" lines per language (1–20 MB, ~1–3 MB compressed), downloaded on first use and
  // cut down to the forms in the frequency list: "form<TAB>base" lines, kept like the frequency
  // lists (IndexedDB 'freq', key 'fam1:<lang>'). Left out, so a form never takes a wrong word's
  // status: a form that is a base form itself (casa, not "casar"), a form with more than one base
  // (fue: ir or ser), a form 30× more frequent than its base (nada is not "nadar"), and the forms
  // of the 150 most frequent words (no → nos, tú → usted: small words are learnt one by one).
  const FAM_BASE = 'https://raw.githubusercontent.com/michmech/lemmatization-lists/master/lemmatization-';
  const FAM_LANGS = new Set(['bg', 'ca', 'cs', 'de', 'en', 'es', 'et', 'fa', 'fr', 'gl', 'hu', 'it', 'pt', 'ro', 'ru', 'sk', 'sl', 'sv', 'uk']);
  const FAM_KEY = 'fam1:';
  const famUrl = (lang) => {
    const c = SL.normLang(lang).split('-')[0];
    return FAM_LANGS.has(c) ? FAM_BASE + c + '.txt' : '';
  };

  /** "base\tform" text + the frequency ranks → "form\tbase" lines kept (see above). */
  function parseFamilies(text, lang, ranks) {
    const bases = new Map(); // form -> Set(base)
    for (const line of String(text || '').replace(/^﻿/, '').split(/\r?\n/)) {
      const tab = line.indexOf('\t');
      if (tab < 1) continue;
      const b = SL.normWord(line.slice(0, tab), lang);
      const f = SL.normWord(line.slice(tab + 1), lang);
      if (!b || !f || b === f || !ranks.has(f)) continue;
      let s = bases.get(f);
      if (!s) bases.set(f, (s = new Set()));
      s.add(b);
    }
    // every base form named in the list, not only of the kept forms (casas → casa makes casa a base)
    const heads = new Set();
    for (const line of String(text || '').split('\n')) {
      const tab = line.indexOf('\t');
      if (tab > 0) heads.add(SL.normWord(line.slice(0, tab), lang));
    }
    const out = [];
    for (const [f, s] of bases) {
      if (s.size !== 1 || heads.has(f)) continue;
      const b = s.values().next().value;
      const fr = ranks.get(f);
      const br = ranks.get(b) || 60000;
      if (br <= 150 || fr * 30 < br) continue;
      out.push(f + '\t' + b);
    }
    return out.join('\n');
  }

  const famMaps = new Map();
  const famLoading = new Map();
  const famFailed = new Map();
  /** Map form → base form for a language, or null (no list for it / not reachable now). */
  async function familyMap(lang) {
    const code = SL.normLang(lang);
    const url = famUrl(code);
    if (!url) return null;
    if (famMaps.has(code)) return famMaps.get(code);
    if (famLoading.has(code)) return famLoading.get(code);
    if (Date.now() - (famFailed.get(code) || 0) < 3600 * 1000) return null;
    const p = (async () => {
      let list = await freqRead(FAM_KEY + code).catch(() => '');
      if (!list) {
        const ranks = await freqMap(code);
        if (!ranks) throw new Error('No frequency list');
        const res = await fetchT(url, { credentials: 'omit' }, 90000);
        if (!res.ok) throw new Error('HTTP ' + res.status + ' from raw.githubusercontent.com');
        list = parseFamilies(await res.text(), code, ranks) || '-';
        await freqWrite(FAM_KEY + code, list).catch(() => {});
      }
      const m = new Map();
      for (const line of list.split('\n')) {
        const tab = line.indexOf('\t');
        if (tab > 0) m.set(line.slice(0, tab), line.slice(tab + 1));
      }
      famMaps.set(code, m);
      return m;
    })();
    famLoading.set(code, p);
    try {
      return await p;
    } catch {
      famFailed.set(code, Date.now());
      return null;
    } finally {
      famLoading.delete(code);
    }
  }

  /** "form\tbase" lines for a language ('' without a list). */
  async function families(lang) {
    const m = await familyMap(lang).catch(() => null);
    if (!m || !m.size) return '';
    let s = '';
    for (const [f, b] of m) s += f + '\t' + b + '\n';
    return s;
  }

  // ---------- a word's other meanings, for the translation under it that fits the line ----------
  // The dictionary meanings of a word (Google's, else Microsoft's; most common first), asked only
  // for a word whose usual translation is not in the line's translation, one word at a time, kept
  // in storage.local 'gla:<sl>-<tl>' = { word: [terms] } (newest last, ≤ 5000).
  const GLA_MAX = 5000;
  const glaMaps = new Map();
  const glaAsks = []; // times of the last asks
  let glaSaveTimer = null;
  const glaDirty = new Set(); // pairs to save
  async function glaMap(pair) {
    if (glaMaps.has(pair)) return glaMaps.get(pair);
    const m = new Map();
    const a = SL.api && SL.api.storage && SL.api.storage.local;
    try {
      const got = a ? (await a.get('gla:' + pair))['gla:' + pair] : null;
      if (got && typeof got === 'object') for (const [k, v] of Object.entries(got)) if (Array.isArray(v)) m.set(k, v);
    } catch {}
    if (!glaMaps.has(pair)) glaMaps.set(pair, m);
    return glaMaps.get(pair);
  }
  function glaSave(pair) {
    glaDirty.add(pair);
    if (glaSaveTimer) return;
    glaSaveTimer = setTimeout(async () => {
      glaSaveTimer = null;
      const a = SL.api && SL.api.storage && SL.api.storage.local;
      const pairs = [...glaDirty];
      glaDirty.clear();
      if (!a) return;
      for (const pr of pairs) {
        const m = glaMaps.get(pr);
        if (!m) continue;
        while (m.size > GLA_MAX) m.delete(m.keys().next().value);
        try {
          await a.set({ ['gla:' + pr]: Object.fromEntries(m) });
        } catch {}
      }
    }, 1500);
  }
  /** { word: [meanings] } for up to 4 words ([] when Google has none). */
  async function glossAlts(words, sl, tl) {
    sl = SL.normLang(sl);
    tl = SL.normLang(tl);
    const out = {};
    if (!sl || !tl || SL.sameLang(sl, tl) || !Array.isArray(words)) return out;
    const pair = sl + '-' + tl;
    const m = await glaMap(pair);
    let asked = 0;
    for (const w of words.slice(0, 4)) {
      const k = SL.normWord(w, sl);
      if (!k) continue;
      if (m.has(k)) {
        out[k] = m.get(k);
        continue;
      }
      // at most 40 asks in 5 minutes, so the line translations keep the services' goodwill
      const now = Date.now();
      while (glaAsks.length && now - glaAsks[0] > 300000) glaAsks.shift();
      if (glaAsks.length >= 40) break;
      glaAsks.push(now);
      if (asked++) await new Promise((r) => setTimeout(r, 250));
      // Google's dictionary (one request), else Microsoft's
      let terms = null;
      if (!(await SL.googleAllBlocked())) {
        try {
          const r = parseGoogleWord(await SL.googleRequest(k, sl, tl, ['t', 'bd'], { get: true }), sl);
          terms = [r.translation].concat(...(r.dict || []).map((d) => d.terms || []));
        } catch {}
      }
      if (!terms && SL.msLookup) {
        try {
          terms = (await SL.msLookup(k, sl, tl)).map((t) => t.term);
        } catch {}
      }
      if (!terms) break;
      const seen = new Set();
      terms = terms
        .map((t) => String(t || '').trim())
        .filter((t) => t && !seen.has(t.toLocaleLowerCase()) && seen.add(t.toLocaleLowerCase()))
        .slice(0, 16);
      m.set(k, terms);
      out[k] = terms;
      glaSave(pair);
    }
    return out;
  }

  SL.idb = idb;
  SL.dict = { glossAlts, families, familyMap, parseFamilies, famUrl, topWords, googleWord, wiktionary, wikitext, nativeAudio, nativeAudioData, audioFiles, commonsUrls, md5, jisho, tatoeba, ttsAudio, reading, jaReadingFromDict, baseFromWiki, wikiGloss, parseGoogleWord, freq, freqUrl, parseFreq, gender, genderFromHtml, formOfFromHtml };
})(typeof globalThis !== 'undefined' ? globalThis : self);
