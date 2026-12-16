/* HarborTV: what the Apple TV screens ask of Subling, put together from Subling's own functions. */
(function (G) {
  'use strict';
  const SL = G.SL;
  const local = G.chrome.storage.local;
  const families = new Map(); // lang -> Map(form -> base), [] while it downloads

  function familyOf(lang) {
    if (families.has(lang)) return families.get(lang);
    families.set(lang, null);
    SL.dict.families(lang).then((text) => {
      const m = new Map();
      for (const line of String(text || '').split('\n')) {
        const i = line.indexOf('\t');
        if (i > 0) m.set(line.slice(0, i), line.slice(i + 1));
      }
      families.set(lang, m.size ? m : null);
    }, () => {});
    return null;
  }

  /** [status(word)] for a language: 0 new, 1 learning, 2 known, 3 ignored. */
  async function statuses(lang) {
    const got = await local.get(['w:' + lang, 'wt:' + lang]);
    const map = SL.wordMap ? SL.wordMap(got['w:' + lang]) : got['w:' + lang] || {};
    const fam = familyOf(lang);
    const resolve = fam && SL.familyResolver ? SL.familyResolver(map, fam, got['wt:' + lang] || {}) : null;
    return (k) => SL.own(map, k) || ((resolve && resolve(k)) || {}).status || 0;
  }

  // Anki is never used here, whatever this profile's settings say (the switch itself is not shared by sync).
  const ready = SL.setSettings({ ankiUse: 'off' }).catch(() => {});
  G.chrome.storage.onChanged.addListener((changes, area) => {
    if (area === 'local' && ('syncState' in changes || 'syncConfig' in changes)) G.__native.event('sync');
  });

  const cardView = (c) => ({
    id: c.id, lang: c.lang, word: c.word, reading: c.reading, sentence: c.sentence, sentenceTranslation: c.sentenceTranslation,
    wordTranslation: c.wordTranslation, definition: c.definition, title: c.title, time: c.time, state: c.srs.state, ts: c.ts, suspended: c.suspended,
  });

  // Subtitles made from the sound (Features/Subling/SublingMade.swift): MadeLines cuts what was recognized into
  // lines. One listening at a time. A line keeps its number, so its exact times can follow later.
  let made = null;

  SL.tv = {
    'made.start': (m) => {
      made = { id: m.id, n: 0, lines: new SL.MadeLines({ lang: m.lang, settle: m.settle }) };
      return true;
    },
    /** No line may go across this moment of the sound (the picture was moved there). */
    'made.break': (m) => {
      if (made && made.id === m.id) made.lines.breakAt(m.at);
      return true;
    },
    'made.text': (m) => {
      if (!made || made.id !== m.id) return { done: [], moved: [], open: null };
      const r = made.lines.update({ words: m.words, final: m.final, heard: m.heard, loose: m.loose });
      const view = (l) => ({ id: l.n, text: l.text, start: l.start, end: l.end });
      for (const l of r.done) l.n = ++made.n;
      return { done: r.done.map(view), moved: (r.moved || []).filter((l) => l.n).map(view), open: r.open ? { text: r.open.text, start: r.open.start } : null };
    },
    langs: () => SL.LANGS.map((l) => ({ code: l.code, name: l.name, native: l.native, rtl: l.rtl })),
    norm: (m) => SL.normLang(m.lang || '') || '',
    configure: async (m) => {
      await SL.setSettings({ targetLang: m.target, nativeLang: m.native, ankiUse: 'off' });
      return true;
    },
    /** The languages in use, which sync may have brought from another device. */
    languages: async () => {
      const s = await SL.getSettings();
      return { target: SL.normLang(s.targetLang) || s.targetLang, native: SL.normLang(s.nativeLang) || s.nativeLang };
    },
    'sync.now': async () => { await ready; return SL.sync.now({ manual: true }); },
    /** The app came to the front: catch up, quietly. */
    'sync.start': async () => {
      await ready;
      const st = await SL.sync.status();
      return st.connected ? SL.sync.now({ auto: true }).then(() => true, () => false) : false;
    },
    /** The app is leaving: send what would have waited for its half minute. */
    'sync.leave': async () => {
      if (!(await G.chrome.alarms.get('sl-sync-soon'))) return false;
      await G.chrome.alarms.clear('sl-sync-soon');
      return SL.sync.now({ auto: true }).then(() => true, () => false);
    },
    /** A subtitle line as tokens: t text, w a word, k its key, s its status. */
    line: async (m) => {
      const status = await statuses(m.lang);
      return SL.tokenize(String(m.text || '').normalize('NFC'), m.lang).map((t) => ({ t: t.t, w: !!t.w, k: t.k || '', s: t.w ? status(t.k) : 0 }));
    },
    readings: async (m) => {
      const got = await G.chrome.runtime.sendMessage({ type: 'readings', words: m.words, lang: m.lang });
      const list = (got.ok && got.data) || [];
      const out = {};
      m.words.forEach((w, i) => {
        let r = list[i] || '';
        if (m.lang === 'ja') r = SL.kana.hasKanji(w) ? SL.kana.toHiragana(r, w) || '' : '';
        if (r && r.toLocaleLowerCase() !== w.toLocaleLowerCase()) out[w] = r;
      });
      return out;
    },
    /** The meaning of one word, quickly: translation, other meanings by kind of word, reading. */
    meaning: async (m) => {
      const r = await SL.dict.googleWord(m.word, m.lang, m.native);
      let reading = (/^zh-/.test(m.lang) && SL.pinyin && SL.pinyin(m.word, true)) || r.translit || '';
      if (m.lang === 'ja') reading = SL.kana.hasKanji(m.word) ? SL.kana.toHiragana(reading, m.word) || reading : '';
      if (!reading && !/^[\p{Script=Latin}\p{M}\s'’-]+$/u.test(m.word)) reading = await SL.dict.reading(m.word, m.lang).catch(() => '');
      // Slang a dictionary doesn't have, or explains wrongly (slang.js): its own meaning comes first.
      const slang = SL.slang ? SL.slang(m.word, m.lang) : null;
      return {
        translation: (slang && slang.gloss) || r.translation || '', reading: reading || '', base: r.base && r.base !== m.word ? r.base : '',
        note: (slang && slang.note) || r.note || '',
        dict: (r.dict || []).slice(0, 4).map((d) => ({ pos: d.pos || '', terms: (d.terms || []).slice(0, 6) })),
      };
    },
    /** What takes longer: Wiktionary's (or, for Japanese, Jisho's) definitions and example sentences. */
    more: async (m) => {
      const [wiki, jisho, ex] = await Promise.all([
        SL.dict.wiktionary(m.word, m.lang).catch(() => null),
        m.lang === 'ja' ? SL.dict.jisho(m.word).catch(() => []) : [],
        SL.dict.tatoeba(m.word, m.lang, m.native).catch(() => []),
      ]);
      let defs = ((wiki && wiki.entries) || []).slice(0, 3).map((p) => ({ pos: p.pos, defs: p.defs.slice(0, 2).map((d) => d.text.split('\n')[0]) }));
      const j = (jisho || []).find((x) => x.word === m.word) || null;
      if (j) defs = j.senses.slice(0, 3).map((s) => ({ pos: s.pos, defs: [s.defs.join('; ')] }));
      return { defs, examples: (ex || []).filter((e) => e.translation).slice(0, 2).map((e) => ({ text: e.text, translation: e.translation })) };
    },
    /** The lines of a subtitle file, in order, each on one line. */
    cues: (m) => SL.parse.parseAny(m.text).map((c) => c.text.split(/\s+/).filter(Boolean).join(' ')),
    /** How common a word is among its language's 50 000 most used: its place, or 0 (not in the list, or no list). */
    rank: async (m) => {
      const r = await SL.dict.freq(m.lang, [m.word]).catch(() => ({ ranks: {} }));
      return r.ranks[m.word] || 0;
    },
    /** The words looked up, newest first. */
    history: async () => ((await local.get('history')).history || []).slice(0, 200).map((h) => ({
      id: h.lang + ':' + h.word + ':' + (h.at || 0), word: h.word || '', translation: h.translation || '', sentence: h.sentence || '', title: h.title || '',
    })),
    /** Lines kept to come back to, newest first. */
    bookmarks: async () => {
      const got = await G.chrome.runtime.sendMessage({ type: 'bookmarks.list' });
      return ((got.ok && got.data) || []).map((b) => ({ id: b.id, word: b.text || '', translation: b.translation || '', sentence: '', title: b.title || '' }));
    },
    speech: (m) => SL.dict.ttsAudio(m.text, m.lang),
    save: async (m) => {
      const got = await G.chrome.runtime.sendMessage({ type: 'anki.add', note: m.note });
      if (!got.ok) throw new Error(got.error);
      if (!got.data.saved) throw new Error('The card was not saved.');
      if (m.learning) {
        const k = SL.normWord(m.note.word, m.note.lang);
        if (k && !(await statuses(m.note.lang))(k)) await G.chrome.runtime.sendMessage({ type: 'words.set', lang: m.note.lang, word: k, status: 1 });
      }
      return got.data.cardId;
    },
    /** Whether this word of this line is saved already. */
    cards: async () => (await SL.cards.list({})).map(cardView),
    counts: async (m) => {
      const w = (await local.get('w:' + m.lang))['w:' + m.lang] || {};
      const of = (s) => Object.values(w).filter((x) => x === s).length;
      const sum = await SL.cards.summary();
      return {
        learning: of(1), known: of(2),
        decks: Object.keys(sum).map((l) => ({ lang: l, name: SL.langName(l), total: sum[l].total, due: sum[l].due })),
      };
    },
    /** The next card to review: { card, left, buttons } (buttons: how long each answer puts it away). */
    next: async (m) => {
      const q = await SL.cards.queue({ lang: m.lang });
      const id = q.learning[0] || q.review[0] || q.fresh[0];
      if (!id) return { card: null, left: 0, buttons: [] };
      const c = await SL.cards.get(id);
      const p = SL.srs.preview(c.srs, Date.now(), { id });
      return { card: cardView(c), left: q.counts.due, buttons: [1, 2, 3, 4].map((g) => SL.srs.fmt(p[g])) };
    },
  };
})(globalThis);
