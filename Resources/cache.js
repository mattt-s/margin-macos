export const CACHE_DEFAULTS = Object.freeze({ textEnabled: true, audioEnabled: true, textDays: 7, audioDays: 30, textMB: 8, audioMB: 128 });
const MAX_ENTRIES = 500;
const DAY = 86400000;
export const ASSET_CACHE = 'margin-kokoro-assets-v1';
export const VOICE_CACHE = 'kokoro-voices';

export async function digestKey(value) {
  const bytes = new TextEncoder().encode(JSON.stringify(value));
  const hash = await crypto.subtle.digest('SHA-256', bytes);
  return [...new Uint8Array(hash)].map(byte => byte.toString(16).padStart(2, '0')).join('');
}
export function validateCachePolicy(value) {
  const p = { ...CACHE_DEFAULTS, ...value };
  if (typeof p.textEnabled !== 'boolean' || typeof p.audioEnabled !== 'boolean' || ![1, 7, 30].includes(p.textDays) || ![1, 7, 30].includes(p.audioDays) || p.textMB !== 8 || ![64, 128, 256].includes(p.audioMB)) throw new Error('Invalid cache preferences.');
  return Object.fromEntries(Object.keys(CACHE_DEFAULTS).map(key => [key, p[key]]));
}
const request = req => new Promise((resolve, reject) => { req.onsuccess = () => resolve(req.result); req.onerror = () => reject(req.error); });

export function createCache({ factory = globalThis.indexedDB, name = 'margin-cache-v1', now = Date.now } = {}) {
  let opening;
  async function database() {
    if (!opening) opening = new Promise((resolve, reject) => {
      const req = factory.open(name, 2);
      req.onupgradeneeded = ({ oldVersion }) => {
        if (oldVersion === 0) { req.result.createObjectStore('entries', { keyPath: 'id' }); req.result.createObjectStore('meta'); }
        else {
          // Old text entries contain contextual meanings or whole sentences. Keep audio and policy.
          const entries = req.transaction.objectStore('entries'), meta = req.transaction.objectStore('meta');
          const cursor = entries.openCursor();
          cursor.onsuccess = () => { if (cursor.result) { if (cursor.result.value.kind === 'text') cursor.result.delete(); cursor.result.continue(); } };
          const epoch = meta.get('epoch:text');
          epoch.onsuccess = () => meta.put((epoch.result || 0) + 1, 'epoch:text');
        }
      };
      req.onsuccess = () => { req.result.onversionchange = () => { req.result.close(); opening = null; }; resolve(req.result); };
      req.onerror = () => { opening = null; reject(req.error); };
    });
    return opening;
  }
  async function transaction(mode, work) {
    const db = await database(), tx = db.transaction(['entries', 'meta'], mode);
    const done = new Promise((resolve, reject) => { tx.oncomplete = resolve; tx.onerror = () => reject(tx.error); tx.onabort = () => reject(tx.error || new Error('Cache operation aborted.')); });
    try { const value = await work(tx.objectStore('entries'), tx.objectStore('meta')); await done; return value; }
    catch (error) { try { tx.abort(); } catch {} await done.catch(() => {}); throw error; }
  }
  const kindCheck = kind => { if (!['text', 'audio'].includes(kind)) throw new Error('Unknown cache type.'); };
  const policy = async meta => ({ ...CACHE_DEFAULTS, ...await request(meta.get('policy')) });
  const expiry = (item, p) => Math.min(item.expiresAt, item.createdAt + p[`${item.kind}Days`] * DAY);
  async function prune(entries, p) {
    const all = await request(entries.getAll()), keep = [];
    for (const kind of ['text', 'audio']) {
      const rows = all.filter(item => item.kind === kind).sort((a, b) => b.accessedAt - a.accessedAt);
      let bytes = 0, count = 0;
      for (const row of rows) {
        if (expiry(row, p) <= now() || count >= MAX_ENTRIES || bytes + row.bytes > p[`${kind}MB`] * 1048576) entries.delete(row.id);
        else { count++; bytes += row.bytes; keep.push(row); }
      }
    }
    return keep;
  }
  return {
    async policy() { return transaction('readonly', async (_, meta) => policy(meta)); },
    async epoch(kind) { kindCheck(kind); return transaction('readonly', async (_, meta) => await request(meta.get(`epoch:${kind}`)) || 0); },
    async get(kind, key) {
      kindCheck(kind);
      return transaction('readwrite', async (entries, meta) => {
        const p = await policy(meta), row = await request(entries.get(`${kind}:${key}`));
        if (!row || !p[`${kind}Enabled`]) return null;
        if (expiry(row, p) <= now()) { entries.delete(row.id); return null; }
        row.accessedAt = now(); entries.put(row); return row.payload;
      });
    },
    async put(kind, key, payload, { text = '', model = '', voice = '', expectedEpoch } = {}) {
      kindCheck(kind);
      const bytes = payload instanceof ArrayBuffer ? payload.byteLength : payload instanceof Blob ? payload.size : new TextEncoder().encode(JSON.stringify(payload)).byteLength;
      return transaction('readwrite', async (entries, meta) => {
        const p = await policy(meta), epoch = await request(meta.get(`epoch:${kind}`)) || 0;
        if (!p[`${kind}Enabled`] || expectedEpoch != null && epoch !== expectedEpoch || bytes > p[`${kind}MB`] * 1048576) return false;
        const time = now();
        entries.put({ id: `${kind}:${key}`, kind, bytes, text: text.slice(0, 3000), model, voice, createdAt: time, accessedAt: time, expiresAt: time + p[`${kind}Days`] * DAY, payload });
        await prune(entries, p); return true;
      });
    },
    async setPolicy(patch) {
      return transaction('readwrite', async (entries, meta) => {
        const old = await policy(meta), p = validateCachePolicy({ ...old, ...patch });
        meta.put(p, 'policy');
        for (const kind of ['text', 'audio']) if (Object.keys(p).some(key => key.startsWith(kind) && p[key] !== old[key])) {
          const epoch = await request(meta.get(`epoch:${kind}`)) || 0; meta.put(epoch + 1, `epoch:${kind}`);
        }
        for (const row of await request(entries.getAll())) if (p[`${row.kind}Days`] !== old[`${row.kind}Days`]) {
          row.expiresAt = row.createdAt + p[`${row.kind}Days`] * DAY; entries.put(row);
        }
        await prune(entries, p); return p;
      });
    },
    async clear(kind = 'all') {
      if (kind !== 'all') kindCheck(kind);
      return transaction('readwrite', async (entries, meta) => {
        for (const type of kind === 'all' ? ['text', 'audio'] : [kind]) { const epoch = await request(meta.get(`epoch:${type}`)) || 0; meta.put(epoch + 1, `epoch:${type}`); }
        if (kind === 'all') entries.clear();
        else for (const row of await request(entries.getAll())) if (row.kind === kind) entries.delete(row.id);
      });
    },
    async remove(id) {
      return transaction('readwrite', async (entries, meta) => {
        const row = await request(entries.get(id)); if (!row) return;
        entries.delete(id); const epoch = await request(meta.get(`epoch:${row.kind}`)) || 0; meta.put(epoch + 1, `epoch:${row.kind}`);
      });
    },
    async snapshot() {
      return transaction('readwrite', async (entries, meta) => {
        const p = await policy(meta), rows = await prune(entries, p), stats = {};
        for (const kind of ['text', 'audio']) {
          const list = rows.filter(row => row.kind === kind).sort((a, b) => b.createdAt - a.createdAt);
          stats[kind] = { entries: list.length, bytes: list.reduce((sum, item) => sum + item.bytes, 0), recent: list.slice(0, 10).map(({ payload, ...metadata }) => metadata) };
        }
        return { policy: p, ...stats };
      });
    },
    async close() { if (opening) (await opening).close(); opening = null; }
  };
}
export const localCache = createCache();

export async function removeLegacySpeechAssets(storage = globalThis.caches) {
  if (!storage) return;
  await Promise.all([ASSET_CACHE, VOICE_CACHE].map(name => storage.delete(name)));
}
