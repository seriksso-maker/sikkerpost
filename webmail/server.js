// SentIQ Web – server. Snakker IMAP/SMTP på vegne av nettleseren.
import express from 'express';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Vault } from './lib/vault.js';
import { MailSession, testAccount } from './lib/mail.js';
import { SpamFilter } from './lib/spam.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.PORT) || 8080;
const HOST = process.env.HOST || '127.0.0.1';
const DATA_DIR = process.env.DATA_DIR || path.join(__dirname, 'data');
const SETUP_TOKEN = process.env.SETUP_TOKEN || '';
const IDLE_MS = (Number(process.env.SESSION_IDLE_MINUTES) || 120) * 60 * 1000;
const VERSION = '1.5.0';

const vault = new Vault(DATA_DIR);
const sessions = new Map(); // sid -> { key, accounts, mail, spam, last }

const app = express();
app.disable('x-powered-by');
if (process.env.TRUST_PROXY) app.set('trust proxy', 1);

// Sikkerhetshoder
app.use((req, res, next) => {
  res.setHeader('Content-Security-Policy', [
    "default-src 'self'", "script-src 'self'", "style-src 'self' 'unsafe-inline'",
    "img-src 'self' data: blob: https:", "font-src 'self' data:", "connect-src 'self'",
    "frame-src 'self' blob:", "frame-ancestors 'none'", "form-action 'self'", "base-uri 'self'", "object-src 'none'",
  ].join('; '));
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('X-Frame-Options', 'DENY');
  res.setHeader('Permissions-Policy', 'camera=(), microphone=(), geolocation=()');
  if (req.secure) res.setHeader('Strict-Transport-Security', 'max-age=31536000');
  next();
});

app.use(express.static(path.join(__dirname, 'public'), { index: 'index.html', maxAge: '1h' }));
// Hjelp og personvernerklæring (/hjelp.html, /personvern.html) er de samme sidene som i Mac- og Android-appen.
// De er offentlige og krever ikke innlogging.
for (const dir of [path.join(__dirname, '..', 'docs'), path.join(__dirname, 'docs')]) {
  if (fs.existsSync(path.join(dir, 'hjelp.html'))) {
    app.use(express.static(dir, { index: false, maxAge: '1h' }));
    break;
  }
}
app.use('/api', express.json({ limit: '30mb' }));
app.use('/api', (req, res, next) => {
  res.setHeader('Cache-Control', 'no-store');
  // Enkel CSRF-beskyttelse: alle endringer må komme fra vår egen JavaScript.
  if (req.method !== 'GET' && req.get('X-MailPulse') !== '1') return res.status(403).json({ error: 'Ugyldig forespørsel' });
  next();
});

// ---------- økter ----------
function cookieSid(req) {
  const m = (req.headers.cookie || '').match(/(?:^|;\s*)mp_sid=([A-Za-z0-9_-]+)/);
  return m ? m[1] : null;
}
function setCookie(req, res, sid) {
  const secure = req.secure ? '; Secure' : '';
  res.setHeader('Set-Cookie', `mp_sid=${sid}; HttpOnly; SameSite=Strict; Path=/${secure}${sid ? '' : '; Max-Age=0'}`);
}
function getSession(req) {
  const sid = cookieSid(req);
  const s = sid && sessions.get(sid);
  if (!s) return null;
  if (Date.now() - s.last > IDLE_MS) { endSession(sid); return null; }
  s.last = Date.now();
  return s;
}
function endSession(sid) {
  const s = sessions.get(sid);
  if (!s) return;
  if (s.saveTimer) { clearTimeout(s.saveTimer); vault.save(s.key, 'spam', s.spam.toJSON()); }
  s.mail.closeAll(); s.key.fill(0); sessions.delete(sid);
}
setInterval(() => { for (const [sid, s] of sessions) if (Date.now() - s.last > IDLE_MS) endSession(sid); }, 60_000).unref();

const auth = (req, res, next) => {
  const s = getSession(req);
  if (!s) return res.status(401).json({ error: 'Ikke logget inn' });
  req.s = s; next();
};

// Bremser gjetting av passord: per IP-adresse, og i tillegg samlet for alle adresser
// (ellers kan en angriper med mange IP-adresser gjette fritt).
const attempts = new Map();
const globalFails = [];
function throttled(ip) {
  const a = attempts.get(ip) || { n: 0, until: 0 };
  const now = Date.now();
  while (globalFails.length && now - globalFails[0] > 15 * 60_000) globalFails.shift();
  return a.until > now || globalFails.length >= 30;
}
function failed(ip) {
  const a = attempts.get(ip) || { n: 0, until: 0 };
  a.n++; if (a.n >= 5) { a.until = Date.now() + Math.min(60 * 60_000, 30_000 * 2 ** (a.n - 5)); }
  attempts.set(ip, a);
  globalFails.push(Date.now());
  if (attempts.size > 10_000) attempts.clear();   // vern mot at tabellen fylles opp
}

function newSession(req, res, key) {
  const sid = crypto.randomBytes(32).toString('base64url');
  const accounts = vault.load(key, 'accounts', []);
  const spam = new SpamFilter(vault.load(key, 'spam', null));
  sessions.set(sid, { key, accounts, mail: new MailSession(), spam, last: Date.now(), saveTimer: null });
  setCookie(req, res, sid);
}
function saveSpam(s) {
  clearTimeout(s.saveTimer);
  s.saveTimer = setTimeout(() => { s.saveTimer = null; vault.save(s.key, 'spam', s.spam.toJSON()); }, 2000);
}
const publicAccount = a => ({ id: a.id, name: a.name, email: a.email, imapHost: a.imapHost, imapPort: a.imapPort,
  smtpHost: a.smtpHost, smtpPort: a.smtpPort, user: a.user, signature: a.signature || '', color: a.color });
const acct = (s, id) => {
  const a = s.accounts.find(x => x.id === id);
  if (!a) { const e = new Error('Ukjent konto'); e.status = 404; throw e; }
  return a;
};
const wrap = fn => (req, res) => Promise.resolve(fn(req, res)).catch(err => {
  if (!err.status) console.error(new Date().toISOString(), req.method, req.path, err.message);
  const msg = (err.authenticationFailed || /authenticat|credentials|535|LOGIN failed/i.test(err.response || err.message || '')) && !/unable to authenticate data/.test(err.message) ? 'Innlogging hos e-postserveren feilet. Sjekk brukernavn og app-passord.' : (err.message || 'Noe gikk galt');
  res.status(err.status || 500).json({ error: msg });
});

// ---------- innlogging ----------
app.get('/api/state', (req, res) => {
  res.json({ setup: vault.exists(), loggedIn: !!getSession(req), version: VERSION, needsToken: !!SETUP_TOKEN });
});

app.post('/api/setup', wrap(async (req, res) => {
  if (vault.exists()) return res.status(409).json({ error: 'Allerede satt opp' });
  const local = ['127.0.0.1', '::1', '::ffff:127.0.0.1'].includes(req.socket.remoteAddress) && !req.get('x-forwarded-for');
  if (SETUP_TOKEN ? !safeEqual(req.body.token || '', SETUP_TOKEN) : !local) {
    return res.status(403).json({ error: SETUP_TOKEN ? 'Feil oppsettskode' : 'Første oppsett må gjøres på selve maskinen, eller med SETUP_TOKEN.' });
  }
  const pw = String(req.body.password || '');
  if (pw.length < 10) return res.status(400).json({ error: 'Hovedpassordet må ha minst 10 tegn' });
  const key = await vault.create(pw);
  newSession(req, res, key);
  res.json({ ok: true });
}));

app.post('/api/login', wrap(async (req, res) => {
  const ip = req.ip;
  if (throttled(ip)) return res.status(429).json({ error: 'For mange forsøk. Vent litt og prøv igjen.' });
  if (!vault.exists()) return res.status(400).json({ error: 'Ikke satt opp' });
  const key = await vault.unlock(String(req.body.password || ''));
  if (!key) { failed(ip); return res.status(401).json({ error: 'Feil passord' }); }
  attempts.delete(ip);
  newSession(req, res, key);
  res.json({ ok: true });
}));

app.post('/api/logout', (req, res) => {
  const sid = cookieSid(req); if (sid) endSession(sid);
  setCookie(req, res, '');
  res.json({ ok: true });
});

function safeEqual(a, b) {
  const x = Buffer.from(String(a)), y = Buffer.from(String(b));
  return x.length === y.length && crypto.timingSafeEqual(x, y);
}

// ---------- kontoer ----------
app.get('/api/accounts', auth, (req, res) => res.json(req.s.accounts.map(publicAccount)));

app.post('/api/accounts', auth, wrap(async (req, res) => {
  const b = req.body;
  const existing = b.id ? req.s.accounts.find(a => a.id === b.id) : null;
  const a = {
    id: existing?.id || crypto.randomUUID(),
    name: String(b.name || ''), email: String(b.email || '').trim(),
    imapHost: String(b.imapHost || '').trim(), imapPort: Number(b.imapPort) || 993,
    smtpHost: String(b.smtpHost || '').trim(), smtpPort: Number(b.smtpPort) || 465,
    user: String(b.user || b.email || '').trim(), pass: b.pass ? String(b.pass) : existing?.pass,
    signature: String(b.signature ?? existing?.signature ?? ''), color: b.color || existing?.color || null,
  };
  if (!a.email || !a.imapHost || !a.smtpHost || !a.pass) return res.status(400).json({ error: 'Fyll ut alle feltene' });
  if (b.pass || !existing) await testAccount(a);
  if (existing) Object.assign(existing, a); else req.s.accounts.push(a);
  vault.save(req.s.key, 'accounts', req.s.accounts);
  req.s.mail.clients.get(a.id)?.logout().catch(() => {});
  req.s.mail.clients.delete(a.id); req.s.mail.folderCache.delete(a.id);
  res.json(publicAccount(a));
}));

app.delete('/api/accounts/:id', auth, (req, res) => {
  req.s.accounts = req.s.accounts.filter(a => a.id !== req.params.id);
  vault.save(req.s.key, 'accounts', req.s.accounts);
  res.json({ ok: true });
});

app.post('/api/password', auth, wrap(async (req, res) => {
  const key = await vault.unlock(String(req.body.old || ''));
  if (!key) return res.status(401).json({ error: 'Feil nåværende passord' });
  const pw = String(req.body.new || '');
  if (pw.length < 10) return res.status(400).json({ error: 'Nytt passord må ha minst 10 tegn' });
  const fs = await import('node:fs');
  fs.renameSync(vault.metaFile, vault.metaFile + '.old');
  try {
    const nk = await vault.create(pw);
    vault.save(nk, 'accounts', req.s.accounts);
    vault.save(nk, 'spam', req.s.spam.toJSON());
    req.s.key = nk;
    fs.unlinkSync(vault.metaFile + '.old');
  } catch (e) { fs.renameSync(vault.metaFile + '.old', vault.metaFile); throw e; }
  res.json({ ok: true });
}));

// ---------- mapper og e-post ----------
app.get('/api/folders', auth, wrap(async (req, res) => {
  const a = acct(req.s, req.query.a);
  res.json(await req.s.mail.folders(a, req.query.refresh === '1'));
}));

app.post('/api/folders', auth, wrap(async (req, res) => {
  const a = acct(req.s, req.body.a);
  await req.s.mail.folderOp(a, req.body.op, req.body.path, req.body.newPath);
  res.json(await req.s.mail.folders(a, true));
}));

async function listWithSpam(s, a, folder, opts) {
  const r = await s.mail.list(a, folder, opts);
  let moved = 0;
  if (folder === 'INBOX' && s.spam.s.auto && !opts.search) {
    const wm = s.spam.s.watermark[a.id];
    const maxUid = Math.max(0, ...r.items.map(m => m.uid));
    if (wm !== undefined) {
      const spam = r.items.filter(m => m.uid > wm && !m.seen && s.spam.isSpam(m));
      const junk = spam.length ? await s.mail.special(a, 'junk') : null;
      if (junk) {
        await s.mail.move(a, 'INBOX', spam.map(m => m.uid), junk);
        const ids = new Set(spam.map(m => m.uid));
        r.items = r.items.filter(m => !ids.has(m.uid));
        moved = spam.length;
      }
    }
    if (wm === undefined || maxUid > wm) { s.spam.s.watermark[a.id] = Math.max(wm || 0, maxUid); saveSpam(s); }
  }
  r.items.forEach(m => { delete m.text; });
  r.spamMoved = moved;
  return r;
}

app.get('/api/messages', auth, wrap(async (req, res) => {
  const { a, f, q, unseen } = req.query;
  const limit = Math.min(200, Number(req.query.limit) || 60);
  const opts = { limit, search: q || '', unseenOnly: unseen === '1' };
  if (a === 'all') {
    const results = await Promise.allSettled(req.s.accounts.map(acc => listWithSpam(req.s, acc, 'INBOX', opts)));
    const items = []; let spamMoved = 0; const errors = [];
    results.forEach((r, i) => {
      if (r.status === 'fulfilled') { items.push(...r.value.items); spamMoved += r.value.spamMoved; } else errors.push(`${req.s.accounts[i].email}: ${r.reason.message}`);
    });
    items.sort((x, y) => y.date - x.date);
    return res.json({ items, spamMoved, errors });
  }
  const r = await listWithSpam(req.s, acct(req.s, a), f || 'INBOX', opts);
  res.json(r);
}));

app.get('/api/message', auth, wrap(async (req, res) => {
  const a = acct(req.s, req.query.a);
  const m = await req.s.mail.read(a, req.query.f, Number(req.query.u));
  req.s.mail.folderCache.delete(a.id);
  res.json(m);
}));

app.get('/api/attachment', auth, wrap(async (req, res) => {
  const a = acct(req.s, req.query.a);
  const att = await req.s.mail.attachment(a, req.query.f, Number(req.query.u), Number(req.query.i));
  const name = (att.filename || 'vedlegg').replace(/[\r\n"]/g, '_');
  const inline = req.query.view === '1' && /^(image\/(png|jpeg|gif|webp)|application\/pdf|text\/plain)$/.test(att.contentType);
  res.setHeader('Content-Type', inline ? att.contentType : 'application/octet-stream');
  res.setHeader('Content-Disposition', `${inline ? 'inline' : 'attachment'}; filename*=UTF-8''${encodeURIComponent(name)}`);
  res.setHeader('Content-Security-Policy', "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; sandbox");
  res.send(att.content);
}));

// Handlinger på flere e-poster: items = [{a, f, u}]
app.post('/api/action', auth, wrap(async (req, res) => {
  const { items = [], op, to } = req.body;
  const groups = new Map();
  for (const it of items) {
    const k = `${it.a}\u0000${it.f}`;
    if (!groups.has(k)) groups.set(k, { a: acct(req.s, it.a), f: it.f, uids: [] });
    groups.get(k).uids.push(Number(it.u));
  }
  for (const g of groups.values()) {
    const m = req.s.mail;
    if (['seen', 'unseen', 'flag', 'unflag'].includes(op)) await m.flags(g.a, g.f, g.uids, op);
    else if (op === 'delete') await m.remove(g.a, g.f, g.uids);
    else if (op === 'archive') {
      const dest = m.isGmail(g.a) ? (await m.folders(g.a)).find(x => x.specialUse === '\\All')?.path : await m.special(g.a, 'archive');
      if (!dest) throw new Error('Fant ingen arkivmappe');
      await m.move(g.a, g.f, g.uids, dest);
    } else if (op === 'spam' || op === 'notspam' || op === 'move') {
      const junk = await m.special(g.a, 'junk');
      let dest = to;
      if (op === 'spam') dest = junk;
      if (op === 'notspam') dest = 'INBOX';
      if (!dest) throw new Error('Fant ikke søppelpostmappen');
      const toJunk = dest === junk && g.f !== junk;
      const fromJunk = g.f === junk && dest !== junk;
      if (toJunk || fromJunk) {
        for (const s of await m.samples(g.a, g.f, g.uids)) {
          req.s.spam.learn(s, toJunk);
          const from = s.fromAddress.toLowerCase();
          if (fromJunk && from) { req.s.spam.s.blocked = req.s.spam.s.blocked.filter(x => x !== from); }
        }
        saveSpam(req.s);
      }
      await m.move(g.a, g.f, g.uids, dest);
    } else throw new Error('Ukjent handling');
  }
  res.json({ ok: true });
}));

app.post('/api/send', auth, wrap(async (req, res) => {
  const a = acct(req.s, req.body.from);
  const d = req.body;
  if (!d.to) return res.status(400).json({ error: 'Mangler mottaker' });
  await req.s.mail.send(a, d);
  if (d.replyTo?.u) { try { await req.s.mail.client(a).then(c => c.getMailboxLock(d.replyTo.f).then(async l => { try { await c.messageFlagsAdd(String(d.replyTo.u), ['\\Answered'], { uid: true }); } finally { l.release(); } })); } catch { /* ikke kritisk */ } }
  res.json({ ok: true });
}));

// ---------- spamfilter ----------
app.get('/api/spam', auth, (req, res) => {
  const s = req.s.spam.s;
  res.json({ auto: s.auto, level: s.level, allowed: s.allowed, blocked: s.blocked, trained: req.s.spam.trained });
});
app.post('/api/spam', auth, (req, res) => {
  const s = req.s.spam.s, b = req.body;
  if (typeof b.auto === 'boolean') s.auto = b.auto;
  if ([0, 1, 2].includes(b.level)) s.level = b.level;
  const clean = l => [...new Set((l || []).map(x => String(x).trim().toLowerCase()).filter(Boolean))].slice(0, 1000);
  if (Array.isArray(b.allowed)) s.allowed = clean(b.allowed);
  if (Array.isArray(b.blocked)) s.blocked = clean(b.blocked);
  saveSpam(req.s);
  res.json({ ok: true });
});
app.post('/api/spam/train', auth, wrap(async (req, res) => {
  let spam = 0, ham = 0;
  for (const a of req.s.accounts) {
    const junk = await req.s.mail.special(a, 'junk');
    if (junk) for (const m of await req.s.mail.samples(a, junk, null, 200)) { req.s.spam.learn(m, true); spam++; }
    for (const m of await req.s.mail.samples(a, 'INBOX', null, 200)) if (m.seen) { req.s.spam.learn(m, false); ham++; }
  }
  saveSpam(req.s);
  res.json({ spam, ham });
}));

app.use((req, res) => res.status(404).json({ error: 'Finnes ikke' }));

app.listen(PORT, HOST, () => console.log(`SentIQ Web ${VERSION} kjører på http://${HOST}:${PORT}`));
