// Stockroom: a small product information manager (PIM) used to demo the buddy.
// Plain DOM + hash routing. Every control the buddy may touch carries a stable
// data-buddy-id; buddy-manifest.js describes them for the planner.

import { store, slugify } from './store.js';

const main = document.getElementById('main');
const modalRoot = document.getElementById('modal-root');
const toastRoot = document.getElementById('toast-root');

export const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const money = (n) => new Intl.NumberFormat('en-US', { style: 'currency', currency: store.state.settings.currency }).format(Number(n) || 0);
const STATUSES = [['active', 'Active'], ['draft', 'Draft'], ['archived', 'Archived']];
const CURRENCIES = [['USD', 'US dollar (USD)'], ['EUR', 'Euro (EUR)'], ['GBP', 'British pound (GBP)'], ['CAD', 'Canadian dollar (CAD)'], ['AUD', 'Australian dollar (AUD)'], ['JPY', 'Japanese yen (JPY)']];
const ROLES = ['Admin', 'Editor', 'Viewer'];

const options = (pairs, selected) => pairs.map(([v, l]) => `<option value="${esc(v)}"${v === selected ? ' selected' : ''}>${esc(l)}</option>`).join('');
const categoryOptions = (selected, blank = 'Choose a category') =>
  `<option value="">${esc(blank)}</option>` + options(store.state.categories.map((c) => [c.id, c.parent ? `${store.categoryName(c.parent)} › ${c.name}` : c.name]), selected);

// ---------- toast + modal ----------

export function toast(msg, kind = 'ok') {
  const el = document.createElement('div');
  el.className = `toast ${kind}`;
  el.setAttribute('role', 'status');
  el.textContent = msg;
  toastRoot.appendChild(el);
  setTimeout(() => el.classList.add('out'), 2600);
  setTimeout(() => el.remove(), 3000);
}

function openModal(title, body, bind) {
  modalRoot.innerHTML = `<div class="modal-backdrop"><div class="modal" role="dialog" aria-modal="true" aria-label="${esc(title)}">
    <header><h2>${esc(title)}</h2><button class="icon-btn" data-close aria-label="Close">×</button></header>
    ${body}</div></div>`;
  const close = () => { modalRoot.innerHTML = ''; };
  modalRoot.querySelectorAll('[data-close]').forEach((b) => b.addEventListener('click', close));
  modalRoot.querySelector('.modal-backdrop').addEventListener('mousedown', (e) => { if (e.target === e.currentTarget) close(); });
  bind?.(modalRoot.querySelector('.modal'), close);
  modalRoot.querySelector('input, select, textarea')?.focus();
}

// ---------- router ----------

function currentRoute() {
  const h = location.hash || '#/dashboard';
  const [, section, arg] = h.split('/');
  return { section: section || 'dashboard', arg };
}

function render() {
  const { section, arg } = currentRoute();
  modalRoot.innerHTML = '';
  document.querySelectorAll('.nav a').forEach((a) => a.classList.toggle('active', a.dataset.section === section));
  document.getElementById('store-name').textContent = store.state.settings.storeName;
  if (section === 'products' && arg) return editorView(arg);
  ({ dashboard: dashboardView, products: productsView, categories: categoriesView, settings: settingsView }[section] ?? dashboardView)();
  main.focus({ preventScroll: true });
}

window.addEventListener('hashchange', render);
document.getElementById('reset-demo').addEventListener('click', () => {
  store.reset();
  listState.selected.clear();
  render();
  toast('Demo data reset');
});

// ---------- dashboard ----------

function dashboardView() {
  const { products, categories, settings } = store.state;
  const low = products.filter((p) => p.status !== 'archived' && p.stock <= settings.lowStock);
  main.innerHTML = `
    <header class="page-head"><div><h1>Dashboard</h1><p class="muted">Overview of your catalog.</p></div></header>
    <div class="stats">
      <div class="stat"><span>Products</span><strong>${products.length}</strong></div>
      <div class="stat"><span>Active</span><strong>${products.filter((p) => p.status === 'active').length}</strong></div>
      <div class="stat"><span>Drafts</span><strong>${products.filter((p) => p.status === 'draft').length}</strong></div>
      <div class="stat warn"><span>Low stock</span><strong>${low.length}</strong></div>
      <div class="stat"><span>Categories</span><strong>${categories.length}</strong></div>
    </div>
    <section class="card">
      <h2>Low stock <span class="muted">(at or below ${settings.lowStock} units)</span></h2>
      ${low.length ? `<ul class="plain">${low.map((p) => `<li><a href="#/products/${esc(p.sku)}">${esc(p.name)}</a> <span class="muted">${esc(p.sku)} · ${p.stock} left</span></li>`).join('')}</ul>` : '<p class="muted">Nothing is running low.</p>'}
    </section>`;
}

// ---------- products list ----------

const listState = { q: '', status: '', selected: new Set() };

function productsView() {
  main.innerHTML = `
    <header class="page-head">
      <div><h1>Products</h1><p class="muted">${store.state.products.length} products in your catalog.</p></div>
      <div class="actions">
        <button class="btn" data-buddy-id="export-btn">Export</button>
        <a class="btn primary" href="#/products/new" data-buddy-id="new-product-btn">+ New product</a>
      </div>
    </header>
    <section class="card flush">
      <div class="toolbar">
        <input type="search" placeholder="Search by name or SKU" aria-label="Search products" data-buddy-id="products-search" value="${esc(listState.q)}">
        <select aria-label="Filter by status" data-buddy-id="products-filter-status">
          <option value="">All statuses</option>${options(STATUSES, listState.status)}
        </select>
        <div class="bulk">
          <span class="muted" id="sel-count"></span>
          <select aria-label="Bulk action" data-buddy-id="bulk-action-select">
            <option value="">Bulk action…</option>
            <option value="active">Set active</option><option value="draft">Set draft</option><option value="archived">Archive</option>
          </select>
          <button class="btn" data-buddy-id="bulk-apply-btn">Apply</button>
        </div>
      </div>
      <table class="table">
        <thead><tr><th class="check"><input type="checkbox" aria-label="Select all" data-buddy-id="product-select-all"></th><th>Product</th><th>SKU</th><th>Category</th><th class="num">Price</th><th class="num">Stock</th><th>Status</th></tr></thead>
        <tbody id="rows"></tbody>
      </table>
    </section>`;

  const search = main.querySelector('[data-buddy-id="products-search"]');
  search.addEventListener('input', () => { listState.q = search.value; renderRows(); });
  const filter = main.querySelector('[data-buddy-id="products-filter-status"]');
  filter.addEventListener('change', () => { listState.status = filter.value; renderRows(); });
  main.querySelector('[data-buddy-id="product-select-all"]').addEventListener('change', (e) => {
    visibleProducts().forEach((p) => (e.target.checked ? listState.selected.add(p.sku) : listState.selected.delete(p.sku)));
    renderRows();
  });
  main.querySelector('[data-buddy-id="bulk-apply-btn"]').addEventListener('click', () => {
    const action = main.querySelector('[data-buddy-id="bulk-action-select"]').value;
    if (!listState.selected.size) return toast('Select at least one product first', 'warn');
    if (!action) return toast('Choose a bulk action first', 'warn');
    const n = listState.selected.size;
    store.state.products.forEach((p) => { if (listState.selected.has(p.sku)) p.status = action; });
    store.save();
    listState.selected.clear();
    productsView();
    toast(`Updated ${n} product${n === 1 ? '' : 's'}`);
  });
  main.querySelector('[data-buddy-id="export-btn"]').addEventListener('click', openExport);
  renderRows();
}

function visibleProducts() {
  const q = listState.q.trim().toLowerCase();
  return store.state.products.filter((p) =>
    (!listState.status || p.status === listState.status) &&
    (!q || p.name.toLowerCase().includes(q) || p.sku.toLowerCase().includes(q)));
}

function renderRows() {
  const rows = main.querySelector('#rows');
  if (!rows) return;
  const list = visibleProducts();
  const low = store.state.settings.lowStock;
  rows.innerHTML = list.length ? list.map((p) => `
    <tr data-buddy-id="product-row:${esc(p.sku)}">
      <td class="check"><input type="checkbox" aria-label="Select ${esc(p.name)}" data-buddy-id="product-select:${esc(p.sku)}" data-sku="${esc(p.sku)}"${listState.selected.has(p.sku) ? ' checked' : ''}></td>
      <td><a href="#/products/${esc(p.sku)}" data-buddy-id="product-edit:${esc(p.sku)}">${esc(p.name)}</a></td>
      <td class="mono">${esc(p.sku)}</td>
      <td>${esc(store.categoryName(p.category))}</td>
      <td class="num">${money(p.price)}</td>
      <td class="num">${p.stock <= low ? `<span class="badge warn">${p.stock}</span>` : p.stock}</td>
      <td><span class="pill ${p.status}">${esc(p.status)}</span></td>
    </tr>`).join('') : '<tr><td colspan="7" class="empty">No products match.</td></tr>';
  rows.querySelectorAll('input[data-sku]').forEach((cb) => cb.addEventListener('change', () => {
    cb.checked ? listState.selected.add(cb.dataset.sku) : listState.selected.delete(cb.dataset.sku);
    updateSelCount();
  }));
  updateSelCount();
}

function updateSelCount() {
  const el = main.querySelector('#sel-count');
  if (el) el.textContent = listState.selected.size ? `${listState.selected.size} selected` : '';
}

function openExport() {
  openModal('Export products', `
    <div class="form">
      <label>Format<select data-buddy-id="export-format-select"><option value="csv">CSV (spreadsheet)</option><option value="json">JSON</option></select></label>
      <label class="check-row"><input type="checkbox" data-buddy-id="export-include-archived"> Include archived products</label>
    </div>
    <footer><button class="btn" data-close>Cancel</button><button class="btn primary" data-buddy-id="export-download-btn">Download</button></footer>`,
  (m, close) => {
    m.querySelector('[data-buddy-id="export-download-btn"]').addEventListener('click', () => {
      const fmt = m.querySelector('[data-buddy-id="export-format-select"]').value;
      const withArchived = m.querySelector('[data-buddy-id="export-include-archived"]').checked;
      const rows = store.state.products.filter((p) => withArchived || p.status !== 'archived');
      const cols = ['sku', 'name', 'category', 'price', 'stock', 'status'];
      const body = fmt === 'json'
        ? JSON.stringify(rows, null, 2)
        : [cols.join(','), ...rows.map((p) => cols.map((c) => `"${String(p[c]).replace(/"/g, '""')}"`).join(','))].join('\n');
      const a = document.createElement('a');
      a.href = URL.createObjectURL(new Blob([body], { type: fmt === 'json' ? 'application/json' : 'text/csv' }));
      a.download = `products.${fmt}`;
      a.click();
      close();
      toast(`Exported ${rows.length} products as ${fmt.toUpperCase()}`);
    });
  });
}

// ---------- product editor ----------

function editorView(skuArg) {
  const isNew = skuArg === 'new';
  const p = isNew
    ? { sku: '', name: '', category: '', price: '', compareAt: '', stock: 0, status: 'draft', description: '', seoTitle: '', slug: '' }
    : store.product(decodeURIComponent(skuArg));
  if (!p) {
    main.innerHTML = `<p class="muted">That product doesn't exist. <a href="#/products">Back to products</a></p>`;
    return;
  }
  main.innerHTML = `
    <nav class="crumbs"><a href="#/products" data-buddy-id="back-to-products">Products</a> › ${isNew ? 'New product' : esc(p.name)}</nav>
    <header class="page-head"><div><h1>${isNew ? 'New product' : esc(p.name)}</h1>${isNew ? '' : `<p class="muted mono">${esc(p.sku)}</p>`}</div>
      <div class="actions">
        ${isNew ? '' : '<button class="btn danger-ghost" data-buddy-id="delete-product-btn">Delete</button>'}
        <a class="btn" href="#/products">Cancel</a>
        <button class="btn primary" data-buddy-id="save-product-btn">Save product</button>
      </div>
    </header>
    <div class="tabs" role="tablist">
      <button role="tab" class="tab active" data-tab="general" data-buddy-id="tab-general">General</button>
      <button role="tab" class="tab" data-tab="pricing" data-buddy-id="tab-pricing">Pricing &amp; inventory</button>
      <button role="tab" class="tab" data-tab="seo" data-buddy-id="tab-seo">SEO</button>
    </div>
    <section class="card form" data-panel="general">
      <label>Product name<input data-buddy-id="field-name" name="name" value="${esc(p.name)}" placeholder="e.g. Trail Runner Shoe"></label>
      <div class="grid2">
        <label>SKU<input data-buddy-id="field-sku" name="sku" value="${esc(p.sku)}" placeholder="e.g. TR-100"${isNew ? '' : ' readonly'}></label>
        <label>Category<select data-buddy-id="field-category" name="category">${categoryOptions(p.category)}</select></label>
      </div>
      <label>Status<select data-buddy-id="field-status" name="status">${options(STATUSES, p.status)}</select></label>
      <label>Description<textarea data-buddy-id="field-description" name="description" rows="3">${esc(p.description)}</textarea></label>
    </section>
    <section class="card form" data-panel="pricing" hidden>
      <div class="grid2">
        <label>Price (${esc(store.state.settings.currency)})<input data-buddy-id="field-price" name="price" inputmode="decimal" value="${esc(p.price)}" placeholder="0.00"></label>
        <label>Compare-at price<input data-buddy-id="field-compare-at" name="compareAt" inputmode="decimal" value="${esc(p.compareAt || '')}" placeholder="Shown struck through"></label>
      </div>
      <label>Stock on hand<input data-buddy-id="field-stock" name="stock" inputmode="numeric" value="${esc(p.stock)}"></label>
    </section>
    <section class="card form" data-panel="seo" hidden>
      <label>SEO title<input data-buddy-id="field-seo-title" name="seoTitle" value="${esc(p.seoTitle)}" placeholder="Shown in search results"></label>
      <label>URL handle<input data-buddy-id="field-slug" name="slug" value="${esc(p.slug)}" placeholder="trail-runner-shoe"></label>
    </section>`;

  main.querySelectorAll('.tab').forEach((t) => t.addEventListener('click', () => {
    main.querySelectorAll('.tab').forEach((x) => x.classList.toggle('active', x === t));
    main.querySelectorAll('[data-panel]').forEach((panel) => { panel.hidden = panel.dataset.panel !== t.dataset.tab; });
  }));

  const val = (n) => main.querySelector(`[name="${n}"]`).value.trim();
  main.querySelector('[data-buddy-id="save-product-btn"]').addEventListener('click', () => {
    const name = val('name');
    const sku = val('sku').toUpperCase();
    const price = Number(val('price').replace(/[^\d.]/g, ''));
    if (!name) return toast('Give the product a name', 'warn');
    if (!sku) return toast('Give the product a SKU', 'warn');
    if (isNew && store.product(sku)) return toast(`SKU ${sku} is already used`, 'warn');
    if (!(price >= 0) || val('price') === '') return toast('Enter a price on the Pricing tab', 'warn');
    const next = {
      sku, name, price,
      category: val('category'),
      status: val('status'),
      description: val('description'),
      compareAt: Number(val('compareAt').replace(/[^\d.]/g, '')) || 0,
      stock: parseInt(val('stock'), 10) || 0,
      seoTitle: val('seoTitle'),
      slug: val('slug') || slugify(name),
    };
    if (isNew) store.state.products.unshift(next);
    else Object.assign(p, next);
    store.save();
    toast(`Saved ${name}`);
    location.hash = '#/products';
  });

  main.querySelector('[data-buddy-id="delete-product-btn"]')?.addEventListener('click', () => {
    openModal('Delete product?', `
      <p>This permanently removes <strong>${esc(p.name)}</strong> (${esc(p.sku)}) from your catalog.</p>
      <footer><button class="btn" data-close data-buddy-id="cancel-delete-btn">Cancel</button><button class="btn danger" data-buddy-id="confirm-delete-btn">Delete product</button></footer>`,
    (m, close) => m.querySelector('[data-buddy-id="confirm-delete-btn"]').addEventListener('click', () => {
      store.state.products = store.state.products.filter((x) => x.sku !== p.sku);
      listState.selected.delete(p.sku);
      store.save();
      close();
      toast(`Deleted ${p.name}`);
      location.hash = '#/products';
    }));
  });
}

// ---------- categories ----------

function categoriesView() {
  const { categories, products } = store.state;
  main.innerHTML = `
    <header class="page-head"><div><h1>Categories</h1><p class="muted">Group products so shoppers can browse.</p></div>
      <div class="actions"><button class="btn primary" data-buddy-id="new-category-btn">+ New category</button></div></header>
    <section class="card flush"><table class="table">
      <thead><tr><th>Name</th><th>Parent</th><th class="num">Products</th></tr></thead>
      <tbody>${categories.map((c) => `<tr data-buddy-id="category-row:${esc(c.id)}"><td>${esc(c.name)}</td><td>${c.parent ? esc(store.categoryName(c.parent)) : '<span class="muted">—</span>'}</td><td class="num">${products.filter((p) => p.category === c.id).length}</td></tr>`).join('')}</tbody>
    </table></section>`;
  main.querySelector('[data-buddy-id="new-category-btn"]').addEventListener('click', () => openModal('New category', `
    <div class="form">
      <label>Name<input data-buddy-id="category-name-input" placeholder="e.g. Climbing"></label>
      <label>Parent category<select data-buddy-id="category-parent-select">${categoryOptions('', 'None (top level)')}</select></label>
    </div>
    <footer><button class="btn" data-close>Cancel</button><button class="btn primary" data-buddy-id="category-save-btn">Create category</button></footer>`,
  (m, close) => m.querySelector('[data-buddy-id="category-save-btn"]').addEventListener('click', () => {
    const name = m.querySelector('[data-buddy-id="category-name-input"]').value.trim();
    if (!name) return toast('Name the category first', 'warn');
    const id = slugify(name);
    if (store.state.categories.some((c) => c.id === id)) return toast(`${name} already exists`, 'warn');
    store.state.categories.push({ id, name, parent: m.querySelector('[data-buddy-id="category-parent-select"]').value });
    store.save();
    close();
    categoriesView();
    toast(`Created ${name}`);
  })));
}

// ---------- settings ----------

function settingsView() {
  const { settings, team } = store.state;
  main.innerHTML = `
    <header class="page-head"><div><h1>Settings</h1><p class="muted">Store details and who can edit the catalog.</p></div></header>
    <section class="card form">
      <h2>Store</h2>
      <label>Store name<input data-buddy-id="settings-store-name" value="${esc(settings.storeName)}"></label>
      <div class="grid2">
        <label>Currency<select data-buddy-id="settings-currency">${options(CURRENCIES, settings.currency)}</select></label>
        <label>Low-stock alert at<input data-buddy-id="settings-low-stock" inputmode="numeric" value="${esc(settings.lowStock)}"></label>
      </div>
      <div><button class="btn primary" data-buddy-id="settings-save-btn">Save settings</button></div>
    </section>
    <section class="card form">
      <h2>Team</h2>
      <ul class="plain team">${team.map((m) => `<li><span>${esc(m.email)}</span><span class="pill">${esc(m.role)}</span></li>`).join('')}</ul>
      <div class="invite">
        <input type="email" placeholder="teammate@company.com" aria-label="Invite email" data-buddy-id="invite-email-input">
        <select aria-label="Role" data-buddy-id="invite-role-select">${options(ROLES.map((r) => [r, r]), 'Editor')}</select>
        <button class="btn" data-buddy-id="invite-send-btn">Send invite</button>
      </div>
    </section>`;
  const q = (id) => main.querySelector(`[data-buddy-id="${id}"]`);
  q('settings-save-btn').addEventListener('click', () => {
    const lowStock = parseInt(q('settings-low-stock').value, 10);
    if (!(lowStock >= 0)) return toast('Low-stock alert must be a number', 'warn');
    Object.assign(settings, { storeName: q('settings-store-name').value.trim() || settings.storeName, currency: q('settings-currency').value, lowStock });
    store.save();
    document.getElementById('store-name').textContent = settings.storeName;
    toast('Settings saved');
  });
  q('invite-send-btn').addEventListener('click', () => {
    const email = q('invite-email-input').value.trim();
    if (!/^\S+@\S+\.\S+$/.test(email)) return toast('Enter a valid email address', 'warn');
    if (team.some((m) => m.email.toLowerCase() === email.toLowerCase())) return toast(`${email} is already on the team`, 'warn');
    team.push({ email, role: q('invite-role-select').value });
    store.save();
    settingsView();
    toast(`Invite sent to ${email}`);
  });
}

render();
