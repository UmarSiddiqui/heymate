// HeyMate's Chrome side. The app talks through the native host; mate-core.mjs does the work through Chrome's
// debugger: pages read as accessibility snapshots, clicks and keys sent as real input, tabs kept in a "HeyMate"
// group. This file only adapts HeyMate's requests to it and its results back. The model never sends JavaScript
// (the engine has no operation that runs JavaScript), and covering banners are never accepted for the user
// (no `dismiss`).

import { BrowserBridge, snapshotLines } from "./mate-core.mjs";

const HOST = "com.heymate.browser";
const OWNER = "heymate";
const GROUP_TITLE = "HeyMate";
const CURSOR = "#3380FF";
const RECONNECT_ALARM = "heymate-reconnect";
const STATUS_PORT = "heymate-popup-status";
const TAB_OWNERS_KEY = "heymate.tabOwners";

// Tab ownership outlives this worker (Chrome unloads it when the app disconnects), so keep it in session storage.
const tabOwners = {
  async load() {
    const saved = await chrome.storage.session.get(TAB_OWNERS_KEY);
    return saved[TAB_OWNERS_KEY] ?? null;
  },
  save(state) {
    return chrome.storage.session.set({ [TAB_OWNERS_KEY]: state });
  },
};
const bridge = new BrowserBridge(chrome, undefined, { store: tabOwners });
const restored = bridge.restore().then(async () => {
  // Legacy builds had one global owner. Leave those pages open as user tabs;
  // never assign historical tabs to an arbitrary new mate.
  let changed = false;
  for (const [id, owner] of bridge.ownedTabs) if (owner === OWNER) {
    bridge.ownedTabs.delete(id); bridge.kept?.delete(id); changed = true;
  }
  if (changed) { bridge.homes?.delete(OWNER); await bridge.persist?.(); }
});
bridge.cursor = true;

// Native capabilities bind lanes to mate/chat owners and turns. Each owner is
// ordered; different owners progress independently through the same profile.
const workers = new Map(), lanes = new Map(), cancelled = new Set(), latestScopes = new Map();
let port = null;
let connected = false;
const popups = new Set();
let barrier = Promise.resolve();

// What each mate is doing right now, for the toolbar popup: its group title, the last step and the page.
const activity = new Map();

function popupState() {
  return { connected, version: chrome.runtime.getManifest().version,
    activity: [...activity.values()].filter(entry => Date.now() - entry.at < 120000).sort((a, b) => b.at - a.at).slice(0, 4) };
}

function broadcast() {
  const state = popupState();
  for (const popup of popups) {
    try {
      popup.postMessage(state);
    } catch {
      popups.delete(popup);
    }
  }
}

function noteActivity(owner, message, result) {
  if (message.op === "end") { activity.delete(owner); broadcast(); return; }
  if (["tabs", "keep", "open_handoff"].includes(message.op)) return;
  const previous = activity.get(owner);
  let url = typeof result?.url === "string" && result.url ? result.url : (typeof message.url === "string" ? message.url : previous?.url);
  activity.set(owner, { title: String(message.groupTitle || GROUP_TITLE).replace(/^HeyMate · /, ""), op: message.op,
    url: url || "", at: Date.now() });
  broadcast();
}

function updateConnection(ready) {
  if (connected === ready) return;
  connected = ready;
  if (!ready) activity.clear();
  broadcast();
}

function connect() {
  if (port) return;
  try {
    port = chrome.runtime.connectNative(HOST);
  } catch (error) {
    port = null;
    return;
  }
  const connection = port;
  connection.onMessage.addListener(message => onMessage(message, connection));
  connection.onDisconnect.addListener(() => {
    // The helper exits whenever HeyMate quits or restarts; the alarm reconnects. Reading lastError marks it handled.
    void chrome.runtime.lastError;
    if (port !== connection) return;
    port = null;
    updateConnection(false);
    // Stop in-flight work now; queue the new identity after cleanup. A stopped
    // engine task can never be reused after the native host reconnects.
    const stopped = bridge.stop("the connection to the HeyMate app dropped").catch(error => console.warn("HeyMate browser cleanup failed", error));
    barrier = stopped;
    workers.clear(); lanes.clear(); cancelled.clear(); latestScopes.clear();
  });
  port.postMessage({ type: "hello", protocol: 5, version: chrome.runtime.getManifest().version });
}

async function onMessage(message, connection) {
  if (!message || port !== connection) return;
  if (message.type === "ready") {
    updateConnection(message.selected === true);
    await reloadIfOutdated(message.extensionVersion);
    return;
  }
  if (!["command", "cancel"].includes(message.type)) return;
  const owner = message.owner ?? OWNER, scope = message.scope ?? "legacy";
  if (typeof owner !== "string" || !owner || owner.length > 200 || typeof scope !== "string" || !scope || scope.length > 100) return;
  const key = JSON.stringify([owner, scope]);
  if (message.type === "cancel") {
    cancelled.add(key);
    const worker = workers.get(owner);
    if (worker?.scope === scope) await bridge.end(worker.task, false, "native turn cancelled");
    return;
  }
  const id = message.id;
  const lane = (lanes.get(owner) ?? barrier).catch(() => {}).then(async () => {
    if (port !== connection) return;
    try {
      await restored;
      if (port !== connection) return;
      if (cancelled.has(key)) throw Error("Browser turn cancelled; queued action was not run.");
      if (message.op === "open_handoff") {
        const tab = await ownedHandoffTab(message, owner);
        if (port !== connection || cancelled.has(key)) return;
        await chrome.tabs.update(tab.id, { active: true });
        await chrome.windows.update(tab.windowId, { focused: true });
        if (port === connection) connection.postMessage({ type: "result", id, ok: true, result: { shown: tab.id } });
        return;
      }
      const previousScope = latestScopes.get(owner);
      if (previousScope && previousScope !== scope) cancelled.add(JSON.stringify([owner, previousScope]));
      latestScopes.set(owner, scope);
      let worker = workers.get(owner);
      if (worker && worker.scope !== scope) {
        await bridge.end(worker.task, true, "native turn ended");
        // Cleanup yields to cancellation and native-host reconnects.
        if (port !== connection) return;
        workers.delete(owner); worker = null;
        if (cancelled.has(key)) throw Error("Browser turn cancelled; queued action was not run.");
      }
      if (!worker) { worker = { scope, task: crypto.randomUUID() }; workers.set(owner, worker); }
      noteActivity(owner, message, null);
      const result = await run(message, owner, worker);
      noteActivity(owner, message, result);
      if (Number.isInteger(result?.tabId)) result.owned = bridge.ownedTabs.get(result.tabId) === owner;
      if (message.preview === true && PREVIEW_OPS.has(message.op) && Number.isInteger(result?.tabId)) {
        const picture = await preview(worker.task, result.tabId);
        if (picture) result.preview = picture;
      }
      if (port === connection) connection.postMessage({ type: "result", id, ok: true, result });
    } catch (error) {
      if (port === connection) connection.postMessage({ type: "result", id, ok: false, error: String(error && error.message ? error.message : error) });
    }
  });
  lanes.set(owner, lane);
  try { await lane; } finally { if (lanes.get(owner) === lane) lanes.delete(owner); }
}

// HeyMate copies a newer extension into the folder Chrome loads, then says its version here. Chrome keeps running the
// old code until the extension reloads, so reload once per new version (never in a loop if the folder is elsewhere).
function newer(a, b) {
  const x = String(a).split(".").map(Number), y = String(b).split(".").map(Number);
  for (let i = 0; i < Math.max(x.length, y.length); i++) { if ((x[i] || 0) !== (y[i] || 0)) return (x[i] || 0) > (y[i] || 0); }
  return false;
}
async function reloadIfOutdated(available) {
  if (typeof available !== "string" || !/^[0-9.]+$/.test(available)) return;
  if (!newer(available, chrome.runtime.getManifest().version)) return;
  if (workers.size || lanes.size) return; // never cut off running work; the next ready tries again
  const { heymateReloadedFor } = await chrome.storage.local.get("heymateReloadedFor");
  if (heymateReloadedFor === available) return;
  await chrome.storage.local.set({ heymateReloadedFor: available });
  chrome.runtime.reload();
}

async function ownedHandoffTab(message, owner) {
  const tabId = message.tabId;
  if (!Number.isInteger(tabId) || bridge.ownedTabs.get(tabId) !== owner) throw Error("This task no longer owns that Chrome tab.");
  const tab = await chrome.tabs.get(tabId);
  if (bridge.ownedTabs.get(tabId) !== owner || tab.incognito || !message.expectedURL ||
      tab.url !== message.expectedURL || (tab.pendingUrl && tab.pendingUrl !== tab.url)) {
    throw Error("This task’s Chrome page changed.");
  }
  return tab;
}

// A small picture of the page after each step, for the live view in HeyMate's chat. It goes through the debugger the
// engine already holds, so a background tab works and nothing is focused. Never blocks the step: a slow or failed
// capture is simply left out.
const PREVIEW_OPS = new Set(["open", "navigate", "read", "snapshot", "extract", "click", "type", "press", "scroll", "back", "wait_for", "dialog", "upload"]);
const PREVIEW_WIDTH = 720, PREVIEW_MAX = 600000;
async function preview(task, tabId) {
  const capture = (async () => {
    const metrics = await bridge.command(task, tabId, "Page.getLayoutMetrics");
    const view = metrics.cssVisualViewport ?? metrics.visualViewport;
    if (!view?.clientWidth || !view?.clientHeight) return null;
    const scale = Math.min(1, PREVIEW_WIDTH / view.clientWidth);
    const shot = await bridge.command(task, tabId, "Page.captureScreenshot", { format: "jpeg", quality: 55,
      clip: { x: view.pageX ?? 0, y: view.pageY ?? 0, width: view.clientWidth, height: view.clientHeight, scale } });
    return typeof shot?.data === "string" && shot.data.length < PREVIEW_MAX ? shot.data : null;
  })().catch(() => null);
  const late = new Promise(resolve => setTimeout(() => resolve(null), 1500));
  return Promise.race([capture, late]);
}

// The agent's numeric ref as the engine expects it (a positive integer); anything else goes through and is refused.
function engineRef(ref) {
  const n = typeof ref === "string" && ref.trim() !== "" ? Number(ref) : ref;
  return Number.isInteger(n) && n > 0 ? n : ref;
}

const EDITABLE_ROLES = new Set(["textbox", "searchbox", "combobox", "textarea", "spinbutton", "listbox"]);
const PAGE_TEXT_MAX = 12000, ELEMENT_NAME_MAX = 120;

// An engine snapshot in the app's page shape; `extra` sits underneath so observed fields win.
function page(snapshot, extra) {
  if (!snapshot || typeof snapshot !== "object" || !Array.isArray(snapshot.nodes)) return extra;
  const elements = [];
  for (const node of snapshot.nodes) {
    if (!Number.isInteger(node?.ref) || node.ref <= 0) continue;
    const name = String(node.name ?? "").replace(/\s+/g, " ").trim();
    const element = { ref: node.ref, role: String(node.role ?? ""), name: name.length > ELEMENT_NAME_MAX ? `${name.slice(0, ELEMENT_NAME_MAX - 1)}…` : name,
      editable: EDITABLE_ROLES.has(node.role) || node.editable === true };
    if (node.secret === true) element.secret = true;
    elements.push(element);
  }
  let text = snapshotLines(snapshot).join("\n");
  if (text.length > PAGE_TEXT_MAX) {
    const cut = text.lastIndexOf("\n", PAGE_TEXT_MAX - 2);
    text = `${text.slice(0, cut > 0 ? cut : PAGE_TEXT_MAX - 2)}\n…`;
  }
  return { ...(extra || {}), tabId: Number.isInteger(snapshot.tabId) ? snapshot.tabId : extra?.tabId,
    title: String(snapshot.title ?? ""), url: String(snapshot.url ?? extra?.url ?? ""), text, elements };
}

// An engine action result for the app. Any failed step is an error, even if the page could be read afterwards.
function settled(out, extra = {}) {
  const failed = out?.error || (Array.isArray(out?.steps) ? out.steps.find((step) => step && step.error)?.error : null);
  if (failed) throw new Error(String(failed));
  const tabId = Number.isInteger(out?.tabId) ? out.tabId : extra.tabId;
  if (out?.snapshot) return page(out.snapshot, { ...extra, tabId });
  if (out?.snapshotError) return { ...extra, tabId, note: `The action was done, but the page could not be read afterwards (${out.snapshotError}). Read the page again.` };
  return { ...extra, tabId };
}

async function run(message, owner, worker) {
  const task = worker.task;
  const request = (operation, fields = {}) => bridge.execute({ task, owner,
    groupTitle: message.groupTitle || GROUP_TITLE, cursorColor: CURSOR, operation, ...fields });
  switch (message.op) {
    case "tabs": {
      const out = await request("tabs");
      const owned = (tabId) => bridge.ownedTabs.get(tabId) === owner;
      return { tabs: out.tabs.slice(0, 60).map((tab) => ({ id: tab.id, title: tab.title || "", url: tab.url, owned: owned(tab.id), active: tab.current === true })) };
    }
    case "open": {
      const out = await request("open", { url: message.url });
      return settled(out, { tabId: out.tabId, url: message.url });
    }
    case "navigate": {
      const out = await request("open", { url: message.url, tabId: message.tabId });
      return settled(out, { tabId: message.tabId, url: message.url });
    }
    case "read":
    case "snapshot":
      return page({ ...(await request("snapshot", { tabId: message.tabId })), tabId: message.tabId });
    case "extract":
      return { tabId: message.tabId, ...(await request("extract", { tabId: message.tabId })) };
    case "click":
      return settled(await request("click", { tabId: message.tabId, ref: engineRef(message.ref) }), { tabId: message.tabId, clicked: Number(message.ref) });
    case "type": {
      const steps = [{ operation: "fill", ref: engineRef(message.ref), text: String(message.text ?? "") }];
      if (message.submit) steps.push({ operation: "press", key: "Enter" });
      const out = await request("batch", { tabId: message.tabId, steps });
      const failed = (out.steps || []).find((step) => step && step.error);
      if (failed) throw new Error(failed.error);
      return settled(out, { tabId: message.tabId, typed: Number(message.ref) });
    }
    case "press":
      return settled(await request("press", { tabId: message.tabId, key: message.key }), { tabId: message.tabId, pressed: message.key });
    case "scroll":
      return settled(await request("scroll", { tabId: message.tabId, direction: message.direction === "up" ? "up" : "down" }), { tabId: message.tabId, scrolled: true });
    case "back":
      return settled(await request("back", { tabId: message.tabId }), { tabId: message.tabId, back: true });
    case "wait_for":
      return settled(await request("wait_for", { tabId: message.tabId, text: message.text, url: message.url, timeout: message.timeout }), { tabId: message.tabId, waited: true });
    case "keep":
      return request("keep", { tabId: message.tabId, why: message.why });
    case "upload": {
      if (!message.expectedURL || (await chrome.tabs.get(message.tabId)).url !== message.expectedURL) throw new Error("Upload destination changed. Read the page and approve again.");
      return settled(await request("upload", { tabId: message.tabId, ref: engineRef(message.ref), paths: message.paths }), { tabId: message.tabId, uploaded: message.paths.map(p => p.split('/').pop()) });
    }
    case "download":
      return request("download", { url: message.url });
    case "dialog":
      return settled(await request("dialog", { tabId: message.tabId, accept: message.accept, text: message.text }), { tabId: message.tabId, dialogAnswered: true });
    case "show": {
      // Showing a window is an action too: never bypass another worker's claim.
      await request("tabs");
      await bridge.claim(task, message.tabId);
      const tab = await chrome.tabs.get(message.tabId);
      await chrome.tabs.update(tab.id, { active: true });
      await chrome.windows.update(tab.windowId, { focused: true });
      return { shown: tab.id };
    }
    case "close": {
      await request("close", { tabId: message.tabId });
      return { closed: message.tabId };
    }
    case "end": {
      let handoffKept = false;
      if (message.tabId != null) {
        try {
          const tab = await ownedHandoffTab(message, owner);
          await request("keep", { tabId: tab.id, why: "waiting" });
          handoffKept = true;
        } catch { /* End normally even when the handoff page is unavailable. */ }
      }
      const out = await request("end", { tidy: true });
      if (workers.get(owner) === worker) workers.delete(owner);
      return { closed: out.closed ?? [], handoffKept };
    }
    default:
      throw new Error("unknown request");
  }
}

// Debugger events feed the engine. The main frame is remembered per tab so child-frame navigations are ignored.
const mainFrames = new Map();
chrome.debugger?.onEvent.addListener((source, method, params) => {
  const tabId = source?.tabId;
  if (!Number.isInteger(tabId) || typeof method !== "string") return;
  const data = params ?? {};
  try {
    if (method === "Page.frameNavigated") {
      if (data.frame && !data.frame.parentId) { mainFrames.set(tabId, data.frame.id); bridge.invalidate(tabId); }
    } else if (method === "Page.navigatedWithinDocument") {
      const main = mainFrames.get(tabId);
      if (main === undefined || data.frameId === main) bridge.invalidate(tabId);
    } else if (method === "Page.javascriptDialogOpening") {
      bridge.dialogOpened(tabId, data);
    } else if (method === "Page.javascriptDialogClosed") {
      bridge.dialogClosed(tabId, data);
    } else if (method === "Page.downloadWillBegin") {
      bridge.downloadAnnounced(tabId, data);
    } else if (method.startsWith("Network.")) {
      bridge.network(tabId, method, data);
    } // Page.fileChooserOpened: nothing is automated; the native chooser is never driven.
  } catch (error) { console.warn("HeyMate debugger event failed", error); }
});
chrome.debugger?.onDetach.addListener((source, reason) => {
  const tabId = source?.tabId;
  if (!Number.isInteger(tabId)) return;
  mainFrames.delete(tabId);
  bridge.detached(tabId, reason);
});
chrome.tabs.onRemoved.addListener((tabId) => mainFrames.delete(tabId));
chrome.tabs.onUpdated.addListener((tabId, change) => { if (change.url || change.status === "loading") bridge.invalidate(tabId); });
chrome.tabs.onRemoved.addListener((tabId) => bridge.removed(tabId));
chrome.downloads?.onCreated.addListener(item => bridge.downloadStarted(item));
chrome.downloads?.onDeterminingFilename.addListener((item, suggest) => {
  const finish = name => {
    if (name) suggest({ ...name, filename: name.filename }); else suggest();
  };
  bridge.filenameFor(item).then(finish, () => suggest());
  return true;
});

chrome.runtime.onInstalled.addListener(connect);
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onConnect.addListener(popup => {
  if (popup.name !== STATUS_PORT) return;
  popups.add(popup);
  popup.onDisconnect.addListener(() => popups.delete(popup));
  popup.postMessage(popupState());
  connect();
});
// The app may start after Chrome; try again every minute while disconnected.
chrome.alarms.create(RECONNECT_ALARM, { periodInMinutes: 1 });
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === RECONNECT_ALARM) connect();
});
connect();
