"use strict";

// Talk to Jarvis and watch every step he takes.

(() => {
const box = $("question");
let shown = false, timer = null, pending = null, state = null, seen = "", effort = null, theirs = null;
const count = (n) => (n >= 1e6 ? +(n / 1e6).toFixed(1) + "M" : n >= 1000 ? Math.round(n / 1000) + "K" : String(n));
const time = (ms) => { const s = Math.round(ms / 1000); return s < 60 ? s + " s" : Math.floor(s / 60) + " min " + (s % 60) + " s"; };

/** Bold, code and links inside a line. Everything is set as text, never as HTML. */
function inline(text) {
  return text.split(/(`[^`\n]+`|\*\*[^*\n]+\*\*|\[[^\]\n]+\]\(https?:\/\/[^)\s]+\)|https?:\/\/[^\s<>)]+)/).map((part) => {
    if (part.length > 2 && part.startsWith("`")) return element("code", "", part.slice(1, -1));
    if (part.length > 4 && part.startsWith("**")) return element("strong", "", part.slice(2, -2));
    const link = part.match(/^\[([^\]]+)\]\((.+)\)$/) ?? (/^https?:/.test(part) ? [part, part, part] : null);
    if (!link) return part;
    const a = element("a", "", link[1]);
    a.href = link[2]; a.target = "_blank"; a.rel = "noreferrer";
    return a;
  });
}
function prose(text) {
  const out = [];
  text.split(/^```.*$/m).forEach((part, index) => {
    if (index % 2) { out.push(element("pre", "", part.trim())); return; }
    for (const block of part.split(/\n{2,}/)) {
      let list = null, lines = [];
      const flush = () => { if (lines.length) out.push(element("p", "", ...lines.flatMap((l, i) => (i ? [element("br"), ...inline(l)] : inline(l))))); lines = []; };
      if (/^\s*\|.*\|\s*$/m.test(block)) { out.push(element("pre", "", block.trim())); continue; }
      for (const line of block.split("\n")) {
        const item = line.match(/^\s*(?:[-*•]|(\d+)[.)])\s+(.*)/), head = line.match(/^#{1,6}\s+(.*)/);
        if (item) { flush(); if (!list) out.push(list = element(item[1] ? "ol" : "ul")); list.append(element("li", "", ...inline(item[2]))); continue; }
        list = null;
        if (head) { flush(); out.push(element("h3", "", ...inline(head[1]))); } else if (line.trim()) lines.push(line);
      }
      flush();
    }
  });
  return out;
}

const weight = (n) => (n == null ? "gone" : n >= 1e9 ? (n / 1e9).toFixed(1) + " GB" : n >= 1e6 ? (n / 1e6).toFixed(n < 1e7 ? 1 : 0) + " MB" : Math.max(1, Math.round(n / 1e3)) + " KB");
/** A file as a card with a small preview. The file itself only comes when the card is tapped. */
function file(f) {
  const where = "?" + new URLSearchParams({ session: f.session, side: f.side, name: f.name });
  const type = f.name.includes(".") ? f.name.split(".").pop().slice(0, 4).toUpperCase() : "FILE";
  const a = element("a", f.look && f.size != null ? "file look" : "file", element("span", "type", type),
    element("span", "name", element("b", "", f.name), element("small", "", weight(f.size))), element("span", "get", "↓"));
  if (f.size != null) { a.href = "/api/chat/file" + where; a.download = f.name; }
  if (f.look && f.size != null) { const i = element("img"); i.alt = ""; i.setAttribute("src", "/api/chat/look" + where); a.prepend(i); }
  return a;
}
const files = (m) => (m.files?.length ? element("div", "files", ...m.files.map(file)) : null);

function step(s) {
  if (s.kind === "note") return element("p", "note", s.text);
  if (s.kind === "thinking") return element("details", "step", element("summary", "", element("span", "kind", "Thinking"), element("span", "about", s.text.replace(/\s+/g, " ").slice(0, 120))), element("pre", "", s.text));
  const more = element("div", "io", element("pre", "", s.input), s.output && element("pre", "", s.output));
  return element("details", "step " + s.state, element("summary", "", element("span", "kind", s.name), element("span", "about", s.about),
    s.ms != null && element("span", "ms", time(s.ms))), more);
}
function message(m, live) {
  if (m.who === "you") return element("div", m.waiting ? "mine waiting" : "mine", files(m), m.text && element("div", "you", m.text));
  const tools = m.steps.filter((s) => s.kind === "tool").length, wait = live && state.waiting;
  const facts = [wait || (live ? "Working" : ""), tools && tools + (tools > 1 ? " steps" : " step"), (live ? Date.now() : m.at) - m.start > 0 && time((live ? Date.now() : m.at) - m.start),
    m.tokens && count(m.tokens) + " tokens"].filter(Boolean).join(" · ");
  const work = element("details", "work", element("summary", live ? "live" : "", facts),
    ...(live && state.plan.length ? [element("ol", "plan", ...state.plan.map((p) => element("li", p.state, p.text)))] : []), ...m.steps.map(step));
  work.open = live;
  return element("div", "jarvis" + (live ? " working" : ""), work, m.text && element("div", "prose", ...prose(m.text)), files(m));
}

let atEnd = true;   // reading further up is never disturbed
$("messages").addEventListener("scroll", () => { const m = $("messages"); atEnd = m.scrollHeight - m.scrollTop - m.clientHeight < 90; }, { passive: true });

// Files on their way to the Mac, in pieces: a lost connection waits and carries on where it stopped.
let bag = [];
const pause = (ms) => new Promise((done) => setTimeout(done, ms));
function carry() {
  $("files").replaceChildren(...bag.map((b) => {
    const drop = element("button", "", "×"); drop.type = "button"; drop.setAttribute("aria-label", "Remove " + b.file.name);
    drop.onclick = () => { b.gone = true; bag = bag.filter((x) => x !== b); carry(); };
    return element("span", b.error ? "chip bad" : "chip", element("b", "", b.file.name), element("small", "", b.error ?? (b.name ? weight(b.file.size) : Math.floor(100 * b.have / (b.file.size || 1)) + " %")), drop);
  }));
  $("send").disabled = bag.some((b) => !b.name);
  buttons();
}
async function upload(b) {
  let tries = 0;
  while (!b.gone && !b.name) {
    try {
      const at = b.have, piece = b.file.slice(at, at + 4 * 1024 * 1024);
      const got = await ask("/api/chat/upload?" + new URLSearchParams({ id: b.id, name: b.file.name, at, size: b.file.size }), piece, "application/octet-stream");
      b.have = got.have; b.name = got.file; b.error = undefined; tries = 0;
    } catch (error) {
      const away = /reached/.test(error.message);
      b.error = away ? "waiting" : error.message;
      if (++tries > 2 && !away) { carry(); return; }
      if (!b.gone) carry();
      await pause(Math.min(8000, 800 * tries));
    }
    if (!b.gone) carry();
  }
}
function add(list) {
  for (const f of list) { const b = { file: f, have: 0, id: Array.from(crypto.getRandomValues(new Uint8Array(12)), (n) => n.toString(16).padStart(2, "0")).join("") }; bag.push(b); upload(b); }
  carry();
}

/** Idle: call, or send. While he works: stop, and send as soon as there is a message or another effort to give him. */
function buttons() {
  const busy = Boolean(state?.busy), text = box.value.trim() !== "" || bag.length > 0, news = text || (busy && effort !== null && effort !== state.effort);
  const dial = !busy && !text && Boolean(state?.voice);
  $("stop").hidden = !busy; $("dial").hidden = !dial; $("send").hidden = busy ? !news : dial;
  box.placeholder = busy ? "Steer Jarvis" : "Message Jarvis";
}
function draw() {
  const list = $("messages"), low = atEnd;
  const was = list.querySelector(".working");
  const last = state.messages.findLastIndex((m) => !m.waiting);
  if (!state.messages.length) {
    show("messages", element("p", "empty", "Ask Jarvis anything."), state.problem && element("p", "problem", state.problem));
    for (const child of list.children) child._sig = null;   // reused lines are not the old messages any more
  } else {
    const items = state.messages, had = [...list.children];
    items.forEach((m, i) => {
      const live = state.busy && i === last, sig = live ? null : JSON.stringify(m);
      if (sig && had[i]?._sig === sig) return;
      const fresh = message(m, live);
      if (had[i]) morph(had[i], fresh); else list.append(fresh);
      list.children[i]._sig = sig;
    });
    const tail = state.problem ? element("p", "problem", state.problem) : null;
    if (tail) {
      if (had[items.length]) morph(had[items.length], tail); else list.append(tail);
      list.children[items.length]._sig = null;
    }
    had.slice(items.length + (tail ? 1 : 0)).forEach((child) => child.remove());
  }
  const work = was?.querySelector(".work");
  if (work && !state.busy) work.open = false;   // done: the answer matters now, the steps stay one tap away
  if (low) list.scrollTop = list.scrollHeight;
  buttons();
  const [used, all] = state.context;
  $("context").textContent = used ? count(used) + " of " + count(all) : "";
  if (effort === null) {
    effort = state.effort;
    $("efforts").replaceChildren(...state.efforts.map((name) => { const b = element("button", "", name); b.type = "button"; b.dataset.value = name; b.onclick = () => { effort = name; choice("efforts", name); buttons(); }; return b; }));
    choice("efforts", effort);
  } else if (theirs !== state.effort && effort === theirs) { effort = state.effort; choice("efforts", effort); buttons(); }   // changed on another phone
  theirs = state.effort;
}
function problem(text) { state = { messages: [], plan: [], efforts: [], context: [0, 0], ...state, busy: false, problem: text }; const keep = effort; draw(); effort = keep; }

async function refresh() {
  clearTimeout(timer);
  if (!shown) return;
  pending?.abort();
  const mine = pending = new AbortController();
  try {
    const next = await ask("/api/chat", undefined, undefined, { signal: mine.signal, timeout: 10000 }), text = JSON.stringify(next);
    if (!shown || pending !== mine) return;
    const done = state?.busy && !next.busy;
    state = next;
    if (text !== seen || state.busy) draw();
    seen = text;
    if (done) call.answered(state.messages.findLast((m) => m.who === "jarvis")?.text ?? "");
  } catch (error) {
    if (!shown || pending !== mine) return;
    problem(error.message); seen = "";
  }
  clearTimeout(timer);
  if (shown && pending === mine) timer = setTimeout(refresh, state.busy ? 900 : 8000);
}
async function act(path, body = {}) {
  try { await ask(path, body); await refresh(); return true; } catch (error) { problem(error.message); return false; }
}

const grow = () => { buttons(); box.style.height = "auto"; box.style.height = Math.min(box.scrollHeight, 160) + "px"; };
box.addEventListener("input", grow);
box.addEventListener("keydown", (event) => { if (event.key === "Enter" && !event.shiftKey && !event.isComposing && matchMedia("(hover: hover)").matches) { event.preventDefault(); $("composer").requestSubmit(); } });
$("composer").addEventListener("submit", async (event) => {
  event.preventDefault();
  const text = box.value.trim();
  if ($("send").disabled || (!text && !bag.length && !(state?.busy && effort !== state.effort))) return;
  $("send").disabled = true;
  $("messages").scrollTop = $("messages").scrollHeight;
  if (await act("/api/chat/send", { text, effort: effort ?? state?.effort, files: bag.map((b) => b.name) })) { box.value = ""; bag = []; carry(); grow(); $("messages").scrollTop = $("messages").scrollHeight; }
  $("send").disabled = bag.some((b) => !b.name);
});
$("dial").onclick = call.start;
$("stop").onclick = () => act("/api/chat/stop");
$("new").onclick = async () => { open("chat"); if (await act("/api/chat/new")) { bag.forEach((b) => { b.gone = true; }); bag = []; carry(); } };
$("attach").onclick = () => $("picker").click();
$("picker").onchange = () => { add($("picker").files); $("picker").value = ""; };
box.addEventListener("paste", (event) => { if (event.clipboardData.files.length) { event.preventDefault(); add(event.clipboardData.files); } });
$("chat").addEventListener("dragover", (event) => event.preventDefault());
$("chat").addEventListener("drop", (event) => { event.preventDefault(); add(event.dataTransfer.files); });
pages.chat = { take: (text) => act("/api/chat/send", { text, effort: effort ?? state?.effort }), open() { shown = true; refresh(); }, close() { shown = false; clearTimeout(timer); pending?.abort(); pending = null; } };
})();
