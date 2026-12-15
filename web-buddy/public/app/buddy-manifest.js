// What the buddy knows about Stockroom: every control it may point at or drive.
// Ids with {braces} are patterns filled from live data (e.g. product-edit:TR-100).
// `reveal` names a control that must be clicked first to make this one visible
// (the runner inserts that click if a plan forgets it).

export const manifest = {
  app: 'Stockroom, a product information manager (PIM) for an outdoor-gear store',
  navigation: 'Hash routes. The left sidebar is on every page. Saving a product returns to the Products list.',
  routes: [
    { route: '#/dashboard', name: 'Dashboard', reach: 'nav-dashboard' },
    { route: '#/products', name: 'Products list', reach: 'nav-products' },
    { route: '#/products/new', name: 'New product editor', reach: 'new-product-btn (on Products list)' },
    { route: '#/products/{sku}', name: 'Product editor', reach: 'product-edit:{sku} (on Products list)' },
    { route: '#/categories', name: 'Categories', reach: 'nav-categories' },
    { route: '#/settings', name: 'Settings (store + team)', reach: 'nav-settings' },
  ],
  elements: [
    { id: 'nav-dashboard', on: 'every page', kind: 'link', label: 'Dashboard', desc: 'Sidebar link to the dashboard' },
    { id: 'nav-products', on: 'every page', kind: 'link', label: 'Products', desc: 'Sidebar link to the Products list' },
    { id: 'nav-categories', on: 'every page', kind: 'link', label: 'Categories', desc: 'Sidebar link to Categories' },
    { id: 'nav-settings', on: 'every page', kind: 'link', label: 'Settings', desc: 'Sidebar link to Settings' },

    { id: 'new-product-btn', on: '#/products', kind: 'button', label: '+ New product', desc: 'Opens an empty product editor' },
    { id: 'export-btn', on: '#/products', kind: 'button', label: 'Export', desc: 'Opens the export dialog' },
    { id: 'products-search', on: '#/products', kind: 'input', label: 'Search', desc: 'Filters the list by name or SKU as you type' },
    { id: 'products-filter-status', on: '#/products', kind: 'select', label: 'Status filter', desc: 'Filter list by status', options: ['', 'active', 'draft', 'archived'] },
    { id: 'product-select-all', on: '#/products', kind: 'checkbox', label: 'Select all', desc: 'Selects every product currently listed' },
    { id: 'product-select:{sku}', on: '#/products', kind: 'checkbox', label: 'Row checkbox', desc: 'Selects one product for a bulk action' },
    { id: 'product-edit:{sku}', on: '#/products', kind: 'link', label: 'Product name', desc: "Product's name in the list; opens its editor" },
    { id: 'bulk-action-select', on: '#/products', kind: 'select', label: 'Bulk action', desc: 'Action for selected products', options: ['active', 'draft', 'archived'] },
    { id: 'bulk-apply-btn', on: '#/products', kind: 'button', label: 'Apply', desc: 'Applies the bulk action to selected products' },

    { id: 'export-format-select', on: 'Export dialog', kind: 'select', label: 'Format', desc: 'Export file format', options: ['csv', 'json'] },
    { id: 'export-include-archived', on: 'Export dialog', kind: 'checkbox', label: 'Include archived products', desc: 'Unchecked by default' },
    { id: 'export-download-btn', on: 'Export dialog', kind: 'button', label: 'Download', desc: 'Downloads the file' },

    { id: 'back-to-products', on: 'product editor', kind: 'link', label: 'Products', desc: 'Breadcrumb back to the list' },
    { id: 'tab-general', on: 'product editor', kind: 'tab', label: 'General', desc: 'Name, SKU, category, status, description. Open by default.' },
    { id: 'tab-pricing', on: 'product editor', kind: 'tab', label: 'Pricing & inventory', desc: 'Price, compare-at price, stock' },
    { id: 'tab-seo', on: 'product editor', kind: 'tab', label: 'SEO', desc: 'SEO title and URL handle' },
    { id: 'field-name', on: 'product editor', kind: 'input', label: 'Product name', reveal: 'tab-general' },
    { id: 'field-sku', on: 'product editor', kind: 'input', label: 'SKU', desc: 'Required, unique, uppercase like AB-123. Read-only for existing products.', reveal: 'tab-general' },
    { id: 'field-category', on: 'product editor', kind: 'select', label: 'Category', desc: 'Value is a category id', reveal: 'tab-general' },
    { id: 'field-status', on: 'product editor', kind: 'select', label: 'Status', options: ['active', 'draft', 'archived'], desc: 'active = published/live', reveal: 'tab-general' },
    { id: 'field-description', on: 'product editor', kind: 'textarea', label: 'Description', reveal: 'tab-general' },
    { id: 'field-price', on: 'product editor', kind: 'input', label: 'Price', desc: 'Plain number, no currency sign', reveal: 'tab-pricing' },
    { id: 'field-compare-at', on: 'product editor', kind: 'input', label: 'Compare-at price', desc: 'Original price shown struck through for a sale', reveal: 'tab-pricing' },
    { id: 'field-stock', on: 'product editor', kind: 'input', label: 'Stock on hand', desc: 'Whole number of units', reveal: 'tab-pricing' },
    { id: 'field-seo-title', on: 'product editor', kind: 'input', label: 'SEO title', reveal: 'tab-seo' },
    { id: 'field-slug', on: 'product editor', kind: 'input', label: 'URL handle', reveal: 'tab-seo' },
    { id: 'save-product-btn', on: 'product editor', kind: 'button', label: 'Save product', desc: 'Saves every tab, then returns to the Products list' },
    { id: 'delete-product-btn', on: 'product editor (existing products only)', kind: 'button', label: 'Delete', desc: 'Opens a confirm dialog', destructive: true },
    { id: 'confirm-delete-btn', on: 'Delete dialog', kind: 'button', label: 'Delete product', destructive: true },

    { id: 'new-category-btn', on: '#/categories', kind: 'button', label: '+ New category', desc: 'Opens the new-category dialog' },
    { id: 'category-name-input', on: 'New category dialog', kind: 'input', label: 'Name' },
    { id: 'category-parent-select', on: 'New category dialog', kind: 'select', label: 'Parent category', desc: 'Value is a category id; empty for top level' },
    { id: 'category-save-btn', on: 'New category dialog', kind: 'button', label: 'Create category' },

    { id: 'settings-store-name', on: '#/settings', kind: 'input', label: 'Store name' },
    { id: 'settings-currency', on: '#/settings', kind: 'select', label: 'Currency', options: ['USD', 'EUR', 'GBP', 'CAD', 'AUD', 'JPY'] },
    { id: 'settings-low-stock', on: '#/settings', kind: 'input', label: 'Low-stock alert at', desc: 'Units at or below this count as low stock' },
    { id: 'settings-save-btn', on: '#/settings', kind: 'button', label: 'Save settings', desc: 'Required after changing store name, currency or low-stock' },
    { id: 'invite-email-input', on: '#/settings', kind: 'input', label: 'Invite email' },
    { id: 'invite-role-select', on: '#/settings', kind: 'select', label: 'Role', options: ['Admin', 'Editor', 'Viewer'] },
    { id: 'invite-send-btn', on: '#/settings', kind: 'button', label: 'Send invite', desc: 'Sends an email invite immediately', destructive: true },
  ],
};
