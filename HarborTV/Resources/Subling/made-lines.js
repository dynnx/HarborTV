/* Subling — cuts recognized speech into subtitle lines (docs/MADE-SUBTITLES.md). Speech recognition
 * sends the same stretch again and again while it is still making up its mind; a line is kept only
 * once it has settled, so it can be translated, marked and put on a card without changing again.
 * Pure: times are seconds of sound, whatever clock the caller uses.
 */
(function (g) {
  const SL = (g.SL = g.SL || {});

  const SENTENCE = /[.!?…。！？｡؟۔।]["'”’»)\]」』]*\s*$/u;
  const COMMA = /[,;:،、，；：]["'”’»)\]]*\s*$/u;
  const DENSE = /[぀-ヿ㐀-鿿가-힯฀-๿]/u; // written without spaces, or wide
  const NOSPACE = /^(ja|zh|yue|th|lo|km|my)/;

  const SPOKEN = /[\p{L}\p{N}]/u;
  const norm = (s) => s.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '');
  /** One word as a dictionary has it: “J’essaye,” → “j'essaye”. */
  const norm1 = (s) =>
    s
      .toLowerCase()
      .replace(/’/g, "'")
      .replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, '');

  /** “vente vente vente vente…” (a recognizer stuck on a shout): three are enough. A unit is
   *  [text, start, end, n]: n, where in the stretch it ends. */
  function unrepeat(units) {
    const out = [];
    let run = 0;
    for (const u of units) {
      const k = norm(u[0]);
      const p = out[out.length - 1];
      run = k && p && k === norm(p[0]) ? run + 1 : 0;
      if (run >= 3) out[out.length - 1] = [p[0], p[1], u[2], u[3]];
      else out.push(u);
    }
    return out;
  }

  // Words a line shouldn't end on: what they belong to comes after them.
  const list = (s) => new Set(s.split(' '));
  const WEAK = {
    fr: list('le la les l un une des du de d au aux à en dans sur sous par pour avec sans chez vers entre et ou mais donc car ni que qu qui quand si comme je j tu il elle on nous vous ils elles me m te t se s ne n ce cet cette ces mon ma mes ton ta tes son sa ses notre nos votre vos leur leurs y est es suis sont ai as a ont était c très trop plus moins tout tous toute toutes lui parce puis quel quelle est-ce'),
    es: list('el la los las lo un una unos unas de del al a en con por para sin sobre entre hasta desde y e o u ni pero que si cuando como porque yo tú él se me te nos le les mi mis tu tus su sus es son está están ha han he muy más tan no ser este esta ese esa cada qué'),
    en: list('the a an of to in on at for with from by about into and or but so that if when because as i you he she we they it my your his her our their is are was were be am has have had will would can could do does did not very this these those there than i\'m you\'re it\'s gonna wanna'),
    it: list('il lo la i gli le l un uno una di del della dei delle d a al alla in nel nella con per da dal su tra fra e ed o ma che se quando come perché io tu lui lei noi voi loro mi ti si ci vi ne non è sono ho hai ha hanno era mio mia tuo suo molto più questo questa'),
    pt: list('o a os as um uma de do da dos das em no na nos nas com por para pra sem e ou mas que se quando como porque eu tu você ele ela nós eles me te lhe não é são está tem foi meu minha seu sua muito mais esse essa este esta'),
    de: list('der die das den dem des ein eine einen einem einer in im an am auf aus bei mit nach von vom zu zum zur für über unter und oder aber dass ob wenn weil als wie ich du er sie es wir ihr mich dich sich nicht ist sind war hat habe haben bin mein dein sein sehr so noch'),
    nl: list('de het een van in op aan met voor naar bij uit en of maar dat als omdat ik je jij hij zij we wij ze niet is zijn was heb heeft mijn jouw zo heel te'),
    zh: list('的 地 得 在 把 被 将 是 和 跟 与 與 或 但 但是 而 而且 因为 因為 所以 如果 我 你 他 她 它 我们 我們 你们 你們 他们 他們 这 這 那 这个 這個 那个 那個 哪 不 没 沒 很 太 就 也 都 还 還 又 再 要 会 會 能 可以 想 给 給 从 從 对 對 向 往 让 讓 叫 用 跟着 一 两 兩 几 幾 每 个 個 有 没有 沒有 最 更 比 去 来 來'),
  };
  // Words a line may well start on.
  const STARTS = {
    fr: list('et mais ou donc alors parce que qui quand si comme puis après sinon enfin bah du pour avec dans genre voilà où'),
    es: list('y pero o que porque cuando si como entonces pues para con en aunque donde'),
    en: list('and but or so because that when if which who then for with like where while'),
    it: list('e ma o che perché quando se come allora quindi per con dove'),
    pt: list('e mas ou que porque quando se como então para com onde'),
    de: list('und aber oder dass weil wenn ob als dann also für mit wo'),
    nl: list('en maar of dat omdat als dan dus voor met waar'),
    zh: list('但 但是 不过 不過 所以 因为 因為 如果 然后 然後 而且 那 就 我 你 他 她 这 這 还有 還有'),
  };
  // “…que j’étais mort En fait…”: a capital on one of these, or on the words above, is a new sentence.
  const CALLS = list('ah oh eh euh hein bah ben non oui ouais ok bon attends allez voilà il elle ils elles on là là-bas tiens hop sí bueno vale mira claro yeah yes no well okay now what sì sim não ja nein also here there c d j qu');
  const langKey = (l) => (/^(zh|yue)/.test(l) ? 'zh' : String(l || '').split('-')[0]);

  /** Pieces as the engine gave them → whole units: a piece that continues a word joins it. */
  function joinPieces(words, spaced) {
    const out = [];
    for (const [t, s, e] of words) {
      if (!t) continue;
      const prev = out[out.length - 1];
      // A space (or closing punctuation) on its own belongs to the word before it.
      if (prev && (/^[\s\p{P}]+$/u.test(t) ? !/^\s*[¿¡"“«([{]/u.test(t) : spaced && !/^\s/.test(t) && !/\s$/.test(prev[0]) && /[\p{L}\p{N}'’-]$/u.test(prev[0]) && /^[\p{L}\p{N}'’-]/u.test(t))) {
        prev[0] += t;
        prev[2] = Math.max(prev[2], e);
      } else out.push([t, s, Math.max(s, e)]);
    }
    // An opening mark on its own goes with the word after it.
    for (let i = out.length - 2; i >= 0; i--) {
      if (/^\s*[¿¡"“«([{]+$/u.test(out[i][0])) {
        out[i + 1] = [out[i][0] + out[i + 1][0], out[i][1], out[i + 1][2]];
        out.splice(i, 1);
      }
    }
    return out;
  }

  class MadeLines {
    /** lang: the language heard. settle: how long after a line's end it can be trusted (seconds). */
    constructor({ lang = '', settle = 1 } = {}) {
      this.spaced = !NOSPACE.test(lang);
      this.key = langKey(lang);
      this.weak = WEAK[this.key] || null;
      this.starts = STARTS[this.key] || null;
      this.settle = settle;
      this.cut = -1; // sound up to here is in lines already kept
      this.last = ''; // the last word kept
      this.kept = []; // loose stretches: the words already in lines, and those lines
      this.lines = [];
      this.breaks = []; // moments a line may not cross (a seek, a pause)
      this.carry = []; // the end of the last stretch, waiting for the words it belongs with
      this.sid = 1; // lines cut from one sentence share it
      try {
        this.seg = this.spaced ? null : new Intl.Segmenter(lang, { granularity: 'word' });
      } catch {
        this.seg = null;
      }
    }

    max(text) {
      return DENSE.test(text) ? 26 : 72;
    }

    /** A line can't go across this moment (the video was moved or paused there). */
    breakAt(t) {
      this.breaks.push(t);
      if (this.breaks.length > 50) this.breaks.shift();
    }

    /**
     * What the engine heard so far of its current stretch: words [[text, start, end], …] (each
     * update replaces the one before), final when it won't change any more, heard = how far the
     * sound has been listened to. loose: until it is final, the times are only when each word was
     * first heard, so what is already kept is told by its place in the stretch, not by its time.
     * Returns { done: [{ text, start, end, sid }], open: { text, start, sid } | null, moved: lines
     * given before whose start and end are now known exactly (`now`: their words as finally heard) }.
     */
    update({ words = [], final = false, heard = 0, loose = false }) {
      const done = [];
      const all = joinPieces(words, this.spaced).map((u, i) => [u[0], u[1], u[2], i + 1]);
      let us;
      if (loose) us = all.slice(this.place(all, this.kept.length));
      else {
        us = all.filter((u) => (u[1] + u[2]) / 2 > this.cut + 0.01);
        // The last kept word heard again a little later than before: not a new word.
        if (us.length && this.last && norm(us[0][0]) === this.last && us[0][1] < this.cut + 0.15) us.shift();
      }
      us = unrepeat(us);
      const moved = [];
      if (loose && final) {
        for (const { l, from, to } of this.lines) {
          const i = this.place(all, from);
          const j = this.place(all, to) - 1;
          const a = all[i];
          const z = all[j];
          if (a && z && z[2] > a[1]) moved.push(Object.assign(l, { start: a[1], end: z[2], now: this.text(all.slice(i, j + 1)) }));
        }
      }
      // The end of the last stretch goes before these words, unless they come much later.
      if (this.carry.length) {
        const end = this.carry[this.carry.length - 1][2];
        const next = us[0];
        if (next ? !this.joins(next) : heard - end > 3.5) done.push(...this.flush());
        else {
          if (next && this.spaced && !/^\s/.test(next[0])) us[0] = [' ' + next[0], ...next.slice(1)];
          us = this.carry.concat(us);
        }
      }
      for (;;) {
        const n = this.findCut(us, final, heard, loose && !final);
        if (n < 0) break;
        const rest = us.slice(n + 1);
        if (final && !rest.length && this.hangs(us)) break;
        const old = us.slice(0, n + 1).filter((u) => !u[3]).length; // words of the stretch before
        const l = this.line(us.slice(0, n + 1), rest[0]);
        us = rest;
        const from = this.kept.length;
        const end = l && l.last;
        if (end && end[3]) {
          this.cut = end[2];
          this.last = norm(end[0]);
          if (loose) this.kept = all.slice(0, end[3]).map((u) => norm(u[0]));
        }
        if (!l.text) continue;
        done.push(l);
        if (loose && !final && end[3] && !old) this.lines.push({ l, from, to: end[3] });
      }
      this.carry = final ? us.map((u) => [u[0], u[1], u[2], 0]) : us.filter((u) => !u[3]);
      if (final) {
        if (loose) {
          this.kept = [];
          this.lines = [];
        }
        if (words.length) this.cut = Math.max(this.cut, words[words.length - 1][2]);
        done.push(...this.tick(heard));
        us = this.carry;
      }
      const text = this.text(us);
      return { done, moved, open: text && SPOKEN.test(text) ? { text, start: us[0][1], sid: this.sid } : null };
    }

    /** Do the waiting words go on with this one? A capital starts another sentence. */
    joins(next) {
      const i = this.carry.length - 1;
      const end = this.carry[i][2];
      if (this.crossed(end, next[1])) return false;
      if (this.isWeak(this.carry, i)) return next[1] - end <= 3;
      return next[1] - end <= 2 && !/^\s*\p{Lu}/u.test(next[0]);
    }

    /** A capital that isn't a name's: the engine heard a new sentence, and left out the full stop. */
    anew(next) {
      if (!next || !this.weak || /^(de|en)/.test(this.key) || !/^\s*\p{Lu}/u.test(next[0])) return false;
      const w = norm1(next[0]);
      const a = w.split("'")[0];
      return this.weak.has(w) || this.starts.has(w) || CALLS.has(w) || (a !== w && (this.weak.has(a) || CALLS.has(a)));
    }

    /** Units → a finished line; `next`: the unit after it, for where the sentence ends. */
    line(us, next) {
      const end = us[us.length - 1];
      const text = this.text(us);
      const l = { text: SPOKEN.test(text) ? text : '', start: us[0][1], end: Math.max(us[0][1] + 0.3, end[2]), sid: this.sid };
      Object.defineProperty(l, 'last', { value: end }); // for update(), not part of the line
      if (l.text && (!next || SENTENCE.test(end[0]) || this.anew(next) || next[1] - end[2] >= 1.5 || this.crossed(end[1], next[1]))) this.sid++;
      return l;
    }

    /** The words still waiting become a line of their own: nothing came to join them. */
    flush() {
      const us = this.carry;
      this.carry = [];
      if (!us.length) return [];
      const l = this.line(us);
      return l.text ? [l] : [];
    }

    /** Now and then while nothing new is heard: [line] when the waiting words have waited enough. */
    tick(heard) {
      const z = this.carry[this.carry.length - 1];
      return z && heard - z[2] > 3.5 ? this.flush() : [];
    }

    crossed(a, b) {
      return this.breaks.some((x) => x > a && x <= b + 0.01);
    }

    /** Is this the beginning of something (“C’est”, “et que je”), not a line yet? */
    hangs(us) {
      const z = us[us.length - 1];
      if (SENTENCE.test(z[0])) return false;
      const len = us.reduce((n, u) => n + u[0].length, 0);
      const max = this.max(us.map((u) => u[0]).join(''));
      if (len > max * 0.7) return false;
      return (this.spaced ? us.length <= 2 : len <= 3) || this.isWeak(us, us.length - 1);
    }

    /** Does the line up to unit i end on a word that belongs to the next one? */
    isWeak(us, i) {
      const t = us[i][0];
      if (/[’']\s*$/.test(t)) return true;
      if (!this.weak || /\p{P}\s*$/u.test(t)) return false;
      if (this.spaced) return this.weak.has(norm1(t));
      // Without spaces: the last one or two characters.
      const two = (i ? us[i - 1][0] : '') + t;
      return this.weak.has(t.trim()) || this.weak.has(two.trim());
    }

    /** Units a cut may not go after, in a language without spaces: inside a word. */
    inside(us) {
      const out = new Set();
      if (!this.seg) return out;
      const ends = new Set();
      let at = 0;
      for (const s of this.seg.segment(us.map((u) => u[0]).join(''))) ends.add((at += s.segment.length));
      at = 0;
      us.forEach((u, i) => !ends.has((at += u[0].length)) && out.add(i));
      return out;
    }

    /** Where in `all` the first n kept words end: the engine may have joined or split some since. */
    place(all, n) {
      if (!n) return 0;
      let best = Math.min(n, all.length);
      let top = 0;
      for (let d = 0; d <= 12; d++) {
        const at = n + (d % 2 ? -(d + 1) / 2 : d / 2);
        if (at < 1 || at > all.length) continue;
        let score = 0;
        for (let j = 1; j <= 4 && at - j >= 0 && n - j >= 0; j++) if (norm(all[at - j][0]) === this.kept[n - j]) score += j === 1 ? 2 : 1;
        if (score > top) {
          top = score;
          best = at;
        }
      }
      return best;
    }

    text(us) {
      return us
        .map((u) => u[0])
        .join('')
        .replace(/\s+/g, ' ')
        .replace(/^[\s,.;:،、。，]+/u, '')
        .replace(/\s+([，。！？、])/gu, '$1')
        .trim();
    }

    /** The index of the unit that ends the first line, or -1 while there is no settled line.
     *  rough: the times are only about right (a draft's). */
    findCut(us, final, heard, rough) {
      const n = us.length;
      if (!n) return -1;
      const settled = (i) => final || (heard - us[i][2] >= this.settle && (i + 1 < n || heard - us[i][2] >= this.settle + 0.8));
      const max = this.max(us.map((u) => u[0]).join(''));
      const min = max / 6;
      let len = 0;
      let inside = null;
      for (let i = 0; i < n; i++) {
        len += us[i][0].length;
        const next = us[i + 1];
        const gap = next ? next[1] - us[i][2] : heard - us[i][2];
        if (len > max && i > 0) {
          // A sentence that ends just a little later stays whole.
          let more = len;
          for (let j = i; j < n && more <= max * 1.15; j++, more += us[j] ? us[j][0].length : 0) if (SENTENCE.test(us[j][0]) || (final && j === n - 1)) return settled(j) ? j : -1;
          const at = this.best(us, i, max, rough);
          return settled(at) ? at : -1;
        }
        if (next && this.crossed(us[i][1], next[1])) return settled(i) ? i : -1;
        if ((SENTENCE.test(us[i][0]) || this.anew(next)) && (len >= min || gap >= (rough ? 2 : 1.5))) return settled(i) ? i : -1;
        // A pause: a few words alone wait for what follows, unless it is a long one.
        if (gap >= (rough ? 1.6 : 0.9)) {
          const alone = len < min || this.isWeak(us, i);
          if (next ? !(inside = inside || this.inside(us)).has(i) && (!alone || gap >= 3) : !alone) return settled(i) ? i : -1;
        }
      }
      return final ? n - 1 : -1;
    }

    /** The best place to cut a line that has grown too long with unit i: after a comma, at a pause,
     *  before “et” or “que”; not after “le” or “de”, nor inside a word. */
    best(us, i, max, rough) {
      const inside = this.inside(us);
      const total = us.reduce((n, u) => n + u[0].length, 0);
      let at = i - 1;
      let top = -Infinity;
      let len = 0;
      for (let j = 0; j < i; j++) {
        len += us[j][0].length;
        if (len < max * 0.35 && j < i - 1) continue;
        const next = us[j + 1];
        const gap = Math.max(0, Math.min(1.2, next[1] - us[j][2]));
        let score = (len / max) * 1.2 + gap * (rough ? 1 : 2.5);
        if (SENTENCE.test(us[j][0]) || this.anew(next)) score += 3;
        else if (COMMA.test(us[j][0])) score += 2;
        else if (this.starts && this.starts.has(norm1(next[0]))) score += 0.7;
        if (this.isWeak(us, j)) score -= 2.5;
        if (inside.has(j)) score -= 5;
        if (total - len < max / 6) score -= 1; // a word or two left over
        if (score >= top) {
          top = score;
          at = j;
        }
      }
      return at;
    }
  }

  /**
   * The line being said, as it is shown: the recognizer sends it again about every second with more
   * words, and changes its mind now and then. A word on screen stays as it is until the change has
   * come twice; its capital or comma alone is never a reason. The last word is often only half heard
   * (“gran” → “grands-parents”): one that `isWord` doesn't know waits for the next update.
   */
  class MadeDraft {
    constructor({ lang = '', isWord = null } = {}) {
      this.spaced = !NOSPACE.test(lang);
      this.isWord = isWord;
      this.seen = new Set(); // words heard whole on this stream
      this.reset();
    }
    /** The line was finished: what is left of the stretch is another line. */
    reset() {
      this.shown = [];
      this.other = ''; // the change waiting to be seen a second time
      this.held = null;
    }
    split(text) {
      return text.match(this.spaced ? /\s*\S+/gu : /\s*[\p{Script=Latin}\p{N}]+|\s*[^\s]/gu) || [];
    }
    /** The text to show for `text`, the line as heard now; null text: the same again (a word waited
     *  long enough). `wait`: milliseconds after which to ask again, or 0. */
    next(text) {
      if (text == null) {
        if (this.held) this.shown.push(this.held);
        this.held = null;
        this.wait = 0;
        return this.out();
      }
      const to = this.split(text);
      const k = to.map(norm);
      k.slice(0, -1).forEach((w) => w && this.seen.add(w));
      if (this.seen.size > 4000) this.seen.clear();
      let from = this.match(to, k);
      if (from < 0) {
        this.shown = []; // it really is different
        from = 0;
      }
      this.held = null;
      this.wait = 0;
      const last = this.shown.length - 1;
      // A comma that came with the next words: nothing after it moves.
      if (last >= 0 && from > 0 && from < to.length && norm(this.shown[last]) === k[from - 1]) this.shown[last] = /^\s/.test(this.shown[last]) ? to[from - 1].replace(/^\s*/, ' ') : to[from - 1];
      for (let i = from; i < to.length; i++) {
        if (i === to.length - 1 && i > 0 && this.half(to[i], k[i])) {
          this.held = to[i];
          this.wait = 1300;
        } else this.shown.push(to[i]);
      }
      return this.out();
    }
    /** How many of the words heard now are on screen already; -1: show the line anew. */
    match(to, k) {
      const old = this.shown.map(norm);
      let p = 0;
      while (p < old.length && p < k.length && old[p] === k[p]) p++;
      if (p === old.length) {
        this.other = '';
        return p;
      }
      // The last word grew or lost its ending: it is written over.
      if (p === old.length - 1) {
        if (p < k.length) this.shown.pop();
        else return k.length; // not heard this time: it stays a moment
        this.other = '';
        return p;
      }
      const now = k.slice(p, p + 3).join(' ');
      if (this.other && this.other === now) return (this.other = ''), -1;
      this.other = now;
      // Seen once: keep what is on screen, and go on after the last word both have.
      for (let i = old.length - 1; i >= Math.max(p, old.length - 3); i--) {
        const at = k.lastIndexOf(old[i]);
        if (at >= p && Math.abs(at - i) <= 3 && i === old.length - 1) return at + 1;
      }
      return Math.min(k.length, old.length);
    }
    half(word, k) {
      if (!this.spaced || !k || /[.!?…,;:]\s*$/u.test(word)) return false;
      if (/[’'-]$/.test(word)) return true;
      if (this.seen.has(k)) return false;
      return !(this.isWord && this.isWord(norm1(word)));
    }
    out() {
      return this.shown.join('').replace(/\s+/g, ' ').trim();
    }
  }

  /** An everyday word of the language (“le”, “que”), not one worth telling anyone about. */
  SL.madeCommon = (w, lang) => {
    const k = langKey(lang);
    const x = norm1(String(w || ''));
    return !!(WEAK[k] && (WEAK[k].has(x) || STARTS[k].has(x))) || CALLS.has(x);
  };

  /**
   * A finished stretch heard again by a better engine: its words given to the lines they belong to.
   * lines: [{ text, start, end }], words: [[text, start, end], …] on the same clock. The times of two
   * engines differ a little, so a line ends where its last word and the next line's first word are
   * found again, near that moment. Returns one text a line ('' when nothing was heard for it).
   */
  SL.madeShare = (lines, words, lang) => {
    const spaced = !NOSPACE.test(lang || '');
    // Some engines send the words without the spaces between them.
    const bare = spaced && words.length > 1 && !words.some(([t]) => /^\s|\s$/.test(t));
    const us = joinPieces(bare ? words.map(([t, a, b]) => [' ' + t, a, b]) : words, spaced);
    const n = us.length;
    const split = (t) => (t.match(spaced ? /\S+/gu : /[\p{Script=Latin}\p{N}]+|\S/gu) || []).map(norm).filter(Boolean);
    const cuts = [0];
    for (let i = 0; i + 1 < lines.length; i++) {
      const a = split(lines[i].text);
      const b = split(lines[i + 1].text);
      const at = (lines[i].end + lines[i + 1].start) / 2;
      let best = cuts[i];
      let low = Infinity;
      for (let p = cuts[i]; p <= n; p++) {
        const t = p === 0 ? (n ? us[0][1] : 0) : p === n ? us[n - 1][2] : (us[p - 1][2] + us[p][1]) / 2;
        let cost = Math.abs(t - at);
        if (p > 0 && norm(us[p - 1][0]) === a[a.length - 1]) cost -= 1.2;
        if (p > 1 && norm(us[p - 2][0]) === a[a.length - 2]) cost -= 0.5;
        if (p < n && norm(us[p][0]) === b[0]) cost -= 1.2;
        if (p + 1 < n && norm(us[p + 1][0]) === b[1]) cost -= 0.5;
        if (p > 0 && SENTENCE.test(us[p - 1][0])) cost -= 0.4;
        if (cost < low) {
          low = cost;
          best = p;
        }
      }
      cuts.push(best);
    }
    cuts.push(n);
    return lines.map((l, i) => MadeLines.prototype.text(us.slice(cuts[i], cuts[i + 1])));
  };
  /** The same words, whatever the capitals and commas? */
  SL.madeSame = (a, b) => norm(a) === norm(b);
  SL.madeNorm = (s) => norm(s);

  SL.MadeLines = MadeLines;
  SL.MadeDraft = MadeDraft;
})(typeof globalThis !== 'undefined' ? globalThis : self);
