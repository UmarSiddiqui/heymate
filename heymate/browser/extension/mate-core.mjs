// HeyMate's browser engine. It works in Chrome tabs through the debugger only: pages are read from Chrome's
// accessibility tree, input is sent as real mouse and key events, and a few fixed engine-written helpers run in an
// isolated world (never the page's own world). Nothing here runs code supplied by the app or the model.
//
// The adapter (background.js) creates one BrowserBridge for the life of the service worker and calls execute() for
// every operation. Several mates ("owners") work in the same profile at once; each turn of a mate is a "task".

const HEYMATE_BLUE = "#3380FF";
const POINTER_TAG = "heymate-pointer";
const WORLD_NAME = "HeyMate";
const DOMAINS = ["Page", "DOM", "Runtime", "Accessibility", "Network"];

export const DEFAULT_LIMITS = Object.freeze({
  op: 19000, // single operation (the app gives up after 25 s)
  batch: 21000, // a batch, e.g. type + Enter
  download: 45000, // explicit download (the app waits 65 s)
  settle: 8000, // load cap while settling after an action
  quiet: 300, // DOM quiet time that counts as settled
  margin: 1500, // time kept back for the settled read
  stepReserve: 600, // a batch step needs at least this much time left
  poll: 100,
  waitDefault: 10000, waitMin: 250, waitMax: 20000,
  glide: 220, // pointer glide before click/fill
  grace: 800, // trusted events this soon after engine input are the engine's own
  scrollQuiet: 150, scrollStill: 600, scrollMax: 2500,
  inputRecent: 2000, // page downloads count as the task's only this soon after its input
  pairWait: 1500, // how long filenameFor waits for the other half of a download
  cleanupWait: 1000, // how long a claim waits for a pending detach
  pointerCleanup: 400,
  nodes: 1000, name: 300, frames: 8, secrets: 40,
  extractText: 20000, links: 150, linkText: 120, linkURL: 1000,
  tables: 5, rows: 60, cells: 12, cell: 150, tableChars: 40000,
});

const INTERACTIVE = new Set(["button", "link", "textbox", "searchbox", "combobox", "checkbox", "radio", "switch",
  "slider", "spinbutton", "menuitem", "menuitemcheckbox", "menuitemradio", "tab", "option", "listbox", "treeitem"]);
const TEXT_ENTRY = new Set(["textbox", "searchbox", "combobox", "spinbutton"]);
const UNLISTED = new Set(["InlineTextBox", "RootWebArea", "WebArea"]);
const SAFE_DANGER = new Set(["safe", "accepted", "allowlistedByPolicy", "deepScannedSafe"]);
const READ_ONLY_METHODS = new Set(["GET", "HEAD", "OPTIONS"]);
const COMMAND_METHODS = new Set(["Page.getLayoutMetrics", "Page.captureScreenshot"]);
const KEEP_REASONS = new Set(["result", "waiting"]);
const STEP_OPERATIONS = new Set(["click", "fill", "press", "scroll", "back", "wait_for", "upload", "dialog"]);

const TIMEOUT_MESSAGE = "The browser action timed out and its outcome is unknown; read the page before retrying.";
const NAVIGATED_MESSAGE = "The page navigated while HeyMate was working on it; read the page again.";

// Error kinds the engine tells apart. Only their messages reach the agent.
class StopError extends Error {} // the task was stopped
class TimeoutError extends Error {} // the operation's hard deadline passed
class SoftLimit extends Error {} // a soft budget ran out (settle cap, preview)
class DialogInterrupt extends Error {} // a page dialog opened while reading
class NavigatedError extends Error {}

const fatal = (error) => error instanceof StopError || error instanceof TimeoutError;
const stopMessage = (reason) => `Browser access was stopped for this turn (${reason}).`;
const collapse = (value) => String(value ?? "").replace(/\s+/g, " ").trim();
const clip = (value, max = 160) => { const text = collapse(value); return text.length > max ? `${text.slice(0, max - 1)}…` : text; };
const delay = (ms) => new Promise((resolve) => setTimeout(resolve, Math.max(0, ms)));
const goneTab = (error) => /no tab with|invalid tab id|tab .*not found/i.test(String(error?.message ?? error));
const lostContext = (message) => /cannot find context|context was destroyed|execution context|helpers missing|inspected target navigated|cannot find default execution context/i.test(String(message));
const notAttached = (error) => /not attached|no tab with|no target|detached/i.test(String(error?.message ?? error));

/** Accepts only absolute http(s) addresses without credentials; returns the normalised address. */
export function normalizeUrl(raw) {
  let url;
  try { url = new URL(String(raw ?? "").trim()); } catch { url = null; }
  if (!url || !["http:", "https:"].includes(url.protocol)) {
    throw new Error("Only full HTTP(S) addresses can be used, such as https://example.com/.");
  }
  if (url.username || url.password) throw new Error("Addresses with credentials (a user name or password) are not allowed.");
  return url.href;
}

const isWebUrl = (url) => { try { return ["http:", "https:"].includes(new URL(url).protocol); } catch { return false; } };

/** The owner's tab-group title: whitespace collapsed, "HeyMate" when empty, at most 32 characters. */
export function groupTitle(raw) {
  const chars = [...(collapse(raw) || "HeyMate")];
  return chars.length > 32 ? `${chars.slice(0, 31).join("")}…` : chars.join("");
}

/** Owner string folded to a lower-case ASCII folder name. */
export function ownerSlug(owner) {
  const slug = String(owner ?? "").normalize("NFKD").replace(/[̀-ͯ]/g, "").toLowerCase()
    .replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 64).replace(/-+$/g, "");
  return slug || "task";
}

/** Where an attributed download is filed, relative to the user's download folder. */
export function downloadPath(owner, name) {
  const base = String(name ?? "").split(/[\\/]/).pop().replace(/[\u0000-\u001f\u007f]/g, "_").trim().slice(0, 200);
  const safe = !base || base === "." || base === ".." ? "download" : base;
  return `HeyMate/${ownerSlug(owner)}/${safe}`;
}

const KEYS = {
  Enter: { key: "Enter", code: "Enter", keyCode: 13, text: "\r" },
  Tab: { key: "Tab", code: "Tab", keyCode: 9 },
  Escape: { key: "Escape", code: "Escape", keyCode: 27 },
  Esc: { key: "Escape", code: "Escape", keyCode: 27 },
  Space: { key: " ", code: "Space", keyCode: 32, text: " " },
  ArrowUp: { key: "ArrowUp", code: "ArrowUp", keyCode: 38 },
  ArrowDown: { key: "ArrowDown", code: "ArrowDown", keyCode: 40 },
  ArrowLeft: { key: "ArrowLeft", code: "ArrowLeft", keyCode: 37 },
  ArrowRight: { key: "ArrowRight", code: "ArrowRight", keyCode: 39 },
  Backspace: { key: "Backspace", code: "Backspace", keyCode: 8 },
  Delete: { key: "Delete", code: "Delete", keyCode: 46 },
  PageUp: { key: "PageUp", code: "PageUp", keyCode: 33 },
  PageDown: { key: "PageDown", code: "PageDown", keyCode: 34 },
  Home: { key: "Home", code: "Home", keyCode: 36 },
  End: { key: "End", code: "End", keyCode: 35 },
};
const MODIFIERS = { alt: 1, control: 2, ctrl: 2, meta: 4, command: 4, cmd: 4, shift: 8 };

/** Parses "Enter", "a", "Control+Shift+K" and the like into a key identity plus modifier bits. */
export function parseKey(spec) {
  if (typeof spec !== "string" || !spec) throw new Error("Press needs a key, such as Enter or Tab.");
  let name, mods;
  if (spec === "+") { name = "+"; mods = []; }
  else if (spec.endsWith("++")) { name = "+"; mods = spec.slice(0, -2).split("+"); }
  else { const parts = spec.split("+"); name = parts.pop(); mods = parts; }
  let modifiers = 0;
  for (const mod of mods) {
    const bit = MODIFIERS[mod.trim().toLowerCase()];
    if (!bit) throw new Error(`Unknown modifier "${clip(mod, 20)}"; use Alt, Control, Meta or Shift.`);
    modifiers |= bit;
  }
  const chars = [...name];
  let key = KEYS[name] ?? Object.entries(KEYS).find(([label]) => label.toLowerCase() === name.toLowerCase())?.[1];
  if (!key && chars.length === 1 && name >= " " && name !== "\u007f") {
    const upper = name.toUpperCase();
    key = { key: name, keyCode: /[a-z0-9]/i.test(name) ? upper.charCodeAt(0) : 0,
      code: /[a-z]/i.test(name) ? `Key${upper}` : /[0-9]/.test(name) ? `Digit${name}` : name === " " ? "Space" : "", text: name };
  }
  if (!key) throw new Error(`Unsupported key "${clip(spec, 30)}"; use Enter, Tab, Escape, arrows, Backspace, Delete, PageUp, PageDown, Home, End, Space or one character.`);
  const typing = (modifiers & ~8) === 0; // only Shift (or nothing) still produces text
  let text = typing ? key.text : undefined;
  if (text && modifiers & 8 && key.text !== "\r") text = text.toUpperCase();
  return { ...key, text, modifiers, label: spec };
}

/** Display lines for the non-actionable nodes of a snapshot (elements with refs are listed separately). */
export function snapshotLines(snapshot) {
  const lines = [];
  for (const node of Array.isArray(snapshot?.nodes) ? snapshot.nodes : []) {
    if (node?.ref) continue;
    const kind = node.role === "StaticText" ? "text" : node.role;
    lines.push(`${kind}: ${node.name ?? ""}${node.disabled ? " (disabled)" : ""}`);
  }
  return lines;
}

// ---------------------------------------------------------------------------------------------------------------
// Page helpers. This function is serialised and run once per document in the engine's isolated world. It keeps a
// record of trusted user input (for takeover), DOM quietness (for settling), scrolling, and draws the pointer.

function heymatePage(config) {
  const TAG = "heymate-pointer";
  if (globalThis.__heymate) { globalThis.__heymate.configure(config); return true; }
  const state = { events: [], scrolls: 0, lastScroll: -1e9, lastChange: performance.now(), color: "#3380FF",
    draw: true, pointer: null, x: null, y: null };
  const collapse = (value) => String(value || "").replace(/\s+/g, " ").trim();
  const ours = (node) => { for (let n = node; n; n = n.parentNode || n.host) if (n.nodeType === 1 && n.localName === TAG) return true; return false; };
  new MutationObserver((records) => {
    for (const record of records) {
      if (ours(record.target)) continue;
      if (record.type === "childList" && [...record.addedNodes, ...record.removedNodes].every(ours)) continue;
      state.lastChange = performance.now();
      return;
    }
  }).observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
  const note = (event) => {
    if (!event.isTrusted) return;
    state.events.push({ type: event.type, at: Date.now() });
    if (state.events.length > 40) state.events.shift();
  };
  for (const type of ["pointerdown", "mousedown", "keydown", "wheel", "touchstart"]) addEventListener(type, note, { capture: true, passive: true });
  addEventListener("scroll", () => { state.scrolls += 1; state.lastScroll = performance.now(); }, { capture: true, passive: true });

  const within = (outer, node) => { for (let n = node; n; n = n.parentNode || n.host) if (n === outer) return true; return false; };
  const deepest = (x, y) => {
    let hit = document.elementFromPoint(x, y);
    while (hit && hit.shadowRoot) { const inner = hit.shadowRoot.elementFromPoint(x, y); if (!inner || inner === hit) break; hit = inner; }
    return hit;
  };
  const describe = (el) => {
    const label = collapse(el.getAttribute("aria-label") || el.innerText || el.textContent).slice(0, 40);
    return label ? `${el.localName} “${label}”` : `a ${el.localName} element`;
  };
  const visible = (el) => { if (!el.getClientRects().length) return false; const s = getComputedStyle(el); return s.visibility !== "hidden" && s.display !== "none"; };
  const TEXT_INPUTS = new Set(["text", "search", "email", "url", "tel", "number", "password"]);

  function pointer() {
    let host = state.pointer && state.pointer.host;
    for (const node of document.querySelectorAll(TAG)) if (node !== host) node.remove();
    if (host && host.isConnected) return state.pointer;
    host = document.createElement(TAG);
    host.setAttribute("aria-hidden", "true");
    host.style.cssText = "all: initial !important; position: fixed !important; left: 0 !important; top: 0 !important; width: 0 !important; height: 0 !important; overflow: visible !important; pointer-events: none !important; z-index: 2147483647 !important; display: block !important;";
    const root = host.attachShadow({ mode: "closed" });
    const style = document.createElement("style");
    style.textContent = ".p{position:fixed;left:0;top:0;width:24px;height:24px;opacity:0;transition:transform 200ms ease-out;filter:drop-shadow(0 1px 2px rgba(0,0,0,.35))}" +
      ".r{position:absolute;left:-12px;top:-12px;width:24px;height:24px;border-radius:50%;border:2px solid currentColor;opacity:0}" +
      ".r.on{animation:ring 420ms ease-out}@keyframes ring{0%{opacity:.9;transform:scale(.4)}100%{opacity:0;transform:scale(1.7)}}";
    const p = document.createElement("div"); p.className = "p";
    const ring = document.createElement("div"); ring.className = "r";
    const svgNS = "http://www.w3.org/2000/svg";
    const svg = document.createElementNS(svgNS, "svg");
    svg.setAttribute("width", "24"); svg.setAttribute("height", "24"); svg.setAttribute("viewBox", "0 0 24 24");
    const path = document.createElementNS(svgNS, "path");
    path.setAttribute("d", "M3 2 L3 19 L8 14.5 L11.5 22 L14.5 20.6 L11 13.2 L18 13.2 Z");
    path.setAttribute("stroke", "#fff"); path.setAttribute("stroke-width", "1.5"); path.setAttribute("stroke-linejoin", "round");
    svg.append(path); p.append(ring, svg); root.append(style, p);
    (document.documentElement || document.body).append(host);
    state.pointer = { host, p, path, ring };
    paint();
    return state.pointer;
  }
  function paint() { if (!state.pointer) return; state.pointer.path.setAttribute("fill", state.color); state.pointer.ring.style.color = state.color; }

  const helpers = {
    configure(c) {
      state.color = /^#[0-9a-f]{6}$/i.test(c && c.color) ? c.color : "#3380FF";
      state.draw = !(c && c.draw === false);
      if (!state.draw) helpers.removePointer(); else if (c && c.main) { pointer(); paint(); }
      return true;
    },
    // Load state, DOM quiet time and trusted events since the last call (drained).
    status() { return { ready: document.readyState, quiet: performance.now() - state.lastChange, events: state.events.splice(0) }; },
    scrollState() { return { scrolls: state.scrolls, still: performance.now() - state.lastScroll }; },
    viewport() { return { width: innerWidth, height: innerHeight, scrolls: state.scrolls }; },
    // Scrolls the innermost scrollable box under the viewport centre, or the page itself.
    scrollPage(dy) {
      const root = document.scrollingElement || document.documentElement;
      let el = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
      while (el && el !== document.body && el !== document.documentElement) {
        if (/(auto|scroll|overlay)/.test(getComputedStyle(el).overflowY) && el.scrollHeight > el.clientHeight + 1) break;
        el = el.parentElement;
      }
      const box = el && el !== document.body && el !== document.documentElement ? el : root;
      const before = box.scrollTop;
      box.scrollBy({ top: Number(dy) || 0, behavior: "instant" });
      return { moved: box.scrollTop !== before };
    },
    // Checks a target element (`this`) and scrolls it to the middle of the viewport.
    inspect(mode) {
      const el = this;
      if (!el || el.nodeType !== 1 || !el.isConnected) return { ok: false, reason: "detached" };
      if (el.localName === "input" && el.type === "password") return { ok: false, reason: "password" };
      if ((typeof el.matches === "function" && el.matches(":disabled")) || el.closest('[aria-disabled="true"]')) return { ok: false, reason: "disabled" };
      if (mode === "upload") return el.localName === "input" && el.type === "file" ? { ok: true } : { ok: false, reason: "notFile" };
      if (mode === "fill") {
        const field = (el.localName === "textarea" && !el.readOnly) || (el.localName === "input" && TEXT_INPUTS.has(el.type) && !el.readOnly) || el.isContentEditable;
        if (!field) return { ok: false, reason: "notEditable" };
      }
      el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" });
      const r = el.getBoundingClientRect();
      const s = getComputedStyle(el);
      const x = r.left + r.width / 2, y = r.top + r.height / 2;
      if (r.width < 1 || r.height < 1 || s.visibility === "hidden" || x < 0 || y < 0 || x > innerWidth || y > innerHeight) return { ok: false, reason: "hidden" };
      const hit = deepest(x, y);
      if (!hit) return { ok: false, reason: "hidden" };
      const label = hit.closest && hit.closest("label");
      const ownLabel = !!label && (label.control === el || [...(el.labels || [])].includes(label));
      if (!within(el, hit) && !within(hit, el) && !ownLabel) return { ok: false, reason: "covered", by: describe(hit) };
      return { ok: true, x, y };
    },
    // Focuses the target and selects its content so inserted text replaces it.
    focus() {
      const el = this;
      el.focus({ preventScroll: true });
      try {
        if (typeof el.select === "function") el.select();
        else if (el.isContentEditable) {
          const range = document.createRange(); range.selectNodeContents(el);
          const selection = getSelection(); selection.removeAllRanges(); selection.addRange(range);
        }
      } catch { /* some input types cannot select; text is then inserted at the caret */ }
      return true;
    },
    focusedSecret() {
      let a = document.activeElement;
      for (let i = 0; a && i < 20; i++) {
        if (a.shadowRoot && a.shadowRoot.activeElement) { a = a.shadowRoot.activeElement; continue; }
        if (a.localName === "iframe" || a.localName === "frame") {
          try { const inner = a.contentDocument && a.contentDocument.activeElement; if (inner) { a = inner; continue; } } catch { /* cross-origin */ }
        }
        break;
      }
      return !!a && a.localName === "input" && a.type === "password";
    },
    hasText(text) {
      const norm = (value) => collapse(value).toLowerCase();
      const root = document.body || document.documentElement;
      return norm(root && root.innerText).includes(norm(text));
    },
    extract(caps) {
      const root = document.body || document.documentElement;
      const text = String((root && root.innerText) || "").replace(/[ \t\f\v ]+/g, " ").replace(/\s*\n\s*/g, "\n").trim().slice(0, caps.text);
      const links = [], seen = new Set();
      for (const a of document.querySelectorAll("a[href]")) {
        if (links.length >= caps.links) break;
        const url = a.href;
        if (!/^https?:/i.test(url) || !visible(a)) continue;
        const label = collapse(a.innerText || a.getAttribute("aria-label") || a.title).slice(0, caps.linkText);
        const key = `${label}\n${url}`;
        if (seen.has(key)) continue;
        seen.add(key);
        links.push({ text: label, url: url.slice(0, caps.url) });
      }
      const tables = [];
      let budget = caps.tableChars;
      for (const table of document.querySelectorAll("table")) {
        if (tables.length >= caps.tables || budget <= 0) break;
        if (!visible(table)) continue;
        const rows = [];
        for (const row of table.rows) {
          if (rows.length >= caps.rows || budget <= 0) break;
          const cells = [];
          for (const cell of row.cells) {
            if (cells.length >= caps.cells) break;
            const value = collapse(cell.innerText).slice(0, caps.cell);
            budget -= value.length + 4;
            cells.push(value);
          }
          if (cells.length) rows.push(cells);
        }
        if (rows.length) tables.push(rows);
      }
      return { text, links, tables };
    },
    pointTo(x, y) {
      if (!state.draw) return false;
      const ptr = pointer();
      ptr.p.style.opacity = "1";
      if (state.x === null) {
        ptr.p.style.transition = "none";
        ptr.p.style.transform = `translate(${x + 40}px, ${y + 40}px)`;
        void ptr.p.offsetWidth;
        ptr.p.style.transition = "";
      }
      ptr.p.style.transform = `translate(${x - 3}px, ${y - 2}px)`;
      state.x = x; state.y = y;
      return true;
    },
    ring() {
      if (!state.draw || !state.pointer) return false;
      const ring = state.pointer.ring;
      ring.classList.remove("on"); void ring.offsetWidth; ring.classList.add("on");
      return true;
    },
    removePointer() {
      for (const node of document.querySelectorAll(TAG)) node.remove();
      state.pointer = null; state.x = null; state.y = null;
      return true;
    },
  };
  Object.defineProperty(globalThis, "__heymate", { value: helpers, configurable: true });
  helpers.configure(config);
  return true;
}

// Every helper call goes through this fixed dispatcher; only the helper name and plain data are passed.
const CALL_HELPER = "function (name, args) { const h = globalThis.__heymate; if (!h) throw new Error('HeyMate helpers missing'); return h[name].apply(this, args || []); }";
const INSTALL_HELPERS = String(heymatePage);
const REMOVE_POINTER = `document.querySelectorAll(${JSON.stringify(POINTER_TAG)}).forEach((node) => node.remove())`;

// ---------------------------------------------------------------------------------------------------------------
// One operation's time budget. A root op has a hard deadline (expiry stops the task); a child or soft op only
// gives up quietly. Every await inside an operation goes through race(), so a late Chrome reply never continues.

class Op {
  constructor(engine, task, tabId, ms, { parent = null, soft = false, color } = {}) {
    this.engine = engine; this.task = task; this.tabId = tabId; this.parent = parent;
    this.soft = soft || !!parent;
    this.color = color ?? parent?.color ?? HEYMATE_BLUE;
    this.deadline = engine.now() + ms;
    this.over = false;
    this.expired = new Promise((_, reject) => {
      this.timer = setTimeout(() => {
        this.over = true;
        reject(this.soft ? new SoftLimit("soft limit") : new TimeoutError(TIMEOUT_MESSAGE));
        if (!this.soft) engine._timedOut(this);
      }, Math.max(0, ms));
    });
    this.expired.catch(() => {});
  }
  check() {
    this.parent?.check();
    if (this.task.stopped) throw new StopError(stopMessage(this.task.stopped));
    if (this.over) throw this.soft ? new SoftLimit("soft limit") : new TimeoutError(TIMEOUT_MESSAGE);
  }
  race(promise) {
    const contenders = [promise, this.task.halt];
    for (let op = this; op; op = op.parent) contenders.push(op.expired);
    return Promise.race(contenders).then((value) => { this.check(); return value; });
  }
  sleep(ms) { return this.race(delay(ms)); }
  remaining() { return this.deadline - this.engine.now(); }
  child(ms) { return new Op(this.engine, this.task, this.tabId, Math.max(0, Math.min(ms, this.remaining())), { parent: this }); }
  dispose() { clearTimeout(this.timer); }
}

const DIALOG = Symbol("dialog");

export class BrowserBridge {
  constructor(api, uuid, options = {}) {
    this.api = api ?? {};
    this.uuid = typeof uuid === "function" ? uuid : () => globalThis.crypto?.randomUUID?.() ?? `${Date.now()}-${Math.random()}`;
    this.now = typeof options.now === "function" ? options.now : () => Date.now();
    this.limits = { ...DEFAULT_LIMITS, ...(options.limits ?? {}) };
    this.store = options.store ?? (this.api.storage?.session ? {
      load: async () => (await this.api.storage.session.get("heymateEngineState"))?.heymateEngineState ?? null,
      save: (state) => this.api.storage.session.set({ heymateEngineState: state }),
    } : { load: async () => null, save: async () => {} });
    this.cursor = undefined; // unset draws the pointer; false only watches

    // Ownership (persisted).
    this.ownedTabs = new Map(); // tabId -> owner
    this.kept = new Map(); // tabId -> "result" | "waiting"
    this.homes = new Map(); // owner -> { windowId, groupId }
    // Turns and tabs in use.
    this.tasks = new Map(); // task id -> task record
    this.claims = new Map(); // tabId -> task id
    this.sessions = new Map(); // tabId -> debugger session record
    this.quarantine = new Map(); // tabId -> promise of the pending detach
    this.queues = new Map(); // tabId -> tail of that tab's operation queue
    this.active = new Map(); // tabId -> running root Op
    // Page knowledge.
    this.generations = new Map(); // tabId -> document generation (bumped on every invalidation)
    this.pages = new Map(); // tabId -> per-document helpers and refs
    this.dialogs = new Map(); // tabId -> open dialog details
    this.dialogWaiters = new Map(); // tabId -> Set of callbacks
    this.inputs = new Map(); // tabId -> recent engine input windows
    this.lastInput = new Map(); // tabId -> { task, at } of the latest engine input
    this.writes = new Map(); // tabId -> Set of in-flight state-changing request ids
    // Downloads.
    this.explicitDownloads = [];
    this.announcements = [];
    this.recentItems = [];

    this.refCounter = 0;
    this.saving = Promise.resolve();
  }

  // ----- persistence --------------------------------------------------------------------------------------------

  async restore() {
    let saved = null;
    try { saved = await this.store.load(); } catch { saved = null; }
    if (saved && typeof saved === "object") {
      for (const pair of Array.isArray(saved.owned) ? saved.owned : []) {
        if (!Array.isArray(pair)) continue;
        const [tabId, owner] = pair;
        if (!Number.isInteger(tabId) || tabId < 0 || typeof owner !== "string" || !owner || owner.length > 200) continue;
        if (this.ownedTabs.has(tabId)) continue;
        try { await this.api.tabs.get(tabId); } catch (error) { if (goneTab(error)) continue; }
        this.ownedTabs.set(tabId, owner);
      }
      for (const pair of Array.isArray(saved.homes) ? saved.homes : []) {
        if (!Array.isArray(pair)) continue;
        const [owner, home] = pair;
        if (typeof owner !== "string" || !owner || !home || typeof home !== "object" || !Number.isInteger(home.windowId)) continue;
        if (!this.homes.has(owner)) this.homes.set(owner, { windowId: home.windowId, groupId: Number.isInteger(home.groupId) ? home.groupId : undefined });
      }
      for (const pair of Array.isArray(saved.kept) ? saved.kept : []) {
        if (!Array.isArray(pair)) continue;
        const [tabId, why] = pair;
        if (this.ownedTabs.has(tabId) && KEEP_REASONS.has(why) && !this.kept.has(tabId)) this.kept.set(tabId, why);
      }
    }
    await this.persist();
  }

  /** Saves ownership, homes and keeps, in order. Never rejects. */
  persist() {
    const state = {
      owned: [...this.ownedTabs].map(([tabId, owner]) => [tabId, owner]),
      homes: [...this.homes].map(([owner, home]) => [owner, { windowId: home.windowId, ...(home.groupId != null ? { groupId: home.groupId } : {}) }]),
      kept: [...this.kept].map(([tabId, why]) => [tabId, why]),
    };
    this.saving = this.saving.then(() => this.store.save(state)).catch((error) => console.warn?.("HeyMate could not save tab ownership", error));
    return this.saving;
  }

  // ----- tasks ----------------------------------------------------------------------------------------------------

  #taskFor(request) {
    const id = request.task;
    if (typeof id !== "string" || !id) throw new Error("This browser request has no task; start the turn again.");
    const owner = "owner" in request && request.owner !== undefined ? request.owner : id;
    if (typeof owner !== "string" || !owner || owner.length > 200) throw new Error("This browser request has an invalid owner.");
    let task = this.tasks.get(id);
    if (!task) {
      const newTurn = ![...this.tasks.values()].some((other) => other.owner === owner && !other.stopped);
      task = { id, owner, stopped: null, ended: false, claimed: new Set() };
      task.halt = new Promise((_, reject) => { task.haltReject = reject; });
      task.halt.catch(() => {});
      this.tasks.set(id, task);
      if (newTurn) this.#newTurn(owner);
      this.#prune();
    } else if (task.owner !== owner) {
      throw new Error("This browser task belongs to another mate.");
    }
    if (task.stopped && request.operation !== "end") throw new StopError(stopMessage(task.stopped));
    return task;
  }

  // A new turn drops the owner's keeps: they must be renewed by the turn that wants them.
  #newTurn(owner) {
    let changed = false;
    for (const tabId of [...this.kept.keys()]) {
      if (this.ownedTabs.get(tabId) === owner) { this.kept.delete(tabId); changed = true; }
    }
    if (changed) this.persist();
  }

  #prune() {
    if (this.tasks.size <= 500) return;
    for (const [id, task] of this.tasks) {
      if (this.tasks.size <= 400) break;
      if (task.ended && !task.claimed.size) this.tasks.delete(id);
    }
  }

  #live(taskId) { const task = this.tasks.get(taskId); return !!task && !task.stopped; }

  // Marks a task stopped at once; in-flight steps see it on their next await.
  #markStopped(task, reason) {
    if (task.stopped) return;
    task.stopped = reason || "the turn was stopped";
    task.haltReject(new StopError(stopMessage(task.stopped)));
  }

  // Stops a task and releases its tabs (takeover, timeout, external detach).
  #halt(task, reason, timedOutTab) {
    if (task.stopped) return;
    this.#markStopped(task, reason);
    for (const tabId of [...task.claimed]) this.#release(tabId, { timedOut: tabId === timedOutTab });
  }

  _timedOut(op) {
    if (op.tabId != null) this.invalidate(op.tabId);
    this.#halt(op.task, "the browser action timed out", op.tabId);
  }

  /** Ends a task: stops it, releases its tabs and, when asked and no sibling task runs, tidies the owner's tabs. */
  async end(taskId, tidy = false, reason = "the turn ended") {
    const task = this.tasks.get(taskId);
    if (!task) return { closed: [] };
    this.#markStopped(task, reason || "the turn ended");
    task.ended = true;
    for (const tabId of [...task.claimed]) this.#release(tabId);
    const siblings = [...this.tasks.values()].some((other) => other !== task && other.owner === task.owner && !other.stopped);
    const closed = tidy && !siblings ? await this.#tidy(task.owner) : [];
    if (!siblings) await this.#collapse(task.owner);
    return { closed };
  }

  /** The app connection dropped: every running task stops now, then each ends without tidying. */
  async stop(reason = "the connection to the HeyMate app dropped") {
    const running = [...this.tasks.values()].filter((task) => !task.stopped);
    for (const task of running) this.#markStopped(task, reason);
    await Promise.all(running.map((task) => this.end(task.id, false, reason).catch(() => {})));
  }

  async #tidy(owner) {
    const home = this.homes.get(owner);
    const closed = [];
    let changed = false;
    for (const [tabId, tabOwner] of [...this.ownedTabs]) {
      if (tabOwner !== owner || this.kept.has(tabId)) continue;
      let tab;
      try { tab = await this.#bounded(this.api.tabs.get(tabId), 3000); } catch (error) {
        if (goneTab(error)) { this.#forget(tabId); changed = true; }
        continue; // a transient error is not proof the tab is gone
      }
      if (tab.active) continue; // the tab in front stays open and owned
      const inGroup = home?.groupId != null ? tab.groupId === home.groupId : (tab.groupId ?? -1) === -1;
      if (!inGroup) { this.ownedTabs.delete(tabId); this.kept.delete(tabId); changed = true; continue; } // handed back
      const holder = this.claims.get(tabId);
      if (holder && this.#live(holder)) continue;
      try { await this.#bounded(this.api.tabs.remove(tabId), 3000); closed.push(tabId); this.#forget(tabId); changed = true; }
      catch (error) { if (goneTab(error)) { this.#forget(tabId); changed = true; } }
    }
    if (changed) this.persist();
    return closed;
  }

  async #collapse(owner) {
    const groupId = this.homes.get(owner)?.groupId;
    if (groupId == null || !this.api.tabGroups?.update) return;
    try { await this.#bounded(this.api.tabGroups.update(groupId, { collapsed: true }), 2000); } catch { /* group gone */ }
  }

  #forget(tabId) {
    this.ownedTabs.delete(tabId);
    this.kept.delete(tabId);
  }

  #bounded(promise, ms) {
    let timer;
    return Promise.race([Promise.resolve(promise), new Promise((_, reject) => { timer = setTimeout(() => reject(new Error("Chrome did not answer in time")), ms); })])
      .finally(() => clearTimeout(timer));
  }

  // ----- operations -----------------------------------------------------------------------------------------------

  async execute(request) {
    if (!request || typeof request !== "object") throw new Error("This browser request is malformed.");
    const task = this.#taskFor(request);
    const color = /^#[0-9a-f]{6}$/i.test(request.cursorColor ?? "") ? request.cursorColor : HEYMATE_BLUE;
    const op = request.operation;
    switch (op) {
      case "end":
        return this.end(task.id, request.tidy === true, "the turn ended");
      case "tabs":
        return this.#run(task, null, "op", color, (ctx) => this.#tabs(ctx));
      case "open": {
        const url = normalizeUrl(request.url);
        if (request.tabId == null) return this.#run(task, null, "op", color, (ctx) => this.#openNew(ctx, url, request.groupTitle));
        return this.#onTab(task, request.tabId, "op", color, (ctx) => this.#act(ctx, [{ operation: "open", url }]));
      }
      case "snapshot":
        return this.#onTab(task, request.tabId, "op", color, (ctx) => {
          if (this.dialogs.has(ctx.tabId)) throw new Error(this.#dialogOpenMessage(ctx.tabId));
          return this.#snapshot(ctx);
        });
      case "extract":
        return this.#onTab(task, request.tabId, "op", color, (ctx) => this.#extract(ctx));
      case "batch": {
        const steps = request.steps;
        if (!Array.isArray(steps) || steps.length < 1 || steps.length > 20) throw new Error("A batch needs 1 to 20 steps.");
        steps.forEach((step) => this.#checkStep(step));
        return this.#onTab(task, request.tabId, "batch", color, (ctx) => this.#act(ctx, steps));
      }
      case "keep":
        return this.#keep(task, request.tabId, request.why);
      case "close":
        return this.#close(task, request.tabId, color);
      case "download": {
        const url = normalizeUrl(request.url);
        return this.#run(task, null, "download", color, (ctx) => this.#download(ctx, url));
      }
      default: {
        if (!STEP_OPERATIONS.has(op)) throw new Error(`Unknown browser operation "${clip(op, 30)}".`);
        const step = { ...request, operation: op };
        this.#checkStep(step);
        return this.#onTab(task, request.tabId, "op", color, (ctx) => this.#act(ctx, [step]));
      }
    }
  }

  // Shape checks done before anything runs; a bad request is refused outright.
  #checkStep(step) {
    if (!step || typeof step !== "object") throw new Error("Each batch step must be an object.");
    switch (step.operation) {
      case "click": return;
      case "fill": if (typeof step.text !== "string") throw new Error("Typing needs text."); return;
      case "press": parseKey(step.key); return;
      case "scroll": if (!["up", "down"].includes(step.direction)) throw new Error("Scroll direction must be up or down."); return;
      case "back": return;
      case "wait_for":
        if (!(typeof step.text === "string" && step.text) && !(typeof step.url === "string" && step.url)) throw new Error("wait_for needs text or url to wait for.");
        return;
      case "upload": {
        const paths = step.paths;
        if (!Array.isArray(paths) || paths.length < 1 || paths.length > 10 || !paths.every((p) => typeof p === "string" && p.startsWith("/") && !p.includes("\0"))) {
          throw new Error("Upload needs 1 to 10 absolute file paths.");
        }
        return;
      }
      case "dialog":
        if (typeof step.accept !== "boolean") throw new Error("Answering a dialog needs an explicit choice: accept true or false.");
        return;
      default:
        throw new Error(`Unknown batch step "${clip(step.operation, 30)}".`);
    }
  }

  // Runs an operation under its deadline; tab operations queue per tab so they are strictly ordered.
  #run(task, tabId, kind, color, body) {
    const work = async () => {
      if (task.stopped) throw new StopError(stopMessage(task.stopped));
      const ctx = new Op(this, task, tabId, this.limits[kind] ?? this.limits.op, { color });
      if (tabId != null) this.active.set(tabId, ctx);
      try {
        return await Promise.race([body(ctx), ctx.expired]);
      } catch (error) {
        if (ctx.over) throw new Error(TIMEOUT_MESSAGE);
        throw error instanceof Error ? new Error(error.message) : new Error(String(error));
      } finally {
        ctx.dispose();
        if (ctx.tabId != null && this.active.get(ctx.tabId) === ctx) this.active.delete(ctx.tabId);
      }
    };
    return tabId == null ? work() : this.#queue(tabId, work);
  }

  #queue(tabId, work) {
    const previous = this.queues.get(tabId) ?? Promise.resolve();
    const run = previous.then(work);
    const tail = run.then(() => {}, () => {});
    this.queues.set(tabId, tail);
    tail.then(() => { if (this.queues.get(tabId) === tail) this.queues.delete(tabId); });
    return run;
  }

  #onTab(task, tabId, kind, color, body) {
    if (!Number.isInteger(tabId)) throw new Error("This request needs a tabId from the tab list.");
    return this.#run(task, tabId, kind, color, async (ctx) => {
      await this.#claimTab(ctx, tabId);
      await this.#attach(ctx);
      return body(ctx);
    });
  }

  async #tabs(ctx) {
    const tabs = await ctx.race(Promise.resolve(this.api.tabs.query({})));
    let focused = null;
    try {
      if (this.api.windows?.getLastFocused) focused = (await ctx.race(this.api.windows.getLastFocused({})))?.id ?? null;
    } catch (error) { if (fatal(error)) throw error; }
    const list = [];
    for (const tab of tabs ?? []) {
      const url = tab.url || tab.pendingUrl;
      if (!Number.isInteger(tab.id) || tab.incognito || !isWebUrl(url)) continue;
      const owner = this.ownedTabs.get(tab.id);
      if (owner !== undefined && owner !== ctx.task.owner) continue;
      const holder = this.claims.get(tab.id);
      if (holder && holder !== ctx.task.id && this.#live(holder)) continue;
      list.push({ id: tab.id, title: tab.title || "", url, windowId: tab.windowId, active: !!tab.active,
        current: !!tab.active && focused != null && tab.windowId === focused });
    }
    return { tabs: list };
  }

  async #keep(task, tabId, why) {
    if (!Number.isInteger(tabId) || this.ownedTabs.get(tabId) !== task.owner) throw new Error(`Only a tab this mate opened can be kept; tab ${tabId} was not opened by it.`);
    if (!KEEP_REASONS.has(why)) throw new Error("Keep needs a reason: result or waiting.");
    const holder = this.claims.get(tabId);
    if (holder && holder !== task.id && this.#live(holder)) throw new Error(`Tab ${tabId} is in use by another browser worker.`);
    this.kept.set(tabId, why);
    await this.persist();
    return { kept: true, tabId };
  }

  #close(task, tabId, color) {
    if (!Number.isInteger(tabId) || this.ownedTabs.get(tabId) !== task.owner) {
      throw new Error(`Only a tab this mate opened can be closed; tab ${tabId} was not opened by it.`);
    }
    return this.#run(task, tabId, "op", color, async (ctx) => {
      const holder = this.claims.get(tabId);
      if (holder && holder !== task.id && this.#live(holder)) throw new Error(`Tab ${tabId} is in use by another browser worker.`);
      if (holder) this.#release(tabId);
      try { await ctx.race(this.api.tabs.remove(tabId)); } catch (error) { if (fatal(error) || !goneTab(error)) throw error; }
      this.#forget(tabId);
      this.persist();
      return { closed: tabId };
    });
  }

  // ----- claims, attach, release ---------------------------------------------------------------------------------

  /** Public claim (the adapter's `show`): the same checks as acting on the tab, without attaching. */
  async claim(taskId, tabId) {
    const task = this.tasks.get(taskId);
    if (!task) throw new Error("This browser task is not known; start the turn again.");
    if (task.stopped) throw new Error(stopMessage(task.stopped));
    if (!Number.isInteger(tabId)) throw new Error("This request needs a tabId from the tab list.");
    const ctx = new Op(this, task, tabId, this.limits.op, { soft: true });
    try { await this.#claimTab(ctx, tabId); }
    catch (error) { throw new Error(error instanceof SoftLimit ? "Chrome did not answer in time; try again." : error.message); }
    finally { ctx.dispose(); }
  }

  async #claimTab(ctx, tabId) {
    const task = ctx.task;
    const owner = this.ownedTabs.get(tabId);
    if (owner !== undefined && owner !== task.owner) throw new Error(`Tab ${tabId} belongs to another browser worker; pick one of this mate's tabs or a user tab.`);
    const holder = this.claims.get(tabId);
    if (holder && holder !== task.id) {
      if (this.#live(holder)) throw new Error(`Tab ${tabId} is in use by another browser worker; pick a different tab.`);
      if (this.quarantine.has(tabId)) throw new Error(this.#cleanupMessage(tabId));
      this.#release(tabId); // a finished task's claim is released, then taken over
    }
    if (this.quarantine.has(tabId)) {
      await ctx.race(Promise.race([this.quarantine.get(tabId), delay(this.limits.cleanupWait)]));
      if (this.quarantine.has(tabId)) throw new Error(this.#cleanupMessage(tabId));
    }
    let tab;
    try { tab = await ctx.race(this.api.tabs.get(tabId)); } catch (error) {
      if (fatal(error) || error instanceof SoftLimit) throw error;
      throw new Error(`Tab ${tabId} no longer exists; list the tabs again.`);
    }
    if (tab.incognito) throw new Error(`Tab ${tabId} is in a private window; HeyMate does not work in private tabs.`);
    if (!isWebUrl(tab.url || tab.pendingUrl)) throw new Error(`Tab ${tabId} is not an ordinary web page; only http and https pages can be used.`);
    const now = this.claims.get(tabId);
    if (now && now !== task.id && this.#live(now)) throw new Error(`Tab ${tabId} is in use by another browser worker; pick a different tab.`);
    this.claims.set(tabId, task.id);
    task.claimed.add(tabId);
  }

  #cleanupMessage(tabId) { return `Tab ${tabId} is not available yet because cleanup is pending from an earlier browser action; try again in a moment.`; }

  async #attach(ctx) {
    const tabId = ctx.tabId;
    const current = this.sessions.get(tabId);
    if (current?.state === "attached" && current.task === ctx.task.id) return;
    if (current || this.quarantine.has(tabId)) throw new Error(this.#cleanupMessage(tabId));
    const session = { task: ctx.task.id, state: "attaching", pending: null };
    this.sessions.set(tabId, session);
    session.pending = this.#attachDebugger(tabId);
    session.pending.catch(() => {});
    try {
      await ctx.race(session.pending);
    } catch (error) {
      if (fatal(error) || ctx.over || ctx.task.stopped) throw error; // release finishes a late attach
      if (this.sessions.get(tabId) === session) this.sessions.delete(tabId);
      this.#release(tabId);
      throw new Error(`Chrome would not let HeyMate work in tab ${tabId} (${clip(error?.message, 120)}); close DevTools on that tab if it is open, then try again.`);
    }
    if (this.sessions.get(tabId) !== session) throw new Error(`Chrome's debugger left tab ${tabId}; read the page again.`);
    session.state = "attached";
    try {
      for (const domain of DOMAINS) await this.#send(ctx, `${domain}.enable`, {});
    } catch (error) {
      if (fatal(error)) throw error;
      this.#release(tabId);
      throw new Error(`HeyMate could not start working in tab ${tabId} (${clip(error?.message, 120)}); try again.`);
    }
  }

  async #attachDebugger(tabId) {
    try {
      await this.api.debugger.attach({ tabId }, "1.3");
    } catch (error) {
      // A session left over from an earlier service worker is ours to replace; DevTools' is not.
      if (!/already attached/i.test(String(error?.message))) throw error;
      await this.api.debugger.detach({ tabId });
      await this.api.debugger.attach({ tabId }, "1.3");
    }
  }

  // Forgets the tab's page state and claim, removes the pointer and detaches. The tab stays quarantined until the
  // detach has really finished. Returns the cleanup promise; callers need not wait for it.
  #release(tabId, { timedOut = false } = {}) {
    const holder = this.claims.get(tabId);
    if (holder) { this.claims.delete(tabId); this.tasks.get(holder)?.claimed.delete(tabId); }
    const page = this.pages.get(tabId);
    this.pages.delete(tabId);
    this.dialogWaiters.delete(tabId);
    const session = this.sessions.get(tabId);
    if (!session || session.releasing) return this.quarantine.get(tabId) ?? Promise.resolve();
    session.releasing = true;
    const dialogOpen = this.dialogs.has(tabId);
    const cleanup = (async () => {
      if (session.state === "attaching") {
        try { await session.pending; } catch { if (this.sessions.get(tabId) === session) this.sessions.delete(tabId); return true; }
        if (this.sessions.get(tabId) !== session) return true;
        session.state = "attached";
      } else if (!timedOut && !dialogOpen) {
        await this.#removePointer(tabId, page).catch(() => {});
      }
      if (this.sessions.get(tabId) !== session) return true; // detached externally meanwhile
      session.state = "detaching";
      try { await this.api.debugger.detach({ tabId }); }
      catch (error) {
        if (!notAttached(error) && this.sessions.get(tabId) === session) { session.state = "stuck"; return false; }
      }
      if (this.sessions.get(tabId) === session) this.sessions.delete(tabId);
      return true;
    })().catch(() => false);
    const done = cleanup.then((ok) => { if (ok && this.quarantine.get(tabId) === done) this.quarantine.delete(tabId); });
    this.quarantine.set(tabId, done);
    return done;
  }

  // Best effort and tightly bounded: through the helper world when known, else a fixed main-world removal.
  #removePointer(tabId, page) {
    const contextId = page?.worlds.get(page.mainFrame);
    const params = contextId
      ? { executionContextId: contextId, functionDeclaration: CALL_HELPER, arguments: [{ value: "removePointer" }, { value: [] }], returnByValue: true }
      : { expression: REMOVE_POINTER, returnByValue: true };
    const sent = Promise.resolve().then(() => this.api.debugger.sendCommand({ tabId }, contextId ? "Runtime.callFunctionOn" : "Runtime.evaluate", params));
    return this.#bounded(sent, this.limits.pointerCleanup);
  }

  // ----- debugger plumbing --------------------------------------------------------------------------------------

  // Sends one command for the op's tab. Input commands finish early (as success) if a dialog opens; reads give up
  // with DialogInterrupt, since a dialog freezes the page and Chrome withholds their replies.
  async #send(ctx, method, params = {}, { input = false, duringDialog = false } = {}) {
    ctx.check();
    const tabId = ctx.tabId;
    const session = this.sessions.get(tabId);
    if (!session || session.state !== "attached" || session.task !== ctx.task.id) throw new Error(`The tab claim changed for tab ${tabId}; read the page again.`);
    if (!duringDialog && this.dialogs.has(tabId)) {
      if (input) return DIALOG;
      throw new DialogInterrupt(this.#dialogOpenMessage(tabId));
    }
    const reply = Promise.resolve().then(() => this.api.debugger.sendCommand({ tabId }, method, params));
    reply.catch(() => {});
    let unwatch = () => {};
    const dialog = duringDialog ? null : new Promise((resolve, reject) => {
      unwatch = this.#onDialog(tabId, () => (input ? resolve(DIALOG) : reject(new DialogInterrupt(this.#dialogOpenMessage(tabId)))));
    });
    dialog?.catch(() => {});
    try {
      return await ctx.race(dialog ? Promise.race([reply, dialog]) : reply);
    } finally { unwatch(); }
  }

  #onDialog(tabId, callback) {
    let waiters = this.dialogWaiters.get(tabId);
    if (!waiters) { waiters = new Set(); this.dialogWaiters.set(tabId, waiters); }
    waiters.add(callback);
    return () => waiters.delete(callback);
  }

  #dialogOpenMessage(tabId) { return `A page dialog is open on tab ${tabId} and must be answered explicitly first (use dialog).`; }

  #generation(tabId) { return this.generations.get(tabId) ?? 0; }

  #navigated() { return new NavigatedError(NAVIGATED_MESSAGE); }

  // Per-document state: main frame, helper worlds, refs. Recreated after every invalidation.
  async #page(ctx) {
    const tabId = ctx.tabId;
    const generation = this.#generation(tabId);
    let page = this.pages.get(tabId);
    if (page && page.generation === generation) { await this.#world(ctx, page, page.mainFrame); return page; }
    const tree = await this.#send(ctx, "Page.getFrameTree", {});
    const mainFrame = tree?.frameTree?.frame?.id;
    if (!mainFrame) throw new Error("Chrome did not describe the page; read the page again.");
    if (this.#generation(tabId) !== generation) throw this.#navigated();
    page = { generation, mainFrame, worlds: new Map(), refs: new Map(), targets: new Map() };
    this.pages.set(tabId, page);
    await this.#world(ctx, page, mainFrame);
    return page;
  }

  async #world(ctx, page, frameId) {
    const known = page.worlds.get(frameId);
    if (known) return known;
    let created;
    try { created = await this.#send(ctx, "Page.createIsolatedWorld", { frameId, worldName: WORLD_NAME }); }
    catch (error) { if (fatal(error) || error instanceof SoftLimit || error instanceof DialogInterrupt) throw error; this.#lost(ctx.tabId, page); throw this.#navigated(); }
    const contextId = created?.executionContextId;
    if (!contextId) throw new Error("Chrome did not open a helper world in the page; read the page again.");
    const out = await this.#send(ctx, "Runtime.callFunctionOn", { executionContextId: contextId, functionDeclaration: INSTALL_HELPERS,
      arguments: [{ value: { color: ctx.color, draw: this.cursor !== false, main: frameId === page.mainFrame } }], returnByValue: true });
    if (out?.exceptionDetails) { this.#lost(ctx.tabId, page); throw this.#navigated(); }
    if (this.pages.get(ctx.tabId) !== page || this.#generation(ctx.tabId) !== page.generation) throw this.#navigated();
    page.worlds.set(frameId, contextId);
    return contextId;
  }

  // The document's context disappeared before the navigation event arrived: treat as a navigation.
  #lost(tabId, page) { if (this.pages.get(tabId) === page) this.invalidate(tabId); }

  async #helper(ctx, name, args = [], frameId) {
    const page = await this.#page(ctx);
    const contextId = await this.#world(ctx, page, frameId ?? page.mainFrame);
    return this.#call(ctx, page, { executionContextId: contextId }, name, args);
  }

  async #call(ctx, page, target, name, args) {
    let out;
    try {
      out = await this.#send(ctx, "Runtime.callFunctionOn", { ...target, functionDeclaration: CALL_HELPER,
        arguments: [{ value: name }, { value: args }], returnByValue: true });
    } catch (error) {
      if (!(error instanceof Error) || fatal(error) || error instanceof SoftLimit || error instanceof DialogInterrupt) throw error;
      if (lostContext(error.message)) { this.#lost(ctx.tabId, page); throw this.#navigated(); }
      throw error;
    }
    if (out?.exceptionDetails) {
      const message = out.exceptionDetails.exception?.description ?? out.exceptionDetails.text ?? "";
      if (lostContext(message)) { this.#lost(ctx.tabId, page); throw this.#navigated(); }
      throw new Error(`A HeyMate page helper failed (${clip(message, 100)}); read the page again.`);
    }
    return out?.result?.value;
  }

  // Reads the helper status and stops the task if the user has taken over the page.
  async #observe(ctx) {
    const status = await this.#helper(ctx, "status");
    this.#judge(ctx, status?.events);
    return status;
  }

  #judge(ctx, events) {
    if (!Array.isArray(events) || !events.length) return;
    const windows = this.inputs.get(ctx.tabId) ?? [];
    const now = this.now();
    for (const event of events) {
      const ours = windows.some((w) => event.at >= w.start - 50 && event.at <= (w.end ?? now) + this.limits.grace);
      if (!ours) {
        this.#halt(ctx.task, "the user took control of the page");
        throw new StopError(stopMessage(ctx.task.stopped));
      }
    }
  }

  // Sends real input. Records the engine's own input window (for takeover and download attribution).
  async #input(ctx, commands) {
    const tabId = ctx.tabId;
    if (this.dialogs.has(tabId)) throw new Error(this.#dialogOpenMessage(tabId));
    const window = { task: ctx.task.id, start: this.now(), end: null };
    const list = (this.inputs.get(tabId) ?? []).filter((w) => this.now() - (w.end ?? this.now()) < 60000);
    list.push(window);
    this.inputs.set(tabId, list);
    let last;
    try {
      for (const [method, params] of commands) {
        if (this.dialogs.has(tabId)) return { dialog: true };
        last = await this.#send(ctx, method, params, { input: true });
        if (last === DIALOG) return { dialog: true };
      }
      return { dialog: false, result: last };
    } finally {
      window.end = this.now();
      this.lastInput.set(tabId, { task: ctx.task.id, at: window.end });
    }
  }

  // ----- reading ------------------------------------------------------------------------------------------------

  async #snapshot(ctx) {
    const tabId = ctx.tabId;
    const page = await this.#page(ctx);
    const generation = page.generation;
    await this.#observe(ctx);
    const main = await this.#send(ctx, "Accessibility.getFullAXTree", {});
    const mainNodes = Array.isArray(main?.nodes) ? main.nodes : [];
    const inserts = await this.#frameTrees(ctx, mainNodes);
    const { nodes, truncated } = this.#flatten(page, mainNodes, page.mainFrame, inserts);
    await this.#markSecrets(ctx, page, nodes);
    const tab = await ctx.race(Promise.resolve(this.api.tabs.get(tabId)));
    if (this.#generation(tabId) !== generation || this.pages.get(tabId) !== page) throw this.#navigated();
    return { tabId, url: tab?.url || tab?.pendingUrl || "", title: tab?.title || "", nodes, ...(truncated ? { truncated: true } : {}) };
  }

  // Same-process child frames, each placed right after its owner element.
  async #frameTrees(ctx, mainNodes) {
    const inserts = new Map();
    let tree;
    try { tree = (await this.#send(ctx, "Page.getFrameTree", {}))?.frameTree; } catch (error) { if (!(error instanceof Error) || fatal(error) || error instanceof SoftLimit || error instanceof DialogInterrupt) throw error; return inserts; }
    const listed = new Set(mainNodes.map((node) => node.frameId).filter(Boolean));
    const frames = [];
    const walk = (node) => { for (const child of node?.childFrames ?? []) { if (frames.length >= this.limits.frames) return; frames.push(child.frame); walk(child); } };
    walk(tree);
    for (const frame of frames) {
      if (!frame?.id || listed.has(frame.id)) continue;
      try {
        const sub = await this.#send(ctx, "Accessibility.getFullAXTree", { frameId: frame.id });
        const owner = await this.#send(ctx, "DOM.getFrameOwner", { frameId: frame.id });
        if (Number.isInteger(owner?.backendNodeId) && Array.isArray(sub?.nodes)) inserts.set(owner.backendNodeId, { frameId: frame.id, nodes: sub.nodes });
      } catch (error) {
        if (!(error instanceof Error) || fatal(error) || error instanceof SoftLimit || error instanceof DialogInterrupt) throw error;
      }
    }
    return inserts;
  }

  // Walks the accessibility tree in document order and lists the nodes the agent should see.
  #flatten(page, nodes, frameId, inserts) {
    const out = [];
    let truncated = false;
    const stack = [];
    const pushTree = (list, frame, parentName) => {
      const byId = new Map(list.map((node) => [node.nodeId, node]));
      const roots = list.filter((node) => !node.parentId || !byId.has(node.parentId));
      for (let i = roots.length - 1; i >= 0; i--) stack.push({ node: roots[i], byId, frame, parentName });
    };
    pushTree(nodes, frameId, null);
    while (stack.length) {
      const { node, byId, frame, parentName } = stack.pop();
      let childName = parentName;
      if (!node.ignored) {
        const role = node.role?.value;
        if (typeof role === "string" && role && !UNLISTED.has(role)) {
          const name = collapse(node.name?.value).slice(0, this.limits.name);
          const interactive = INTERACTIVE.has(role);
          if ((name || interactive) && !(role === "StaticText" && name === parentName)) {
            if (out.length >= this.limits.nodes) { truncated = true; break; }
            const props = {};
            for (const prop of node.properties ?? []) props[prop.name] = prop.value?.value;
            const entry = { role, name };
            if (props.disabled === true) entry.disabled = true;
            const focusable = props.focusable === true;
            if (TEXT_ENTRY.has(role) || (props.editable && focusable)) entry.editable = true;
            const backend = node.backendDOMNodeId;
            if (Number.isInteger(backend) && (interactive || focusable)) {
              let ref = page.refs.get(backend);
              if (!ref) { ref = ++this.refCounter; page.refs.set(backend, ref); }
              page.targets.set(ref, { backendId: backend, frameId: node.frameId ?? frame });
              entry.ref = ref;
            }
            out.push(entry);
            childName = name;
          }
        }
      }
      const children = (node.childIds ?? []).map((id) => byId.get(id)).filter(Boolean);
      for (let i = children.length - 1; i >= 0; i--) stack.push({ node: children[i], byId, frame, parentName: childName });
      const inner = inserts.get(node.backendDOMNodeId);
      if (inner) { inserts.delete(node.backendDOMNodeId); pushTree(inner.nodes, inner.frameId, null); }
    }
    return { nodes: out, truncated };
  }

  // Password inputs are flagged `secret` so the app shows them as user-only.
  async #markSecrets(ctx, page, nodes) {
    let checks = 0;
    for (const entry of nodes) {
      if (entry.role !== "textbox" || !entry.ref || checks >= this.limits.secrets) continue;
      checks++;
      try {
        const described = await this.#send(ctx, "DOM.describeNode", { backendNodeId: page.targets.get(entry.ref).backendId });
        const attrs = described?.node?.attributes ?? [];
        let type = "";
        for (let i = 0; i + 1 < attrs.length; i += 2) if (String(attrs[i]).toLowerCase() === "type") type = String(attrs[i + 1]).toLowerCase();
        if (described?.node?.localName === "input" && type === "password") entry.secret = true;
      } catch (error) {
        if (!(error instanceof Error) || fatal(error) || error instanceof SoftLimit || error instanceof DialogInterrupt) throw error;
      }
    }
  }

  async #extract(ctx) {
    if (this.dialogs.has(ctx.tabId)) throw new Error(this.#dialogOpenMessage(ctx.tabId));
    const page = await this.#page(ctx);
    await this.#observe(ctx);
    const l = this.limits;
    const data = await this.#helper(ctx, "extract", [{ text: l.extractText, links: l.links, linkText: l.linkText, url: l.linkURL,
      tables: l.tables, rows: l.rows, cells: l.cells, cell: l.cell, tableChars: l.tableChars }]);
    const tab = await ctx.race(Promise.resolve(this.api.tabs.get(ctx.tabId)));
    if (this.pages.get(ctx.tabId) !== page || this.#generation(ctx.tabId) !== page.generation) throw this.#navigated();
    return { title: tab?.title || "", url: tab?.url || tab?.pendingUrl || "", text: String(data?.text ?? ""),
      links: Array.isArray(data?.links) ? data.links : [], tables: Array.isArray(data?.tables) ? data.tables : [] };
  }

  // ----- acting -------------------------------------------------------------------------------------------------

  // Runs steps in order, settling after each, then reads the settled page.
  async #act(ctx, steps) {
    const out = { tabId: ctx.tabId, steps: [] };
    for (const step of steps) {
      ctx.check();
      let error = null;
      if (ctx.remaining() < this.limits.stepReserve) error = "The time limit for this browser action was reached before every step ran; verify the page before retrying.";
      else if (step.operation !== "dialog" && this.dialogs.has(ctx.tabId)) error = this.#dialogOpenMessage(ctx.tabId);
      if (!error) {
        try {
          const result = await this.#step(ctx, step);
          out.steps.push({ operation: step.operation, ...result });
          if (this.dialogs.has(ctx.tabId)) break;
          await this.#settle(ctx);
          continue;
        } catch (failure) {
          if (!(failure instanceof Error) || fatal(failure)) throw failure;
          error = failure instanceof DialogInterrupt ? this.#dialogOpenMessage(ctx.tabId) : failure.message;
        }
      }
      out.steps.push({ operation: step.operation, error });
      out.error = error;
      break;
    }
    if (!ctx.task.stopped && !this.dialogs.has(ctx.tabId)) {
      try { out.snapshot = await this.#settledSnapshot(ctx); }
      catch (error) {
        if (!(error instanceof Error) || fatal(error)) throw error;
        if (!(error instanceof DialogInterrupt)) out.snapshotError = error instanceof SoftLimit ? "the page did not finish reading in time" : error.message;
      }
    }
    return out;
  }

  async #settledSnapshot(ctx) {
    for (let attempt = 0; ; attempt++) {
      const budget = ctx.child(ctx.remaining() - this.limits.margin / 3);
      try { return await this.#snapshot(budget); }
      catch (error) {
        if (!(error instanceof NavigatedError) || attempt >= 2) throw error;
        await this.#settle(ctx);
      } finally { budget.dispose(); }
    }
  }

  // Waits for the page to finish loading and its DOM to go quiet. Reaching the cap is not an error.
  async #settle(ctx) {
    const soft = ctx.child(Math.min(this.limits.settle, ctx.remaining() - this.limits.margin));
    try {
      for (;;) {
        soft.check();
        if (this.dialogs.has(ctx.tabId)) return "dialog";
        try {
          const tab = await soft.race(Promise.resolve(this.api.tabs.get(ctx.tabId)));
          if (tab?.status !== "loading") {
            const status = await this.#observe(soft);
            if (status?.ready === "complete" && status.quiet >= this.limits.quiet) return "settled";
          }
        } catch (error) {
          if (error instanceof DialogInterrupt) return "dialog";
          if (!(error instanceof NavigatedError)) throw error; // a navigation is tolerated: wait on the new page
        }
        await soft.sleep(this.limits.poll);
      }
    } catch (error) {
      if (error instanceof SoftLimit) return "cap";
      throw error;
    } finally { soft.dispose(); }
  }

  #step(ctx, step) {
    switch (step.operation) {
      case "click": return this.#click(ctx, step.ref);
      case "fill": return this.#fill(ctx, step.ref, step.text);
      case "press": return this.#press(ctx, step.key);
      case "scroll": return this.#scroll(ctx, step.direction);
      case "back": return this.#back(ctx);
      case "open": return this.#navigate(ctx, step.url);
      case "wait_for": return this.#waitFor(ctx, step);
      case "upload": return this.#upload(ctx, step.ref, step.paths);
      case "dialog": return this.#answer(ctx, step.accept, step.text);
      default: throw new Error(`Unknown batch step "${clip(step.operation, 30)}".`);
    }
  }

  // Resolves a ref to a live element in the current document and checks it can be acted on.
  async #target(ctx, ref, mode) {
    const tabId = ctx.tabId;
    const page = await this.#page(ctx);
    const info = Number.isInteger(ref) ? page.targets.get(ref) : undefined;
    if (!info) throw new Error(`Unknown or stale ref ${clip(ref, 20)}: it is not on the current page of tab ${tabId}. Read the page again.`);
    await this.#observe(ctx);
    const contextId = await this.#world(ctx, page, info.frameId);
    let objectId;
    try {
      objectId = (await this.#send(ctx, "DOM.resolveNode", { backendNodeId: info.backendId, executionContextId: contextId }))?.object?.objectId;
    } catch (error) {
      if (!(error instanceof Error) || fatal(error) || error instanceof DialogInterrupt) throw error;
      if (lostContext(error.message)) { this.#lost(tabId, page); throw this.#navigated(); }
    }
    if (!objectId) throw new Error(`Ref ${ref} is detached from the page; read the page again.`);
    const verdict = await this.#call(ctx, page, { objectId }, "inspect", [mode]);
    if (!verdict?.ok) throw new Error(this.#refusal(ref, verdict));
    let { x, y } = verdict;
    if (mode !== "upload" && info.frameId !== page.mainFrame) {
      const quads = (await this.#send(ctx, "DOM.getContentQuads", { backendNodeId: info.backendId }))?.quads;
      const quad = Array.isArray(quads) ? quads[0] : null;
      if (!quad || quad.length < 8) throw new Error(this.#refusal(ref, { reason: "hidden" }));
      x = (quad[0] + quad[2] + quad[4] + quad[6]) / 4;
      y = (quad[1] + quad[3] + quad[5] + quad[7]) / 4;
    }
    if (this.#generation(tabId) !== page.generation) throw this.#navigated();
    return { objectId, x, y, page };
  }

  #refusal(ref, verdict) {
    switch (verdict?.reason) {
      case "password": return "Password fields are off limits to HeyMate; the user has to type the password themselves.";
      case "disabled": return `Ref ${ref} is disabled; wait for it to be enabled or choose another control.`;
      case "hidden": return `Ref ${ref} is not visible on the page even after scrolling to it; read the page again or choose another control.`;
      case "covered": return `Ref ${ref} is covered by ${clip(verdict.by || "another element", 60)}; close the covering control first.`;
      case "notEditable": return `Ref ${ref} is not editable (it is read-only or not a text field); choose a text field.`;
      case "notFile": return `Ref ${ref} is not a file input; point upload at a file input.`;
      default: return `Ref ${ref} is detached from the page; read the page again.`;
    }
  }

  #sameDocument(ctx, page) {
    if (this.pages.get(ctx.tabId) !== page || this.#generation(ctx.tabId) !== page.generation) throw this.#navigated();
  }

  // Glides the pointer to the target; the reply waits for the glide. Drawing is best effort.
  async #glide(ctx, x, y) {
    if (this.cursor === false) return;
    let drawn = false;
    try { drawn = await this.#helper(ctx, "pointTo", [x, y]); }
    catch (error) { if (!(error instanceof Error) || fatal(error) || error instanceof NavigatedError || error instanceof DialogInterrupt) throw error; }
    if (drawn) await ctx.sleep(this.limits.glide);
  }

  async #click(ctx, ref) {
    const target = await this.#target(ctx, ref, "click");
    await this.#glide(ctx, target.x, target.y);
    this.#sameDocument(ctx, target.page);
    const { x, y } = target;
    const sent = await this.#input(ctx, [
      ["Input.dispatchMouseEvent", { type: "mouseMoved", x, y, button: "none", buttons: 0 }],
      ["Input.dispatchMouseEvent", { type: "mousePressed", x, y, button: "left", buttons: 1, clickCount: 1 }],
      ["Input.dispatchMouseEvent", { type: "mouseReleased", x, y, button: "left", buttons: 0, clickCount: 1 }],
    ]);
    if (!sent.dialog) {
      try { await this.#helper(ctx, "ring"); } catch (error) { if (!(error instanceof Error) || fatal(error)) throw error; }
    }
    return { ref };
  }

  async #fill(ctx, ref, text) {
    const target = await this.#target(ctx, ref, "fill");
    await this.#glide(ctx, target.x, target.y);
    this.#sameDocument(ctx, target.page);
    await this.#call(ctx, target.page, { objectId: target.objectId }, "focus", []);
    this.#sameDocument(ctx, target.page);
    if (text) await this.#input(ctx, [["Input.insertText", { text }]]);
    else {
      // Empty text clears the selected content.
      await this.#input(ctx, [["Input.dispatchKeyEvent", { type: "rawKeyDown", key: "Backspace", code: "Backspace", windowsVirtualKeyCode: 8 }],
        ["Input.dispatchKeyEvent", { type: "keyUp", key: "Backspace", code: "Backspace", windowsVirtualKeyCode: 8 }]]);
    }
    return { ref };
  }

  async #press(ctx, spec) {
    const key = parseKey(spec);
    if (key.key !== "Tab" && key.key !== "Escape") {
      await this.#observe(ctx);
      if (await this.#helper(ctx, "focusedSecret") === true) throw new Error("Password fields are off limits to HeyMate; the user has to type the password themselves.");
    }
    const down = { type: key.text ? "keyDown" : "rawKeyDown", key: key.key, code: key.code, windowsVirtualKeyCode: key.keyCode,
      nativeVirtualKeyCode: key.keyCode, modifiers: key.modifiers };
    if (key.text) { down.text = key.text; down.unmodifiedText = key.text; }
    await this.#input(ctx, [["Input.dispatchKeyEvent", down],
      ["Input.dispatchKeyEvent", { type: "keyUp", key: key.key, code: key.code, windowsVirtualKeyCode: key.keyCode, nativeVirtualKeyCode: key.keyCode, modifiers: key.modifiers }]]);
    return { key: spec };
  }

  // A real wheel scroll of most of a viewport, answered once the scroll has come to rest.
  async #scroll(ctx, direction) {
    await this.#observe(ctx);
    const view = await this.#helper(ctx, "viewport");
    const height = Math.max(100, Number(view?.height) || 600), width = Math.max(100, Number(view?.width) || 800);
    const delta = Math.round(height * 0.8) * (direction === "up" ? -1 : 1);
    const x = Math.min(80, Math.round(width / 4)), y = Math.min(120, Math.round(height / 4));
    const before = view?.scrolls ?? 0;
    // Chrome does not deliver wheel input to a tab the user is not looking at
    // (the CDP call never returns), so background tabs scroll from the page.
    let tab = null;
    try { tab = await ctx.race(Promise.resolve(this.api.tabs.get(ctx.tabId))); } catch { tab = null; }
    if (tab && tab.active === false) return this.#scrollInPage(ctx, direction, delta);
    const wheel = this.#input(ctx, [["Input.dispatchMouseEvent", { type: "mouseWheel", x, y, deltaX: 0, deltaY: delta }]]);
    const sent = await Promise.race([wheel, ctx.sleep(this.limits.scrollStill * 2).then(() => null)]);
    if (sent === null) { wheel.catch(() => {}); return this.#scrollInPage(ctx, direction, delta); }
    if (sent.dialog) return { direction };
    const started = Date.now(); // real time: Chrome scrolls in real time
    for (;;) {
      await ctx.sleep(50);
      let state;
      try { state = await this.#helper(ctx, "scrollState"); }
      catch (error) { if (error instanceof NavigatedError) return { direction }; throw error; }
      const elapsed = Date.now() - started;
      if (state?.scrolls > before && state.still >= this.limits.scrollQuiet) break; // moved and came to rest
      if (state?.scrolls === before && elapsed >= this.limits.scrollStill) break; // nothing will move
      if (elapsed >= this.limits.scrollMax) break;
    }
    return { direction };
  }

  // Scrolls the scrollable area under the middle of the viewport from inside the page.
  async #scrollInPage(ctx, direction, delta) {
    try { await this.#helper(ctx, "scrollPage", [delta]); }
    catch (error) { if (error instanceof NavigatedError) return { direction }; throw error; }
    return { direction };
  }

  async #navigate(ctx, url) {
    this.invalidate(ctx.tabId);
    const sent = await this.#input(ctx, [["Page.navigate", { url }]]);
    const failure = sent.result?.errorText;
    if (failure && failure !== "net::ERR_ABORTED") throw new Error(`The page could not be loaded (${clip(failure, 80)}).`);
    return { url };
  }

  async #back(ctx) {
    const history = await this.#send(ctx, "Page.getNavigationHistory", {});
    const index = history?.currentIndex ?? 0;
    const entry = history?.entries?.[index - 1];
    if (!entry) throw new Error("There is no earlier page in this tab's history.");
    if (!isWebUrl(entry.url)) throw new Error("The previous page is not an ordinary web page, so HeyMate will not go back to it.");
    this.invalidate(ctx.tabId);
    await this.#input(ctx, [["Page.navigateToHistoryEntry", { entryId: entry.id }]]);
    await ctx.sleep(this.limits.poll);
    return { back: true };
  }

  async #upload(ctx, ref, paths) {
    const target = await this.#target(ctx, ref, "upload");
    this.#sameDocument(ctx, target.page);
    const backendNodeId = target.page.targets.get(ref).backendId;
    await this.#send(ctx, "DOM.setFileInputFiles", { files: paths, backendNodeId });
    return { ref, files: paths.map((p) => p.split("/").pop()) };
  }

  async #waitFor(ctx, step) {
    const text = typeof step.text === "string" ? step.text.slice(0, 200) : "";
    const url = typeof step.url === "string" ? step.url.slice(0, 200) : "";
    const asked = Number(step.timeout);
    const ms = step.timeout == null || !Number.isFinite(asked) ? this.limits.waitDefault : Math.min(this.limits.waitMax, Math.max(this.limits.waitMin, asked));
    const until = Math.min(this.now() + ms, ctx.deadline - this.limits.margin - this.limits.settle / 4);
    for (;;) {
      ctx.check();
      if (this.dialogs.has(ctx.tabId)) throw new Error(`A page dialog opened while waiting on tab ${ctx.tabId}; answer the dialog first.`);
      let done = false;
      try {
        const tab = await ctx.race(Promise.resolve(this.api.tabs.get(ctx.tabId)));
        await this.#observe(ctx);
        const urlOk = !url || String(tab?.url ?? "").includes(url);
        done = urlOk && (!text || (await this.#helper(ctx, "hasText", [text])) === true);
      } catch (error) {
        if (!(error instanceof NavigatedError) && !(error instanceof DialogInterrupt)) throw error;
      }
      if (done) return { waited: true };
      if (this.now() >= until) {
        const what = text && url ? "text and address" : text ? "text" : "address";
        throw new Error(`Timed out waiting for the expected ${what}; read the page to see why before waiting again.`);
      }
      await ctx.sleep(Math.min(250, Math.max(20, until - this.now())));
    }
  }

  async #answer(ctx, accept, text) {
    if (!this.dialogs.has(ctx.tabId)) throw new Error(`No page dialog is open on tab ${ctx.tabId}; read the page instead.`);
    const params = { accept };
    if (typeof text === "string") params.promptText = text;
    await this.#send(ctx, "Page.handleJavaScriptDialog", params, { duringDialog: true });
    this.dialogs.delete(ctx.tabId);
    return { accepted: accept };
  }

  async #openNew(ctx, url, title) {
    const task = ctx.task, owner = task.owner, api = this.api;
    const home = this.homes.get(owner);
    let windowId;
    if (home?.windowId != null && api.windows?.get) {
      try { const w = await ctx.race(api.windows.get(home.windowId)); if (w && !w.incognito && (w.type ?? "normal") === "normal") windowId = w.id; }
      catch (error) { if (fatal(error)) throw error; }
    }
    if (windowId == null && api.windows?.getAll) {
      const all = await ctx.race(api.windows.getAll({ windowTypes: ["normal"] }));
      const w = (all ?? []).find((win) => !win.incognito && (win.type ?? "normal") === "normal");
      if (!w) throw new Error("There is no normal Chrome window to open a tab in; ask the user to open a normal Chrome window first.");
      windowId = w.id;
    }
    // Ownership is recorded the moment Chrome creates the tab, even if this operation has already given up.
    const created = Promise.resolve(api.tabs.create({ ...(windowId != null ? { windowId } : {}), url, active: false }));
    created.then((tab) => { if (Number.isInteger(tab?.id)) { this.ownedTabs.set(tab.id, owner); this.persist(); } }, () => {});
    const tab = await ctx.race(created);
    ctx.tabId = tab.id;
    this.active.set(tab.id, ctx);
    const groupId = await this.#group(ctx, tab, home, groupTitle(title));
    this.homes.set(owner, { windowId: tab.windowId ?? windowId, groupId });
    this.persist();
    return this.#queue(tab.id, async () => {
      await this.#claimTab(ctx, tab.id);
      await this.#attach(ctx);
      const out = { tabId: tab.id, steps: [{ operation: "open", url }] };
      await this.#settle(ctx);
      if (!ctx.task.stopped && !this.dialogs.has(tab.id)) {
        try { out.snapshot = await this.#settledSnapshot(ctx); }
        catch (error) {
          if (!(error instanceof Error) || fatal(error)) throw error;
          if (!(error instanceof DialogInterrupt)) out.snapshotError = error instanceof SoftLimit ? "the page did not finish reading in time" : error.message;
        }
      }
      return out;
    });
  }

  // Puts a new owned tab in the owner's group (the existing one if it is still there), titled, blue, expanded.
  async #group(ctx, tab, home, title) {
    const api = this.api;
    if (!api.tabs.group) return home?.groupId;
    let groupId = home?.groupId;
    if (groupId != null && api.tabGroups?.get) {
      try { const g = await ctx.race(api.tabGroups.get(groupId)); if (g.windowId !== tab.windowId) groupId = undefined; }
      catch (error) { if (fatal(error)) throw error; groupId = undefined; }
    }
    try {
      groupId = await ctx.race(api.tabs.group(groupId != null ? { tabIds: [tab.id], groupId } : { tabIds: [tab.id], createProperties: { windowId: tab.windowId } }));
    } catch (error) {
      if (fatal(error)) throw error;
      try { groupId = await ctx.race(api.tabs.group({ tabIds: [tab.id], createProperties: { windowId: tab.windowId } })); }
      catch (again) { if (fatal(again)) throw again; return undefined; }
    }
    try { await ctx.race(api.tabGroups?.update?.(groupId, { title, color: "blue", collapsed: false })); }
    catch (error) { if (fatal(error)) throw error; }
    return groupId;
  }

  // ----- raw command for the adapter's preview picture ---------------------------------------------------------

  async command(taskId, tabId, method, params = {}) {
    const task = this.tasks.get(taskId);
    if (!task) throw new Error("This browser task is not known; start the turn again.");
    if (task.stopped) throw new Error(stopMessage(task.stopped));
    if (!COMMAND_METHODS.has(method)) throw new Error("That browser command is not allowed.");
    const session = this.sessions.get(tabId);
    if (this.claims.get(tabId) !== taskId || session?.state !== "attached" || session.task !== taskId) throw new Error("The tab claim changed; read the page again.");
    const running = this.active.get(tabId);
    const ms = running && running.task === task ? Math.max(0, running.remaining()) : this.limits.op;
    const ctx = new Op(this, task, tabId, ms, { soft: true });
    try { return await this.#send(ctx, method, params, { duringDialog: true }); }
    catch (error) { throw new Error(error instanceof SoftLimit ? "The browser command timed out." : error?.message ?? String(error)); }
    finally { ctx.dispose(); }
  }

  // ----- downloads ------------------------------------------------------------------------------------------------

  async #download(ctx, url) {
    const api = this.api;
    if (!api.downloads?.download) throw new Error("Chrome downloads are not available.");
    const record = { url, task: ctx.task.id, owner: ctx.task.owner, at: this.now(), id: null };
    this.explicitDownloads = this.explicitDownloads.filter((r) => this.now() - r.at < 120000);
    this.explicitDownloads.push(record);
    const id = await ctx.race(Promise.resolve(api.downloads.download({ url, conflictAction: "uniquify" })));
    record.id = id;
    const capAt = ctx.deadline - this.limits.margin;
    for (;;) {
      const [item] = (await ctx.race(Promise.resolve(api.downloads.search({ id })))) ?? [];
      if (!item) throw new Error("The download disappeared from Chrome, so its completion is unknown; check Chrome's downloads.");
      const base = { id, state: item.state, filename: item.filename || "", bytes: item.bytesReceived ?? item.fileSize ?? 0, url: item.finalUrl || item.url || url };
      if (item.state === "interrupted") throw new Error(`Chrome reports the download failed (${clip(item.error || "unknown reason", 60)}).`);
      if (item.danger && !SAFE_DANGER.has(item.danger)) {
        return { ...base, downloaded: false, note: "Chrome is holding this file for its safety check; only the user can review and allow it in Chrome." };
      }
      if (item.state === "complete") return { ...base, downloaded: true };
      if (this.now() >= capAt) return { ...base, downloaded: false, note: "The download had not finished in time, so its completion is unverified." };
      await ctx.sleep(250);
    }
  }

  /** chrome.downloads.onCreated: remembered so two items for one address can be told apart. */
  downloadStarted(item) {
    try {
      if (!item || item.id == null) return;
      const now = this.now();
      this.recentItems = this.recentItems.filter((i) => now - i.at < 30000 && i.id !== item.id);
      this.recentItems.push({ id: item.id, url: item.url, finalUrl: item.finalUrl, at: now });
    } catch { /* never disturb Chrome's event */ }
  }

  /** Page.downloadWillBegin: counts only for a live task that sent input on this tab very recently. */
  downloadAnnounced(tabId, params = {}) {
    try {
      const now = this.now();
      this.announcements = this.announcements.filter((a) => now - a.at < 30000);
      const holder = this.claims.get(tabId);
      const task = holder && this.tasks.get(holder);
      if (!task || task.stopped || typeof params.url !== "string") return;
      const input = this.lastInput.get(tabId);
      if (!input || input.task !== task.id || now - input.at > this.limits.inputRecent) return;
      this.announcements.push({ tabId, url: params.url, name: params.suggestedFilename, task: task.id, owner: task.owner, at: now, item: null });
    } catch { /* never disturb event delivery */ }
  }

  /** onDeterminingFilename: the HeyMate/<owner>/ path for a download attributed to a live task, else undefined. */
  async filenameFor(item) {
    try {
      if (!item) return undefined;
      const started = Date.now();
      for (;;) {
        const verdict = this.#attribute(item);
        if (verdict === null) return undefined;
        if (verdict) return verdict;
        if (Date.now() - started >= this.limits.pairWait) return undefined;
        await delay(40);
      }
    } catch { return undefined; }
  }

  // A filename suggestion, null for "never", or undefined for "not yet known".
  #attribute(item) {
    const urls = [item.url, item.finalUrl].filter((u) => typeof u === "string" && u);
    const explicit = this.explicitDownloads.find((r) => (r.id != null && r.id === item.id) || urls.includes(r.url));
    if (explicit) return this.#live(explicit.task) ? this.#filing(explicit.owner, item, null) : null;
    const now = this.now();
    const others = this.recentItems.filter((i) => i.id !== item.id && now - i.at < 30000 && (urls.includes(i.url) || urls.includes(i.finalUrl)));
    const matches = this.announcements.filter((a) => urls.includes(a.url));
    if (matches.length > 1 || (matches.length === 1 && others.length)) return null;
    if (matches.length === 1) {
      const match = matches[0];
      if (match.item != null && match.item !== item.id) return null;
      if (!this.#live(match.task)) return null;
      match.item = item.id;
      return this.#filing(match.owner, item, match.name);
    }
    return undefined;
  }

  #filing(owner, item, suggested) {
    let name = String(item.filename ?? "").split(/[\\/]/).pop();
    if (!name) name = suggested || "";
    if (!name) { try { name = decodeURIComponent(new URL(item.finalUrl || item.url).pathname.split("/").pop() || ""); } catch { name = ""; } }
    return { filename: downloadPath(owner, name), conflictAction: "uniquify" };
  }

  // ----- events from the adapter ---------------------------------------------------------------------------------

  /** A new document (or address) in the tab: every ref and helper of the old one is gone for good. */
  invalidate(tabId) {
    if (!Number.isInteger(tabId)) return;
    this.generations.set(tabId, this.#generation(tabId) + 1);
    this.pages.delete(tabId);
  }

  /** Page.javascriptDialogOpening: record it and release any input waiting on it. */
  dialogOpened(tabId, params = {}) {
    if (!Number.isInteger(tabId)) return;
    this.dialogs.set(tabId, { type: params.type, message: clip(params.message ?? "", 300), defaultPrompt: params.defaultPrompt, url: params.url });
    for (const waiter of [...(this.dialogWaiters.get(tabId) ?? [])]) { try { waiter(); } catch { /* keep going */ } }
  }

  dialogClosed(tabId) { if (Number.isInteger(tabId)) this.dialogs.delete(tabId); }

  /** Network.* events: track in-flight state-changing requests. Never throws. */
  network(tabId, method, params) {
    try {
      const id = params?.requestId;
      if (id == null) return;
      let set = this.writes.get(tabId);
      if (method === "Network.requestWillBeSent") {
        const verb = String(params.request?.method ?? "GET").toUpperCase();
        if (READ_ONLY_METHODS.has(verb)) { set?.delete(id); return; }
        if (!set) { set = new Set(); this.writes.set(tabId, set); }
        if (set.size < 200) set.add(id);
      } else if (method === "Network.loadingFinished" || method === "Network.loadingFailed") {
        set?.delete(id);
      }
    } catch { /* never disturb event delivery */ }
  }

  /** Number of state-changing requests still in flight on the tab. */
  writesInFlight(tabId) { return this.writes.get(tabId)?.size ?? 0; }

  /** chrome.debugger.onDetach: the session is gone; the holding task stops. */
  detached(tabId, reason) {
    if (!Number.isInteger(tabId)) return;
    const session = this.sessions.get(tabId);
    this.sessions.delete(tabId);
    if (session) session.gone = true;
    this.quarantine.delete(tabId);
    this.dialogs.delete(tabId);
    this.invalidate(tabId);
    const holder = this.claims.get(tabId);
    const task = holder && this.tasks.get(holder);
    const why = reason === "canceled_by_user" ? "the user cancelled it" : reason === "target_closed" ? "the tab closed" : clip(reason || "unknown reason", 60);
    if (task && !task.stopped) this.#halt(task, `Chrome's debugger was detached from tab ${tabId}: ${why}`);
  }

  /** chrome.tabs.onRemoved: forget everything about the tab. */
  removed(tabId) {
    if (!Number.isInteger(tabId)) return;
    const holder = this.claims.get(tabId);
    if (holder) { this.claims.delete(tabId); this.tasks.get(holder)?.claimed.delete(tabId); }
    this.invalidate(tabId);
    this.pages.delete(tabId);
    this.sessions.delete(tabId);
    this.quarantine.delete(tabId);
    this.dialogs.delete(tabId);
    this.dialogWaiters.delete(tabId);
    this.writes.delete(tabId);
    this.inputs.delete(tabId);
    this.lastInput.delete(tabId);
    const owned = this.ownedTabs.has(tabId) || this.kept.has(tabId);
    this.#forget(tabId);
    if (owned) this.persist();
  }
}
