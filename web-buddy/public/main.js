// Wires the buddy into the demo app. This is all a host app needs to do.
import './app/app.js';
import { store } from './app/store.js';
import { manifest } from './app/buddy-manifest.js';
import { localPlan } from './app/local-planner.js';
import { createBuddy } from './buddy/buddy.js';

window.buddy = createBuddy({
  manifest,
  localPlan,
  endpoint: '/api/plan',
  getContext: () => ({
    route: location.hash || '#/dashboard',
    data: {
      products: store.state.products.map(({ sku, name, category, price, compareAt, stock, status }) => ({ sku, name, category, price, compareAt, stock, status })),
      categories: store.state.categories,
      settings: store.state.settings,
      team: store.state.team,
    },
  }),
  examples: [
    'Change the price of the Rain Jacket to $119',
    'Add a product called Trekking Poles for $65 in Accessories',
    'Archive all draft products',
    'Invite alex@example.com as a Viewer',
  ],
});
