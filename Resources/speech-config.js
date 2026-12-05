import { detectMode, normalizeWord } from './shared.js';

export const SPEECH_MODEL = 'onnx-community/Kokoro-82M-v1.0-ONNX';
export const SPEECH_REVISION = '4685882';
export const VOICES = Object.freeze([
  { id: 'af_heart', name: 'Heart · American English', language: 'en-US' },
  { id: 'af_bella', name: 'Bella · American English', language: 'en-US' },
  { id: 'am_michael', name: 'Michael · American English', language: 'en-US' },
  { id: 'bf_emma', name: 'Emma · British English', language: 'en-GB' },
  { id: 'bf_isabella', name: 'Isabella · British English', language: 'en-GB' },
  { id: 'bm_george', name: 'George · British English', language: 'en-GB' }
]);
export const SPEECH_DEFAULTS = Object.freeze({ voice: 'af_heart', speed: 1 });
export { MODEL_IDLE_DEFAULT_MINUTES as SPEECH_IDLE_DEFAULT_MINUTES, validateModelIdleMinutes as validateSpeechIdleMinutes } from './model-idle.js';
export function validateSpeechPreferences(input) {
  const p = { ...SPEECH_DEFAULTS, ...input };
  if (!VOICES.some(voice => voice.id === p.voice) || ![0.75, 1, 1.25].includes(p.speed)) throw new Error('Choose an available voice and pronunciation speed.');
  return { voice: p.voice, speed: p.speed };
}
export function validateSpeechText(value) {
  if (typeof value !== 'string') throw new Error('Choose English text to pronounce.');
  const text = value.replace(/\s+/g, ' ').trim();
  if (!text || text.length > 1000 || !/[a-z]/i.test(text)) throw new Error('Pronunciation supports English words or short sentences up to 1,000 characters.');
  return detectMode(text) === 'word' ? normalizeWord(text) : text;
}
