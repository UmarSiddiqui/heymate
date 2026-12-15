// Tool programs: the model writes a short async JavaScript body that calls other tools in a loop or in parallel and
// prints only what it needs. This file runs inside QuickJS (script-tools.mjs evaluates it without the export line and
// enforces memory, time and cancellation), so it uses no Node APIs.
//
// Inside a program:
//   await tools.<name>(args)   call a tool; JSON results come back parsed, a failed call throws
//   print(...values)           add a line to the output the model sees (console.log does the same)
//   status("…")                show a short live status line to the user
//   return value               appended to the output

const OUTPUT_LIMIT = 20000;
const STATUS_LIMIT = 20;
const STATUS_LENGTH = 160;

const toText = value => {
  if (typeof value === 'string') return value;
  try {
    return JSON.stringify(value, null, 1);
  } catch {
    return String(value);
  }
};

// The output buffer keeps at most OUTPUT_LIMIT characters but remembers how much was printed in total.
function createOutput() {
  const kept = [];
  let size = 0;
  return {
    add(values) {
      const line = values.map(toText).join(' ');
      if (size < OUTPUT_LIMIT) kept.push(line.slice(0, OUTPUT_LIMIT - size));
      size += line.length + 1;
    },
    finish(returned, error) {
      let text = kept.join('\n');
      if (!error && returned !== undefined) text = text ? `${text}\n${toText(returned)}` : toText(returned);
      if (size > OUTPUT_LIMIT || text.length > OUTPUT_LIMIT) {
        text = `${text.slice(0, OUTPUT_LIMIT)}\n… (output stopped at ${OUTPUT_LIMIT} characters; print less)`;
      }
      if (error) text = text ? `${text}\nError: ${error}` : `Error: ${error}`;
      return text || '(no output)';
    },
  };
}

function createStatus(listener) {
  let sent = 0;
  return message => {
    if (sent >= STATUS_LIMIT) return;
    const line = String(message === undefined || message === null ? '' : message).replace(/\s+/g, ' ').trim().slice(0, STATUS_LENGTH);
    if (!line) return;
    sent += 1;
    try { listener(line); } catch { /* the program keeps running even if the listener fails */ }
  };
}

const IGNORED_KEYS = new Set(['then', 'constructor', 'toJSON', 'inspect']);

function createToolProxy({ callTool, hasTool }, counter) {
  const call = async (name, args) => {
    if (!hasTool(name)) throw new Error(`No tool is called ${name}.`);
    counter.calls += 1;
    const result = await callTool(name, args === undefined ? {} : args);
    if (!result.ok) throw new Error(`${name} returned an error: ${String(result.text).slice(0, 2000)}`);
    try { return JSON.parse(result.text); } catch { return result.text; }
  };
  return new Proxy({}, {
    get(_target, key) {
      if (typeof key !== 'string' || IGNORED_KEYS.has(key) || key in Object.prototype) {
        if (key === 'toString' || key === 'valueOf') return () => '[tools]';
        return undefined;
      }
      return args => {
        const promise = call(key, args);
        // An un-awaited call must not crash the program; awaiting it still throws.
        promise.catch(() => {});
        return promise;
      };
    },
  });
}

async function runProgram(code, { callTool, hasTool, onProgress = () => {} }) {
  const output = createOutput();
  const counter = { calls: 0 };
  const startedAt = Date.now();
  const print = (...values) => output.add(values);
  const status = createStatus(onProgress);
  const tools = createToolProxy({ callTool, hasTool }, counter);
  const consoleLike = { log: print, info: print, warn: print, error: print, debug: print };

  let returned;
  let error = '';
  try {
    const Body = Object.getPrototypeOf(async function () {}).constructor;
    // Names that would reach the host are shadowed with undefined.
    const body = new Body('tools', 'print', 'status', 'console', 'globalThis', 'process', 'require', `'use strict';\n${code}`);
    returned = await body(tools, print, status, consoleLike, undefined, undefined, undefined);
  } catch (caught) {
    error = (caught && caught.message) || String(caught);
  }
  return { output: output.finish(returned, error), ok: !error, calls: counter.calls, ms: Date.now() - startedAt };
}

const codeParameter = {
  type: 'object',
  required: ['code'],
  properties: {
    code: { type: 'string', description: 'Body of an async function. Call tools with await tools.<name>(args); print(...) what you need.' },
  },
};

function signature(tool) {
  const required = new Set((tool.parameters && tool.parameters.required) || []);
  const properties = (tool.parameters && tool.parameters.properties) || {};
  const fields = Object.keys(properties).map(name => `${name}${required.has(name) ? '' : '?'}: ${properties[name].type || 'any'}`);
  return `- tools.${tool.name}({${fields.join(', ')}}): ${tool.description || ''}`;
}

// The `exec` tool the model sees, listing every tool a program may call.
function execDefinition(tools) {
  return {
    type: 'function',
    name: 'exec',
    strict: false,
    description: 'Run a short JavaScript program (the body of an async function) that calls your app and browser tools. '
      + 'Use it when one call repeats over many items or when you only need a few facts from a large result; for one or two calls, call the tools directly. '
      + '`await tools.<name>(args)` takes the same arguments as the tool itself, returns its result (parsed if it is JSON) and throws if the call fails. '
      + 'Calls that do not depend on each other can run together with Promise.all or Promise.allSettled; keep calls whose order matters in sequence. '
      + `Only what you print(...) or return comes back to you, up to ${OUTPUT_LIMIT.toLocaleString('en-US')} characters. `
      + 'status("12 of 30 read") shows the user a short progress line. A program has 3 minutes and no file or network access of its own (use bash and fetch_url). '
      + 'If you need to see results before deciding the next step, end the program and run another.\n'
      + `Tools:\n${tools.map(signature).join('\n')}`,
    parameters: codeParameter,
  };
}

export { runProgram, execDefinition };
