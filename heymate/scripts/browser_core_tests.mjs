// Engine unit tests: mate-core.mjs against a stand-in chrome API (no browser).
import assert from "node:assert/strict";
import test from "node:test";
import { BrowserBridge, snapshotLines, normalizeUrl, groupTitle, ownerSlug, downloadPath, parseKey } from "../browser/extension/mate-core.mjs";

const tick = (ms = 0) => new Promise((r) => setTimeout(r, ms));
const deferred = () => { let resolve, reject; const promise = new Promise((a, b) => { resolve = a; reject = b; }); return { promise, resolve, reject }; };

// AX nodes for a small form page.
function formTree() {
  return [
    { nodeId: "1", role: { value: "RootWebArea" }, name: { value: "Form" }, childIds: ["2", "3", "4", "5", "6"], backendDOMNodeId: 1, properties: [{ name: "focusable", value: { value: true } }] },
    { nodeId: "2", parentId: "1", role: { value: "heading" }, name: { value: "Welcome" }, childIds: ["7"], backendDOMNodeId: 2 },
    { nodeId: "7", parentId: "2", role: { value: "StaticText" }, name: { value: "Welcome" }, childIds: ["8"] },
    { nodeId: "8", parentId: "7", role: { value: "InlineTextBox" }, name: { value: "Welcome" } },
    { nodeId: "3", parentId: "1", role: { value: "textbox" }, name: { value: "Name" }, backendDOMNodeId: 10, properties: [{ name: "focusable", value: { value: true } }, { name: "editable", value: { value: "plaintext" } }] },
    { nodeId: "4", parentId: "1", role: { value: "button" }, name: { value: "Save" }, backendDOMNodeId: 11, properties: [{ name: "focusable", value: { value: true } }] },
    { nodeId: "5", parentId: "1", role: { value: "StaticText" }, name: { value: "Hello   world" } },
    { nodeId: "6", parentId: "1", role: { value: "group" }, name: { value: "Old options" }, properties: [{ name: "disabled", value: { value: true } }] },
    { nodeId: "9", parentId: "1", ignored: true, role: { value: "generic" } },
  ];
}

// A stand-in chrome namespace. Debugger commands answer from `page` (per tab) unless `hook` intercepts them.
function fakeChrome() {
  const calls = [];
  const tabs = new Map();
  const groups = new Map();
  let nextTab = 100, nextGroup = 1, nextCtx = 1;
  const attached = new Set();
  const page = (tabId) => tabs.get(tabId).page;
  const c = {
    calls, records: tabs, groups, attached, hook: null, attachHook: null, detachHook: null, downloadsList: new Map(),
    addTab(props = {}) {
      const id = props.id ?? nextTab++;
      tabs.set(id, { id, windowId: 1, url: "https://example.com/", title: "Example", active: false, incognito: false, groupId: -1, status: "complete",
        ...props, page: { ax: formTree(), status: { ready: "complete", quiet: 1000, events: [] }, inspect: { ok: true, x: 50, y: 60 }, hasText: false, ...(props.page ?? {}) } });
      return id;
    },
    tabs: {
      get: async (id) => { const t = tabs.get(id); if (!t) throw new Error(`No tab with id: ${id}.`); const { page: _p, ...rest } = t; return rest; },
      query: async () => [...tabs.values()].map(({ page: _p, ...rest }) => rest),
      create: async ({ windowId, url, active }) => { const id = c.addTab({ windowId, url, active }); return c.tabs.get(id); },
      remove: async (id) => { if (!tabs.delete(id)) throw new Error(`No tab with id: ${id}.`); calls.push(["remove", id]); },
      group: async ({ tabIds, groupId, createProperties }) => { const g = groupId ?? nextGroup++; if (!groups.has(g)) groups.set(g, { id: g, windowId: createProperties?.windowId ?? 1 }); for (const id of tabIds) tabs.get(id).groupId = g; return g; },
    },
    tabGroups: {
      get: async (g) => { if (!groups.has(g)) throw new Error("No group"); return groups.get(g); },
      update: async (g, props) => { Object.assign(groups.get(g), props); return groups.get(g); },
    },
    windows: {
      get: async (id) => ({ id, type: "normal", incognito: false }),
      getAll: async () => [{ id: 1, type: "normal", incognito: false }],
      getLastFocused: async () => ({ id: 1 }),
    },
    debugger: {
      attach: async ({ tabId }) => { calls.push(["attach", tabId]); if (c.attachHook) await c.attachHook(tabId); attached.add(tabId); },
      detach: async ({ tabId }) => { calls.push(["detach", tabId]); if (c.detachHook) await c.detachHook(tabId); if (!attached.delete(tabId)) throw new Error("Debugger is not attached to the tab"); },
      sendCommand: async ({ tabId }, method, params = {}) => {
        calls.push([method, tabId, params]);
        if (c.hook) { const out = await c.hook(tabId, method, params); if (out !== undefined) return out; }
        const p = page(tabId);
        switch (method) {
          case "Page.getFrameTree": return { frameTree: { frame: { id: `F${tabId}` } } };
          case "Page.createIsolatedWorld": return { executionContextId: nextCtx++ };
          case "Accessibility.getFullAXTree": return { nodes: p.ax };
          case "DOM.resolveNode": return { object: { objectId: `obj-${params.backendNodeId}` } };
          case "DOM.describeNode": return { node: { localName: "input", attributes: ["type", p.passwordIds?.includes(params.backendNodeId) ? "password" : "text"] } };
          case "Page.navigate": return { frameId: `F${tabId}`, loaderId: "L" };
          case "Page.getNavigationHistory": return p.history ?? { currentIndex: 1, entries: [{ id: 1, url: "https://example.com/a" }, { id: 2, url: "https://example.com/b" }] };
          case "Runtime.callFunctionOn": {
            const name = params.arguments?.[0]?.value;
            if (typeof name !== "string") return { result: { value: true } }; // helper install
            const args = params.arguments?.[1]?.value ?? [];
            if (name === "status") { const s = { ...p.status, events: p.status.events.splice(0) }; return { result: { value: s } }; }
            if (name === "inspect") return { result: { value: typeof p.inspect === "function" ? p.inspect(params.objectId, args[0]) : p.inspect } };
            if (name === "hasText") return { result: { value: typeof p.hasText === "function" ? p.hasText(args[0]) : p.hasText } };
            if (name === "focusedSecret") return { result: { value: !!p.focusedSecret } };
            if (name === "viewport") return { result: { value: { width: 800, height: 600, scrolls: p.scrolls ?? 0 } } };
            if (name === "scrollState") return { result: { value: { scrolls: p.scrolls ?? 0, still: 1000 } } };
            if (name === "extract") return { result: { value: { text: "Bottom", links: [{ text: "Next", url: "https://example.com/next" }], tables: [[["Item", "Price"], ["Tea", "3"]]] } } };
            return { result: { value: true } };
          }
          default: return {};
        }
      },
    },
    downloads: {
      download: async ({ url }) => { const id = 500 + c.downloadsList.size; c.downloadsList.set(id, { id, url, state: "complete", danger: "safe", filename: "/d/file.csv", bytesReceived: 3, ...(c.nextDownload ?? {}) }); return id; },
      search: async ({ id }) => (c.downloadsList.has(id) ? [c.downloadsList.get(id)] : []),
    },
  };
  return c;
}

function memoryStore(initial = null) {
  const store = { value: initial, saves: [], load: async () => store.value, save: async (v) => { store.value = JSON.parse(JSON.stringify(v)); store.saves.push(store.value); } };
  return store;
}

function engine(chrome, options = {}) {
  const bridge = new BrowserBridge(chrome, undefined, { store: memoryStore(), ...options, limits: { glide: 0, quiet: 0, poll: 5, cleanupWait: 50, pairWait: 120, ...(options.limits ?? {}) } });
  bridge.cursor = true;
  return bridge;
}

let taskSeq = 0;
const req = (owner, operation, fields = {}, task) => ({ task: task ?? `t${++taskSeq}`, owner, groupTitle: "HeyMate", cursorColor: "#3380FF", operation, ...fields });

test("address validation", () => {
  assert.equal(normalizeUrl("https://example.com"), "https://example.com/");
  assert.equal(normalizeUrl("http://example.com/a?b=1"), "http://example.com/a?b=1");
  assert.throws(() => normalizeUrl("https://user:pw@example.com/"), /credentials/);
  assert.throws(() => normalizeUrl("file:///etc/passwd"), /HTTP\(S\)/);
  assert.throws(() => normalizeUrl("javascript:alert(1)"), /HTTP\(S\)/);
  assert.throws(() => normalizeUrl("example.com"), /HTTP\(S\)/);
});

test("group titles", () => {
  assert.equal(groupTitle(""), "HeyMate");
  assert.equal(groupTitle("  a \n  b "), "a b");
  const t = groupTitle("x".repeat(33));
  assert.equal(t, `${"x".repeat(31)}…`);
  assert.equal([...t].length, 32);
});

test("download slugs and filing", () => {
  assert.equal(downloadPath("Weekly groceries", "list.csv"), "HeyMate/weekly-groceries/list.csv");
  assert.equal(downloadPath("heymate", "report.csv"), "HeyMate/heymate/report.csv");
  assert.equal(ownerSlug("Café menu"), "cafe-menu");
  assert.equal(ownerSlug("---"), "task");
  assert.equal(downloadPath("a", ""), "HeyMate/a/download");
  assert.equal(downloadPath("a", "x\u0001y.txt"), "HeyMate/a/x_y.txt");
});

test("key parsing", () => {
  assert.equal(parseKey("Enter").text, "\r");
  assert.equal(parseKey("Control+Shift+k").modifiers, 10);
  assert.equal(parseKey("a").text, "a");
  assert.equal(parseKey("Meta+a").text, undefined);
  assert.equal(parseKey("Esc").key, "Escape");
  assert.throws(() => parseKey("F13"), /Unsupported key/);
  assert.throws(() => parseKey("Hyper+a"), /Unknown modifier/);
});

test("stopped task refuses tabs with its reason; end with tidy still succeeds", async () => {
  const chrome = fakeChrome();
  const bridge = engine(chrome);
  await bridge.execute(req("A", "tabs", {}, "s1"));
  await bridge.stop("the connection to the HeyMate app dropped");
  await assert.rejects(bridge.execute(req("A", "tabs", {}, "s1")), /stopped for this turn.*connection to the HeyMate app dropped/);
  assert.deepEqual(await bridge.execute(req("A", "end", { tidy: true }, "s1")), { closed: [] });
  // A never-seen task's end is accepted too.
  assert.deepEqual(await bridge.execute(req("A", "end", { tidy: true }, "never")), { closed: [] });
});

test("task and owner checks", async () => {
  const bridge = engine(fakeChrome());
  await assert.rejects(bridge.execute({ owner: "A", operation: "tabs" }), /no task/);
  await assert.rejects(bridge.execute({ task: "x", owner: "", operation: "tabs" }), /invalid owner/);
  await bridge.execute(req("A", "tabs", {}, "own"));
  await assert.rejects(bridge.execute(req("B", "tabs", {}, "own")), /another mate/);
});

test("ownership persists and restores, dropping closed tabs", async () => {
  const chrome = fakeChrome();
  const store = memoryStore();
  const bridge = engine(chrome, { store });
  const opened = await bridge.execute(req("A", "open", { url: "https://example.com/" }, "p1"));
  await bridge.execute(req("A", "keep", { tabId: opened.tabId, why: "result" }, "p1"));
  const gone = chrome.addTab();
  bridge.ownedTabs.set(gone, "A"); await bridge.persist();
  chrome.records.delete(gone);
  const restored = engine(chrome, { store });
  await restored.restore();
  assert.equal(restored.ownedTabs.get(opened.tabId), "A");
  assert.equal(restored.ownedTabs.has(gone), false);
  assert.equal(restored.kept.get(opened.tabId), "result");
  assert.equal(restored.homes.get("A").groupId, bridge.homes.get("A").groupId);
  assert.ok(Array.isArray(store.value.owned) && Array.isArray(store.value.homes) && Array.isArray(store.value.kept));
});

test("open creates a background owned tab in a titled blue group and returns the settled page", async () => {
  const chrome = fakeChrome();
  const bridge = engine(chrome);
  const out = await bridge.execute(req("A", "open", { url: "https://example.com", groupTitle: "  Weekly  shop " }, "o1"));
  const tab = chrome.records.get(out.tabId);
  assert.equal(tab.active, false);
  assert.equal(bridge.ownedTabs.get(out.tabId), "A");
  const group = chrome.groups.get(tab.groupId);
  assert.deepEqual([group.title, group.color, group.collapsed], ["Weekly shop", "blue", false]);
  assert.equal(out.snapshot.title, "Example");
  assert.ok(out.snapshot.nodes.some((n) => n.role === "textbox" && n.editable && n.ref));
  for (const d of ["Page", "DOM", "Runtime", "Accessibility", "Network"]) assert.ok(chrome.calls.some((c) => c[0] === `${d}.enable`));
});

test("snapshot conversion: lines, disabled marks, refs stable per document and distinct across tabs", async () => {
  const chrome = fakeChrome();
  const bridge = engine(chrome);
  const t1 = chrome.addTab(), t2 = chrome.addTab();
  const a = await bridge.execute(req("A", "snapshot", { tabId: t1 }, "r1"));
  const b = await bridge.execute(req("A", "snapshot", { tabId: t1 }, "r1"));
  const c = await bridge.execute(req("A", "snapshot", { tabId: t2 }, "r1"));
  const lines = snapshotLines(a);
  assert.deepEqual(lines, ["heading: Welcome", "text: Hello world", "group: Old options (disabled)"]);
  const refs = (s) => s.nodes.filter((n) => n.ref).map((n) => n.ref);
  assert.deepEqual(refs(a), refs(b));
  assert.equal(refs(a).length, 2);
  assert.ok(refs(c).every((r) => !refs(a).includes(r)));
  // After a navigation the old refs are stale for good.
  bridge.invalidate(t1);
  const out = await bridge.execute(req("A", "click", { tabId: t1, ref: refs(a)[1] }, "r1"));
  assert.match(out.error, /Unknown.*stale/);
  const d = await bridge.execute(req("A", "snapshot", { tabId: t1 }, "r1"));
  assert.ok(refs(d).every((r) => !refs(a).includes(r)));
});

test("password inputs are marked secret", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab({ page: { passwordIds: [10] } });
  const bridge = engine(chrome);
  const s = await bridge.execute(req("A", "snapshot", { tabId: t }));
  assert.equal(s.nodes.find((n) => n.role === "textbox").secret, true);
});

test("click sends real mouse input; fill inserts text; press sends keys", async () => {
  const chrome = fakeChrome();
  const bridge = engine(chrome);
  const t = chrome.addTab();
  const s = await bridge.execute(req("A", "snapshot", { tabId: t }, "c1"));
  const [box, button] = s.nodes.filter((n) => n.ref).map((n) => n.ref);
  const click = await bridge.execute(req("A", "click", { tabId: t, ref: button }, "c1"));
  assert.equal(click.error, undefined);
  assert.ok(click.snapshot);
  const mouse = chrome.calls.filter((c) => c[0] === "Input.dispatchMouseEvent").map((c) => c[2].type);
  assert.deepEqual(mouse, ["mouseMoved", "mousePressed", "mouseReleased"]);
  const typed = await bridge.execute(req("A", "batch", { tabId: t, steps: [{ operation: "fill", ref: box, text: "hi" }, { operation: "press", key: "Enter" }] }, "c1"));
  assert.equal(typed.error, undefined);
  assert.deepEqual(typed.steps.map((x) => x.operation), ["fill", "press"]);
  assert.ok(chrome.calls.some((c) => c[0] === "Input.insertText" && c[2].text === "hi"));
  assert.ok(chrome.calls.some((c) => c[0] === "Input.dispatchKeyEvent" && c[2].key === "Enter" && c[2].text === "\r"));
  await assert.rejects(bridge.execute(req("A", "batch", { tabId: t, steps: [] }, "c1")), /1 to 20/);
});

test("target refusals: password, disabled, covered, not editable", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab();
  const bridge = engine(chrome);
  const s = await bridge.execute(req("A", "snapshot", { tabId: t }, "f1"));
  const [, button] = s.nodes.filter((n) => n.ref).map((n) => n.ref);
  const set = (v) => { tabsPage(chrome, t).inspect = v; };
  set({ ok: false, reason: "password" });
  assert.match((await bridge.execute(req("A", "click", { tabId: t, ref: button }, "f1"))).error, /Password.*user/);
  set({ ok: false, reason: "disabled" });
  assert.match((await bridge.execute(req("A", "click", { tabId: t, ref: button }, "f1"))).error, /disabled/);
  set({ ok: false, reason: "covered", by: "div “Cookies”" });
  assert.match((await bridge.execute(req("A", "click", { tabId: t, ref: button }, "f1"))).error, /covered.*close the covering control/);
  set({ ok: false, reason: "notEditable" });
  assert.match((await bridge.execute(req("A", "fill", { tabId: t, ref: button, text: "x" }, "f1"))).error, /not editable/);
  set({ ok: true, x: 1, y: 1 });
  tabsPage(chrome, t).focusedSecret = true;
  assert.match((await bridge.execute(req("A", "press", { tabId: t, key: "a" }, "f1"))).error, /Password/);
  assert.equal((await bridge.execute(req("A", "press", { tabId: t, key: "Tab" }, "f1"))).error, undefined);
});

// The fake keeps page state on the internal tab record.
const chromeTabRecord = (chrome, tabId) => chrome.records.get(tabId);
const tabsPage = (chrome, tabId) => chromeTabRecord(chrome, tabId).page;

test("dialogs: input resolves when a dialog opens; other actions refused; dialog answers it", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab();
  const bridge = engine(chrome);
  const s = await bridge.execute(req("A", "snapshot", { tabId: t }, "d1"));
  const button = s.nodes.filter((n) => n.ref)[1].ref;
  chrome.hook = (tabId, method, params) => {
    if (method === "Input.dispatchMouseEvent" && params.type === "mousePressed") {
      setTimeout(() => bridge.dialogOpened(tabId, { type: "confirm", message: "Sure?" }), 5);
      return new Promise(() => {}); // Chrome withholds the reply while the dialog is open
    }
    if (method === "Page.handleJavaScriptDialog") return {};
  };
  const click = await bridge.execute(req("A", "click", { tabId: t, ref: button }, "d1"));
  assert.equal(click.error, undefined);
  assert.equal(click.snapshot, undefined);
  const press = await bridge.execute(req("A", "press", { tabId: t, key: "Enter" }, "d1"));
  assert.match(press.error, /dialog is open.*answered/);
  await assert.rejects(bridge.execute(req("A", "snapshot", { tabId: t }, "d1")), /dialog/);
  await assert.rejects(bridge.execute(req("A", "dialog", { tabId: t, accept: "yes" }, "d1")), /explicit choice/);
  chrome.hook = null;
  const answered = await bridge.execute(req("A", "dialog", { tabId: t, accept: true }, "d1"));
  assert.equal(answered.error, undefined);
  assert.ok(answered.snapshot);
  assert.ok(chrome.calls.some((c) => c[0] === "Page.handleJavaScriptDialog" && c[2].accept === true));
  const none = await bridge.execute(req("A", "dialog", { tabId: t, accept: false }, "d1"));
  assert.match(none.error, /No page dialog is open/);
});

test("user takeover stops the turn with 'took control'", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab();
  const bridge = engine(chrome);
  await bridge.execute(req("A", "snapshot", { tabId: t }, "u1"));
  tabsPage(chrome, t).status.events.push({ type: "mousedown", at: Date.now() + 5000 });
  await assert.rejects(bridge.execute(req("A", "snapshot", { tabId: t }, "u1")), /took control/);
  await assert.rejects(bridge.execute(req("A", "tabs", {}, "u1")), /took control/);
  await bridge.execute(req("A", "end", { tidy: true }, "u1"));
  await tick(5);
  assert.ok(await bridge.execute(req("A", "snapshot", { tabId: t }, "u2")));
});

test("wait_for succeeds when text appears and times out otherwise", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab();
  const bridge = engine(chrome);
  let calls = 0;
  tabsPage(chrome, t).hasText = () => ++calls > 2;
  const ok = await bridge.execute(req("A", "wait_for", { tabId: t, text: "Done" }, "w1"));
  assert.equal(ok.error, undefined);
  tabsPage(chrome, t).hasText = false;
  const late = await bridge.execute(req("A", "wait_for", { tabId: t, text: "Never", timeout: 300 }, "w1"));
  assert.match(late.error, /Timed out waiting for the expected text/);
  await assert.rejects(bridge.execute(req("A", "wait_for", { tabId: t }, "w1")), /needs text or url/);
});

test("stalled debugger read times out, cleans up, and a fresh task works", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab();
  const bridge = engine(chrome, { limits: { op: 150 } });
  chrome.hook = (tabId, method) => (method === "Accessibility.getFullAXTree" ? new Promise(() => {}) : undefined);
  await assert.rejects(bridge.execute(req("A", "snapshot", { tabId: t }, "x1")), /timed out.*unknown/);
  await tick(20);
  assert.equal(bridge.queues.has(t), false);
  assert.equal(bridge.claims.has(t), false);
  assert.equal(bridge.pages.has(t), false);
  assert.ok(chrome.calls.some((c) => c[0] === "detach" && c[1] === t));
  await assert.rejects(bridge.execute(req("A", "snapshot", { tabId: t }, "x1")), /stopped for this turn.*timed out/);
  await bridge.execute(req("A", "end", { tidy: true }, "x1"));
  chrome.hook = null;
  const s = await bridge.execute(req("A", "snapshot", { tabId: t }, "x2"));
  assert.ok(s.nodes.length);
});

test("a timed-out input step is sent once and later steps never run", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab();
  const bridge = engine(chrome, { limits: { batch: 400, stepReserve: 0, margin: 0 } });
  const s = await bridge.execute(req("A", "snapshot", { tabId: t }, "i1"));
  const button = s.nodes.filter((n) => n.ref)[1].ref;
  const late = deferred();
  chrome.hook = (tabId, method, params) => (method === "Input.dispatchMouseEvent" && params.type === "mousePressed" ? late.promise : undefined);
  await assert.rejects(bridge.execute(req("A", "batch", { tabId: t, steps: [{ operation: "click", ref: button }, { operation: "press", key: "Enter" }] }, "i1")), /timed out.*unknown/);
  late.resolve({});
  await tick(50);
  assert.equal(chrome.calls.filter((c) => c[0] === "Input.dispatchMouseEvent" && c[2].type === "mousePressed").length, 1);
  assert.equal(chrome.calls.filter((c) => c[0] === "Input.dispatchMouseEvent" && c[2].type === "mouseReleased").length, 0);
  assert.equal(chrome.calls.filter((c) => c[0] === "Input.dispatchKeyEvent").length, 0);
});

test("pending detach quarantines the tab until it finishes", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab();
  const bridge = engine(chrome, { limits: { op: 150 } });
  const detach = deferred();
  chrome.detachHook = () => detach.promise;
  chrome.hook = (tabId, method) => (method === "Accessibility.getFullAXTree" ? new Promise(() => {}) : undefined);
  await assert.rejects(bridge.execute(req("A", "snapshot", { tabId: t }, "q1")), /timed out/);
  chrome.hook = null;
  const attaches = chrome.calls.filter((c) => c[0] === "attach").length;
  await assert.rejects(bridge.execute(req("B", "snapshot", { tabId: t }, "q2")), /cleanup is pending/);
  assert.equal(chrome.calls.filter((c) => c[0] === "attach").length, attaches);
  detach.resolve();
  await tick(10);
  chrome.detachHook = null;
  assert.ok(await bridge.execute(req("B", "snapshot", { tabId: t }, "q3")));
});

test("a timed-out attach that completes later is detached and never enabled", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab();
  const bridge = engine(chrome, { limits: { op: 100 } });
  const attach = deferred();
  chrome.attachHook = () => attach.promise;
  await assert.rejects(bridge.execute(req("A", "snapshot", { tabId: t }, "a1")), /timed out/);
  assert.ok(bridge.quarantine.has(t));
  attach.resolve();
  await tick(20);
  assert.ok(chrome.calls.some((c) => c[0] === "detach" && c[1] === t));
  assert.equal(chrome.calls.some((c) => c[0] === "Page.enable"), false);
  assert.equal(bridge.quarantine.has(t), false);
});

test("a stale claim whose cleanup is pending cannot be replaced", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab();
  const bridge = engine(chrome);
  await bridge.execute(req("A", "tabs", {}, "old"));
  await bridge.end("old", false);
  bridge.claims.set(t, "old");
  bridge.quarantine.set(t, new Promise(() => {}));
  await assert.rejects(bridge.execute(req("A", "snapshot", { tabId: t }, "new")), /cleanup is pending/);
});

test("external detach stops the task without leaving quarantine", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab();
  const bridge = engine(chrome);
  await bridge.execute(req("A", "snapshot", { tabId: t }, "e1"));
  chrome.attached.delete(t);
  bridge.detached(t, "canceled_by_user");
  await assert.rejects(bridge.execute(req("A", "snapshot", { tabId: t }, "e1")), /debugger was detached/);
  await bridge.execute(req("A", "end", { tidy: false }, "e1"));
  assert.equal(bridge.quarantine.has(t), false);
  assert.ok(await bridge.execute(req("A", "snapshot", { tabId: t }, "e2")));
});

test("keeps last one turn and must be renewed", async () => {
  const chrome = fakeChrome();
  const store = memoryStore();
  const bridge = engine(chrome, { store });
  const k1 = (await bridge.execute(req("A", "open", { url: "https://example.com/1" }, "k1"))).tabId;
  const k2 = (await bridge.execute(req("A", "open", { url: "https://example.com/2" }, "k1"))).tabId;
  const other = (await bridge.execute(req("B", "open", { url: "https://example.com/3" }, "kb"))).tabId;
  await bridge.execute(req("B", "keep", { tabId: other, why: "result" }, "kb"));
  await bridge.execute(req("A", "keep", { tabId: k1, why: "result" }, "k1"));
  await bridge.execute(req("A", "keep", { tabId: k2, why: "waiting" }, "k1"));
  assert.deepEqual((await bridge.execute(req("A", "end", { tidy: true }, "k1"))).closed, []);
  // Turn two renews only k1.
  await bridge.execute(req("A", "tabs", {}, "k2"));
  assert.equal(bridge.kept.has(k1), false);
  assert.equal(bridge.kept.get(other), "result");
  await bridge.execute(req("A", "keep", { tabId: k1, why: "result" }, "k2"));
  assert.deepEqual(store.value.kept.filter(([id]) => id !== other), [[k1, "result"]]);
  assert.deepEqual((await bridge.execute(req("A", "end", { tidy: true }, "k2"))).closed, [k2]);
  assert.ok(chrome.records.has(k1) && chrome.records.has(other));
  // Restored keeps also expire on the next turn.
  const restored = engine(chrome, { store });
  await restored.restore();
  assert.equal(restored.kept.get(k1), "result");
  await restored.execute(req("A", "tabs", {}, "k3"));
  assert.equal(restored.kept.has(k1), false);
  await assert.rejects(bridge.execute(req("A", "keep", { tabId: other, why: "result" }, "k4")), /Only a tab/);
});

test("cross-owner refusals and tab list exclusions", async () => {
  const chrome = fakeChrome();
  const bridge = engine(chrome);
  const user = chrome.addTab({ url: "https://user.example/" });
  const internal = chrome.addTab({ url: "chrome://settings/" });
  const privateTab = chrome.addTab({ incognito: true });
  const bTab = (await bridge.execute(req("B", "open", { url: "https://b.example/" }, "xb"))).tabId;
  await assert.rejects(bridge.execute(req("A", "snapshot", { tabId: bTab }, "xa")), /another browser worker/);
  await assert.rejects(bridge.execute(req("A", "close", { tabId: user }, "xa")), /^Error: Only a tab/);
  await assert.rejects(bridge.execute(req("A", "snapshot", { tabId: internal }, "xa")), /not an ordinary web page/);
  await assert.rejects(bridge.execute(req("A", "snapshot", { tabId: privateTab }, "xa")), /private/);
  // A user tab claimed by another live task is unavailable and unlisted.
  await bridge.execute(req("C", "snapshot", { tabId: user }, "xc"));
  await assert.rejects(bridge.execute(req("A", "snapshot", { tabId: user }, "xa")), /another browser worker/);
  const ids = (await bridge.execute(req("A", "tabs", {}, "xa"))).tabs.map((t) => t.id);
  assert.ok(!ids.includes(bTab) && !ids.includes(user) && !ids.includes(internal) && !ids.includes(privateTab));
  const bList = (await bridge.execute(req("B", "tabs", {}, "xb"))).tabs;
  assert.ok(bList.some((t) => t.id === bTab && t.current === false));
});

test("tidy closes background tabs, keeps the front tab owned, hands back moved tabs", async () => {
  const chrome = fakeChrome();
  const bridge = engine(chrome);
  const ids = [];
  for (let i = 0; i < 3; i++) ids.push((await bridge.execute(req("A", "open", { url: `https://example.com/${i}` }, "y1"))).tabId);
  chromeTabRecord(chrome, ids[1]).active = true;
  chromeTabRecord(chrome, ids[2]).groupId = -1; // the user moved it out of the group
  const out = await bridge.execute(req("A", "end", { tidy: true }, "y1"));
  assert.deepEqual(out.closed, [ids[0]]);
  assert.equal(bridge.ownedTabs.get(ids[1]), "A");
  assert.equal(bridge.ownedTabs.has(ids[2]), false);
  assert.equal(chrome.groups.get(chromeTabRecord(chrome, ids[1]).groupId).collapsed, true);
  await assert.rejects(bridge.execute(req("B", "snapshot", { tabId: ids[1] }, "y2")), /another browser worker/);
});

test("explicit download outcomes", async () => {
  const chrome = fakeChrome();
  const bridge = engine(chrome);
  const done = await bridge.execute(req("A", "download", { url: "https://example.com/f.csv" }, "dl"));
  assert.equal(done.downloaded, true);
  assert.equal(done.url, "https://example.com/f.csv");
  chrome.nextDownload = { state: "in_progress", danger: "uncommon" };
  const held = await bridge.execute(req("A", "download", { url: "https://example.com/g.exe" }, "dl"));
  assert.equal(held.downloaded, false);
  assert.match(held.note, /only the user/);
  chrome.nextDownload = { state: "interrupted", error: "NETWORK_FAILED" };
  await assert.rejects(bridge.execute(req("A", "download", { url: "https://example.com/h" }, "dl")), /download failed/);
  await assert.rejects(bridge.execute(req("A", "download", { url: "ftp://x/" }, "dl")), /HTTP\(S\)/);
});

test("download attribution", async () => {
  const chrome = fakeChrome();
  let clock = 1_000_000;
  const bridge = engine(chrome, { now: () => clock });
  const t = chrome.addTab();
  await bridge.execute(req("Weekly groceries", "snapshot", { tabId: t }, "g1"));
  // The engine sent input just now.
  bridge.lastInput.set(t, { task: "g1", at: clock });
  bridge.downloadAnnounced(t, { url: "https://example.com/list.csv", suggestedFilename: "list.csv" });
  assert.deepEqual(await bridge.filenameFor({ id: 1, url: "https://example.com/list.csv", filename: "list.csv" }),
    { filename: "HeyMate/weekly-groceries/list.csv", conflictAction: "uniquify" });
  // Item before announcement.
  const pending = bridge.filenameFor({ id: 2, url: "https://example.com/b.csv", filename: "b.csv" });
  setTimeout(() => bridge.downloadAnnounced(t, { url: "https://example.com/b.csv" }), 20);
  assert.equal((await pending)?.filename, "HeyMate/weekly-groceries/b.csv");
  // A tab id on the item without an announcement is not trusted.
  assert.equal(await bridge.filenameFor({ id: 3, tabId: t, url: "https://example.com/c.csv", filename: "c.csv" }), undefined);
  // Two announcements for one address are ambiguous.
  bridge.downloadAnnounced(t, { url: "https://example.com/d.csv" });
  bridge.downloadAnnounced(t, { url: "https://example.com/d.csv" });
  assert.equal(await bridge.filenameFor({ id: 4, url: "https://example.com/d.csv" }), undefined);
  // Long after input: ignored.
  clock += 60_000;
  bridge.downloadAnnounced(t, { url: "https://example.com/e.csv" });
  assert.equal(await bridge.filenameFor({ id: 5, url: "https://example.com/e.csv" }), undefined);
  // Stopped task: ignored.
  bridge.lastInput.set(t, { task: "g1", at: clock });
  await bridge.end("g1", false);
  bridge.downloadAnnounced(t, { url: "https://example.com/f.csv" });
  assert.equal(await bridge.filenameFor({ id: 6, url: "https://example.com/f.csv" }), undefined);
  // Explicit downloads are attributed by URL.
  chrome.nextDownload = { state: "in_progress", danger: "safe" };
  const bridge2 = engine(chrome, { limits: { download: 3000, margin: 2900 } });
  const run = bridge2.execute(req("Café menu", "download", { url: "https://example.com/menu.pdf" }, "g2"));
  await tick(5);
  assert.equal((await bridge2.filenameFor({ id: 99, url: "https://example.com/menu.pdf", filename: "/Users/x/Downloads/menu.pdf" })).filename, "HeyMate/cafe-menu/menu.pdf");
  await run;
});

test("network observation tracks in-flight writes and never throws", () => {
  const bridge = engine(fakeChrome());
  bridge.network(5, "Network.requestWillBeSent", { requestId: "a", request: { method: "POST" } });
  bridge.network(5, "Network.requestWillBeSent", { requestId: "b", request: { method: "GET" } });
  assert.equal(bridge.writesInFlight(5), 1);
  bridge.network(5, "Network.loadingFinished", { requestId: "a" });
  assert.equal(bridge.writesInFlight(5), 0);
  bridge.network(5, "Network.requestWillBeSent", null);
});

test("command is limited to the claiming task and read-only methods", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab();
  const bridge = engine(chrome);
  await bridge.execute(req("A", "snapshot", { tabId: t }, "m1"));
  await bridge.execute(req("A", "tabs", {}, "m2"));
  assert.deepEqual(await bridge.command("m1", t, "Page.getLayoutMetrics"), {});
  await assert.rejects(bridge.command("m2", t, "Page.getLayoutMetrics"), /claim changed/);
  await assert.rejects(bridge.command("m1", t, "Runtime.evaluate", { expression: "1" }), /not allowed/);
});

test("extract and scroll and back", async () => {
  const chrome = fakeChrome();
  const t = chrome.addTab();
  const bridge = engine(chrome);
  const ex = await bridge.execute(req("A", "extract", { tabId: t }, "z1"));
  assert.deepEqual(ex.tables[0][1], ["Tea", "3"]);
  // A background tab gets no wheel input from Chrome, so it scrolls from inside the page.
  const sc = await bridge.execute(req("A", "scroll", { tabId: t, direction: "down" }, "z1"));
  assert.equal(sc.error, undefined);
  assert.ok(!chrome.calls.some((c) => c[0] === "Input.dispatchMouseEvent" && c[2].type === "mouseWheel"));
  assert.ok(chrome.calls.some((c) => c[0] === "Runtime.callFunctionOn" && c[2].arguments?.[0]?.value === "scrollPage" && c[2].arguments[1].value[0] === 480));
  // The tab the user is looking at gets a real wheel scroll.
  chromeTabRecord(chrome, t).active = true;
  const up = await bridge.execute(req("A", "scroll", { tabId: t, direction: "up" }, "z1"));
  assert.equal(up.error, undefined);
  assert.ok(chrome.calls.some((c) => c[0] === "Input.dispatchMouseEvent" && c[2].type === "mouseWheel" && c[2].deltaY === -480));
  const back = await bridge.execute(req("A", "back", { tabId: t }, "z1"));
  assert.equal(back.error, undefined);
  assert.ok(chrome.calls.some((c) => c[0] === "Page.navigateToHistoryEntry" && c[2].entryId === 1));
});
