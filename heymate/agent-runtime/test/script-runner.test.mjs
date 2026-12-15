import test from 'node:test';
import assert from 'node:assert/strict';
import { execDefinition, runProgram } from '../src/script-runner.mjs';

const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
const noTools = { hasTool: () => false, callTool: async () => ({ ok: true, text: '' }) };

test('print, console and the return value share one output', async () => {
  const empty = await runProgram('', noTools);
  assert.deepEqual([empty.ok, empty.output, empty.calls], [true, '(no output)', 0]);
  assert.equal((await runProgram('print("hi"); return {a:1}', noTools)).output, 'hi\n{\n "a": 1\n}');
  assert.equal((await runProgram('console.warn("careful")', noTools)).output, 'careful');
  assert.equal((await runProgram('print("a", 2); print("b")', noTools)).output, 'a 2\nb');
  assert.equal((await runProgram('return undefined', noTools)).output, '(no output)');
});

test('a failing program keeps what it printed and reports the error', async () => {
  const thrown = await runProgram('print("kept"); throw new Error("boom")', noTools);
  assert.deepEqual([thrown.ok, thrown.output], [false, 'kept\nError: boom']);
  assert.equal((await runProgram('throw "boom"', noTools)).output, 'Error: boom');
  const syntax = await runProgram('return (', noTools);
  assert.equal(syntax.ok, false);
  assert.match(syntax.output, /^Error: /);
});

test('output stops at 20,000 characters', async () => {
  const long = await runProgram('print("x".repeat(20001))', noTools);
  assert.equal(long.ok, true);
  assert.equal(long.output.slice(0, 20000), 'x'.repeat(20000));
  assert.equal(long.output.slice(20000), '\n… (output stopped at 20000 characters; print less)');
  const split = await runProgram('print("a".repeat(19950)); print("b".repeat(100))', noTools);
  assert.equal(split.output.slice(0, 20000), `${'a'.repeat(19950)}\n${'b'.repeat(49)}`);
  assert.match(split.output, /output stopped at 20000 characters/);
});

test('status lines are trimmed, collapsed, shortened and limited to 20', async () => {
  const shown = [];
  await runProgram('for (let i = 0; i < 25; i++) status("  item   " + i + "  ");', { ...noTools, onProgress: line => shown.push(line) });
  assert.equal(shown.length, 20);
  assert.deepEqual([shown[0], shown[19]], ['item 0', 'item 19']);
  shown.length = 0;
  await runProgram('status(""); status("z".repeat(200))', { ...noTools, onProgress: line => shown.push(line) });
  assert.deepEqual(shown, ['z'.repeat(160)]);
  const survived = await runProgram('status("x"); print("still running")', { ...noTools, onProgress: () => { throw new Error('listener'); } });
  assert.equal(survived.output, 'still running');
});

test('tool calls parse JSON, throw on failure and can run in parallel', async () => {
  const missing = await runProgram('await tools.missing({})', noTools);
  assert.deepEqual([missing.ok, missing.calls, missing.output], [false, 0, 'Error: No tool is called missing.']);
  const failed = await runProgram('await tools.read({})', { hasTool: name => name === 'read', callTool: async () => ({ ok: false, text: 'nope' }) });
  assert.deepEqual([failed.ok, failed.calls, failed.output], [false, 1, 'Error: read returned an error: nope']);
  const json = await runProgram('return await tools.read({})', { hasTool: () => true, callTool: async () => ({ ok: true, text: '{"value":1}' }) });
  assert.equal(json.output, '{\n "value": 1\n}');
  const plain = await runProgram('return await tools.read()', { hasTool: () => true, callTool: async (_name, args) => ({ ok: true, text: JSON.stringify(args) === '{}' ? 'plain' : 'bad' }) });
  assert.equal(plain.output, 'plain');
  let running = 0;
  let most = 0;
  const parallel = await runProgram('print(await Promise.all([tools.read({}), tools.read({})]))', {
    hasTool: name => name === 'read',
    callTool: async () => { running += 1; most = Math.max(most, running); await wait(20); running -= 1; return { ok: true, text: '1' }; },
  });
  assert.deepEqual([parallel.ok, parallel.calls, most], [true, 2, 2]);
  const ignored = await runProgram('tools.read({}); print("done")', { hasTool: () => true, callTool: async () => ({ ok: false, text: 'x' }) });
  assert.equal(ignored.output, 'done');
});

test('exec lists each callable tool with its arguments', () => {
  const definition = execDefinition([{
    name: 'fixture_read',
    description: 'Read a value',
    parameters: { type: 'object', required: ['value'], properties: { value: { type: 'number' }, note: { type: 'string' } } },
  }]);
  assert.equal(definition.name, 'exec');
  assert.deepEqual(definition.parameters.required, ['code']);
  assert.match(definition.description, /tools\.fixture_read\(\{value: number, note\?: string\}\): Read a value/);
  assert.match(definition.description, /up to 20,000 characters/);
});
