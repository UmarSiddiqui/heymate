// Static file server for the demo + POST /api/plan, which asks Claude for a plan.
// No credentials? /api/plan answers 503 and the browser uses its offline planner.

import http from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, join, normalize, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import Anthropic from '@anthropic-ai/sdk';
import { planWithClaude, hasCredentials, MODEL, EFFORT } from './lib/claude-planner.js';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), 'public');
const PORT = Number(process.env.PORT) || 5173;
const FORCE_LOCAL = process.env.BUDDY_PLANNER === 'local';
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.svg': 'image/svg+xml', '.json': 'application/json', '.png': 'image/png', '.ico': 'image/x-icon' };

const send = (res, status, body, type = 'application/json') => {
  res.writeHead(status, { 'content-type': type, 'cache-control': 'no-store' });
  res.end(typeof body === 'string' || Buffer.isBuffer(body) ? body : JSON.stringify(body));
};

async function readJson(req, limit = 512 * 1024) {
  let size = 0; const chunks = [];
  for await (const c of req) {
    size += c.length;
    if (size > limit) throw Object.assign(new Error('Request too large'), { status: 413 });
    chunks.push(c);
  }
  return JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
}

async function handlePlan(req, res) {
  if (FORCE_LOCAL || !hasCredentials()) {
    return send(res, 503, { error: 'No Claude credentials on the server', code: 'no_credentials' });
  }
  let body;
  try { body = await readJson(req); } catch (e) { return send(res, e.status || 400, { error: e.message }); }
  const { question, context, manifest } = body;
  if (typeof question !== 'string' || !question.trim() || question.length > 2000 || !manifest?.elements) {
    return send(res, 400, { error: 'question and manifest are required' });
  }
  const t0 = Date.now();
  try {
    const { plan, dropped, model, usage } = await planWithClaude({ question: question.trim(), context, manifest });
    console.log(`[plan] ${Date.now() - t0}ms ${model} in=${usage?.input_tokens} out=${usage?.output_tokens} steps=${plan.steps.length} dropped=${dropped.length} :: ${question.slice(0, 80)}`);
    send(res, 200, { plan, source: 'claude', model });
  } catch (err) {
    let status = 502; let code = err.code || 'upstream_error';
    if (err instanceof Anthropic.AuthenticationError || err instanceof Anthropic.PermissionDeniedError) { status = 503; code = 'no_credentials'; }
    else if (err instanceof Anthropic.RateLimitError) code = 'rate_limited';
    else if (err instanceof Anthropic.APIConnectionError) code = 'unreachable';
    console.warn(`[plan] failed (${code}) after ${Date.now() - t0}ms: ${err.message}`);
    send(res, status, { error: err.message, code });
  }
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x');
  if (url.pathname === '/api/plan' && req.method === 'POST') return handlePlan(req, res);
  if (url.pathname === '/api/health') return send(res, 200, { ok: true, claude: !FORCE_LOCAL && hasCredentials(), model: MODEL, effort: EFFORT });
  if (req.method !== 'GET' && req.method !== 'HEAD') return send(res, 405, { error: 'Method not allowed' });

  const rel = normalize(decodeURIComponent(url.pathname === '/' ? '/index.html' : url.pathname)).replace(/^(\.\.[/\\])+/, '');
  const file = join(ROOT, rel);
  if (!file.startsWith(ROOT)) return send(res, 403, 'Forbidden', 'text/plain');
  try {
    send(res, 200, await readFile(file), TYPES[extname(file)] || 'application/octet-stream');
  } catch {
    send(res, 404, 'Not found', 'text/plain');
  }
});

server.listen(PORT, () => {
  const mode = FORCE_LOCAL ? 'offline planner (BUDDY_PLANNER=local)' : hasCredentials() ? `Claude planner (${MODEL}, effort ${EFFORT})` : 'offline planner (no ANTHROPIC_API_KEY set)';
  console.log(`Stockroom + HeyMate buddy on http://localhost:${PORT}  ·  ${mode}`);
});
