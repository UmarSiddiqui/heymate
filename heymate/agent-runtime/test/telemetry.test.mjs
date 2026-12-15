import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, stat, symlink, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import lockfile from 'proper-lockfile';
import { createTelemetry } from '../src/telemetry.mjs';

test('model and tool timings are recorded with token totals and no private content', () => {
  let time = 1000;
  const rows = [];
  const t = createTelemetry({ sessionID: 'chat', model: 'fixture-model', provider: 'fixture', effort: 'medium', now: () => time, write: r => rows.push(r) });
  t.onEvent({ type: 'agent_start' });
  t.beforeRequest({ input: 'PRIVATE_PROMPT' });
  time = 1010; t.afterResponse(200);
  time = 1020; t.onEvent({ type: 'message_update', assistantMessageEvent: { type: 'thinking_delta', delta: 'PRIVATE_REASONING' } });
  time = 1030; t.onEvent({ type: 'message_update', assistantMessageEvent: { type: 'text_delta', delta: 'PRIVATE_ANSWER' } });
  time = 1100; t.onEvent({ type: 'message_end', message: { role: 'assistant', stopReason: 'toolUse', usage: { input: 100, cacheRead: 40, cacheWrite: 20, output: 15 }, content: [{ type: 'toolCall', name: 'fixture_read', arguments: { secret: 'PRIVATE_ARGS' } }] } });
  t.onEvent({ type: 'tool_execution_start', toolCallId: 't1', toolName: 'fixture_read', args: { secret: 'PRIVATE_ARGS' } });
  time = 1150; t.onEvent({ type: 'tool_execution_end', toolCallId: 't1', toolName: 'fixture_read', result: { content: [{ type: 'text', text: 'PRIVATE_RESULT' }] }, isError: false, durationMs: 45 });
  const [model, tool] = rows;
  assert.deepEqual([model.type, model.session, model.purpose, model.httpStatus], ['model', 'chat', 'turn', 200]);
  assert.deepEqual([model.sentAt, model.headersAt, model.firstThinkingAt, model.firstOutputAt, model.endedAt], [1000, 1010, 1020, 1030, 1100]);
  assert.equal(model.requestBytes, Buffer.byteLength(JSON.stringify({ input: 'PRIVATE_PROMPT' })));
  assert.deepEqual(model.tokens, { input: 100, cachedRead: 40, cacheWrite: 20, output: 15, reasoning: null });
  assert.deepEqual(model.toolsRequested, ['fixture_read']);
  assert.equal(model.outcome, 'toolUse');
  assert.deepEqual([tool.type, tool.name, tool.endedAt - tool.startedAt, tool.runMs, tool.resultChars, tool.ok], ['tool', 'fixture_read', 50, 45, 14, true]);
  const totals = t.totals();
  assert.deepEqual([totals.modelCalls, totals.modelMs, totals.tokensCached, totals.toolRuns], [1, 100, 40, 1]);
  assert.doesNotMatch(JSON.stringify(rows), /PRIVATE_/);
});

test('replaced and interrupted requests, compaction and unfinished tools are labelled', () => {
  let time = 100;
  const rows = [];
  const t = createTelemetry({ now: () => time, write: r => rows.push(r) });
  t.beforeRequest({}); time = 110; t.beforeRequest({});
  assert.deepEqual([rows[0].outcome, rows[0].headersAt], ['replaced', null]);
  t.onEvent({ type: 'message_end', message: { role: 'assistant', stopReason: 'error', errorMessage: 'PRIVATE_SECRET' } });
  assert.equal(rows[1].outcome, 'error');
  t.onEvent({ type: 'tool_execution_start', toolCallId: 'x', toolName: 'read' });
  time = 130; t.onEvent({ type: 'agent_end' });
  assert.deepEqual([rows[2].type, rows[2].error, rows[2].ok], ['tool', 'interrupted', false]);
  t.onEvent({ type: 'compaction_start' }); t.beforeRequest({});
  t.onEvent({ type: 'message_end', message: { role: 'assistant', stopReason: 'stop', usage: { input: 30, output: 3 } } });
  assert.equal(rows.at(-1).purpose, 'compaction');
  const totals = t.totals();
  assert.deepEqual([totals.modelCalls, totals.toolFailures, totals.compactions], [2, 1, 1]);
  t.beforeRequest({}); t.onEvent({ type: 'agent_end' });
  assert.equal(rows.at(-1).outcome, 'interrupted');
  assert.doesNotMatch(JSON.stringify(rows), /PRIVATE_SECRET/);
});

test('prefetched reads keep their own start time and duration', () => {
  let time = 500;
  const rows = [];
  const t = createTelemetry({ now: () => time, write: r => rows.push(r) });
  t.onEvent({ type: 'tool_execution_start', toolCallId: 'p', toolName: 'read' });
  time = 520;
  t.onEvent({ type: 'tool_execution_end', toolCallId: 'p', toolName: 'read', isError: false, durationMs: 1,
    result: { content: [], details: { early: true, early_started: 300, early_ms: 12 } } });
  assert.deepEqual([rows[0].prefetched, rows[0].startedAt, rows[0].runMs], [true, 300, 12]);
  assert.equal(t.totals().prefetchedReads, 1);
});

test('the timing log is written privately to disk', async () => {
  const home = await mkdtemp(path.join(os.tmpdir(), 'heymate-telemetry-'));
  try {
    const t = createTelemetry({ home, sessionID: 'chat', model: 'fixture', provider: 'fixture', effort: 'medium' });
    t.beforeRequest({}); t.afterResponse(200);
    t.onEvent({ type: 'message_end', message: { role: 'assistant', stopReason: 'stop', usage: { input: 50, output: 7 } } });
    const file = path.join(home, 'logs/agent-timing.jsonl');
    const row = JSON.parse((await readFile(file, 'utf8')).trim());
    assert.deepEqual([row.type, row.tokens.input, row.session], ['model', 50, 'chat']);
    assert.equal((await stat(file)).mode & 0o777, 0o600);
  } finally { await rm(home, { recursive: true, force: true }); }
});

test('telemetry refuses symlink targets and preserves records during a locked rotation', async () => {
  const home = await mkdtemp(path.join(os.tmpdir(), 'heymate-telemetry-'));
  try {
    const t = createTelemetry({ home, sessionID: 'chat', model: 'fixture' });
    const active = path.join(home, 'logs/agent-timing.jsonl');
    const outside = path.join(home, 'unrelated.txt');
    await writeFile(outside, 'untouched', { mode: 0o644 });
    await symlink(outside, active);
    t.onEvent({ type: 'compaction_start' });
    assert.equal(await readFile(outside, 'utf8'), 'untouched');
    assert.equal((await stat(outside)).mode & 0o777, 0o644);

    await rm(active);
    const fullLog = ' '.repeat(1024 * 1024);
    await writeFile(active, fullLog, { mode: 0o644 });
    const release = lockfile.lockSync(active, { realpath: false });
    try {
      t.onEvent({ type: 'compaction_start' });
      await assert.rejects(stat(`${active}.1`), { code: 'ENOENT' });
      assert.ok((await readFile(active, 'utf8')).startsWith(fullLog));
    } finally {
      release();
    }
    t.onEvent({ type: 'compaction_start' });
    assert.equal(JSON.parse(await readFile(active, 'utf8')).type, 'compaction');
    assert.equal(JSON.parse((await readFile(`${active}.1`, 'utf8')).trim()).type, 'compaction');
    assert.equal((await stat(`${active}.1`)).mode & 0o777, 0o600);
  } finally {
    await rm(home, { recursive: true, force: true });
  }
});
