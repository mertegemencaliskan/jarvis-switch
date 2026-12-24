"use strict";

// Talk to Jarvis and watch every step he takes.

(() => {
let shown = false, timer = null, state = null, seen = "", effort = null;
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

function step(s) {
  if (s.kind === "note") return element("p", "note", s.text);
  if (s.kind === "thinking") return element("details", "step", element("summary", "", element("span", "kind", "Thinking"), element("span", "about", s.text.replace(/\s+/g, " ").slice(0, 120))), element("pre", "", s.text));
  const more = element("div", "io", element("pre", "", s.input), s.output && element("pre", "", s.output));
  return element("details", "step " + s.state, element("summary", "", element("span", "kind", s.name), element("span", "about", s.about),
    s.ms != null && element("span", "ms", time(s.ms))), more);
}
function message(m, live) {
  if (m.who === "you") return element("div", "you", m.text);
  const tools = m.steps.filter((s) => s.kind === "tool").length, wait = live && state.waiting;
  const facts = [wait || (live ? "Working" : ""), tools && tools + (tools > 1 ? " steps" : " step"), (live ? Date.now() : m.at) - m.start > 0 && time((live ? Date.now() : m.at) - m.start),
    m.tokens && count(m.tokens) + " tokens"].filter(Boolean).join(" · ");
  const work = element("details", "work", element("summary", live ? "live" : "", facts),
    ...(live && state.plan.length ? [element("ol", "plan", ...state.plan.map((p) => element("li", p.state, p.text)))] : []), ...m.steps.map(step));
  work.open = live;
  return element("div", "jarvis" + (live ? " working" : ""), work, m.text && element("div", "prose", ...prose(m.text)));
}

function draw() {
  const list = $("messages"), low = list.scrollHeight - list.scrollTop - list.clientHeight < 90;
  const was = list.querySelector(".working");
  const last = state.messages.length - 1;
  show("messages", ...(state.messages.length ? state.messages.map((m, i) => message(m, state.busy && i === last)) : [element("p", "empty", "Ask Jarvis anything.")]),
    state.problem && element("p", "problem", state.problem));
  if (was && !state.busy) was.querySelector(".work").open = false;   // done: the answer matters now, the steps stay one tap away
  if (low) list.scrollTop = list.scrollHeight;
  $("send").hidden = state.busy;
  $("stop").hidden = !state.busy;
  const [used, all] = state.context;
  $("context").textContent = used ? count(used) + " of " + count(all) : "";
  if (effort === null) {
    effort = state.effort;
    $("efforts").replaceChildren(...state.efforts.map((name) => { const b = element("button", "", name); b.type = "button"; b.dataset.value = name; b.onclick = () => { effort = name; choice("efforts", name); }; return b; }));
    choice("efforts", effort);
  }
}
function problem(text) { state = { messages: [], plan: [], efforts: [], context: [0, 0], ...state, busy: false, problem: text }; const keep = effort; draw(); effort = keep; }

async function refresh() {
  clearTimeout(timer);
  if (!shown) return;
  try {
    const next = await ask("/api/chat"), text = JSON.stringify(next);
    if (!shown) return;
    state = next;
    if (text !== seen || state.busy) draw();
    seen = text;
  } catch (error) { if (shown) problem(error.message); seen = ""; }
  clearTimeout(timer);
  if (shown) timer = setTimeout(refresh, state.busy ? 900 : 8000);
}
async function act(path, body = {}) {
  try { await ask(path, body); await refresh(); return true; } catch (error) { problem(error.message); return false; }
}

const box = $("question");
const grow = () => { box.style.height = "auto"; box.style.height = Math.min(box.scrollHeight, 160) + "px"; };
box.addEventListener("input", grow);
box.addEventListener("keydown", (event) => { if (event.key === "Enter" && !event.shiftKey && !event.isComposing && matchMedia("(hover: hover)").matches) { event.preventDefault(); $("composer").requestSubmit(); } });
$("composer").addEventListener("submit", async (event) => {
  event.preventDefault();
  const text = box.value.trim();
  if (!text || $("send").disabled || state?.busy) return;
  $("send").disabled = true;
  $("messages").scrollTop = $("messages").scrollHeight;
  if (await act("/api/chat/send", { text, effort })) { box.value = ""; grow(); $("messages").scrollTop = $("messages").scrollHeight; }
  $("send").disabled = false;
});
$("stop").onclick = () => act("/api/chat/stop");
$("new").onclick = async () => { open("chat"); await act("/api/chat/new"); };
pages.chat = { open() { shown = true; refresh(); }, close() { shown = false; clearTimeout(timer); } };
})();
