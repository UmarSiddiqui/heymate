// Turns "what the user asked" + "what's on screen" into a step-by-step UI plan
// with one Claude call (structured output, so the reply is always valid JSON).

import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import Anthropic from '@anthropic-ai/sdk';
import { PLAN_SCHEMA, validatePlan } from '../public/buddy/plan.js';

export const MODEL = process.env.BUDDY_MODEL || 'claude-opus-5-5';
// Low effort keeps the buddy snappy; planning a few clicks rarely needs more.
export const EFFORT = process.env.BUDDY_EFFORT || 'low';

const SYSTEM = `You are the planning brain of an on-screen helper cursor that lives inside a web app.
A person asked for help. Turn the request into the exact sequence of UI actions a person would perform in THIS app.
The same plan is used two ways: shown to the person one step at a time ("walk me through it"), or performed by the cursor ("do it for me").

You receive JSON with:
- question: what the person said or typed (speech-to-text may be imperfect; read it charitably)
- manifest: the app's controls. Each element has an id (the target you must use), where it lives ("on"), kind, label, and notes. Ids containing {param} are patterns: fill them from real data, e.g. product-edit:{sku} -> product-edit:TR-100.
- context.route: the page the person is on now
- context.visibleTargets: ids visible on screen right now
- context.data: a snapshot of the app's data

Rules:
- Only use targets that exist in the manifest (patterns filled with real values from context.data). Never invent ids.
- Start from the current route. Include every navigation click (sidebar, list rows, tabs, dialog buttons) needed to reach each control. Skip navigation that isn't needed because the control is already visible.
- Fields behind a tab need the tab click first (see an element's "reveal").
- One action per step: click, type (replaces the field's whole value), select (value = the option value from the manifest/data, e.g. a category id), or say (a short tip with no target).
- Finish the job: include the save/apply/create/download click that commits the change.
- Values must be exact and ready to enter: plain numbers for prices (119, not "$119"), real ids for selects.
- If a value is required but the person didn't give it and you can't sensibly infer it, leave value empty and put a short question in ask. For new SKUs you may propose one in the app's format if none was given.
- say: imperative, friendly, under 15 words, the control's visible label in **bold**. e.g. "Open the **Pricing & inventory** tab".
- confirm: true for anything destructive or outward-facing (deleting, archiving many items, sending invites/emails).
- summary: one short sentence describing the outcome, e.g. "Change the Rain Jacket price to $119."
- If the request is ambiguous (e.g. several products match), impossible in this app, or not a task, set understood=false, no steps, and put a short helpful reply or question in clarification. If it's a question you can answer from the data, answer it in clarification.`;

let client;
function getClient() {
  client ??= new Anthropic({ timeout: 45_000, maxRetries: 1 });
  return client;
}

export function hasCredentials() {
  return !!(process.env.ANTHROPIC_API_KEY || process.env.ANTHROPIC_AUTH_TOKEN || process.env.ANTHROPIC_PROFILE || process.env.ANTHROPIC_FEDERATION_RULE_ID ||
    existsSync(join(homedir(), '.config', 'anthropic'))); // `ant auth login` profile
}

export async function planWithClaude({ question, context, manifest }, { anthropic = getClient() } = {}) {
  const payload = { question, manifest, context };
  const response = await anthropic.beta.messages.create({
    model: MODEL,
    max_tokens: 16000,
    // Opus 5.5 can decline some requests; let the API reroute instead of failing.
    betas: ['server-side-fallback-2026-07-01'],
    fallbacks: 'default',
    output_config: { effort: EFFORT, format: { type: 'json_schema', schema: PLAN_SCHEMA } },
    system: SYSTEM,
    messages: [{ role: 'user', content: JSON.stringify(payload) }],
  });

  if (response.stop_reason === 'refusal') {
    throw Object.assign(new Error('The model declined this request.'), { code: 'refusal' });
  }
  if (response.stop_reason === 'max_tokens') {
    throw Object.assign(new Error('The plan was cut off.'), { code: 'truncated' });
  }
  const text = response.content.filter((b) => b.type === 'text').map((b) => b.text).join('');
  let raw;
  try {
    raw = JSON.parse(text);
  } catch {
    throw Object.assign(new Error('The planner returned malformed JSON.'), { code: 'bad_json' });
  }
  const { plan, dropped } = validatePlan(raw, manifest);
  return { plan, dropped, model: response.model, usage: response.usage };
}
