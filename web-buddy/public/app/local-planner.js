// Offline planner for Stockroom. Used when the server has no Claude credentials
// (or the call fails), so the demo always works. It's a set of hand-written
// recipes keyed on intent words; Claude handles the long tail.

const click = (target, say, extra = {}) => ({ action: 'click', target, value: '', ask: '', say, confirm: false, ...extra });
const type = (target, value, say, ask = '') => ({ action: 'type', target, value: value ?? '', ask: value ? '' : ask, say, confirm: false });
const select = (target, value, say, ask = '') => ({ action: 'select', target, value: value ?? '', ask: value ? '' : ask, say, confirm: false });

const STOP = new Set(['the', 'and', 'for', 'with', 'set', 'new', 'pack', 'to', 'of']);
const CURRENCY_WORDS = { usd: 'USD', dollar: 'USD', dollars: 'USD', eur: 'EUR', euro: 'EUR', euros: 'EUR', gbp: 'GBP', pound: 'GBP', pounds: 'GBP', sterling: 'GBP', cad: 'CAD', canadian: 'CAD', aud: 'AUD', australian: 'AUD', jpy: 'JPY', yen: 'JPY' };

const words = (s) => s.toLowerCase().replace(/[^\w\s@.-]/g, ' ').split(/\s+/).filter(Boolean);
const stem = (w) => w.replace(/(es|s)$/, '');

export function findProduct(q, products) {
  const qWords = new Set(words(q).map(stem));
  let best = null; let bestScore = 0; let tie = false;
  for (const p of products) {
    if (q.toLowerCase().includes(p.sku.toLowerCase())) return p;
    const nameWords = words(p.name).filter((w) => w.length > 2 && !STOP.has(w)).map(stem);
    const hits = nameWords.filter((w) => qWords.has(w)).length;
    if (!hits) continue;
    const score = hits + hits / nameWords.length; // prefer fuller matches
    if (score > bestScore) { best = p; bestScore = score; tie = false; } else if (score === bestScore) tie = true;
  }
  return tie ? null : best;
}

function findCategory(text, categories) {
  const t = ` ${text.toLowerCase()} `;
  return categories.find((c) => t.includes(` ${c.name.toLowerCase()} `) || t.includes(` ${stem(c.name.toLowerCase())} `)) ?? null;
}

// A number the user wants to set, ignoring digits that belong to SKUs or names.
function extractNumber(q, strip = []) {
  let s = ` ${q} `;
  for (const x of strip) if (x) s = s.replace(new RegExp(x.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'ig'), ' ');
  const m = s.match(/[$€£¥]\s?(\d[\d,]*(?:\.\d{1,2})?)/) ||
    s.match(/\b(?:to|=|at|is|be|of)\s+(\d[\d,]*(?:\.\d{1,2})?)\b/i) ||
    s.match(/\b(\d[\d,]*(?:\.\d{1,2})?)\s?(?:dollars|bucks|usd|eur|euros|units|pcs|pieces)\b/i) ||
    s.match(/\b(\d[\d,]*(?:\.\d{1,2})?)\b/);
  return m ? m[1].replace(/,/g, '') : '';
}

// "called Foo", "named 'Foo'", or anything in quotes.
function extractName(q) {
  const m = q.match(/["“”']([^"“”']{2,60})["“”']/) || q.match(/\b(?:called|named|titled)\s+(.+?)(?=\s+(?:for|at|priced|with|in|under|inside|costing|that|which)\b|[,.!?]|$)/i);
  return m ? m[1].trim() : '';
}

const titleCase = (s) => s.replace(/\b\w/g, (c) => c.toUpperCase());

function makeSku(name, products) {
  const letters = (name.match(/\b[a-z]/gi) || ['X', 'X']).join('').toUpperCase().padEnd(2, 'X').slice(0, 2);
  for (let n = 600; n < 1000; n += 10) {
    const sku = `${letters}-${n}`;
    if (!products.some((p) => p.sku === sku)) return sku;
  }
  return `${letters}-${Date.now() % 1000}`;
}

export function localPlan(question, ctx) {
  const q = question.trim();
  const lq = q.toLowerCase();
  const { products, categories } = ctx.data;
  const route = ctx.route || '';
  const steps = [];

  const goTo = (nav, hash, label) => { if (!route.startsWith(hash)) steps.push(click(nav, `Open **${label}** in the sidebar`)); };
  const goProducts = () => { if (route !== '#/products') steps.push(click('nav-products', 'Open **Products** in the sidebar')); };
  const openProduct = (p) => {
    if (route === `#/products/${p.sku}`) return;
    goProducts();
    steps.push(click(`product-edit:${p.sku}`, `Click **${p.name}** to open it`));
  };
  const save = () => steps.push(click('save-product-btn', 'Click **Save product**'));
  const plan = (summary) => ({ understood: true, summary, clarification: '', steps });
  const unclear = (clarification) => ({ understood: false, summary: '', clarification, steps: [] });

  const product = findProduct(q, products);
  const num = extractNumber(q, product ? [product.sku, product.name] : []);
  const needProduct = (what) => unclear(`Which product should I ${what}? Try naming it, like "the Rain Jacket".`);

  // --- team invite ---
  if (/\binvite\b|add .*\b(teammate|team ?member|user|colleague|coworker|co-worker)\b/.test(lq)) {
    const email = (q.match(/[\w.+-]+@[\w-]+\.[\w.]+/) || [''])[0];
    const role = ['Admin', 'Editor', 'Viewer'].find((r) => lq.includes(r.toLowerCase())) || '';
    goTo('nav-settings', '#/settings', 'Settings');
    steps.push(type('invite-email-input', email, 'Type their email in **Invite email**', 'What email address should I invite?'));
    steps.push(select('invite-role-select', role || 'Editor', role ? `Choose **${role}** as their role` : 'Pick a **Role** (Editor can change products)'));
    steps.push(click('invite-send-btn', 'Click **Send invite**', { confirm: true }));
    return plan(email ? `Invite ${email} to the team${role ? ` as ${role}` : ''}.` : 'Invite a teammate from Settings.');
  }

  // --- settings: currency ---
  if (/\bcurrenc/.test(lq)) {
    const code = words(q).map((w) => CURRENCY_WORDS[w] || (/^(usd|eur|gbp|cad|aud|jpy)$/.test(w) ? w.toUpperCase() : '')).find(Boolean) || '';
    goTo('nav-settings', '#/settings', 'Settings');
    steps.push(select('settings-currency', code, code ? `Choose **${code}** under **Currency**` : 'Pick your currency under **Currency**', 'Which currency should the store use?'));
    steps.push(click('settings-save-btn', 'Click **Save settings**'));
    return plan(code ? `Switch the store currency to ${code}.` : 'Change the store currency.');
  }

  // --- settings: low-stock threshold ---
  if (/low[- ]?stock|stock (alert|warning|threshold)|reorder (point|level)/.test(lq) && !product) {
    goTo('nav-settings', '#/settings', 'Settings');
    steps.push(type('settings-low-stock', num, num ? `Set **Low-stock alert at** to **${num}**` : 'Enter a number in **Low-stock alert at**', 'At how many units should a product count as low stock?'));
    steps.push(click('settings-save-btn', 'Click **Save settings**'));
    return plan(num ? `Flag products as low stock at ${num} units or fewer.` : 'Change the low-stock alert level.');
  }

  // --- settings: store name ---
  if (/store name|rename (the |my |our )?(store|shop)|name of (the |my |our )?(store|shop)/.test(lq)) {
    const name = extractName(q) || (q.match(/\bto\s+(.+?)[.!?]?$/i)?.[1] ?? '');
    goTo('nav-settings', '#/settings', 'Settings');
    steps.push(type('settings-store-name', name, name ? `Change **Store name** to **${name}**` : 'Type the new **Store name**', 'What should the store be called?'));
    steps.push(click('settings-save-btn', 'Click **Save settings**'));
    return plan(name ? `Rename the store to ${name}.` : 'Rename the store.');
  }

  // --- export ---
  if (/\bexport|download|csv|spreadsheet|excel|json file|back ?up\b/.test(lq)) {
    const fmt = /\bjson\b/.test(lq) ? 'json' : 'csv';
    goProducts();
    steps.push(click('export-btn', 'Click **Export** at the top right'));
    steps.push(select('export-format-select', fmt, `Choose **${fmt.toUpperCase()}** as the format`));
    if (/archiv|everything|all products|every product/.test(lq)) steps.push(click('export-include-archived', 'Tick **Include archived products**'));
    steps.push(click('export-download-btn', 'Click **Download**'));
    return plan(`Export your products as a ${fmt.toUpperCase()} file.`);
  }

  // --- new category ---
  if (/categor/.test(lq) && /\b(add|create|new|make|set up)\b/.test(lq) && !/\bproduct\b/.test(lq.replace(/categor\w*/g, ''))) {
    let name = extractName(q);
    if (!name) name = titleCase(q.match(/(?:categor(?:y|ies))\s+(?:for\s+)?([a-z][\w &-]{1,30}?)(?=\s+(?:under|inside|in|within)\b|[,.!?]|$)/i)?.[1] ?? '');
    if (/^(for|called|named)$/i.test(name)) name = '';
    const parentMatch = q.match(/\b(?:under|inside|within|in)\s+(?:the\s+)?([\w &-]+?)(?:\s+categor\w*)?[.!?]?$/i);
    const parent = parentMatch ? findCategory(parentMatch[1], categories) : null;
    goTo('nav-categories', '#/categories', 'Categories');
    steps.push(click('new-category-btn', 'Click **+ New category**'));
    steps.push(type('category-name-input', name, name ? `Type **${name}** as the name` : 'Type a **Name** for the category', 'What should the new category be called?'));
    if (parent) steps.push(select('category-parent-select', parent.id, `Choose **${parent.name}** as the parent`));
    steps.push(click('category-save-btn', 'Click **Create category**'));
    return plan(name ? `Create a "${name}" category${parent ? ` under ${parent.name}` : ''}.` : 'Create a new category.');
  }

  // --- bulk status: "archive all draft products" ---
  const bulk = lq.match(/\b(archive|publish|activate|unpublish|draft)\b.*\ball\b.*\b(draft|active|archived|live|published)\b/) ||
    lq.match(/\ball\b.*\b(draft|active|archived)\b.*\b(to|as)\s+(active|draft|archived)\b/);
  if (bulk) {
    const toStatus = (w) => ({ archive: 'archived', archived: 'archived', publish: 'active', activate: 'active', active: 'active', live: 'active', published: 'active', unpublish: 'draft', draft: 'draft' }[w]);
    const [from, to] = bulk.length === 4 && bulk[3] ? [toStatus(bulk[1]), toStatus(bulk[3])] : [toStatus(bulk[2]), toStatus(bulk[1])];
    const matching = products.filter((p) => p.status === from);
    if (!matching.length) return unclear(`There are no ${from} products right now, so there's nothing to change.`);
    goProducts();
    steps.push(select('products-filter-status', from, `Filter the list to **${from}** products`));
    steps.push(click('product-select-all', 'Tick the **select all** box in the table header'));
    steps.push(select('bulk-action-select', to, `Choose **${{ active: 'Set active', draft: 'Set draft', archived: 'Archive' }[to]}** under **Bulk action**`));
    steps.push(click('bulk-apply-btn', 'Click **Apply**'));
    return plan(`Change all ${matching.length} ${from} products to ${to}.`);
  }

  // --- new product ---
  if (/\b(add|create|new|list|make)\b.*\b(product|item|listing|sku)\b|\badd .* to (the |my |our )?catalog/.test(lq)) {
    let name = extractName(q);
    if (!name) {
      const m = q.match(/\b(?:add|create|list|make)\s+(?:a\s+|an\s+|the\s+)?(?:new\s+)?(?:product\s+)?(?:for\s+)?(.+?)(?=\s+(?:product|item)\b|\s+(?:for|at|priced|costing|in|under|to)\b|[,.!?]|$)/i);
      if (m && !/^(new|a|an|product|item|listing)$/i.test(m[1].trim())) name = titleCase(m[1].trim());
    }
    const cat = findCategory(q.replace(new RegExp(name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'i'), ' '), categories) || (name ? findCategory(name, categories) : null);
    const price = extractNumber(q, [name]);
    goProducts();
    steps.push(click('new-product-btn', 'Click **+ New product**'));
    steps.push(type('field-name', name, name ? `Type **${name}** as the product name` : 'Type the **Product name**', 'What should the product be called?'));
    const sku = name ? makeSku(name, products) : '';
    steps.push(type('field-sku', sku, sku ? `Give it a SKU, like **${sku}**` : 'Give it a unique **SKU**, like AB-123', 'What SKU should it have? (e.g. AB-123)'));
    steps.push(select('field-category', cat?.id ?? '', cat ? `Choose **${cat.name}** as the category` : 'Pick a **Category**', 'Which category does it belong in?'));
    steps.push(click('tab-pricing', 'Open the **Pricing & inventory** tab'));
    steps.push(type('field-price', price, price ? `Type **${price}** as the price` : 'Enter the **Price**', 'What should it cost?'));
    save();
    return plan(name ? `Add "${name}"${price ? ` at ${price}` : ''} as a new draft product${cat ? ` in ${cat.name}` : ''}.` : 'Add a new product.');
  }

  // --- delete product ---
  if (/\b(delete|remove|get rid of|trash)\b/.test(lq)) {
    if (!product) return needProduct('delete');
    openProduct(product);
    steps.push(click('delete-product-btn', 'Click **Delete** at the top right', { confirm: true }));
    steps.push(click('confirm-delete-btn', 'Click **Delete product** to confirm', { confirm: true }));
    return plan(`Delete ${product.name} (${product.sku}).`);
  }

  // --- single product status ---
  const statusWord = lq.match(/\b(publish|unpublish|activate|deactivate|archive|unarchive|restore)\b|\b(?:make|set|mark|put)\b.*\b(live|active|draft|archived|published|hidden)\b/);
  if (statusWord && product) {
    const w = statusWord[1] || statusWord[2];
    const status = { publish: 'active', activate: 'active', unarchive: 'active', restore: 'active', live: 'active', active: 'active', published: 'active', unpublish: 'draft', deactivate: 'draft', draft: 'draft', hidden: 'draft', archive: 'archived', archived: 'archived' }[w];
    openProduct(product);
    steps.push(select('field-status', status, `Set **Status** to **${status}**`));
    save();
    return plan(`Set ${product.name} to ${status}.`);
  }

  // --- move product to a category ---
  if (product && /\b(move|categor|put .* in)\b/.test(lq)) {
    const cat = findCategory(q.replace(new RegExp(product.name, 'i'), ' '), categories);
    openProduct(product);
    steps.push(select('field-category', cat?.id ?? '', cat ? `Choose **${cat.name}** under **Category**` : 'Pick the new **Category**', 'Which category should it move to?'));
    save();
    return plan(cat ? `Move ${product.name} to ${cat.name}.` : `Change the category of ${product.name}.`);
  }

  // --- sale / compare-at price ---
  if (/\b(sale|compare[- ]at|was price|strike ?through|discount)\b/.test(lq)) {
    if (!product) return needProduct('put on sale');
    const pct = lq.match(/(\d{1,2})\s?%/);
    const salePrice = pct ? (product.price * (1 - Number(pct[1]) / 100)).toFixed(2).replace(/\.00$/, '') : num;
    openProduct(product);
    steps.push(click('tab-pricing', 'Open the **Pricing & inventory** tab'));
    steps.push(type('field-compare-at', String(product.compareAt || product.price), `Put the original price **${product.compareAt || product.price}** in **Compare-at price**`));
    steps.push(type('field-price', salePrice, salePrice ? `Set **Price** to the sale price, **${salePrice}**` : 'Enter the sale **Price**', 'What should the sale price be?'));
    save();
    return plan(salePrice ? `Put ${product.name} on sale at ${salePrice} (was ${product.compareAt || product.price}).` : `Put ${product.name} on sale.`);
  }

  // --- price ---
  if (/\b(price|cost|costs|charge|cheaper|pricier|\$)/.test(lq) || /[$€£]\d/.test(q)) {
    if (!product) return needProduct('reprice');
    openProduct(product);
    steps.push(click('tab-pricing', 'Open the **Pricing & inventory** tab'));
    steps.push(type('field-price', num, num ? `Change **Price** to **${num}**` : 'Enter the new **Price**', `What should ${product.name} cost?`));
    save();
    return plan(num ? `Change the price of ${product.name} to ${num}.` : `Change the price of ${product.name}.`);
  }

  // --- stock ---
  if (/\b(stock|inventory|quantity|qty|units|on hand|restock)\b/.test(lq)) {
    if (!product) return needProduct('update stock for');
    let qty = num;
    const adding = /\b(add|adding|restock|restocked|receive|received|got|another|more)\b/.test(lq) && !/\bto\s+\d/.test(lq);
    if (adding && num) qty = String(product.stock + Number(num));
    openProduct(product);
    steps.push(click('tab-pricing', 'Open the **Pricing & inventory** tab'));
    steps.push(type('field-stock', qty, qty ? `Set **Stock on hand** to **${qty}**` : 'Enter the new **Stock on hand**', `How many units of ${product.name} are on hand?`));
    save();
    return plan(qty ? `Set ${product.name} stock to ${qty} units${adding && num ? ` (${product.stock} + ${num})` : ''}.` : `Update stock for ${product.name}.`);
  }

  // --- SEO ---
  if (/\bseo\b|meta title|search title|url handle|\bslug\b|\burl\b/.test(lq)) {
    if (!product) return needProduct('update the SEO for');
    const isSlug = /handle|slug|\burl\b/.test(lq);
    const value = extractName(q) || (q.match(/\bto\s+(.+?)[.!?]?$/i)?.[1] ?? '');
    openProduct(product);
    steps.push(click('tab-seo', 'Open the **SEO** tab'));
    steps.push(type(isSlug ? 'field-slug' : 'field-seo-title', value, value ? `Type **${value}**` : `Fill in **${isSlug ? 'URL handle' : 'SEO title'}**`, isSlug ? 'What URL handle should it use?' : 'What should the SEO title say?'));
    save();
    return plan(`Update the ${isSlug ? 'URL handle' : 'SEO title'} for ${product.name}.`);
  }

  // --- rename / description ---
  if (product && /\brename\b|\bchange (the )?name\b/.test(lq)) {
    const name = extractName(q) || (q.match(/\bto\s+(.+?)[.!?]?$/i)?.[1] ?? '');
    openProduct(product);
    steps.push(type('field-name', name, name ? `Change **Product name** to **${name}**` : 'Type the new **Product name**', 'What should the new name be?'));
    save();
    return plan(name ? `Rename ${product.name} to ${name}.` : `Rename ${product.name}.`);
  }
  if (product && /\bdescription\b/.test(lq)) {
    const text = extractName(q) || (q.match(/\bto\s+(.+?)$/i)?.[1] ?? '');
    openProduct(product);
    steps.push(type('field-description', text, text ? 'Replace the **Description**' : 'Write a new **Description**', 'What should the description say?'));
    save();
    return plan(`Update the description of ${product.name}.`);
  }

  // --- find / open ---
  if (/\b(find|search|look ?up|where|show|open|see|edit)\b/.test(lq)) {
    if (product) {
      openProduct(product);
      steps.push({ action: 'say', target: '', value: '', ask: '', say: `Here's **${product.name}**. Edit anything, then click **Save product**.`, confirm: false });
      return plan(`Open ${product.name}.`);
    }
    const term = extractName(q) || (q.match(/\b(?:find|search(?: for)?|look ?up|show me)\s+(?:the\s+|all\s+|my\s+)?(.+?)[.!?]?$/i)?.[1] ?? '').replace(/\bproducts?\b/i, '').trim();
    goProducts();
    steps.push(type('products-search', term, term ? `Type **${term}** in the search box` : 'Type in the **Search** box', 'What should I search for?'));
    return plan(term ? `Search products for "${term}".` : 'Search your products.');
  }

  return unclear("I'm not sure how to do that here yet. Try something like \"change the price of the Rain Jacket to $119\" or \"add a category called Climbing\".");
}
