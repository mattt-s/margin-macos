import { VOICES, SPEECH_DEFAULTS, validateSpeechIdleMinutes } from './speech-config.js';
import { ready, t, setText, getLanguage, onLanguageChange } from './settings-i18n.js';
await ready;
const $ = id => document.getElementById(id);
const bytes = value => value < 1024 ? `${value} B` : value < 1048576 ? `${(value / 1024).toFixed(1)} KB` : `${(value / 1048576).toFixed(1)} MB`;
let lastCacheState;
let voicePreferences = { ...SPEECH_DEFAULTS }, previewPort, refreshing = false, policySaving = 0;
const send = (action, data = {}) => parent.desktop.command({ action, ...data });
function notice(text, error = false, values = {}) { setText('notice', text, values); $('notice').classList.toggle('error', error); $('notice').hidden = !text; }
function modelStatus(text, ready) { setText('speech-model-badge', text); $('speech-model-badge').className = `badge${ready ? ' ready' : ''}`; }
function renderRecent(kind, items) {
  const target = $(`${kind}-cache-list`); target.replaceChildren();
  for (const item of items) {
    const row = document.createElement('div'); row.className = 'cache-entry';
    const info = document.createElement('div'), title = document.createElement('div'), detail = document.createElement('p');
    title.className = 'cache-entry-text'; title.textContent = item.text.slice(0, 100);
    const label = kind === 'text' ? item.model : t(VOICES.find(v => v.id === item.voice)?.name || item.voice);
    detail.textContent = `${label} · ${bytes(item.bytes)} · ${new Date(item.createdAt).toLocaleDateString(getLanguage())}`;
    const remove = document.createElement('button'); remove.className = 'text-button'; remove.textContent = t('Remove'); remove.type = 'button'; remove.setAttribute('aria-label', t(kind === 'text' ? 'Remove cached word: {text}' : 'Remove cached audio: {text}', { text: item.text.slice(0, 60) }));
    remove.addEventListener('click', async () => { try { await send('removeCacheEntry', { id: item.id }); await refreshCaches(); notice('Cached entry removed.'); } catch (error) { notice(error.message, true); } });
    info.append(title, detail); row.append(info, remove); target.append(row);
  }
  if (!items.length) { const empty = document.createElement('p'); empty.className = 'cache-empty'; empty.textContent = t(kind === 'text' ? 'No saved word explanations. Sentences are generated fresh.' : 'No saved pronunciation clips.'); target.append(empty); }
}
export async function refreshCaches() {
  if (refreshing) return;
  refreshing = true;
  try {
    const [state, runtime] = await Promise.all([send('cacheSnapshot'), send('speechRuntimeStatus').catch(() => null)]); lastCacheState = state;
    const memoryStatus = 'speech-memory-status';
    if (!runtime) setText(memoryStatus, 'Speech model status is unavailable.');
    else if (runtime.busy) setText(memoryStatus, 'Speech model is in use. The idle countdown starts after generation and playback finish.');
    else if (!runtime.loaded) setText(memoryStatus, 'No speech model loaded in memory.');
    else if (runtime.releaseAt <= Date.now()) setText(memoryStatus, 'Idle time has elapsed. Releasing the speech model.');
    else setText(memoryStatus, 'Speech model is idle. Releasing in about {minutes} minutes.', { minutes: (Math.ceil((runtime.releaseAt - Date.now()) / 6000) / 10).toFixed(1) });
    for (const kind of ['text', 'audio']) {
      setText(`${kind}-cache-count`, kind === 'text' ? state[kind].entries === 1 ? '{count} word' : '{count} words' : state[kind].entries === 1 ? '{count} clip' : '{count} clips', { count: state[kind].entries });
      $(`${kind}-cache-size`).textContent = `${bytes(state[kind].bytes)} / ${state.policy[`${kind}MB`]} MB`;
      if (!policySaving) {
        $(`cache-${kind}-enabled`).checked = state.policy[`${kind}Enabled`];
        $(`${kind}-cache-days`).value = state.policy[`${kind}Days`];
      }
      renderRecent(kind, state[kind].recent);
      $(`clear-${kind}-cache`).disabled = !state[kind].entries;
    }
    if (!policySaving) $('audio-cache-limit').value = state.policy.audioMB;
    $('clear-all-cache').disabled = !state.text.entries && !state.audio.entries;
    setText('speech-assets-size', '{size} · built into Margin', { size: `${(state.assets.bytes / 1000000).toFixed(1)} MB` });
    modelStatus('Built in', true);
  } catch (error) { notice('Cache information is unavailable: {error}', true, () => ({ error: t(error.message) })); }
  finally { refreshing = false; }
}
function stopPreview() {
  if (previewPort) { try { previewPort.postMessage({ type: 'stop' }); previewPort.disconnect(); } catch {} previewPort = null; }
}
$('speech-idle-minutes').addEventListener('input', () => $('speech-idle-minutes').setCustomValidity(''));
$('speech-idle-minutes').addEventListener('blur', () => { try { $('speech-idle-minutes').value = validateSpeechIdleMinutes($('speech-idle-minutes').valueAsNumber).toFixed(1); } catch {} });
$('speech-idle-minutes').addEventListener('keydown', event => { if (event.key === 'Enter') { event.preventDefault(); $('save-speech-idle').click(); } });
$('save-speech-idle').addEventListener('click', async () => {
  const input = $('speech-idle-minutes');
  try {
    const minutes = validateSpeechIdleMinutes(input.valueAsNumber);
    input.disabled = true; $('save-speech-idle').disabled = true;
    const saved = await send('saveSpeechIdlePreferences', { minutes }); input.value = saved.minutes.toFixed(1);
    notice('Idle time saved: {minutes} minutes. Ollama uses it from the next model request.', false, { minutes: saved.minutes.toFixed(1) }); await refreshCaches();
  } catch (error) { notice(error.message, true); }
  finally { input.disabled = false; $('save-speech-idle').disabled = false; }
});
try { $('speech-idle-minutes').value = (await send('speechIdlePreferences')).minutes.toFixed(1); } catch (error) { notice(error.message, true); }
for (const id of ['speech-voice', 'speech-speed']) $(id).addEventListener('change', async () => {
  stopPreview();
  try { voicePreferences = await send('saveSpeechPreferences', { preferences: { voice: $('speech-voice').value, speed: Number($('speech-speed').value) } }); notice('Pronunciation preferences saved.'); }
  catch (error) { notice(error.message, true); }
});
$('preview-voice').addEventListener('click', () => {
  stopPreview(); setText('speech-preview-status', 'Preparing pronunciation…');
  const port = parent.desktop.speechPort(); previewPort = port;
  port.onMessage.addListener(async message => {
    if (port !== previewPort || message.type === 'pong') return;
    if (message.type === 'progress') setText('speech-preview-status', message.message);
    if (message.type === 'playing') setText('speech-preview-status', message.cached ? 'Playing a saved clip…' : 'Playing Kokoro…');
    if (['ended', 'error', 'cancelled'].includes(message.type)) { setText('speech-preview-status', message.type === 'error' ? message.error : message.type === 'ended' ? 'Preview finished.' : 'Preview stopped.'); stopPreview(); await refreshCaches(); }
  });
  port.postMessage({ type: 'speak', text: 'Persistent effort makes a real difference.' });
});
$('stop-preview').addEventListener('click', () => { stopPreview(); setText('speech-preview-status', 'Preview stopped.'); });
for (const id of ['cache-text-enabled', 'cache-audio-enabled', 'text-cache-days', 'audio-cache-days', 'audio-cache-limit']) $(id).addEventListener('change', async () => {
  policySaving++;
  try {
    await send('saveCachePolicy', { policy: { textEnabled: $('cache-text-enabled').checked, audioEnabled: $('cache-audio-enabled').checked, textDays: Number($('text-cache-days').value), audioDays: Number($('audio-cache-days').value), textMB: 8, audioMB: Number($('audio-cache-limit').value) } });
    notice('Cache preferences saved. Only word explanations are cached; sentences are always generated fresh.');
  } catch (error) { notice(error.message, true); }
  finally { policySaving--; if (!policySaving) await refreshCaches(); }
});
for (const kind of ['text', 'audio', 'all']) $(`clear-${kind}-cache`).addEventListener('click', async () => {
  try { await send('clearCache', { kind }); await refreshCaches(); notice(kind === 'all' ? 'Word explanations and audio clips cleared. Built-in speech model files were kept.' : kind === 'text' ? 'Word explanations cleared.' : 'Pronunciation clips cleared.'); }
  catch (error) { notice(error.message, true); }
});
$('refresh-cache').addEventListener('click', refreshCaches);
function renderVoices() { const selected = $('speech-voice').value || voicePreferences.voice; $('speech-voice').replaceChildren(...VOICES.map(voice => new Option(t(voice.name), voice.id))); $('speech-voice').value = selected; }
renderVoices();
onLanguageChange(() => { renderVoices(); if (lastCacheState) for (const kind of ['text', 'audio']) renderRecent(kind, lastCacheState[kind].recent); });
try { voicePreferences = await send('speechPreferences'); $('speech-voice').value = voicePreferences.voice; $('speech-speed').value = voicePreferences.speed; } catch (error) { notice(error.message, true); }
await refreshCaches();
setInterval(() => { if (!document.hidden && !window.frameElement.hidden && !['SELECT', 'INPUT'].includes(document.activeElement?.tagName)) refreshCaches(); }, 5000);
document.addEventListener('visibilitychange', () => { if (!document.hidden) refreshCaches(); });
window.addEventListener('pagehide', stopPreview);
