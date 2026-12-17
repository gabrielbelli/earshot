"use strict";
// Key art for the Earshot plugin. 144x144 SVG keys on pure black. Each device type has its own
// drawing; the device in use is white with a bar under it, the others dimmed. Red #F23F43 means
// muted or a low battery, yellow #F0B232 with black art a warning. No badges, no green.
//
// Drawings can be overridden per device: see art.js.

// Device drawings live in ../art/<id>.svg (144 grid, #FFF ink, #000 holes), shared with Earshot's
// Settings window, which shows the same pictures.
const fs = require("fs");
const path = require("path");
const ART = {
  back: '<path d="M84 40L52 72l32 32" stroke="#FFF" stroke-width="12" stroke-linecap="round" stroke-linejoin="round" fill="none"/>',
};
for (const file of fs.readdirSync(path.join(__dirname, "../art"))) {
  if (!file.endsWith(".svg")) continue;
  const source = fs.readFileSync(path.join(__dirname, "../art", file), "utf8");
  // Centred on the 144 grid whatever box it was drawn in.
  const [x, y, w, h] = ((source.match(/viewBox="([^"]+)"/) || [])[1] || "0 0 144 144").split(/[\s,]+/).map(Number);
  const body = source.replace(/^\s*<svg[^>]*>/, "").replace(/<\/svg>\s*$/, "");
  ART[file.slice(0, -4)] = w === 144 && h === 144 && !x && !y ? body
    : '<g transform="translate(' + (72 - x - w / 2) + " " + (72 - y - h / 2) + ')">' + body + "</g>";
}

const RED = "#F23F43";
const YELLOW = "#F0B232";
const DIM = 0.38;
const MIC_ART = () => ART.mic;

function esc(s) {
  return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}
function svg(bg, body) {
  return '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="144" height="144" viewBox="0 0 144 144">' +
    '<rect width="144" height="144" fill="' + bg + '"/>' + body + "</svg>";
}
// Draws `body` (144 grid) centred on x,y at `scale`, in `colour`, with holes in `hole`.
function place(body, x, y, scale, colour, opacity, hole) {
  const inked = body.replace(/#FFF\b/g, colour || "#FFF").replace(/#000\b/g, hole || "#000");
  return '<g transform="translate(' + x + " " + y + ") scale(" + scale + ') translate(-72 -72)" opacity="' + (opacity === undefined ? 1 : opacity) + '">' +
    inked + "</g>";
}
// A custom picture: { image: data URI } from art.js.
function placeImage(uri, x, y, size, opacity) {
  return '<image x="' + (x - size / 2) + '" y="' + (y - size / 2) + '" width="' + size + '" height="' + size + '" href="' + uri +
    '" xlink:href="' + uri + '" opacity="' + (opacity === undefined ? 1 : opacity) + '" preserveAspectRatio="xMidYMid meet"/>';
}
function drawArt(art, x, y, size, colour, opacity) {
  if (art && art.image) return placeImage(art.image, x, y, size, opacity);
  return place(ART[(art && art.id) || "speaker"] || ART.speaker, x, y, size / 144, colour, opacity);
}
// Lines centred on y as a block. Baselines are placed by hand: Stream Deck's SVG renderer ignores
// dominant-baseline. Cap height of the fonts used is about 0.7 of the size.
function text(lines, x, y, size, colour, weight, anchor, opacity) {
  const lh = Math.round(size * 1.15);
  const first = y - ((lines.length - 1) * lh) / 2 + size * 0.36;
  return lines.map((l, i) => '<text x="' + x + '" y="' + (first + i * lh).toFixed(1) + '" font-family="SF Pro Display, Helvetica Neue, Helvetica, Arial"' +
    ' font-size="' + size + '" font-weight="' + (weight || 600) + '" fill="' + colour + '" text-anchor="' + (anchor || "middle") + '"' +
    (opacity === undefined ? "" : ' opacity="' + opacity + '"') + ">" + esc(l) + "</text>").join("");
}

// "Gabriel's AirPods Pro 3" -> "AirPods Pro 3", "MacBook Pro Speakers" -> "MacBook Pro".
function baseName(name) {
  return String(name || "None").replace(/^.*?['\u2019]s\s+/, "").replace(/\s+(Microphone|Speakers)$/i, "").trim() || String(name);
}
// The same, wrapped onto two lines of `width` characters when it is long.
function shortName(name, width) {
  const n = baseName(name);
  if (n.length <= width) return [n];
  // By character, not by UTF-16 unit: half an emoji cannot be sent.
  const cut = (t) => { const c = [...t]; return c.length > width ? c.slice(0, width - 1).join("") + "\u2026" : t; };
  const words = n.split(/\s+/);
  let first = "";
  while (words.length && (first + " " + words[0]).trim().length <= width) first = (first + " " + words.shift()).trim();
  if (!first) return [cut(n)];
  const second = cut(words.join(" "));
  return second ? [first, second] : [first];
}

// The largest size up to `size` at which every line fits in `room` points. Widths are estimates for
// Helvetica semibold: the plugin cannot measure text.
function fit(lines, room, size) {
  const em = (c) => (/[MW%@]/.test(c) ? 0.92 : /[mw]/.test(c) ? 0.86 : c === "\u2026" ? 1 : /[A-Z]/.test(c) ? 0.72
    : /[iljtfrI1 .,'|()-]/.test(c) ? 0.36 : 0.58);
  const widest = Math.max(...lines.map((l) => [...l].reduce((sum, c) => sum + em(c), 0)));
  return Math.min(size, Math.floor(room / widest));
}

// The caption under a device: its battery when known, else its name.
function caption(device, y, size, opacity) {
  if (typeof device.battery === "number") {
    const colour = device.battery <= 20 ? RED : "#FFFFFF";
    return text([device.battery + "%"], 72, y, size + 9, colour, 700, "middle", opacity);
  }
  return text(shortName(device.name, 12), 72, y, size, "#FFFFFF", 600, "middle", opacity);
}
const BAR = '<rect x="44" y="134" width="56" height="5" rx="2.5" fill="#FFFFFF"/>';

// Mute key. look: live | killed | partial | unknown
function muteKey(look) {
  const key = (back, ink, off) => svg(back, place(ART.mic, 72, 72, 0.85, ink, look === "unknown" ? 0.4 : 1) +
    (off ? slash(72, 72, 34, 7, ink, back) : ""));
  if (look === "killed") return key(RED, "#FFF", true);
  if (look === "partial") return key(YELLOW, "#000", true);
  return key("#000000", "#FFF", false);
}

// Main key: output in the top half, microphone in the bottom half. Each half has its picture in
// a fixed column and, left-aligned beside it, the battery or the name.
//
// One device for both (a headset, or a MacBook's own speakers and microphone) is drawn once, in the
// middle of the top half, with a microphone and the battery or name below. macOS lists some of them
// as two devices, so they are compared by name.
//
// Muting must not move or resize anything: the key would jump at every press. It only turns the
// bottom half red and puts a slash through the picture there.
function devicesKey(output, input, muted) {
  const one = Boolean(output.name) && baseName(output.name) === baseName(input.name);
  const hasBattery = (device) => typeof device.battery === "number";
  const name = (device, cy) => {
    const lines = shortName(device.name, 8);
    return text(lines, 66, cy, fit(lines, 72, 15), "#FFFFFF", 600, "start");
  };
  const half = (device, art, cy, onRed, size) => drawArt(art, 36, cy, size || 50, "#FFF") + (onRed ? slash(36, cy, 18, 4, "#FFF", RED) : "") + (hasBattery(device)
    ? text([device.battery + "%"], 66, cy, 26, device.battery <= 20 && !onRed ? RED : "#FFFFFF", 700, "start")
    : name(device, cy));
  const top = one ? drawArt(output.art, 72, 36, 66, "#FFF") : half(output, output.art, 36, false);
  const bottom = one ? half(hasBattery(output) ? output : input, {id: "mic"}, 108, muted, 62) : half(input, input.art, 108, muted);
  const back = muted ? '<rect x="0" y="72" width="144" height="72" fill="' + RED + '"/>'
    : one ? "" : '<rect x="18" y="71" width="108" height="2" rx="1" fill="#FFFFFF" opacity="0.18"/>';
  return svg("#000000", back + top + bottom);
}
// A slash centred on x,y over a picture, with an edge in the background colour that cuts it out.
function slash(x, y, reach, width, colour, back) {
  const line = (w, c) => '<path d="M' + (x - reach) + " " + (y + reach) + "L" + (x + reach) + " " + (y - reach) +
    '" stroke="' + c + '" stroke-width="' + w + '" stroke-linecap="round" fill="none"/>';
  return line(width * 1.9, back) + line(width, colour);
}

// A device on the picker, a Set key or a Toggle key.
function deviceKey(device, current) {
  const o = current ? 1 : DIM;
  return svg("#000000", drawArt(device.art, 72, 52, 76, "#FFF", o) + caption(device, 110, 15, current ? 1 : 0.55) + (current ? BAR : ""));
}

function emptyKey() { return svg("#000000", ""); }

// Picker tabs: the chosen one white with the bar, the other dimmed.
function tabKey(role, active) {
  const art = role === "input" ? MIC_ART() : ART.speaker;
  return svg("#000000", place(art, 72, 52, 64 / 144, "#FFF", active ? 1 : DIM) +
    text([role === "input" ? "Mic" : "Output"], 72, 110, 16, "#FFFFFF", 700, "middle", active ? 1 : 0.55) + (active ? BAR : ""));
}
function backKey() { return svg("#000000", place(ART.back, 72, 72, 0.7, "#FFF")); }

function dataUri(s) { return "data:image/svg+xml;charset=utf8," + encodeURIComponent(s); }

module.exports = {muteKey, devicesKey, deviceKey, emptyKey, tabKey, backKey, dataUri, shortName, ART: Object.keys(ART)};
