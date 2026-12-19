// IMAP og SMTP. Én IMAP-forbindelse per konto holdes åpen mens du er logget inn.
import { ImapFlow } from 'imapflow';
import nodemailer from 'nodemailer';
import MailComposer from 'nodemailer/lib/mail-composer';
import { simpleParser } from 'mailparser';

// Kun for testing mot lokal testserver med selvsignert sertifikat. Aldri i vanlig bruk.
const TLS = { minVersion: 'TLSv1.2', ...(process.env.MP_TEST_INSECURE_TLS === '1' ? { rejectUnauthorized: false } : {}) };

const SPECIAL = {
  junk: { use: '\\Junk', re: /^(junk|spam|søppelpost|uønsket e-post|\[gmail\]\/spam|junk e-mail)$/i },
  trash: { use: '\\Trash', re: /^(trash|deleted items|deleted messages|slettede elementer|papirkurv|\[gmail\]\/(trash|papirkurv))$/i },
  sent: { use: '\\Sent', re: /^(sent|sent items|sent messages|sendte elementer|sendt|\[gmail\]\/(sent mail|sendt e-post))$/i },
  archive: { use: '\\Archive', re: /^(archive|arkiv)$/i },
  drafts: { use: '\\Drafts', re: /^(drafts|utkast|kladder)$/i },
};

export class MailSession {
  constructor() { this.clients = new Map(); this.folderCache = new Map(); }

  async client(acc) {
    let c = this.clients.get(acc.id);
    if (c && c.usable) return c;
    c = new ImapFlow({
      host: acc.imapHost, port: Number(acc.imapPort) || 993, secure: true,
      auth: { user: acc.user, pass: acc.pass }, logger: false,
      tls: { ...TLS }, emitLogs: false,
    });
    c.on('error', () => {});
    c.on('close', () => { if (this.clients.get(acc.id) === c) this.clients.delete(acc.id); });
    await c.connect();
    this.clients.set(acc.id, c);
    return c;
  }

  async closeAll() {
    for (const c of this.clients.values()) { try { await c.logout(); } catch { /* ignorer */ } }
    this.clients.clear();
  }

  async folders(acc, refresh = false) {
    if (!refresh && this.folderCache.has(acc.id)) return this.folderCache.get(acc.id);
    const c = await this.client(acc);
    const list = await c.list({ statusQuery: { unseen: true, messages: true } });
    const out = list
      .filter(f => !f.flags?.has('\\Noselect') && !f.flags?.has('\\NonExistent'))
      .map(f => ({ path: f.path, name: f.name, delimiter: f.delimiter, specialUse: f.specialUse || null,
        unseen: f.status?.unseen ?? 0, messages: f.status?.messages ?? 0 }));
    this.folderCache.set(acc.id, out);
    return out;
  }

  async special(acc, kind) {
    const fs = await this.folders(acc);
    const s = SPECIAL[kind];
    return (fs.find(f => f.specialUse === s.use) || fs.find(f => s.re.test(f.path)) || fs.find(f => s.re.test(f.name)))?.path || null;
  }

  isGmail(acc) { return /gmail\.com|googlemail\.com/i.test(acc.imapHost); }

  async list(acc, folder, { limit = 60, search = '', unseenOnly = false } = {}) {
    const c = await this.client(acc);
    const lock = await c.getMailboxLock(folder);
    const items = [];
    try {
      let range, opts = {};
      if (search || unseenOnly) {
        const q = {};
        if (search) q.or = [{ subject: search }, { from: search }, { body: search }];
        if (unseenOnly) q.seen = false;
        const uids = (await c.search(q, { uid: true })) || [];
        if (!uids.length) return { items, uidNext: c.mailbox.uidNext };
        range = uids.slice(-limit); opts = { uid: true };
      } else {
        const total = c.mailbox.exists;
        if (!total) return { items, uidNext: c.mailbox.uidNext };
        range = `${Math.max(1, total - limit + 1)}:*`;
      }
      for await (const m of c.fetch(range, {
        uid: true, envelope: true, flags: true, internalDate: true, threadId: true, size: true,
        headers: ['references', 'in-reply-to'], source: { start: 0, maxLength: 3000 },
      }, opts)) {
        items.push(await summarize(acc, folder, m));
      }
    } finally { lock.release(); }
    items.sort((a, b) => b.date - a.date);
    return { items };
  }

  async readSource(acc, folder, uid, markSeen = true) {
    const c = await this.client(acc);
    const lock = await c.getMailboxLock(folder);
    try {
      const m = await c.fetchOne(String(uid), { source: true, flags: true }, { uid: true });
      if (!m) throw new Error('Fant ikke e-posten');
      if (markSeen && !m.flags?.has('\\Seen')) await c.messageFlagsAdd(String(uid), ['\\Seen'], { uid: true });
      return m;
    } finally { lock.release(); }
  }

  async read(acc, folder, uid) {
    const m = await this.readSource(acc, folder, uid);
    const p = await simpleParser(m.source, { skipImageLinks: true });
    let html = p.html || null;
    const attachments = [];
    (p.attachments || []).forEach((a, i) => {
      if (html && a.cid && a.contentDisposition !== 'attachment' && a.size < 3 * 1024 * 1024 && /^image\//.test(a.contentType)) {
        const data = `data:${a.contentType};base64,${a.content.toString('base64')}`;
        html = html.split(`cid:${a.cid}`).join(data);
        if (a.related) return;
      }
      attachments.push({ index: i, filename: a.filename || `vedlegg-${i + 1}`, contentType: a.contentType, size: a.size });
    });
    if (html) html = html.replace(/<meta[^>]+http-equiv[^>]*>/gi, '').replace(/<script[\s\S]*?<\/script>/gi, '');
    const addr = v => (v?.value || []).map(x => ({ name: x.name || '', address: x.address || '' }));
    return {
      uid: Number(uid), folder, account: acc.id, subject: p.subject || '(uten emne)', date: p.date?.getTime() || 0,
      from: addr(p.from)[0] || { name: '', address: '' }, to: addr(p.to), cc: addr(p.cc), replyTo: addr(p.replyTo),
      messageId: p.messageId || '', references: [].concat(p.references || []),
      text: p.text || '', html, attachments, auth: authSummary(p.headers.get('authentication-results')),
    };
  }

  async attachment(acc, folder, uid, index) {
    const m = await this.readSource(acc, folder, uid, false);
    const p = await simpleParser(m.source);
    const a = p.attachments?.[index];
    if (!a) throw new Error('Fant ikke vedlegget');
    return a;
  }

  async flags(acc, folder, uids, op) {
    const c = await this.client(acc);
    const lock = await c.getMailboxLock(folder);
    try {
      const r = uids.join(',');
      if (op === 'seen') await c.messageFlagsAdd(r, ['\\Seen'], { uid: true });
      if (op === 'unseen') await c.messageFlagsRemove(r, ['\\Seen'], { uid: true });
      if (op === 'flag') await c.messageFlagsAdd(r, ['\\Flagged'], { uid: true });
      if (op === 'unflag') await c.messageFlagsRemove(r, ['\\Flagged'], { uid: true });
    } finally { lock.release(); }
    this.folderCache.delete(acc.id);
  }

  async move(acc, folder, uids, dest) {
    if (!dest || dest === folder) return;
    const c = await this.client(acc);
    const lock = await c.getMailboxLock(folder);
    try { await c.messageMove(uids.join(','), dest, { uid: true }); } finally { lock.release(); }
    this.folderCache.delete(acc.id);
  }

  async remove(acc, folder, uids) {
    const trash = await this.special(acc, 'trash');
    if (trash && trash !== folder) return this.move(acc, folder, uids, trash);
    const c = await this.client(acc);
    const lock = await c.getMailboxLock(folder);
    try { await c.messageDelete(uids.join(','), { uid: true }); } finally { lock.release(); }
    this.folderCache.delete(acc.id);
  }

  // Henter litt tekst fra e-poster slik at spamfilteret kan lære av dem.
  async samples(acc, folder, uids, limit = 200) {
    const c = await this.client(acc);
    const lock = await c.getMailboxLock(folder);
    const out = [];
    try {
      let range, opts = {};
      if (uids) { if (!uids.length) return out; range = uids.join(','); opts = { uid: true }; } else {
        const total = c.mailbox.exists; if (!total) return out;
        range = `${Math.max(1, total - limit + 1)}:*`;
      }
      for await (const m of c.fetch(range, { uid: true, envelope: true, flags: true, source: { start: 0, maxLength: 3000 } }, opts)) {
        out.push(await summarize(acc, folder, m));
      }
    } finally { lock.release(); }
    return out;
  }

  async folderOp(acc, op, path, newPath) {
    const c = await this.client(acc);
    if (op === 'create') await c.mailboxCreate(path);
    if (op === 'rename') await c.mailboxRename(path, newPath);
    if (op === 'delete') await c.mailboxDelete(path);
    this.folderCache.delete(acc.id);
  }

  async send(acc, draft) {
    const mail = {
      from: { name: acc.name || '', address: acc.email },
      to: draft.to, cc: draft.cc || undefined, bcc: draft.bcc || undefined,
      subject: draft.subject || '', text: draft.text || '',
      inReplyTo: draft.inReplyTo || undefined, references: draft.references?.length ? draft.references : undefined,
      attachments: (draft.attachments || []).map(a => ({ filename: a.filename, contentType: a.contentType, content: Buffer.from(a.data, 'base64') })),
    };
    const raw = await new MailComposer(mail).compile().build();
    const port = Number(acc.smtpPort) || 465;
    const t = nodemailer.createTransport({
      host: acc.smtpHost, port, secure: smtpImplicitTLS(port), requireTLS: !smtpImplicitTLS(port),
      auth: { user: acc.user, pass: acc.pass }, tls: { ...TLS },
    });
    const all = [draft.to, draft.cc, draft.bcc].filter(Boolean).join(',');
    const rcpt = all.split(',').map(s => (s.match(/<([^>]+)>/)?.[1] || s).trim()).filter(Boolean);
    await t.sendMail({ envelope: { from: acc.email, to: rcpt }, raw });
    t.close();
    if (!this.isGmail(acc)) {
      const sent = await this.special(acc, 'sent');
      if (sent) { try { const c = await this.client(acc); await c.append(sent, raw, ['\\Seen']); } catch { /* ikke kritisk */ } }
    }
  }
}

export async function testAccount(acc) {
  const c = new ImapFlow({ host: acc.imapHost, port: Number(acc.imapPort) || 993, secure: true,
    auth: { user: acc.user, pass: acc.pass }, logger: false, tls: { ...TLS } });
  c.on('error', () => {});
  await c.connect();
  await Promise.race([c.logout().catch(() => {}), new Promise(r => setTimeout(r, 3000))]);
  c.close();
  const port = Number(acc.smtpPort) || 465;
  const t = nodemailer.createTransport({ host: acc.smtpHost, port, secure: smtpImplicitTLS(port), requireTLS: !smtpImplicitTLS(port),
    auth: { user: acc.user, pass: acc.pass }, tls: { ...TLS } });
  await t.verify();
  t.close();
}

async function summarize(acc, folder, m) {
  const env = m.envelope || {};
  const from = env.from?.[0] || {};
  const hdr = m.headers ? m.headers.toString('utf8') : '';
  const refs = [...new Set(hdr.match(/<[^>\s]+>/g) || [])];
  let text = '';
  if (m.source) {
    try {
      const p = await simpleParser(m.source, { skipHtmlToText: false, skipImageLinks: true, skipTextLinks: true });
      text = (p.text || '').replace(/\[(https?|cid):[^\]]*\]/g, '').replace(/\s+/g, ' ').trim().slice(0, 400);
    } catch { /* avkortet e-post kan feile; da står forhåndsvisningen tom */ }
  }
  return {
    account: acc.id, folder, uid: m.uid,
    subject: env.subject || '(uten emne)',
    from: { name: from.name || '', address: from.address || '' },
    fromAddress: from.address || '',
    to: (env.to || []).map(x => ({ name: x.name || '', address: x.address || '' })),
    date: (env.date || m.internalDate || new Date(0)).getTime?.() || 0,
    seen: m.flags?.has('\\Seen') || false, flagged: m.flags?.has('\\Flagged') || false,
    answered: m.flags?.has('\\Answered') || false,
    messageId: env.messageId || '', inReplyTo: env.inReplyTo || '', references: refs,
    threadId: m.threadId || null, size: m.size || 0,
    preview: text.slice(0, 200), text,
  };
}

function authSummary(v) {
  const s = Array.isArray(v) ? v.join(' ') : typeof v === 'string' ? v : (v?.value || '');
  const pick = k => (s.match(new RegExp(`${k}=(\\w+)`, 'i')) || [])[1]?.toLowerCase() || null;
  return { dmarc: pick('dmarc'), dkim: pick('dkim'), spf: pick('spf') };
}

// 587/25/2525 bruker STARTTLS (kryptering påkrevd); andre porter (465) bruker TLS fra start.
function smtpImplicitTLS(port) { return ![25, 587, 2525].includes(port); }
