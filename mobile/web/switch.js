"use strict";

// Draws the panel exactly as the menu-bar app describes it (Sources/PanelModel.swift). No texts, colours or
// limits are decided here, so both always show the same.

(() => {
const pill = (part) => part && tinted(element("span", "pill", part.label), part.tint);
const badges = (item) => (item.badges ?? []).map((label) => element("span", "badge", label));
const percent = (value) => (100 * Math.min(1, Math.max(0, value ?? 0))).toFixed(2) + "%";
const parts = (item, draw) => (item.parts ?? []).map(draw);

const changing = new Set(), errors = new Map(); let hasScreen = false, checkedScreen = false, pausePending = null, pauseError = null, pauseAt = 0, pauseFrom = "";
function actions(item) {
  const list = (item.parts ?? []).filter((p) => p.action !== "screen" || hasScreen), isPause = list.some((p) => p.action !== "screen");
  if (!list.length) return false; if (pausePending && isPause) return element("div", "row", element("span", "spin"), element("span", "grow", pausePending));
  const row = element("div", "actions", ...list.map((p) => { const b = element("button", "act" + (p.tint === "blue" ? " primary" : ""), p.icon && icon(p.icon, p.tint === "blue" ? "text" : "muted"), p.label); b.type = "button"; if (p.help) b.title = p.help; b.onclick = async () => { if (p.action === "screen") return open("operator", "jarvis"); if (pausePending || (p.confirm && !confirm(p.confirm))) return; pauseError = null; pausePending = p.action === "restore" ? "Resuming…" : "Pausing…"; pauseAt = Date.now(); pauseFrom = list.map((x) => x.action).join(","); render(last); try { const r = await ask("/api/pause", { action: p.action }); if (r.busy) { pausePending = r.busy; render(last); } } catch (e) { pausePending = null; pauseError = e.message; render(last); } }; return b; }));
  return pauseError && isPause ? element("div", "group", row, element("p", "note alert", pauseError)) : row;
}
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

/** The to-do list inside Horizon. Finished points wait on top until they were seen. */
let list = null, listAt = 0, lastSeen = null, listError = "";
async function refreshList(now) {
  if (!now && Date.now() - listAt < 5000) return;
  listAt = Date.now();
  try { list = (await ask("/api/todo")).areas; } catch { /* keep what was there */ }
}
async function seen(id, back) {
  listError = "";
  try { await ask(back ? "/api/todo/back" : "/api/todo/seen", { id }); lastSeen = back ? null : id; } catch (error) { listError = error.message; }
  await refreshList(true); render(last);
}
function press(label, run) { const b = element("button", "act", label); b.type = "button"; b.onclick = () => { b.disabled = true; run(); }; return b; }
function brief(text) {   // the name of the point; a tap shows the rest
  const head = text.split(/ \(|; |, https?:/)[0], name = head.split(": ")[0], best = name.length > 21 ? name : head;
  return best.length > 12 && best.length < 90 ? best : text.slice(0, 80).replace(/\s\S*$/, "") + "…";
}
function point(p, area) {
  const long = p.text.length > 130, about = [p.live, area, p.who].filter(Boolean).join(" · ");
  return element("div", "task point", element("div", "grow",
    long ? element("details", "", element("summary", "", brief(p.text)), element("p", "", p.text)) : element("span", "", p.text),
    element("span", p.live && !p.live.startsWith("Next") ? "now" : "muted", about)), p.done && press("Seen", () => seen(p.id)));
}
function todo() {
  if (!list?.length) return null;
  const done = list.flatMap((a) => a.items.filter((p) => p.done).map((p) => point(p, a.title))), open = list.map((a) => [a.title, a.items.filter((p) => !p.done)]);
  const left = open.reduce((n, [, items]) => n + items.length, 0);
  return element("details", "fold todo", element("summary", "", "To-do list", element("span", "tail", `${done.length ? done.length + " done · " : ""}${left} open`)),
    element("div", "rows",
      listError && element("p", "note alert", listError), lastSeen && element("div", "row", element("span", "grow muted", "Removed from the list."), press("Undo", () => seen(lastSeen, true))),
      element("details", "area", element("summary", "", "Done, have a look", element("span", "tail", done.length ? String(done.length) : "nothing new")), ...done),
      ...open.map(([title, items]) => element("details", "area", element("summary", "", title, element("span", "tail", items.length ? String(items.length) : "all done")),
        ...items.sort((a, b) => Boolean(b.live) - Boolean(a.live)).map((p) => point(p))))));
}

const kinds = {
  toggle: (i) => toggle(i),
  actions: (i) => actions(i),
  row: (i) => element("div", "row", i.working ? element("span", "spin") : icon(i.icon, i.tint), element("span", "grow", i.title),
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
  if (!checkedScreen && sample.sections.some((s) => s.items?.some((i) => i.parts?.some((p) => p.action === "screen")))) { checkedScreen = true; ask("/api/operator/status").then((s) => { const ok = Boolean(s.jarvis); if (ok !== hasScreen) { hasScreen = ok; if (last) render(last); } }).catch(() => { hasScreen = false; }); }
  const pSec = sample.sections.find((s) => s.title === "Pause"); if (pausePending && (!pSec || pSec.items?.some((i) => i.working) || pSec.items?.find((i) => i.kind === "actions")?.parts?.map((p) => p.action).join(",") !== pauseFrom || Date.now() - pauseAt > 4000)) pausePending = null;
  const own = todo(), all = own && !sample.sections.some((s) => s.title === "Horizon") ? [{ title: "Horizon", items: [] }, ...sample.sections] : sample.sections;
  show("sections", ...all.flatMap((s) => { const body = draw(s.items).filter(Boolean); if (own && s.title === "Horizon") body.unshift(own); return body.length ? [s.title ? element("section", "", element("h2", "", s.title, s.trailing && element("span", "", s.trailing)), element("div", "card rows", ...body)) : element("section", "", ...body)] : []; }));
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
      const sample = await response.json();
      await refreshList();
      render(sample);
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
  open() { shown = true; fails = 0; checkedScreen = false; clearTimeout(timer); refresh(); },
  close() { shown = false; clearTimeout(timer); pending?.abort(); },
};
})();
