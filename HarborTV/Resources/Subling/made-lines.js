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
      this.settle = settle;
      this.cut = -1; // sound up to here is in lines already kept
      this.last = ''; // the last word kept
      this.kept = []; // loose stretches: the words already in lines, and those lines
      this.lines = [];
      this.breaks = []; // moments a line may not cross (a seek, a pause)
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
     * Returns { done: [{ text, start, end }], open: { text, start } | null, moved: lines given before
     * whose start and end are now known exactly }.
     */
    update({ words = [], final = false, heard = 0, loose = false }) {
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
          const a = all[this.place(all, from)];
          const z = all[this.place(all, to) - 1];
          if (a && z && z[2] > a[1]) moved.push(Object.assign(l, { start: a[1], end: z[2] }));
        }
      }
      const done = [];
      for (;;) {
        const n = this.findCut(us, final, heard);
        if (n < 0) break;
        const line = us.slice(0, n + 1);
        us = us.slice(n + 1);
        const text = this.text(line);
        const end = line[n];
        const from = this.kept.length;
        this.cut = end[2];
        this.last = norm(end[0]);
        if (loose) this.kept = all.slice(0, end[3]).map((u) => norm(u[0]));
        if (text && SPOKEN.test(text)) {
          const l = { text, start: line[0][1], end: Math.max(line[0][1] + 0.3, end[2]) };
          done.push(l);
          if (loose && !final) this.lines.push({ l, from, to: end[3] });
        }
      }
      if (final) {
        if (loose) {
          this.kept = [];
          this.lines = [];
        }
        if (words.length) this.cut = Math.max(this.cut, words[words.length - 1][2]);
      }
      const text = this.text(us);
      return { done, moved, open: text && SPOKEN.test(text) ? { text, start: us[0][1] } : null };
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
        .replace(/^[\s,.;:،、。]+/u, '')
        .trim();
    }

    /** The index of the unit that ends the first line, or -1 while there is no settled line. */
    findCut(us, final, heard) {
      const n = us.length;
      if (!n) return -1;
      const settled = (i) => final || (heard - us[i][2] >= this.settle && (i + 1 < n || heard - us[i][2] >= this.settle + 0.8));
      const all = us.map((u) => u[0]).join('');
      const max = this.max(all);
      const min = max / 6;
      let len = 0;
      let comma = -1;
      let pause = -1;
      let widest = 0.12;
      for (let i = 0; i < n; i++) {
        len += us[i][0].length;
        const next = us[i + 1];
        const gap = next ? next[1] - us[i][2] : heard - us[i][2];
        const crossing = next && this.breaks.some((b) => b > us[i][1] && b <= next[1] + 0.01);
        if (len > max && i > 0) {
          // Too long for a line: at its last comma, else its longest pause, else before this word.
          const at = comma >= 0 ? comma : pause >= 0 ? pause : i - 1;
          return settled(at) ? at : -1;
        }
        if (crossing || gap >= 0.9 || (SENTENCE.test(us[i][0]) && (len >= min || gap >= 0.35))) return settled(i) ? i : -1;
        if (len >= max * 0.4) {
          if (COMMA.test(us[i][0])) comma = i;
          if (next && gap > widest) {
            widest = gap;
            pause = i;
          }
        }
      }
      return final ? n - 1 : -1;
    }
  }

  SL.MadeLines = MadeLines;
})(typeof globalThis !== 'undefined' ? globalThis : self);
