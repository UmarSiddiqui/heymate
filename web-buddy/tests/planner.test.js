import { test } from 'node:test';
import assert from 'node:assert/strict';
import { localPlan, findProduct } from '../public/app/local-planner.js';
import { validatePlan } from '../public/buddy/plan.js';
import { manifest } from '../public/app/buddy-manifest.js';
import { seed } from '../public/app/store.js';
import { planWithClaude } from '../lib/claude-planner.js';

const ctx = (route = '#/dashboard') => ({ route, data: seed() });
const plan = (q, route) => validatePlan(localPlan(q, ctx(route)), manifest);
const targets = (p) => p.steps.map((s) => s.target);

test('every local plan validates against the manifest', () => {
  const qs = [
    'change the price of the rain jacket to $119', 'add a product called Trekking Poles for $65 in accessories',
    'archive all draft products', 'invite alex@example.com as a viewer', 'switch currency to euros',
    'set low stock alert to 5', 'export products to csv', 'create a category called Climbing under Footwear',
    'delete the headlamp', 'publish the down jacket', 'put the tent on sale for 20% off', 'set stock of hiking boot to 30',
    'change seo title of merino tee to "Merino Tee for Hikers"', 'find socks', 'move the camp sandal to accessories',
    'rename the store to Northwind Gear',
  ];
  for (const q of qs) {
    const { plan: p, dropped } = plan(q);
    assert.equal(dropped.length, 0, `${q}: dropped ${JSON.stringify(dropped)}`);
    assert.ok(p.understood && p.steps.length, `${q}: not understood`);
  }
});

test('price change navigates, opens the pricing tab and saves', () => {
  const { plan: p } = plan('change the price of the Rain Jacket to $119');
  assert.deepEqual(targets(p), ['nav-products', 'product-edit:RJ-300', 'tab-pricing', 'field-price', 'save-product-btn']);
  assert.equal(p.steps[3].value, '119');
});

test('skips navigation already done', () => {
  const { plan: p } = plan('change the price of the Rain Jacket to 99', '#/products/RJ-300');
  assert.deepEqual(targets(p), ['tab-pricing', 'field-price', 'save-product-btn']);
});

test('new product fills name, sku, category, price', () => {
  const { plan: p } = plan('Add a product called Trekking Poles for $65 in Accessories');
  const by = Object.fromEntries(p.steps.map((s) => [s.target, s.value]));
  assert.equal(by['field-name'], 'Trekking Poles');
  assert.match(by['field-sku'], /^TP-\d+$/);
  assert.equal(by['field-category'], 'accessories');
  assert.equal(by['field-price'], '65');
});

test('missing values become questions', () => {
  const { plan: p } = plan('add a new product');
  const name = p.steps.find((s) => s.target === 'field-name');
  assert.equal(name.value, '');
  assert.ok(name.ask);
});

test('bulk archive drafts and destructive steps confirm', () => {
  const { plan: p } = plan('archive all draft products');
  assert.deepEqual(targets(p), ['nav-products', 'products-filter-status', 'product-select-all', 'bulk-action-select', 'bulk-apply-btn']);
  const del = plan('delete the headlamp').plan;
  assert.ok(del.steps.filter((s) => s.target.includes('delete')).every((s) => s.confirm));
});

test('ambiguous product asks which one', () => {
  assert.equal(findProduct('change the jacket price', seed().products), null);
  const { plan: p } = plan('change the jacket price to 100');
  assert.equal(p.understood, false);
  assert.match(p.clarification, /Which product/);
});

test('validatePlan drops invented targets and forces confirm on destructive ids', () => {
  const { plan: p, dropped } = validatePlan({ understood: true, summary: 'x', clarification: '', steps: [
    { action: 'click', target: 'made-up-btn', value: '', ask: '', say: '', confirm: false },
    { action: 'click', target: 'confirm-delete-btn', value: '', ask: '', say: '', confirm: false },
    { action: 'click', target: 'product-edit:TR-100', value: '', ask: '', say: '', confirm: false },
  ] }, manifest);
  assert.equal(dropped.length, 1);
  assert.equal(p.steps.length, 2);
  assert.equal(p.steps[0].confirm, true);
  assert.ok(p.steps[1].say);
});

test('planWithClaude sends the schema and validates the reply (mocked client)', async () => {
  let sent;
  const fake = { beta: { messages: { create: async (req) => { sent = req; return {
    model: 'claude-opus-5-5', stop_reason: 'end_turn', usage: {},
    content: [{ type: 'text', text: JSON.stringify({ understood: true, summary: 'Open settings.', clarification: '', steps: [
      { action: 'click', target: 'nav-settings', value: '', ask: '', say: 'Open **Settings**', confirm: false },
      { action: 'click', target: 'nope', value: '', ask: '', say: '', confirm: false },
    ] }) }],
  }; } } } };
  const r = await planWithClaude({ question: 'settings', context: ctx(), manifest }, { anthropic: fake });
  assert.equal(sent.model, 'claude-opus-5-5');
  assert.equal(sent.output_config.format.type, 'json_schema');
  assert.equal(r.plan.steps.length, 1);
  assert.equal(r.dropped.length, 1);
});
