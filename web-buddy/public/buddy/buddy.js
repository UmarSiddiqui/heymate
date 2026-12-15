// HeyMate web buddy: an AI cursor that walks people through a web app or
// drives it for them. Framework-free; the host app supplies a manifest of
// controls (data-buddy-id), a getContext() snapshot and an optional offline
// planner.
//
//   createBuddy({ manifest, getContext, localPlan, endpoint, examples })

import { validatePlan, compileManifest, findElementSpec } from './plan.js';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const sel = (id) => `[data-buddy-id="${CSS.escape(id)}"]`;
const byId = (id) => document.querySelector(sel(id));
const isVisible = (el) => !!el && el.isConnected && el.getClientRects().length > 0 && getComputedStyle(el).visibility !== 'hidden';
const escHtml = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const rich = (s) => escHtml(s).replace(/\*\*(.+?)\*\*/g, '<strong>$1</strong>');
const plain = (s) => String(s ?? '').replace(/\*\*/g, '');
const norm = (v) => String(v ?? '').trim().toLowerCase().replace(/^[$€£¥]/, '');

class Cancelled extends Error {}
class SwitchToWalk extends Error {}

const CURSOR_SVG = `<svg class="bd-arrow" width="30" height="34" viewBox="0 0 30 34" aria-hidden="true">
  <defs><linearGradient id="bd-g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#5B9BFF"/><stop offset="1" stop-color="#2563EB"/></linearGradient></defs>
  <path d="M4 3 L4 27 L10.2 21.2 L14.6 30.6 L19 28.6 L14.7 19.4 L23.4 19 Z" fill="url(#bd-g)" stroke="#fff" stroke-width="2.2" stroke-linejoin="round"/>
</svg>`;

export function createBuddy({ manifest, getContext, localPlan, endpoint = '/api/plan', examples = [], name = 'Mate' }) {
  const compiled = compileManifest(manifest);

  // ---------- DOM ----------
  const root = document.createElement('div');
  root.className = 'bd-root';
  root.innerHTML = `
    <div class="bd-spot" hidden></div>
    <div class="bd-ripple" hidden></div>
    <button class="bd-help" type="button" aria-haspopup="dialog" aria-label="Get help from ${escHtml(name)}">
      <span class="bd-help-dot"></span><span>Help</span>
    </button>
    <div class="bd-composer" role="dialog" aria-label="Ask ${escHtml(name)} for help" hidden>
      <div class="bd-c-head">
        <span class="bd-avatar" aria-hidden="true"></span>
        <div><strong>Hey, I'm ${escHtml(name)}.</strong><span>What do you want to get done?</span></div>
        <button class="bd-x" type="button" aria-label="Close">×</button>
      </div>
      <form class="bd-c-form">
        <textarea rows="2" aria-label="Your question" placeholder="Ask or say anything, e.g. “change the price of the Rain Jacket to $119”"></textarea>
        <div class="bd-c-row">
          <button class="bd-mic" type="button" aria-label="Speak your question" title="Speak">
            <svg width="18" height="18" viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M12 15a3 3 0 0 0 3-3V6a3 3 0 1 0-6 0v6a3 3 0 0 0 3 3Zm5-3a5 5 0 0 1-10 0H5a7 7 0 0 0 6 6.92V21h2v-2.08A7 7 0 0 0 19 12h-2Z"/></svg>
          </button>
          <span class="bd-c-status" aria-live="polite"></span>
          <button class="bd-send" type="submit">Ask</button>
        </div>
      </form>
      <div class="bd-examples">${examples.map((e) => `<button type="button" class="bd-chip">${escHtml(e)}</button>`).join('')}</div>
    </div>
    <div class="bd-cursor" hidden>
      ${CURSOR_SVG}
      <div class="bd-bubble" role="status" aria-live="polite"></div>
    </div>`;
  document.body.appendChild(root);

  const $ = (s) => root.querySelector(s);
  const helpBtn = $('.bd-help');
  const composer = $('.bd-composer');
  const textarea = $('textarea');
  const micBtn = $('.bd-mic');
  const cStatus = $('.bd-c-status');
  const cursor = $('.bd-cursor');
  const bubble = $('.bd-bubble');
  const spot = $('.bd-spot');
  const ripple = $('.bd-ripple');

  const state = {
    x: 0, y: 0, moving: false,
    anchorId: null,      // element the cursor/spotlight is tracking
    runId: 0,            // bumps on cancel
    mode: null,          // 'walk' | 'do'
    pauseRequested: false,
    busy: false,
    voice: false,        // question came in by voice -> speak replies
  };

  // ---------- composer ----------
  function openComposer(prefill = '') {
    composer.hidden = false;
    helpBtn.classList.add('open');
    textarea.value = prefill;
    cStatus.textContent = '';
    state.voice = false;
    setTimeout(() => textarea.focus(), 0);
  }
  function closeComposer() {
    composer.hidden = true;
    helpBtn.classList.remove('open');
    stopListening();
  }
  helpBtn.addEventListener('click', () => {
    if (state.busy) return;
    composer.hidden ? openComposer() : closeComposer();
  });
  $('.bd-x').addEventListener('click', closeComposer);
  root.querySelectorAll('.bd-chip').forEach((c) => c.addEventListener('click', () => { textarea.value = c.textContent; submit(); }));
  $('.bd-c-form').addEventListener('submit', (e) => { e.preventDefault(); submit(); });
  textarea.addEventListener('keydown', (e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); submit(); } });

  function submit() {
    const q = textarea.value.trim();
    if (!q) { textarea.focus(); return; }
    closeComposer();
    start(q).catch((err) => { if (!(err instanceof Cancelled)) { console.error(err); fail(err); } });
  }

  // ---------- voice in / out ----------
  const Recognition = window.SpeechRecognition || window.webkitSpeechRecognition;
  let recog = null;
  if (!Recognition) {
    micBtn.disabled = true;
    micBtn.title = 'Voice input needs Chrome, Edge or Safari';
  }
  micBtn.addEventListener('click', () => (recog ? stopListening() : listen()));
  function listen() {
    recog = new Recognition();
    recog.lang = navigator.language || 'en-US';
    recog.interimResults = true;
    recog.continuous = false;
    let finalText = '';
    micBtn.classList.add('live');
    cStatus.textContent = 'Listening…';
    recog.onresult = (e) => {
      let interim = '';
      for (let i = e.resultIndex; i < e.results.length; i++) {
        if (e.results[i].isFinal) finalText += e.results[i][0].transcript; else interim += e.results[i][0].transcript;
      }
      textarea.value = (finalText + interim).trim();
    };
    recog.onerror = (e) => { cStatus.textContent = e.error === 'not-allowed' ? 'Microphone blocked. Type instead.' : 'Didn’t catch that. Try again or type.'; };
    recog.onend = () => {
      micBtn.classList.remove('live');
      recog = null;
      if (textarea.value.trim() && finalText) { cStatus.textContent = ''; submit(); state.voice = true; }
      else if (cStatus.textContent === 'Listening…') cStatus.textContent = '';
    };
    recog.start();
  }
  function stopListening() { try { recog?.stop(); } catch { /* already stopped */ } }
  function speak(text) {
    if (!state.voice || !('speechSynthesis' in window)) return;
    speechSynthesis.cancel();
    const u = new SpeechSynthesisUtterance(plain(text));
    u.rate = 1.05;
    speechSynthesis.speak(u);
  }

  // ---------- cursor + bubble ----------
  function showCursorAt(x, y) {
    cursor.hidden = false;
    cursor.classList.remove('leaving');
    cursor.style.transition = 'none';
    setPos(x, y);
    requestAnimationFrame(() => cursor.classList.add('in'));
  }
  function setPos(x, y) {
    state.x = x; state.y = y;
    cursor.style.transform = `translate(${Math.round(x)}px, ${Math.round(y)}px)`;
    placeBubble();
  }
  async function moveTo(x, y) {
    const d = Math.hypot(x - state.x, y - state.y);
    if (d < 2) return;
    const ms = Math.max(280, Math.min(900, d * 0.9));
    state.moving = true;
    cursor.style.transition = `transform ${ms}ms cubic-bezier(.22,.8,.24,1)`;
    setPos(x, y);
    await sleep(ms + 20);
    cursor.style.transition = 'none';
    state.moving = false;
  }
  function placeBubble() {
    const w = bubble.offsetWidth || 320;
    const h = bubble.offsetHeight || 120;
    cursor.classList.toggle('flip-x', state.x + 34 + w > innerWidth - 12);
    cursor.classList.toggle('flip-y', state.y + 36 + h > innerHeight - 12);
  }

  // content: { text, buttons: [{label, kind, onClick}], input: {...}, note, thinking }
  function setBubble({ text = '', buttons = [], input = null, note = '', thinking = false, html = '' } = {}) {
    bubble.innerHTML = `
      ${thinking ? '<div class="bd-dots" aria-label="Thinking"><i></i><i></i><i></i></div>' : ''}
      ${text ? `<p>${rich(text)}</p>` : ''}${html}
      ${input ? `<form class="bd-ask"><input ${input.options ? 'hidden' : ''} aria-label="${escHtml(input.label || 'Answer')}" placeholder="${escHtml(input.placeholder || '')}"><button class="bd-btn primary" type="submit"${input.options ? ' hidden' : ''}>OK</button></form>` : ''}
      ${input?.options ? `<div class="bd-opts">${input.options.map((o, i) => `<button type="button" class="bd-btn" data-opt="${i}">${escHtml(o.label)}</button>`).join('')}</div>` : ''}
      ${buttons.length ? `<div class="bd-actions">${buttons.map((b, i) => `<button type="button" class="bd-btn ${b.kind || ''}" data-i="${i}">${escHtml(b.label)}</button>`).join('')}</div>` : ''}
      ${note ? `<div class="bd-note">${rich(note)}</div>` : ''}`;
    bubble.querySelectorAll('[data-i]').forEach((b) => b.addEventListener('click', (e) => { e.stopPropagation(); buttons[b.dataset.i].onClick(); }));
    if (input) {
      const f = bubble.querySelector('.bd-ask');
      const inp = f.querySelector('input');
      f.addEventListener('submit', (e) => { e.preventDefault(); if (inp.value.trim()) input.onSubmit(inp.value.trim()); else inp.focus(); });
      bubble.querySelectorAll('[data-opt]').forEach((b) => b.addEventListener('click', () => input.onSubmit(input.options[b.dataset.opt].value)));
      if (!input.options) setTimeout(() => inp.focus(), 30);
    }
    placeBubble();
    if (text && !thinking) speak(text);
  }

  // Resolves with the clicked button's value.
  function choose(text, choices, extra = {}) {
    return new Promise((resolve) => setBubble({ ...extra, text, buttons: choices.map((c) => ({ ...c, onClick: () => resolve(c.value) })) }));
  }

  // ---------- spotlight / tracking loop ----------
  function anchorPoint(el) {
    const r = el.getBoundingClientRect();
    const isField = el.matches('input:not([type=checkbox]):not([type=radio]), textarea, select');
    // Fields: point past where short text ends so the arrow doesn't hide what's typed.
    return { x: isField ? r.left + Math.min(150, r.width - 22) : r.left + r.width / 2, y: r.top + r.height / 2 };
  }
  function track() {
    if (state.anchorId) {
      const el = byId(state.anchorId);
      if (isVisible(el)) {
        const r = el.getBoundingClientRect();
        spot.hidden = false;
        Object.assign(spot.style, { left: `${r.left - 6}px`, top: `${r.top - 6}px`, width: `${r.width + 12}px`, height: `${r.height + 12}px` });
        if (!state.moving) {
          const p = anchorPoint(el);
          if (Math.abs(p.x - state.x) > 1 || Math.abs(p.y - state.y) > 1) setPos(p.x, p.y);
        }
      } else spot.hidden = true;
    } else spot.hidden = true;
    requestAnimationFrame(track);
  }
  requestAnimationFrame(track);

  async function point(el, id) {
    const r = el.getBoundingClientRect();
    if (r.top < 60 || r.bottom > innerHeight - 60) {
      el.scrollIntoView({ block: 'center', behavior: 'smooth' });
      await sleep(380);
    }
    state.anchorId = null;
    const p = anchorPoint(el);
    await moveTo(p.x, p.y);
    state.anchorId = id;
  }

  async function waitForTarget(id, ms = 5000) {
    const t0 = performance.now();
    while (performance.now() - t0 < ms) {
      const el = byId(id);
      if (isVisible(el)) return el;
      await sleep(80);
    }
    return null;
  }

  // ---------- planning ----------
  function context() {
    const ctx = getContext();
    const visible = [...document.querySelectorAll('[data-buddy-id]')].filter(isVisible).map((e) => e.dataset.buddyId).slice(0, 250);
    return { ...ctx, visibleTargets: visible };
  }

  async function getPlan(question) {
    const ctx = context();
    let raw = null; let source = 'claude'; let note = '';
    try {
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), 60000);
      const res = await fetch(endpoint, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ question, context: ctx, manifest }),
        signal: ctrl.signal,
      });
      clearTimeout(timer);
      const body = await res.json().catch(() => ({}));
      if (!res.ok) throw Object.assign(new Error(body.error || `HTTP ${res.status}`), { code: body.code });
      raw = body.plan;
    } catch (err) {
      if (!localPlan) throw err;
      raw = localPlan(question, ctx);
      source = 'local';
      note = err.code === 'no_credentials' ? 'Offline planner (no Claude key on the server)' : 'Offline planner (Claude unavailable)';
    }
    const { plan, dropped } = validatePlan(raw, manifest);
    if (dropped.length) console.warn('[buddy] dropped steps', dropped);
    return { plan, source, note };
  }

  // ---------- running ----------
  function guard(runId) { if (runId !== state.runId) throw new Cancelled(); }

  async function start(question) {
    const runId = ++state.runId;
    state.busy = true;
    helpBtn.classList.add('busy');
    const hb = helpBtn.getBoundingClientRect();
    showCursorAt(hb.left + hb.width / 2 - 10, hb.top - 8);
    setBubble({ thinking: true, text: `“${question}”` });
    await moveTo(Math.min(hb.left - 40, innerWidth - 380), hb.top - 170);

    const { plan, source, note } = await getPlan(question);
    guard(runId);
    const footer = source === 'claude' ? 'Planned by Claude' : note;

    if (!plan.understood || !plan.steps.length) {
      const again = await choose(plan.clarification || plan.summary || 'I couldn’t work out how to do that here.', [
        { label: 'Ask again', value: 'again', kind: 'primary' },
        { label: 'Close', value: 'close', kind: 'ghost' },
      ], { note: footer });
      await finish(runId, null, true);
      if (again === 'again') openComposer(question);
      return;
    }

    const actionable = plan.steps.filter((s) => s.action !== 'say').length;
    const mode = await choose(`${plan.summary} Want me to walk you through it, or do it for you?`, [
      { label: 'Walk me through it', value: 'walk', kind: 'primary' },
      { label: 'Do it for me', value: 'do', kind: 'primary alt' },
      { label: 'Cancel', value: 'cancel', kind: 'ghost' },
    ], { note: `${actionable} step${actionable === 1 ? '' : 's'} · ${footer}` });
    guard(runId);
    if (mode === 'cancel') return finish(runId, null, true);
    state.mode = mode;
    await runSteps(plan, runId);
  }

  async function runSteps(plan, runId) {
    const steps = plan.steps.slice();
    for (let i = 0; i < steps.length; i++) {
      guard(runId);
      const step = steps[i];
      const progress = `Step ${i + 1} of ${steps.length}`;

      if (step.action === 'say') {
        state.anchorId = null;
        await choose(step.say, [{ label: 'Got it', value: 'ok', kind: 'primary' }], { note: progress });
        continue;
      }

      let el = await waitForTarget(step.target, 2500);
      guard(runId);
      if (!el) {
        // Hidden behind a tab or similar? Insert the reveal click the plan forgot.
        const spec = findElementSpec(compiled, step.target);
        if (spec?.reveal && byId(spec.reveal) && step.target !== spec.reveal) {
          steps.splice(i, 0, { action: 'click', target: spec.reveal, value: '', ask: '', say: `Open the **${findElementSpec(compiled, spec.reveal)?.label || spec.reveal}** tab`, confirm: false });
          i--;
          continue;
        }
        el = await waitForTarget(step.target, 3500);
        guard(runId);
      }
      if (!el) {
        state.anchorId = null;
        const r = await choose(`I can’t find **${labelFor(step)}** on screen right now.`, [
          { label: 'Try again', value: 'retry', kind: 'primary' },
          { label: 'Skip this step', value: 'skip' },
          { label: 'Stop', value: 'stop', kind: 'ghost' },
        ], { note: progress });
        if (r === 'retry') { i--; continue; }
        if (r === 'skip') continue;
        return finish(runId, null, true);
      }

      await point(el, step.target);
      guard(runId);

      if (state.mode === 'walk') {
        const how = await walkStep(step, el, progress, runId);
        guard(runId);
        if (how === 'stop') return finish(runId, null, true);
        if (how === 'do-one' || how === 'do-rest') {
          if (how === 'do-rest') state.mode = 'do';
          await doStep(step, byId(step.target) || el, progress, runId);
        }
      } else {
        await doStep(step, el, progress, runId);
      }
      guard(runId);
      await sleep(state.mode === 'do' ? 220 : 120);
    }
    await finish(runId, plan.summary.replace(/\.$/, ''));
  }

  function labelFor(step) {
    const spec = findElementSpec(compiled, step.target);
    if (spec?.label && spec.label !== 'Product name' && spec.label !== 'Row checkbox') return spec.label;
    const el = byId(step.target);
    return elementLabel(el) || spec?.label || step.target;
  }
  function elementLabel(el) {
    if (!el) return '';
    const aria = el.getAttribute('aria-label');
    if (aria) return aria;
    if (el.labels?.[0]) return el.labels[0].childNodes[0]?.textContent.trim() || el.labels[0].textContent.trim();
    if (el.closest('label')) return el.closest('label').childNodes[0]?.textContent.trim();
    return (el.textContent || el.placeholder || '').trim().slice(0, 40);
  }
  function optionText(el, value) {
    const o = el?.options && [...el.options].find((x) => x.value === value || norm(x.textContent) === norm(value));
    return o ? o.textContent.trim() : value;
  }
  function resolveOption(el, value) {
    if (!el?.options) return value;
    const o = [...el.options].find((x) => x.value === value) ||
      [...el.options].find((x) => norm(x.value) === norm(value) || norm(x.textContent) === norm(value)) ||
      [...el.options].find((x) => x.value && norm(x.textContent).includes(norm(value)));
    return o ? o.value : value;
  }

  // Walkthrough: point, explain, wait for the person to do it.
  function walkStep(step, el, progress, runId) {
    return new Promise((resolve) => {
      const offs = [];
      const on = (type, fn, capture = true) => { document.addEventListener(type, fn, capture); offs.push(() => document.removeEventListener(type, fn, capture)); };
      let settled = false;
      const done = (how) => { if (settled) return; settled = true; offs.forEach((f) => f()); clearInterval(poll); resolve(how); };
      const inTarget = (e) => e.target instanceof Element && !root.contains(e.target) && e.target.closest(sel(step.target));
      const poll = setInterval(() => { if (runId !== state.runId) done('stop'); }, 200);

      const expected = step.action === 'select' ? resolveOption(el, step.value) : step.value;
      let hint = '';
      if (step.action === 'click') {
        on('click', (e) => { if (inTarget(e)) setTimeout(() => done('user'), 50); });
      } else if (step.action === 'type') {
        let t;
        const check = (e) => {
          if (!inTarget(e)) return;
          const v = e.target.value;
          clearTimeout(t);
          if (expected && norm(v) === norm(expected)) t = setTimeout(() => done('user'), 450);
        };
        on('input', check);
        on('keydown', (e) => { if (e.key === 'Enter' && inTarget(e) && e.target.value.trim() && e.target.tagName !== 'TEXTAREA') { e.preventDefault(); done('user'); } });
        hint = expected ? 'I’ll move on once it matches, or press Next.' : 'Press Next when you’re done.';
      } else if (step.action === 'select') {
        on('change', (e) => { if (inTarget(e) && (!expected || e.target.value === expected)) setTimeout(() => done('user'), 150); });
      }

      const buttons = [];
      if (step.action === 'type') buttons.push({ label: 'Next', kind: 'primary', onClick: () => done('user') });
      buttons.push({ label: 'Do this step', onClick: () => done('do-one') });
      buttons.push({ label: 'Do the rest', onClick: () => done('do-rest') });
      buttons.push({ label: 'Stop', kind: 'ghost', onClick: () => done('stop') });
      setBubble({
        text: step.say + (step.confirm ? ' ⚠️ This can’t be undone.' : ''),
        buttons,
        note: [progress, hint].filter(Boolean).join(' · '),
      });
    });
  }

  // Do-it mode: move, click, type, select, visibly.
  async function doStepRaw(step, el, progress, runId) {
    const label = labelFor(step);
    let value = step.value;

    if (step.action !== 'click' && !value) {
      state.anchorId = step.target;
      value = await askValue(step, el, progress);
      guard(runId);
    }
    if (step.confirm) {
      const ok = await choose(`${step.action === 'click' ? `I’m about to click **${label}**.` : step.say} This can’t be undone. Go ahead?`, [
        { label: 'Yes, go ahead', value: true, kind: 'primary danger' },
        { label: 'Cancel', value: false, kind: 'ghost' },
      ], { note: progress });
      guard(runId);
      if (!ok) { await finish(runId, null, true); throw new Cancelled(); }
    }

    const stopBtn = [{ label: 'Stop', kind: 'ghost', onClick: () => { state.pauseRequested = true; } }];
    el = byId(step.target) || el;

    if (step.action === 'click') {
      setBubble({ text: `Clicking **${label}**`, buttons: stopBtn, note: progress });
      await checkpoint(runId);
      await sleep(260);
      await press(el);
      el.click();
    } else if (step.action === 'type') {
      setBubble({ text: `Typing **${value}** into **${label}**`, buttons: stopBtn, note: progress });
      await checkpoint(runId);
      await press(el);
      el.focus();
      setValue(el, '');
      for (let i = 1; i <= value.length; i++) {
        await checkpoint(runId);
        setValue(el, value.slice(0, i));
        el.dispatchEvent(new Event('input', { bubbles: true }));
        await sleep(value.length > 40 ? 12 : 38 + Math.random() * 30);
      }
      el.dispatchEvent(new Event('change', { bubbles: true }));
      await sleep(180);
    } else if (step.action === 'select') {
      const v = resolveOption(el, value);
      setBubble({ text: `Choosing **${optionText(el, v)}** for **${label}**`, buttons: stopBtn, note: progress });
      await checkpoint(runId);
      await sleep(240);
      await press(el);
      el.focus();
      setValue(el, v);
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
      await sleep(260);
    }
  }

  function askValue(step, el, progress) {
    const question = step.ask || `What should I enter for **${labelFor(step)}**?`;
    return new Promise((resolve) => {
      if (step.action === 'select' && el?.options) {
        const options = [...el.options].filter((o) => o.value).slice(0, 10).map((o) => ({ label: o.textContent.trim(), value: o.value }));
        setBubble({ text: question, input: { options, onSubmit: resolve }, note: progress });
      } else {
        setBubble({ text: question, input: { placeholder: 'Type your answer', label: question, onSubmit: resolve }, note: progress });
      }
    });
  }

  function setValue(el, v) {
    const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : el instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
    const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
    setter ? setter.call(el, v) : (el.value = v); // native setter so React-style apps notice
  }

  async function press(el) {
    const p = anchorPoint(el);
    cursor.classList.add('press');
    ripple.hidden = false;
    ripple.style.left = `${p.x}px`;
    ripple.style.top = `${p.y}px`;
    ripple.classList.remove('go'); void ripple.offsetWidth; ripple.classList.add('go');
    await sleep(140);
    cursor.classList.remove('press');
  }

  // Lets the person interrupt do-it mode (Stop button or Esc).
  async function checkpoint(runId) {
    guard(runId);
    if (!state.pauseRequested) return;
    state.pauseRequested = false;
    const r = await choose('Paused. You’re in control.', [
      { label: 'Keep going', value: 'do', kind: 'primary' },
      { label: 'Walk me through the rest', value: 'walk' },
      { label: 'Stop', value: 'stop', kind: 'ghost' },
    ]);
    guard(runId);
    if (r === 'stop') { await finish(runId, null, true); throw new Cancelled(); }
    state.mode = r;
    if (r === 'walk') throw new SwitchToWalk();
  }

  async function finish(runId, summary, quiet = false) {
    if (runId !== state.runId) return;
    state.anchorId = null;
    spot.hidden = true;
    if (!quiet) {
      setBubble({ text: `All done! ${summary ? summary + '.' : ''}`, buttons: [{ label: 'Thanks', kind: 'primary', onClick: () => leave(runId) }] });
      cursor.classList.add('done');
      setTimeout(() => leave(runId), 6000);
    } else {
      leave(runId);
    }
    state.busy = false;
    helpBtn.classList.remove('busy');
  }
  async function leave(runId) {
    if (runId !== state.runId) return;
    cursor.classList.remove('done');
    if (cursor.hidden) return;
    const hb = helpBtn.getBoundingClientRect();
    bubble.innerHTML = '';
    cursor.classList.add('leaving');
    await moveTo(hb.left + hb.width / 2, hb.top + hb.height / 2);
    if (runId === state.runId && !state.busy) { cursor.hidden = true; cursor.classList.remove('in', 'leaving'); }
  }
  function cancel() {
    state.runId++;
    state.anchorId = null;
    spot.hidden = true;
    state.busy = false;
    helpBtn.classList.remove('busy');
    if ('speechSynthesis' in window) speechSynthesis.cancel();
    leave(state.runId);
  }
  function fail(err) {
    state.anchorId = null;
    choose(`Something went wrong: ${err.message || err}`, [{ label: 'Close', value: 'x', kind: 'ghost' }]).then(() => cancel());
    state.busy = false;
    helpBtn.classList.remove('busy');
  }

  // A pause that switches to walkthrough re-enters runSteps on the same step.
  async function doStep(step, el, progress, runId) {
    try { return await doStepRaw(step, el, progress, runId); } catch (e) {
      if (!(e instanceof SwitchToWalk)) throw e;
      const how = await walkStep(step, byId(step.target) || el, progress, runId);
      if (how === 'stop') { await finish(runId, null, true); throw new Cancelled(); }
      if (how === 'do-one' || how === 'do-rest') {
        if (how === 'do-rest') state.mode = 'do';
        return doStepRaw(step, byId(step.target) || el, progress, runId);
      }
    }
  }

  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      if (!composer.hidden) return closeComposer();
      if (state.busy && state.mode === 'do') { state.pauseRequested = true; return; }
      if (state.busy) cancel();
    }
    if ((e.metaKey || e.ctrlKey) && e.key === '/') { e.preventDefault(); openComposer(); }
  });

  return { open: openComposer, ask: (q) => { textarea.value = q; submit(); }, cancel };
}
