# HeyMate web buddy (prototype)

An AI buddy cursor for web apps. Someone clicks **Help**, then speaks or types what they want. A cursor appears and asks: **walk you through it, or do it for you?**

- **Walk me through it** points at each control in turn. It highlights the control, says what to do, and waits until the person does it.
- **Do it for me** drives the app live. It moves the cursor, clicks, types and picks options where the person can watch. Press **Stop** or <kbd>Esc</kbd> at any time to take over or switch to a walkthrough.

It comes with **Stockroom**, a small product information manager (products, categories, settings, team) to demo on.

## Run it

```sh
cd web-buddy
npm install
export ANTHROPIC_API_KEY=sk-ant-...   # optional, see below
npm start                             # http://localhost:5173
```

The server needs no credentials to start. Without them, the browser uses a built-in **offline planner**, a set of hand-written recipes for common Stockroom tasks, so the demo always works. With a key (or after `ant auth login`), each request goes to Claude (`claude-opus-5-5`, effort `low`). The buddy's bubble shows which planner answered.

| Env var | Default | |
|---|---|---|
| `ANTHROPIC_API_KEY` | — | Turns on the Claude planner |
| `BUDDY_MODEL` | `claude-opus-5-5` | |
| `BUDDY_EFFORT` | `low` | `low` keeps responses quick. Raise it if plans get sloppy |
| `BUDDY_PLANNER` | — | Set it to `local` to force the offline planner |
| `PORT` | `5173` | |

Voice input uses the browser's Web Speech API, which needs Chrome, Edge or Safari on `localhost` or HTTPS. When someone asks by voice, the buddy also speaks its replies.

### Things to try

- "Change the price of the Rain Jacket to $119"
- "Add a product called Trekking Poles for $65 in Accessories"
- "Add a new product" (in do-it mode the buddy asks for each missing value)
- "Archive all draft products"
- "Put the tent on sale for 20% off"
- "Delete the headlamp" (asks for confirmation before anything destructive)
- "Invite alex@example.com as a Viewer"
- "Switch the currency to euros"
- "Create a category called Climbing under Footwear"

**Reset demo data** in the sidebar restores the seed catalog.

## How it works

```
Help ─▶ question + screen context ─▶ POST /api/plan ─▶ Claude (structured JSON plan)
                                         │ 503 / error
                                         └──▶ offline planner (in the browser)
plan ─▶ validate against the manifest ─▶ choose mode ─▶ runner (walk | do)
```

1. **Manifest** (`public/app/buddy-manifest.js`). The host app lists every control the buddy may touch by its `data-buddy-id`, with where it lives, its label and any notes. Patterned ids such as `product-edit:{sku}` are filled from live data. `reveal` says "click this tab first".
2. **Context**. The buddy sends the question, the manifest, the current route, the ids visible on screen right now, and a data snapshot from the host's `getContext()`.
3. **Plan** (`lib/claude-planner.js`). One Messages API call with a JSON-schema output format, so the reply is always parseable. Each step is `click | type | select | say`, with a target id, value, an `ask` question for missing values, a `say` instruction for the walkthrough, and `confirm` for destructive steps.
4. **Validate** (`public/buddy/plan.js`). The client and the server share this file. It drops any step whose target isn't in the manifest, so the model can't invent selectors. It also forces `confirm` on controls the manifest marks as destructive.
5. **Run** (`public/buddy/buddy.js`). For each step the runner:
   - waits for the target to appear (pages re-render after navigation);
   - inserts a missing tab click from `reveal`;
   - scrolls to the target, flies the cursor over and spotlights it.

   In **walk** mode it listens for the person's own click, input or change on that control. In **do** mode it clicks, types character by character through the native value setter (so React or Vue apps notice), and picks select options. At any step you can switch modes ("Do this step", "Do the rest", Stop → "Walk me through the rest").

## Add it to another app

```js
import { createBuddy } from './buddy/buddy.js';
createBuddy({
  manifest,                 // your controls, keyed by data-buddy-id
  getContext: () => ({ route: location.pathname, data: {/* what the planner should know */} }),
  localPlan,                // optional offline fallback (question, ctx) => plan
  endpoint: '/api/plan',
  examples: ['…'],
});
```

Then add `data-buddy-id` attributes to those controls and include `buddy/buddy.css`. `buddy/` has no dependency on the demo app.

## Tests

```sh
npm test                          # planner + validation + Claude request shape (mocked client)
npm start & npm run e2e           # Playwright: both modes, questions, confirms, pause/take-over, Claude path (mocked /api/plan)
```

## Prototype limits

- The live Claude path is only tested against a mocked API response. Before a demo, run a few real requests with a key.
- The buddy only acts on controls in the manifest. A production version would also want a DOM-reading fallback for unlisted UI, plus server-side permission checks.
- The offline planner covers Stockroom's common tasks only. Anything else gets a "try asking like this" reply.
- There's no persistence or auth around `/api/plan`. Add both before putting this anywhere public.
