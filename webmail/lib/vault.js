// Kryptert lagring. Alt som skrives til disk (kontoer, passord, spamfilter)
// krypteres med AES-256-GCM. Nøkkelen lages fra hovedpassordet med scrypt
// og finnes bare i minnet mens du er logget inn.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const SCRYPT = { N: 1 << 15, r: 8, p: 1, maxmem: 128 * 1024 * 1024 };

export class Vault {
  constructor(dir) {
    this.dir = dir;
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    this.metaFile = path.join(dir, 'vault.json');
  }

  exists() { return fs.existsSync(this.metaFile); }

  deriveKey(password, salt) {
    return new Promise((resolve, reject) =>
      crypto.scrypt(password, salt, 32, SCRYPT, (err, key) => (err ? reject(err) : resolve(key))));
  }

  static encrypt(key, obj) {
    const iv = crypto.randomBytes(12);
    const c = crypto.createCipheriv('aes-256-gcm', key, iv);
    const ct = Buffer.concat([c.update(JSON.stringify(obj), 'utf8'), c.final()]);
    return { iv: iv.toString('base64'), tag: c.getAuthTag().toString('base64'), ct: ct.toString('base64') };
  }

  static decrypt(key, box) {
    const d = crypto.createDecipheriv('aes-256-gcm', key, Buffer.from(box.iv, 'base64'));
    d.setAuthTag(Buffer.from(box.tag, 'base64'));
    const pt = Buffer.concat([d.update(Buffer.from(box.ct, 'base64')), d.final()]);
    return JSON.parse(pt.toString('utf8'));
  }

  async create(password) {
    if (this.exists()) throw new Error('Finnes allerede');
    const salt = crypto.randomBytes(16);
    const key = await this.deriveKey(password, salt);
    const meta = { version: 1, salt: salt.toString('base64'), check: Vault.encrypt(key, 'mailpulse') };
    this.writeAtomic(this.metaFile, JSON.stringify(meta));
    this.save(key, 'accounts', []);
    return key;
  }

  async unlock(password) {
    const meta = JSON.parse(fs.readFileSync(this.metaFile, 'utf8'));
    const key = await this.deriveKey(password, Buffer.from(meta.salt, 'base64'));
    try {
      if (Vault.decrypt(key, meta.check) !== 'mailpulse') return null;
    } catch { return null; }
    return key;
  }

  load(key, name, fallback) {
    const f = path.join(this.dir, `${name}.enc.json`);
    if (!fs.existsSync(f)) return fallback;
    return Vault.decrypt(key, JSON.parse(fs.readFileSync(f, 'utf8')));
  }

  save(key, name, obj) {
    this.writeAtomic(path.join(this.dir, `${name}.enc.json`), JSON.stringify(Vault.encrypt(key, obj)));
  }

  writeAtomic(file, data) {
    const tmp = `${file}.${process.pid}.tmp`;
    fs.writeFileSync(tmp, data, { mode: 0o600 });
    fs.renameSync(tmp, file);
  }
}
