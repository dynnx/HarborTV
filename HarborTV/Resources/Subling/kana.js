/* Subling — romaji → hiragana (for furigana built from Google's romanization or a dictionary reading). */
(function (g) {
  const SL = (g.SL = g.SL || {});
  const T = {
    a: 'あ', i: 'い', u: 'う', e: 'え', o: 'お',
    ka: 'か', ki: 'き', ku: 'く', ke: 'け', ko: 'こ', kya: 'きゃ', kyu: 'きゅ', kyo: 'きょ',
    ga: 'が', gi: 'ぎ', gu: 'ぐ', ge: 'げ', go: 'ご', gya: 'ぎゃ', gyu: 'ぎゅ', gyo: 'ぎょ',
    sa: 'さ', shi: 'し', si: 'し', su: 'す', se: 'せ', so: 'そ', sha: 'しゃ', shu: 'しゅ', sho: 'しょ', she: 'しぇ',
    za: 'ざ', ji: 'じ', zi: 'じ', zu: 'ず', ze: 'ぜ', zo: 'ぞ', ja: 'じゃ', ju: 'じゅ', jo: 'じょ', je: 'じぇ',
    ta: 'た', chi: 'ち', ti: 'ち', tsu: 'つ', tu: 'つ', te: 'て', to: 'と', cha: 'ちゃ', chu: 'ちゅ', cho: 'ちょ', che: 'ちぇ',
    da: 'だ', di: 'ぢ', du: 'づ', de: 'で', do: 'ど',
    na: 'な', ni: 'に', nu: 'ぬ', ne: 'ね', no: 'の', nya: 'にゃ', nyu: 'にゅ', nyo: 'にょ',
    ha: 'は', hi: 'ひ', fu: 'ふ', hu: 'ふ', he: 'へ', ho: 'ほ', hya: 'ひゃ', hyu: 'ひゅ', hyo: 'ひょ', fa: 'ふぁ', fi: 'ふぃ', fe: 'ふぇ', fo: 'ふぉ',
    ba: 'ば', bi: 'び', bu: 'ぶ', be: 'べ', bo: 'ぼ', bya: 'びゃ', byu: 'びゅ', byo: 'びょ',
    pa: 'ぱ', pi: 'ぴ', pu: 'ぷ', pe: 'ぺ', po: 'ぽ', pya: 'ぴゃ', pyu: 'ぴゅ', pyo: 'ぴょ',
    ma: 'ま', mi: 'み', mu: 'む', me: 'め', mo: 'も', mya: 'みゃ', myu: 'みゅ', myo: 'みょ',
    ya: 'や', yu: 'ゆ', yo: 'よ',
    ra: 'ら', ri: 'り', ru: 'る', re: 'れ', ro: 'ろ', rya: 'りゃ', ryu: 'りゅ', ryo: 'りょ',
    wa: 'わ', wo: 'を', we: 'うぇ', wi: 'うぃ', n: 'ん', va: 'ゔぁ', vi: 'ゔぃ', vu: 'ゔ', ve: 'ゔぇ', vo: 'ゔぉ',
  };
  const MACRON = { 'ā': 'aa', 'ī': 'ii', 'ū': 'uu', 'ē': 'ee', 'ō': 'ou', 'â': 'aa', 'î': 'ii', 'û': 'uu', 'ê': 'ee', 'ô': 'ou' };

  // ō is usually おう (Tōkyō, Gakkō), but おお in words led by these kanji (Ōkī 大きい, Tōru 通る,
  // Kōri 氷). With the word at hand, the leading syllable is read with おお.
  const OO_HEAD = { 大: 'ō', 多: 'ō', 覆: 'ō', 仰: 'ō', 狼: 'ō', 遠: 'tō', 通: 'tō', 十: 'tō', 氷: 'kō', 凍: 'kō', 郡: 'kō', 頬: 'hō', 滞: 'todokō', 催: 'moyō' };

  /** Romaji (Google's romanization) → hiragana. A reading that is already kana (from a
   *  dictionary, when Google is unavailable) comes back as hiragana unchanged. `word`, when
   *  given, settles ō = おお / おう for the word's first kanji. */
  function toHiragana(romaji, word) {
    let raw = String(romaji || '').trim();
    const head = word ? OO_HEAD[String(word).charAt(0)] : '';
    if (head && raw.toLowerCase().startsWith(head)) raw = head.slice(0, -1) + 'oo' + raw.slice(head.length);
    if (/[\u3041-\u30ff]/.test(raw) && !/[a-z]/i.test(raw)) {
      const kana = raw.replace(/[^\u3041-\u30ff]/g, '').replace(/[\u30a1-\u30f6]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 0x60));
      return kana || null;
    }
    let s = raw
      .toLowerCase()
      .replace(/[āīūēōâîûêô]/g, (c) => MACRON[c])
      .replace(/[^a-z']/g, '');
    let out = '';
    let i = 0;
    while (i < s.length) {
      const c = s[i];
      if (c === "'") {
        i++;
        continue;
      }
      // doubled consonant -> small tsu
      if (i + 1 < s.length && c === s[i + 1] && !/[aiueon]/.test(c)) {
        out += 'っ';
        i++;
        continue;
      }
      if (c === 't' && s[i + 1] === 'c' && s[i + 2] === 'h') {
        out += 'っ';
        i++;
        continue;
      }
      // n before consonant/end/apostrophe
      if (c === 'n' && (i + 1 >= s.length || s[i + 1] === "'" || !/[aiueoy]/.test(s[i + 1]))) {
        out += 'ん';
        i++;
        continue;
      }
      let hit = false;
      for (const len of [3, 2, 1]) {
        const part = s.slice(i, i + len);
        if (T[part] && !(len === 1 && part === 'n')) {
          out += T[part];
          i += len;
          hit = true;
          break;
        }
      }
      if (!hit) return null; // not romaji we understand
    }
    return out;
  }

  const KANJI = /[㐀-鿿豈-﫿々]/;
  const isKana = (ch) => /[぀-ヿ]/.test(ch);
  const kataToHira = (s) => s.replace(/[ァ-ヶ]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 0x60));

  const reEsc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  /** Split a word into [{t, r}] ruby parts, keeping kana outside the ruby: before, after and
   *  between its kanji (取り消す + とりけす → 取[と] り 消[け] す). */
  function rubyParts(word, reading) {
    if (!reading || !KANJI.test(word)) return [{ t: word, r: '' }];
    const runs = word.match(/[㐀-鿿豈-﫿々]+|[^㐀-鿿豈-﫿々]+/g);
    if (runs.length > 2) {
      const re = new RegExp('^' + runs.map((x) => (KANJI.test(x) ? '(.+?)' : '(' + reEsc(kataToHira(x)) + ')')).join('') + '$');
      const m = re.exec(kataToHira(reading));
      if (m) return runs.map((x, i) => ({ t: x, r: KANJI.test(x) ? m[i + 1] : '' }));
    }
    const w = [...word];
    const r = [...reading];
    let pre = '';
    while (w.length && r.length && isKana(w[0]) && kataToHira(w[0]) === kataToHira(r[0])) {
      pre += w.shift();
      r.shift();
    }
    let post = '';
    while (w.length && r.length && isKana(w[w.length - 1]) && kataToHira(w[w.length - 1]) === kataToHira(r[r.length - 1])) {
      post = w.pop() + post;
      r.pop();
    }
    const parts = [];
    if (pre) parts.push({ t: pre, r: '' });
    parts.push({ t: w.join(''), r: r.join('') });
    if (post) parts.push({ t: post, r: '' });
    return parts;
  }

  SL.kana = { toHiragana, rubyParts, hasKanji: (s) => KANJI.test(s) };
  if (typeof module !== 'undefined' && module.exports) module.exports = SL.kana;
})(typeof globalThis !== 'undefined' ? globalThis : self);
