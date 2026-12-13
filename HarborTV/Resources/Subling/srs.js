/* Subling — spaced repetition for Subling's own cards (docs/CARDS.md).
 * FSRS-5 (the scheduler Anki uses today) with its published default weights: each card has a
 * stability (days until recall falls to 90 %) and a difficulty (1–10); a review comes back when
 * you are about to forget it. Time is counted in whole study days, as Anki does; answers on the
 * same day use FSRS's short-term formula. Short learning steps first (1 min, 10 min), Again sends
 * a review card to a 10-minute relearning step. Cards made before FSRS start from their interval
 * and ease.
 *
 * srs = { state: 'new'|'learning'|'review'|'relearning', due (ms), ivl (days), ease, step, reps, lapses, last (ms),
 *         stab (days), diff (1–10) }   ease is kept in step with diff for older copies and sorting
 * SL.srs.next(srs, grade, now) → new srs (grade 1 Again, 2 Hard, 3 Good, 4 Easy)
 * SL.srs.next/preview take { retain, id } (settings.cardsRetain, default 0.9; the card's id seeds
 *   its spread of days) as a last argument.
 * SL.srs.preview(srs, now) → { 1: ms, 2: ms, 3: ms, 4: ms } how long until each answer comes back
 * SL.srs.fmt(ms) → '<1m', '10m', '1d', '3.5mo'
 */
(function (g) {
  const SL = (g.SL = g.SL || {});
  const MIN = 60e3;
  const DAY = 864e5;
  const LEARN = [1, 10]; // minutes
  const RELEARN = [10];
  const START_EASE = 2.5;
  const MIN_EASE = 1.3;
  const MAX_IVL = 36500;
  const S_MIN = 0.01; // the smallest stability FSRS keeps (days)

  // FSRS-5 default weights, the forgetting curve and the recall to aim for.
  const W = [0.40255, 1.18385, 3.173, 15.69105, 7.1949, 0.5345, 1.4604, 0.0046, 1.54575, 0.1192, 1.01925, 1.9395, 0.11, 0.29605, 2.2698, 0.2315, 2.9898, 0.51655, 0.6621];
  const DECAY = -0.5;
  const FACTOR = 19 / 81;
  const RETAIN = 0.9;
  const clampD = (d) => Math.min(10, Math.max(1, d));
  const initS = (g) => Math.max(0.1, W[g - 1]);
  const initD = (g) => clampD(W[4] - Math.exp(W[5] * (g - 1)) + 1);
  const recall = (days, stab) => Math.pow(1 + (FACTOR * days) / stab, DECAY);
  const ivlFor = (stab, retain = RETAIN) => (stab / FACTOR) * (Math.pow(retain, 1 / DECAY) - 1);
  /** The share of cards to remember when they come back (settings.cardsRetain), 0.8–0.97. */
  const retainOf = (opts) => {
    const r = +(opts && opts.retain);
    return Number.isFinite(r) && r >= 0.8 && r <= 0.97 ? r : RETAIN;
  };
  const nextD = (d, g) => {
    const d1 = d - W[6] * (g - 3) * ((10 - d) / 9);
    return clampD(W[7] * initD(4) + (1 - W[7]) * d1);
  };
  const stabRecall = (d, st, r, g) =>
    st * (1 + Math.exp(W[8]) * (11 - d) * Math.pow(st, -W[9]) * (Math.exp(W[10] * (1 - r)) - 1) * (g === 2 ? W[15] : 1) * (g === 4 ? W[16] : 1));
  const stabForget = (d, st, r) => Math.min(st, W[11] * Math.pow(d, -W[12]) * (Math.pow(st + 1, W[13]) - 1) * Math.exp(W[14] * (1 - r)));
  const stabShort = (st, g) => st * Math.exp(W[17] * (g - 3 + W[18]));
  // Ease, for older copies and the "most forgotten" sort: 2.5 at the middle difficulty.
  const easeOf = (d) => Math.max(MIN_EASE, +(MIN_EASE + ((10 - d) * 1.2) / 5).toFixed(3));
  const diffOf = (ease) => clampD(10 - ((ease - MIN_EASE) * 5) / 1.2);

  function fresh() {
    return { state: 'new', due: 0, ivl: 0, ease: START_EASE, step: 0, reps: 0, lapses: 0, last: 0 };
  }

  function clean(s) {
    const f = fresh();
    if (!s || typeof s !== 'object') return f;
    const states = ['new', 'learning', 'review', 'relearning'];
    return {
      state: states.includes(s.state) ? s.state : 'new',
      due: Number.isFinite(+s.due) ? +s.due : 0,
      ivl: Number.isFinite(+s.ivl) && +s.ivl >= 0 ? +s.ivl : 0,
      ease: Number.isFinite(+s.ease) && +s.ease >= MIN_EASE ? +s.ease : START_EASE,
      step: Number.isInteger(+s.step) && +s.step >= 0 ? +s.step : 0,
      reps: Number.isInteger(+s.reps) && +s.reps >= 0 ? +s.reps : 0,
      lapses: Number.isInteger(+s.lapses) && +s.lapses >= 0 ? +s.lapses : 0,
      last: Number.isFinite(+s.last) ? +s.last : 0,
      ...(Number.isFinite(+s.stab) && +s.stab > 0 && Number.isFinite(+s.diff) ? { stab: +s.stab, diff: clampD(+s.diff) } : {}),
    };
  }

  /** The card's memory: its own, or (made before FSRS) from its interval and ease. */
  function memory(s) {
    if (s.stab > 0 && s.diff) return { stab: s.stab, diff: s.diff };
    if (s.state === 'new') return null;
    const stab = s.state === 'learning' ? initS(3) : Math.max(0.5, s.ivl || 1);
    return { stab, diff: diffOf(s.ease) };
  }

  /** The study day a time falls on, as a day number (days start at 4 am). */
  function dayNo(t) {
    const d = new Date(t);
    if (d.getHours() < 4) d.setDate(d.getDate() - 1);
    return Math.round(Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()) / DAY);
  }
  /** Whole study days since the last answer, as FSRS (and Anki) count them. 0 = the same day. */
  function elapsedDays(s, now) {
    if (s.last > 0) return Math.max(0, dayNo(now) - dayNo(s.last));
    // Made before `last` was kept: the review it was scheduled from.
    if (s.state === 'review' && s.due > 0) return Math.max(0, dayNo(now) - (dayNo(s.due) - Math.round(s.ivl)));
    return 0;
  }

  /** The memory after answering `gr`: the first answer, the same day (FSRS's short-term formula),
   *  or days later (stability after recall or after forgetting, from the chance of recall now). */
  function remember(m, gr, elapsed) {
    if (!m) return { stab: initS(gr), diff: initD(gr) };
    let stab;
    if (elapsed < 1) stab = stabShort(m.stab, gr);
    else {
      const r = recall(elapsed, m.stab);
      stab = gr === 1 ? stabForget(m.diff, m.stab, r) : stabRecall(m.diff, m.stab, r, gr);
    }
    return { stab: Math.min(MAX_IVL, Math.max(S_MIN, stab)), diff: nextD(m.diff, gr) };
  }

  // A little spread on review days so cards made together don't stay together, with Anki's ranges:
  // ±15 % of the days up to a week, ±10 % from 7 to 20 days, ±5 % beyond, at least a day either way;
  // never before tomorrow-after-the-last-answer. Deterministic per card and study day, so the
  // buttons and the answer agree.
  const FUZZ = [[2.5, 7, 0.15], [7, 20, 0.1], [20, Infinity, 0.05]];
  function fuzz(ivl, seed, elapsed = 0) {
    if (ivl < 2.5) return ivl;
    let delta = 1;
    for (const [a, b, f] of FUZZ) delta += f * Math.max(Math.min(ivl, b) - a, 0);
    let lo = Math.max(2, Math.round(ivl - delta));
    const hi = Math.min(MAX_IVL, Math.round(ivl + delta));
    if (ivl > elapsed) lo = Math.max(lo, elapsed + 1);
    lo = Math.min(lo, hi);
    const r = ((Math.sin(seed * 12.9898 + 78.233) * 43758.5453) % 1 + 1) % 1;
    return Math.min(hi, lo + Math.floor(r * (hi - lo + 1)));
  }
  const capIvl = (d) => Math.min(MAX_IVL, Math.max(1, Math.round(d)));
  /** Days until recall falls to the target, rounded, then spread. */
  const daysFor = (stab, retain, seed, elapsed) => capIvl(fuzz(capIvl(ivlFor(stab, retain)), seed, elapsed));
  function seedOf(id) {
    let h = 0;
    for (const ch of String(id || '')) h = (h * 31 + ch.codePointAt(0)) | 0;
    return Math.abs(h) % 100003;
  }

  /** A card answered on day `now`: when it is due next. Review days are counted from local midnight
   *  (a card due "in 1 day" is due all of tomorrow, as in Anki). */
  function dayDue(now, days) {
    const d = new Date(now);
    d.setHours(4, 0, 0, 0); // a day starts at 4 am, so late-night study counts for the evening
    if (new Date(now).getHours() < 4) d.setDate(d.getDate() - 1);
    d.setDate(d.getDate() + days);
    return d.getTime();
  }

  /** opts: { retain } (settings.cardsRetain), { id } (the card's id: its own spread of days). */
  function next(prev, grade, now = Date.now(), opts) {
    const s = clean(prev);
    const retain = retainOf(opts);
    const gr = Math.min(4, Math.max(1, Math.round(+grade) || 1));
    const out = Object.assign({}, s, { reps: s.reps + 1, last: now });
    const elapsed = elapsedDays(s, now);
    const seed = dayNo(now) + s.reps * 7 + seedOf(opts && opts.id);
    const m0 = memory(s);
    const m = remember(m0, gr, elapsed);
    out.stab = +m.stab.toFixed(4);
    out.diff = +m.diff.toFixed(4);
    out.ease = easeOf(m.diff);
    const days = (g) => daysFor(remember(m0, g, elapsed).stab, retain, seed, elapsed);

    const graduate = (ivl) => {
      out.state = 'review';
      out.step = 0;
      out.ivl = ivl;
      out.due = dayDue(now, out.ivl);
      return out;
    };
    const stepTo = (steps, i, state) => {
      out.state = state;
      out.step = i;
      out.due = now + steps[i] * MIN;
      return out;
    };
    // Easy always puts a card away longer than Good would.
    const easyAfter = (goodGraduates) => {
      const e = days(4);
      return graduate(goodGraduates ? Math.min(MAX_IVL, Math.max(e, days(3) + 1)) : e);
    };

    if (s.state === 'new' || s.state === 'learning') {
      const step = s.state === 'new' ? 0 : Math.min(s.step, LEARN.length - 1);
      const goodGraduates = s.state === 'learning' && step + 1 >= LEARN.length;
      if (gr === 1) return stepTo(LEARN, 0, 'learning');
      if (gr === 2) {
        // Hard: repeat this step, a bit longer (halfway to the next one on the first step).
        out.state = 'learning';
        out.step = step;
        const a = LEARN[step];
        const b = LEARN[step + 1] || a * 1.5;
        out.due = now + Math.round(step === 0 ? (a + b) / 2 : a) * MIN;
        return out;
      }
      if (gr === 4) return easyAfter(goodGraduates);
      // Good: the next step, or graduate after the last one.
      if (s.state === 'new') return stepTo(LEARN, Math.min(1, LEARN.length - 1), 'learning');
      if (!goodGraduates) return stepTo(LEARN, step + 1, 'learning');
      return graduate(days(3));
    }

    if (s.state === 'relearning') {
      const goodGraduates = s.step + 1 >= RELEARN.length;
      if (gr === 1) return stepTo(RELEARN, 0, 'relearning');
      if (gr === 2) return stepTo(RELEARN, Math.min(s.step, RELEARN.length - 1), 'relearning');
      if (gr === 4) return easyAfter(goodGraduates);
      if (!goodGraduates) return stepTo(RELEARN, s.step + 1, 'relearning');
      return graduate(days(3));
    }

    // review
    if (gr === 1) {
      out.lapses = s.lapses + 1;
      out.ivl = capIvl(ivlFor(m.stab, retain));
      return stepTo(RELEARN, 0, 'relearning');
    }
    // As FSRS orders them: Hard no longer than Good, Good and Easy each at least a day more.
    const hard = Math.min(days(2), days(3));
    const good = Math.max(days(3), hard + 1);
    if (gr === 2) return graduate(hard);
    if (gr === 3) return graduate(good);
    return graduate(Math.min(MAX_IVL, Math.max(days(4), good + 1)));
  }

  /** How long each answer puts the card away: minutes while learning, the interval in days after
   *  (as Anki shows it on its buttons). */
  function preview(prev, now = Date.now(), opts) {
    const o = {};
    for (const gr of [1, 2, 3, 4]) {
      const n = next(prev, gr, now, opts);
      o[gr] = n.state === 'review' ? n.ivl * DAY : Math.max(0, n.due - now);
    }
    return o;
  }

  function fmt(ms) {
    const m = ms / MIN;
    if (m < 1) return '<1m';
    if (m < 60) return Math.round(m) + 'm';
    const h = m / 60;
    if (h < 20) return Math.round(h) + 'h';
    const d = ms / DAY;
    if (d < 30) return Math.max(1, Math.round(d)) + 'd';
    if (d < 365) return +(d / 30).toFixed(1) + 'mo';
    return +(d / 365).toFixed(1) + 'y';
  }

  /** The local day a time belongs to (days start at 4 am), YYYY-MM-DD. */
  function studyDay(now = Date.now()) {
    const d = new Date(now);
    if (d.getHours() < 4) d.setDate(d.getDate() - 1);
    return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
  }

  /** End of the current study day (the next 4 am). Review cards due before it are due today. */
  function dayEnd(now = Date.now()) {
    return dayDue(now, 1);
  }

  /** A typed answer against the word (Fill the gap): 'right', 'accent' (right but for accents),
   *  'close' (one letter off, words of 4+ letters), 'wrong' or 'blank'. Case and spaces don't count. */
  const norm = (s) => String(s || '').normalize('NFC').replace(/[’‘`]/g, "'").replace(/\s+/g, ' ').trim().toLocaleLowerCase();
  const fold = (s) => s.normalize('NFD').replace(/\p{M}/gu, '');
  function dist(a, b) {
    const A = [...a], B = [...b];
    let row = B.map((_, j) => j + 1);
    row.unshift(0);
    for (let i = 1; i <= A.length; i++) {
      let prev = row[0];
      row[0] = i;
      for (let j = 1; j <= B.length; j++) {
        const cur = row[j];
        row[j] = Math.min(row[j] + 1, row[j - 1] + 1, prev + (A[i - 1] === B[j - 1] ? 0 : 1));
        prev = cur;
      }
    }
    return row[B.length];
  }
  function check(typed, want) {
    const t = norm(typed), w = norm(want);
    if (!t) return 'blank';
    if (t === w) return 'right';
    if (fold(t) === fold(w)) return 'accent';
    if ([...w].length >= 4 && dist(fold(t), fold(w)) <= 1) return 'close';
    return 'wrong';
  }

  /** Cards coming up per study day: [today (overdue included), tomorrow, …] for `days` days.
   *  New and paused cards don't count. */
  function forecast(cards, now = Date.now(), days = 7) {
    const out = new Array(days).fill(0);
    const end0 = dayEnd(now);
    for (const c of cards || []) {
      if (!c || c.suspended || !c.srs || c.srs.state === 'new') continue;
      const i = c.srs.due < end0 ? 0 : Math.ceil((c.srs.due - end0 + 1) / 864e5);
      if (i < days) out[i]++;
    }
    return out;
  }

  /** The chance of remembering a card now, counted in whole study days as its schedule is. */
  const recallNow = (s, now = Date.now()) => recall(elapsedDays(s || {}, now), (s && s.stab) || 0);

  SL.srs = { fresh, clean, next, preview, fmt, studyDay, dayEnd, recall, recallNow, check, forecast, LEARN, RELEARN, W, fuzz, dayNo };
})(typeof globalThis !== 'undefined' ? globalThis : this);
