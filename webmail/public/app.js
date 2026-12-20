// SentIQ Web – nettleserdelen
'use strict';

const $ = (s, el = document) => el.querySelector(s);
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const store = {
  get: (k, d) => { try { const v = localStorage.getItem(k); return v === null ? d : JSON.parse(v); } catch { return d; } },
  set: (k, v) => localStorage.setItem(k, JSON.stringify(v)),
};

const THEMES = [
  ['ren', 'Ren Mac', ['#f5f6f8', '#ffffff', '#2563eb']],
  ['tett', 'Tett og effektiv', ['#f3f4f6', '#ffffff', '#2563eb']],
  ['mork', 'Mørk', ['#232326', '#1c1c1e', '#0a84ff']],
  ['klassisk', 'Klassisk', ['#eef1f6', '#ffffff', '#2563eb']],
  ['skog', 'Skog', ['#eef5f0', '#ffffff', '#2f7d4f']],
  ['sand', 'Sand', ['#f3ece1', '#fbf8f3', '#b7652a']],
  ['natt', 'Natt', ['#1e1b29', '#17151f', '#8b5cf6']],
  ['outlook', 'Outlook', ['#0f6cbd', '#f5f5f5', '#ffffff']],
];
const PRESETS = {
  'gmail.com': ['imap.gmail.com', 993, 'smtp.gmail.com', 465], 'googlemail.com': ['imap.gmail.com', 993, 'smtp.gmail.com', 465],
  'outlook.com': ['outlook.office365.com', 993, 'smtp-mail.outlook.com', 587], 'hotmail.com': ['outlook.office365.com', 993, 'smtp-mail.outlook.com', 587],
  'live.com': ['outlook.office365.com', 993, 'smtp-mail.outlook.com', 587], 'icloud.com': ['imap.mail.me.com', 993, 'smtp.mail.me.com', 587],
  'me.com': ['imap.mail.me.com', 993, 'smtp.mail.me.com', 587], 'online.no': ['imap.online.no', 993, 'smtp.online.no', 465],
};
const COLORS = ['#2563eb', '#16a34a', '#db2777', '#ea580c', '#7c3aed', '#0891b2', '#ca8a04', '#dc2626'];

const S = {
  version: '', accounts: [], folders: {}, collapsed: new Set(store.get('collapsed', [])),
  view: { a: 'all', f: 'INBOX', unseen: false, title: 'Alle innbokser' },
  items: [], groups: [], selection: new Set(), openKey: null, message: null, search: '',
  threads: store.get('threads', true), knownUids: new Set(), firstLoad: true,
};

// ---------- hjelpere ----------
async function api(method, url, body) {
  const r = await fetch(url, {
    method, credentials: 'same-origin',
    headers: body ? { 'Content-Type': 'application/json', 'X-MailPulse': '1' } : { 'X-MailPulse': '1' },
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await r.json().catch(() => ({}));
  if (r.status === 401 && !url.includes('/login')) { showLogin(); throw new Error('Logget ut'); }
  if (!r.ok) throw new Error(data.error || `Feil ${r.status}`);
  return data;
}
const keyOf = m => `${m.account}|${m.folder}|${m.uid}`;
const parseKey = k => { const [a, f, ...rest] = k.split('|'); return { a, f, u: Number(rest.pop()) }; };
const acctById = id => S.accounts.find(a => a.id === id);
const acctColor = id => acctById(id)?.color || COLORS[Math.max(0, S.accounts.findIndex(a => a.id === id)) % COLORS.length];
function nameColor(s) { let h = 0; for (const c of s || '?') h = (h * 31 + c.charCodeAt(0)) >>> 0; return `hsl(${h % 360} 55% 48%)`; }
function initials(n, a) { const s = (n || a || '?').replace(/["']/g, '').trim(); const p = s.split(/\s+/); return ((p[0]?.[0] || '') + (p.length > 1 ? p[p.length - 1][0] : '')).toUpperCase() || '?'; }
const who = f => f?.name || f?.address || '(ukjent)';
function fmtSize(n) { return n > 1e6 ? `${(n / 1e6).toFixed(1)} MB` : `${Math.max(1, Math.round(n / 1e3))} kB`; }
function fmtTime(ms, long) {
  const d = new Date(ms), now = new Date();
  if (long) return d.toLocaleString('no-NO', { weekday: 'short', day: 'numeric', month: 'long', year: 'numeric', hour: '2-digit', minute: '2-digit' });
  if (d.toDateString() === now.toDateString()) return d.toLocaleTimeString('no-NO', { hour: '2-digit', minute: '2-digit' });
  if (now - d < 6 * 864e5) return d.toLocaleDateString('no-NO', { weekday: 'short' });
  return d.toLocaleDateString('no-NO', { day: 'numeric', month: 'short', year: d.getFullYear() === now.getFullYear() ? undefined : 'numeric' });
}
function dayLabel(ms) {
  const d = new Date(ms), t = new Date(); t.setHours(0, 0, 0, 0);
  const diff = Math.floor((t - new Date(d).setHours(0, 0, 0, 0)) / 864e5);
  if (diff <= 0) return 'I dag'; if (diff === 1) return 'I går'; if (diff < 7) return 'Denne uken';
  if (diff < 31) return 'Denne måneden';
  return d.toLocaleDateString('no-NO', { month: 'long', year: 'numeric' });
}
let toastTimer;
function toast(text, action, onAction, ms = 5000) {
  const t = $('#toast');
  t.innerHTML = `<span>${esc(text)}</span>${action ? `<button>${esc(action)}</button>` : ''}`;
  t.hidden = false;
  if (action) t.querySelector('button').onclick = () => { t.hidden = true; onAction(); };
  clearTimeout(toastTimer); toastTimer = setTimeout(() => { t.hidden = true; }, ms);
}
function fail(e) { if (e.message !== 'Logget ut') toast(e.message); }

// ---------- oppstart og innlogging ----------
document.addEventListener('DOMContentLoaded', async () => {
  applyTheme(store.get('theme', 'ren'));
  document.body.classList.toggle('no-iconrow', !store.get('iconrow', true));
  const started = Date.now();
  let state;
  try { state = await api('GET', '/api/state'); } catch { state = { setup: true, loggedIn: false }; }
  S.version = state.version || '';
  $('#splash-version').textContent = `Versjon ${S.version}`;
  setTimeout(() => { $('#splash').classList.add('fade'); setTimeout(() => $('#splash').remove(), 600); }, Math.max(0, 2200 - (Date.now() - started)));
  if (state.loggedIn) startApp(); else showLogin(state);
});

async function showLogin(state) {
  state = state || await api('GET', '/api/state').catch(() => ({ setup: true }));
  $('#app').hidden = true; $('#login').hidden = false;
  const setup = !state.setup;
  $('#login-intro').textContent = setup
    ? 'Velkommen! Lag et hovedpassord. Det låser opp kontoene dine, og kan ikke gjenopprettes hvis du glemmer det.'
    : 'Skriv hovedpassordet ditt.';
  $('#confirm-row').hidden = !setup; $('#token-row').hidden = !(setup && state.needsToken);
  $('#login-button').textContent = setup ? 'Lag hovedpassord' : 'Logg inn';
  $('#login-password').autocomplete = setup ? 'new-password' : 'current-password';
  $('#login-password').value = ''; $('#login-password').focus();
  $('#login-form').onsubmit = async e => {
    e.preventDefault(); $('#login-error').textContent = '';
    const pw = $('#login-password').value;
    try {
      if (setup) {
        if (pw !== $('#login-confirm').value) throw new Error('Passordene er ikke like');
        await api('POST', '/api/setup', { password: pw, token: $('#login-token').value });
      } else await api('POST', '/api/login', { password: pw });
      $('#login').hidden = true; startApp();
    } catch (err) { $('#login-error').textContent = err.message; }
  };
}

let refreshTimer;
async function startApp() {
  $('#app').hidden = false; $('#login').hidden = true;
  setView('list');
  bindUI();
  S.accounts = await api('GET', '/api/accounts');
  if (!S.accounts.length) { renderSidebar(); $('#list').innerHTML = '<div class="listinfo">Ingen kontoer ennå.</div>'; openAccountForm(); return; }
  if (S.accounts.length === 1) S.view = { a: S.accounts[0].id, f: 'INBOX', title: 'Innboks' };
  await loadFolders();
  await loadList();
  clearInterval(refreshTimer);
  refreshTimer = setInterval(() => { if (!document.hidden) { loadList(true); loadFolders(true); } }, 60_000);
}

// ---------- sidepanel ----------
async function loadFolders(quiet) {
  await Promise.all(S.accounts.map(async a => {
    try { S.folders[a.id] = await api('GET', `/api/folders?a=${encodeURIComponent(a.id)}${quiet ? '&refresh=1' : ''}`); } catch (e) { if (!quiet) toast(`${a.email}: ${e.message}`); S.folders[a.id] ||= []; }
  }));
  renderSidebar();
}

const FOLDER_ICON = { '\\Inbox': '📥', '\\Sent': '📤', '\\Drafts': '📝', '\\Trash': '🗑', '\\Junk': '⛔', '\\Archive': '🗄', '\\All': '🗂', '\\Flagged': '⭐' };
const FOLDER_ORDER = ['INBOX', '\\Drafts', '\\Sent', '\\Archive', '\\All', '\\Flagged', '\\Junk', '\\Trash'];
function folderName(f) {
  if (f.path === 'INBOX') return 'Innboks';
  const map = { '\\Sent': 'Sendt', '\\Drafts': 'Utkast', '\\Trash': 'Papirkurv', '\\Junk': 'Søppelpost', '\\Archive': 'Arkiv', '\\All': 'Alle e-poster', '\\Flagged': 'Med stjerne' };
  return map[f.specialUse] || f.name;
}
function sortedFolders(list) {
  const rank = f => { const i = FOLDER_ORDER.indexOf(f.path === 'INBOX' ? 'INBOX' : f.specialUse); return i < 0 ? 99 : i; };
  return [...list].sort((a, b) => rank(a) - rank(b) || a.path.localeCompare(b.path, 'no'));
}

function renderSidebar() {
  const sb = $('#sidebar');
  const totalUnseen = S.accounts.reduce((n, a) => n + ((S.folders[a.id] || []).find(f => f.path === 'INBOX')?.unseen || 0), 0);
  let h = '';
  if (S.accounts.length > 1) {
    h += `<div class="group">
      <div class="folder ${S.view.a === 'all' && !S.view.unseen ? 'active' : ''}" data-a="all" data-f="INBOX"><span class="fi">📥</span>Alle innbokser${totalUnseen ? `<span class="count">${totalUnseen}</span>` : ''}</div>
      <div class="folder ${S.view.a === 'all' && S.view.unseen ? 'active' : ''}" data-a="all" data-f="INBOX" data-unseen="1"><span class="fi">●</span>Alle uleste</div></div>`;
  }
  for (const a of S.accounts) {
    const col = S.collapsed.has(a.id);
    h += `<div class="group"><div class="acct ${col ? 'collapsed' : ''}" data-acct="${esc(a.id)}"><span class="dot" style="background:${acctColor(a.id)}"></span>${esc(a.name || a.email)}<span class="chev">▾</span></div>`;
    if (!col) {
      for (const f of sortedFolders(S.folders[a.id] || [])) {
        const depth = f.delimiter && f.specialUse == null && f.path !== 'INBOX' ? f.path.split(f.delimiter).length - 1 : 0;
        const active = S.view.a === a.id && S.view.f === f.path;
        h += `<div class="folder ${active ? 'active' : ''}" data-a="${esc(a.id)}" data-f="${esc(f.path)}" style="padding-left:${8 + depth * 14}px">
          <span class="fi">${f.path === 'INBOX' ? '📥' : FOLDER_ICON[f.specialUse] || '📁'}</span>${esc(folderName(f))}
          ${f.unseen && f.specialUse !== '\\Junk' && f.specialUse !== '\\Trash' ? `<span class="count">${f.unseen}</span>` : ''}</div>`;
      }
    }
    h += '</div>';
  }
  h += '<div class="add" id="add-account">＋ Legg til konto</div>';
  sb.innerHTML = h;
  updateTitleBadge(totalUnseen);
}
function updateTitleBadge(n) { document.title = n ? `(${n}) SentIQ Web` : 'SentIQ Web'; }

// ---------- liste ----------
async function loadList(quiet) {
  const v = S.view;
  if (!quiet) { $('#list').innerHTML = '<div class="listinfo">Henter …</div>'; }
  $('#folder-title').textContent = v.title;
  const qs = new URLSearchParams({ a: v.a, f: v.f, limit: '80' });
  if (v.unseen) qs.set('unseen', '1');
  if (S.search) qs.set('q', S.search);
  try {
    const r = await api('GET', `/api/messages?${qs}`);
    notifyNew(r.items);
    S.items = r.items;
    if (r.spamMoved) toast(`${r.spamMoved} e-post${r.spamMoved > 1 ? 'er' : ''} flyttet til søppelpost`);
    if (r.errors?.length && !quiet) toast(r.errors[0]);
    buildGroups(); renderList();
  } catch (e) { if (!quiet) { $('#list').innerHTML = `<div class="listinfo">${esc(e.message)}</div>`; } }
}

function normSubject(s) { return (s || '').replace(/^\s*((re|sv|fw|fwd|vs|aw|wg)\s*(\[\d+\])?\s*:\s*)+/i, '').trim().toLowerCase(); }
function buildGroups() {
  const items = [...S.items].sort((a, b) => b.date - a.date);
  if (!S.threads) { S.groups = items.map(m => ({ rep: m, items: [m] })); return; }
  const byId = new Map(), groups = [], idx = new Map();
  for (const m of items) if (m.messageId) byId.set(m.messageId, m);
  const rootOf = m => {
    if (m.threadId) return `${m.account}|t|${m.threadId}`;
    const refs = [...(m.references || []), m.inReplyTo].filter(Boolean);
    const first = refs[0] || m.messageId;
    return `${m.account}|r|${first || m.uid}`;
  };
  const subjIdx = new Map();
  for (const m of items) {
    let k = rootOf(m);
    if (!idx.has(k) && /^\s*(re|sv|aw)\s*:/i.test(m.subject)) {
      const sk = `${m.account}|${normSubject(m.subject)}`;
      if (subjIdx.has(sk)) k = subjIdx.get(sk);
    }
    if (!idx.has(k)) { idx.set(k, { rep: m, items: [] }); groups.push(idx.get(k)); }
    idx.get(k).items.push(m);
    subjIdx.set(`${m.account}|${normSubject(m.subject)}`, k);
    if (m.messageId) idx.set(`${m.account}|r|${m.messageId}`, idx.get(k));
  }
  // e-poster som er referert av svar senere i lista hører til samme samtale
  S.groups = groups;
}

function filterLocal(g) {
  const q = $('#search').value.trim().toLowerCase();
  if (!q || S.search) return true;
  return g.items.some(m => `${m.subject} ${m.from.name} ${m.from.address} ${m.preview}`.toLowerCase().includes(q));
}

function renderList() {
  const list = $('#list');
  const groups = S.groups.filter(filterLocal);
  if (!groups.length) { list.innerHTML = `<div class="listinfo">${S.search ? 'Ingen treff' : 'Ingen e-post her'}</div>`; return; }
  let h = '', lastDay = '';
  const multi = S.view.a === 'all';
  for (const g of groups) {
    const m = g.rep, day = dayLabel(m.date);
    if (day !== lastDay) { h += `<div class="dayhead">${esc(day)}</div>`; lastDay = day; }
    const unseen = g.items.some(x => !x.seen), flagged = g.items.some(x => x.flagged);
    const k = keyOf(m);
    const sel = g.items.some(x => S.selection.has(keyOf(x)));
    const sentFolder = /sent|sendt/i.test(m.folder);
    const person = sentFolder ? (m.to[0] || m.from) : m.from;
    h += `<div class="row ${unseen ? 'unseen' : ''} ${sel ? 'selected' : ''}" data-key="${esc(k)}" draggable="true">
      <div class="avatar" style="background:${nameColor(person.address || person.name)}">${esc(initials(person.name, person.address))}</div>
      <div class="body">
        <div class="line1">${multi ? `<span class="acctdot" style="background:${acctColor(m.account)}"></span>` : ''}
          <span class="who">${sentFolder ? 'Til: ' : ''}${esc(who(person))}</span>
          ${g.items.length > 1 ? `<span class="badge">${g.items.length}</span>` : ''}
          ${flagged ? '<span class="star">★</span>' : ''}
          ${g.items.some(x => x.answered) ? '<span class="muted" title="Besvart">↩</span>' : ''}
          <span class="when">${esc(fmtTime(m.date))}</span></div>
        <div class="subj">${esc(m.subject)}</div>
        <div class="preview">${esc(m.preview)}</div>
      </div></div>`;
  }
  list.innerHTML = h;
}

const groupOfKey = k => S.groups.find(g => g.items.some(m => keyOf(m) === k));
function selectedItems() {
  const out = [];
  for (const g of S.groups) if (g.items.some(m => S.selection.has(keyOf(m)))) out.push(...(S.threads ? g.items : g.items.filter(m => S.selection.has(keyOf(m)))));
  return out;
}

// ---------- lesing ----------
async function openMessage(k) {
  S.openKey = k;
  const { a, f, u } = parseKey(k);
  const reader = $('#reader');
  reader.innerHTML = '<div class="empty">Henter …</div>';
  setView('read');
  try {
    const m = await api('GET', `/api/message?a=${encodeURIComponent(a)}&f=${encodeURIComponent(f)}&u=${u}`);
    if (S.openKey !== k) return;
    S.message = m;
    const item = S.items.find(x => keyOf(x) === k);
    if (item && !item.seen) { item.seen = true; renderList(); bumpUnseen(a, f, -1); }
    renderReader(m, k);
  } catch (e) { reader.innerHTML = `<div class="empty">${esc(e.message)}</div>`; }
}
function bumpUnseen(a, f, d) {
  const fo = (S.folders[a] || []).find(x => x.path === f);
  if (fo) { fo.unseen = Math.max(0, fo.unseen + d); renderSidebar(); }
}

function imagePolicy(m) {
  const p = store.get('images', { all: false, senders: [], domains: [] });
  const addr = (m.from.address || '').toLowerCase();
  return p.all || p.senders.includes(addr) || p.domains.includes(addr.split('@')[1]);
}

function renderReader(m, k) {
  const g = groupOfKey(k);
  const acc = acctById(m.account);
  const isJunk = (S.folders[m.account] || []).find(f => f.path === m.folder)?.specialUse === '\\Junk';
  const auth = m.auth || {};
  let safety = '';
  if (auth.dmarc === 'pass' || (auth.dkim === 'pass' && auth.spf === 'pass')) safety = '<span class="safety ok" title="DMARC/DKIM bekreftet">✓ Bekreftet avsender</span>';
  else if (auth.dmarc === 'fail') safety = '<span class="safety bad" title="DMARC feilet">⚠ Kan være forfalsket</span>';
  else if (auth.dkim === 'fail' || auth.spf === 'fail') safety = '<span class="safety warn">Ikke bekreftet</span>';
  const remote = m.html && /(src|background)\s*=\s*["']?\s*(https?:)?\/\/|url\(\s*["']?\s*(https?:)?\/\//i.test(m.html);
  const allowImg = imagePolicy(m) || S.imgOnce === k;
  const others = g && g.items.length > 1 ? [...g.items].sort((x, y) => x.date - y.date) : [];
  const recips = [...m.to, ...m.cc].map(x => esc(x.name || x.address)).join(', ');
  $('#reader').innerHTML = `
    <div class="thread">
      <button class="icon only-mobile" id="btn-back-list" title="Tilbake">‹</button>
      <h1>${esc(m.subject)}</h1>
      ${others.length ? `<div class="thread-list">${others.map(x => `<div class="ti ${keyOf(x) === k ? 'current' : ''}" data-key="${esc(keyOf(x))}">
        <b>${esc(who(x.from))}</b><span class="p">${esc(x.preview)}</span><span class="muted">${esc(fmtTime(x.date))}</span></div>`).join('')}</div>` : ''}
    </div>
    ${isJunk ? '<div class="junkbanner">⛔ Denne e-posten ligger i søppelpost. <button class="ghost" data-act="notspam">Ikke spam</button></div>' : ''}
    <article class="mail">
      <div class="mail-head">
        <div class="avatar" style="background:${nameColor(m.from.address || m.from.name)}">${esc(initials(m.from.name, m.from.address))}</div>
        <div class="meta">
          <div class="from">${esc(m.from.name || m.from.address)} <span class="addr">&lt;${esc(m.from.address)}&gt;</span></div>
          <div class="muted">Til: ${recips || '–'}</div>
          <div class="muted">${esc(fmtTime(m.date, true))}${S.accounts.length > 1 ? ` · <span style="color:${acctColor(m.account)}">●</span> ${esc(acc?.email || '')}` : ''}</div>
        </div>
        ${safety}
      </div>
      <div class="mail-actions">
        <button data-act="reply" title="Svar (r)">↩ Svar</button>
        <button data-act="replyAll" title="Svar alle (Shift+r)">⇇ Svar alle</button>
        <button data-act="forward" title="Videresend (f)">↪ Videresend</button>
        <span class="spacer"></span>
        <button class="ic" data-act="archive" title="Arkiver">🗄</button>
        <button class="ic" data-act="delete" title="Slett">🗑</button>
        <button class="ic" data-act="${isJunk ? 'notspam' : 'spam'}" title="${isJunk ? 'Ikke spam' : 'Søppelpost'}">${isJunk ? '✓' : '⛔'}</button>
        <button class="ic" data-act="move" title="Flytt til mappe">📁</button>
        <button class="ic" data-act="toggleSeen" title="Merk som ulest">✉</button>
        <button class="ic" data-act="toggleFlag" title="Stjerne">☆</button>
      </div>
      ${remote && !allowImg ? `<div class="imgbar">🖼 Bilder er ikke lastet ned (beskytter mot sporing).
        <button data-img="once">Last ned</button><button data-img="sender">Alltid fra avsender</button><button data-img="domain">Alltid fra @${esc((m.from.address || '').split('@')[1] || '')}</button></div>` : ''}
      <div class="mail-body">${m.html ? '<iframe sandbox="allow-same-origin allow-popups allow-popups-to-escape-sandbox" referrerpolicy="no-referrer"></iframe>' : `<pre>${linkify(esc(m.text))}</pre>`}</div>
      ${m.attachments.length ? `<div class="attachments">${m.attachments.map(at => {
        const href = `/api/attachment?a=${encodeURIComponent(m.account)}&f=${encodeURIComponent(m.folder)}&u=${m.uid}&i=${at.index}`;
        return `<a href="${esc(href)}" download="${esc(at.filename)}" title="Last ned">📎 ${esc(at.filename)} <span class="sz">${fmtSize(at.size)}</span></a>`;
      }).join('')}</div>` : ''}
    </article>
    <div class="quick"><textarea id="quick-text" placeholder="Rask svar til ${esc(who(m.from))} …"></textarea><button class="primary" id="quick-send">Send</button></div>`;
  if (m.html) {
    const frame = $('#reader iframe');
    const csp = `default-src 'none'; style-src 'unsafe-inline'; img-src data: ${allowImg ? 'https: http:' : ''}; font-src data:`;
    const dark = ['mork', 'natt'].includes(document.body.dataset.theme);
    frame.srcdoc = `<!DOCTYPE html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="${csp}"><base target="_blank">
      <style>body{margin:16px;font:14px -apple-system,Segoe UI,sans-serif;color:#1d1f23;word-wrap:break-word;overflow-wrap:anywhere}img{max-width:100%;height:auto}table{max-width:100%}</style></head><body>${m.html}</body></html>`;
    frame.addEventListener('load', () => {
      const fit = () => { try { frame.style.height = `${frame.contentDocument.documentElement.scrollHeight + 4}px`; } catch { frame.style.height = '70vh'; } };
      fit(); setTimeout(fit, 400); setTimeout(fit, 1500);
    });
    if (dark) frame.style.background = '#fff';
  }
  $('#btn-back-list')?.addEventListener('click', () => setView('list'));
  $('#quick-send').onclick = async () => {
    const text = $('#quick-text').value.trim(); if (!text) return;
    const d = replyDraft(m, false); d.text = `${text}\n\n${d.text}`;
    queueSend(d, () => { $('#quick-text').value = ''; });
  };
  $('#reader').querySelectorAll('.mail-actions [data-act]').forEach(b => b.onclick = () => {
    if (b.dataset.act === 'move') { const r = b.getBoundingClientRect(); return moveMenu(targets(), r.left, r.bottom + 4); }
    doAction(b.dataset.act);
  });
  $('#reader').querySelectorAll('.ti').forEach(el => el.onclick = () => openMessage(el.dataset.key));
  $('#reader').querySelectorAll('[data-img]').forEach(b => b.onclick = () => {
    const p = store.get('images', { all: false, senders: [], domains: [] });
    const addr = (m.from.address || '').toLowerCase();
    if (b.dataset.img === 'sender') p.senders.push(addr);
    if (b.dataset.img === 'domain') p.domains.push(addr.split('@')[1]);
    if (b.dataset.img === 'once') S.imgOnce = k;
    store.set('images', p); renderReader(m, k);
  });
  $('#reader').querySelector('[data-act="notspam"]')?.addEventListener('click', () => doAction('notspam'));
}
function linkify(s) { return s.replace(/(https?:\/\/[^\s<&]+)/g, '<a href="$1" target="_blank" rel="noopener noreferrer">$1</a>'); }

// ---------- handlinger ----------
function targets() {
  const sel = selectedItems();
  if (sel.length) return sel;
  if (S.openKey) { const it = S.items.find(x => keyOf(x) === S.openKey); return it ? [it] : []; }
  return [];
}
async function doAction(op, to) {
  const items = targets();
  if (['reply', 'replyAll', 'forward'].includes(op)) { if (S.message) openCompose(op === 'forward' ? await forwardDraft(S.message) : replyDraft(S.message, op === 'replyAll')); return; }
  if (op === 'refresh') { await loadFolders(true); return loadList(); }
  if (!items.length) return toast('Velg en e-post først');
  if (op === 'toggleSeen') op = items.some(x => !x.seen) ? 'seen' : 'unseen';
  if (op === 'toggleFlag') op = items.some(x => !x.flagged) ? 'flag' : 'unflag';
  if (op === 'move' && !to) return moveMenu(items);
  const body = { op, to, items: items.map(m => ({ a: m.account, f: m.folder, u: m.uid })) };
  try {
    await api('POST', '/api/action', body);
    if (['seen', 'unseen', 'flag', 'unflag'].includes(op)) {
      for (const m of items) { if (op === 'seen') m.seen = true; if (op === 'unseen') m.seen = false; if (op === 'flag') m.flagged = true; if (op === 'unflag') m.flagged = false; }
      renderList(); loadFolders(true);
    } else {
      const gone = new Set(items.map(keyOf));
      S.items = S.items.filter(m => !gone.has(keyOf(m)));
      S.selection.clear();
      if (gone.has(S.openKey)) { S.openKey = null; $('#reader').innerHTML = '<div class="empty">Velg en e-post</div>'; setView('list'); }
      buildGroups(); renderList(); loadFolders(true);
      const label = { delete: 'Slettet', archive: 'Arkivert', spam: 'Flyttet til søppelpost', notspam: 'Flyttet til innboksen', move: 'Flyttet' }[op];
      toast(`${label} (${items.length})`);
    }
  } catch (e) { fail(e); }
}

function moveMenu(items, x, y) {
  const accts = new Set(items.map(m => m.account));
  if (accts.size > 1) return toast('Velg e-poster fra én konto for å flytte');
  const a = [...accts][0];
  const fs = sortedFolders(S.folders[a] || []).filter(f => f.path !== items[0].folder);
  const r = $('#iconrow [data-act="move"]').getBoundingClientRect();
  const hidden = !r.width;
  showMenu(x ?? (hidden ? innerWidth / 2 - 100 : r.left), y ?? (hidden ? 80 : r.bottom + 4), fs.map(f => [folderName(f), () => doAction('move', f.path)]));
}

let menuEl;
function showMenu(x, y, entries) {
  menuEl?.remove();
  menuEl = document.createElement('div'); menuEl.className = 'menu';
  for (const e of entries) {
    if (!e) { menuEl.appendChild(document.createElement('hr')); continue; }
    const b = document.createElement('button'); b.textContent = e[0];
    b.onclick = () => { menuEl.remove(); e[1](); }; menuEl.appendChild(b);
  }
  document.body.appendChild(menuEl);
  const w = menuEl.offsetWidth, h = menuEl.offsetHeight;
  menuEl.style.left = `${Math.min(x, innerWidth - w - 8)}px`; menuEl.style.top = `${Math.min(y, innerHeight - h - 8)}px`;
  setTimeout(() => document.addEventListener('click', () => menuEl?.remove(), { once: true }), 0);
}

// ---------- skrive ----------
function quote(m) {
  const head = `${fmtTime(m.date, true)} skrev ${who(m.from)} <${m.from.address}>:`;
  const body = (m.text || '').split('\n').map(l => `> ${l}`).join('\n');
  return `\n\n${head}\n${body}`;
}
function replyDraft(m, all) {
  const acc = acctById(m.account);
  const mine = new Set(S.accounts.map(a => a.email.toLowerCase()));
  const fmt = x => (x.name ? `"${x.name.replace(/"/g, '')}" <${x.address}>` : x.address);
  const to = (m.replyTo?.length ? m.replyTo : [m.from]).map(fmt);
  const cc = all ? [...m.to, ...m.cc].filter(x => !mine.has((x.address || '').toLowerCase())).map(fmt) : [];
  return {
    from: acc?.id, to: to.join(', '), cc: cc.join(', '),
    subject: /^\s*(re|sv)\s*:/i.test(m.subject) ? m.subject : `Sv: ${m.subject}`,
    text: sig(acc) + quote(m), inReplyTo: m.messageId, references: [...(m.references || []), m.messageId].filter(Boolean),
    replyTo: { f: m.folder, u: m.uid },
  };
}
async function forwardDraft(m) {
  const acc = acctById(m.account);
  const attachments = [];
  for (const at of m.attachments) {
    const r = await fetch(`/api/attachment?a=${encodeURIComponent(m.account)}&f=${encodeURIComponent(m.folder)}&u=${m.uid}&i=${at.index}`, { credentials: 'same-origin' });
    attachments.push({ filename: at.filename, contentType: at.contentType, size: at.size, data: await blobToB64(await r.blob()) });
  }
  const hdr = `\n\n---------- Videresendt e-post ----------\nFra: ${who(m.from)} <${m.from.address}>\nDato: ${fmtTime(m.date, true)}\nEmne: ${m.subject}\nTil: ${m.to.map(x => x.address).join(', ')}\n\n`;
  return { from: acc?.id, to: '', subject: /^\s*(fwd|vs)\s*:/i.test(m.subject) ? m.subject : `Vs: ${m.subject}`, text: sig(acc) + hdr + (m.text || ''), attachments };
}
const sig = acc => (acc?.signature ? `\n\n-- \n${acc.signature}` : '');
function blobToB64(blob) {
  return new Promise((res, rej) => { const r = new FileReader(); r.onload = () => res(String(r.result).split(',')[1] || ''); r.onerror = rej; r.readAsDataURL(blob); });
}

function openCompose(d = {}) {
  if (!S.accounts.length) return openAccountForm();
  d = Object.assign({ from: S.view.a !== 'all' ? S.view.a : S.accounts[0].id, to: '', cc: '', subject: '', text: '', attachments: [] }, d);
  if (!d.text && !d.inReplyTo) d.text = sig(acctById(d.from));
  const dlg = $('#dialog');
  dlg.innerHTML = `<form method="dialog" class="compose">
    <div class="dlg-head"><h2>${d.inReplyTo ? 'Svar' : 'Ny e-post'}</h2><button class="icon" value="cancel" title="Lukk">✕</button></div>
    <div class="dlg-body form">
      <label>Fra<select name="from">${S.accounts.map(a => `<option value="${esc(a.id)}" ${a.id === d.from ? 'selected' : ''}>${esc(a.name ? `${a.name} <${a.email}>` : a.email)}</option>`).join('')}</select></label>
      <label>Til<input name="to" value="${esc(d.to)}" placeholder="navn@eksempel.no, …" required></label>
      <label>Kopi<input name="cc" value="${esc(d.cc || '')}"></label>
      <label>Blindkopi<input name="bcc" value=""></label>
      <label>Emne<input name="subject" value="${esc(d.subject)}"></label>
      <textarea name="text">${esc(d.text)}</textarea>
      <div class="att"></div>
    </div>
    <div class="dlg-foot"><label class="ghost" style="cursor:pointer">📎 Legg ved<input type="file" multiple hidden></label><span class="spacer"></span>
      <button class="ghost" value="cancel">Avbryt</button><button class="primary" value="send" id="send-btn">Send</button></div></form>`;
  const form = dlg.querySelector('form');
  const atts = [...(d.attachments || [])];
  const drawAtts = () => { form.querySelector('.att').innerHTML = atts.map((a, i) => `<span>📎 ${esc(a.filename)} (${fmtSize(a.size || a.data.length * 0.75)}) <a href="#" data-i="${i}">✕</a></span>`).join(''); };
  form.querySelector('.att').onclick = e => { if (e.target.dataset.i) { e.preventDefault(); atts.splice(Number(e.target.dataset.i), 1); drawAtts(); } };
  const addFiles = async files => {
    for (const f of files) {
      const total = atts.reduce((n, a) => n + (a.size || 0), 0) + f.size;
      if (total > 18e6) { toast('Vedleggene kan til sammen være maks 18 MB'); break; }
      atts.push({ filename: f.name, contentType: f.type || 'application/octet-stream', size: f.size, data: await blobToB64(f) });
    }
    drawAtts();
  };
  form.querySelector('input[type=file]').onchange = e => addFiles(e.target.files);
  form.ondragover = e => e.preventDefault();
  form.ondrop = e => { e.preventDefault(); addFiles(e.dataTransfer.files); };
  drawAtts();
  form.onsubmit = e => {
    if (e.submitter?.value !== 'send') return;
    e.preventDefault();
    const fd = new FormData(form);
    const out = Object.assign({}, d, Object.fromEntries(['from', 'to', 'cc', 'bcc', 'subject', 'text'].map(k => [k, String(fd.get(k) || '')])), { attachments: atts });
    if (!out.to.trim()) return toast('Skriv inn en mottaker');
    dlg.close();
    queueSend(out);
  };
  dlg.showModal();
  (d.to ? form.text : form.to).focus();
}

// Angre sending: e-posten venter noen sekunder før den sendes.
function queueSend(d, onSent) {
  const delay = store.get('undoSend', 10);
  let cancelled = false;
  const go = async () => {
    if (cancelled) return;
    try { await api('POST', '/api/send', d); toast('E-posten er sendt'); onSent?.(); } catch (e) { toast(`Ikke sendt: ${e.message}`); openCompose(d); }
  };
  if (!delay) return go();
  const t = setTimeout(go, delay * 1000);
  toast(`Sender om ${delay} sekunder …`, 'Angre', () => { cancelled = true; clearTimeout(t); openCompose(d); }, delay * 1000);
}

// ---------- kontoer og innstillinger ----------
function openAccountForm(acc) {
  const dlg = $('#dialog');
  const a = acc || { name: '', email: '', imapHost: '', imapPort: 993, smtpHost: '', smtpPort: 465, user: '', signature: '' };
  dlg.innerHTML = `<form method="dialog">
    <div class="dlg-head"><h2>${acc ? 'Endre konto' : 'Legg til konto'}</h2><button class="icon" value="cancel">✕</button></div>
    <div class="dlg-body form">
      <p class="muted" style="margin:0">For Gmail, iCloud og Outlook må du bruke et <b>app-passord</b>, ikke det vanlige passordet. Passordet lagres kryptert.</p>
      <label>Navn (vises for mottakere)<input name="name" value="${esc(a.name)}"></label>
      <label>E-postadresse<input name="email" type="email" value="${esc(a.email)}" required></label>
      <label>Brukernavn (ofte samme som e-post)<input name="user" value="${esc(a.user)}"></label>
      <label>${acc ? 'Nytt app-passord (tomt = behold)' : 'App-passord'}<input name="pass" type="password" autocomplete="new-password" ${acc ? '' : 'required'}></label>
      <div class="two"><label>IMAP-server<input name="imapHost" value="${esc(a.imapHost)}" required></label><label>Port<input name="imapPort" type="number" value="${a.imapPort}"></label></div>
      <div class="two"><label>SMTP-server<input name="smtpHost" value="${esc(a.smtpHost)}" required></label><label>Port<input name="smtpPort" type="number" value="${a.smtpPort}"></label></div>
      <label>Signatur<textarea name="signature" rows="3">${esc(a.signature)}</textarea></label>
      <p class="error" id="acct-error"></p>
    </div>
    <div class="dlg-foot"><button class="ghost" value="cancel">Avbryt</button><button class="primary" value="save">Lagre og test</button></div></form>`;
  const form = dlg.querySelector('form');
  form.email.oninput = () => {
    const dom = form.email.value.split('@')[1]?.toLowerCase();
    let p = PRESETS[dom];
    if (!p && dom && /\./.test(dom) && !form.imapHost.dataset.touched) p = [`imap.domeneshop.no`, 993, `smtp.domeneshop.no`, 587];
    if (p && !form.imapHost.dataset.touched) { [form.imapHost.value, form.imapPort.value, form.smtpHost.value, form.smtpPort.value] = p; }
    if (!form.user.dataset.touched) form.user.value = form.email.value;
  };
  form.imapHost.oninput = () => { form.imapHost.dataset.touched = '1'; };
  form.user.oninput = () => { form.user.dataset.touched = '1'; };
  form.onsubmit = async e => {
    if (e.submitter?.value !== 'save') return;
    e.preventDefault();
    const btn = e.submitter; btn.disabled = true; btn.textContent = 'Tester tilkobling …';
    try {
      const body = Object.fromEntries(new FormData(form)); if (acc) body.id = acc.id;
      await api('POST', '/api/accounts', body);
      dlg.close();
      S.accounts = await api('GET', '/api/accounts');
      await loadFolders(); await loadList();
      toast('Kontoen er lagret');
    } catch (err) { $('#acct-error').textContent = err.message; btn.disabled = false; btn.textContent = 'Lagre og test'; }
  };
  dlg.showModal();
}

async function openSettings(tab = 'utseende') {
  const dlg = $('#dialog');
  const tabs = [['utseende', 'Utseende'], ['kontoer', 'Kontoer'], ['spam', 'Spam'], ['lesing', 'Lesing og sending'], ['sikkerhet', 'Sikkerhet'], ['om', 'Om']];
  let body = '';
  if (tab === 'utseende') {
    const cur = document.body.dataset.theme;
    body = `<div class="themes">${THEMES.map(([id, n, c]) => `<button data-theme="${id}" class="${id === cur ? 'on' : ''}"><div class="sw">${c.map(x => `<i style="background:${x}"></i>`).join('')}</div><div class="nm">${esc(n)}</div></button>`).join('')}</div>
      <p><label><input type="checkbox" id="set-iconrow" ${store.get('iconrow', true) ? 'checked' : ''}> Vis ikonrad øverst</label></p>
      <p><label><input type="checkbox" id="set-threads" ${S.threads ? 'checked' : ''}> Samtalevisning (grupper svar sammen)</label></p>`;
  } else if (tab === 'kontoer') {
    body = `<div class="acctlist">${S.accounts.map(a => `<div class="a"><span class="dot" style="display:inline-block;width:10px;height:10px;border-radius:50%;background:${acctColor(a.id)}"></span><div><b>${esc(a.name || a.email)}</b><br><span class="muted">${esc(a.email)} · ${esc(a.imapHost)}</span></div>
      <button class="ghost" data-edit="${esc(a.id)}">Endre</button><button class="ghost danger" data-del="${esc(a.id)}">Fjern</button></div>`).join('')}</div>
      <p><button class="primary" id="set-add">＋ Legg til konto</button></p>`;
  } else if (tab === 'spam') {
    const sp = await api('GET', '/api/spam');
    body = `<p class="muted">Spamfilteret lærer på din egen server, uten sky-AI. Det lærer når du flytter e-post til eller fra søppelpost.</p>
      <p><label><input type="checkbox" id="spam-auto" ${sp.auto ? 'checked' : ''}> Flytt spam automatisk til søppelpost</label></p>
      <p><label>Nivå <select id="spam-level"><option value="0">Forsiktig</option><option value="1">Normal</option><option value="2">Streng</option></select></label></p>
      <p>Trent på ${sp.trained.spam} spam og ${sp.trained.ham} vanlige e-poster. <button class="ghost" id="spam-train">Tren på eksisterende e-post</button></p>
      <div class="form"><label>Alltid tillat (adresser eller domener, én per linje)<textarea id="spam-allowed" rows="4">${esc(sp.allowed.join('\n'))}</textarea></label>
      <label>Alltid blokker<textarea id="spam-blocked" rows="4">${esc(sp.blocked.join('\n'))}</textarea></label>
      <p><button class="primary" id="spam-save">Lagre</button></p></div>`;
    setTimeout(() => { $('#spam-level').value = String(sp.level); });
  } else if (tab === 'lesing') {
    const img = store.get('images', { all: false, senders: [], domains: [] });
    body = `<p><label><input type="checkbox" id="img-all" ${img.all ? 'checked' : ''}> Last alltid ned bilder (gir avsendere mulighet til å se at du har åpnet e-posten)</label></p>
      <p class="muted">Tillatte avsendere: ${img.senders.length}, domener: ${img.domains.length}. <button class="ghost" id="img-reset">Nullstill</button></p>
      <p><label>Angre sending <select id="undo-send">${[0, 5, 10, 20, 30].map(n => `<option value="${n}" ${store.get('undoSend', 10) === n ? 'selected' : ''}>${n ? `${n} sekunder` : 'Av'}</option>`).join('')}</select></label></p>
      <p><label><input type="checkbox" id="set-notify" ${store.get('notify', false) ? 'checked' : ''}> Varsle om ny e-post (mens fanen er åpen)</label></p>`;
  } else if (tab === 'sikkerhet') {
    body = `<div class="form"><p class="muted" style="margin:0">Hovedpassordet krypterer kontoene og app-passordene dine på serveren.</p>
      <label>Nåværende hovedpassord<input type="password" id="pw-old" autocomplete="current-password"></label>
      <label>Nytt hovedpassord (minst 10 tegn)<input type="password" id="pw-new" autocomplete="new-password"></label>
      <p><button class="primary" id="pw-save">Bytt passord</button> <button class="ghost" id="logout">Logg ut</button></p></div>`;
  } else {
    body = `<div style="text-align:center"><img src="icon.png" width="96" alt=""><h2>SentIQ Web</h2><p>Versjon ${esc(S.version)}</p><p>Utviklet av: Grøtbekklia AS</p></div>`;
  }
  dlg.innerHTML = `<form method="dialog"><div class="dlg-head"><h2>Innstillinger</h2><button class="icon" value="cancel">✕</button></div>
    <div class="dlg-body"><div class="tabs">${tabs.map(([id, n]) => `<button type="button" data-tab="${id}" class="${id === tab ? 'on' : ''}">${n}</button>`).join('')}</div>${body}</div></form>`;
  const q = s => dlg.querySelector(s);
  dlg.querySelectorAll('[data-tab]').forEach(b => b.onclick = () => openSettings(b.dataset.tab));
  dlg.querySelectorAll('[data-theme]').forEach(b => b.onclick = () => { applyTheme(b.dataset.theme); store.set('theme', b.dataset.theme); openSettings('utseende'); });
  q('#set-iconrow')?.addEventListener('change', e => { store.set('iconrow', e.target.checked); document.body.classList.toggle('no-iconrow', !e.target.checked); });
  q('#set-threads')?.addEventListener('change', e => { S.threads = e.target.checked; store.set('threads', S.threads); buildGroups(); renderList(); });
  q('#set-add')?.addEventListener('click', () => openAccountForm());
  dlg.querySelectorAll('[data-edit]').forEach(b => b.onclick = () => openAccountForm(acctById(b.dataset.edit)));
  dlg.querySelectorAll('[data-del]').forEach(b => b.onclick = async () => {
    const a = acctById(b.dataset.del);
    if (!confirm(`Fjerne ${a.email} fra SentIQ Web? E-posten på serveren blir ikke slettet.`)) return;
    await api('DELETE', `/api/accounts/${encodeURIComponent(a.id)}`);
    S.accounts = S.accounts.filter(x => x.id !== a.id); delete S.folders[a.id];
    if (S.view.a === a.id) S.view = { a: 'all', f: 'INBOX', title: 'Alle innbokser' };
    renderSidebar(); loadList(); openSettings('kontoer');
  });
  q('#spam-save')?.addEventListener('click', async () => {
    const lines = id => q(id).value.split('\n').map(s => s.trim()).filter(Boolean);
    await api('POST', '/api/spam', { auto: q('#spam-auto').checked, level: Number(q('#spam-level').value), allowed: lines('#spam-allowed'), blocked: lines('#spam-blocked') }).catch(fail);
    toast('Lagret');
  });
  q('#spam-train')?.addEventListener('click', async e => {
    e.target.disabled = true; e.target.textContent = 'Trener …';
    try { const r = await api('POST', '/api/spam/train'); toast(`Lærte av ${r.spam} spam og ${r.ham} vanlige e-poster`); openSettings('spam'); } catch (err) { fail(err); }
  });
  q('#img-all')?.addEventListener('change', e => { const p = store.get('images', { all: false, senders: [], domains: [] }); p.all = e.target.checked; store.set('images', p); });
  q('#img-reset')?.addEventListener('click', () => { store.set('images', { all: false, senders: [], domains: [] }); openSettings('lesing'); });
  q('#undo-send')?.addEventListener('change', e => store.set('undoSend', Number(e.target.value)));
  q('#set-notify')?.addEventListener('change', async e => {
    if (e.target.checked && 'Notification' in window && Notification.permission !== 'granted') {
      if (await Notification.requestPermission() !== 'granted') { e.target.checked = false; toast('Nettleseren tillot ikke varsler'); }
    }
    store.set('notify', e.target.checked);
  });
  q('#pw-save')?.addEventListener('click', async () => {
    try { await api('POST', '/api/password', { old: q('#pw-old').value, new: q('#pw-new').value }); toast('Hovedpassordet er byttet'); dlg.close(); } catch (e) { fail(e); }
  });
  q('#logout')?.addEventListener('click', async () => { await api('POST', '/api/logout'); dlg.close(); location.reload(); });
  if (!dlg.open) dlg.showModal();
}

function applyTheme(t) { document.body.dataset.theme = THEMES.some(x => x[0] === t) ? t : 'ren'; }

function notifyNew(items) {
  const inbox = items.filter(m => m.folder === 'INBOX' && !m.seen);
  const fresh = inbox.filter(m => !S.knownUids.has(keyOf(m)));
  inbox.forEach(m => S.knownUids.add(keyOf(m)));
  if (S.firstLoad) { S.firstLoad = false; return; }
  if (!fresh.length || !store.get('notify', false) || !('Notification' in window) || Notification.permission !== 'granted') return;
  const m = fresh[0];
  const n = new Notification(fresh.length > 1 ? `${fresh.length} nye e-poster` : who(m.from), { body: m.subject, icon: 'icon.png', tag: 'mailpulse' });
  n.onclick = () => { window.focus(); openMessage(keyOf(m)); };
}

// ---------- mobilvisning ----------
function setView(v) { $('#app').dataset.view = v; }

// ---------- hendelser ----------
let bound = false;
function bindUI() {
  if (bound) return; bound = true;
  $('#btn-new').onclick = () => openCompose();
  $('#btn-settings').onclick = () => openSettings();
  $('#btn-iconrow').onclick = () => { const on = !store.get('iconrow', true); store.set('iconrow', on); document.body.classList.toggle('no-iconrow', !on); };
  $('#btn-menu').onclick = () => setView('folders');
  $('#btn-back-folders').onclick = () => setView('folders');
  $('#iconrow').onclick = e => { const b = e.target.closest('[data-act]'); if (b) doAction(b.dataset.act); };

  $('#sidebar').onclick = e => {
    if (e.target.closest('#add-account')) return openAccountForm();
    const ac = e.target.closest('.acct');
    if (ac) { const id = ac.dataset.acct; S.collapsed.has(id) ? S.collapsed.delete(id) : S.collapsed.add(id); store.set('collapsed', [...S.collapsed]); return renderSidebar(); }
    const f = e.target.closest('.folder'); if (!f) return;
    const a = f.dataset.a, path = f.dataset.f;
    const fo = (S.folders[a] || []).find(x => x.path === path);
    S.view = { a, f: path, unseen: !!f.dataset.unseen, title: a === 'all' ? (f.dataset.unseen ? 'Alle uleste' : 'Alle innbokser') : folderName(fo || { path, name: path }) };
    S.selection.clear(); S.search = ''; $('#search').value = '';
    renderSidebar(); loadList(); setView('list');
  };
  $('#sidebar').oncontextmenu = e => {
    const f = e.target.closest('.folder'); if (!f || f.dataset.a === 'all') return;
    e.preventDefault();
    const a = acctById(f.dataset.a), path = f.dataset.f;
    const fo = (S.folders[a.id] || []).find(x => x.path === path);
    const delim = fo?.delimiter || '/';
    const entries = [['Hent ny e-post', () => loadFolders(true).then(loadList)],
      ['Ny undermappe …', async () => { const n = prompt('Navn på ny mappe:'); if (n) await folderOp(a, 'create', path === 'INBOX' ? n : `${path}${delim}${n}`); }],
      ['Ny mappe på toppnivå …', async () => { const n = prompt('Navn på ny mappe:'); if (n) await folderOp(a, 'create', n); }]];
    if (path !== 'INBOX' && !fo?.specialUse) {
      entries.push(null,
        ['Gi nytt navn …', async () => { const n = prompt('Nytt navn:', fo.name); if (n) { const parts = path.split(delim); parts[parts.length - 1] = n; await folderOp(a, 'rename', path, parts.join(delim)); } }],
        ['Slett mappe …', async () => { if (confirm(`Slette mappen «${fo.name}» og all e-post i den?`)) await folderOp(a, 'delete', path); }]);
    }
    showMenu(e.clientX, e.clientY, entries);
  };
  // dra e-post til mappe
  $('#sidebar').ondragover = e => { const f = e.target.closest('.folder'); if (f && f.dataset.a !== 'all') { e.preventDefault(); f.classList.add('drop'); } };
  $('#sidebar').ondragleave = e => e.target.closest('.folder')?.classList.remove('drop');
  $('#sidebar').ondrop = e => {
    const f = e.target.closest('.folder'); if (!f) return; e.preventDefault(); f.classList.remove('drop');
    const items = targets();
    if (items.some(m => m.account !== f.dataset.a)) return toast('Kan bare flytte innenfor samme konto');
    const junk = (S.folders[f.dataset.a] || []).find(x => x.path === f.dataset.f)?.specialUse === '\\Junk';
    doAction(junk ? 'spam' : 'move', f.dataset.f);
  };

  const list = $('#list');
  let anchor = null;
  list.onclick = e => {
    const row = e.target.closest('.row'); if (!row) return;
    const k = row.dataset.key;
    const g = groupOfKey(k);
    if (e.metaKey || e.ctrlKey) { S.selection.has(k) ? S.selection.delete(k) : S.selection.add(k); anchor = k; renderList(); return; }
    if (e.shiftKey && anchor) {
      const keys = S.groups.filter(filterLocal).map(x => keyOf(x.rep));
      const [i, j] = [keys.indexOf(anchor), keys.indexOf(k)].sort((x, y) => x - y);
      S.selection = new Set(keys.slice(i, j + 1)); renderList(); return;
    }
    S.selection = new Set([k]); anchor = k; renderList();
    const unseen = g.items.filter(m => !m.seen).sort((x, y) => x.date - y.date)[0];
    openMessage(keyOf(unseen || g.rep));
  };
  list.oncontextmenu = e => {
    const row = e.target.closest('.row'); if (!row) return;
    e.preventDefault();
    if (!S.selection.has(row.dataset.key)) { S.selection = new Set([row.dataset.key]); renderList(); }
    const items = targets();
    const isJunk = (S.folders[items[0]?.account] || []).find(f => f.path === items[0]?.folder)?.specialUse === '\\Junk';
    const one = items.length === 1 || groupOfKey(row.dataset.key)?.items.length === items.length;
    const withMsg = async fn => { if (S.openKey !== row.dataset.key || !S.message) await openMessage(row.dataset.key); fn(); };
    showMenu(e.clientX, e.clientY, [
      ...(one ? [['Svar', () => withMsg(() => doAction('reply'))], ['Svar alle', () => withMsg(() => doAction('replyAll'))], ['Videresend', () => withMsg(() => doAction('forward'))], null] : []),
      [items.some(m => !m.seen) ? 'Merk som lest' : 'Merk som ulest', () => doAction('toggleSeen')],
      [items.some(m => !m.flagged) ? 'Gi stjerne' : 'Fjern stjerne', () => doAction('toggleFlag')],
      null,
      ['Arkiver', () => doAction('archive')],
      ['Flytt til …', () => moveMenu(items, e.clientX, e.clientY)],
      isJunk ? ['Ikke spam', () => doAction('notspam')] : ['Søppelpost', () => doAction('spam')],
      ['Slett', () => doAction('delete')],
      null,
      ['Kopier avsenderadresse', () => navigator.clipboard?.writeText(items[0].from.address)],
      ['Blokker avsender', async () => {
        const sp = await api('GET', '/api/spam'); sp.blocked.push(items[0].from.address.toLowerCase());
        await api('POST', '/api/spam', { blocked: sp.blocked }); doAction('spam');
      }],
    ]);
  };
  list.ondragstart = e => {
    const row = e.target.closest('.row');
    if (!S.selection.has(row.dataset.key)) { S.selection = new Set([row.dataset.key]); renderList(); }
    e.dataTransfer.setData('text/plain', 'mailpulse'); e.dataTransfer.effectAllowed = 'move';
  };

  $('#search').oninput = () => { if (S.search) { S.search = ''; } renderList(); };
  $('#search').onkeydown = e => { if (e.key === 'Enter') { S.search = e.target.value.trim(); loadList(); } if (e.key === 'Escape') { e.target.value = ''; S.search = ''; loadList(); } };

  document.addEventListener('keydown', e => {
    if ($('#dialog').open || /INPUT|TEXTAREA|SELECT/.test(document.activeElement?.tagName)) return;
    const mod = e.metaKey || e.ctrlKey;
    if (e.key === 'Delete' || e.key === 'Backspace') { e.preventDefault(); doAction('delete'); }
    else if (e.key === 'ArrowDown' || e.key === 'ArrowUp' || e.key === 'j' || e.key === 'k') {
      e.preventDefault();
      const keys = S.groups.filter(filterLocal).map(x => keyOf(x.rep));
      const cur = keys.findIndex(k => S.selection.has(k));
      const next = keys[Math.max(0, Math.min(keys.length - 1, cur + (e.key === 'ArrowDown' || e.key === 'j' ? 1 : -1)))];
      if (next) { S.selection = new Set([next]); anchor = next; renderList(); list.querySelector(`[data-key="${CSS.escape(next)}"]`)?.scrollIntoView({ block: 'nearest' }); openMessage(next); }
    } else if (mod && e.key === 'a') { e.preventDefault(); S.selection = new Set(S.groups.map(g => keyOf(g.rep))); renderList(); }
    else if (mod && e.key === 'f') { e.preventDefault(); $('#search').focus(); }
    else if (e.key === 'r' && !mod) doAction(e.shiftKey ? 'replyAll' : 'reply');
    else if (e.key === 'f' && !mod) doAction('forward');
    else if (e.key === 'n' && !mod) openCompose();
    else if (e.key === 'e' && !mod) doAction('archive');
    else if (mod && e.shiftKey && e.key.toLowerCase() === 'u') { e.preventDefault(); doAction('toggleSeen'); }
    else if (mod && e.shiftKey && e.key.toLowerCase() === 'j') { e.preventDefault(); doAction('spam'); }
  });
}

async function folderOp(a, op, path, newPath) {
  try { S.folders[a.id] = await api('POST', '/api/folders', { a: a.id, op, path, newPath }); renderSidebar(); toast('Ferdig'); } catch (e) { fail(e); }
}
