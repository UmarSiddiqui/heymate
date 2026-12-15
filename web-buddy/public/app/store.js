// Tiny persisted store for the demo PIM. Everything lives in localStorage so
// changes the buddy makes survive a reload; "Reset demo data" restores the seed.

const KEY = 'stockroom-pim-v1';

export function seed() {
  return {
    products: [
      { sku: 'TR-100', name: 'Trail Runner Shoe', category: 'footwear', price: 119, compareAt: 139, stock: 42, status: 'active', description: 'Lightweight trail shoe with a grippy lug sole.', seoTitle: 'Trail Runner Shoe | Northwind', slug: 'trail-runner-shoe' },
      { sku: 'HB-210', name: 'Hiking Boot', category: 'footwear', price: 159, compareAt: 0, stock: 18, status: 'active', description: 'Waterproof leather boot for long days on the trail.', seoTitle: '', slug: 'hiking-boot' },
      { sku: 'CS-050', name: 'Camp Sandal', category: 'footwear', price: 49, compareAt: 0, stock: 6, status: 'active', description: 'Packable sandal for camp and river crossings.', seoTitle: '', slug: 'camp-sandal' },
      { sku: 'RJ-300', name: 'Rain Jacket', category: 'outerwear', price: 129, compareAt: 0, stock: 25, status: 'active', description: '3-layer shell that keeps the weather out.', seoTitle: '', slug: 'rain-jacket' },
      { sku: 'DJ-310', name: 'Down Jacket', category: 'outerwear', price: 219, compareAt: 0, stock: 4, status: 'draft', description: '800-fill down for cold, dry days.', seoTitle: '', slug: 'down-jacket' },
      { sku: 'MT-120', name: 'Merino Tee', category: 'apparel', price: 45, compareAt: 0, stock: 80, status: 'active', description: 'Soft merino wool tee that resists odor.', seoTitle: '', slug: 'merino-tee' },
      { sku: 'FL-130', name: 'Fleece Pullover', category: 'apparel', price: 79, compareAt: 0, stock: 33, status: 'active', description: 'Warm midlayer with a half zip.', seoTitle: '', slug: 'fleece-pullover' },
      { sku: 'WS-140', name: 'Wool Socks 3-Pack', category: 'accessories', price: 24, compareAt: 0, stock: 120, status: 'active', description: 'Cushioned hiking socks.', seoTitle: '', slug: 'wool-socks-3-pack' },
      { sku: 'DP-400', name: 'Daypack 24L', category: 'accessories', price: 89, compareAt: 0, stock: 14, status: 'active', description: 'Everyday pack with a hydration sleeve.', seoTitle: '', slug: 'daypack-24l' },
      { sku: 'TN-500', name: 'Two-Person Tent', category: 'camping', price: 299, compareAt: 349, stock: 7, status: 'active', description: 'Freestanding 3-season tent.', seoTitle: '', slug: 'two-person-tent' },
      { sku: 'SB-510', name: 'Sleeping Bag 0C', category: 'camping', price: 189, compareAt: 0, stock: 0, status: 'draft', description: 'Synthetic bag rated to 0C.', seoTitle: '', slug: 'sleeping-bag-0c' },
      { sku: 'HL-520', name: 'Headlamp 400', category: 'camping', price: 39, compareAt: 0, stock: 55, status: 'archived', description: '400-lumen rechargeable headlamp.', seoTitle: '', slug: 'headlamp-400' },
    ],
    categories: [
      { id: 'footwear', name: 'Footwear', parent: '' },
      { id: 'apparel', name: 'Apparel', parent: '' },
      { id: 'outerwear', name: 'Outerwear', parent: 'apparel' },
      { id: 'accessories', name: 'Accessories', parent: '' },
      { id: 'camping', name: 'Camping', parent: '' },
    ],
    settings: { storeName: 'Northwind Outfitters', currency: 'USD', lowStock: 10 },
    team: [
      { email: 'sam@example.com', role: 'Admin' },
      { email: 'priya@example.com', role: 'Editor' },
    ],
  };
}

function load() {
  try {
    const raw = localStorage.getItem(KEY);
    if (raw) return JSON.parse(raw);
  } catch { /* fall through to seed */ }
  return seed();
}

const listeners = new Set();

export const store = {
  state: load(),
  save() {
    localStorage.setItem(KEY, JSON.stringify(this.state));
    listeners.forEach((fn) => fn(this.state));
  },
  reset() {
    this.state = seed();
    this.save();
  },
  subscribe(fn) {
    listeners.add(fn);
    return () => listeners.delete(fn);
  },
  product(sku) {
    return this.state.products.find((p) => p.sku === sku);
  },
  categoryName(id) {
    return this.state.categories.find((c) => c.id === id)?.name ?? '—';
  },
};

export function slugify(s) {
  return String(s).toLowerCase().normalize('NFKD').replace(/[^\w\s-]/g, '').trim().replace(/[\s_]+/g, '-').replace(/-+/g, '-');
}
