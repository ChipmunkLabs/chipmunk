// ollama.js — local Ollama client for the Stage-0 host.
//
// Streaming is strict about completion: an assistant response may only be
// saved as `complete` after Ollama sends an explicit `done: true` record.
// Streams that end without that record, or that contain unreadable lines,
// are reported as interrupted / failed with whatever partial text arrived —
// never silently promoted to complete.

const OLLAMA = process.env.OLLAMA_HOST || 'http://127.0.0.1:11434';

export async function listOllamaModels({ base = OLLAMA, fetchImpl = fetch } = {}) {
  const r = await fetchImpl(`${base}/api/tags`);
  if (!r.ok) throw new Error(`ollama /api/tags -> ${r.status}`);
  const j = await r.json();
  return (j.models || []).map((m) => ({
    name: m.name,
    size: m.size,
    runner: m.details?.runner,
    capabilities: m.capabilities || [],
  }));
}

// Consume an Ollama NDJSON chat stream. `chunks` is any async iterable of
// Uint8Array (a fetch Response body is one natively).
// Returns { fullText, completed, doneReason, malformed }:
//   - completed: true only if a `done: true` record was seen
//   - malformed: number of non-empty lines that were not valid JSON
export async function parseOllamaStream({ chunks, onDelta }) {
  const decoder = new TextDecoder();
  let buffer = '';
  let fullText = '';
  let completed = false;
  let doneReason = null;
  let malformed = 0;

  const handleLine = (line) => {
    const text = line.trim();
    if (!text) return;
    let obj;
    try {
      obj = JSON.parse(text);
    } catch {
      malformed += 1;
      return;
    }
    const token = obj.message?.content || '';
    if (token) {
      fullText += token;
      onDelta?.(token);
    }
    if (obj.done) {
      completed = true;
      doneReason = obj.done_reason ?? null;
    }
  };

  for await (const chunk of chunks) {
    buffer += decoder.decode(chunk, { stream: true });
    let nl;
    while ((nl = buffer.indexOf('\n')) >= 0) {
      handleLine(buffer.slice(0, nl));
      buffer = buffer.slice(nl + 1);
    }
  }
  // A trailing fragment with no newline: a clean stream ends on a newline,
  // so a leftover fragment means the stream was cut mid-line.
  if (buffer.trim()) handleLine(buffer);

  return { fullText, completed, doneReason, malformed };
}

// POST a chat request to Ollama and consume the streamed reply.
// Throws (with `incomplete: true`) if the stream ends without a completion
// record, so callers can save the partial text as interrupted, not complete.
export async function streamChat({
  model,
  messages,
  signal,
  onDelta,
  base = OLLAMA,
  fetchImpl = fetch,
}) {
  const r = await fetchImpl(`${base}/api/chat`, {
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
  if (!r.body) {
    throw new Error('ollama /api/chat returned no stream body');
  }
  const result = await parseOllamaStream({ chunks: r.body, onDelta });
  if (!result.completed) {
    throw Object.assign(new Error('stream ended without completion record'), {
      incomplete: true,
      partialText: result.fullText,
      malformed: result.malformed,
    });
  }
  return result;
}
