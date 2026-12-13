/* Subling — language table shared by every part of the extension.
 * code: Google Translate code (also used for TTS and Intl.Segmenter)
 * t3:   ISO 639-3 code used by Tatoeba for example sentences
 */
(function (g) {
  const SL = (g.SL = g.SL || {});

  // [code, English name, native name, tatoeba code]
  const RAW = [
    ['af', 'Afrikaans', 'Afrikaans', 'afr'],
    ['sq', 'Albanian', 'Shqip', 'sqi'],
    ['am', 'Amharic', 'አማርኛ', 'amh'],
    ['ar', 'Arabic', 'العربية', 'ara'],
    ['hy', 'Armenian', 'Հայերեն', 'hye'],
    ['as', 'Assamese', 'অসমীয়া', 'asm'],
    ['az', 'Azerbaijani', 'Azərbaycan', 'aze'],
    ['eu', 'Basque', 'Euskara', 'eus'],
    ['be', 'Belarusian', 'Беларуская', 'bel'],
    ['bn', 'Bengali', 'বাংলা', 'ben'],
    ['bs', 'Bosnian', 'Bosanski', 'bos'],
    ['bg', 'Bulgarian', 'Български', 'bul'],
    ['ca', 'Catalan', 'Català', 'cat'],
    ['ceb', 'Cebuano', 'Cebuano', 'ceb'],
    ['zh-CN', 'Chinese (Simplified)', '简体中文', 'cmn'],
    ['zh-TW', 'Chinese (Traditional)', '繁體中文', 'cmn'],
    ['yue', 'Cantonese', '粵語', 'yue'],
    ['co', 'Corsican', 'Corsu', 'cos'],
    ['hr', 'Croatian', 'Hrvatski', 'hrv'],
    ['cs', 'Czech', 'Čeština', 'ces'],
    ['da', 'Danish', 'Dansk', 'dan'],
    ['nl', 'Dutch', 'Nederlands', 'nld'],
    ['en', 'English', 'English', 'eng'],
    ['eo', 'Esperanto', 'Esperanto', 'epo'],
    ['et', 'Estonian', 'Eesti', 'est'],
    ['fil', 'Filipino', 'Filipino', 'tgl'],
    ['fi', 'Finnish', 'Suomi', 'fin'],
    ['fr', 'French', 'Français', 'fra'],
    ['fy', 'Frisian', 'Frysk', 'fry'],
    ['gl', 'Galician', 'Galego', 'glg'],
    ['ka', 'Georgian', 'ქართული', 'kat'],
    ['de', 'German', 'Deutsch', 'deu'],
    ['el', 'Greek', 'Ελληνικά', 'ell'],
    ['gu', 'Gujarati', 'ગુજરાતી', 'guj'],
    ['ht', 'Haitian Creole', 'Kreyòl ayisyen', 'hat'],
    ['ha', 'Hausa', 'Hausa', 'hau'],
    ['haw', 'Hawaiian', 'ʻŌlelo Hawaiʻi', 'haw'],
    ['he', 'Hebrew', 'עברית', 'heb'],
    ['hi', 'Hindi', 'हिन्दी', 'hin'],
    ['hmn', 'Hmong', 'Hmoob', 'mww'],
    ['hu', 'Hungarian', 'Magyar', 'hun'],
    ['is', 'Icelandic', 'Íslenska', 'isl'],
    ['ig', 'Igbo', 'Igbo', 'ibo'],
    ['id', 'Indonesian', 'Bahasa Indonesia', 'ind'],
    ['ga', 'Irish', 'Gaeilge', 'gle'],
    ['it', 'Italian', 'Italiano', 'ita'],
    ['ja', 'Japanese', '日本語', 'jpn'],
    ['jv', 'Javanese', 'Basa Jawa', 'jav'],
    ['kn', 'Kannada', 'ಕನ್ನಡ', 'kan'],
    ['kk', 'Kazakh', 'Қазақ', 'kaz'],
    ['km', 'Khmer', 'ខ្មែរ', 'khm'],
    ['rw', 'Kinyarwanda', 'Kinyarwanda', 'kin'],
    ['ko', 'Korean', '한국어', 'kor'],
    ['ku', 'Kurdish', 'Kurdî', 'kmr'],
    ['ky', 'Kyrgyz', 'Кыргызча', 'kir'],
    ['lo', 'Lao', 'ລາວ', 'lao'],
    ['la', 'Latin', 'Latina', 'lat'],
    ['lv', 'Latvian', 'Latviešu', 'lvs'],
    ['lt', 'Lithuanian', 'Lietuvių', 'lit'],
    ['lb', 'Luxembourgish', 'Lëtzebuergesch', 'ltz'],
    ['mk', 'Macedonian', 'Македонски', 'mkd'],
    ['mg', 'Malagasy', 'Malagasy', 'mlg'],
    ['ms', 'Malay', 'Bahasa Melayu', 'zsm'],
    ['ml', 'Malayalam', 'മലയാളം', 'mal'],
    ['mt', 'Maltese', 'Malti', 'mlt'],
    ['mi', 'Maori', 'Māori', 'mri'],
    ['mr', 'Marathi', 'मराठी', 'mar'],
    ['mn', 'Mongolian', 'Монгол', 'mon'],
    ['my', 'Myanmar (Burmese)', 'မြန်မာ', 'mya'],
    ['ne', 'Nepali', 'नेपाली', 'npi'],
    ['no', 'Norwegian', 'Norsk', 'nob'],
    ['ny', 'Nyanja (Chichewa)', 'Chichewa', 'nya'],
    ['or', 'Odia (Oriya)', 'ଓଡ଼ିଆ', 'ori'],
    ['ps', 'Pashto', 'پښتو', 'pus'],
    ['fa', 'Persian', 'فارسی', 'pes'],
    ['pl', 'Polish', 'Polski', 'pol'],
    ['pt', 'Portuguese', 'Português', 'por'],
    ['pa', 'Punjabi', 'ਪੰਜਾਬੀ', 'pan'],
    ['ro', 'Romanian', 'Română', 'ron'],
    ['ru', 'Russian', 'Русский', 'rus'],
    ['sm', 'Samoan', 'Gagana Samoa', 'smo'],
    ['gd', 'Scots Gaelic', 'Gàidhlig', 'gla'],
    ['sr', 'Serbian', 'Српски', 'srp'],
    ['st', 'Sesotho', 'Sesotho', 'sot'],
    ['sn', 'Shona', 'chiShona', 'sna'],
    ['sd', 'Sindhi', 'سنڌي', 'snd'],
    ['si', 'Sinhala', 'සිංහල', 'sin'],
    ['sk', 'Slovak', 'Slovenčina', 'slk'],
    ['sl', 'Slovenian', 'Slovenščina', 'slv'],
    ['so', 'Somali', 'Soomaali', 'som'],
    ['es', 'Spanish', 'Español', 'spa'],
    ['su', 'Sundanese', 'Basa Sunda', 'sun'],
    ['sw', 'Swahili', 'Kiswahili', 'swh'],
    ['sv', 'Swedish', 'Svenska', 'swe'],
    ['tl', 'Tagalog', 'Tagalog', 'tgl'],
    ['tg', 'Tajik', 'Тоҷикӣ', 'tgk'],
    ['ta', 'Tamil', 'தமிழ்', 'tam'],
    ['tt', 'Tatar', 'Татарча', 'tat'],
    ['te', 'Telugu', 'తెలుగు', 'tel'],
    ['th', 'Thai', 'ไทย', 'tha'],
    ['ti', 'Tigrinya', 'ትግርኛ', 'tir'],
    ['tr', 'Turkish', 'Türkçe', 'tur'],
    ['tk', 'Turkmen', 'Türkmen', 'tuk'],
    ['uk', 'Ukrainian', 'Українська', 'ukr'],
    ['ur', 'Urdu', 'اردو', 'urd'],
    ['ug', 'Uyghur', 'ئۇيغۇرچە', 'uig'],
    ['uz', 'Uzbek', 'Oʻzbek', 'uzb'],
    ['vi', 'Vietnamese', 'Tiếng Việt', 'vie'],
    ['cy', 'Welsh', 'Cymraeg', 'cym'],
    ['xh', 'Xhosa', 'isiXhosa', 'xho'],
    ['yi', 'Yiddish', 'ייִדיש', 'yid'],
    ['yo', 'Yoruba', 'Yorùbá', 'yor'],
    ['zu', 'Zulu', 'isiZulu', 'zul'],
  ];

  const RTL = new Set(['ar', 'he', 'fa', 'ur', 'ps', 'sd', 'ug', 'yi', 'ku']);
  // Scripts written without spaces between words.
  const UNSPACED = new Set(['ja', 'zh-CN', 'zh-TW', 'yue', 'th', 'lo', 'km', 'my']);

  const LANGS = RAW.map(([code, name, native, t3]) => ({
    code,
    name,
    native,
    t3,
    rtl: RTL.has(code),
    unspaced: UNSPACED.has(code),
  }));
  const BY_CODE = new Map(LANGS.map((l) => [l.code, l]));

  // Map any BCP-47-ish tag (from subtitle tracks, Netflix, YouTube, Intl) to our codes.
  const ALIASES = {
    iw: 'he', jw: 'jv', in: 'id', nb: 'no', nn: 'no', zh: 'zh-CN', 'zh-hans': 'zh-CN',
    'zh-hant': 'zh-TW', 'zh-hk': 'zh-TW', 'zh-sg': 'zh-CN', 'zh-mo': 'zh-TW', cmn: 'zh-CN',
    'zh-yue': 'yue', 'pt-br': 'pt', 'pt-pt': 'pt', 'es-419': 'es', 'es-es': 'es',
    'es-mx': 'es', 'fr-ca': 'fr', 'en-us': 'en', 'en-gb': 'en', fil: 'fil', tl: 'tl',
    jpn: 'ja', eng: 'en', spa: 'es', fra: 'fr', fre: 'fr', deu: 'de', ger: 'de', ita: 'it',
    por: 'pt', rus: 'ru', kor: 'ko', ara: 'ar', chi: 'zh-CN', zho: 'zh-CN', hin: 'hi',
    tur: 'tr', pol: 'pl', nld: 'nl', dut: 'nl', swe: 'sv', tha: 'th', vie: 'vi', ind: 'id',
    heb: 'he', ukr: 'uk', ell: 'el', gre: 'el', ces: 'cs', cze: 'cs', ron: 'ro', rum: 'ro',
    hun: 'hu', fin: 'fi', dan: 'da', nor: 'no', nob: 'no', msa: 'ms', may: 'ms',
  };

  function normLang(tag) {
    if (!tag) return '';
    const t = String(tag).trim().replace(/_/g, '-').toLowerCase();
    if (ALIASES[t]) return ALIASES[t];
    for (const l of LANGS) if (l.code.toLowerCase() === t) return l.code;
    if (t.startsWith('zh')) {
      if (/(hant|tw|hk|mo)/.test(t)) return 'zh-TW';
      if (/yue/.test(t)) return 'yue';
      return 'zh-CN';
    }
    const base = t.split('-')[0];
    if (ALIASES[base]) return ALIASES[base];
    for (const l of LANGS) if (l.code === base) return l.code;
    return base;
  }

  // Two languages are "the same" for track matching (pt-BR == pt, zh-Hant ~ zh-TW).
  function sameLang(a, b) {
    const x = normLang(a);
    const y = normLang(b);
    if (!x || !y) return false;
    if (x === y) return true;
    return x.split('-')[0] === y.split('-')[0];
  }

  function langInfo(code) {
    return BY_CODE.get(normLang(code)) || { code: normLang(code), name: code, native: code, t3: '', rtl: false, unspaced: false };
  }

  // Wiktionary REST keys results by base language code.
  function wiktionaryKey(code) {
    const c = normLang(code);
    if (c === 'zh-CN' || c === 'zh-TW' || c === 'yue') return 'zh';
    if (c === 'fil') return 'tl';
    if (c === 'no') return 'nb';
    if (c === 'sr' || c === 'hr' || c === 'bs') return 'sh'; // one "Serbo-Croatian" section
    return c.split('-')[0];
  }

  // English Wiktionary's section names (smaller languages come grouped under "other" by name).
  const WIKI_NAMES = {
    no: ['Norwegian Bokmål', 'Norwegian', 'Norwegian Nynorsk'],
    sr: ['Serbo-Croatian'], hr: ['Serbo-Croatian'], bs: ['Serbo-Croatian'],
    'zh-CN': ['Chinese'], 'zh-TW': ['Chinese'], yue: ['Chinese', 'Cantonese'],
    fil: ['Tagalog'], tl: ['Tagalog'], my: ['Burmese'], ny: ['Chichewa'], or: ['Odia'], gd: ['Scottish Gaelic'],
    st: ['Sotho', 'Southern Sotho'], ku: ['Northern Kurdish', 'Central Kurdish', 'Kurdish'], hmn: ['Hmong', 'White Hmong'],
    fy: ['West Frisian'], ht: ['Haitian Creole'], mn: ['Mongolian'], ms: ['Malay'], sw: ['Swahili'],
  };
  function wiktionaryNames(code) {
    const c = normLang(code);
    return WIKI_NAMES[c] || [langName(c).replace(/ \(.*\)/, '')];
  }

  // ---------- word keys ----------
  // One key per word however it is written: case, compatibility forms (ｶﾀｶﾅ, ＡＢＣ), curly
  // apostrophes, invisible joiners, and marks that are optional in normal writing
  // (Arabic harakat and tatweel, Hebrew niqqud, Cyrillic stress accents, Armenian
  // emphasis/question marks). Letters that change meaning (ё, ß, Turkish ı/i, Greek accents,
  // Vietnamese tones, Indic vowel signs) are kept.
  const INVISIBLE = /[\u00ad\u200b-\u200f\u2060\ufeff]/g;
  const EDGE = /^[\p{P}\p{S}\s]+|[\p{P}\p{S}\s]+$/gu;
  const ARABIC_MARKS = /[\u0610-\u061a\u064b-\u065f\u0670\u06d6-\u06dc\u06df-\u06e8\u06ea-\u06ed\u0640]/g;
  const HEBREW_MARKS = /[\u0591-\u05bd\u05bf\u05c1\u05c2\u05c4\u05c5\u05c7]/g;
  const PERSO = new Set(['fa', 'ur', 'ps', 'sd', 'ug', 'ku']);
  const CYRILLIC_STRESS = new Set(['ru', 'uk', 'be', 'kk', 'ky', 'tg', 'tt', 'mn', 'sr']);

  function wordKey(w, lang) {
    const code = normLang(lang);
    const base = code.split('-')[0];
    let s = String(w == null ? '' : w).normalize('NFKC').replace(INVISIBLE, '').replace(/[\u2018\u2019\u02bc\uff07]/g, "'");
    if (/[\u0600-\u06ff]/.test(s)) {
      s = s.replace(ARABIC_MARKS, '');
      if (PERSO.has(base)) s = s.replace(/[\u064a\u0649]/g, '\u06cc').replace(/\u0643/g, '\u06a9');
    }
    if (base === 'he' && /[\u0591-\u05c7]/.test(s)) s = s.replace(HEBREW_MARKS, '');
    if (/[\u0400-\u04ff]/.test(s) && /[\u0300\u0301]/.test(s.normalize('NFD'))) {
      // Stress marks in learner texts (моло́ко). Bulgarian/Macedonian ѝ is a word of its own.
      const grave = CYRILLIC_STRESS.has(base);
      s = s.normalize('NFD').replace(grave ? /[\u0300\u0301]/g : /\u0301/g, '').normalize('NFC');
    }
    if (/[\u0530-\u058f]/.test(s)) s = s.replace(/[\u055b-\u055e]/g, '');
    s = s.replace(EDGE, '');
    try {
      s = s.toLocaleLowerCase(base === 'tr' || base === 'az' || base === 'lt' ? base : code || undefined);
    } catch {
      s = s.toLowerCase();
    }
    return s;
  }

  function langName(code) {
    return langInfo(code).name;
  }

  SL.LANGS = LANGS;
  SL.normLang = normLang;
  SL.sameLang = sameLang;
  SL.langInfo = langInfo;
  SL.langName = langName;
  SL.wiktionaryKey = wiktionaryKey;
  SL.wiktionaryNames = wiktionaryNames;
  SL.wordKey = wordKey;
})(typeof globalThis !== 'undefined' ? globalThis : self);
