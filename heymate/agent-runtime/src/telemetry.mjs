// Local performance log for agent turns: model request timings, token counts and tool durations.
// It never records prompts, responses, tool arguments, tool results, headers or error text: only names, numbers and
// fixed outcome labels. Rows go to <home>/logs/agent-timing.jsonl, owner-only, rotated at 1 MiB.
import { randomUUID } from 'node:crypto';
import { appendFileSync, closeSync, constants, fchmodSync, fstatSync, mkdirSync, openSync, renameSync } from 'node:fs';
import path from 'node:path';
import lockfile from 'proper-lockfile';

const MAX_LOG_BYTES = 1024 * 1024;
const LOG_FLAGS = constants.O_WRONLY | constants.O_APPEND | constants.O_CREAT
  | constants.O_NOFOLLOW | constants.O_NONBLOCK;

function openPrivateLog(file) {
  const descriptor = openSync(file, LOG_FLAGS, 0o600);
  try {
    const info = fstatSync(descriptor);
    if (!info.isFile() || info.nlink !== 1) throw new Error('Expected a private telemetry file');
    fchmodSync(descriptor, 0o600);
    return { descriptor, size: info.size };
  } catch (error) {
    closeSync(descriptor);
    throw error;
  }
}

function privateAppend(file, value) {
  let release;
  try {
    release = lockfile.lockSync(file, { realpath: false });
  } catch (error) {
    if (error.code !== 'ELOCKED') throw error;
  }
  try {
    let log = openPrivateLog(file);
    try {
      // A concurrent writer can still append to the current or rotated inode.
      // Only the lock holder rotates, so a second writer cannot replace .1.
      if (release && log.size >= MAX_LOG_BYTES) {
        renameSync(file, `${file}.1`);
        const next = openPrivateLog(file);
        closeSync(log.descriptor);
        log = next;
      }
      appendFileSync(log.descriptor, `${JSON.stringify(value)}\n`);
    } finally {
      closeSync(log.descriptor);
    }
  } finally {
    release?.();
  }
}
const LOG_NAME = 'agent-timing.jsonl';
const label = value => (typeof value === 'string' && /^[\w.:/-]{1,160}$/.test(value) ? value : 'unknown');
const whole = value => (Number.isFinite(value) && value >= 0 ? value : 0);
const span = (from, to) => (Number.isFinite(from) && Number.isFinite(to) ? Math.max(0, to - from) : null);
const textLength = result => (result?.content ?? []).filter(part => part?.type === 'text').reduce((sum, part) => sum + (part.text?.length ?? 0), 0);

const emptyTotals = () => ({ modelCalls: 0, modelMs: 0, tokensIn: 0, tokensCached: 0, tokensOut: 0, tokensReasoning: 0,
  toolRuns: 0, toolFailures: 0, prefetchedReads: 0, compactions: 0 });

function tally(totals, row) {
  if (row.type === 'model' && row.purpose !== 'compaction') {
    totals.modelCalls += 1;
    totals.modelMs += span(row.sentAt, row.endedAt) ?? 0;
    totals.tokensIn += row.tokens?.input ?? 0;
    totals.tokensCached += row.tokens?.cachedRead ?? 0;
    totals.tokensOut += row.tokens?.output ?? 0;
    totals.tokensReasoning += row.tokens?.reasoning ?? 0;
  } else if (row.type === 'tool') {
    totals.toolRuns += 1;
    if (!row.ok) totals.toolFailures += 1;
    if (row.prefetched) totals.prefetchedReads += 1;
  } else if (row.type === 'compaction') {
    totals.compactions += 1;
  }
}

// Pi reports usage as { input, output, cacheRead, cacheWrite, reasoning }.
function tokensFrom(usage) {
  if (!usage) return null;
  return { input: whole(usage.input), cachedRead: whole(usage.cacheRead), cacheWrite: whole(usage.cacheWrite),
    output: whole(usage.output), reasoning: Number.isFinite(usage.reasoning) ? whole(usage.reasoning) : null };
}

export function createTelemetry({ home, sessionID, model, provider, effort, now = Date.now, write } = {}) {
  let logFile = null;
  if (!write && home) {
    try {
      const folder = path.join(home, 'logs');
      mkdirSync(folder, { recursive: true, mode: 0o700 });
      logFile = path.join(folder, LOG_NAME);
    } catch { /* no log folder: nothing is written */ }
  }
  let totals = emptyTotals();
  let pending = null;          // the model request in flight
  const running = new Map();   // tool call id -> { name, startedAt }
  let compacting = false;

  const record = row => {
    try {
      tally(totals, row);
      const full = { session: sessionID ?? null, ...row };
      if (write) write(full);
      else if (logFile) privateAppend(logFile, full);
    } catch { /* timing is best effort and never affects the turn */ }
  };

  const closeRequest = (message, outcome) => {
    if (!pending) return;
    const calls = (message?.content ?? []).filter(part => part.type === 'toolCall').map(part => label(part.name));
    record({ ...pending, endedAt: now(), tokens: tokensFrom(message?.usage), toolsRequested: calls,
      outcome: outcome ?? label(message?.stopReason ?? 'unknown') });
    pending = null;
  };

  const toolRow = (id, name, startedAt, extra) => ({ type: 'tool', id: label(id), name, startedAt, endedAt: now(), ...extra });

  return {
    beforeRequest(payload) {
      if (pending) closeRequest(null, 'replaced');
      let requestBytes = null;
      try { requestBytes = Buffer.byteLength(JSON.stringify(payload)); } catch { /* unknown size */ }
      pending = { type: 'model', id: randomUUID(), purpose: compacting ? 'compaction' : 'turn',
        model: label(model), provider: label(provider), effort: label(effort),
        sentAt: now(), headersAt: null, firstThinkingAt: null, firstOutputAt: null, httpStatus: null, requestBytes };
    },
    afterResponse(status) {
      if (!pending) return;
      if (pending.headersAt === null) pending.headersAt = now();
      pending.httpStatus = Number.isInteger(status) ? status : null;
    },
    onEvent(event) {
      switch (event.type) {
        case 'agent_start':
          totals = emptyTotals(); running.clear(); compacting = false;
          break;
        case 'message_update': {
          if (!pending) break;
          const kind = event.assistantMessageEvent?.type;
          if (kind === 'thinking_delta' && pending.firstThinkingAt === null) pending.firstThinkingAt = now();
          if ((kind === 'text_delta' || kind === 'toolcall_delta') && pending.firstOutputAt === null) pending.firstOutputAt = now();
          break;
        }
        case 'message_end':
          if (event.message?.role === 'assistant') {
            const reason = event.message.stopReason;
            closeRequest(event.message, reason === 'error' || reason === 'aborted' ? reason : undefined);
          }
          break;
        case 'tool_execution_start':
          running.set(event.toolCallId, { name: label(event.toolName), startedAt: now() });
          break;
        case 'tool_execution_end': {
          const started = running.get(event.toolCallId);
          running.delete(event.toolCallId);
          const details = event.result?.details;
          const prefetched = details?.early === true;
          const runMs = prefetched ? details.early_ms : event.durationMs;
          record(toolRow(event.toolCallId, started?.name ?? label(event.toolName),
            prefetched ? details.early_started : started?.startedAt ?? null, {
              ok: !event.isError, error: event.isError ? 'failed' : null, resultChars: textLength(event.result),
              ...(prefetched ? { prefetched: true } : {}),
              ...(Number.isFinite(runMs) && runMs >= 0 ? { runMs } : {}),
            }));
          break;
        }
        case 'compaction_start':
        case 'auto_compaction_start':
          compacting = true;
          record({ type: 'compaction', id: randomUUID(), at: now() });
          break;
        case 'compaction_end':
        case 'auto_compaction_end':
          compacting = false;
          break;
        case 'agent_end':
          if (pending) closeRequest(null, 'interrupted');
          for (const [id, call] of running) record(toolRow(id, call.name, call.startedAt, { ok: false, error: 'interrupted', resultChars: 0 }));
          running.clear();
          break;
        default:
          break;
      }
    },
    totals() { return { ...totals }; },
  };
}
