import { DEFAULTS, normalizeOllamaUrl } from './shared.js';
import { ready, t, setText, onLanguageChange } from './settings-i18n.js';
await ready;
const $ = id => document.getElementById(id);
let preferences = { ...DEFAULTS }, checking = false, saving = Promise.resolve(), lastStatus;
const send = (action, data = {}) => parent.desktop.command({ action, ...data });
function notice(text, error = false, values = {}) { setText('notice', text, values); $('notice').classList.toggle('error', error); $('notice').hidden = !text; }
function badge(id, text, ready = false) { setText(id, text); $(id).className = `badge${ready ? ' ready' : ''}`; }
function modelBadge() { badge('model-badge', preferences.model ? 'Selected' : 'Choose a model', Boolean(preferences.model)); }
function renderStatus(status) {
  lastStatus = status;
  badge('connection-badge', status.connected ? 'Connected' : 'Not connected', status.connected);
  setText('connection-detail', status.connected ? 'Connected to {endpoint}' : status.error || 'Start Ollama and check the connection.', { endpoint: status.endpoint });
  const options = [new Option(t('Choose an installed model'), '')];
  for (const model of status.models) {
    const option = new Option(`${model.name}${model.parameters ? ` · ${model.parameters}` : ''}`, model.name);
    option.disabled = model.capabilities.length > 0 && !model.capabilities.includes('completion');
    options.push(option);
  }
  if (preferences.model && !status.models.some(model => model.name === preferences.model)) {
    const option = new Option(t('{model} · unavailable', { model: preferences.model }), preferences.model); option.disabled = true; options.push(option);
  }
  $('model').replaceChildren(...options); $('model').value = preferences.model;
  $('model').disabled = !status.connected || !status.models.length;
  modelBadge();
  setText('model-help', !status.connected ? 'Start Ollama, then refresh the model list.' : !status.models.length ? 'No installed models found. Install a chat model in Ollama, then refresh.' : status.models.length === 1 ? '{count} installed model. Your choice is saved automatically.' : '{count} installed models. Your choice is saved automatically.', { count: status.models.length });

}
async function checkConnection({ quiet = false } = {}) {
  if (checking) return;
  checking = true; $('refresh-models').disabled = true; $('save-connection').disabled = true;
  try {
    const status = await send('status'); renderStatus(status);
    if (!quiet) notice(status.connected ? status.models.length ? 'Ollama is connected. Choose an installed model, then open the input panel.' : 'Ollama is connected, but no installed models were found.' : status.error, !status.connected);
  } catch (error) { if (!quiet) notice(error.message, true); }
  finally { checking = false; $('refresh-models').disabled = false; $('save-connection').disabled = false; }
}
function savePreferences(next = preferences) {
  const snapshot = { ...next };
  saving = saving.catch(() => {}).then(() => send('savePreferences', { preferences: snapshot }));
  return saving;
}
$('save-connection').addEventListener('click', async () => {
  try {
    const ollamaUrl = normalizeOllamaUrl($('server-url').value);
    const next = { ...preferences, ollamaUrl, model: ollamaUrl === preferences.ollamaUrl ? preferences.model : '' };
    await savePreferences(next); preferences = next; $('server-url').value = ollamaUrl;
    await checkConnection();
  } catch (error) { notice(error.message, true); }
});
$('refresh-models').addEventListener('click', () => checkConnection());
$('model').addEventListener('change', async () => {
  const previous = preferences.model; preferences.model = $('model').value;
  try { await savePreferences(); modelBadge(); notice(preferences.model ? 'Using {model}. Open the input panel to try it.' : 'Choose a model before asking for an explanation.', false, { model: preferences.model }); }
  catch (error) { preferences.model = previous; $('model').value = previous; notice(error.message, true); }
});
$('shortcuts').addEventListener('click', () => parent.desktop.native('shortcut'));
for (const id of ['enabled', 'chinese']) $(id).addEventListener('change', async () => {
  preferences = { ...preferences, enabled: $('enabled').checked, chinese: $('chinese').value };
  try { await savePreferences(); notice('Reading preferences saved.'); } catch (error) { notice(error.message, true); }
});
for (const link of document.querySelectorAll('.nav-link')) link.addEventListener('click', () => {
  for (const other of document.querySelectorAll('.nav-link')) other.classList.toggle('active', other === link);
});
try {
  preferences = await send('preferences');
  $('server-url').value = preferences.ollamaUrl; $('enabled').checked = preferences.enabled; $('chinese').value = preferences.chinese;
  await checkConnection({ quiet: true });
} catch (error) { notice(error.message, true); }
setInterval(() => { if (!document.hidden && !window.frameElement.hidden && !['INPUT', 'SELECT'].includes(document.activeElement?.tagName)) checkConnection({ quiet: true }); }, 20000);
document.addEventListener('visibilitychange', () => { if (!document.hidden) checkConnection({ quiet: true }); });
onLanguageChange(() => { if (lastStatus) renderStatus(lastStatus); });
