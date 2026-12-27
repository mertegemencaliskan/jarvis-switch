"use strict";

// Draws the panel exactly as the menu-bar app describes it (Sources/PanelModel.swift). No texts, colours or
// limits are decided here, so both always show the same.

(() => {
const pill = (part) => part && tinted(element("span", "pill", part.label), part.tint);
const badges = (item) => (item.badges ?? []).map((label) => element("span", "badge", label));
const percent = (value) => (100 * Math.min(1, Math.max(0, value ?? 0))).toFixed(2) + "%";
const parts = (item, draw) => (item.parts ?? []).map(draw);

const changing = new Set(), errors = new Map();
function toggle(item) {
  const { id, title, on, note } = item.control;
  const busy = changing.has(id) || !!item.working;
  const button = element("button", "toggle", element("span", "track"));
  button.setAttribute("role", "switch");
  button.setAttribute("aria-label", title);
  button.setAttribute("aria-checked", on);
  button.setAttribute("aria-busy", busy);
  button.disabled = busy;
  button.onclick = async () => {
    if (changing.has(id) || busy || (on && !confirm(item.title))) return;
    errors.delete(id);
    changing.add(id);
    render(last);
    try { await ask("/api/switch", { id, state: on ? "off" : "on" }); }
    catch (error) { errors.set(id, error.message); }
    finally { changing.delete(id); render(last); }
  };
  return element("div", "task", element("div", "grow", element("span", "", title),
    element("span", errors.has(id) ? "alert" : "muted", errors.get(id) ?? note)), button);
}

const kinds = {
  toggle: (i) => toggle(i),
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
  fold: (i) => element("details", "fold", element("summary", "", i.title, i.trailing && element("span", "alert", i.trailing)),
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
  // Sections and rows can move between samples. Preserve disclosure by section, not position.
  const opened = new Set([...$("sections").children].filter((s) => s.querySelector(".fold")?.open)
    .map((s) => s.firstElementChild.childNodes[0]?.data));
  show("sections", ...sample.sections.map((s) => element("section", "",
    element("h2", "", s.title, s.trailing && element("span", "", s.trailing)), element("div", "card rows", ...draw(s.items)))));
  for (const section of $("sections").children) {
    const fold = section.querySelector(".fold");
    if (fold) fold.open = opened.has(section.firstElementChild.childNodes[0]?.data);
  }
  show("freshness", "Live · " + sample.version);
}

function waiting(message) {
  header({ name: last?.header.name ?? "Jarvis", subtitle: message, state: "Checking", tint: "muted", icon: "brain.head.profile" });
  show("freshness", last ? "Last seen " + last.sampledAt : "");
  $("sections").classList.toggle("old", Boolean(last));
}

let pending = null;
let timer = null;
let fails = 0;
async function refresh() {
  if (!shown || document.hidden || pending) return;
  const start = performance.now();
  pending = new AbortController();
  const timeout = setTimeout(() => pending?.abort(), 2400);
  let retry = true;
  try {
    const response = await fetch("/api/status", { headers, cache: "no-store", signal: pending.signal });
    if (response.status === 401) {
      waiting("Open your private link");
      retry = false;
    } else if (response.status === 202) {
      fails = 0;
      waiting("Connecting to the Mac…");
    } else if (response.ok) {
      fails = 0;
      render(await response.json());
      $("sections").classList.remove("old");
    } else {
      fails++;
      waiting("Connection interrupted");
    }
  } catch {
    fails++;
    if (!document.hidden) waiting("Waiting for the Mac…");
  } finally {
    clearTimeout(timeout);
    pending = null;
    const wait = fails ? Math.min(15000, 1000 * 2 ** Math.min(fails, 4)) : Math.max(0, 1000 - (performance.now() - start));
    if (retry && shown && !document.hidden) timer = setTimeout(refresh, wait);
  }
}

addEventListener("online", () => { if (shown && !document.hidden) { fails = 0; clearTimeout(timer); refresh(); } });

let shown = false;
pages.switch = {
  open() { shown = true; fails = 0; clearTimeout(timer); refresh(); },
  close() { shown = false; clearTimeout(timer); pending?.abort(); },
};
})();
