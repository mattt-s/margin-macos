export const DEFAULTS = Object.freeze({ enabled: true, showExplainButton: true, chinese: 'simplified', model: '', ollamaUrl: 'http://127.0.0.1:11434' });
export const MAX_SELECTION = 3000;
export const MAX_QUESTION = 1500;
export const FOLLOW_UP_TURNS = 3;
export const MAX_REPLY = 6000;

export function detectMode(text) {
  return /^[\p{L}]+(?:['’\-][\p{L}]+)*$/u.test(text.trim()) ? 'word' : 'sentence';
}

export function normalizeWord(text) {
  const word = text.trim().normalize('NFC').replace(/’/g, "'");
  // Keep uppercase abbreviations distinct (US/us); fold ordinary sentence-initial capitals.
  return /^[A-Z]{2,}$/.test(word) ? word : word.toLowerCase();
}

export function validateSelection(input) {
  if (!input || typeof input.text !== 'string') throw new Error('Select some English text first.');
  const text = input.text.trim();
  if (!text || text.length > MAX_SELECTION) throw new Error(`Select between 1 and ${MAX_SELECTION.toLocaleString()} characters.`);
  if (!/[a-z]/i.test(text)) throw new Error('Select an English word or sentence.');
  // Derive the explanation type from the selection, including for stale clients.
  return { text, mode: detectMode(text) };
}

export function friendlyError(error) {
  const text = String(error?.message || error || 'Something went wrong.');
  if (error?.name === 'AbortError') return 'The explanation was cancelled.';
  if (error?.name === 'TimeoutError') return 'Ollama took too long to respond. Try a smaller model or retry after the model has loaded.';
  if (/Failed to fetch|fetch failed|NetworkError|Load failed/i.test(text)) return 'Cannot reach local Ollama. Start Ollama, then check the server address in Settings.';
  return text;
}

export function normalizeOllamaUrl(value) {
  let url;
  try { url = new URL(String(value).trim()); } catch { throw new Error('Enter a local Ollama address, such as http://127.0.0.1:11434.'); }
  if (url.protocol !== 'http:' || !['127.0.0.1', 'localhost'].includes(url.hostname) || url.username || url.password || url.search || url.hash || url.pathname !== '/') throw new Error('Use a local HTTP address on 127.0.0.1 or localhost, with an optional port.');
  return url.origin;
}

export function validatePreferences(value) {
  if (!value || typeof value.enabled !== 'boolean' || !['simplified', 'traditional'].includes(value.chinese) || typeof value.model !== 'string' || value.model.length > 200) throw new Error('Invalid reading preferences.');
  return { enabled: value.enabled, showExplainButton: value.showExplainButton !== false, chinese: value.chinese, model: value.model, ollamaUrl: normalizeOllamaUrl(value.ollamaUrl) };
}
