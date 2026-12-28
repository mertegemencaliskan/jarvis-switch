"use strict";

// Say it or type it: your words appear at once, every step as it happens, and Jarvis answers aloud.
// Risky steps wait for a tap; a voice in the room can never allow one.

(() => {
let target = "auto", mode = "drive", turn = 0, waiting = null, shown = false, timer = null, looking = null, picture = "", asleep = false, viewTimer = null, viewing = null; const bringing = new Set();
let sound = null, talking = false, aloud = true, working = false, next = null;
try { aloud = localStorage.getItem("aloud") !== "no"; } catch { /* private browsing */ }
try { mode = localStorage.getItem("mode") ?? mode; } catch { /* private browsing */ }

const DOING = { open: "Open", close: "Close", focus: "Go to", type: "Type", press: "Press", click: "Click", click_elem: "Click", scroll: "Scroll", drag: "Drag", highlight: "Show", confirm: "Ask" };
/** 'open "Notes"' reads "Open Notes". Waiting and closing words are not steps. */
function plain(line) {
  const [, verb, rest] = line.match(/^(\w+) ?(.*)$/s) ?? [];
  if (!DOING[verb]) return /^(wait|done|say)$/.test(verb) ? "" : line;
  if (verb === "press") return "Press " + rest.replaceAll("+", " ");
  const words = rest.match(/"((?:[^"\\]|\\.)*)"/)?.[1].replace(/\\(.)/g, "$1") ?? "";
  return (DOING[verb] + " " + words).trim();
}
function log(who, text, steps = []) {
  const box = $("log");
  if (box.querySelector(".hint")) box.replaceChildren();
  const node = element("div", who, element("p", "", text), element("ol", "", ...steps.map((s) => element("li", "", s))));
  box.append(node);
  while (box.children.length > 12) box.firstElementChild.remove();
  box.scrollTop = box.scrollHeight;
  return { set(value, now) {
    node.firstElementChild.textContent = value;
    if (now) node.lastElementChild.replaceChildren(...now.map((s) => element("li", "", s)));
    box.scrollTop = box.scrollHeight;
  } };
}
/** One question for every step that is left; all of them are on the screen above it. */
function approval(id, lines = []) {
  const steps = lines.map(plain).filter(Boolean);
  waiting = id ?? null; $("approval").hidden = !waiting;
  $("wish").textContent = steps.length > 1 ? `Allow these ${steps.length} steps?` : (steps[0] ?? "Go on") + "?";
}

async function say(text, mine) {
  if (!aloud || !text) return;
  sound ??= new Sound();
  try { const { pcm } = await ask("/api/operator/say", { text }); if (mine === turn && aloud && pcm) sound.play(unpack(pcm)); } catch { /* the text is there */ }
}
async function look(box) {
  clearTimeout(timer);
  if (!shown) return;
  looking?.abort();
  const mine = looking = new AbortController();
  const canvas = $("screen"), draw = canvas.getContext("2d");
  try {
    const shot = await ask("/api/operator/screen?target=" + (target === "auto" ? "mac" : target), undefined, undefined, { signal: mine.signal, timeout: 10000 });
    if (!shown || looking !== mine) return; if (shot.error) { asleep = Boolean(shot.asleep); throw Error(shot.error); }
    if (shot.jpeg !== picture || box) {
      picture = shot.jpeg;
      const image = new Image(), tiny = document.createElement("canvas").getContext("2d", { willReadFrequently: true });
      image.src = "data:image/jpeg;base64," + shot.jpeg;
      await image.decode();
      if (!shown || looking !== mine) return;
      tiny.drawImage(image, 0, 0, 32, 20);
      asleep = !tiny.getImageData(0, 0, 32, 20).data.some((v, i) => i % 4 < 3 && v > 12);
      if (asleep) throw Error("Tap to wake the screen");
      canvas.width = shot.width; canvas.height = shot.height;
      draw.drawImage(image, 0, 0, shot.width, shot.height);
      if (box) { draw.strokeStyle = "#ffd60a"; draw.lineWidth = 7; draw.strokeRect(...box.slice(0, 4)); }
    } else if (asleep) throw Error("Tap to wake the screen");
    canvas.hidden = false; $("look").classList.add("seen");
  } catch (error) {
    if (!shown || looking !== mine) return;
    canvas.hidden = true; $("look").classList.remove("seen"); $("look").lastElementChild.textContent = error.message; if (!asleep) picture = "";
  }
  clearTimeout(timer);
  if (shown && looking === mine) timer = setTimeout(look, box ? 5000 : $("look").classList.contains("seen") ? 900 : 4000);
}

async function run(path, body, text) {
  if (/^(stop|abort|dur)[.! ]*$/i.test(text ?? "")) { if (text) log("me", text); stop(); return; }
  if (working) { next = [path, body, text]; if (text) log("me", text); return; }
  const mine = ++turn;
  if (text && !body.queued) log("me", text);
  delete body.queued;
  approval(); sound?.quiet(); working = true;
  const reply = log("jarvis", "Working…");
  const watch = setInterval(async () => { try { const now = await ask("/api/operator/live"); if (mine === turn && working && now.busy) reply.set("Working…", now.actions.map(plain).filter(Boolean)); } catch { /* the answer comes anyway */ } }, 350);
  try {
    const result = await ask("/api/operator/" + path, body);
    if (mine !== turn) return;
    const lines = (result.actions ?? []).map((a) => a.line ?? a), steps = lines.map(plain).filter(Boolean);
    let words = result.reply.replace(/^Dry run\. /, "").replace(/^(Executed|Approved)$/, "Done.");
    if (/^(Plan ready|Preview)\.?$/.test(words)) words = "I would do this.";
    if (result.pending_confirmation) { words = "May I?"; approval(result.pending_confirmation, result.pending_steps ?? lines.slice(-1)); }
    reply.set(words, steps);
    say(steps.length === 1 && words !== "Done." ? words + " " + steps[0] + "." : words, mine);
    look(result.highlight);
  } catch (error) { if (mine === turn) reply.set(error.message); }
  finally {
    clearInterval(watch);
    if (mine === turn) working = false;
    if (mine === turn && next) { const [p, b, t] = next; next = null; run(p, { ...b, queued: true }, t); }
  }
}
const command = (text) => run("command", { text, target, mode }, text);
async function stop() {
  turn++; working = false; next = null; approval(); sound?.quiet();
  const reply = log("jarvis", "Stopping…");
  try { reply.set((await ask("/api/operator/abort", {})).reply ?? "Stopped."); } catch { reply.set("STOP did not reach the Mac."); }
}

function mood(text) { $("talk").lastElementChild.textContent = text; }
function silent() { talking = false; sound?.deaf(); $("talk").setAttribute("aria-pressed", "false"); mood("Talk"); }
async function talk() {
  if (talking) { silent(); return; }
  if (!navigator.mediaDevices?.getUserMedia) { log("jarvis", "Talking needs the https address of this app."); return; }
  talking = true;
  sound ??= new Sound();
  $("talk").setAttribute("aria-pressed", "true"); mood("Listening");
  try {
    await sound.listen(sentences(sound, async (words) => {
      mood("One moment");
      try { const { text } = await ask("/api/operator/hear", words, "audio/pcm"); if (text?.trim() && talking) command(text.trim()); }
      catch (error) { log("jarvis", error.message); }
      if (talking) mood("Listening");
    }, (on) => { if (talking) mood(on ? "Hearing you" : "Listening"); }));
    if (!talking) sound.deaf();
  } catch { silent(); log("jarvis", "Allow the microphone first."); }
}

async function loadView() {
  clearTimeout(viewTimer); if (!shown || target !== "jarvis") return; viewing?.abort(); const mine = viewing = new AbortController();
  try { const data = await ask("/api/operator/view", undefined, undefined, { signal: mine.signal, timeout: 10000 }); if (!shown || viewing !== mine || target !== "jarvis") return; show("view", ...(data.sections ?? []).map((s) => element("section", "", element("h2", "", s.title), element("div", "card rows", ...(s.rows?.length ? s.rows.map((r) => { const b = r.button && r.window && element("button", "mini", r.button); if (b) { b.type = "button"; b.disabled = bringing.has(r.window); b.onclick = async () => { if (bringing.has(r.window)) return; bringing.add(r.window); b.disabled = true; try { await ask("/api/operator/bring", { window: r.window, back: Boolean(r.back) }); } catch (e) { b.textContent = e.message; } finally { setTimeout(() => { bringing.delete(r.window); loadView(); }, 500); } }; } return element("div", "row", element("span", "grow", r.text), r.value && element("span", "tail", r.value), b); }) : [element("p", "note", "Nothing right now")]))))); } catch (e) { if (shown && viewing === mine && target === "jarvis") show("view", element("p", "note", e.message)); }
  if (shown && viewing === mine && target === "jarvis") viewTimer = setTimeout(loadView, 2000);
}
function setTarget(v) { target = v; picture = ""; asleep = false; choice("targets", v); const j = v === "jarvis"; $("view").hidden = !j; $("log").hidden = $("modes").hidden = $("order").hidden = $("live").hidden = j; $("approval").hidden = j || !waiting; if (j) { silent(); loadView(); } else { clearTimeout(viewTimer); viewing?.abort(); viewing = null; }; look(); }

for (const [name, set] of [["targets", setTarget], ["modes", (v) => { mode = v; try { localStorage.setItem("mode", v); } catch { /* private browsing */ } }]]) {
  for (const b of $(name).children) b.onclick = () => { choice(name, b.dataset.value); set(b.dataset.value); };
}
choice("modes", mode);
$("look").onclick = async () => { if (asleep) { try { await ask("/api/operator/wake", {}); } catch { /* shown by the picture */ } setTimeout(look, 1200); } else look(); };
$("order").addEventListener("submit", (event) => {
  event.preventDefault();
  const text = $("wanted").value.trim();
  if (!text) return;
  if (aloud) sound ??= new Sound();
  $("wanted").value = "";
  command(text);
});
$("yes").onclick = () => run("confirm", { id: waiting, approve: true });
$("no").onclick = () => run("confirm", { id: waiting, approve: false });
$("halt").onclick = stop;
$("talk").onclick = talk;
$("aloud").setAttribute("aria-pressed", aloud);
$("aloud").onclick = () => {
  aloud = !aloud;
  if (!aloud) sound?.quiet();
  $("aloud").setAttribute("aria-pressed", aloud);
  try { localStorage.setItem("aloud", aloud ? "yes" : "no"); } catch { /* private browsing */ }
};

pages.operator = {
  async open(want) {
    shown = true; setTarget(want ?? target);
    try {
      const now = await ask("/api/operator/status"), first = now.pending?.[0], jb = [...$("targets").children].find((b) => b.dataset.value === "jarvis");
      $("talk").hidden = $("aloud").hidden = now.talk === false; if (jb) jb.hidden = !now.jarvis; if (!now.jarvis && target === "jarvis") setTarget("auto");
      if (first && !waiting) approval(first.id, first.steps ?? [first.line]);
    } catch (error) { if (shown) log("jarvis", error.message); }
  },
  close() { shown = false; clearTimeout(timer); clearTimeout(viewTimer); looking?.abort(); viewing?.abort(); looking = viewing = null; silent(); sound?.close(); sound = null; },
};
})();
