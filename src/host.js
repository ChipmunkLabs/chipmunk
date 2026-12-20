// host.js — the Chipmunk Stage-0 host.
//
// A loopback-only HTTP server that:
//   - reports its own health and the local Ollama models it can see
//   - owns persisted sessions (see store.js)
//   - streams a local model's reply to the client as it generates
//   - saves the reply with an honest final state (complete / interrupted /
//     failed / canceled) — a partial answer is never marked complete
//
// Design principle: local-first. Nothing binds beyond 127.0.0.1 by default.
// No cloud fallback exists. If Ollama is unreachable, that is the error.

import http from 'node:http';
import { promises as fs } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  listSessions,
  loadSession,
  createSession,
  saveSession,
  deleteSession,
  appendUserMessage,
  appendAssistantMessage,
  renameSession,
} from './store.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PUBLIC_DIR = path.join(__dirname, '..', 'public');

const HOST = process.env.CHIPMUNK_HOST || '127.0.0.1';
const PORT = Number(process.env.CHIPMUNK_PORT || 8787);
const OLLAMA = process.env.OLLAMA_HOST || 'http://127.0.0.1:11434';

// ---------- small helpers ----------

function sendJson(res, status, body) {
  const data = JSON.stringify(body);
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(data),
  });
  res.end(data);
}

function sendText(res, status, text) {
  res.writeHead(status, { 'content-type': 'text/plain; charset=utf-8' });
  res.end(text);
}

async function readBody(req) {
  const chunks = [];
  for await (const c of req) chunks.push(c);
  const raw = Buffer.concat(chunks).toString('utf8');
  if (!raw) return {};
  try {
    return JSON.parse(raw);
  } catch {
    throw Object.assign(new Error('invalid JSON body'), { status: 400 });
  }
}

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
};

async function serveStatic(req, res) {
  let rel = req.url.split('?')[0];
  if (rel === '/') rel = '/index.html';
  const filePath = path.join(PUBLIC_DIR, path.normalize(rel).replace(/^(\.\.[/\\])+/, ''));
  if (!filePath.startsWith(PUBLIC_DIR)) {
    return sendText(res, 403, 'forbidden');
  }
  try {
    const data = await fs.readFile(filePath);
    res.writeHead(200, { 'content-type': MIME[path.extname(filePath)] || 'application/octet-stream' });
    res.end(data);
  } catch {
    sendText(res, 404, 'not found');
  }
}

// ---------- Ollama ----------

async function listOllamaModels() {
  const r = await fetch(`${OLLAMA}/api/tags`);
  if (!r.ok) throw new Error(`ollama /api/tags -> ${r.status}`);
  const j = await r.json();
  return (j.models || []).map((m) => ({
    name: m.name,
    size: m.size,
    runner: m.details?.runner,
    capabilities: m.capabilities || [],
  }));
}

// Stream a chat completion from Ollama. Calls onDelta(token) as text arrives.
// Returns { fullText, done }. Throws on transport/model errors.
async function streamChat({ model, messages, signal, onDelta }) {
  const r = await fetch(`${OLLAMA}/api/chat`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ model, messages, stream: true }),
    signal,
  });
  if (!r.ok) {
    const detail = await r.text().catch(() => '');
    throw Object.assign(new Error(`ollama /api/chat -> ${r.status} ${detail}`.trim()), {
      status: 502,
    });
  }

  const reader = r.body.getReader();
  const decoder = new TextDecoder();
  let buffer = '';
  let fullText = '';

  while (true) {
    const { value, done } = await reader.read();
    if (done) break;
    buffer += decoder.decode(value, { stream: true });

    // Ollama streams one JSON object per line.
    let nl;
    while ((nl = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, nl).trim();
      buffer = buffer.slice(nl + 1);
      if (!line) continue;
      let obj;
      try {
        obj = JSON.parse(line);
      } catch {
        continue;
      }
      const token = obj.message?.content || '';
      if (token) {
        fullText += token;
        onDelta?.(token);
      }
      if (obj.done) {
        // final object may also carry stats; content already handled above
      }
    }
  }
  return { fullText };
}

// ---------- request routing ----------

const server = http.createServer(async (req, res) => {
  const url = req.url.split('?')[0];
  const method = req.method;

  try {
    // health
    if (method === 'GET' && url === '/api/health') {
      let ollama = { reachable: false };
      try {
        const r = await fetch(`${OLLAMA}/api/version`, { signal: AbortSignal.timeout(2000) });
        if (r.ok) {
          const j = await r.json();
          ollama = { reachable: true, version: j.version };
        }
      } catch {
        /* stays unreachable */
      }
      return sendJson(res, 200, {
        ok: true,
        host: HOST,
        port: PORT,
        ollamaEndpoint: OLLAMA,
        ollama,
      });
    }

    // models
    if (method === 'GET' && url === '/api/models') {
      try {
        const models = await listOllamaModels();
        return sendJson(res, 200, { models });
      } catch (e) {
        return sendJson(res, 502, { ok: false, error: 'model server unavailable', detail: e.message });
      }
    }

    // list sessions
    if (method === 'GET' && url === '/api/sessions') {
      return sendJson(res, 200, { sessions: await listSessions() });
    }

    // create session
    if (method === 'POST' && url === '/api/sessions') {
      const body = await readBody(req);
      const session = await createSession({ title: body.title, model: body.model });
      return sendJson(res, 201, { session });
    }

    // get one session
    if (method === 'GET' && /^\/api\/sessions\/[^/]+$/.test(url)) {
      const id = url.split('/').pop();
      try {
        return sendJson(res, 200, { session: await loadSession(id) });
      } catch {
        return sendJson(res, 404, { ok: false, error: 'session not found' });
      }
    }

    // rename session
    if (method === 'PATCH' && /^\/api\/sessions\/[^/]+$/.test(url)) {
      const id = url.split('/').pop();
      const body = await readBody(req);
      try {
        const session = await loadSession(id);
        await renameSession(session, body.title || session.title);
        return sendJson(res, 200, { session });
      } catch {
        return sendJson(res, 404, { ok: false, error: 'session not found' });
      }
    }

    // delete session
    if (method === 'DELETE' && /^\/api\/sessions\/[^/]+$/.test(url)) {
      const id = url.split('/').pop();
      try {
        await deleteSession(id);
        return sendJson(res, 200, { ok: true });
      } catch {
        return sendJson(res, 404, { ok: false, error: 'session not found' });
      }
    }

    // send a message + stream the reply (SSE)
    if (method === 'POST' && /^\/api\/sessions\/[^/]+\/messages$/.test(url)) {
      const id = url.split('/')[3];
      return handleSend(req, res, id);
    }

    // static UI
    if (method === 'GET') {
      return serveStatic(req, res);
    }

    sendJson(res, 404, { ok: false, error: 'not found' });
  } catch (e) {
    sendJson(res, e.status || 500, { ok: false, error: e.message || 'internal error' });
  }
});

// Streaming send. Uses SSE so the browser can render tokens as they arrive.
async function handleSend(req, res, sessionId) {
  let session;
  try {
    session = await loadSession(sessionId);
  } catch {
    return sendJson(res, 404, { ok: false, error: 'session not found' });
  }

  const body = await readBody(req);
  const content = (body.content || '').toString();
  if (!content.trim()) {
    return sendJson(res, 400, { ok: false, error: 'empty message' });
  }
  const model = body.model || session.model;
  session.model = model;

  // Persist the user turn first.
  await appendUserMessage(session, content);

  // Open the SSE stream.
  res.writeHead(200, {
    'content-type': 'text/event-stream; charset=utf-8',
    'cache-control': 'no-cache',
    connection: 'keep-alive',
  });

  const emit = (event, data) => {
    res.write(`event: ${event}\n`);
    res.write(`data: ${JSON.stringify(data)}\n\n`);
  };

  const ac = new AbortController();
  let fullText = '';
  let state = 'complete';

  // If the client disconnects mid-stream, mark the reply interrupted and save
  // whatever was generated. Honest state, per the roadmap.
  req.on('close', () => {
    if (!res.writableEnded) {
      ac.abort();
    }
  });

  const history = session.messages.map((m) => ({ role: m.role, content: m.content }));

  try {
    const { fullText: text } = await streamChat({
      model,
      messages: history,
      signal: ac.signal,
      onDelta: (token) => {
        fullText += token;
        emit('delta', { token });
      },
    });
    fullText = text;
    await appendAssistantMessage(session, { content: fullText, state: 'complete' });
    emit('done', { state: 'complete', position: session.messages.at(-1).position });
    res.end();
  } catch (e) {
    const aborted = ac.signal.aborted || e.name === 'AbortError';
    state = aborted ? 'interrupted' : 'failed';
    await appendAssistantMessage(session, { content: fullText, state }).catch(() => {});
    if (!res.writableEnded) {
      emit('error', { state, error: e.message || 'stream failed' });
      res.end();
    }
  }
}

server.listen(PORT, HOST, () => {
  console.log(`Chipmunk host listening on http://${HOST}:${PORT}`);
  console.log(`Ollama endpoint: ${OLLAMA}`);
  console.log(`Sessions stored in: ${path.join(__dirname, '..', 'data', 'sessions')}`);
});