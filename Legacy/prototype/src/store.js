// store.js — durable session store for the Stage-0 spike.
//
// Storage is intentionally simple: one JSON file per session under the
// repository-root data/sessions directory. This is the disposable "spike"
// choice the roadmap calls for. The shape (id, monotonic event position,
// per-message state) is chosen so a later move to SQLite with migrations is
// mechanical, not a rewrite.
//
// Message states are honest and explicit (roadmap design principle 4):
//   complete | interrupted | failed | canceled
// A partial response is saved with its true state, never marked complete.

import { promises as fs } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import crypto from 'node:crypto';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
// The prototype is archived under Legacy/prototype/, but its runtime store
// stays the original repository-root data/sessions directory so sessions
// from before the archive move remain available. Walk up from src/ through
// Legacy/prototype/ to the repository root.
export const DATA_DIR = path.join(__dirname, '..', '..', '..', 'data', 'sessions');
const SCHEMA_VERSION = 1;

function nowIso() {
  return new Date().toISOString();
}

function newId() {
  // Short, unguessable-enough id for a local single-owner spike.
  return crypto.randomBytes(9).toString('base64url');
}

async function ensureDir() {
  await fs.mkdir(DATA_DIR, { recursive: true });
}

function sessionPath(id) {
  // ids are generated; guard against path traversal anyway.
  if (!/^[A-Za-z0-9_-]+$/.test(id)) {
    throw new Error('invalid session id');
  }
  return path.join(DATA_DIR, `${id}.json`);
}

export async function listSessions() {
  await ensureDir();
  const files = await fs.readdir(DATA_DIR);
  const sessions = [];
  for (const f of files) {
    if (!f.endsWith('.json')) continue;
    try {
      const raw = await fs.readFile(path.join(DATA_DIR, f), 'utf8');
      const s = JSON.parse(raw);
      sessions.push({
        id: s.id,
        title: s.title,
        model: s.model,
        createdAt: s.createdAt,
        updatedAt: s.updatedAt,
        messageCount: s.messages.length,
        schemaVersion: s.schemaVersion,
      });
    } catch {
      // skip unreadable files rather than fail the whole list
    }
  }
  // newest activity first
  sessions.sort((a, b) => (b.updatedAt || '').localeCompare(a.updatedAt || ''));
  return sessions;
}

export async function loadSession(id) {
  await ensureDir();
  const raw = await fs.readFile(sessionPath(id), 'utf8');
  return JSON.parse(raw);
}

export async function createSession({ title, model }) {
  await ensureDir();
  const session = {
    id: newId(),
    schemaVersion: SCHEMA_VERSION,
    title: title || 'New session',
    model,
    createdAt: nowIso(),
    updatedAt: nowIso(),
    nextEvent: 1, // monotonic event position (roadmap §7)
    messages: [],
  };
  await saveSession(session);
  return session;
}

export async function saveSession(session) {
  await ensureDir();
  session.updatedAt = nowIso();
  const tmp = sessionPath(session.id) + '.tmp';
  await fs.writeFile(tmp, JSON.stringify(session, null, 2), 'utf8');
  await fs.rename(tmp, sessionPath(session.id));
  return session;
}

export async function deleteSession(id) {
  await fs.unlink(sessionPath(id));
}

// Append a user message and return the updated session.
export async function appendUserMessage(session, content) {
  session.messages.push({
    position: session.nextEvent++,
    role: 'user',
    content,
    state: 'complete',
    at: nowIso(),
  });
  return saveSession(session);
}

// Append (or replace the trailing) assistant message. Caller controls state.
export async function appendAssistantMessage(session, { content, state }) {
  session.messages.push({
    position: session.nextEvent++,
    role: 'assistant',
    content,
    state, // 'complete' | 'interrupted' | 'failed' | 'canceled'
    at: nowIso(),
  });
  return saveSession(session);
}

export async function renameSession(session, title) {
  session.title = title;
  return saveSession(session);
}