/* Subling — slang and gaming words a dictionary doesn't have, or gives another meaning for.
 */
(function (g) {
  const SL = (g.SL = g.SL || {});

  /** { word, gloss, note?, register? } | null */
  SL.slang = (word, lang) => null;
  /** Slang in a line, for the translator: [{ word, gloss }] */
  SL.slangIn = (text, lang) => [];
})(typeof globalThis !== 'undefined' ? globalThis : self);
