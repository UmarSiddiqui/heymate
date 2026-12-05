const body = document.body;
const connection = document.querySelector("#connection");
const list = document.querySelector("#activity");
const version = document.querySelector("#version");
const COLORS = ["#4285F4", "#24292F", "#01875F", "#0A84FF", "#E8710A", "#7C3AED", "#DB2777", "#0891B2"];
const STEPS = { open: "Opening", navigate: "Going to", read: "Reading", snapshot: "Reading", extract: "Reading",
  click: "Clicking on", type: "Typing on", press: "Pressing a key on", scroll: "Scrolling", back: "Going back on",
  wait_for: "Waiting for", show: "Showing you", close: "Tidying up", upload: "Uploading to", download: "Downloading from",
  dialog: "Answering a dialog on" };

function host(url) {
  try { return new URL(url).hostname.replace(/^www\./, ""); } catch { return ""; }
}

function badge(site) {
  const parts = site.split(".");
  const name = parts.length >= 2 ? parts[parts.length - 2] : parts[0] || "";
  let sum = 0;
  for (const ch of name) sum = (sum * 31 + ch.charCodeAt(0)) & 0xffff;
  const el = document.createElement("span");
  el.className = "badge";
  el.style.background = name ? COLORS[sum % COLORS.length] : "#2c2c2c";
  el.textContent = (name[0] || "•").toUpperCase();
  return el;
}

function render(state) {
  const connected = state?.connected === true;
  const activity = Array.isArray(state?.activity) ? state.activity : [];
  body.dataset.state = !connected ? "offline" : activity.length ? "working" : "ready";
  connection.textContent = !connected ? "Mac app not connected"
    : activity.length ? `${activity.length === 1 ? "A mate is" : `${activity.length} mates are`} working`
    : "Connected to HeyMate for Mac";
  if (state?.version) version.textContent = `Version ${state.version}`;
  list.replaceChildren(...activity.map(entry => {
    const site = host(entry.url);
    const li = document.createElement("li");
    const text = document.createElement("div");
    const who = document.createElement("span");
    who.className = "who";
    who.textContent = entry.title || "HeyMate";
    const what = document.createElement("span");
    what.className = "what";
    what.textContent = `${STEPS[entry.op] || "Working on"} ${site || "a page"}`;
    text.append(who, what);
    li.append(badge(site), text);
    return li;
  }));
}

document.querySelector("#open-app").addEventListener("click", event => {
  event.preventDefault();
  chrome.tabs.create({ url: "heymate://open/chat" });
  window.close();
});

const status = chrome.runtime.connect({ name: "heymate-connection-status" });
status.onMessage.addListener(render);
status.onDisconnect.addListener(() => {
  void chrome.runtime.lastError;
  render({ connected: false });
});
