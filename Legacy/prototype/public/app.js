// app.js — minimal client for the Chipmunk Stage-0 host.
// Talks to the loopback API. Streams replies via SSE (EventSource-friendly
// POST is handled manually here with fetch + ReadableStream).

const $ = (sel) => document.querySelector(sel);
const modelSel = $('#model');
const ollamaState = $('#ollamaState');
const hostDot = $('#hostDot');
const sessionList = $('#sessionList');
const messages = $('#messages');
const emptyHint = $('#emptyHint');
const composer = $('#composer');
const input = $('#input');
const sendBtn = $('#send');
const stopBtn = $('#stop');
const status = $('#status');

let currentSessionId = null;
let activeStream = null; // AbortController for the in-flight reply

// ---------- health + models ----------

async function loadHealth() {
  try {
    const r = await fetch('/api/health');
    const j = await r.json();
    if (j.ollama?.reachable) {
      hostDot.className = 'dot ok';
      ollamaState.className = 'state ok';
      ollamaState.textContent = `ollama ${j.ollama.version} · reachable`;
    } else {
      hostDot.className = 'dot err';
      ollamaState.className = 'state err';
      ollamaState.textContent = 'model server unreachable';
    }
  } catch {
    hostDot.className = 'dot err';
    ollamaState.className = 'state err';
    ollamaState.textContent = 'host unreachable';
  }
}

async function loadModels() {
  try {
    const r = await fetch('/api/models');
    const j = await r.json();
    if (!j.models?.length) {
      ollamaState.className = 'state err';
      ollamaState.textContent = 'no models found';
      return;
    }
    modelSel.innerHTML = '';
    for (const m of j.models) {
      const opt = document.createElement('option');
      opt.value = m.name;
      opt.textContent = m.name;
      modelSel.appendChild(opt);
    }
  } catch (e) {
    ollamaState.className = 'state err';
    ollamaState.textContent = 'model list failed';
  }
}

// ---------- sessions ----------

async function loadSessions() {
  const r = await fetch('/api/sessions');
  const j = await r.json();
  sessionList.innerHTML = '';
  for (const s of j.sessions) {
    const li = document.createElement('li');
    li.dataset.id = s.id;
    if (s.id === currentSessionId) li.classList.add('active');
    li.innerHTML = `<span>${escapeHtml(s.title)}</span>
      <span class="meta">${s.messageCount} msgs · ${escapeHtml(s.model || 'no model')}</span>`;
    li.addEventListener('click', () => openSession(s.id));
    sessionList.appendChild(li);
  }
}

async function newSession() {
  const model = modelSel.value || undefined;
  const r = await fetch('/api/sessions', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ title: 'New session', model }),
  });
  const j = await r.json();
  currentSessionId = j.session.id;
  await loadSessions();
  await openSession(currentSessionId);
}

async function openSession(id) {
  currentSessionId = id;
  const r = await fetch(`/api/sessions/${id}`);
  const j = await r.json();
  renderMessages(j.session.messages);
  if (j.session.model && [...modelSel.options].some((o) => o.value === j.session.model)) {
    modelSel.value = j.session.model;
  }
  await loadSessions();
}

function renderMessages(msgs) {
  messages.innerHTML = '';
  if (!msgs.length) {
    messages.appendChild(emptyHint);
    emptyHint.style.display = '';
    return;
  }
  for (const m of msgs) addMessageEl(m.role, m.content, m.state);
}

function addMessageEl(role, content, state) {
  const wrap = document.createElement('div');
  wrap.className = `msg ${role}`;
  const badge = state && state !== 'complete'
    ? `<span class="badge ${state}">${state}</span>` : '';
  wrap.innerHTML = `<div class="role">${role}${badge}</div>
    <div class="bubble">${escapeHtml(content)}</div>`;
  messages.appendChild(wrap);
  messages.scrollTop = messages.scrollHeight;
  return wrap.querySelector('.bubble');
}

// ---------- send + stream ----------

async function sendMessage() {
  const content = input.value.trim();
  if (!content) return;
  if (!currentSessionId) {
    await newSession();
  }

  if (emptyHint) emptyHint.style.display = 'none';
  addMessageEl('user', content, 'complete');
  input.value = '';
  autosize();

  // Placeholder assistant bubble that we stream into.
  const bubble = addMessageEl('assistant', '', 'streaming');
  setStatus('streaming…');

  setStreaming(true);
  activeStream = new AbortController();
  let acc = '';

  try {
    const r = await fetch(`/api/sessions/${currentSessionId}/messages`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ content, model: modelSel.value }),
      signal: activeStream.signal,
    });

    const reader = r.body.getReader();
    const decoder = new TextDecoder();
    let buffer = '';

    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      let idx;
      while ((idx = buffer.indexOf('\n\n')) >= 0) {
        const rawEvent = buffer.slice(0, idx);
        buffer = buffer.slice(idx + 2);
        const { event, data } = parseSse(rawEvent);
        if (event === 'delta') {
          acc += data.token;
          bubble.textContent = acc;
          messages.scrollTop = messages.scrollHeight;
        } else if (event === 'done') {
          markBadge(bubble.parentElement, data.state || 'complete');
          setStatus('done');
        } else if (event === 'error') {
          markBadge(bubble.parentElement, data.state || 'failed');
          setStatus(data.error || 'stream failed', true);
        }
      }
    }
  } catch (e) {
    if (e.name === 'AbortError') {
      markBadge(bubble.parentElement, 'interrupted');
      setStatus('stopped');
    } else {
      markBadge(bubble.parentElement, 'failed');
      setStatus(e.message || 'request failed', true);
    }
  } finally {
    setStreaming(false);
    activeStream = null;
    await loadSessions();
  }
}

function parseSse(raw) {
  let event = 'message';
  let data = '';
  for (const line of raw.split('\n')) {
    if (line.startsWith('event: ')) event = line.slice(7);
    else if (line.startsWith('data: ')) data = line.slice(6);
  }
  let parsed = {};
  try { parsed = JSON.parse(data); } catch { /* keep {} */ }
  return { event, data: parsed };
}

function markBadge(msgEl, state) {
  const roleEl = msgEl.querySelector('.role');
  const existing = roleEl.querySelector('.badge');
  if (existing) existing.remove();
  const badge = document.createElement('span');
  badge.className = `badge ${state}`;
  badge.textContent = state;
  roleEl.appendChild(badge);
}

function stopStream() {
  if (activeStream) activeStream.abort();
}

function setStreaming(on) {
  sendBtn.disabled = on;
  stopBtn.hidden = !on;
  input.disabled = on;
}

function setStatus(text, isErr = false) {
  status.textContent = text;
  status.className = 'statusline' + (isErr ? ' err' : '');
}

// ---------- helpers ----------

function escapeHtml(s) {
  return (s || '').replace(/[&<>"']/g, (c) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  }[c]));
}

function autosize() {
  input.style.height = 'auto';
  input.style.height = Math.min(input.scrollHeight, 200) + 'px';
}

// ---------- wiring ----------

composer.addEventListener('submit', (e) => {
  e.preventDefault();
  sendMessage();
});
input.addEventListener('keydown', (e) => {
  if (e.key === 'Enter' && !e.shiftKey) {
    e.preventDefault();
    sendMessage();
  }
});
input.addEventListener('input', autosize);
stopBtn.addEventListener('click', stopStream);
$('#newSession').addEventListener('click', newSession);

// ---------- boot ----------

(async function boot() {
  await loadHealth();
  await loadModels();
  await loadSessions();
  const first = sessionList.querySelector('li');
  if (first) {
    await openSession(first.dataset.id);
  }
  setInterval(loadHealth, 15000);
})();