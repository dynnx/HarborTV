/* Subling — settings defaults, storage helpers and small utilities. */
(function (g) {
  const SL = (g.SL = g.SL || {});
  const api = g.chrome || g.browser;

  function guessNative() {
    try {
      const nav = g.navigator && (g.navigator.language || '');
      const n = SL.normLang ? SL.normLang(nav) : 'en';
      return n || 'en';
    } catch {
      return 'en';
    }
  }

  const DEFAULTS = {
    enabled: true,
    renderMode: 'full', // full | light (light: no word colouring on pages, no readings, no background translation prefetch)
    theme: 'auto', // auto | light | dark — popup, settings and library pages
    accent: 'blue', // buttons, links and highlights: blue | teal | orange | red | graphite (SL.ACCENTS)
    onboarded: false,
    targetLang: 'es',
    nativeLang: guessNative() === 'es' ? 'en' : guessNative(),

    // Subtitles on video sites
    subsEnabled: true,
    translationMode: 'show', // show | blur | hide
    translationSource: 'auto', // auto (official track first) | machine | track
    showRomanization: false,
    showReadings: true, // furigana / pinyin above words
    toolbarPinned: false, // the lock on the bar: it stays on screen while the video plays (this device only)
    toolbar: 'top', // the bar at the top of the video: top | folded (a small tab) | hidden. Owner 2026-12-07 evening asked for it (the bottom bar removed that morning stays gone)
    cornerButton: true, // small Subling button in the video's top-right corner on hover; opens the video settings panel
    playMode: 'default', // default | primed | reading | listening | hybrid | showOnPause | focus1t | custom
    // playMode 'custom': each part of the auto-pause behaviour picked by hand (player.js CUSTOM_DEFAULT)
    customMode: { pauseBefore: false, beforeShow: 'target', pauseAfter: true, hidePlaying: false, showOnPause: false, onlyI1: false },
    skipSilence: 'off', // off | 2 | 4 | 6 | 8 | jump — speed through stretches with no subtitles
    stripBrackets: false, // remove [music], (laughs), ♪ … from subtitles
    hideTarget: false,
    hideSecondary: false,
    secondaryScale: 1,
    subShade: true,
    subShadeOpacity: 0.74,
    wordGlosses: 'none', // none | unknown | all — small translation under (or above) words in the subtitle
    glossPosition: 'below', // below | above — where the word translations go
    genderColors: 'none', // none | color — colour nouns by grammatical gender where known
    wordFamilies: true, // forms of a word share its status (comer known → comes, comemos known)
    hoverLookup: false, // open the lookup card on hover instead of click
    hoverLookupUnknownOnly: false,
    pauseOnLookup: true,
    resumeAfterLookup: true,
    autoLookupOnPause: false, // look up the first unknown word when the video pauses
    unpauseAfter: 0, // seconds; 0 = stay paused (auto-pause modes)
    arrowKeys: true, // ← → ↓ ↑ work like A D S W while subtitles are on
    subtitleScale: 1,
    subtitleBottom: 9, // % from the bottom of the video
    subtitleX: 50, // % from the left of the video to the line's centre (drag the line to move it)
    hideNativeSubs: true,
    autoPause: false,
    pauseOnHover: true,
    colorWords: true,
    highlightStyle: 'underline', // underline | text | background
    colorNew: '#4ea1ff',
    colorLearning: '#ffb02e',
    showComprehension: true,
    subtitleDelay: 0, // seconds, + means later
    secondaryDelay: 0, // seconds, the translation line's own timing on top of subtitleDelay
    hideSubsUntilHover: false,
    madeEngine: 'auto', // subtitles made from the sound (docs/MADE-SUBTITLES.md): auto | mac | chrome | ai — what listens
    madeSites: [], // hosts where they start by themselves on a video without subtitles
    madeAutoLang: true, // a stream in another language you study is heard, shown and looked up in that language (this tab only)
    madeHints: true, // give the recognizer the stream's own words (game, title, channel, chat) so names come out right
    madeLines: 'two', // lines made live: two (the last one and the one being said) | one
    madeDraftTranslation: true, // a quick translation while a line is still being said
    madeSecondPass: true, // the AI model (if downloaded) corrects lines another engine finished
    madeVoices: false, // a colour for each voice
    madeDelay: 0, // seconds a live stream is held back so its lines are ready when they are said; 0: off
    madeTranscripts: true, // keep the text of streams to read later (shared/transcripts.js; this computer only)
    madeFixes: {}, // words corrected by hand: { lang: { 'twitch:<channel>' | '*': { heard: right } } } (content/fixes.js)
    slang: true, // slang and gaming words explained (bg/slang.js)
    chatLookup: true, // words in Twitch chat can be clicked (content/chat.js)

    // Lookups
    lookupTrigger: 'click', // click | hover
    dictGoogle: true,
    dictWiktionary: true,
    dictJisho: true,
    exTatoeba: true,
    exGoogle: true,
    exHistory: true,
    translator: 'google', // google | deepl | libre | mymemory
    deeplKey: '',
    libreUrl: '',
    libreKey: '',
    ttsOnLookup: false,
    ttsVoice: '',
    ttsRate: 1,
    externalLinks: true,

    // Any web page
    pageLookup: true, // Shift + hover / Alt + click on any page
    pageLookupKey: 'Shift',
    pageHighlight: false,

    // Anki (AnkiConnect)
    // Subling's own cards (docs/CARDS.md)
    ankiUse: 'auto', // send cards to Anki: 'auto' = when this browser has reached Anki once, 'on', 'off'
    cardsNewPerDay: 20,
    badgeDue: true, // the toolbar button shows how many cards are due for review
    cardsAutoplay: true, // play the line's audio when a card is shown
    cardsKnown: true, // a card's word becomes Known once you remember it 3 weeks out (its interval reaches 21 days)
    cardsRetain: 0.9, // FSRS: the share of cards you remember when they come back (0.85 fewer reviews, 0.95 more)
    cardsFront: 'read', // the front of a studied card: 'read' (the line written), 'listen' (heard first, text on the back), 'say' (the meaning first, you say the line), 'gap' (type the missing word) or 'mix' (a different one each review)
    ankiUrl: 'http://127.0.0.1:8765',
    ankiKey: '',
    ankiDeck: 'Subling',
    ankiDeckByLang: {}, // { lang: deck } — deck chosen per learning language; falls back to ankiDeck
    ankiWordCard: false, // also make a word (vocabulary) card from each note
    ankiModel: 'Subling Sentence',
    ankiFieldMap: null, // null = built-in note type; otherwise { field: source }
    ankiTags: 'subling',
    ankiScreenshot: true,
    ankiAudio: true,
    ankiWordAudio: true,
    ankiAudioPad: 0.25, // seconds of audio around the line (older setting; the two below win when set)
    ankiAudioPadStart: null, // seconds kept before the line; null = ankiAudioPad
    ankiAudioPadEnd: null, // seconds kept after the line; null = ankiAudioPad
    ankiAllowDuplicates: false,
    ankiImageWidth: 640,
    markLearningOnAdd: true,
    ankiTabAudio: true,
    cardsNoRewind: true, // a card made just after its line played takes its sound and picture from what played (content/tape.js), without moving the video

    // Shortcuts (single keys, ignored while typing)
    // Keys (single key, or "Shift+K" / "Alt+ArrowRight"). Status keys 1–4 / U T K I are fixed.
    keyPrev: 'a',
    keyReplay: 's',
    keyNext: 'd',
    keyLoop: 'o', // loop the line until pressed again (not L: YouTube's 10 s forward)
    keySlow: 'Shift+S', // replay the line slower
    keyDictate: 'h', // dictation: hear the line with its text hidden, type it, Enter checks
    keyShadow: 'p', // shadowing: hear the line, say it the same way (recorded), compare (not J: YouTube's 10 s back)
    loopGap: 1, // seconds of quiet between two passes of a looped line (time to say it back)
    slowRate: 0.7, // speed of the slower replay
    goalMinutes: 15, // daily goal: minutes of watching a day (0 = off)
    videoRecap: true, // a short recap when a video ends: minutes, words looked up and marked, cards; practise the words
    keyAddLine: 'q', // one-key card
    keyCreator: 'e', // open the card editor
    keyBookmark: 'b',
    keySubs: 'r', // show/hide all Subling subtitles
    keyTarget: 'w', // show/hide the learning-language line (Shift+W: the translation)
    keyTranscript: 'g', // subtitle browser
    keyCopy: 'c',
    keyNextUnknown: 'n',
    keyTranslation: 'x', // translation show / blur / hide
    keyPlayMode: 'v', // cycle play modes
    keyKnownLine: 'Shift+K',
    keyAutoPause: '', // replaced by play modes; kept for old settings
    keySeek: 'Alt+ArrowRight', // ±5 s with Alt+←/→

    disabledSites: [],
    // Word level per language ({ es: 3 }): the most common words of each level count as known for
    // underlines, word translations and % understood, without being marked (SL.WORD_LEVELS).
    // Owner 2026-12-08, after Language Reactor: pick a level on a graph instead of a test.
    knownLevel: {},
  };

  // Word levels: how many of a language's most common words count as known at each (0 = none).
  const WORD_LEVELS = [0, 250, 1000, 2500, 5000, 10000];
  /** How many of the most common words of lang count as known with settings S. */
  const levelWords = (S, lang) => {
    const l = S && S.knownLevel && S.knownLevel[SL.normLang(lang)];
    return WORD_LEVELS[Math.max(0, Math.min(WORD_LEVELS.length - 1, Math.round(+l || 0)))];
  };

  // Play modes (settings.playMode) for the popup and the settings page: the same list as the in-video
  // panel (content/player.js MODES, which sets SL.PLAY_MODES again in pages with a video). [value, name, what it does]
  const PLAY_MODES = [
    ['default', 'Normal', 'Subtitles play along with the video.'],
    ['primed', 'Translation first', 'Stops before each line showing only the translation, then plays it.'],
    ['reading', 'Read first', 'Stops before each line so you can read it, then plays it.'],
    ['listening', 'Listen first', 'Subtitles stay hidden while a line plays, then it stops and shows them.'],
    ['hybrid', 'Stop after lines', 'Stops after each line with the subtitles showing.'],
    ['newWords', 'Stop at new words', 'Plays on through lines you know; stops after a line with a new or learning word.'],
    ['showOnPause', 'Subtitles on pause', 'Subtitles show only while the video is paused.'],
    ['focus1t', 'One new word', 'Shows only lines with exactly one new word, and replays them once.'],
    ['custom', 'Custom', 'Pick each part yourself.'],
  ];

  // Built-in Anki fields and where their contents come from.
  const ANKI_SOURCES = [
    ['Sentence', 'sentenceHtml'],
    ['SentenceTranslation', 'sentenceTranslation'],
    ['Word', 'word'],
    ['Reading', 'readingFurigana'],
    ['Definition', 'definition'],
    ['Image', 'image'],
    ['SentenceAudio', 'sentenceAudio'],
    ['WordAudio', 'wordAudio'],
    ['Source', 'source'],
    ['Notes', 'notes'],
    ['WordCard', 'wordCard'],
  ];

  const SOURCE_LABELS = {
    '': '(leave empty)',
    word: 'Word',
    lemma: 'Base form of the word',
    reading: 'Reading / romanization',
    readingFurigana: 'Reading in Anki furigana format (食[た]べる)',
    sentence: 'Sentence (plain)',
    sentenceHtml: 'Sentence (word in bold)',
    sentenceCloze: 'Sentence (cloze {{c1::word}})',
    sentenceTranslation: 'Sentence translation',
    definition: 'Definition',
    wordTranslation: 'Word translation (short)',
    wordAudio: 'Word audio',
    sentenceAudio: 'Sentence audio',
    image: 'Screenshot',
    source: 'Source (title + time + link)',
    url: 'Page link',
    notes: 'Notes',
    wordCard: '“1” when “Also make a word card” is on',
  };

  /** Anki deck for a learning language: its own deck if set, else the default deck. */
  /** Stable key for "the same video" across visits: YouTube video id, Netflix title id, else origin + path. */
  function videoKey(url) {
    try {
      const u = new URL(url);
      const h = u.hostname.replace(/^www\.|^m\./, '');
      if (h === 'youtu.be') return 'yt:' + u.pathname.slice(1);
      if (/youtube\.com$/.test(h)) {
        const v = u.searchParams.get('v') || (u.pathname.match(/^\/(?:shorts|embed|live)\/([\w-]{6,})/) || [])[1];
        if (v) return 'yt:' + v;
      }
      if (/netflix\.com$/.test(h)) {
        const m = u.pathname.match(/\/watch\/(\d+)/);
        if (m) return 'nf:' + m[1];
      }
      return u.origin + u.pathname.replace(/\/+$/, '');
    } catch {
      return String(url || '');
    }
  }

  function deckFor(s, lang) {
    s = s || DEFAULTS;
    const byLang = s.ankiDeckByLang || {};
    const l = SL.normLang ? SL.normLang(lang || s.targetLang) : lang || s.targetLang;
    return String(byLang[l] || '').trim() || String(s.ankiDeck || '').trim() || 'Subling';
  }

  // ---------- one-time migrations of stored settings ----------
  // storage.sync.settingsVersion (beside `settings`) says which ones already ran.
  //  1 — round 2 saved toolbar 'auto' for everyone; the owner removed the bar (2026-12-07), so those
  //      become 'hidden'. Someone who picks 'auto' or 'always' again afterwards keeps it.
  //  2 — the bar comes back at the top of the video (owner, 2026-12-07 evening): the old bottom
  //      bar's values ('hidden', 'auto', 'always') give way to the new default 'top'.
  const SETTINGS_VERSION = 2;
  const MIGRATIONS = [
    null,
    (st) => {
      if (st.toolbar === 'auto') delete st.toolbar;
    },
    (st) => {
      if (['hidden', 'auto', 'always'].includes(st.toolbar)) delete st.toolbar;
    },
  ];

  /** Apply the migrations newer than `from` to a stored settings object (in place). */
  function migrateStored(st, from) {
    for (let v = (from || 0) + 1; v <= SETTINGS_VERSION; v++) if (MIGRATIONS[v]) MIGRATIONS[v](st);
    return st;
  }

  let migrated = null; // promise, once per context
  function migrate() {
    if (migrated) return migrated;
    migrated = (async () => {
      const ver = await api.storage.sync.get('settingsVersion');
      const from = Number(ver && ver.settingsVersion) || 0;
      if (from >= SETTINGS_VERSION) return;
      const res = (await api.storage.sync.get('settings')) || {};
      const st = Object.assign({}, res.settings || {});
      migrateStored(st, from);
      // getSettings (and so every setSettings) waits for this, so writes in this context come after it
      if (JSON.stringify(st) === JSON.stringify(res.settings || {})) await api.storage.sync.set({ settingsVersion: SETTINGS_VERSION });
      else await api.storage.sync.set({ settings: st, settingsVersion: SETTINGS_VERSION });
    })().catch(() => {
      migrated = null;
    });
    return migrated;
  }

  async function getSettings() {
    await migrate();
    const res = await api.storage.sync.get('settings');
    return Object.assign({}, DEFAULTS, res.settings || {});
  }

  // Serialized: overlapping calls merge in order instead of overwriting each other.
  let setChain = Promise.resolve();
  function setSettings(patch) {
    const p = setChain.then(() => writeSettings(patch));
    setChain = p.catch(() => {});
    return p;
  }

  async function writeSettings(patch) {
    const cur = await getSettings();
    const next = Object.assign({}, cur, patch);
    // Only store values that differ from defaults (keeps sync small).
    const store = {};
    for (const k of Object.keys(next)) {
      if (JSON.stringify(next[k]) !== JSON.stringify(DEFAULTS[k])) store[k] = next[k];
    }
    await api.storage.sync.set({ settings: store });
    return next;
  }

  function onSettings(cb) {
    api.storage.onChanged.addListener((changes, area) => {
      if (area === 'sync' && changes.settings) {
        cb(Object.assign({}, DEFAULTS, changes.settings.newValue || {}));
      }
    });
  }

  // ---------- utilities ----------
  const ESC = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, (c) => ESC[c]);
  }

  function normWord(w, lang) {
    let s = String(w || '').normalize('NFC');
    s = s.replace(/^[\p{P}\p{S}\s]+|[\p{P}\p{S}\s]+$/gu, '');
    try {
      s = s.toLocaleLowerCase(lang || undefined);
    } catch {
      s = s.toLowerCase();
    }
    return s;
  }

  /** Word families: a word with no status of its own takes its family's. fam: Map form → base form
   *  (bg dict.families); map: { word: status }; times: { word: ms } (a word with a time but no
   *  status was set back to New by hand, and stays New). A family is Learning or Known when its
   *  base form is, or when two or more of its forms are (one form alone says little: "como" is
   *  also "like", and knowing it is not knowing comer). Returns k → { status, base } or null. */
  // Word maps ({ word: status }, { word: time }) are keyed by words from subtitles, pages, backups
  // and the sync gist: "constructor", "toString" or "valueOf" are words too, so a lookup must only
  // see the map's own entries, never Object.prototype's.
  const hasOwn = (o, k) => o != null && Object.prototype.hasOwnProperty.call(o, k);
  const own = (o, k) => (hasOwn(o, k) ? o[k] : undefined);
  /** A copy of a stored word map without a prototype, so map[word] and `word in map` are safe. */
  function wordMap(o) {
    const m = Object.create(null);
    if (o && typeof o === 'object' && !Array.isArray(o)) for (const k of Object.keys(o)) m[k] = o[k];
    return m;
  }

  function familyResolver(map, fam, times) {
    const counts = new Map(); // base -> [learning, known] forms
    for (const k of Object.keys(map || {})) {
      const s = map[k];
      if (s !== 1 && s !== 2) continue;
      const b = fam.get(k);
      if (!b) continue;
      let c = counts.get(b);
      if (!c) counts.set(b, (c = [0, 0]));
      c[s - 1]++;
    }
    const fs = new Map();
    for (const [b, c] of counts) {
      if (c[1] >= 2) fs.set(b, 2);
      else if (c[0] + c[1] >= 2) fs.set(b, 1);
    }
    return (k) => {
      if (!k || own(map, k) || hasOwn(times, k)) return null;
      const b = fam.get(k);
      if (b) {
        const s = own(map, b);
        if (s === 1 || s === 2) return { status: s, base: b };
        return !s && fs.has(b) ? { status: fs.get(b), base: b } : null;
      }
      return fs.has(k) ? { status: fs.get(k), base: k } : null;
    };
  }

  /** The word translation that fits this line: the usual one when the line's translation has it,
   *  else the first of the word's other meanings (alts, most common first) that it has ("cours":
   *  course → "class" in "For your first class."), else the usual one. */
  function pickGloss(gl, alts, line) {
    if (!gl || !line || !Array.isArray(alts) || !alts.length) return gl;
    const fits = glossFits(line);
    if (fits(gl)) return gl;
    const a = alts.find((x) => x && fits(x));
    return a || gl;
  }
  /** (line) → (term) → whether the line's translation has the term (or it with another ending). */
  function glossFits(line) {
    const L = ' ' + String(line || '').toLocaleLowerCase().replace(/[^\p{L}\p{M}\p{N}'’]+/gu, ' ') + ' ';
    const words = L.trim().split(' ');
    return (t0) => {
      const t = String(t0 || '')
        .toLocaleLowerCase()
        .replace(/[^\p{L}\p{M}\p{N}'’]+/gu, ' ')
        .trim()
        .replace(/^(to|the|a|an) /, '');
      if (!t) return false;
      if (/[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}\p{Script=Thai}]/u.test(t)) return L.includes(t);
      if (L.includes(' ' + t + ' ')) return true;
      if (t.includes(' ') || t.length < 4) return false;
      // the same word with another ending: class / classes, eat / eating, tired / tiredness
      return words.some((w) => (w.startsWith(t) && w.length - t.length <= 3) || (w.length >= 4 && t.startsWith(w) && t.length - w.length <= 2));
    };
  }

  function fmtTime(sec) {
    if (!isFinite(sec)) return '0:00';
    sec = Math.max(0, sec);
    const h = Math.floor(sec / 3600);
    const m = Math.floor((sec % 3600) / 60);
    const s = Math.floor(sec % 60);
    const mm = h ? String(m).padStart(2, '0') : String(m);
    return (h ? h + ':' : '') + mm + ':' + String(s).padStart(2, '0');
  }

  function hash(str) {
    let h = 2166136261 >>> 0;
    for (let i = 0; i < str.length; i++) {
      h ^= str.charCodeAt(i);
      h = Math.imul(h, 16777619) >>> 0;
    }
    return h.toString(36);
  }

  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  async function send(type, data) {
    try {
      const res = await api.runtime.sendMessage(Object.assign({ type }, data || {}));
      if (!res) throw new Error('No response from Subling background');
      if (!res.ok) throw new Error(res.error || 'Request failed');
      return res.data;
    } catch (e) {
      const msg = String((e && e.message) || e);
      if (/context invalidated|Receiving end does not exist/i.test(msg)) {
        throw new Error('Subling was updated. Reload this page.');
      }
      throw e;
    }
  }

  SL.DEFAULTS = DEFAULTS;
  SL.WORD_LEVELS = WORD_LEVELS;
  SL.levelWords = levelWords;
  SL.ANKI_SOURCES = ANKI_SOURCES;
  SL.PLAY_MODES = PLAY_MODES;
  SL.SOURCE_LABELS = SOURCE_LABELS;
  SL.deckFor = deckFor;
  /** How hard a video's subtitles are, from the share of their words already known: [id, name]. */
  SL.levelOf = (pct) => (pct >= 95 ? ['easy', 'Easy'] : pct >= 85 ? ['ok', 'Comfortable'] : pct >= 70 ? ['mid', 'Challenging'] : ['hard', 'Hard']);
  SL.videoKey = videoKey;
  /** A YouTube search in a language, only videos with subtitles (sp=EgIoAQ%3D%3D). */
  SL.findVideosUrl = (lang) => {
    const i = SL.langInfo(lang);
    return `https://www.youtube.com/results?search_query=${encodeURIComponent(i.native || i.name)}&sp=EgIoAQ%3D%3D`;
  };

  /** What to tell someone after anki.add ({ text, kind: 'ok'|'warn'|'error' }). res as bg returns it. */
  SL.cardSavedText = function (res, deck) {
    const r = res || {};
    const d = r.deck || deck || 'Anki';
    if (r.noteId) return { text: `Saved to Cards and to “${d}” in Anki`, kind: 'ok' };
    if (r.queued) return { text: `Saved to Cards. It goes to “${d}” when Anki is open.`, kind: 'ok' };
    if (r.error && r.saved && r.queueFull) return { text: `Saved to Cards. ${r.error}`, kind: 'warn' };
    if (r.error && r.saved) return { text: `Saved to Cards. Anki said: ${r.error}`, kind: 'warn' };
    if (r.saved) return { text: 'Saved to Cards', kind: 'ok' };
    return { text: r.error || 'The card was not saved.', kind: 'error' };
  };
  /** Settings that hold a key, token or password of the person's own (a translator's API key,
   *  AnkiConnect's key): never written to a backup file, never taken from one. */
  const isSecretSetting = (k) => k === 'deeplKey' || k === 'libreKey' || k === 'ankiKey' || /(apikey|token|secret|password)$/i.test(k);
  SL.isSecretSetting = isSecretSetting;
  /** A copy of settings without those (a backup file's settings, written or restored). */
  SL.settingsWithoutSecrets = (s) => {
    const out = {};
    for (const [k, v] of Object.entries(s || {})) if (!isSecretSetting(k)) out[k] = v;
    return out;
  };
  SL.getSettings = getSettings;
  SL.migrateSettings = migrate;
  SL.migrateStored = migrateStored;
  SL.SETTINGS_VERSION = SETTINGS_VERSION;
  SL.setSettings = setSettings;
  SL.onSettings = onSettings;
  SL.esc = esc;
  SL.normWord = normWord;
  SL.familyResolver = familyResolver;
  SL.own = own;
  SL.hasOwn = hasOwn;
  SL.wordMap = wordMap;
  SL.pickGloss = pickGloss;
  SL.glossFits = glossFits;
  SL.fmtTime = fmtTime;
  SL.hash = hash;
  SL.sleep = sleep;
  /** Local calendar day as YYYY-MM-DD (the same days as the activity on the home base). */
  SL.dayKey = (t) => {
    const d = t instanceof Date ? t : new Date(t == null ? Date.now() : t);
    return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
  };
  SL.send = send;
  SL.api = api;

  // ---------- theme for the extension's own pages (popup, settings, bookmarks) ----------
  // Pages opt in with <html data-sl-page> and load this file in <head>: the last theme is applied
  // from localStorage before the first paint, then kept in step with settings.theme.
  // Accent colours (settings.accent). Green, amber and blue-ish stay free for the word statuses.
  const ACCENTS = { blue: '#0a84ff', teal: '#0e8fa3', orange: '#e8590c', red: '#e5383b', graphite: '#636366' };
  SL.ACCENTS = ACCENTS;
  SL.accentColor = (name) => ACCENTS[name] || ACCENTS.blue;
  function applyPageAccent(name) {
    const d = g.document && g.document.documentElement;
    if (!d) return;
    const c = SL.accentColor(name);
    if (c === ACCENTS.blue) {
      d.style.removeProperty('--accent');
      d.style.removeProperty('--accent-soft');
    } else {
      d.style.setProperty('--accent', c);
      d.style.setProperty('--accent-soft', `color-mix(in srgb, ${c} 16%, transparent)`);
    }
    d.style.setProperty('--sl-accent', c);
    try {
      g.localStorage.setItem('sl-accent', name || 'blue');
    } catch {}
  }
  SL.applyPageAccent = applyPageAccent;
  function applyPageTheme(theme) {
    const d = g.document && g.document.documentElement;
    if (!d) return;
    if (theme === 'light' || theme === 'dark') d.setAttribute('data-theme', theme);
    else d.removeAttribute('data-theme');
    try {
      g.localStorage.setItem('sl-theme', theme || 'auto');
    } catch {}
  }
  SL.applyPageTheme = applyPageTheme;
  try {
    if (g.document && g.document.documentElement && g.document.documentElement.hasAttribute('data-sl-page')) {
      try {
        applyPageTheme(g.localStorage.getItem('sl-theme') || 'auto');
        applyPageAccent(g.localStorage.getItem('sl-accent') || 'blue');
      } catch {}
      getSettings().then((s) => (applyPageTheme(s.theme), applyPageAccent(s.accent)), () => {});
      onSettings((s) => (applyPageTheme(s.theme), applyPageAccent(s.accent)));
    }
  } catch {}
})(typeof globalThis !== 'undefined' ? globalThis : self);
