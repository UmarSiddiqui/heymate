// Plan shape + validation, shared by the browser runtime and the Node server.
//
// A plan is what the planner (Claude or the offline fallback) returns:
// {
//   understood: boolean,
//   summary: string,          // one line: what we're about to do
//   clarification: string,    // when understood=false, what to ask the user
//   steps: [{ action: 'click'|'type'|'select'|'say', target, value, ask, say, confirm }]
// }

export const ACTIONS = ['click', 'type', 'select', 'say'];

export const PLAN_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  required: ['understood', 'summary', 'clarification', 'steps'],
  properties: {
    understood: { type: 'boolean', description: 'False when the request is unclear or impossible in this app.' },
    summary: { type: 'string', description: 'One short sentence, second person, saying what will happen. e.g. "Change the Trail Runner Shoe price to $99."' },
    clarification: { type: 'string', description: 'If understood is false: a short question or explanation for the user. Otherwise empty.' },
    steps: {
      type: 'array',
      items: {
        type: 'object',
        additionalProperties: false,
        required: ['action', 'target', 'value', 'ask', 'say', 'confirm'],
        properties: {
          action: { type: 'string', enum: ACTIONS },
          target: { type: 'string', description: 'A buddy id from the manifest with any {param} filled in. Empty for say.' },
          value: { type: 'string', description: 'Text to type or option value to select. Empty for click/say, or when unknown (then set ask).' },
          ask: { type: 'string', description: 'If value is needed but unknown: the question to ask the user. Otherwise empty.' },
          say: { type: 'string', description: 'Instruction shown to the user in walkthrough mode, imperative, under 15 words. Use **bold** for the control label.' },
          confirm: { type: 'boolean', description: 'True for destructive or outward-facing actions (delete, send invite).' },
        },
      },
    },
  },
};

const escapeRe = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

export function compileManifest(manifest) {
  return manifest.elements.map((el) => ({
    ...el,
    re: new RegExp('^' + el.id.split(/\{[^}]+\}/).map(escapeRe).join('[^\\s"]+') + '$'),
  }));
}

export function findElementSpec(compiled, target) {
  return compiled.find((el) => el.re.test(target));
}

// Drops steps that reference unknown targets or are malformed, normalizes
// field types, and returns { plan, dropped }.
export function validatePlan(raw, manifest) {
  const compiled = compileManifest(manifest);
  const dropped = [];
  const plan = {
    understood: !!raw?.understood,
    summary: String(raw?.summary ?? '').slice(0, 300),
    clarification: String(raw?.clarification ?? '').slice(0, 400),
    steps: [],
  };
  for (const s of Array.isArray(raw?.steps) ? raw.steps.slice(0, 40) : []) {
    const step = {
      action: String(s?.action ?? ''),
      target: String(s?.target ?? '').trim(),
      value: s?.value == null ? '' : String(s.value),
      ask: String(s?.ask ?? ''),
      say: String(s?.say ?? '').slice(0, 240),
      confirm: !!s?.confirm,
    };
    if (!ACTIONS.includes(step.action)) { dropped.push({ step, why: 'unknown action' }); continue; }
    if (step.action === 'say') { if (step.say) plan.steps.push({ ...step, target: '' }); continue; }
    const spec = findElementSpec(compiled, step.target);
    if (!spec) { dropped.push({ step, why: 'unknown target' }); continue; }
    if (spec.destructive) step.confirm = true;
    if (!step.say) step.say = defaultSay(step, spec);
    plan.steps.push(step);
  }
  if (plan.understood && !plan.steps.length && !plan.summary) plan.understood = false;
  return { plan, dropped };
}

function defaultSay(step, spec) {
  const label = spec.label || step.target;
  if (step.action === 'click') return `Click **${label}**`;
  if (step.action === 'type') return step.value ? `Type **${step.value}** into **${label}**` : `Fill in **${label}**`;
  return step.value ? `Choose **${step.value}** for **${label}**` : `Pick an option for **${label}**`;
}
