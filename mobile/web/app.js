"use strict";

// Draws the panel exactly as the menu-bar app describes it (Sources/PanelModel.swift). No texts, colours or
// limits are decided here, so both always show the same.

const $ = (id) => document.getElementById(id);
const linkKey = location.hash.slice(1);
const headers = /^[A-Za-z0-9_-]{43}$/.test(linkKey) ? { Authorization: "Bearer " + linkKey } : {};

function element(tag, className, ...children) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  node.append(...children.filter((child) => child != null && child !== ""));
  return node;
}
function tinted(node, tint) {
  if (tint) node.style.setProperty("--tint", "var(--" + tint + ")");
  return node;
}
function icon(name, tint) {
  const node = tinted(element("span", "icon"), tint);
  node.style.setProperty("--icon", 'url("/icons/' + name.replaceAll(".", "_") + '.png")');
  node.setAttribute("aria-hidden", "true");
  return node;
}
const pill = (part) => part && tinted(element("span", "pill", part.label), part.tint);
const badges = (item) => (item.badges ?? []).map((label) => element("span", "badge", label));
const percent = (value) => (100 * Math.min(1, Math.max(0, value ?? 0))).toFixed(2) + "%";
const parts = (item, draw) => (item.parts ?? []).map(draw);

const kinds = {
  row: (i) => element("div", "row", icon(i.icon, i.tint), element("span", "grow", i.title),
    i.trailing && tinted(element("span", "tail", i.trailing), i.trailingTint)),
  note: (i) => element("p", "note", i.title),
  line: (i) => element("div", "line", i.icon && icon(i.icon, i.tint), element("span", i.tint === "text" ? "name" : "muted", i.title),
    pill(i.pill), ...badges(i), element("strong", "", i.trailing)),
  figure: (i) => element("div", "line figure", i.title && element("strong", "big", i.title), element("span", "muted", i.sub),
    element("strong", "", i.trailing)),
  heading: (i) => element("div", "heading", element("div", "grow", element("strong", "", i.title), i.sub && element("span", "muted", i.sub)),
    element("div", "badges", ...badges(i))),
  bar: (i) => {
    const fill = (value, tint) => { const node = tinted(element("span", "fill"), tint); node.style.width = percent(value); return node; };
    const band = i.band && element("i", "band");
    if (band) { band.style.left = percent(i.band[0]); band.style.width = percent(i.band[1] - i.band[0]); }
    const node = element("div", "meter" + (i.parts ? " stacked" : ""), band, ...(i.parts ? parts(i, (p) => fill(p.value, p.tint)) : [fill(i.value, i.tint)]));
    node.setAttribute("aria-hidden", "true");
    return node;
  },
  legend: (i) => element("div", "legend", ...parts(i, (p) => tinted(element("span", "dot", p.label), p.tint))),
  foot: (i) => element("div", "foot", ...parts(i, (p) => tinted(element("span", p.icon ? "with_icon" : "", p.icon && icon(p.icon, p.tint), p.label), p.tint))),
  scale: (i) => element("div", "scale", ...parts(i, (p) => tinted(element("span", "", p.label), p.tint))),
  tiles: (i) => element("div", "tiles", ...(i.tiles ?? []).map((t) => element("div", "tile", element("span", "", icon(t.icon), t.label),
    element("strong", "", t.value), tinted(element("small", t.tint ? "live" : "", t.note), t.tint)))),
  pair: (i) => element("div", "pair", element("span", "muted", i.title), element("span", "", i.trailing)),
  task: (i) => element("div", "task", element("div", "grow", element("span", "", i.title), element("span", "muted", i.sub)),
    tinted(element("span", "tail", i.trailing), i.trailingTint)),
  fold: (i) => element("details", "", element("summary", "", i.title, i.trailing && element("span", "alert", i.trailing)),
    element("div", "rows", ...draw(i.items))),
  group: (i) => element("div", "group", ...draw(i.items)),
  rule: () => element("hr", ""),
};
/** A kind this page does not know yet still shows its text. */
function draw(items) {
  return (items ?? []).map((item) => {
    const node = (kinds[item.kind] ?? kinds.note)(item);
    if (item.help) node.title = item.help;
    return node;
  });
}

/** Change only what differs, so bars glide, opened details stay open and nothing flickers. */
function morph(old, fresh) {
  if (old.nodeType !== fresh.nodeType || old.nodeName !== fresh.nodeName) { old.replaceWith(fresh); return; }
  if (old.nodeType === Node.TEXT_NODE) { if (old.data !== fresh.data) old.data = fresh.data; return; }
  if (old.className !== fresh.className) old.className = fresh.className;
  if (old.title !== fresh.title) old.title = fresh.title;
  if (old.style.cssText !== fresh.style.cssText) old.style.cssText = fresh.style.cssText;
  const was = [...old.childNodes], now = [...fresh.childNodes];
  now.forEach((child, index) => (was[index] ? morph(was[index], child) : old.append(child)));
  was.slice(now.length).forEach((child) => child.remove());
}
function show(id, ...children) {
  const fresh = $(id).cloneNode(false);
  fresh.append(...children);
  morph($(id), fresh);
}

function header(h) {
  tinted($("header"), h.tint);
  show("header", element("span", "tile_icon", icon(h.icon)), element("div", "grow", element("h1", "", h.name), element("p", "muted", h.subtitle)),
    pill({ label: h.state, tint: h.tint }));
}

let last = null;
function render(sample) {
  if (last && last.version !== sample.version) { location.reload(); return; }   // a new version was installed
  last = sample;
  header(sample.header);
  show("sections", ...sample.sections.map((s) => element("section", "",
    element("h2", "", s.title, s.trailing && element("span", "", s.trailing)), element("div", "card rows", ...draw(s.items)))));
  show("freshness", "Live · " + sample.version);
}

function waiting(message) {
  header({ name: last?.header.name ?? "Jarvis", subtitle: message, state: "Checking", tint: "muted", icon: "brain.head.profile" });
  show("freshness", last ? "Last seen " + last.sampledAt : "");
  $("sections").classList.toggle("old", Boolean(last));
}

let pending = null;
let timer = null;
async function refresh() {
  if (document.hidden || pending) return;
  const start = performance.now();
  pending = new AbortController();
  const timeout = setTimeout(() => pending?.abort(), 2400);
  let retry = true;
  try {
    const response = await fetch("/api/status", { headers, cache: "no-store", signal: pending.signal });
    if (response.status === 401) {
      waiting("Open your private Jarvis Switch link");
      retry = false;
    } else if (response.status === 202) {
      waiting("Connecting to the Mac…");
    } else if (response.ok) {
      render(await response.json());
      $("sections").classList.remove("old");
    } else {
      waiting("Connection interrupted");
    }
  } catch {
    if (!document.hidden) waiting("Waiting for the Mac…");
  } finally {
    clearTimeout(timeout);
    pending = null;
    if (retry && !document.hidden) timer = setTimeout(refresh, Math.max(0, 1000 - (performance.now() - start)));
  }
}

document.addEventListener("visibilitychange", () => {
  clearTimeout(timer);
  if (document.hidden) pending?.abort();
  else refresh();
});
refresh();
