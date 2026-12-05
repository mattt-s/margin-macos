import {analyze as query,speechPort as connectSpeech,native} from './runtime.js';
import {validateSelection,MAX_QUESTION,FOLLOW_UP_TURNS,friendlyError} from './shared.js';
const panel=document.querySelector('.panel'), form=document.querySelector('#entry'), field=form.querySelector('textarea'), settings=document.querySelector('iframe');
let selection,controller,speechError,activeSpeaker,speechPort;
function cancelAnalysis(){controller?.abort();controller=null}
function clear(){cancelAnalysis();cancelSpeech();panel.querySelector('.body')?.remove();panel.querySelector('form:not(#entry)')?.remove()}
window.closeLookup=clear;
window.openInput=()=>{window.desktop.stop();clear();settings.hidden=true;panel.hidden=false;form.hidden=false;field.value='';field.focus()};
window.openSettings=()=>{clear();panel.hidden=true;settings.hidden=false;if(!settings.hasAttribute('src'))settings.src='options.html'};
const header = panel.querySelector('header');
header.addEventListener('mousedown', event => {
  if (event.button === 0 && !event.target.closest('button') && event.isTrusted) {
    event.preventDefault();
    native('dragHeader');
  }
});
document.querySelector('#settings').onclick=()=>native('settings');
document.querySelector('#close').onclick=()=>native('close');
document.addEventListener('keydown',e=>{if(e.isComposing||e.keyCode===229)return;if(e.key==='Escape'){native('close');e.preventDefault()}else if(e.target===field && e.key==='Enter'&&!e.shiftKey){e.preventDefault();form.requestSubmit()}});
field.oninput=()=>field.setCustomValidity('');
form.onsubmit=e=>{e.preventDefault();try{selection=validateSelection({text:field.value})}catch(err){field.setCustomValidity(err.message);field.reportValidity();return}
form.hidden=true;panel.append(element('div','body'));native('result');analyze()};
function request(message,handlers){
  cancelAnalysis();const current=new AbortController();controller=current;
  query(message,current.signal,value=>{if(!current.signal.aborted)handlers.progress(value)}).then(result=>{
    if(!current.signal.aborted)handlers.done(result)
  }).catch(error=>{if(!current.signal.aborted)handlers.error(friendlyError(error))});
}
function element(tag, cls, text) { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; }
function button(text, cls, action, title) { const e = element('button', cls, text); e.type = 'button'; if (title) { e.title = title; e.setAttribute('aria-label', title); } e.addEventListener('click', action); return e; }
function updateSpeechControl(speaker, status) {
  const label = status ? 'Stop pronunciation' : speaker.label;
  speaker.button.textContent = status ? 'Stop' : '🔊 Listen';
  speaker.button.title = label;
  speaker.button.setAttribute('aria-label', label);
  speaker.button.toggleAttribute('data-speaking', Boolean(status));
  speaker.status.textContent = status;
}
function cancelSpeech() {

  const port = speechPort;
  speechPort = null;
  if (port) { try { port.postMessage({ type: 'stop' }); port.disconnect(); } catch {} }
  if (activeSpeaker) updateSpeechControl(activeSpeaker, '');
  activeSpeaker = null;
  if (speechError) speechError.textContent = '';
}
function speak(text, speaker) {
  if (activeSpeaker === speaker) { cancelSpeech(); return; }
  cancelSpeech();
  activeSpeaker = speaker;
  updateSpeechControl(speaker, 'Generating');
  const finish = (error = '') => {
    cancelSpeech();
    if (speechError) speechError.textContent = error;
  };
  try {
    const port = connectSpeech(); speechPort = port;
    port.onMessage.addListener(message => {
      if (port !== speechPort) return;
      if (message.type === 'playing') updateSpeechControl(speaker, 'Playing');
      if (message.type === 'ended' || message.type === 'cancelled') finish();
      if (message.type === 'error') finish(message.error || 'Could not play pronunciation.');
    });
    port.postMessage({ type: 'speak', text });
  } catch { finish('Could not start local pronunciation.'); }
}
function speechControl(text, label, disabled = false) {
  const control = element('div', 'speech-control');
  const speaker = {
    button: button('🔊 Listen', 'listen', () => speak(text, speaker), label),
    status: element('div', 'speech-status'),
    label
  };
  speaker.button.disabled = disabled;
  speaker.status.setAttribute('role', 'status');
  control.append(speaker.button, speaker.status);
  return control;
}
function analyze() {
  cancelAnalysis(); cancelSpeech();
  const body = panel.querySelector('.body'); body.replaceChildren();
  const selectionBar = element('div', 'selection-bar');
  const detail = selection.mode === 'word' ? element('div', 'part') : element('p', 'meaning');
  detail.setAttribute('aria-live', 'polite');
  selectionBar.append(element('div', `selection ${selection.mode}`, selection.text), speechControl(selection.text, 'Pronounce selected text'), detail);
  speechError = element('div', 'speech-error'); speechError.setAttribute('role', 'status');
  body.append(selectionBar, speechError);
  const result = element('div'); result.setAttribute('aria-live', 'polite');
  const loading = element('div', 'loading'); loading.append(element('span', 'spinner'), document.createTextNode('Asking your local model…')); result.append(loading); body.append(result);
  const showError = message => {
    detail.textContent = '';
    result.replaceChildren(element('div', 'error', message || 'Could not get an explanation.'));
    result.append(button('Open settings', 'action', () => native('settings')), button('Try again', 'secondary', analyze));
  };
  const showResult = (data, partial = false) => {
    const text = (data.mode === 'word' ? data.partOfSpeech : data.translation) || '';
    if (detail.textContent !== text) detail.textContent = text;
    result.replaceChildren();
    renderResult(result, data, partial);
  };
  request({ type: 'analyze', selection: { text: selection.text } }, {
    progress(data) {
      if (data.meaning || data.translation) {
        showResult(data, true);
        loading.lastChild.textContent = 'Writing your explanation…'; result.append(loading);
      }
    },
    done(data) {
      showResult(data.result);
      const cacheLabel = data.cached ? ' · From local cache' : '';
      body.append(element('div', 'foot', `${data.model}${cacheLabel} · AI explanations can make mistakes.`));
      addComposer(body, data.result);
    },
    error: showError
  });
}
function addComposer(body, result) {
  const history = [];
  const form = element('form', 'composer'), input = element('input');
  input.placeholder = 'Ask a follow-up…';
  input.setAttribute('aria-label', 'Ask a follow-up about this explanation');
  input.maxLength = MAX_QUESTION;
  input.autocomplete = 'off';
  const submit = element('button', 'action', 'Send');
  submit.type = 'submit';
  let busy = false, failedTurn;
  const update = () => { submit.disabled = busy || !input.value.trim(); };
  input.addEventListener('input', update);
  form.addEventListener('keydown', event => {
    if (event.key !== 'Escape' || event.isComposing) event.stopPropagation();
    if (event.key === 'Enter' && event.isComposing) event.preventDefault();
  });
  form.addEventListener('submit', event => {
    event.preventDefault();
    const question = input.value.trim();
    if (busy || !question) return;
    failedTurn?.remove(); failedTurn = null;
    const turn = element('div', 'turn'), reply = element('p', 'reply', 'Asking your local model…');
    turn.append(element('p', 'question', question), reply);
    body.append(turn); body.scrollTop = body.scrollHeight;
    busy = true; input.value = ''; input.readOnly = true; update(); input.focus({ preventScroll: true });
    const finish = () => { busy = false; input.readOnly = false; update(); };
    const write = value => {
      const atBottom = body.scrollHeight - body.scrollTop - body.clientHeight < 24;
      reply.textContent = value;
      if (atBottom) body.scrollTop = body.scrollHeight;
    };
    request({ type: 'followUp', selection: { text: selection.text }, explanation: JSON.stringify(result), history, question }, {
      progress: write,
      done({ result: answer }) {
        write(answer); history.push({ question, answer });
        if (history.length > FOLLOW_UP_TURNS) history.shift();
        finish();
      },
      error(message) {
        reply.classList.add('error'); reply.setAttribute('role', 'alert'); write(message);
        failedTurn = turn; input.value = question; finish();
      }
    });
  });
  update(); form.append(input, submit); panel.append(form);
}
function exampleRow(english, chinese, label, partial) {
  const row = element('div', 'example');
  if (english) row.append(element('p', 'english', english));
  if (chinese) row.append(element('p', 'chinese', chinese));
  if (english) row.append(speechControl(english, label, partial));
  return row;
}
function renderResult(target, data, partial = false) {
  if (data.mode === 'word') {
    target.append(element('p', 'meaning', data.meaning));
    const examples = Array.isArray(data.examples) ? data.examples.filter(item => item && (item.english || item.chinese)) : [];
    if (examples.length) target.append(element('h3', '', 'Examples'));
    for (const [index, item] of examples.entries()) target.append(exampleRow(item.english, item.chinese, `Pronounce example ${index + 1}`, partial));
  } else {
    const phrases = Array.isArray(data.phrases) ? data.phrases.filter(item => item?.phrase) : [];
    if (phrases.length) target.append(element('h3', '', 'Phrases'));
    for (const item of phrases) {
      const row = element('div', 'phrase');
      row.append(element('strong', '', item.phrase));
      if (item.meaning) row.append(' ', element('span', 'chinese', item.meaning));
      if (item.explanation) row.append(element('p', '', item.explanation));
      target.append(row);
    }
    if (data.structure || data.grammar) target.append(element('h3', '', 'Structure and grammar'));
    if (data.structure) target.append(element('div', 'structure', data.structure));
    if (data.grammar) target.append(element('p', '', data.grammar));
    if (data.pattern) target.append(element('h3', '', 'Pattern'), element('div', 'structure', data.pattern));
    if (data.patternExample || data.patternTranslation) target.append(exampleRow(data.patternExample, data.patternTranslation, 'Pronounce the pattern example', partial));
  }
}

// Keep the top edge fixed as streaming text grows, including when the user follows up.
let layoutPending = false;
new MutationObserver(() => {
  if (layoutPending || !form.hidden || panel.hidden) return;
  layoutPending = true;
  requestAnimationFrame(() => {
    layoutPending = false;
    const body = panel.querySelector('.body');
    if (!body || panel.hidden) return;
    const header = panel.querySelector('header').offsetHeight;
    const composer = panel.querySelector('form:not(#entry)')?.offsetHeight || 0;
    native('result', Math.ceil(header + body.scrollHeight + composer + 3));
  });
}).observe(panel, {childList:true, subtree:true, characterData:true});
native('ready');
