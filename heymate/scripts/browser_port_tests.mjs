// Adapter tests: background.js runs in a sandbox (import line removed) with a stand-in chrome API. Most cases use a
// scripted engine to control timing; the event-wiring case also runs the real engine.
import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";
import crypto from "node:crypto";
import test from "node:test";
import { BrowserBridge as RealBridge, snapshotLines } from "../browser/extension/mate-core.mjs";

const SOURCE = fs.readFileSync(new URL("../browser/extension/background.js", import.meta.url), "utf8")
  .replace(/^import \{ BrowserBridge, snapshotLines \} from "\.\/mate-core\.mjs";$/m, "");
const plain = (v) => JSON.parse(JSON.stringify(v)); // sandbox objects have another realm's prototypes
const tick = (ms = 0) => new Promise((r) => setTimeout(r, ms));
const deferred = () => { let resolve, reject; const promise = new Promise((a, b) => { resolve = a; reject = b; }); return { promise, resolve, reject }; };

function event() {
  const listeners = [];
  return { listeners, addListener: (fn) => listeners.push(fn), emit: (...args) => listeners.map((fn) => fn(...args)) };
}

// Ports serialise messages, as Chrome does.
function makePort(name) {
  return { name, posted: [], onMessage: event(), onDisconnect: event(), postMessage(m) { this.posted.push(JSON.parse(JSON.stringify(m))); } };
}

// A scripted engine: execute() answers through `handler`, every call is recorded.
class FakeBridge {
  constructor(api, uuid, options) {
    this.options = options; this.ownedTabs = new Map(); this.kept = new Map(); this.homes = new Map();
    this.requests = []; this.calls = []; this.handler = async () => ({});
    FakeBridge.last = this;
  }
  async restore() {}
  async persist() {}
  execute(request) { this.requests.push(request); return this.handler(request); }
  async end(task, tidy, reason) { this.calls.push(["end", task, tidy, reason]); return this.endHook ? this.endHook(task) : { closed: [] }; }
  async stop(reason) { this.calls.push(["stop", reason]); }
  async claim(task, tabId) { this.calls.push(["claim", task, tabId]); }
  async command() { return {}; }
  invalidate(tabId) { this.calls.push(["invalidate", tabId]); }
  removed(tabId) { this.calls.push(["removed", tabId]); }
  downloadStarted(item) { this.calls.push(["downloadStarted", item]); }
  async filenameFor(item) { this.calls.push(["filenameFor", item]); await tick(5); return { filename: "HeyMate/a/x.csv", conflictAction: "uniquify" }; }
  dialogOpened(tabId, params) { this.calls.push(["dialogOpened", tabId, params]); }
  dialogClosed(tabId) { this.calls.push(["dialogClosed", tabId]); }
  downloadAnnounced(tabId, params) { this.calls.push(["downloadAnnounced", tabId, params]); }
  network(tabId, method) { this.calls.push(["network", tabId, method]); }
  detached(tabId, reason) { this.calls.push(["detached", tabId, reason]); }
}

function load(Bridge = FakeBridge, chromeOverrides = {}) {
  const ports = [];
  const tabs = new Map();
  const chrome = {
    runtime: { getManifest: () => ({ version: "0.6.1" }), connectNative: () => { const p = makePort("native"); ports.push(p); return p; },
      onInstalled: event(), onStartup: event(), onConnect: event(), reload() {}, lastError: undefined },
    storage: { session: { get: async () => ({}), set: async () => {} }, local: { get: async () => ({}), set: async () => {} } },
    alarms: { create() {}, onAlarm: event() },
    tabs: { onUpdated: event(), onRemoved: event(), updates: [],
      get: async (id) => { if (!tabs.has(id)) throw new Error(`No tab with id: ${id}.`); return tabs.get(id); },
      update: async (id, props) => { chrome.tabs.updates.push([id, props]); return tabs.get(id); } },
    windows: { updates: [], update: async (id, props) => { chrome.windows.updates.push([id, props]); } },
    downloads: { onCreated: event(), onDeterminingFilename: event() },
    debugger: { onEvent: event(), onDetach: event() },
    ...chromeOverrides,
  };
  const context = vm.createContext({ chrome, BrowserBridge: Bridge, snapshotLines, crypto, console, setTimeout, clearTimeout });
  vm.runInContext(SOURCE, context);
  const port = () => ports[ports.length - 1];
  return {
    chrome, tabs, ports, port, bridge: Bridge === FakeBridge ? FakeBridge.last : null,
    send: (message, p = port()) => Promise.all(p.onMessage.emit(message)),
    command: (fields, p = port()) => Promise.all(p.onMessage.emit({ type: "command", owner: "A", scope: "s1", groupTitle: "Mate A", ...fields })),
    result: (id, p = port()) => p.posted.find((m) => m.type === "result" && m.id === id),
  };
}

const snap = (tabId, extra = {}) => ({ tabId, url: "https://final.example/", title: "Final",
  nodes: [{ role: "heading", name: "Hi" }, { role: "textbox", name: "Name", ref: 7, editable: true }, { role: "button", name: "Go", ref: 8 }], ...extra });

test("popup status follows the native handshake", async () => {
  const h = load();
  const popup = makePort("heymate-popup-status");
  h.chrome.runtime.onConnect.emit(popup);
  assert.equal(popup.posted.at(-1).connected, false);
  await h.send({ type: "ready", selected: false });
  assert.equal(popup.posted.at(-1).connected, false);
  await h.send({ type: "ready", selected: true });
  assert.equal(popup.posted.at(-1).connected, true);
  assert.deepEqual(h.port().posted[0], { type: "hello", protocol: 5, version: "0.6.1" });
  h.port().onDisconnect.emit();
  assert.equal(popup.posted.at(-1).connected, false);
  const count = popup.posted.length;
  popup.onDisconnect.emit();
  h.chrome.alarms.onAlarm.emit({ name: "heymate-reconnect" });
  await h.send({ type: "ready", selected: true });
  assert.equal(popup.posted.length, count);
});

test("handoff keeps an unchanged owned tab; changed or foreign tabs are refused", async () => {
  const h = load();
  h.bridge.ownedTabs.set(5, "A");
  h.tabs.set(5, { id: 5, windowId: 2, url: "https://a.example/", incognito: false });
  h.bridge.handler = async (r) => (r.operation === "end" ? { closed: [] } : { kept: true, tabId: r.tabId });
  await h.command({ id: 1, op: "end", tabId: 5, expectedURL: "https://a.example/" });
  assert.deepEqual(h.result(1).result, { closed: [], handoffKept: true });
  assert.deepEqual(h.bridge.requests.map((r) => [r.operation, r.why]), [["keep", "waiting"], ["end", undefined]]);
  const before = h.bridge.requests.length;
  await h.command({ id: 2, op: "open_handoff", tabId: 5, expectedURL: "https://a.example/", scope: "s2" });
  assert.deepEqual(h.result(2).result, { shown: 5 });
  assert.equal(h.bridge.requests.length, before);
  assert.deepEqual(plain(h.chrome.windows.updates.at(-1)), [2, { focused: true }]);
  await h.command({ id: 3, op: "open_handoff", tabId: 5, expectedURL: "https://other.example/", scope: "s2" });
  assert.equal(h.result(3).ok, false);
  h.tabs.set(5, { id: 5, windowId: 2, url: "https://a.example/", pendingUrl: "https://next.example/" });
  await h.command({ id: 4, op: "open_handoff", tabId: 5, expectedURL: "https://a.example/", scope: "s2" });
  assert.equal(h.result(4).ok, false);
  await h.command({ id: 5, op: "open_handoff", tabId: 5, expectedURL: "https://a.example/", owner: "B", scope: "b" });
  assert.equal(h.result(5).ok, false);
  await h.command({ id: 6, op: "end", tabId: 5, expectedURL: "https://a.example/", scope: "s2" });
  assert.equal(h.result(6).result.handoffKept, false);
});

test("settled pages report the observed address, numeric refs and editable fields", async () => {
  const h = load();
  h.bridge.handler = async (r) => {
    if (r.operation === "batch") return { tabId: 3, steps: r.steps.map((s) => ({ operation: s.operation })), snapshot: snap(3) };
    return { tabId: 3, steps: [{ operation: r.operation }], snapshot: snap(3) };
  };
  await h.command({ id: 1, op: "navigate", tabId: 3, url: "https://requested.example/" });
  assert.equal(h.result(1).result.url, "https://final.example/");
  const ops = [["click", { ref: "8" }, "clicked", 8], ["type", { ref: 7, text: "x", submit: true }, "typed", 7], ["press", { key: "Enter" }, "pressed", "Enter"],
    ["scroll", { direction: "down" }, "scrolled", true], ["back", {}, "back", true], ["wait_for", { text: "Hi" }, "waited", true]];
  let id = 10;
  for (const [op, fields, key, value] of ops) {
    await h.command({ id: ++id, op, tabId: 3, ...fields });
    const result = h.result(id).result;
    assert.equal(result.tabId, 3, op);
    assert.equal(result[key], value, op);
    assert.deepEqual(result.elements[0], { ref: 7, role: "textbox", name: "Name", editable: true });
    assert.equal(result.text, "heading: Hi");
  }
  const click = h.bridge.requests.find((r) => r.operation === "click");
  assert.equal(click.ref, 8);
  const type = h.bridge.requests.find((r) => r.operation === "batch");
  assert.deepEqual(plain(type.steps), [{ operation: "fill", ref: 7, text: "x" }, { operation: "press", key: "Enter" }]);
  assert.equal(h.bridge.requests[0].groupTitle, "Mate A");
});

test("tab discovery, opening and extraction keep their native reply shapes", async () => {
  const h = load();
  const url = "https://requested.example/";
  h.bridge.ownedTabs.set(1, "A");
  h.bridge.handler = async ({ operation }) => {
    if (operation === "tabs") {
      return { tabs: Array.from({ length: 61 }, (_, id) => ({ id, url, current: id === 1 })) };
    }
    if (operation === "open") return { tabId: 4, snapshot: snap(4) };
    return { text: "Extracted text", links: [], tables: [] };
  };

  await h.command({ id: 1, op: "tabs" });
  const { tabs } = h.result(1).result;
  assert.equal(tabs.length, 60);
  assert.deepEqual(tabs[0], { id: 0, title: "", url, owned: false, active: false });
  assert.deepEqual(tabs[1], { id: 1, title: "", url, owned: true, active: true });

  await h.command({ id: 2, op: "open", url, tabId: 1 });
  assert.equal(h.bridge.requests[1].tabId, undefined);
  assert.equal(h.result(2).result.tabId, 4);
  assert.equal(h.result(2).result.url, "https://final.example/");

  await h.command({ id: 3, op: "extract", tabId: 1 });
  assert.equal(h.bridge.requests[2].tabId, 1);
  assert.deepEqual(h.result(3).result, { tabId: 1, text: "Extracted text", links: [], tables: [], owned: true });
});

test("an action failure is an error even with a readable page", async () => {
  const h = load();
  h.bridge.handler = async (r) => (r.operation === "batch"
    ? { tabId: 3, steps: [{ operation: "fill" }, { operation: "press", error: "Enter failed" }], snapshot: snap(3) }
    : { tabId: 3, steps: [{ operation: "click", error: "Ref 8 is covered" }], error: "Ref 8 is covered", snapshot: snap(3) });
  await h.command({ id: 1, op: "click", tabId: 3, ref: 8 });
  assert.deepEqual([h.result(1).ok, h.result(1).error], [false, "Ref 8 is covered"]);
  await h.command({ id: 2, op: "type", tabId: 3, ref: 7, text: "x", submit: true });
  assert.deepEqual([h.result(2).ok, h.result(2).error], [false, "Enter failed"]);
  h.bridge.handler = async () => ({ tabId: 3, steps: [{ operation: "click" }], snapshotError: "boom" });
  await h.command({ id: 3, op: "click", tabId: 3, ref: 8 });
  assert.match(h.result(3).result.note, /could not be read.*boom/);
});

test("disconnect drops the in-flight reply and the next command uses a fresh task", async () => {
  const h = load();
  const slow = deferred();
  h.bridge.handler = (r) => (r.operation === "snapshot" && h.bridge.requests.length === 1 ? slow.promise : Promise.resolve(snap(3)));
  const old = h.port();
  const pending = h.command({ id: 1, op: "read", tabId: 3 });
  await tick();
  old.onDisconnect.emit();
  assert.ok(h.bridge.calls.some((c) => c[0] === "stop"));
  h.chrome.alarms.onAlarm.emit({ name: "heymate-reconnect" });
  const fresh = h.port();
  assert.notEqual(fresh, old);
  slow.resolve(snap(3));
  await pending;
  assert.equal(fresh.posted.some((m) => m.type === "result"), false);
  await h.command({ id: 2, op: "read", tabId: 3 }, fresh);
  assert.equal(h.result(2, fresh).ok, true);
  assert.notEqual(h.bridge.requests[1].task, h.bridge.requests[0].task);
});

test("end waits for the in-flight action; the next command gets a fresh task", async () => {
  const h = load();
  const slow = deferred();
  const order = [];
  h.bridge.handler = async (r) => { order.push(`start ${r.operation}`); if (r.operation === "click") await slow.promise; order.push(`done ${r.operation}`); return r.operation === "end" ? { closed: [] } : { tabId: 3, steps: [], snapshot: snap(3) }; };
  const a = h.command({ id: 1, op: "click", tabId: 3, ref: 8 });
  const b = h.command({ id: 2, op: "end" });
  await tick(5);
  assert.deepEqual(order, ["start click"]);
  slow.resolve();
  await Promise.all([a, b]);
  assert.deepEqual(order, ["start click", "done click", "start end", "done end"]);
  await h.command({ id: 3, op: "read", tabId: 3 });
  assert.notEqual(h.bridge.requests[2].task, h.bridge.requests[0].task);
});

test("owners run concurrently; one owner stays ordered on one task", async () => {
  const h = load();
  const slow = deferred();
  h.bridge.handler = async (r) => { if (r.owner === "A" && r.operation === "wait_for") await slow.promise; return { tabId: r.tabId, steps: [], snapshot: snap(r.tabId) }; };
  const a1 = h.command({ id: 1, op: "wait_for", tabId: 1, text: "x" });
  const a2 = h.command({ id: 2, op: "read", tabId: 1 });
  await h.command({ id: 3, op: "type", tabId: 2, ref: 7, text: "hi", owner: "B", scope: "b1", groupTitle: "Mate B" });
  assert.equal(h.result(3).ok, true);
  assert.equal(h.result(2), undefined);
  slow.resolve();
  await Promise.all([a1, a2]);
  const aTasks = h.bridge.requests.filter((r) => r.owner === "A").map((r) => r.task);
  assert.equal(new Set(aTasks).size, 1);
  assert.equal(h.bridge.requests.find((r) => r.owner === "B").groupTitle, "Mate B");
});

test("cancel blocks that owner and scope only; a new scope works", async () => {
  const h = load();
  const slow = deferred();
  h.bridge.handler = async (r) => { if (r.operation === "wait_for") await slow.promise; return { tabId: 1, steps: [], snapshot: snap(1) }; };
  const a1 = h.command({ id: 1, op: "wait_for", tabId: 1, text: "x" });
  const a2 = h.command({ id: 2, op: "read", tabId: 1 });
  await tick();
  await h.send({ type: "cancel", owner: "A", scope: "s1" });
  assert.ok(h.bridge.calls.some((c) => c[0] === "end" && c[2] === false));
  await h.command({ id: 3, op: "read", tabId: 2, owner: "B", scope: "b" });
  assert.equal(h.result(3).ok, true);
  slow.resolve();
  await Promise.all([a1, a2]);
  assert.match(h.result(2).error, /cancelled/);
  await h.command({ id: 4, op: "read", tabId: 1, scope: "s2" });
  assert.equal(h.result(4).ok, true);
});

test("a late end from a superseded scope is refused and leaves the replacement alone", async () => {
  const h = load();
  h.bridge.handler = async (r) => (r.operation === "end" ? { closed: [] } : snap(1));
  await h.command({ id: 1, op: "read", tabId: 1, scope: "s1" });
  await h.command({ id: 2, op: "read", tabId: 1, scope: "s2" });
  const ends = h.bridge.calls.filter((c) => c[0] === "end").length;
  await h.command({ id: 3, op: "end", scope: "s1" });
  assert.equal(h.result(3).ok, false);
  assert.equal(h.bridge.calls.filter((c) => c[0] === "end").length, ends);
  assert.equal(h.bridge.requests.filter((r) => r.operation === "end").length, 0);
});

test("cancel or disconnect during the previous turn's cleanup stops the queued command", async () => {
  for (const interrupt of ["cancel", "disconnect"]) {
    const h = load();
    h.bridge.handler = async () => snap(1);
    await h.command({ id: 1, op: "read", tabId: 1, scope: "s1" });
    const cleanup = deferred();
    h.bridge.endHook = () => cleanup.promise;
    const next = h.command({ id: 2, op: "read", tabId: 1, scope: "s2" });
    await tick();
    if (interrupt === "cancel") await h.send({ type: "cancel", owner: "A", scope: "s2" });
    else h.port().onDisconnect.emit();
    cleanup.resolve({ closed: [] });
    await next;
    assert.equal(h.bridge.requests.length, 1, interrupt);
  }
});

test("keep, upload, download and dialog route to the engine", async () => {
  const h = load();
  h.tabs.set(4, { id: 4, url: "https://up.example/form" });
  h.bridge.handler = async (r) => (["keep", "download"].includes(r.operation) ? { kept: true, tabId: r.tabId, downloaded: true } : { tabId: 4, steps: [], snapshot: snap(4) });
  await h.command({ id: 1, op: "keep", tabId: 4, why: "result" });
  await h.command({ id: 2, op: "upload", tabId: 4, ref: "7", paths: ["/tmp/a.txt"], expectedURL: "https://up.example/form" });
  await h.command({ id: 3, op: "upload", tabId: 4, ref: 7, paths: ["/tmp/a.txt"], expectedURL: "https://elsewhere.example/" });
  await h.command({ id: 4, op: "download", url: "https://example.com/f.csv" });
  await h.command({ id: 5, op: "dialog", tabId: 4, accept: false, text: "no" });
  const [keep, upload, download, dialog] = h.bridge.requests;
  assert.deepEqual([keep.operation, keep.tabId, keep.why], ["keep", 4, "result"]);
  assert.deepEqual([upload.operation, upload.ref, upload.paths], ["upload", 7, ["/tmp/a.txt"]]);
  assert.equal(h.result(2).result.uploaded[0], "a.txt");
  assert.match(h.result(3).error, /destination changed/);
  assert.deepEqual([download.operation, download.url], ["download", "https://example.com/f.csv"]);
  assert.deepEqual([dialog.operation, dialog.accept, dialog.text], ["dialog", false, "no"]);
  assert.equal(h.result(5).result.dialogAnswered, true);
});

test("download events reach the engine; the filename is suggested asynchronously", async () => {
  const h = load();
  h.chrome.downloads.onCreated.emit({ id: 1, url: "https://x/" });
  let suggested;
  const [keepOpen] = h.chrome.downloads.onDeterminingFilename.emit({ id: 1, url: "https://x/" }, (s) => { suggested = s && JSON.parse(JSON.stringify(s)); });
  assert.equal(keepOpen, true);
  assert.equal(suggested, undefined);
  await tick(20);
  assert.deepEqual(suggested, { filename: "HeyMate/a/x.csv", conflictAction: "uniquify" });
  assert.ok(h.bridge.calls.some((c) => c[0] === "downloadStarted"));
});

test("debugger events are wired to the engine", async () => {
  const h = load();
  const emit = (method, params, tabId = 9) => h.chrome.debugger.onEvent.emit({ tabId }, method, params);
  emit("Page.downloadWillBegin", { url: "https://x/f", guid: "g" });
  assert.deepEqual(h.bridge.calls.at(-1), ["downloadAnnounced", 9, { url: "https://x/f", guid: "g" }]);
  emit("Page.frameNavigated", { frame: { id: "main" } });
  emit("Page.frameNavigated", { frame: { id: "child", parentId: "main" } });
  emit("Page.navigatedWithinDocument", { frameId: "child" });
  emit("Page.navigatedWithinDocument", { frameId: "main" });
  assert.equal(h.bridge.calls.filter((c) => c[0] === "invalidate").length, 2);
  emit("Page.javascriptDialogOpening", { type: "alert", message: "hi" });
  emit("Page.javascriptDialogClosed", {});
  emit("Network.requestWillBeSent", { requestId: "1" });
  h.chrome.debugger.onDetach.emit({ tabId: 9 }, "canceled_by_user");
  const names = h.bridge.calls.map((c) => c[0]);
  for (const n of ["dialogOpened", "dialogClosed", "network", "detached"]) assert.ok(names.includes(n), n);
});

test("debugger events drive the real engine", async () => {
  const h = {};
  const bridge = vmBridge(h);
  bridge.generations.set(9, 0);
  h.chrome.debugger.onEvent.emit({ tabId: 9 }, "Page.frameNavigated", { frame: { id: "m" } });
  assert.equal(bridge.generations.get(9), 1);
  h.chrome.debugger.onEvent.emit({ tabId: 9 }, "Page.frameNavigated", { frame: { id: "c", parentId: "m" } });
  assert.equal(bridge.generations.get(9), 1);
  h.chrome.debugger.onEvent.emit({ tabId: 9 }, "Page.javascriptDialogOpening", { type: "confirm", message: "ok?" });
  assert.equal(bridge.dialogs.get(9).type, "confirm");
  h.chrome.debugger.onEvent.emit({ tabId: 9 }, "Page.javascriptDialogClosed", {});
  assert.equal(bridge.dialogs.has(9), false);
  // A detach stops the task holding the tab.
  await bridge.execute({ task: "t", owner: "A", operation: "tabs", cursorColor: "#3380FF" }).catch(() => {});
  bridge.claims.set(9, "t"); bridge.tasks.get("t").claimed.add(9);
  h.chrome.debugger.onDetach.emit({ tabId: 9 }, "canceled_by_user");
  assert.match(bridge.tasks.get("t").stopped, /detached/);
});

// The real engine instance the sandboxed adapter built.
function vmBridge(h) {
  let captured;
  const Spy = class extends RealBridge { constructor(...args) { super(...args); captured = this; } };
  Object.assign(h, load(Spy));
  h.chrome.tabs.query = async () => [];
  return captured;
}
