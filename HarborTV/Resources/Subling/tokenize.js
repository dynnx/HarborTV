/* Subling — split text into words for any language.
 * Uses Intl.Segmenter (dictionary-based for Japanese, Chinese, Thai, Lao, Khmer, Burmese),
 * with a Unicode regex fallback for browsers without it.
 */
(function (g) {
  const SL = (g.SL = g.SL || {});
  const cache = new Map();

  function segLocale(lang) {
    const l = String(lang || 'en');
    if (l === 'zh-CN') return 'zh-Hans';
    if (l === 'zh-TW') return 'zh-Hant';
    if (l === 'yue') return 'zh-Hant';
    if (l === 'fil') return 'tl';
    return l;
  }

  function segmenter(lang, granularity) {
    const key = lang + '|' + granularity;
    if (!cache.has(key)) {
      let s = null;
      try {
        if (typeof Intl !== 'undefined' && Intl.Segmenter) s = new Intl.Segmenter(segLocale(lang), { granularity });
      } catch {
        s = null;
      }
      cache.set(key, s);
    }
    return cache.get(key);
  }

  const LETTER = /[\p{L}\p{M}]/u;
  const ONLY_NUM = /^[\p{N}\p{P}\p{S}]+$/u;

  function key(word, lang) {
    return SL.normWord ? SL.normWord(word, lang) : String(word).toLowerCase();
  }

  /** @returns {{t:string, w:boolean, k:string, i:number}[]} */
  function tokenize(text, lang) {
    text = String(text || '');
    const out = [];
    const seg = segmenter(lang, 'word');
    if (seg) {
      for (const s of seg.segment(text)) {
        const isWord = !!s.isWordLike && LETTER.test(s.segment) && !ONLY_NUM.test(s.segment);
        out.push({ t: s.segment, w: isWord, k: isWord ? key(s.segment, lang) : '', i: s.index });
      }
    } else {
      const re = /([\p{L}\p{M}][\p{L}\p{M}\p{N}'’\-]*)|([^\p{L}\p{M}]+)/gu;
      let m;
      while ((m = re.exec(text))) {
        const isWord = !!m[1];
        out.push({ t: m[0], w: isWord, k: isWord ? key(m[0], lang) : '', i: m.index });
      }
    }
    return mergeTokens(out, lang);
  }

  // Elided articles/pronouns that dictionaries list separately: l'homme -> l' + homme.
  const ELISION = {
    fr: /^(l|d|j|m|n|s|t|c|ç|qu|jusqu|lorsqu|puisqu|quoiqu|presqu)['’](?=\p{L})/iu,
    it: /^(l|d|un|dell|all|dall|nell|sull|coll|quest|quell|c|s|m|t|v|n|nient|tutt)['’](?=\p{L})/iu,
    ca: /^(l|d|s|m|t|n)['’](?=\p{L})/iu,
  };

  function splitElisions(tokens, lang) {
    const re = ELISION[String(lang).split('-')[0]];
    if (!re) return tokens;
    const out = [];
    for (const t of tokens) {
      const m = t.w && t.t.match(re);
      if (!m) {
        out.push(t);
        continue;
      }
      const head = m[0];
      const rest = t.t.slice(head.length);
      out.push({ t: head, w: true, k: key(head, lang), i: t.i });
      out.push({ t: rest, w: true, k: key(rest, lang), i: t.i + head.length });
    }
    return out;
  }

  // Pronouns attached with a hyphen are separate dictionary words: dis-le-moi, dá-me,
  // disse-lhe, mi-a, dóna-m'ho. Other hyphenated words stay whole (peut-être, guarda-chuva).
  const set = (s) => new Set(s.split(' '));
  const CLITIC_AFTER = {
    fr: set('je tu il elle on nous vous ils elles le la les lui leur moi toi y en ce t'),
    pt: set('me te se lhe lhes nos vos o a os as lo la los las no na nas mo ma mos mas to ta tos tas lho lha lhos lhas'),
    ca: set("me te se nos vos lo la los les li hi ho ne en us m t s n l"),
    ro: set('a am ai au aş aș ar o i l le mi ţi ți ti ne vă va şi și s'),
  };
  const CLITIC_BEFORE = { ro: set('m mi ţi ți ti i l s n v ne le te într dintr printr nu să că de şi și se') };
  const KEEP_WHOLE = { fr: set('rendez-vous') };
  const bare = (t) => t.toLowerCase().replace(/['’]/g, '');

  function cliticSplit(prev, next, lang) {
    const after = CLITIC_AFTER[lang];
    if (!after) return false;
    const whole = (prev.t + '-' + next.t).toLowerCase();
    if (KEEP_WHOLE[lang] && KEEP_WHOLE[lang].has(whole)) return false;
    if (after.has(bare(next.t))) return true;
    const before = CLITIC_BEFORE[lang];
    if (before) {
      const last = prev.t.split('-').pop();
      if (before.has(bare(last))) return true;
    }
    return false;
  }

  // Turkish / Azerbaijani put an apostrophe between a proper noun and its suffix:
  // İstanbul'a → İstanbul + 'a (the suffix is not a word of its own).
  function splitApostropheSuffix(tokens, lang) {
    const out = [];
    for (const t of tokens) {
      const m = t.w && t.t.match(/^([\p{L}\p{M}]+)(['’][\p{L}\p{M}]+)$/u);
      if (!m) {
        out.push(t);
        continue;
      }
      out.push({ t: m[1], w: true, k: key(m[1], lang), i: t.i });
      out.push({ t: m[2], w: false, k: '', i: t.i + m[1].length });
    }
    return out;
  }

  // ---------- Korean: particles after nouns are words of their own (학교에 → 학교 + 에) ----------
  // Without a morphological dictionary we only split particles that can't be verb endings,
  // honour the batchim rule (이/을/은/과 after a final consonant, 가/를/는/와 after a vowel)
  // and leave alone syllables that end common verb stems (하는, 있는, 먹을 …).
  const KO_ANY = ['에게서', '에서', '에게', '한테', '께서', '까지', '부터', '처럼', '보다', '마다', '조차', '만큼', '에'];
  const KO_AFTER_C = ['이랑', '으로', '이나', '과', '을', '은', '이'];
  const KO_AFTER_V = ['랑', '를', '는', '와', '가', '로'];
  const KO_VERBISH = new Set('하 되 있 없 았 었 였 겠 시 던 받 먹 알 살 좋 싶 같 많 작 크 높 낮 길 짧 새 넓 좁 깊 굳 끗'.split(' '));
  // vowel-final verb stems whose present modifier (가는, 오는, 보는, 쓰는) looks like noun + 는
  const KO_VSTEM_N = new Set('가 오 보 쓰'.split(' '));
  // going and coming verbs end in 가/와 (나가 “get out”, 들어와 “come in”, 다녀와): not a particle
  // (나와 stays “with me”)
  const KO_MOTION = new Set('나 들어 돌아 가져 데려 내려 올라 따라 다녀 건너 넘어 찾아 들러 몰려 뛰어 걸어 쫓아 기어 나아 물러 빠져 놀러 보러 먹으러'.split(' '));
  const KO_NOUN_I = new Set(['아이', '고양이', '어린이', '놀이', '높이', '길이', '나이', '오이', '종이', '거북이', '원숭이', '어머니', '아버지', '누이', '사이', '자리', '머리']);
  const hasBatchim = (syl) => {
    const c = syl.codePointAt(0) - 0xac00;
    return c >= 0 && c <= 11171 && c % 28 !== 0;
  };
  const batchimL = (syl) => (syl.codePointAt(0) - 0xac00) % 28 === 8;

  function koParticle(word) {
    if (!/^[가-힣]{2,}$/.test(word)) return '';
    const tryList = (list, ok) => {
      for (const p of list) {
        if (word.length > p.length && word.endsWith(p)) {
          const stem = word.slice(0, -p.length);
          if (ok(stem, p)) return p;
        }
      }
      return '';
    };
    const lastOf = (stem) => stem[stem.length - 1];
    let p = tryList(KO_ANY, () => true);
    if (p) return p;
    p = tryList(KO_AFTER_C, (stem, q) => {
      const l = lastOf(stem);
      if (!hasBatchim(l)) return false;
      if ((q === '을' || q === '은') && KO_VERBISH.has(l)) return false;
      if (q === '이' && (KO_NOUN_I.has(word) || KO_VERBISH.has(l))) return false; // 같이, 많이, 없이 are adverbs
      if (q === '으로' && batchimL(l)) return false;
      return true;
    });
    if (p) return p;
    return tryList(KO_AFTER_V, (stem, q) => {
      const l = lastOf(stem);
      if (q === '로') return !hasBatchim(l) || batchimL(l);
      if (hasBatchim(l)) return false;
      if (q === '는' && (KO_VERBISH.has(l) || (stem.length === 1 && KO_VSTEM_N.has(l)))) return false;
      if ((q === '가' || q === '와') && KO_MOTION.has(stem) && !(q === '와' && stem === '나')) return false;
      return true;
    });
  }

  // A particle split off a noun is grammar, and the services translate it as the word it looks
  // like (가 “go”, 이 “this”, 은 “silver”): it gets its role instead. null: the services' answer
  // is fine (에 “at / in”); '': nothing rather than a wrong word.
  const KO_ROLE = { 이: 'subj', 가: 'subj', 께서: 'subj', 은: 'topic', 는: 'topic', 을: 'obj', 를: 'obj', 과: 'and', 와: 'and', 이랑: 'and', 랑: 'and', 으로: 'by', 로: 'by' };
  const KO_ROLE_NAME = {
    subj: { en: 'subject', es: 'sujeto', fr: 'sujet', de: 'Subjekt', pt: 'sujeito', it: 'soggetto' },
    topic: { en: 'topic', es: 'tema', fr: 'thème', de: 'Thema', pt: 'tópico', it: 'tema' },
    obj: { en: 'object', es: 'objeto', fr: 'objet', de: 'Objekt', pt: 'objeto', it: 'oggetto' },
    and: { en: 'and / with', es: 'y / con', fr: 'et / avec', de: 'und / mit', pt: 'e / com', it: 'e / con' },
    by: { en: 'by / to', es: 'con / hacia', fr: 'par / vers', de: 'mit / nach', pt: 'com / para', it: 'con / verso' },
  };
  // Chinese sentence particles: the services give nothing (了, 吗) or a sound (吧 “ba”).
  const ZH_ROLE = { 了: 'done', 吗: 'q', 吧: 'ba', 呢: 'ne' };
  Object.assign(KO_ROLE_NAME, {
    done: { en: 'done / now', es: 'ya / hecho', fr: 'déjà / fait', de: 'schon / fertig', pt: 'já / feito', it: 'già / fatto' },
    q: { en: 'question', es: 'pregunta', fr: 'question', de: 'Frage', pt: 'pergunta', it: 'domanda' },
    ba: { en: "let's / right?", es: 'vamos / ¿no?', fr: 'allez / non ?', de: 'doch / oder?', pt: 'vamos / né?', it: 'dai / vero?' },
    ne: { en: 'and…? / still', es: '¿y…? / aún', fr: 'et… ? / encore', de: 'und…? / noch', pt: 'e…? / ainda', it: 'e…? / ancora' },
  });
  function particleGloss(lang, k, native) {
    const base = String(lang || '').split('-')[0];
    if (base !== 'ko' && base !== 'zh') return null;
    const role = (base === 'ko' ? KO_ROLE : ZH_ROLE)[k];
    if (!role) return null;
    return KO_ROLE_NAME[role][String(native || '').split('-')[0]] || '';
  }

  function splitKorean(tokens, lang) {
    const out = [];
    for (const t of tokens) {
      const p = t.w ? koParticle(t.t) : '';
      if (!p) {
        out.push(t);
        continue;
      }
      const stem = t.t.slice(0, -p.length);
      out.push({ t: stem, w: true, k: key(stem, lang), i: t.i });
      out.push({ t: p, w: true, k: key(p, lang), i: t.i + stem.length, part: true });
    }
    return out;
  }

  // ---------- Japanese: put conjugated verbs/adjectives back together ----------
  // ICU's dictionary splits what it doesn't know: 食|べ|ま|した, 行|か|ない, 勉強|し|てい|ます.
  // Glue kana fragments onto a lone-kanji stem (and onto each other) unless they are particles;
  // か/から glue only before a negative/passive ending (行かない, 分からない, 書かれる).
  const JA_PARTICLE = set('は が を に へ と で も の や か から まで より ね よ な わ ぞ さ です だ でした だった じゃ けど けれど けれども ので のに って など だけ しか ばかり ほど くらい ぐらい こそ でも ても さえ');
  const JA_NEG = set('ない なか なかっ なかった なく なくて なければ ず ずに れ れる れた れて れます せ せる せた せて せます なきゃ ねえ');
  const JA_AUX = set('なさい ます ました ません ませんでした ましょう たい たく たかった たくない たくて ない なかった なくて て た ている ていた ています');
  const HIRA = /^[ぁ-ゟー]+$/;
  const LONE_KANJI = /^[㐀-鿿豈-﫿々]$/;
  const SURU_START = /^[しさせすでき]/;

  function mergeJapanese(raw, lang) {
    // ICU splits ください (くだ|さい): one word again
    const tokens = [];
    for (const t of raw) {
      const p = tokens[tokens.length - 1];
      if (p && p.w && t.w && p.t === 'くだ' && t.t === 'さい' && p.i + 2 === t.i) tokens[tokens.length - 1] = Object.assign({}, p, { t: 'ください', k: key('ください', lang) });
      else tokens.push(t);
    }
    const adj = (a, b) => !!(a && b && a.w && b.w && a.i + a.t.length === b.i);
    // the longest auxiliary ending made of the tokens from i on (読み|ま|した → ました, 寝|な|さい → なさい)
    const auxRun = (i) => {
      let s = '';
      let best = 0;
      for (let j = i; j < tokens.length && j < i + 3; j++) {
        if (!tokens[j].w || !HIRA.test(tokens[j].t) || (j > i && !adj(tokens[j - 1], tokens[j]))) break;
        s += tokens[j].t;
        if (JA_AUX.has(s)) best = j - i + 1;
      }
      return best;
    };
    const out = [];
    const glue = (prev, from, n) => {
      for (let j = from; j < from + n; j++) prev.t += tokens[j].t;
      prev.k = key(prev.t, lang);
      prev.open = true;
    };
    for (let i = 0; i < tokens.length; i++) {
      const t = tokens[i];
      const prev = out[out.length - 1];
      const next = tokens[i + 1];
      const adjacent = adj(prev, t);
      // 行き|たい, 食べ|ます, 読み|ま|した, 寝|な|さい: a stem followed by an auxiliary ending
      const n = t.w && adjacent && (prev.open || /[㐀-鿿々][ぁ-ゟ]+$/.test(prev.t)) ? auxRun(i) : 0;
      if (n && (n > 1 || !prev.open)) {
        glue(prev, i, n);
        i += n - 1;
        continue;
      }
      // 美味|しか|った: an i-adjective's past (しか is not “only” before っ); 行かない|で: “without, don't”
      if (t.w && adjacent && ((t.t === 'しか' && /[㐀-鿿々]$/.test(prev.t) && adj(t, next) && /^っ/.test(next.t)) || (t.t === 'で' && /ない$/.test(prev.t)))) {
        glue(prev, i, 1);
        continue;
      }
      if (t.w && HIRA.test(t.t) && adjacent && prev.open) {
        const stem = LONE_KANJI.test(prev.t);
        const ok =
          !JA_PARTICLE.has(t.t) ||
          (stem && t.t === 'って') ||
          // 行か|ない, 言わ|ない, 死な|ない, 分から|ない: the verb's negative stem, not a particle
          (stem && /^(?:か|が|さ|な|わ|から)$/.test(t.t) && next && JA_NEG.has(next.t)) ||
          // 読ん|だ, 泳い|で, 遊ん|だ|ら: past and te forms
          (/[んい]$/.test(prev.t) && !/なん$/.test(prev.t) && (t.t === 'だ' || t.t === 'で')) ||
          // 待た|さ|れた, 食べ|さ|せる: passive and causative
          (t.t === 'さ' && adj(t, next) && /^[れせ]/.test(next.t));
        if (ok) {
          glue(prev, i, 1);
          continue;
        }
      }
      const c = Object.assign({}, t);
      if (t.w) {
        // a lone kanji is usually a verb/adjective stem ICU couldn't finish; a short kana
        // fragment that isn't a particle starts a chain (し|てい|ます → しています)
        if (LONE_KANJI.test(t.t)) c.open = true;
        else if (HIRA.test(t.t) && !JA_PARTICLE.has(t.t) && (t.t.length === 1 || SURU_START.test(t.t))) c.open = t.t.length <= 2;
      }
      out.push(c);
    }
    for (const c of out) delete c.open;
    return out;
  }

  // Keep "e-mail" / "re-enter" together where a segmenter split them.
  function mergeTokens(tokens, lang) {
    const base = String(lang || '').split('-')[0];
    if (base === 'ja') return mergeJapanese(tokens, lang);
    // (a sentence particle standing alone: its role is shown, see particleGloss)
    if (base === 'zh') return tokens.map((t) => (t.w && Object.prototype.hasOwnProperty.call(ZH_ROLE, t.t) ? Object.assign({}, t, { part: true }) : t));
    const spaced = !(SL.langInfo && SL.langInfo(lang).unspaced);
    if (!spaced) return tokens;
    tokens = splitElisions(tokens, lang);
    if (base === 'tr' || base === 'az') tokens = splitApostropheSuffix(tokens, lang);
    const out = [];
    for (let i = 0; i < tokens.length; i++) {
      const t = tokens[i];
      const prev = out[out.length - 1];
      const next = tokens[i + 1];
      if (prev && prev.w && next && next.w && (t.t === '-' || t.t === '‐') && prev.i + prev.t.length === t.i && t.i + t.t.length === next.i) {
        if (!cliticSplit(prev, next, base)) {
          prev.t += t.t + next.t;
          prev.k = key(prev.t, lang);
          i++;
          continue;
        }
      }
      out.push(Object.assign({}, t));
    }
    // French euphonic t (va-t-il) is not a word.
    if (base === 'fr') {
      for (let i = 1; i < out.length - 1; i++) {
        if (out[i].w && /^t$/i.test(out[i].t) && /^[-‐]$/.test(out[i - 1].t) && /^[-‐]$/.test(out[i + 1].t)) {
          out[i].w = false;
          out[i].k = '';
        }
      }
    }
    return base === 'ko' ? splitKorean(out, lang) : out;
  }

  /** Words only (normalized), for counting. */
  function words(text, lang) {
    return tokenize(text, lang).filter((t) => t.w).map((t) => t.k);
  }

  /** Index of the word token covering character offset `pos` in text. */
  function wordAt(text, pos, lang) {
    const toks = tokenize(text, lang);
    for (let i = 0; i < toks.length; i++) {
      const t = toks[i];
      if (pos >= t.i && pos < t.i + t.t.length) return t.w ? { token: t, index: i, tokens: toks } : null;
    }
    return null;
  }

  /** The sentence of `text` that contains offset `pos`. */
  function sentenceAt(text, pos, lang) {
    const seg = segmenter(lang, 'sentence');
    if (seg) {
      for (const s of seg.segment(text)) {
        if (pos >= s.index && pos < s.index + s.segment.length) return { text: s.segment.trim(), index: s.index };
      }
    }
    const before = text.slice(0, pos).search(/[^.!?。！？\n]*$/);
    const afterRel = text.slice(pos).search(/[.!?。！？\n]/);
    const end = afterRel < 0 ? text.length : pos + afterRel + 1;
    return { text: text.slice(before, end).trim(), index: before };
  }

  // ---------------- set expressions ----------------
  // Common expressions whose words, translated one by one, mislead ("d'accord" is not "of
  // agreement", "il y a" is not "he there has"): the subtitles show one translation under the whole
  // expression. Each is its words' keys (as tokenize gives them: "d'accord" → d accord), with
  // only spaces, apostrophes or hyphens between them in the text.
  // Japanese: set phrases written as they appear; they are found in the line's text across the
  // segmenter's word edges (しょうが|ない is not “ginger, not” but “it can't be helped”).
  const JA_SET = new Set(['しょうがない', 'しょうがないね', '仕方がない', '仕方ない', '仕方なく', '気にしないで', '気にしないでください', '気にしない', '気にする', '気になる', '気になります', '気をつけて', '気をつけてね', '気をつけてください', '気をつける', '気がする', '気がつく', '気が付く', '気に入る', '気に入った', '気に入って', 'よろしくお願いします', 'よろしくお願いいたします', 'お願いします', 'お願いいたします', 'お疲れ様でした', 'お疲れ様です', 'お疲れさまでした', 'お疲れさまです', '頑張って', '頑張ってください', '頑張ってね', '頑張る', '頑張ります', '頑張れ', '頑張った', 'どうしたの', 'どうした', 'どうしよう', 'どうしても', 'どういたしまして', 'どういうこと', 'そうなんだ', 'そうなんです', 'そうですね', 'そうですか', 'そうだね', 'そうかな', 'ちょっと待って', 'ちょっと待ってください', 'いただきます', 'ごちそうさま', 'ごちそうさまでした', 'ごめんなさい', 'ごめんね', 'すみません', 'すいません', '申し訳ありません', '申し訳ございません', 'ありがとうございます', 'ありがとうございました', 'おはようございます', 'こんにちは', 'こんばんは', 'おやすみなさい', 'いってきます', 'いってらっしゃい', 'ただいま', 'おかえり', 'おかえりなさい', 'よかった', 'しまった', 'なるほど', 'もちろん', 'まさか', 'やっぱり', 'さすが', 'とにかく', 'せっかく', 'なんで', 'なんでもない', '何でもない', 'どうでもいい', '大丈夫', 'かまわない', '構わない', 'しかたがない', 'ことがある', 'ことがない', 'ことができる', 'ことができない', 'ことにする', 'ことになる', 'ようにする', 'ようになる', 'かもしれない', 'かもしれません', 'に違いない', 'はずがない', 'わけがない', 'わけじゃない', 'わけではない', 'ないといけない', 'なければならない', 'なきゃいけない', 'てもいい', 'てはいけない', 'ちゃだめ', 'じゃない', 'じゃないか', 'でしょう', 'だろう', 'んです', 'んだ', 'のです', 'のに', 'ばかり', 'ところ', 'ところだ', 'つもり', 'つもりだ', 'おかげで', 'せいで', 'よろしく', '失礼します', '失礼しました', 'お邪魔します', 'いらっしゃいませ', '初めまして', 'はじめまして', '久しぶり', 'お久しぶりです', 'お元気ですか', '元気', 'いい加減', 'いい加減にして', 'とんでもない', 'もういい', 'もういいよ', 'しっかりして', '落ち着いて', '任せて', '信じられない', '本当に', 'まじで', 'マジで', 'うそでしょ', '嘘でしょ', '冗談でしょ', '知らない', '分からない', 'わからない', '分かった', 'わかった', '分かりました', 'わかりました', '大丈夫ですか', '大丈夫です', 'そうか', 'そうかも', 'まあまあ', 'どうぞよろしく', 'お先に失礼します']);
  const ZH_SET = new Set(['你怎么了', '怎么了', '怎么办', '怎么样', '没关系', '不好意思', '算了吧', '算了', '随便你', '受不了了', '受不了', '真的假的', '别担心', '我先走了', '先走了', '辛苦了', '辛苦你了', '你说得对', '说得对', '开什么玩笑', '开玩笑', '别开玩笑了', '我想你了', '想你了', '没办法', '吃饭了吗', '你吃饭了吗', '好久不见', '说实话', '老实说', '我明白了', '明白了', '知道了', '我知道了', '小心点', '小心', '不关你的事', '关你什么事', '差不多了', '差不多', '没问题', '没事', '没事儿', '没什么', '不客气', '不用谢', '谢谢你', '对不起', '没想到', '不得了', '了不起', '来不及', '怎么可能', '不可能', '太好了', '太棒了', '真的吗', '是吗', '对吧', '好吧', '行吧', '走吧', '等一下', '等一等', '等等', '慢慢来', '一路平安', '一路顺风', '生日快乐', '新年快乐', '恭喜恭喜', '干杯', '加油吧', '放心吧', '放心', '别客气', '不要紧', '有意思', '没意思', '有道理', '没道理', '不见不散', '不管怎样', '无论如何', '总而言之', '一般来说', '其实', '当然了', '那倒是', '也是', '可不是', '就是说', '我是说', '你说呢', '怎么说呢', '不知道', '我不知道', '你看', '你知道吗', '出什么事了', '发生什么事了', '干什么', '干嘛', '为什么', '什么意思', '什么时候', '有什么事', '没什么事', '吓死我了', '累死了', '饿死了', '气死我了', '烦死了', '好的', '好啊', '行啊', '可以啊', '没错', '就是', '真是的', '讨厌', '算你狠', '服了你了', '拜托', '拜托了', '求你了', '别管我', '不管了', '随便吧', '无所谓', '没劲', '糟糕', '完了', '死定了', '我靠', '天哪', '我的天', '哎呀']);
  const UNSPACED_SETS = { ja: JA_SET, zh: ZH_SET };
  // Japanese grammar patterns that run across words: 食べたこと|が|ない “have never eaten”,
  // 見て|も|いい “may I look”, 降り|そうだ “looks like it will”, 読み|やすい “easy to read”,
  // 行く|つもり “intend to go”, 行こう|と|思う “I think I'll go”. Translated whole.
  const JA_GRAMMAR = [
    // [how the verb's word ends, what follows it]
    [/[ただ]こと$/u, /^(?:が|は|も)(?:ない|ある|あります|ありません|ありますか|なかった|あった|ありました)$/u],
    [/[ただ]$/u, /^こと(?:が|は|も)(?:ない|ある|あります|ありません|ありますか|なかった|あった|ありました)$/u],
    [/[てで]$/u, /^も(?:いい|いいです|いいですか|いいよ|いいの|かまわない|構わない)$/u],
    [/[てで]$/u, /^は(?:いけない|いけません|だめ|ダメ|ならない)$/u],
    [/[りきしちにびみいぎじ]$/u, /^(?:そうだ|そうです|そうだね|そうな)$/u],
    [/[りきしちにびみいぎじえけせてねべめれげ]$/u, /^(?:やすい|にくい|やすかった|にくかった)$/u],
    [/[うくすつぬぶむるぐ]$/u, /^(?:つもり|つもりです|つもりだ|予定|予定です)$/u],
    [/[おこそとのほもよろごぞどぼぽ]う$/u, /^と(?:思う|思います|思って|思ってる|思っています)$/u],
    [/[うくすつぬぶむるぐたい]$/u, /^(?:ことにする|ことにした|ことにしました|ことになる|ことになった|ようにする|ようになる|ようになった)$/u],
  ];
  const SET_MAX = 12;
  function phrasesUnspaced(toks, lang, SET) {
    const out = new Map();
    for (let i = 0; i < toks.length; i++) {
      if (!toks[i].w) continue;
      let s = '';
      let best = -1;
      let bestS = '';
      for (let j = i; j < toks.length; j++) {
        const t = toks[j];
        if (!t.w || (j > i && t.i !== toks[j - 1].i + toks[j - 1].t.length)) break;
        s += t.t;
        if (s.length > SET_MAX) break;
        if (j > i && SET.has(s)) {
          best = j;
          bestS = s;
        }
      }
      // grammar patterns (Japanese): the longest run that is one
      if (SET === JA_SET) {
        // the verb's word (toks[i]) and the grammar after it, nothing before
        const heads = JA_GRAMMAR.filter(([h]) => h.test(toks[i].t));
        let tail = '';
        for (let j = i + 1; heads.length && j < toks.length && j < i + 6; j++) {
          const t = toks[j];
          if (!t.w || t.i !== toks[j - 1].i + toks[j - 1].t.length) break;
          tail += t.t;
          if (j > best && heads.some(([, tl]) => tl.test(tail))) {
            best = j;
            bestS = toks[i].t + tail;
          }
        }
      }
      if (best < 0) continue;
      out.set(i, { start: i, end: best, key: key(bestS, lang), inf: false });
      i = best;
    }
    return out;
  }

  // Korean: set phrases written as they are said; their words come from the tokenizer (particles
  // split off as it splits them in the line: 마음에 → 마음 + 에).
  const KO_SET = ['어쩔 수 없어', '어쩔 수 없다', '어쩔 수 없지', '어쩔 수 없었어', '어쩔 수 없어요', '말도 안 돼', '말도 안 되는', '말도 안 돼요', '신경 쓰지 마', '신경 쓰지 마세요', '신경 쓰지 말고', '신경 써', '신경 꺼', '그럴 리가 없어', '그럴 리가', '그럴 리 없어', '마음에 들어요', '마음에 들어', '마음에 안 들어', '마음에 들었어', '마음에 드는', '눈치가 없네', '눈치가 없어', '눈치가 빠르다', '눈치가 빠르네', '눈치 보지 마', '보고 싶어', '보고 싶어요', '보고 싶었어', '보고 싶었어요', '잘 먹겠습니다', '잘 먹었습니다', '잘 먹을게', '잘 지냈어', '잘 지냈어요', '잘 지내', '잘 지내요', '잘 자', '잘 자요', '잘 가', '잘 가요', '무슨 일이야', '무슨 일이에요', '무슨 일 있어', '무슨 일 있어요', '어떻게 된 거야', '어떻게 된 거예요', '배고파 죽겠어', '힘들어 죽겠어', '그냥 그래', '그냥 그래요', '밥 먹었어', '밥 먹었어요', '밥 먹자', '처음 뵙겠습니다', '큰일 났다', '큰일 났어', '정신 차려', '정신 차리세요', '시간 있어', '시간 있어요', '시간 없어', '괜찮을 거야', '그럴 수도 있지', '그럴 수 있어', '수 있어', '수 있어요', '수 있다', '수 없어', '수 없어요', '수 없다', '알아서 해', '어쩔 줄 몰라', '기가 막혀', '기가 막히네', '철이 없다', '철이 없어', '눈이 높다', '눈이 높아', '발이 넓다', '발이 넓어', '입이 무겁다', '귀가 얇다', '화가 나', '화가 났어', '화가 나요', '화 내지 마', '짜증 나', '짜증 나네', '짜증 나요', '관심 없어', '상관 없어', '상관 마', '가만히 있어', '그러게 말이야', '그러니까 말이야', '내 말이', '내 말이 그 말이야', '말이 돼', '말이 안 돼', '거짓말 하지 마', '장난 아니야', '장난 아니다', '장난하지 마', '장난 치지 마', '미안해 하지 마', '걱정 마', '걱정 마세요', '걱정하지 마', '걱정하지 마세요', '어떻게 해', '어떻게 하지', '어떻게 지냈어', '어떻게 지내요', '뭐 하고 있어', '뭐 해', '뭐 하는 거야', '왜 그래', '왜 그래요', '그만 좀 해', '좀 도와줘', '좀 도와주세요', '잠깐만 기다려', '잠깐만 기다려요', '수고 많으셨습니다', '고생 많았어', '파이팅 하자', '생일 축하해', '생일 축하합니다'];

  // Russian: written as said (ё, capitals); their words come from the tokenizer, so they match
  // the line's words however they are folded.
  const RU_SET = ['что с тобой', 'что с вами', 'что случилось', 'ничего страшного', 'как дела', 'как у тебя дела', 'как у вас дела', 'мне всё равно', 'тебе всё равно', 'ему всё равно', 'всё равно', 'не за что', 'я по тебе скучаю', 'скучаю по тебе', 'скучаю по', 'да ладно', 'не может быть', 'может быть', 'будь осторожен', 'будь осторожна', 'будьте осторожны', 'понятия не имею', 'не имею понятия', 'так себе', 'мне надо', 'мне нужно', 'тебе надо', 'тебе нужно', 'мне пора', 'нам пора', 'тебе пора', 'без проблем', 'нет проблем', 'ты прав', 'ты права', 'вы правы', 'он прав', 'она права', 'я не против', 'не против', 'это не твоё дело', 'не твоё дело', 'не ваше дело', 'честно говоря', 'по правде говоря', 'мне нравится', 'тебе нравится', 'ему нравится', 'ей нравится', 'мне нравятся', 'ни в коем случае', 'в любом случае', 'на всякий случай', 'в таком случае', 'у меня есть', 'у тебя есть', 'у него есть', 'у неё есть', 'у нас есть', 'у вас есть', 'у них есть', 'у меня нет', 'у тебя нет', 'у меня было', 'удачи тебе', 'доброе утро', 'добрый день', 'добрый вечер', 'спокойной ночи', 'до свидания', 'до завтра', 'до встречи', 'на самом деле', 'в самом деле', 'кстати говоря', 'между прочим', 'во всяком случае', 'по крайней мере', 'в конце концов', 'тем не менее', 'так что', 'потому что', 'для того чтобы', 'для того', 'как будто', 'то есть', 'как раз', 'до сих пор', 'всё время', 'всё ещё', 'ещё раз', 'сколько стоит', 'сколько лет', 'который час', 'как тебя зовут', 'как вас зовут', 'меня зовут', 'тебя зовут', 'не волнуйся', 'не волнуйтесь', 'не переживай', 'не беспокойся', 'не обращай внимания', 'обрати внимание', 'не торопись', 'не спеши', 'не важно', 'ну и что', 'ну ладно', 'ну да', 'ну конечно', 'конечно же', 'вот это да', 'вот так', 'вот и всё', 'и так далее', 'так и есть', 'как хочешь', 'как хотите', 'как скажешь', 'как обычно', 'как всегда', 'с удовольствием', 'с днём рождения', 'с новым годом', 'добро пожаловать', 'приятного аппетита', 'будь здоров', 'будьте здоровы', 'иди отсюда', 'отстань от меня', 'оставь меня в покое', 'в покое', 'тише ты', 'ни за что', 'ничего себе', 'чёрт возьми', 'чёрт побери', 'слава богу', 'боже мой', 'господи боже', 'не дай бог', 'дай бог', 'я так и знал', 'я так думаю', 'я так не думаю', 'мне кажется', 'мне жаль', 'очень жаль', 'к сожалению', 'к счастью', 'в общем', 'мне плохо', 'мне хорошо', 'мне холодно', 'мне жарко', 'мне скучно', 'мне страшно', 'мне стыдно', 'мне интересно', 'тебе интересно', 'мне всё понятно'];

  // English phrasal verbs: “figure it out”, “ran out of”, “pick you up”. The verb in any form
  // (run, runs, ran, running), and a pronoun may stand between it and its particle.
  const EN_PV = new Map();
  for (const p of ['figure out', 'give up', 'give in', 'give back', 'give away', 'run out', 'run out of', 'run into', 'run away', 'put up with', 'put off', 'put on', 'put away', 'put out', 'put down', 'call off', 'call back', 'call up', 'hang on', 'hang out', 'hang up', 'look forward to', 'look after', 'look up', 'look out', 'watch out', 'break up', 'break up with', 'break down', 'break into', 'pick up', 'make up', 'make out', 'make up for', 'get along', 'get along with', 'get over', 'get up', 'get back', 'get away', 'get in', 'get out', 'get on', 'get off', 'get rid of', 'get by', 'get through', 'get back to', 'come on', 'come up', 'come up with', 'come back', 'come across', 'come over', 'come in', 'come out', 'take off', 'take on', 'take over', 'take care of', 'take after', 'take back', 'take out', 'turn out', 'turn up', 'turn down', 'turn on', 'turn off', 'turn into', 'freak out', 'find out', 'work out', 'carry on', 'go on', 'go out', 'go off', 'go ahead', 'go over', 'go through', 'go back', 'set up', 'show up', 'show off', 'shut up', 'sit down', 'stand up', 'stand for', 'wake up', 'grow up', 'end up', 'catch up', 'catch up with', 'fill in', 'fill out', 'check in', 'check out', 'keep up', 'keep on', 'keep up with', 'let down', 'let go', 'mess up', 'screw up', 'calm down', 'cheer up', 'hurry up', 'slow down', 'back off', 'back up', 'bring up', 'bring back', 'cut off', 'drop off', 'drop out', 'fall apart', 'fall for', 'fit in', 'hold on', 'kick off', 'pass out', 'pass away', 'pay off', 'point out', 'pull over', 'rely on', 'sort out', 'stick to', 'think over', 'throw away', 'throw up', 'try on', 'try out', 'chill out', 'move on', 'move in', 'move out', 'deal with', 'count on', 'sum up', 'blow up', 'cool down', 'hand in', 'hand out', 'figure it out', 'work on', 'zone out', 'sleep in', 'lock up', 'clean up', 'show around', 'look around', 'turn around', 'come around', 'get around', 'hang around', 'mess around', 'fool around', 'run around', 'knock out', 'black out', 'crack up', 'grow apart', 'split up', 'ask out', 'ask for', 'wait for', 'care about', 'think about', 'talk about', 'worry about', 'hear about', 'believe in', 'insist on', 'depend on', 'apply for', 'pay for', 'laugh at', 'stare at', 'lean on', 'put up', 'tell off', 'walk out', 'walk away', 'get together', 'back down', 'dress up', 'eat out', 'log in', 'sign up', 'pop up', 'break out', 'cheat on', 'count in', 'shut down', 'look down on', 'give it up', 'own up', 'own up to', 'speak up', 'step down', 'step in', 'wear out', 'work up', 'wrap up', 'hook up', 'warm up', 'bring about', 'call in', 'carry out', 'hold up', 'hold back', 'keep away', 'keep out', 'let in', 'let out', 'pull off', 'pull out', 'put together', 'set off', 'settle down', 'stay up', 'take apart', 'tear up', 'tidy up', 'track down', 'turn over', 'use up', 'wipe out', 'write down']) {
    const [v, ...rest] = p.split(' ');
    if (!EN_PV.has(v)) EN_PV.set(v, []);
    EN_PV.get(v).push(rest);
  }
  for (const list of EN_PV.values()) list.sort((a, b) => b.length - a.length);
  const EN_IRR = {ran: 'run', broke: 'break', broken: 'break', made: 'make', got: 'get', gotten: 'get', took: 'take', taken: 'take', gave: 'give', given: 'give', came: 'come', went: 'go', gone: 'go', goes: 'go', held: 'hold', kept: 'keep', left: 'leave', brought: 'bring', thought: 'think', found: 'find', fell: 'fall', fallen: 'fall', threw: 'throw', thrown: 'throw', wore: 'wear', worn: 'wear', woke: 'wake', woken: 'wake', stood: 'stand', sat: 'sit', hung: 'hang', caught: 'catch', told: 'tell', blew: 'blow', blown: 'blow', grew: 'grow', grown: 'grow', did: 'do', done: 'do', does: 'do', had: 'have', has: 'have', saw: 'see', seen: 'see', spoke: 'speak', spoken: 'speak', paid: 'pay', tore: 'tear', torn: 'tear', drew: 'draw', felt: 'feel', heard: 'hear', led: 'lead', meant: 'mean', stuck: 'stick', wrote: 'write', written: 'write', was: 'be', were: 'be', is: 'be', are: 'be', am: 'be', been: 'be'};
  const EN_OBJ = new Set(['it', 'me', 'you', 'him', 'her', 'us', 'them', 'this', 'that', 'something', 'someone', 'everything', 'things']);
  /** The dictionary forms a word may be: running → run, figured → figure, watches → watch. */
  function enLemmas(w) {
    const out = [w];
    if (EN_IRR[w]) out.push(EN_IRR[w]);
    const strip = (suf) => {
      if (w.length <= suf.length + 1 || !w.endsWith(suf)) return;
      const st = w.slice(0, -suf.length);
      out.push(st, st + 'e');
      if (/([b-df-hj-np-tv-z])\1$/.test(st)) out.push(st.slice(0, -1)); // running → run
      if (st.endsWith('i')) out.push(st.slice(0, -1) + 'y'); // tried → try
    };
    strip('ing');
    strip('ed');
    strip('es');
    strip('s');
    return out;
  }
  function phrasalEn(toks, lang) {
    const out = [];
    const next = (k) => {
      k++;
      while (k < toks.length && !toks[k].w && JOIN.test(toks[k].t)) k++;
      return k < toks.length && toks[k].w ? k : -1;
    };
    for (let i = 0; i < toks.length; i++) {
      if (!toks[i].w) continue;
      const lem = enLemmas(toks[i].k).find((x) => EN_PV.has(x));
      if (!lem) continue;
      for (const rest of EN_PV.get(lem)) {
        let j = next(i);
        if (j < 0) break;
        // a pronoun before the particle: “figure it out” (not before a one-word preposition verb: “look it into” is not English)
        if (EN_OBJ.has(toks[j].k) && toks[j].k !== rest[0]) {
          const j2 = next(j);
          if (j2 >= 0 && toks[j2].k === rest[0]) j = j2;
        }
        let ok = toks[j].k === rest[0];
        let end = j;
        for (let r = 1; ok && r < rest.length; r++) {
          const n = next(end);
          ok = n >= 0 && toks[n].k === rest[r];
          if (ok) end = n;
        }
        if (!ok) continue;
        const text = toks.slice(i, end + 1).map((x) => x.t).join('').replace(/\s+/g, ' ');
        out.push({ start: i, end, key: key(text, lang), inf: false });
        break;
      }
    }
    return out;
  }

  // Polish and Turkish: written as said, words from the tokenizer.
  const PL_SET = ['co się stało', 'nie ma sprawy', 'daj spokój', 'dajże spokój', 'wszystko jedno', 'nie ma mowy', 'tęsknię za tobą', 'tęsknię za', 'mam nadzieję', 'mamy nadzieję', 'nie przejmuj się', 'nie martw się', 'dzięki bogu', 'jak się masz', 'jak się macie', 'nie szkodzi', 'na razie', 'coś ty', 'mam dość', 'mam tego dość', 'co ty gadasz', 'daj mi znać', 'dajcie znać', 'chodzi o to', 'o co chodzi', 'o co ci chodzi', 'trzymaj się', 'nie mam pojęcia', 'nie mam zielonego pojęcia', 'no i co z tego', 'i co z tego', 'co z tego', 'nie ma za co', 'dzień dobry', 'dobry wieczór', 'do widzenia', 'do zobaczenia', 'do jutra', 'przy okazji', 'w porządku', 'nic nie szkodzi', 'nic się nie stało', 'to nic$', 'jasne że', 'no jasne', 'oczywiście że', 'na pewno', 'w ogóle', 'wcale nie', 'mimo to', 'w końcu', 'od razu', 'na przykład', 'po prostu', 'przede wszystkim', 'tak naprawdę', 'w każdym razie', 'z drugiej strony', 'to zależy', 'zależy mi', 'zależy mi na', 'nie zależy mi', 'podoba mi się', 'podobasz mi się', 'nie podoba mi się', 'chce mi się', 'nie chce mi się', 'chce mi się pić', 'chce mi się spać', 'jest mi zimno', 'jest mi gorąco', 'jest mi przykro', 'przykro mi', 'szkoda że', 'jak to$', 'no to co', 'co słychać', 'co u ciebie', 'jak leci', 'daj mi spokój', 'zostaw mnie w spokoju', 'uważaj na siebie', 'bądź ostrożny', 'nie ma problemu', 'masz rację', 'nie masz racji', 'mam rację', 'miałeś rację', 'miałaś rację', 'zamknij się', 'odczep się', 'rzecz w tym', 'nic dziwnego', 'nie da się', 'da się', 'dam radę', 'dasz radę', 'damy radę', 'nie dam rady', 'zdaje mi się', 'wydaje mi się', 'mam na myśli', 'co masz na myśli', 'nie ma sensu', 'to ma sens', 'w sumie', 'no właśnie', 'tak sobie', 'jako tako', 'byle jak'];
  const TR_SET = ['ne oldu', 'kolay gelsin', 'geçmiş olsun', 'boş ver', 'hiç fark etmez', 'fark etmez', 'seni özledim', 'özledim seni', 'çok yaşa', 'sen de gör', 'afiyet olsun', 'bir şey değil', 'ne haber', 'kafayı yedim', 'kafayı yemek', 'canım sıkılıyor', 'canım sıkıldı', 'canı sıkılmak', 'aklıma geldi', 'aklıma gelmedi', 'hadi ya', 'hadi bakalım', 'merak etme', 'merak ediyorum', 'ne demek istiyorsun', 'ne demek', 'hoşça kal', 'iyi ki varsın', 'iyi ki doğdun', 'sağ ol', 'sağ olun', 'bana bak', 'kusura bakma', 'kusura bakmayın', 'önemli değil', 'tamam mı', 'tamam o zaman', 'ne yapalım', 'ne yapayım', 'ne yapıyorsun', 'ne var ne yok', 'her neyse', 'neyse ki', 'bir dakika', 'bir saniye', 'bekle bir dakika', 'çok güzel', 'çok iyi', 'iyi geceler', 'iyi günler', 'iyi akşamlar', 'yarın görüşürüz', 'başın sağ olsun', 'elinize sağlık', 'eline sağlık', 'ellerine sağlık', 'hayırlı olsun', 'allah kahretsin', 'aman tanrım', 'ne güzel', 'ne yazık ki', 'bana göre', 'sana göre', 'hiç de değil', 'hiç değil', 'yok artık', 'olur mu öyle şey', 'tabii ki', 'emin misin', 'emin değilim', 'dikkat et', 'dikkatli ol', 'acele et', 'acele etme', 'sakin ol', 'rahat ol', 'takma kafana', 'kafana takma', 'kafam karıştı', 'canım benim', 'umurumda değil', 'umrumda değil', 'beni rahat bırak', 'rahat bırak', 'çok sağ ol', 'teşekkür ederim', 'rica ederim', 'bir şey olmaz', 'bir şey olmadı', 'ne alaka', 'alakası yok', 'hiç alakası yok', 'işte bu', 'işte o kadar', 'o kadar', 'ne kadar', 'kaç para', 'ne zaman', 'nereye gidiyorsun', 'ne var', 'ne oluyor', 'neler oluyor', 'ne oluyor burada'];

  // Swedish, Indonesian and Hindi: written as said, words from the tokenizer.
  const SV_SET = ['hur mår du', 'hur är det', 'det gör ingenting', 'jag saknar dig', 'saknar dig', 'det spelar ingen roll', 'spelar ingen roll', 'ta det lugnt', 'ha det bra', 'jag har ingen aning', 'ingen aning', 'hör av dig', 'hör av er', 'vad håller du på med', 'håller på med', 'håller på att', 'lägg av', 'skynda dig', 'skynda på', 'jag ger upp', 'ger upp', 'ge upp', 'tack så mycket', 'tack för det', 'ursäkta mig', 'förlåt mig', 'det var så lite', 'inga problem', 'hej då', 'vi ses', 'vi ses sen', 'vi ses i morgon', 'god natt', 'god morgon', 'sov gott', 'lycka till', 'grattis på födelsedagen', 'vad bra', 'vad synd', 'så synd', 'det är synd', 'hur gammal är du', 'vad heter du', 'jag heter', 'det stämmer', 'det stämmer inte', 'stämmer inte', 'jag vet inte', 'det beror på', 'beror på', 'i alla fall', 'i så fall', 'till exempel', 'på riktigt', 'på allvar', 'hålla med', 'jag håller med', 'håller med', 'tycker om', 'jag tycker om dig', 'jag älskar dig', 'bry dig inte', 'bryr mig inte', 'jag bryr mig inte', 'strunt samma', 'det är kört', '^ge dig$', 'ge mig ett handtag', 'ta hand om dig', 'ta hand om', 'hålla käften', 'håll käften', 'håll tyst', 'se upp', 'passa dig', 'akta dig', 'kom hit', 'gå härifrån', 'vad händer', 'vad hände', 'vad är det', 'vad är det som händer'];
  const ID_SET = ['apa kabar', 'tidak apa-apa', 'nggak apa-apa', 'gak apa-apa', 'aku kangen kamu', 'kangen kamu', 'hati-hati di jalan', 'terserah kamu', 'sudah makan', 'udah makan', 'ayo cepat', 'gak tahu', 'nggak tahu', 'tidak tahu', 'selamat jalan', 'selamat tinggal', 'selamat pagi', 'selamat siang', 'selamat sore', 'selamat malam', 'selamat tidur', 'selamat makan', 'selamat ulang tahun', 'jangan khawatir', 'gimana sih', 'nggak usah', 'gak usah', 'tidak usah', 'terima kasih', 'makasih banyak', 'terima kasih banyak', 'sampai jumpa', 'sampai nanti', 'sampai besok', 'permisi dulu', 'maaf ya', 'mohon maaf', 'tidak masalah', 'nggak masalah', 'gak masalah', 'sebentar ya', 'tunggu sebentar', 'bagaimana kabarmu', 'ada apa', 'kenapa sih', 'lagi apa', 'lagi ngapain', 'mau ke mana', 'dari mana', 'biarin aja', 'biar saja', 'apa aja', 'yang penting', 'jangan begitu', 'jangan gitu', 'memang begitu', 'ya udah', 'ya sudah', 'oke deh', 'boleh juga', 'enak banget', 'capek banget', 'aku cinta kamu', 'aku sayang kamu', 'semoga beruntung', 'cepat sembuh', 'semoga cepat sembuh', 'semangat ya'];
  const HI_SET = ['क्या हाल है', 'क्या हाल हैं', 'कैसे हो', 'कैसी हो', 'कोई बात नहीं', 'मुझे तुम्हारी याद आती है', 'याद आती है', 'याद आ रही है', 'चलो चलते हैं', 'ध्यान रखना', 'अपना ध्यान रखना', 'ध्यान रखो', 'मुझे नहीं पता', 'नहीं पता', 'पता नहीं', 'क्या बात है', 'फ़िक्र मत करो', 'फिक्र मत करो', 'चिंता मत करो', 'बहुत बढ़िया', 'जल्दी करो', 'मुझे भूख लगी है', 'भूख लगी है', 'प्यास लगी है', 'नींद आ रही है', 'चुप रहो', 'चुप हो जाओ', 'ठीक है', 'कोई नहीं', 'मज़ाक कर रहे हो', 'मज़ाक मत करो', 'बहुत बहुत धन्यवाद', 'माफ़ कीजिए', 'माफ़ करना', 'माफ़ करो', 'फिर मिलेंगे', 'फिर मिलते हैं', 'कल मिलते हैं', 'शुभ रात्रि', 'आपका नाम क्या है', 'तुम्हारा नाम क्या है', 'मेरा नाम', 'क्या हुआ', 'क्या हो रहा है', 'क्या कर रहे हो', 'कहाँ जा रहे हो', 'मुझे अच्छा लगता है', 'अच्छा लगा', 'मुझे पसंद है', 'मैं तुमसे प्यार करता हूँ', 'मैं तुमसे प्यार करती हूँ', 'बस करो', 'रहने दो', 'जाने दो', 'कोई फ़र्क नहीं पड़ता', 'फ़र्क नहीं पड़ता', 'सच में', 'हाँ जी', 'नहीं जी', 'एक मिनट', 'रुको ज़रा', 'ज़रा रुको', 'सुनो तो', 'चलो ठीक है', 'कोई बात नहीं यार', 'भाई साहब'];

  // Arabic: written as said, words from the tokenizer.
  const AR_SET = ['كيف حالك', 'كيف الحال', 'لا بأس', 'إن شاء الله', 'ان شاء الله', 'الحمد لله', 'شكرا جزيلا', 'على فكرة', 'لا يهم', 'مع السلامة', 'أنا مشتاق لك', 'مشتاق لك', 'يا حبيبي', 'يا حبيبتي', 'ما في مشكلة', 'ما فيش مشكلة', 'مش مشكلة', 'مو مشكلة', 'لا مشكلة', 'صباح الخير', 'صباح النور', 'مساء الخير', 'مساء النور', 'تصبح على خير', 'تصبحين على خير', 'وأنت من أهله', 'الله يعطيك العافية', 'يعطيك العافية', 'الله يسلمك', 'لا شكر على واجب', 'من فضلك', 'لو سمحت', 'يا ريت', 'ولا يهمك', 'على كل حال', 'في الحقيقة', 'شو في', 'شو صار', 'ماذا حدث', 'ولا شي', 'أهلا وسهلا', 'أهلا بك', 'شوي شوي', 'على طول', 'يا سلام', 'بإذن الله', 'لا سمح الله', 'الله يرحمه', 'الحمد لله على السلامة', 'كل عام وأنتم بخير', 'عيد مبارك', 'رمضان كريم', 'يلا نروح', 'يلا بينا', 'يلا بنا', 'خلاص يكفي', 'ما عليك', 'ما عليه', 'الله أعلم', 'الله يخليك', 'مع بعض', 'في أمان الله', 'إلى اللقاء', 'إلى اللقاء غدا', 'أراك لاحقا', 'أراك غدا', 'نهارك سعيد', 'بكل سرور', 'بكل تأكيد', 'من غير شر', 'الله معك', 'الله يحفظك', 'ما هو اسمك', 'ما اسمك', 'شو اسمك', 'لا أعرف', 'ما بعرف', 'مش عارف', 'ما أدري', 'عن جد', 'والله العظيم', 'يا الله', 'يا رب'];

  // Vietnamese: words of two or more syllables are written apart (cảm ơn “thank you”, bây giờ
  // “now”), and each syllable alone means something else (cảm “feel”, ơn “favour”).
  const VI_SET = ['xin chào', 'chào bạn', 'tạm biệt', 'hẹn gặp lại', 'hẹn gặp lại sau', 'cảm ơn', 'cám ơn', 'cảm ơn bạn', 'cảm ơn nhiều', 'xin lỗi', 'không sao', 'không sao đâu', 'không có gì', 'đừng lo', 'đừng lo lắng', 'cố lên', 'trời ơi', 'chúc mừng', 'chúc mừng sinh nhật', 'chúc ngủ ngon', 'ngủ ngon', 'rất vui được gặp bạn', 'bạn có khỏe không', 'bạn khỏe không', 'khỏe không', 'dạo này thế nào', 'lâu rồi không gặp', 'không biết', 'tôi không biết', 'hiểu rồi', 'tôi hiểu rồi', 'biết rồi', 'được rồi', 'thôi được rồi', 'thôi đi', 'đi thôi', 'chờ một chút', 'đợi một chút', 'đợi đã', 'khoan đã', 'thật không', 'thật sao', 'thật à', 'vậy à', 'thế à', 'sao vậy', 'có chuyện gì', 'có chuyện gì vậy', 'chuyện gì vậy', 'làm ơn', 'giúp tôi với', 'cứu tôi với', 'im đi', 'anh yêu em', 'em yêu anh', 'anh nhớ em', 'em nhớ anh', 'đương nhiên', 'tất nhiên', 'dĩ nhiên', 'chắc chắn', 'có lẽ', 'hình như', 'thật ra', 'thực ra', 'nói chung', 'ví dụ', 'dù sao', 'dù sao đi nữa', 'nói thật', 'không thể nào', 'không thể', 'có thể', 'phải không', 'đúng không', 'đúng rồi', 'không phải', 'không được', 'không cần', 'mặc kệ', 'tùy bạn', 'bình thường', 'dễ thương', 'đẹp trai', 'xinh đẹp', 'chết tiệt', 'bây giờ', 'hôm nay', 'hôm qua', 'ngày mai', 'năm nay', 'buổi sáng', 'buổi tối', 'khi nào', 'bao giờ', 'lúc nào', 'ở đâu', 'tại sao', 'vì sao', 'thế nào', 'như thế nào', 'làm sao', 'bao nhiêu', 'bao lâu', 'cái gì', 'làm gì', 'một chút', 'một lát', 'một mình', 'cùng nhau', 'với nhau', 'tất cả', 'mọi người', 'người ta', 'chúng ta', 'chúng tôi', 'các bạn', 'anh ấy', 'cô ấy', 'bởi vì', 'cho nên', 'vì vậy', 'tuy nhiên', 'nhưng mà', 'mặc dù', 'nếu như', 'như vậy', 'gia đình', 'bạn bè', 'bạn gái', 'bạn trai', 'điện thoại', 'tiếng việt', 'việt nam'];
  // (the tone of oa, oe, uy is written on either vowel: hòa and hoà, khỏe and khoẻ, thúy and thuý)
  const VI_TONE = '[\u0300\u0301\u0303\u0309\u0323]';
  const viTones = (p) => {
    const d = p.normalize('NFD');
    const old = d.replace(new RegExp('(?<![qQ])([oOuU])([aAeEyY])(' + VI_TONE + ')(?=\\s|$)', 'g'), '$1$3$2');
    const now = d.replace(new RegExp('(?<![qQ])([oOuU])(' + VI_TONE + ')([aAeEyY])(?=\\s|$)', 'g'), '$1$3$2');
    return [old.normalize('NFC'), now.normalize('NFC')];
  };

  const PHRASES = {
    nl: ["wat is er aan de hand", "aan de hand", "het maakt niet uit", "maakt niet uit", "het maakt me niet uit", "ik heb er geen zin in", "heb er geen zin in", "geen zin in", "heb zin in", "^zin in", "doe maar rustig aan", "doe rustig aan", "rustig aan", "kom op", "schiet op", "ik mis je", "mis je", "ik mis jou", "dat klopt niet", "dat klopt", "klopt niet", "klopt het", "geen idee", "pas op", "ik ben het met je eens", "ben het met je eens", "met je eens", "ben het eens", "zijn het eens", "bent het eens", "is het eens", "ben het niet eens", "zijn het niet eens", "laat maar", "het spijt me", "spijt me", "ik heb het druk", "heb het druk", "het druk", "hou je mond", "houd je mond", "hoe gaat het met je", "hoe gaat het", "^gaat het", "op tijd", "te laat", "in orde", "dank je wel", "dank u wel", "dank je", "graag gedaan", "geen probleem", "maak je geen zorgen", "geen zorgen", "dat meen je niet", "meen je dat", "echt waar", "nou en", "tot ziens", "tot straks", "tot morgen", "eet smakelijk", "veel plezier", "veel succes", "het gaat goed", "gaat goed", "het lukt niet", "het is gelukt", "het kan me niet schelen", "kan me niet schelen", "op een gegeven moment", "af en toe", "zo meteen", "in plaats van", "ten minste", "in ieder geval", "hoe dan ook", "er is", "er zijn", "er was", "aan de beurt", "hou op", "houd op", "ga weg", "kom binnen", "ga zitten", "wacht even", "geen sprake van", "dat zal wel", "zeg maar", "weet je wat", "weet je", "nou ja", "ach ja", "het gaat om", "waar gaat het om", "wat maakt het uit", "hartstikke goed", "helemaal goed", "van harte", "dat valt mee", "dat valt tegen", "het valt mee", "dat geeft niet", "het geeft niet", "geeft niet"],
    fr: ["d accord", "il y a", "il n y a", "en fait", "parce que", "parce qu", "tout à fait", "tout de suite", "tout le monde", "qu est ce que", "qu est ce qui", "qu est ce qu", "est ce que", "est ce qu", "à peu près", "d ailleurs", "au moins", "du moins", "quand même", "de temps en temps", "tout à l heure", "en train de", "en train d", "à cause de", "à cause du", "grâce à", "au lieu de", "ça va", "n importe quoi", "n importe qui", "n importe où", "s il vous plaît", "s il te plaît", "bien sûr", "tout de même", "à la fois", "en effet", "du coup", "de toute façon", "en tout cas", "tant pis", "tant mieux", "pas mal de", "pas mal d", "pas mal", "au fait", "à plus tard", "à bientôt", "en même temps", "tout à coup", "au revoir", "^de rien", "il faut", "il s agit de", "il s agit d", "avoir besoin de", "a besoin de", "ai besoin de", "as besoin de", "par contre", "par exemple", "en plus", "de plus en plus", "de moins en moins", "à part", "en face de", "à côté de", "au bout de", "par terre", "tout le temps", "pas du tout", "plutôt que", "dès que", "bien que", "alors que", "tandis que", "jusqu à", "au cas où", "ça y est", "à mon avis", "en avoir marre", "j en ai marre", "en ai marre", "on y va", "on y va pas", "vas y", "allez y", "vaut le coup", "vaut la peine", "valait le coup", "ça vaut le coup", "je m en fiche", "je m en fous", "m en fiche", "m en fous", "je m en vais", "fait plaisir", "ça me fait plaisir", "s est passé", "ce qui s est passé", "qu est ce qui s est passé", "ça s est passé", "~c est", "~c était", "~s il", "~s ils", "ça va +inf", "vais +inf", "vas +inf", "va +inf", "allons +inf", "allez +inf", "vont +inf", "allait +inf", "allais +inf", "viens de +inf", "viens d +inf", "vient de +inf", "vient d +inf", "venons de +inf", "venons d +inf", "venez de +inf", "venez d +inf", "viennent de +inf", "viennent d +inf", "venait de +inf", "venait d +inf", "venais de +inf", "venais d +inf", "laisse tomber", "laissez tomber", "c est pas grave", "ce n est pas grave", "pas grave", "ça fait longtemps", "qu est ce qui se passe", "on s en va", "s en va", "te rends compte", "se rend compte", "me rends compte", "vous rendez compte", "nous rendons compte", "se rendent compte", "rends compte", "rendre compte", "s est rendu compte", "a l air", "as l air", "ai l air", "avez l air", "ont l air", "avait l air", "avoir l air", "fais gaffe", "faites gaffe", "faire gaffe", "ça ne me regarde pas", "ça me regarde pas", "ça ne te regarde pas", "ça te regarde pas", "ça ne vous regarde pas", "ça vous regarde pas", "je me demande", "il vaut mieux", "vaut mieux", "valait mieux", "as raison", "a raison", "ai raison", "avez raison", "avons raison", "ont raison", "avais raison", "avait raison", "avoir raison", "as tort", "a tort", "ai tort", "avez tort", "ont tort", "avais tort", "avait tort", "avoir tort", "je m en occupe", "m en occupe", "t en occupe", "s en occupe", "arrête de +inf", "arrêtez de +inf", "arrêter de +inf", "arrêtes d +inf", "arrête d +inf", "arrêtez d +inf", "tu te fous de moi", "te fous de moi", "vous vous foutez de moi", "tu te fiches de moi", "te fiches de moi", "se fout de", "se fiche de", "ça me fait peur", "me fait peur", "te fait peur", "fait peur", "faire peur", "ai hâte de", "as hâte de", "a hâte de", "avons hâte de", "avoir hâte de", "j ai hâte de", "j ai hâte", "j ai du mal à", "on s en fout", "s en fout", "s en fiche", "on s en fiche", "a pété les plombs", "pété les plombs", "péter les plombs", "pète les plombs", "pété un câble", "péter un câble", "pète un câble", "t inquiète", "ne t inquiète pas", "t inquiète pas", "ne vous inquiétez pas", "ça ne sert à rien", "ça sert à rien", "ne sert à rien", "sert à rien", "à quoi ça sert", "m a posé un lapin", "posé un lapin", "poser un lapin", "je n en peux plus", "n en peux plus", "j en peux plus", "en peux plus", "fais comme chez toi", "faites comme chez vous", "ça te dit", "ça vous dit", "ça te dirait", "ça ne me dit rien", "ça me dit rien", "ne me dit rien", "il faut que j y aille", "faut que j y aille", "je dois y aller", "tu me manques", "vous me manquez", "il me manque", "elle me manque", "me manques", "me manque", "me manquent", "te manque", "lui manque", "ai du mal à", "as du mal à", "a du mal à", "avons du mal à", "ont du mal à", "avoir du mal à", "la moindre des choses", "on verra bien", "on verra", "ça m étonnerait", "ça m étonne", "je m en doutais", "m en doutais", "s en doutait", "je m en doute", "je te le jure", "je te jure", "je vous le jure", "laisse moi tranquille", "laissez moi tranquille", "fiche moi la paix", "fous moi la paix", "laisse moi", "ai beau +inf", "as beau +inf", "a beau +inf", "avons beau +inf", "avez beau +inf", "ont beau +inf", "avoir beau +inf", "avait beau +inf", "n y arrive pas", "n y arrive", "y arrive pas", "j y arrive", "y arriver", "as intérêt à", "a intérêt à", "avez intérêt à", "t as intérêt à", "me suis trompé", "me suis trompée", "t es trompé", "t es trompée", "s est trompé", "s est trompée", "tu te trompes", "te trompes", "vous vous trompez", "se tromper", "qu est ce que tu fiches", "qu est ce que tu fous", "qu est ce que tu fais là", "ça marche", "tant que", "ça se voit", "ça se passe", "ça te regarde", "c est n importe quoi", "c est pas la peine", "ce n est pas la peine", "pas la peine", "c est dommage", "quel dommage", "à tout à l heure", "^à toute$", "c est parti", "on y est", "j y crois pas", "je n y crois pas", "n importe comment", "sur le coup", "d un coup", "coup de main", "donner un coup de main", "un coup de fil", "passer un coup de fil", "avoir la flemme", "j ai la flemme", "la flemme", "ça me saoule", "tu me saoules", "j ai capté", "t as capté", "j ai pigé", "t as pigé", "il pleut des cordes", "j en ai ras le bol", "en ai ras le bol", "ras le bol", "il y en a", "il n y en a pas", "il n y en a plus", "t as vu", "c est la galère", "quelle galère", "ça me soûle", "ça me gonfle", "ça me plaît", "ça te plaît", "ça vous plaît", "s il te plait", "je m appelle", "tu t appelles", "il s appelle", "elle s appelle", "on s appelle", "vous vous appelez", "nous nous appelons", "ils s appellent", "elles s appellent", "comment tu t appelles", "comment vous appelez vous", "comment il s appelle", "comment elle s appelle", "comment ça s appelle", "ne t en fais pas", "t en fais pas", "ne vous en faites pas", "vous en faites pas", "on se voit", "on se voit demain", "on se voit plus tard", "on se voit bientôt", "je me suis fait avoir", "me suis fait avoir", "se faire avoir", "s est fait avoir", "t es fait avoir", "je m excuse", "je m excuse pas", "excuse moi", "excusez moi", "tu te moques de moi", "te moques de moi", "vous vous moquez de moi", "se moque de moi", "se moquer de", "je m en souviens", "tu t en souviens", "je m en suis rendu compte", "je me débrouille", "débrouille toi", "se débrouiller", "je me casse", "je me casse la tête", "se casser la tête", "on se casse", "casse toi", "barre toi", "je me tire", "je me tais", "tais toi", "taisez vous", "dépêche toi", "dépêchez vous", "assieds toi", "asseyez vous", "calme toi", "calmez vous", "approche toi", "lève toi", "réveille toi", "fais toi plaisir", "je me fais du souci", "se faire du souci", "ça se fait pas", "ça ne se fait pas"],
    es: ["qué onda", "no manches", "no mames", "me vale", "me vale madre", "estoy hecho polvo", "estoy hecha polvo", "hecho polvo", "hecha polvo", "me mola", "mola mucho", "qué pasada", "qué guay", "ni de coña", "mala leche", "me importa un pepino", "ponte las pilas", "ponerse las pilas", "está cañón", "qué rollo", "buen rollo", "mal rollo", "qué padre", "qué chido", "de bajón", "me da igual", "qué fuerte", "te echo de menos", "estoy harto", "estoy harta", "qué va$", "venga ya", "me da pena", "dar la lata", "deja de dar la lata", "estás en las nubes", "está en las nubes", "estar en las nubes", "qué morro", "estoy flipando", "me flipa", "por favor", "sin embargo", "a lo mejor", "por supuesto", "hay que", "por eso", "por fin", "^de nada", "a veces", "de repente", "sobre todo", "a menudo", "lo siento", "o sea", "es decir", "ya que", "de hecho", "en realidad", "por lo menos", "al menos", "a pesar de", "en vez de", "en lugar de", "a través de", "de verdad", "por lo tanto", "poco a poco", "hoy en día", "cada vez", "otra vez", "tal vez", "a la vez", "de vez en cuando", "en seguida", "sin duda", "qué tal", "ni siquiera", "no obstante", "mientras tanto", "da igual", "vale la pena", "tener que", "tengo que", "tienes que", "tiene que", "tenemos que", "tienen que", "acabo de", "acaba de", "de todos modos", "de todas formas", "a lo largo de", "en cuanto a", "por ejemplo", "por cierto", "a punto de", "a la derecha", "a la izquierda", "de acuerdo", "qué pasa", "lo que", "a partir de", "en serio", "ya no", "todavía no", "dar cuenta", "me doy cuenta", "te das cuenta", "se da cuenta", "voy a +inf", "vas a +inf", "va a +inf", "vamos a +inf", "van a +inf", "iba a +inf", "ibas a +inf", "iban a +inf", "ir a +inf", "vuelvo a +inf", "vuelves a +inf", "vuelve a +inf", "volvemos a +inf", "vuelven a +inf", "volví a +inf", "volvió a +inf", "volvieron a +inf", "volver a +inf", "empiezo a +inf", "empiezas a +inf", "empieza a +inf", "empiezan a +inf", "empezó a +inf", "empezar a +inf", "comienza a +inf", "comenzó a +inf", "ayúdame a +inf", "ayudar a +inf", "acabo de +inf", "acabas de +inf", "acaba de +inf", "acabamos de +inf", "acaban de +inf", "acabar de +inf", "dejo de +inf", "dejas de +inf", "deja de +inf", "dejamos de +inf", "dejan de +inf", "dejé de +inf", "dejó de +inf", "dejar de +inf", "trato de +inf", "trata de +inf", "tratar de +inf", "tengo que +inf", "tienes que +inf", "tiene que +inf", "tenemos que +inf", "tienen que +inf", "tenía que +inf", "tuve que +inf", "tener que +inf", "hay que +inf", "da la gana", "me da la gana", "te da la gana", "le da la gana", "no me da la gana", "no le da la gana", "me cae bien", "te cae bien", "le cae bien", "me cae mal", "te cae mal", "le cae mal", "me cae muy bien", "me caes bien", "me caes mal", "nos cae bien", "cae bien", "cae mal", "echo de menos", "echas de menos", "echa de menos", "echamos de menos", "echan de menos", "eché de menos", "echaba de menos", "echar de menos", "se me olvidó", "se me olvida", "se me ha olvidado", "se te olvidó", "se le olvidó", "se nos olvidó", "se me pasó", "date prisa", "daos prisa", "dense prisa", "darse prisa", "tengo prisa", "tienes prisa", "tener prisa", "nada que ver", "tiene nada que ver", "tiene que ver con", "tienen que ver con", "tiene algo que ver", "tiene mucho que ver", "no tiene nada que ver", "me di cuenta", "te diste cuenta", "se dio cuenta", "nos dimos cuenta", "se dieron cuenta", "darse cuenta", "me he dado cuenta", "te has dado cuenta", "se ha dado cuenta", "date cuenta", "tienes razón", "tiene razón", "tengo razón", "tenemos razón", "tienen razón", "tenías razón", "tenía razón", "tener razón", "tienes toda la razón", "tenías toda la razón", "hace frío", "hace calor", "hace mucho frío", "hace mucho calor", "hace buen tiempo", "hace mal tiempo", "hace sol", "hace viento", "hacía frío", "hacía calor", "tengo ganas de", "tienes ganas de", "tiene ganas de", "tenemos ganas de", "tienen ganas de", "tenía ganas de", "tener ganas de", "me llevo bien", "te llevas bien", "se lleva bien", "nos llevamos bien", "se llevan bien", "llevarse bien", "me llevo mal", "se llevan mal", "ni idea", "ni hablar", "hasta las narices", "estoy hasta las narices", "al final", "al principio", "al fin y al cabo", "de momento", "por ahora", "ahora mismo", "por si acaso", "para nada", "en absoluto", "claro que sí", "claro que no", "ya está", "a ver", "me hace falta", "te hace falta", "le hace falta", "nos hace falta", "hace falta", "hacía falta", "tener cuidado", "ten cuidado", "tened cuidado", "tenga cuidado", "tengan cuidado", "hay que tener cuidado", "te importa si", "le importa si", "os importa si", "no te preocupes", "no se preocupe", "lo que pasa es que", "lo que pasa", "qué te pasa", "qué le pasa", "qué os pasa", "no pasa nada", "lo pasé bien", "lo pasamos bien", "pasarlo bien", "pásalo bien", "echar una mano", "échame una mano", "me echas una mano", "tomar el pelo", "me estás tomando el pelo", "meter la pata", "metí la pata", "hacer caso", "hazme caso", "no me hace caso", "tener en cuenta", "ten en cuenta", "qué te parece", "qué le parece", "me parece bien", "me parece mal", "qué más da", "tengo hambre", "tienes hambre", "tengo sed", "tengo sueño", "tengo frío", "tengo calor", "tengo miedo", "tienes miedo", "tiene miedo"],
    de: ["null bock", "keinen bock", "kein bock", "hab keinen bock", "bock haben", "ich bin pleite", "bin pleite", "fix und fertig", "ist mir wurst", "das ist mir wurst", "schwein gehabt", "daumen drücken", "geht mir auf den keks", "auf den keks", "tomaten auf den augen", "blau machen", "das ist der hammer", "spinnst du", "du spinnst", "geht's noch", "nicht schlecht", "voll krass", "echt jetzt", "na los", "das geht dich nichts an", "geht dich nichts an", "es gibt", "gibt es", "na ja", "auf jeden fall", "keine ahnung", "zum beispiel", "vor allem", "ab und zu", "nach wie vor", "immer noch", "noch einmal", "noch mal", "auf einmal", "zum glück", "gar nicht", "gar nichts", "überhaupt nicht", "im moment", "im gegenteil", "in ordnung", "schon wieder", "alles klar", "bis bald", "bis später", "tut mir leid", "es tut mir leid", "vor kurzem", "je nachdem", "auf keinen fall", "eigentlich nicht", "nicht mehr", "noch nicht", "so viel", "zu hause", "nach hause", "ein bisschen", "ein paar", "von mir aus", "mal sehen", "um gottes willen", "meiner meinung nach", "es geht", "wie geht es", "geht es", "was ist los", "ist los", "keine lust", "habe keine lust", "hast keine lust", "hat keine lust", "lust auf", "hast du lust", "ist mir egal", "ist dir egal", "mir egal", "das ist egal", "mach dir keine sorgen", "macht euch keine sorgen", "machen sie sich keine sorgen", "keine sorgen", "habe es satt", "hab es satt", "hab's satt", "habe die nase voll", "die nase voll", "macht nichts", "das macht nichts", "angst vor", "habe angst", "hast angst", "hat angst", "hast recht", "hat recht", "habe recht", "haben recht", "hattest recht", "hatte recht", "recht haben", "freue mich auf", "freust dich auf", "freut sich auf", "freuen uns auf", "freue mich", "freut mich", "lass mich in ruhe", "lass ihn in ruhe", "lass sie in ruhe", "in ruhe lassen", "nicht mein bier", "drücke dir die daumen", "drück mir die daumen", "die daumen drücken", "glück gehabt", "hast glück", "hatte glück", "hattest glück", "viel glück", "das stimmt nicht", "das stimmt", "stimmt nicht", "hast glück gehabt", "hat glück gehabt", "habe glück gehabt", "haben glück gehabt", "kann ihn gut leiden", "kann sie gut leiden", "kann ihn nicht leiden", "kann sie nicht leiden", "nicht leiden", "ist mir peinlich", "komm schon", "na und", "von wegen", "mir ist kalt", "mir ist warm", "mir ist schlecht", "mir ist langweilig", "es geht mir gut", "mir geht's gut", "es geht um", "geht's um", "worum geht es", "keine zeit", "hab keine zeit", "habe keine zeit", "schon gut", "ganz schön", "na klar", "nicht wahr", "oder so", "und so weiter", "ich weiß nicht", "weiß nicht", "ich glaube schon", "ich glaube nicht", "wie bitte", "bis morgen", "gute nacht", "gute reise", "sag mal", "sag bescheid", "bescheid sagen", "bescheid wissen", "weiß bescheid", "mach's gut", "mach schnell", "beeil dich", "beeilt euch", "zum teufel", "verdammt noch mal", "es reicht", "das reicht", "ich bin dran", "du bist dran", "wer ist dran"],
    it: ["che figata", "che palle", "non me ne frega niente", "non me ne frega", "me ne frega", "che schifo", "mi fa schifo", "fuori di testa", "che casino", "stanco morto", "stanca morta", "sono al verde", "al verde", "che sfiga", "tutto a posto", "ma va$", "cavoli tuoi", "fatti i fatti tuoi", "fatti gli affari tuoi", "un occhio della testa", "^non fa nulla", "che figo", "mi va bene", "ti va bene", "mi va", "sono a pezzi", "che fregatura", "ho una fame da lupi", "fame da lupi", "per favore", "per esempio", "a proposito", "d accordo", "invece di", "a volte", "di solito", "per caso", "in effetti", "a posto", "va bene", "non importa", "per forza", "di nuovo", "un po", "poco a poco", "in fretta", "ogni tanto", "prima di", "a meno che", "per fortuna", "in realtà", "di sicuro", "dal momento che", "fino a", "mi dispiace", "per sempre", "ce l ho", "ce l hai", "ce la faccio", "~c è", "~ci sono", "che cosa", "lo stesso", "comunque sia", "a dire il vero", "in ogni caso", "più o meno", "sempre più", "piano piano", "da parte di", "a causa di", "grazie a", "nel frattempo", "che cosa ti succede", "cosa ti succede", "che ti succede", "non mi va", "mi va di", "ti va di", "ti va", "non mi va di", "mi manchi", "mi manca", "mi mancano", "ti manco", "non vedo l ora", "vedo l ora", "hai ragione", "ha ragione", "ho ragione", "avevi ragione", "aveva ragione", "avere ragione", "hai torto", "ha torto", "fa freddo", "fa caldo", "fa bel tempo", "fa brutto tempo", "faceva freddo", "faceva caldo", "^non fa niente", "^fa niente", "ce l ho fatta", "ce l hai fatta", "ce l ha fatta", "ce l abbiamo fatta", "ce la fai", "ce la fa", "ce la facciamo", "non ce la faccio", "non ce la faccio più", "me ne vado", "te ne vai", "se ne va", "ce ne andiamo", "se ne vanno", "me ne frego", "chi se ne frega", "ho bisogno di", "hai bisogno di", "ha bisogno di", "abbiamo bisogno di", "avere bisogno di", "vale la pena", "ne vale la pena", "mi rendo conto", "ti rendi conto", "si rende conto", "rendersi conto", "mi sono reso conto", "mi sono resa conto", "che ne so", "che ne sai", "in bocca al lupo", "crepi il lupo", "ci vediamo", "ci vediamo dopo", "ci vediamo domani", "ci sentiamo", "lascia perdere", "lasciamo perdere", "lascia stare", "mi sta bene", "ti sta bene", "non mi sta bene", "ho fame", "ho sete", "ho sonno", "ho freddo", "ho caldo", "ho paura", "hai fame", "hai paura", "fammi sapere", "fammi vedere", "un sacco", "mi piace un sacco", "stai attento", "stai attenta", "state attenti", "fare attenzione", "fai attenzione", "faccio finta", "faccio finta di niente", "fa finta di niente", "fai finta di niente", "far finta di niente", "fare finta di niente", "fa finta", "fare finta", "fai finta", "non c è problema", "non c è di che", "ce n è", "ma dai", "dai su", "purtroppo no", "meno male", "in giro", "prendere in giro", "mi prendi in giro", "stai scherzando", "sto scherzando", "non vedo niente", "mi raccomando", "va beh", "come mai", "fa lo stesso", "non mi importa", "mi dai una mano", "dare una mano", "dammi una mano", "ti voglio bene", "sul serio", "sto per", "stavo per", "sta per"],
    pt: ["que chato", "nem pensar", "fala sério", "tô morto", "estou morto", "tô morrendo de fome", "estou morrendo de fome", "morrendo de fome", "que massa", "que porre", "que mico", "pagar mico", "cara de pau", "dar um rolê", "tô de boa", "de boa$", "pra caramba", "se liga", "que vergonha", "puxa vida", "custa os olhos da cara", "custou os olhos da cara", "custam os olhos da cara", "fica tranquilo", "que mancada", "matar aula", "que sorte", "que azar", "por favor", "de nada", "com certeza", "por isso", "ao mesmo tempo", "de repente", "às vezes", "em vez de", "apesar de", "a partir de", "por exemplo", "de novo", "ou seja", "^isto é$", "tudo bem", "de fato", "na verdade", "pelo menos", "de vez em quando", "cada vez", "mesmo assim", "até logo", "ainda bem", "por acaso", "aos poucos", "tem que", "tenho que", "temos que", "têm que", "acabei de", "acabou de", "o que", "por causa de", "graças a", "em cima de", "embaixo de", "ao lado de", "daqui a pouco", "de jeito nenhum", "mais ou menos", "logo depois", "a gente", "o que é que se passa", "o que se passa", "se passa", "não faz mal", "faz mal", "deixa estar", "deixa pra lá", "deixa para lá", "estou com saudades", "tenho saudades", "com saudades", "saudades de", "sinto saudades", "sinto sua falta", "sinto a tua falta", "tenho de ir", "tenho de ir embora", "tenho que ir embora", "vou me embora", "tenho que ir", "ir embora", "vou embora", "vai embora", "foi embora", "dá para", "dá pra", "tanto faz", "não me importo", "estou com fome", "estou com sede", "estou com sono", "estou com frio", "estou com calor", "estou com medo", "com fome", "com sede", "com sono", "com medo", "tem razão", "tens razão", "tenho razão", "tinha razão", "tinhas razão", "ter razão", "vale a pena", "valeu a pena", "que saco", "não aguento mais", "não aguento", "fica à vontade", "fique à vontade", "à vontade", "deu certo", "dar certo", "vai dar certo", "dê certo", "deu errado", "morrendo de vontade", "estou morrendo de vontade", "não tem nada a ver", "nada a ver", "tem a ver com", "dar uma volta", "pode deixar", "a gente se vê", "me dou bem", "se dão bem", "dar se bem", "dou me bem", "tô nem aí", "estou nem aí", "nem aí", "de saco cheio", "saco cheio", "falando nisso", "por falar nisso", "dar um jeito", "dá um jeito", "tomara que", "cuidado com", "tome cuidado", "toma cuidado", "ter cuidado", "tem cuidado", "de qualquer jeito", "de qualquer forma", "pois é", "se calhar", "fazer falta", "faz falta", "me faz falta", "está tudo bem", "tá bom", "está bem", "estar a fim", "estou a fim de", "a fim de", "não estou a fim", "sei lá", "fazer de conta", "faz de conta", "fazer questão", "faço questão", "agora mesmo", "dar conta", "me dei conta", "dei me conta", "dar se conta", "se deu conta", "levar a sério", "pôr se a", "chega de", "já chega", "que pena", "que legal", "^que nada", "é isso aí"],
    en: ["of course", "at least", "a lot of", "kind of", "sort of", "by the way", "as well as", "as well", "in fact", "at all", "so far", "as soon as", "as long as", "even though", "in order to", "instead of", "right now", "look forward to", "take care", "make sure", "^you know$", "^i mean", "at first", "after all", "in case", "on purpose", "no way", "all right", "at once", "for good", "used to", "going to", "have to", "has to", "had to", "got to", "give me a break", "take it easy", "never mind", "it's up to you", "up to you", "get over it", "what's going on", "what's up", "you'd better", "i'd better", "we'd better", "had better", "no big deal", "my bad", "for real", "no wonder", "hang in there", "break a leg", "piece of cake", "it's not a big deal", "what the hell", "what the heck", "how come", "^so what$", "fair enough", "^good for you", "in a while", "once in a while", "all of a sudden", "as a matter of fact", "at the end of the day", "make sense", "makes sense", "it makes sense", "doesn't make sense", "on the other hand", "out of nowhere", "right away", "sooner or later", "the thing is", "to be honest", "what if", "you never know", "i don't mind", "i don't care", "i can't help it", "can't help but", "can't wait", "i can't wait", "i bet", "no kidding", "you're kidding", "are you kidding", "just kidding", "a bit", "in the meantime", "so far so good", "better late than never", "it's on me", "my treat", "^see you", "see you later", "see you soon", "see you tomorrow", "catch you later", "long time no see", "how's it going", "what's new", "not at all", "no problem", "no worries", "you're welcome", "excuse me", "i'm sorry", "pretty much", "pretty good", "not really", "more or less"],
  };
  const phraseIdx = new Map(); // lang -> Map(first word key -> [[keys…], …] longest first)
  function phraseIndex(lang) {
    const base = String(lang || '').split('-')[0];
    if (!PHRASES[base] && !['ko', 'ru', 'pl', 'tr', 'sv', 'id', 'hi', 'ar', 'vi'].includes(base)) return null;
    if (!phraseIdx.has(base)) {
      const m = new Map();
      const said = { ko: KO_SET, ru: RU_SET, pl: PL_SET, tr: TR_SET, sv: SV_SET, id: ID_SET, hi: HI_SET, ar: AR_SET, vi: VI_SET }[base];
      // (Arabic subtitles often leave the hamza off: أهلا is written اهلا, إلى الى)
      let list = said || PHRASES[base];
      if (base === 'ar') list = list.concat(list.map((x) => x.replace(/[أإآ]/g, 'ا')));
      if (base === 'vi') list = list.flatMap(viTones);
      list = [...new Set(list)];
      for (const p of list) {
        // "~": a common pair (“c'est”) translated only while one of its words is new to you.
        // "^" / "$": only at the start / end of its clause (“De rien.”, not “besoin de rien”;
        // “¡Qué va!”, not “¿Qué va a pasar?”).
        const [, mark, body, last] = /^([~^]*)(.*?)(\$?)$/.exec(p);
        const said1 = said ? tokenize(body, base).filter((t) => t.w).map((t) => t.k).join(' ') : body;
        const ks = ap(said1).split(' ');
        if (mark.includes('~')) ks.gated = true;
        if (mark.includes('^')) ks.first = true;
        if (last) ks.last = true;
        if (ks.length < 2) continue;
        if (!m.has(ks[0])) m.set(ks[0], []);
        m.get(ks[0]).push(ks);
      }
      for (const list of m.values()) list.sort((a, b) => b.length - a.length);
      phraseIdx.set(base, m);
    }
    return phraseIdx.get(base);
  }
  const JOIN = /^[\s'’\-‐]*$/u;
  // Whether no word stands between token i and the clause's edge before it (dir -1) or after it (1).
  const CLAUSE = /[.!?;:,…«»"„“”()–—¿¡]|(?:^|\s)-(?:\s|$)/;
  function clauseEdge(toks, i, dir) {
    for (let k = i + dir; k >= 0 && k < toks.length; k += dir) {
      if (toks[k].w) return false;
      if (CLAUSE.test(toks[k].t)) return true;
    }
    return true;
  }
  // (subtitles write the apostrophe ’ or ': “mach’s gut” is the list's “mach's gut”)
  const ap = (k) => String(k).replace(/[’ʼ]/g, "'");
  // "+inf" at the end of an expression: a verb in the infinitive (with its pronouns), so
  // "vuelven a invitar" is one expression (“they invite again”) and "vuelve a casa" is not.
  const INF = {
    es: /^\p{Ll}*(?:ar|er|ir|ír)(?:me|te|se|lo|la|le|nos|os|los|las|les){0,2}$/u,
    fr: /^\p{Ll}+(?:er|ir|re)$/u,
  };
  const NOT_INF = new Set(['lugar', 'mar', 'hogar', 'mujer', 'ayer', 'placer', 'altar', 'collar', 'bar', 'par', 'azar', 'nivel', 'cáncer', 'líder', 'súper', 'taller', 'bulevar', 'militar', 'popular', 'familiar', 'similar', 'particular', 'regular', 'singular', 'titular', 'auxiliar', 'escolar', 'nuclear', 'dólar', 'césar',
    'contre', 'entre', 'autre', 'notre', 'votre', 'quatre', 'hier', 'cher', 'mer', 'fer', 'hiver', 'premier', 'dernier', 'entier', 'léger', 'super', 'loin', 'leur', 'pire', 'libre', 'propre', 'simple', 'ensemble', 'comme', 'mère', 'père', 'frère', 'terre', 'guerre', 'heure', 'encore', 'peur', 'cœur', 'sœur', 'soir', 'noir', 'espoir', 'désir', 'avenir', 'plaisir', 'loisir', 'empire', 'sourire', 'rire', 'histoire', 'mémoire', 'victoire', 'gloire']);
  const langBase = (l) => String(l || '').split('-')[0];
  // French object pronouns may come between the verb and its infinitive ("je vais vous montrer").
  const INF_PRON = { fr: new Set(['me', 'm', 'te', 't', 'se', 's', 'nous', 'vous', 'le', 'la', 'l', 'les', 'lui', 'leur', 'y', 'en']) };
  /** Expressions in a tokenized line: Map(index of its first token → { end: index of its last
   *  token, key: its text, normalised (the key of its translation) }). */
  function phrases(toks, lang) {
    const uns = UNSPACED_SETS[String(lang || '').split('-')[0]];
    if (uns) return phrasesUnspaced(toks, lang, uns);
    const out = new Map();
    const idx = phraseIndex(lang);
    if (!idx) return out;
    for (let i = 0; i < toks.length; i++) {
      const t = toks[i];
      if (!t.w || !idx.has(ap(t.k))) continue;
      for (const ks of idx.get(ap(t.k))) {
        let j = i;
        let n = 1;
        let ok = true;
        while (n < ks.length) {
          let k = j + 1;
          while (k < toks.length && !toks[k].w && JOIN.test(toks[k].t)) k++;
          // before an infinitive: its object pronouns, up to two
          const pr = ks[n] === '+inf' && INF_PRON[langBase(lang)];
          for (let m = 0; pr && m < 2 && k < toks.length && toks[k].w && pr.has(toks[k].k); m++) {
            let k3 = k + 1;
            while (k3 < toks.length && !toks[k3].w && JOIN.test(toks[k3].t)) k3++;
            if (k3 >= toks.length || !toks[k3].w) break;
            k = k3;
          }
          const inf = ks[n] === '+inf';
          // (an infinitive is written in lower case: "vient de Paris" is not one)
          if (k >= toks.length || !toks[k].w || (inf ? !(INF[langBase(lang)] && INF[langBase(lang)].test(toks[k].k) && !NOT_INF.has(toks[k].k) && toks[k].t[0] === toks[k].t[0].toLowerCase()) : ap(toks[k].k) !== ks[n])) {
            ok = false;
            break;
          }
          j = k;
          n++;
        }
        if (!ok || (ks.first && !clauseEdge(toks, i, -1)) || (ks.last && !clauseEdge(toks, j, 1))) continue;
        // one key across line breaks (apostrophes stay as typed: statuses saved with them keep working)
        const text = toks.slice(i, j + 1).map((x) => x.t).join('').replace(/\s+/g, ' ');
        out.set(i, { start: i, end: j, key: key(text, lang), inf: ks[ks.length - 1] === '+inf' || !!ks.gated });
        i = j;
        break;
      }
    }
    if (String(lang || '').split('-')[0] === 'en') {
      // phrasal verbs beside the list: the longer one wins where they overlap
      const all = [...out.values(), ...phrasalEn(toks, lang)].sort((a, b) => a.start - b.start || b.end - a.end);
      const merged = new Map();
      let upto = -1;
      for (const x of all) {
        if (x.start <= upto) continue;
        // a longer one starting inside this one: keep the longer
        const longer = all.find((y) => y !== x && y.start > x.start && y.start <= x.end && y.end - y.start > x.end - x.start);
        if (longer) continue;
        merged.set(x.start, x);
        upto = x.end;
      }
      return merged;
    }
    return out;
  }

  // Negation in two parts: French "ne … pas" (and plus, jamais, rien, personne, guère). The
  // meaning (“not”, “no longer”, “never”…) is one translation under "ne"; its partner gets none, so
  // "plus" does not read “more” and "pas" not “step”. Spoken French drops "ne": a "pas" that is not
  // a noun (after un, le, ce, mon…) reads “not” itself.
  const NEG = {
    fr: {
      lead: new Set(['ne', 'n']),
      tail: { pas: 'ne pas', plus: 'ne plus', jamais: 'ne jamais', rien: 'ne rien', personne: 'ne personne', guère: 'ne guère' },
      noun: new Set(['un', 'le', 'ce', 'mon', 'ton', 'son', 'mes', 'tes', 'ses', 'nos', 'vos', 'leurs', 'les', 'des', 'du', 'au', 'aux', 'premier', 'premiers', 'petit', 'petits', 'grand', 'grands', 'faux', 'quelques', 'deux', 'trois', 'chaque', 'même', 'derniers', 'dernier', 'cent', 'mille']),
    },
  };
  // German separable verbs: "Hör auf!", "Ruf mich morgen an", "Das kommt darauf an". The particle
  // goes to the end of the clause, and the two words mean something neither does alone (“stop”,
  // “call”, “it depends”): one translation under the verb, none under the particle (as ne … pas).
  const SEP = {
    capNouns: true,
    lead2: new Set(['wie lange', 'wie oft', 'wie viel', 'wie viele', 'wie spät', 'wie weit', 'wie alt', 'wie schnell', 'um wie', 'seit wann', 'bis wann']),
    part: new Set(['an', 'auf', 'aus', 'ab', 'bei', 'ein', 'mit', 'nach', 'vor', 'zu', 'zurück', 'weg', 'los', 'fest', 'her', 'hin', 'heraus', 'herein', 'hinaus', 'herunter', 'hoch', 'um', 'weiter', 'zusammen', 'vorbei', 'fern', 'teil', 'statt', 'kennen', 'wieder', 'fort', 'zurecht', 'entgegen', 'vorher', 'durch']),
    // a first word after which the verb comes second
    lead: new Set(['ich', 'du', 'er', 'sie', 'es', 'wir', 'ihr', 'man', 'das', 'dies', 'was', 'wer', 'wie', 'wo', 'wann', 'warum', 'wieso', 'weshalb', 'wohin', 'woher', 'dann', 'jetzt', 'heute', 'morgen', 'gestern', 'hier', 'da', 'so', 'also', 'nun', 'deshalb', 'trotzdem', 'danach', 'vorher', 'bald', 'gleich', 'sofort', 'immer', 'oft', 'manchmal', 'jeder', 'jemand', 'niemand', 'alle', 'alles', 'nichts', 'dort', 'dafür', 'darum', 'sonst', 'endlich', 'zuerst', 'später', 'erst', 'vielleicht', 'natürlich', 'leider', 'hoffentlich']),
    det: new Set(['der', 'die', 'das', 'den', 'dem', 'des', 'ein', 'eine', 'einen', 'einem', 'einer', 'mein', 'meine', 'dein', 'deine', 'sein', 'seine', 'ihre', 'unser', 'unsere', 'euer', 'eure', 'kein', 'keine', 'diese', 'dieser', 'dieses', 'jede', 'jedes']),
    // after the first word: it was the verb (an order or a question: "Ruf mich an", "Kommst du mit?")
    obj: new Set(['du', 'dich', 'dir', 'mich', 'mir', 'uns', 'euch', 'ihr', 'sie', 'es', 'ihn', 'ihm', 'ihnen', 'er', 'wir', 'sich', 'doch', 'mal', 'bitte', 'schon', 'endlich', 'jetzt', 'sofort', 'gleich', 'nicht', 'auch', 'noch', 'einfach', 'ruhig', 'man', 'auf', 'an', 'in', 'mit', 'zu', 'nach', 'von', 'aus', 'bei', 'für', 'über', 'unter', 'vor', 'um', 'durch', 'gegen', 'ohne', 'das', 'dem', 'den', 'der', 'die', 'ein', 'eine', 'einen', 'einem', 'mein', 'meine', 'dein', 'deine', 'sein', 'seine', 'kein', 'keine', 'diese', 'dieses']),
    // clauses where the verb stays joined ("weil er ankommt")
    sub: new Set(['weil', 'dass', 'wenn', 'ob', 'als', 'obwohl', 'damit', 'bevor', 'nachdem', 'während', 'falls', 'sobald', 'bis', 'seit', 'seitdem', 'sodass', 'indem', 'zu']),
    conj: new Set(['und', 'aber', 'oder', 'denn', 'sondern', 'doch']),
    // words that may follow the particle ("Hör auf damit!")
    after: new Set(['damit', 'dabei', 'davon', 'dazu']),
  };
  // Dutch splits its verbs the same way: "Ik bel je morgen op" (call), "Hou op!" (stop).
  const SEP_NL = {
    capNouns: false,
    verbish: (k) => /t$/.test(k) || ['is', 'heeft', 'kan', 'wil', 'zal', 'mag', 'was', 'had', 'ga', 'doe', 'sta', 'kom', 'ben', 'zijn', 'gaan', 'komen', 'doen', 'staan'].includes(k),
    lead2: new Set(['hoe laat', 'hoe vaak', 'hoe lang', 'hoe ver', 'hoe veel', 'hoeveel keer', 'hoe oud', 'hoe snel', 'sinds wanneer', 'tot wanneer']),
    part: new Set(['op', 'aan', 'uit', 'af', 'in', 'mee', 'terug', 'weg', 'toe', 'door', 'over', 'na', 'om', 'bij', 'langs', 'voor', 'open', 'dicht', 'los', 'kwijt', 'binnen', 'buiten', 'thuis', 'samen', 'tegen', 'vast', 'voorbij', 'neer', 'achter']),
    lead: new Set(['ik', 'jij', 'je', 'hij', 'zij', 'ze', 'het', 'wij', 'we', 'jullie', 'u', 'men', 'dat', 'dit', 'wat', 'wie', 'hoe', 'waar', 'wanneer', 'waarom', 'dan', 'nu', 'vandaag', 'morgen', 'gisteren', 'hier', 'daar', 'zo', 'dus', 'toen', 'straks', 'altijd', 'vaak', 'soms', 'iedereen', 'niemand', 'alles', 'niets', 'eerst', 'later', 'misschien', 'natuurlijk', 'helaas', 'gelukkig', 'er']),
    det: new Set(['de', 'het', 'een', 'mijn', 'jouw', 'je', 'zijn', 'haar', 'ons', 'onze', 'jullie', 'hun', 'deze', 'die', 'dit', 'dat', 'geen', 'elke', 'ieder']),
    obj: new Set(['je', 'jou', 'me', 'mij', 'hem', 'haar', 'ons', 'jullie', 'ze', 'zich', 'het', 'u', 'maar', 'eens', 'even', 'toch', 'nou', 'nu', 'niet', 'ook', 'nog', 'snel', 'gewoon', 'dan', 'de', 'het', 'een', 'mijn', 'jouw', 'zijn', 'deze', 'die', 'dat', 'dit', 'geen', 'op', 'aan', 'in', 'met', 'naar', 'van', 'bij', 'voor', 'om', 'over', 'door', 'uit', 'tegen']),
    sub: new Set(['omdat', 'dat', 'als', 'of', 'wanneer', 'toen', 'hoewel', 'zodat', 'voordat', 'nadat', 'terwijl', 'zodra', 'totdat', 'tot', 'sinds', 'om', 'te']),
    conj: new Set(['en', 'maar', 'of', 'want', 'dus']),
    after: new Set(['mee', 'ermee', 'erop', 'eraan']),
  };
  const lowerFirst = (t) => t[0] === t[0].toLowerCase();
  function separable(toks, S) {
    const out = new Map();
    let clause = [];
    const flush = () => {
      let w = clause;
      clause = [];
      while (w.length && S.conj.has(w[0].k)) w = w.slice(1);
      if (w.length < 2 || S.sub.has(w[0].k)) return;
      let pi = w.length - 1;
      if (S.after.has(w[pi].k) && pi > 1) pi--;
      const p = w[pi];
      if (!S.part.has(p.k) || !lowerFirst(p.t)) return;
      let vi;
      if (pi === 1) vi = 0;
      // a two-word opener: "Hoe laat sta je op?", "Wie oft rufst du an?"
      else if (S.lead2 && S.lead2.has(w[0].k + ' ' + w[1].k) && pi > 2) vi = 2;
      // "het", "dat", "die" start a Dutch sentence as a pronoun ("Het komt morgen aan") or as an
      // article ("Het kind komt morgen aan"); nouns are in lower case there, so a verb is told by
      // its ending (-t) or as one of the short ones
      else if (S.lead.has(w[0].k) && !(S.det.has(w[0].k) && (S.capNouns ? !lowerFirst(w[1].t) : !S.verbish(w[1].k)))) vi = 1;
      else if (S.det.has(w[0].k)) {
        // "Die Kinder kommen morgen an": after the noun (written with a capital)
        let m = 1;
        if (S.capNouns) while (m < pi && lowerFirst(w[m].t)) m++;
        // (Dutch writes nouns in lower case: an adjective before it ends in -e, "de kleine kinderen")
        else if (pi > 3 && /e$/.test(w[1].k)) m = 2;
        vi = m + 1;
      } else if (S.obj.has(w[1].k)) vi = 0;
      else vi = 1; // "Peter kommt morgen an"
      if (vi >= pi) return;
      const v = w[vi];
      if (vi > 0 && !lowerFirst(v.t)) return; // a noun, not a verb
      if (S.obj.has(v.k) || S.det.has(v.k) || S.lead.has(v.k) || S.part.has(v.k)) return;
      // "das kommt darauf an" (it depends): the darauf belongs to it
      const da = w.slice(vi + 1, pi).find((x) => x.k === 'darauf' || x.k === 'drauf');
      const key = v.k + (da ? ' ' + da.k : '') + ' ' + p.k;
      out.set(v.i, { key, partner: p.i, lead: true });
      out.set(p.i, { key, partner: v.i, lead: false });
    };
    for (let i = 0; i < toks.length; i++) {
      const t = toks[i];
      if (t.w) clause.push({ k: t.k, t: t.t, i });
      else if (/[.!?;:,…«»"„“”()–—]/.test(t.t)) flush();
    }
    flush();
    return out;
  }

  /** Map(token index → { key: the negation's text to translate ('ne pas'…), partner: the other
   *  part's index (-1: none), lead: whether the translation goes under this one }). */
  function negations(toks, lang) {
    const sb = String(lang || '').split('-')[0];
    if (sb === 'de') return separable(toks, SEP);
    if (sb === 'nl') return separable(toks, SEP_NL);
    const out = new Map();
    const n = NEG[String(lang || '').split('-')[0]];
    if (!n) return out;
    for (let i = 0; i < toks.length; i++) {
      if (!toks[i].w || !n.lead.has(toks[i].k)) continue;
      let words = 0;
      for (let j = i + 1; j < toks.length && words < 6; j++) {
        const u = toks[j];
        if (!u.w) {
          if (/[.!?;:,…«»"]/.test(u.t)) break; // the clause ends
          continue;
        }
        words++;
        const key = n.tail[u.k];
        if (key && !out.has(j)) {
          out.set(i, { key, partner: j, lead: true });
          out.set(j, { key, partner: i, lead: false });
          break;
        }
      }
      if (out.has(i)) continue;
      // "Personne ne sait", "Rien ne va": the subject before it (“nobody”, “nothing”) leads.
      let p = i - 1;
      while (p >= 0 && !toks[p].w && !/[.!?;:,…]/.test(toks[p].t)) p--;
      if (p >= 0 && toks[p].w && (toks[p].k === 'personne' || toks[p].k === 'rien')) {
        const key = n.tail[toks[p].k];
        out.set(p, { key, partner: i, lead: true });
        out.set(i, { key, partner: p, lead: false });
      }
    }
    for (let j = 0; j < toks.length; j++) {
      if (!toks[j].w || toks[j].k !== 'pas' || out.has(j)) continue;
      let p = j - 1;
      while (p >= 0 && !toks[p].w && !/[.!?;:,…]/.test(toks[p].t)) p--;
      if (p >= 0 && toks[p].w && n.noun.has(toks[p].k)) continue; // un pas, le pas: a step
      out.set(j, { key: 'ne pas', partner: -1, lead: true });
    }
    return out;
  }

  SL.tokenize = tokenize;
  SL.phrases = phrases;
  SL.negations = negations;
  SL.particleGloss = particleGloss;
  SL.words = words;
  SL.wordAt = wordAt;
  SL.sentenceAt = sentenceAt;
  if (typeof module !== 'undefined' && module.exports) module.exports = { tokenize, words, wordAt, sentenceAt };
})(typeof globalThis !== 'undefined' ? globalThis : self);
