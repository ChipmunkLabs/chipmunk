// tests/ollama.test.js — focused tests for Ollama stream completion handling.
// Uses fake async-iterable streams; no Ollama server required.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { parseOllamaStream, streamChat } from '../src/ollama.js';

const enc = new TextEncoder();

// Fake stream: yields the given string chunks as Uint8Array, then ends.
function fakeChunks(...strings) {
  return (async function* () {
    for (const s of strings) yield enc.encode(s);
  })();
}

const line = (obj) => JSON.stringify(obj) + '\n';
const tokenLine = (content) => line({ message: { role: 'assistant', content } });
const doneLine = (reason = 'stop') => line({ done: true, done_reason: reason });

test('valid completion: tokens accumulate and done record marks completion', async () => {
  const seen = [];
  const result = await parseOllamaStream({
    chunks: fakeChunks(tokenLine('Hello'), tokenLine(' world'), doneLine()),
    onDelta: (t) => seen.push(t),
  });
  assert.equal(result.fullText, 'Hello world');
  assert.equal(result.completed, true);
  assert.equal(result.doneReason, 'stop');
  assert.equal(result.malformed, 0);
  assert.deepEqual(seen, ['Hello', ' world']);
});

test('truncated stream: ending without a done record is not complete', async () => {
  const result = await parseOllamaStream({
    chunks: fakeChunks(tokenLine('Hello'), tokenLine(' world')),
  });
  assert.equal(result.fullText, 'Hello world'); // partial text preserved
  assert.equal(result.completed, false);
  assert.equal(result.malformed, 0);
});

test('truncated mid-line: partial JSON fragment counts as malformed', async () => {
  const result = await parseOllamaStream({
    chunks: fakeChunks(tokenLine('Hello'), '{"message":{"content":" wor'),
  });
  assert.equal(result.fullText, 'Hello');
  assert.equal(result.completed, false);
  assert.equal(result.malformed, 1);
});

test('malformed JSON line: counted, good tokens still kept', async () => {
  const result = await parseOllamaStream({
    chunks: fakeChunks(tokenLine('Hi'), 'not json{\n', doneLine()),
  });
  assert.equal(result.fullText, 'Hi');
  assert.equal(result.completed, true);
  assert.equal(result.malformed, 1);
});

test('streamChat resolves on a valid completion', async () => {
  const fetchImpl = async () => ({
    ok: true,
    body: fakeChunks(tokenLine('ok'), doneLine()),
  });
  const result = await streamChat({
    model: 'fake:latest',
    messages: [{ role: 'user', content: 'hi' }],
    fetchImpl,
  });
  assert.equal(result.fullText, 'ok');
  assert.equal(result.completed, true);
});

test('streamChat throws incomplete when the stream has no done record', async () => {
  const fetchImpl = async () => ({
    ok: true,
    body: fakeChunks(tokenLine('partial')),
  });
  await assert.rejects(
    streamChat({
      model: 'fake:latest',
      messages: [{ role: 'user', content: 'hi' }],
      fetchImpl,
    }),
    (e) => {
      assert.equal(e.incomplete, true);
      assert.equal(e.partialText, 'partial');
      return true;
    },
  );
});
