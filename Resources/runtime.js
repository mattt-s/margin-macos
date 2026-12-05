import {DEFAULTS, validatePreferences, validateSelection, normalizeWord, friendlyError} from './shared.js';
import {localCache,digestKey} from './cache.js';
import {PACKAGED_SPEECH} from './speech-assets.js';
import {listModels,getModelInfo,analyzeWithOllama,followUpWithOllama} from './ollama.js';
import {SPEECH_DEFAULTS,validateSpeechPreferences,validateSpeechIdleMinutes} from './speech-config.js';
import * as speech from './speech.js';

export const prefs = () => ({...DEFAULTS,...SPEECH_DEFAULTS,speechIdleMinutes:5,...JSON.parse(localStorage.getItem('preferences') || '{}')});
function save(patch) {
  localStorage.setItem('preferences', JSON.stringify({...prefs(),...patch}));
  if ('enabled' in patch) native('enabled',patch.enabled);
  return patch;
}
export function native(action,value=null){ window.webkit.messageHandlers.panel.postMessage({action,value}); }
export async function command({action,...data}) {
  const p=prefs();
  switch(action){
    case 'preferences': return p;
    case 'savePreferences': return save(validatePreferences(data.preferences));
    case 'openSettings': native('settings');return;
    case 'status': {
      try {
        const models=await listModels(p.ollamaUrl);
        const sample=models.find(m=>m.name===p.model) || models[0];
        if(sample) await getModelInfo(p.ollamaUrl,sample.name,{refresh:true});
        return {connected:true,models,endpoint:p.ollamaUrl};
      } catch(e){return {connected:false,models:[],endpoint:p.ollamaUrl,error:friendlyError(e)}}
    }
    case 'speechPreferences': return validateSpeechPreferences(p);
    case 'saveSpeechPreferences': speech.stop();return save(validateSpeechPreferences(data.preferences));
    case 'speechIdlePreferences': return {minutes:p.speechIdleMinutes};
    case 'saveSpeechIdlePreferences': {
      const minutes=validateSpeechIdleMinutes(data.minutes);
      save({speechIdleMinutes:minutes});speech.configure(minutes);return {minutes};
    }
    case 'speechRuntimeStatus': return speech.status();
    case 'cacheSnapshot': return {...await localCache.snapshot(),assets:PACKAGED_SPEECH};
    case 'saveCachePolicy': return localCache.setPolicy(data.policy);
    case 'clearCache': if(data.kind!=='text')speech.stop();return localCache.clear(data.kind);
    case 'removeCacheEntry': return localCache.remove(data.id);
    default: throw Error('Unknown command');
  }
}
export async function analyze(message,signal,onProgress) {
  const p=prefs(); if(!p.enabled)throw Error('Margin is paused.');
  p.modelIdleMinutes=p.speechIdleMinutes;
  const selection=validateSelection(message.selection);
  const options={signal,onProgress};
  if(message.type==='followUp')return followUpWithOllama(selection,message,p,options);
  let key,epoch;
  if(selection.mode==='word'){
    selection.text=normalizeWord(selection.text);
    key=await digestKey(['word-v1',selection.text,p.model,p.chinese,p.ollamaUrl]);
    epoch=await localCache.epoch('text');const hit=await localCache.get('text',key);
    if(hit)return {...hit,cached:true};
  }
  const result=await analyzeWithOllama(selection,p,options);
  if(key&&!signal.aborted)await localCache.put('text',key,result,{text:selection.text,model:p.model,expectedEpoch:epoch});
  return result;
}
export function speechPort(){
  let notify=()=>{},id=crypto.randomUUID();
  return {onMessage:{addListener(fn){notify=fn}},
    postMessage(msg){
      if(msg.type==='speak')speech.speak(id,msg.text,prefs(),notify);
      if(msg.type==='stop')speech.stop(id);
    },disconnect(){speech.stop(id)}};
}
window.desktop={command,speechPort,prefs,save,native,playbackEnded:speech.playbackEnded,checkIdle:speech.checkIdle,stop:speech.stop};
native('enabled',prefs().enabled);
