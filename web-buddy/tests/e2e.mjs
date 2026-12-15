// End-to-end check in a real browser: both modes, value questions, confirms,
// pause-and-take-over, and the Claude path (with /api/plan mocked).
// Usage: start the server (npm start), then `npm run e2e`. Set SHOTS=dir for screenshots.
import { createRequire } from 'node:module';
import assert from 'node:assert/strict';
import { mkdirSync } from 'node:fs';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');
const BASE = process.env.BASE_URL || 'http://localhost:5173';
const SHOTS = process.env.SHOTS;
if (SHOTS) mkdirSync(SHOTS, { recursive: true });

const browser = await chromium.launch();
const results = [];

async function fresh() {
  const page = await browser.newPage({ viewport: { width: 1360, height: 860 } });
  page.on('pageerror', (e) => { throw new Error(`page error: ${e.message}`); });
  await page.goto(`${BASE}/#/dashboard`);
  await page.evaluate(() => localStorage.clear());
  await page.reload();
  return page;
}
const shot = (page, name) => SHOTS && page.screenshot({ path: `${SHOTS}/${name}.png` });
const bubble = (page) => page.locator('.bd-bubble');
const bubbleBtn = (page, label) => page.locator('.bd-bubble button', { hasText: label });
const data = (page) => page.evaluate(() => JSON.parse(localStorage.getItem('stockroom-pim-v1')));
async function ask(page, q) {
  await page.click('.bd-help');
  await page.fill('.bd-composer textarea', q);
  await page.keyboard.press('Enter');
  await bubbleBtn(page, 'Walk me through it').waitFor();
}
async function waitDone(page) { await page.locator('.bd-bubble', { hasText: 'All done' }).waitFor({ timeout: 20000 }); }
const spotOn = (page, id) => page.waitForFunction((id) => {
  const s = document.querySelector('.bd-spot'); const el = document.querySelector(`[data-buddy-id="${id}"]`);
  if (!s || s.hidden || !el) return false;
  const a = s.getBoundingClientRect(); const b = el.getBoundingClientRect();
  return Math.abs(a.left + 6 - b.left) < 3 && Math.abs(a.top + 6 - b.top) < 3;
}, id, { timeout: 8000 });

async function run(name, fn) {
  const t0 = Date.now();
  try { await fn(); results.push(`ok   ${name} (${Date.now() - t0}ms)`); }
  catch (e) { results.push(`FAIL ${name}: ${e.message.split('\n')[0]}`); }
}

await run('do it for me: change a price', async () => {
  const page = await fresh();
  await ask(page, 'Change the price of the Rain Jacket to $119');
  assert.match(await bubble(page).innerText(), /Change the price of Rain Jacket to 119/);
  assert.match(await bubble(page).innerText(), /Offline planner/);
  await shot(page, '01-choice');
  await bubbleBtn(page, 'Do it for me').click();
  await page.locator('.bd-bubble', { hasText: 'Typing' }).waitFor();
  await shot(page, '02-typing');
  await waitDone(page);
  assert.equal((await data(page)).products.find((p) => p.sku === 'RJ-300').price, 119);
  assert.equal(await page.evaluate(() => location.hash), '#/products');
  await shot(page, '03-done');
});

await run('walk me through it: invite a teammate (user does each step)', async () => {
  const page = await fresh();
  await ask(page, 'invite alex@example.com as a viewer');
  await bubbleBtn(page, 'Walk me through it').click();
  await spotOn(page, 'nav-settings');
  assert.match(await bubble(page).innerText(), /Open Settings in the sidebar/);
  await shot(page, '04-walk-nav');
  await page.click('[data-buddy-id="nav-settings"]');
  await spotOn(page, 'invite-email-input');
  await page.click('[data-buddy-id="invite-email-input"]');
  await page.keyboard.type('alex@example.com', { delay: 10 });
  await spotOn(page, 'invite-role-select');
  await shot(page, '05-walk-select');
  await page.selectOption('[data-buddy-id="invite-role-select"]', 'Viewer');
  await spotOn(page, 'invite-send-btn');
  assert.match(await bubble(page).innerText(), /can.t be undone/);
  await page.click('[data-buddy-id="invite-send-btn"]');
  await waitDone(page);
  const team = (await data(page)).team;
  assert.deepEqual(team.at(-1), { email: 'alex@example.com', role: 'Viewer' });
});

await run('do it for me: asks for missing values, then creates the product', async () => {
  const page = await fresh();
  await ask(page, 'add a new product');
  await bubbleBtn(page, 'Do it for me').click();
  const answer = async (text) => {
    const input = page.locator('.bd-bubble .bd-ask input:visible');
    await input.waitFor();
    await input.fill(text);
    await input.press('Enter');
  };
  await answer('Trekking Poles');
  await answer('TP-610');
  await page.locator('.bd-bubble .bd-opts button', { hasText: 'Accessories' }).click();
  await answer('65');
  await waitDone(page);
  const p = (await data(page)).products.find((x) => x.sku === 'TP-610');
  assert.ok(p, 'product created');
  assert.equal(p.name, 'Trekking Poles');
  assert.equal(p.category, 'accessories');
  assert.equal(p.price, 65);
});

await run('do it for me: delete asks for confirmation', async () => {
  const page = await fresh();
  await ask(page, 'delete the headlamp');
  await bubbleBtn(page, 'Do it for me').click();
  await bubbleBtn(page, 'Yes, go ahead').waitFor();
  await shot(page, '06-confirm');
  await bubbleBtn(page, 'Yes, go ahead').click();
  await bubbleBtn(page, 'Yes, go ahead').click(); // the dialog's Delete product button
  await waitDone(page);
  assert.equal((await data(page)).products.some((p) => p.sku === 'HL-520'), false);
});

await run('do it for me: bulk archive drafts', async () => {
  const page = await fresh();
  await ask(page, 'archive all draft products');
  await bubbleBtn(page, 'Do it for me').click();
  await waitDone(page);
  const ps = (await data(page)).products;
  assert.equal(ps.filter((p) => p.status === 'draft').length, 0);
  assert.equal(ps.find((p) => p.sku === 'DJ-310').status, 'archived');
});

await run('pause do-it mode and walk the rest', async () => {
  const page = await fresh();
  await ask(page, 'set stock of hiking boot to 30');
  await bubbleBtn(page, 'Do it for me').click();
  await page.locator('.bd-bubble', { hasText: 'Clicking' }).waitFor();
  await page.keyboard.press('Escape');
  await bubbleBtn(page, 'Walk me through the rest').click();
  // whatever step we paused on, finish it by hand
  for (let i = 0; i < 6; i++) {
    const done = await page.locator('.bd-bubble', { hasText: 'All done' }).count();
    if (done) break;
    await page.waitForTimeout(700);
    const target = await page.evaluate(() => {
      const s = document.querySelector('.bd-spot');
      if (s.hidden) return null;
      const r = s.getBoundingClientRect();
      const el = document.elementsFromPoint(r.left + r.width / 2, r.top + r.height / 2).find((e) => e.dataset?.buddyId);
      return el?.dataset.buddyId;
    });
    if (!target) continue;
    if (target === 'field-stock') { await page.fill('[data-buddy-id="field-stock"]', '30'); }
    else await page.click(`[data-buddy-id="${target}"]`);
  }
  await waitDone(page);
  assert.equal((await data(page)).products.find((p) => p.sku === 'HB-210').stock, 30);
});

await run('Claude path: server plan is used and labelled (mocked /api/plan)', async () => {
  const page = await fresh();
  await page.route('**/api/plan', async (route) => {
    const body = route.request().postDataJSON();
    assert.ok(body.manifest.elements.length > 20 && body.context.visibleTargets.includes('nav-settings'));
    await route.fulfill({ json: { source: 'claude', plan: { understood: true, summary: 'Switch the store currency to GBP.', clarification: '', steps: [
      { action: 'click', target: 'nav-settings', value: '', ask: '', say: 'Open **Settings**', confirm: false },
      { action: 'select', target: 'settings-currency', value: 'GBP', ask: '', say: 'Pick **GBP**', confirm: false },
      { action: 'click', target: 'settings-save-btn', value: '', ask: '', say: 'Click **Save settings**', confirm: false },
    ] } } });
  });
  await ask(page, 'I want prices in pounds');
  assert.match(await bubble(page).innerText(), /Planned by Claude/);
  await bubbleBtn(page, 'Do it for me').click();
  await waitDone(page);
  assert.equal((await data(page)).settings.currency, 'GBP');
});

await run('unclear request gets a clarification, not a plan', async () => {
  const page = await fresh();
  await page.click('.bd-help');
  await page.fill('.bd-composer textarea', 'change the jacket price to 100');
  await page.keyboard.press('Enter');
  await bubbleBtn(page, 'Ask again').waitFor();
  assert.match(await bubble(page).innerText(), /Which product/);
  await shot(page, '07-clarify');
});

await browser.close();
console.log(results.join('\n'));
if (results.some((r) => r.startsWith('FAIL'))) process.exit(1);
