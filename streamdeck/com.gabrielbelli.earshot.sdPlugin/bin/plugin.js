"use strict";

// Earshot for Stream Deck. Earshot.app does the work; this plugin only draws keys and passes
// presses on. State comes from one long-running `Earshot --watch` child, one JSON line per change.
// Commands go to Earshot through its URL scheme (open -g earshot://...), so Earshot sees a device
// picked here as a deliberate pick, not as macOS moving a role.

const fs = require("fs");
const os = require("os");
const path = require("path");
const {spawn, execFile} = require("child_process");
const icons = require("./icons.js");

const PLUGIN = "com.gabrielbelli.earshot";
const PICKER_PROFILE = "profiles/Earshot Picker"; // as named in manifest.json
const LOG = path.join(os.homedir(), "Library/Logs/earshot-streamdeck.log");

function log(line) {
  try { fs.appendFileSync(LOG, new Date().toISOString().replace("T", " ").slice(0, 19) + " " + line + "\n"); } catch (e) { /* no log */ }
}
function option(name) {
  const i = process.argv.indexOf("-" + name);
  return i === -1 ? "" : process.argv[i + 1] || "";
}

// --- Earshot ---------------------------------------------------------------------------------

function findEarshot() {
  const candidates = ["/Applications/Earshot.app", path.join(os.homedir(), "Applications/Earshot.app")];
  for (const app of candidates) {
    const bin = path.join(app, "Contents/MacOS/Earshot");
    if (fs.existsSync(bin)) return bin;
  }
  return null;
}

let state = null;
let watcher = null;
let missing = false;

function startWatch() {
  const bin = findEarshot();
  if (!bin) {
    if (!missing) log("Earshot.app not found");
    missing = true;
    // An old picture could show a mute that has ended.
    state = null;
    renderAll();
    setTimeout(startWatch, 10000);
    return;
  }
  missing = false;
  watcher = spawn(bin, ["--watch"], {stdio: ["ignore", "pipe", "ignore"]});
  let buffer = "";
  watcher.stdout.on("data", (chunk) => {
    buffer += chunk.toString("utf8");
    let nl;
    while ((nl = buffer.indexOf("\n")) >= 0) {
      const line = buffer.slice(0, nl);
      buffer = buffer.slice(nl + 1);
      try { state = JSON.parse(line); attachArt(state); renderAll(); } catch (e) { /* skip a bad line */ }
    }
  });
  let ended = false;
  const again = (why) => {
    if (ended) return;
    ended = true;
    log("watch " + why);
    watcher = null;
    setTimeout(startWatch, 2000);
  };
  watcher.on("error", (err) => again("failed: " + err.message));
  watcher.on("exit", (code) => again("exited " + code));
}

const pictures = new Map(); // path -> {mtime, uri}
function picture(file) {
  try {
    const mtime = fs.statSync(file).mtimeMs;
    const hit = pictures.get(file);
    if (hit && hit.mtime === mtime) return hit.uri;
    const ext = path.extname(file).slice(1).toLowerCase();
    const mime = ext === "svg" ? "image/svg+xml" : ext === "jpg" || ext === "jpeg" ? "image/jpeg" : "image/" + ext;
    const uri = "data:" + mime + ";base64," + fs.readFileSync(file).toString("base64");
    pictures.set(file, {mtime, uri});
    return uri;
  } catch (e) {
    return null;
  }
}
// Earshot sends {id} for a built-in drawing or {file} for an imported picture.
function attachArt(s) {
  for (const d of [...(s.outputs || []), ...(s.inputs || [])]) {
    const a = d.art || {};
    const uri = a.file ? picture(a.file) : null;
    d.art = uri ? {image: uri} : {id: a.id || (d.kind === "virtual" ? "loopback" : "speaker")};
  }
}

function earshot(url, failed) {
  execFile("/usr/bin/open", ["-g", url], {timeout: 5000}, (err) => {
    if (!err) return;
    log("open failed: " + err.message);
    if (failed) failed();
  });
}

function pick(role, device) {
  earshot("earshot://pick?role=" + role + "&uid=" + encodeURIComponent(device.uid));
  // Show it at once; the next state line confirms it.
  const list = (state && state[listKey(role)]) || [];
  if (!list.some((d) => d.uid === device.uid)) return;
  if (role === "alerts") state.alertsUid = device.uid;
  else for (const d of list) d.current = d.uid === device.uid;
  renderAll();
}

function listKey(role) { return role === "input" ? "inputs" : "outputs"; }
// Alert sounds can go to another output than the sound does.
function isCurrent(role, d) { return role === "alerts" ? d.uid === state.alertsUid : Boolean(d.current); }
function current(role) {
  const list = (state && state[listKey(role)]) || [];
  return list.find((d) => isCurrent(role, d)) || {name: "None", kind: "other", art: {id: role === "input" ? "mic" : "speaker"}};
}

// --- Mute ------------------------------------------------------------------------------------

// What a press should lead to, shown at once on every key and held while the change works its way
// through, so that no half-done state flashes by. After that the keys show what Earshot reports.
let guess = null;
let guessUntil = 0;

function muteLook() {
  if (!state) return "unknown";
  const m = state.mute;
  let look = "live";
  if (guess && Date.now() < guessUntil) look = guess;
  else if (m.total > 0 && m.live.length === 0) look = "killed";
  else if (m.engaged || m.live.length < m.total) look = "partial";
  // An iPhone has no mute control, so it stays live: never show it as muted.
  return look === "killed" && current("input").kind === "continuity" ? "partial" : look;
}

function pressMute(context) {
  const vorssaint = state && state.mute.backend === "vorssaint";
  const shortcut = vorssaint ? state.mute.vorssaintShortcut : null;
  if (vorssaint && !(shortcut && state.mute.vorssaintRunning)) {
    log(shortcut ? "Vorssaint is not running" : "The Mic Mute shortcut is off in Vorssaint");
    send("showAlert", context);
    return;
  }
  if (state) {
    // A second press undoes the first, even before Earshot has reported it.
    const muting = guess ? guess === "live" : !state.mute.engaged;
    guess = muting ? "killed" : "live";
    guessUntil = Date.now() + 1500;
    renderAll();
  }
  const failed = () => { guess = null; renderAll(); send("showAlert", context); };
  if (vorssaint) {
    // The shortcut set in Vorssaint, as Earshot reads it. Stream Deck already has Accessibility; Earshot may not.
    execFile("/usr/bin/osascript", ["-e",
      `tell application "System Events" to key code ${Number(shortcut.keyCode)} using {${shortcut.modifiers.map((m) => m + " down").join(", ")}}`],
    {timeout: 5000}, (err, stdout, stderr) => {
      if (err) { log("Vorssaint shortcut failed: " + String(stderr || err.message).trim().slice(0, 200)); failed(); }
    });
  } else {
    earshot("earshot://mute/toggle", failed);
  }
}

// --- Keys ------------------------------------------------------------------------------------

const keys = new Map(); // context -> {action, settings, device, column, row}
const pickerTab = new Map(); // device -> "output" | "input"
const shown = new Map(); // context -> {image, title} last sent

function setImage(context, svg, title) {
  const image = icons.dataUri(svg);
  const last = shown.get(context) || {};
  title = title || "";
  shown.set(context, {image, title});
  if (last.image !== image) send("setImage", context, {image, target: 0});
  if (last.title !== title) send("setTitle", context, {title, target: 0});
}

// Picker layout on the 5x3 profile: Back, Output and Mic down the left column, devices in the
// 4x3 block to the right, row by row.
function slotOf(key) {
  if (key.column === 0) return ["done", "tab-output", "tab-input"][key.row];
  return key.row * 4 + key.column - 1;
}

function pickerDevices(device) {
  const role = pickerTab.get(device) || "output";
  const list = ((state && state[listKey(role)]) || []).filter((d) => d.kind !== "virtual" || d.current);
  return {role, list};
}

function render(context) {
  const key = keys.get(context);
  if (!key) return;
  const action = key.action.slice(PLUGIN.length + 1);
  if (action === "mute") {
    const look = muteLook();
    const title = look === "partial" && state ? Math.max(1, state.mute.live.length) + " live" : "";
    setImage(context, icons.muteKey(look), title);
  } else if (action === "devices") {
    // Keep the last picture until Earshot answers, unless it is gone.
    if (!state) { if (missing) setImage(context, icons.muteKey("unknown")); return; }
    setImage(context, icons.devicesKey(current("output"), current("input"), muteLook() === "killed"));
  } else if (action === "slot") {
    const slot = slotOf(key);
    const {role, list} = pickerDevices(key.device);
    if (slot === "done") setImage(context, icons.backKey());
    else if (slot === "tab-output") setImage(context, icons.tabKey("output", role === "output"));
    else if (slot === "tab-input") setImage(context, icons.tabKey("input", role === "input"));
    else if (list[slot]) setImage(context, icons.deviceKey(list[slot], list[slot].current));
    else setImage(context, icons.emptyKey());
  } else if (action === "set" || action === "toggle") {
    const s = key.settings || {};
    const role = s.role || "output";
    const list = (state && state[listKey(role)]) || [];
    const a = list.find((d) => d.uid === s.uid) || (s.uid ? {uid: s.uid, name: s.name || "?", kind: "other"} : null);
    const b = list.find((d) => d.uid === s.uidB) || (s.uidB ? {uid: s.uidB, name: s.nameB || "?", kind: "other"} : null);
    if (!a) { setImage(context, icons.emptyKey(), "Set up"); return; }
    if (action === "set") {
      setImage(context, icons.deviceKey(withArt(a, role), list.some((d) => d.uid === a.uid && isCurrent(role, d))));
    } else {
      // Shows the device in use when it is one of the two, else the first.
      const on = b && list.some((d) => d.uid === b.uid && isCurrent(role, d)) ? b : a;
      setImage(context, icons.deviceKey(withArt(on, role), list.some((d) => d.uid === on.uid && isCurrent(role, d))));
    }
  }
}

// A saved device that is not connected has no art from Earshot.
function withArt(d, role) { return d.art ? d : Object.assign({}, d, {art: {id: role === "input" ? "mic" : "speaker"}}); }

function renderAll() {
  for (const context of keys.keys()) render(context);
  for (const [context, pi] of inspectors) sendInspector(context, pi);
}

const HOLD_MS = 450;

// Deck types by device id. The picker profile is laid out for the 15-key deck, type 0.
const deckTypes = new Map();
try { for (const d of JSON.parse(option("info")).devices || []) deckTypes.set(d.id, d.type); } catch (e) { /* not given */ }

function openPicker(key, context) {
  if (deckTypes.has(key.device) && deckTypes.get(key.device) !== 0) {
    log("the picker needs a 15-key Stream Deck");
    send("showAlert", context);
    return;
  }
  pickerTab.set(key.device, "output");
  send("switchToProfile", PLUGIN_UUID, {profile: PICKER_PROFILE}, key.device);
}

function release(context) {
  const key = keys.get(context);
  if (!key) return;
  if (key.holdTimer) {
    clearTimeout(key.holdTimer);
    key.holdTimer = null;
    pressMute(context);
  }
  key.held = false;
}

function press(context) {
  const key = keys.get(context);
  if (!key) return;
  const action = key.action.slice(PLUGIN.length + 1);
  if (action === "mute") return pressMute(context);
  if (action === "devices") {
    if ((key.settings || {}).press === "mute") {
      // Decided on release: a short press mutes, a hold opens the picker.
      key.holdTimer = setTimeout(() => { key.holdTimer = null; key.held = true; openPicker(key, context); }, HOLD_MS);
      return;
    }
    openPicker(key, context);
    return;
  }
  if (action === "slot") {
    const slot = slotOf(key);
    if (slot === "done") { send("switchToProfile", PLUGIN_UUID, {}, key.device); return; }
    if (slot === "tab-output" || slot === "tab-input") { pickerTab.set(key.device, slot.slice(4)); renderAll(); return; }
    const {role, list} = pickerDevices(key.device);
    if (list[slot]) pick(role, list[slot]);
    return;
  }
  const s = key.settings || {};
  const role = s.role || "output";
  if (!s.uid) { send("showAlert", context); return; }
  if (action === "set") return pick(role, {uid: s.uid, name: s.name});
  if (action === "toggle") {
    if (!s.uidB) { send("showAlert", context); return; }
    const onA = current(role).uid === s.uid;
    pick(role, onA ? {uid: s.uidB, name: s.nameB} : {uid: s.uid, name: s.name});
  }
}

// --- Property inspector (Set and Toggle keys) ------------------------------------------------

const inspectors = new Map(); // key context -> action

function sendInspector(context, action) {
  if (!state) return;
  send("sendToPropertyInspector", context, {
    outputs: state.outputs.map(({uid, name}) => ({uid, name})),
    inputs: state.inputs.map(({uid, name}) => ({uid, name})),
  }, undefined, action);
}

// --- Stream Deck connection ------------------------------------------------------------------

const PLUGIN_UUID = option("pluginUUID");
const socket = new WebSocket("ws://127.0.0.1:" + option("port"));

function send(event, context, payload, device, action) {
  if (socket.readyState !== 1) return;
  const msg = {event, context};
  if (payload) msg.payload = payload;
  if (device) msg.device = device;
  if (action) msg.action = action;
  socket.send(JSON.stringify(msg));
}

socket.addEventListener("open", () => {
  socket.send(JSON.stringify({event: option("registerEvent") || "registerPlugin", uuid: PLUGIN_UUID}));
  log("started");
  startWatch();
});

socket.addEventListener("message", (ev) => {
  let msg;
  try { msg = JSON.parse(typeof ev.data === "string" ? ev.data : Buffer.from(ev.data).toString("utf8")); } catch (e) { return; }
  const p = msg.payload || {};
  switch (msg.event) {
    case "willAppear":
      keys.set(msg.context, {action: msg.action, settings: p.settings || {}, device: msg.device,
        column: (p.coordinates || {}).column, row: (p.coordinates || {}).row});
      shown.delete(msg.context);
      render(msg.context);
      break;
    case "willDisappear":
      keys.delete(msg.context);
      shown.delete(msg.context);
      inspectors.delete(msg.context);
      break;
    case "deviceDidConnect":
      if (msg.deviceInfo) deckTypes.set(msg.device, msg.deviceInfo.type);
      break;
    case "didReceiveSettings":
      if (keys.has(msg.context)) { keys.get(msg.context).settings = p.settings || {}; render(msg.context); }
      break;
    case "keyDown":
      press(msg.context);
      break;
    case "keyUp":
      release(msg.context);
      break;
    case "propertyInspectorDidAppear":
      inspectors.set(msg.context, msg.action);
      sendInspector(msg.context, msg.action);
      break;
    case "propertyInspectorDidDisappear":
      inspectors.delete(msg.context);
      break;
  }
});

// Stream Deck stops a plugin with SIGTERM; take the watch child along.
function quit() { if (watcher) watcher.kill(); process.exit(0); }
socket.addEventListener("close", quit);
process.on("SIGTERM", quit);
process.on("SIGINT", quit);

// The look a press asked for expires on a clock, not only on new state.
setInterval(() => { if (guess && Date.now() >= guessUntil) { guess = null; renderAll(); } }, 250);
