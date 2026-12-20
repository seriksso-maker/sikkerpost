// Lokalt spamfilter (naiv Bayes), samme idé som i Mac-appen.
// Ord lagres bare som korte SHA-256-avtrykk, og hele modellen krypteres på disk.
import crypto from 'node:crypto';

const LEVELS = [0.995, 0.97, 0.9]; // 0 = forsiktig, 1 = normal, 2 = streng

export class SpamFilter {
  constructor(state) {
    this.s = Object.assign({ spam: {}, ham: {}, nSpam: 0, nHam: 0, level: 1, auto: true,
      allowed: [], blocked: [], watermark: {} }, state || {});
  }

  toJSON() { return this.s; }

  static tokens(msg) {
    const from = (msg.fromAddress || '').toLowerCase();
    const domain = from.split('@')[1] || '';
    const text = `${msg.subject || ''} ${msg.text || ''}`.toLowerCase().slice(0, 6000);
    const words = text.match(/[\p{L}\p{N}$€%!]{2,30}/gu) || [];
    const set = new Set(words.map(w => `w:${w}`));
    for (const w of (msg.subject || '').toLowerCase().match(/[\p{L}\p{N}]{2,30}/gu) || []) set.add(`s:${w}`);
    if (from) set.add(`f:${from}`);
    if (domain) set.add(`d:${domain}`);
    if (/https?:\/\//.test(text)) set.add('x:link');
    return [...set].slice(0, 600).map(t => crypto.createHash('sha256').update(t).digest('base64').slice(0, 12));
  }

  learn(msg, isSpam) {
    const box = isSpam ? this.s.spam : this.s.ham;
    for (const t of SpamFilter.tokens(msg)) box[t] = (box[t] || 0) + 1;
    if (isSpam) this.s.nSpam++; else this.s.nHam++;
  }

  // Gir sannsynlighet 0–1 for spam, eller null hvis filteret ikke er trent nok.
  score(msg) {
    const from = (msg.fromAddress || '').toLowerCase();
    const domain = from.split('@')[1] || '';
    if (this.s.allowed.some(a => a === from || a === domain)) return 0;
    if (this.s.blocked.some(a => a === from || a === domain)) return 1;
    if (this.s.nSpam < 5 || this.s.nHam < 5) return null;
    const probs = [];
    for (const t of SpamFilter.tokens(msg)) {
      const b = (this.s.spam[t] || 0) / this.s.nSpam;
      const g = (this.s.ham[t] || 0) / this.s.nHam;
      const n = (this.s.spam[t] || 0) + (this.s.ham[t] || 0);
      if (n === 0) continue;
      let p = Math.max(0.01, Math.min(0.99, b / (b + g)));
      p = (0.5 + n * p) / (1 + n); // glatting for sjeldne ord
      probs.push(p);
    }
    if (!probs.length) return null;
    probs.sort((a, b) => Math.abs(b - 0.5) - Math.abs(a - 0.5));
    let logS = 0, logH = 0;
    for (const p of probs.slice(0, 20)) { logS += Math.log(p); logH += Math.log(1 - p); }
    return 1 / (1 + Math.exp(logH - logS));
  }

  isSpam(msg) {
    const sc = this.score(msg);
    return sc !== null && sc >= LEVELS[this.s.level ?? 1];
  }

  get trained() { return { spam: this.s.nSpam, ham: this.s.nHam }; }
}
