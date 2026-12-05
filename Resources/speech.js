import { localCache, digestKey } from './cache.js';
import { wavBlob } from './audio.js';
import { SPEECH_MODEL, SPEECH_REVISION, SPEECH_IDLE_DEFAULT_MINUTES, validateSpeechIdleMinutes, validateSpeechText, validateSpeechPreferences } from './speech-config.js';
let worker, workerBusy = false, current, generation = 0;
let notify = () => {};
const emit = (id,type,extra={}) => { const listener = notify; queueMicrotask(() => listener({id,type,...extra})); };
function releaseWorker() { worker?.terminate(); worker = null; workerBusy = false; }
let idleSince = Date.now(), idleMinutes = SPEECH_IDLE_DEFAULT_MINUTES;
function markIdle() {
  idleSince ??= Date.now();
  scheduleRelease();
}
export function status() {
  return { loaded: Boolean(worker), busy: Boolean(current) || workerBusy, releaseAt: idleSince === null ? null : idleSince + idleMinutes * 60000 };
}
function reset(discard = false) {
  generation++;
  window.webkit.messageHandlers.panel.postMessage({action:'stopAudio'});
  if (discard || workerBusy) releaseWorker();
  if (current) { emit(current.id, 'cancelled'); current = null; }
  markIdle();
}
async function play(id, buffer, cached, token) {
  if (token !== generation) return;
  const bytes=new Uint8Array(buffer);
  const parts=[];
  for(let offset=0;offset<bytes.length;offset+=8192)parts.push(String.fromCharCode(...bytes.subarray(offset,offset+8192)));
  window.webkit.messageHandlers.panel.postMessage({action:'playAudio',id,value:btoa(parts.join(''))});
  emit(id,'playing',{cached});
}
export function playbackEnded(id,ok){
  if(current?.id!==id)return;
  current=null;markIdle();emit(id,ok?'ended':'error',ok?{}:{error:'Could not play the local WAV audio.'});
}
async function start(message) {
  generation++;
  const token = generation, id = message.id;
  current = { id }; idleSince = null; scheduleRelease();
  const text = validateSpeechText(message.text), preferences = validateSpeechPreferences(message.preferences);
  idleMinutes = validateSpeechIdleMinutes(message.idleMinutes ?? SPEECH_IDLE_DEFAULT_MINUTES);
  const epoch = await localCache.epoch('audio');
  const key = await digestKey([SPEECH_MODEL, SPEECH_REVISION, text, preferences.voice, preferences.speed]);
  const cached = await localCache.get('audio', key).catch(() => null);
  if (cached instanceof ArrayBuffer) { await play(id, cached, true, token); return; }
  if (token !== generation) return;
  worker ||= new Worker(new URL('speech-worker.bundle.js',import.meta.url), { type: 'module' });
  worker.onmessage = async ({ data }) => {
    if (data.id !== id || token !== generation) return;
    if (data.type === 'progress') emit(id, 'progress', { message: data.message });
    else if (data.type === 'error') { emit(id, 'error', { error: data.error }); reset(true); }
    else if (data.type === 'audio') {
      workerBusy = false;
      try {
        const wav = await wavBlob(data.samples, data.sampleRate).arrayBuffer();
        await localCache.put('audio', key, wav, { text, voice: preferences.voice, model: SPEECH_MODEL, expectedEpoch: epoch }).catch(() => {});
        if (token !== generation) return;
        await play(id, wav, false, token);
      } catch (error) { if (token === generation) { emit(id, 'error', { error: error.message }); reset(true); } }
    }
  };
  worker.onerror = event => { if (token === generation) { emit(id, 'error', { error: event.message || 'The local speech worker stopped.' }); reset(true); } };
  workerBusy = true;
  worker.postMessage({ id, action: 'generate', text, ...preferences });
}
function scheduleRelease(){
  const deadline = worker ? status().releaseAt : null;
  window.webkit.messageHandlers.panel.postMessage({action:'deadline',value:deadline});
}
export function checkIdle(){
  const state=status();
  if(!state.busy && state.releaseAt!==null && state.releaseAt<=Date.now()) releaseWorker();
  scheduleRelease();
}
export function configure(minutes){idleMinutes=validateSpeechIdleMinutes(minutes);checkIdle()}
export function stop(id){if(current && (!id || current.id===id))reset()}
export function speak(id,text,preferences,listener){
  stop();notify=listener;
  start({id,text,preferences,idleMinutes:preferences.speechIdleMinutes}).catch(error=>{
    if(current?.id===id){emit(id,'error',{error:error.message});reset(true)}
  });
}
