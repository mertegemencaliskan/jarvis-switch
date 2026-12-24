"use strict";

// Tell the Mac what to do. It plans first and asks before anything risky.

(() => {
let target = "auto", mode = "dry_run", turn = 0, waiting = null, capture = null;
const say = (text) => { $("reply").textContent = text; };
function approval(id, text) { waiting = id ?? null; $("approval").hidden = !waiting; $("wish").textContent = text ?? ""; }

async function screen(device = target, box) {
  const mine = turn, canvas = $("screen");
  try {
    const shot = await ask("/api/operator/screen?target=" + (device === "pc" ? "pc" : "mac"));
    const image = new Image();
    image.src = "data:image/jpeg;base64," + shot.jpeg;
    await image.decode();
    if (mine !== turn) return;
    const draw = canvas.getContext("2d");
    canvas.width = shot.width; canvas.height = shot.height;
    draw.drawImage(image, 0, 0, shot.width, shot.height);
    if (box) { draw.strokeStyle = "#ffd27a"; draw.lineWidth = 7; draw.strokeRect(...box.slice(0, 4)); }
    const tiny = document.createElement("canvas").getContext("2d", { willReadFrequently: true });
    tiny.drawImage(image, 0, 0, 32, 20);
    if (!tiny.getImageData(0, 0, 32, 20).data.some((v, i) => i % 4 < 3 && v > 12)) throw Error("The screen is asleep");
    canvas.hidden = false; $("look").classList.add("seen");
  } catch (error) { canvas.hidden = true; $("look").classList.remove("seen"); $("look").lastElementChild.textContent = error.message; }
}
async function run(path, body, type) {
  const mine = ++turn;
  approval(); say("Working…");
  try {
    const result = await ask("/api/operator/" + path, body, type);
    if (mine !== turn) return;
    const steps = (result.actions ?? []).map((a) => a.line ?? a);
    say(result.reply);
    show("actions", ...steps.map((s) => element("li", "", s)));
    if (result.pending_confirmation) approval(result.pending_confirmation, steps.at(-1));
    screen(result.target, result.highlight);
  } catch (error) { if (mine === turn) say(error.message); }
}
for (const [name, set] of [["targets", (v) => { target = v; turn++; screen(); }], ["modes", (v) => { mode = v; }]]) {
  for (const b of $(name).children) b.onclick = () => { choice(name, b.dataset.value); set(b.dataset.value); };
}
$("look").onclick = () => screen();
$("order").addEventListener("submit", (event) => {
  event.preventDefault();
  const text = $("wanted").value.trim();
  if (text) run("command", { text, target, mode });
});
$("yes").onclick = () => run("confirm", { id: waiting, approve: true });
$("no").onclick = () => run("confirm", { id: waiting, approve: false });
$("halt").onclick = async () => {
  turn++; release(false); approval(); say("Stopping…");
  try { const r = await ask("/api/operator/abort", {}); say(r.reply ?? "Stopped."); } catch { say("STOP did not reach the Mac."); }
};

// Hold to talk: needs the https address. The Mac writes down the words itself; nothing goes to a cloud.
const hold = $("hold");
hold.hidden = !navigator.mediaDevices?.getUserMedia;
function to16k(input, rate) {
  const step = rate / 16000, out = new Int16Array(Math.floor(input.length / step));
  for (let i = 0; i < out.length; i++) {
    const from = Math.floor(i * step), to = Math.max(from + 1, Math.floor((i + 1) * step));
    let sum = 0;
    for (let k = from; k < to; k++) sum += input[k] ?? 0;
    out[i] = Math.max(-1, Math.min(1, sum / (to - from))) * 32767;
  }
  return out;
}
function release(send) {
  const c = capture;
  if (!c) return;
  capture = null;
  clearTimeout(c.timer);
  c.node?.disconnect(); c.audio.close(); c.stream?.getTracks().forEach((t) => t.stop());
  hold.textContent = "Hold to talk";
  if (send && c.parts.length) run("command?target=" + target + "&mode=" + mode, new Blob(c.parts), "audio/pcm");
}
hold.addEventListener("pointerdown", async (event) => {
  event.preventDefault();
  if (capture) return;
  hold.setPointerCapture(event.pointerId);
  const c = capture = { parts: [], audio: new AudioContext() };
  try {
    const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
    if (capture !== c) { stream.getTracks().forEach((t) => t.stop()); return; }
    c.stream = stream;
    c.node = c.audio.createScriptProcessor(2048, 1, 1);
    c.audio.createMediaStreamSource(stream).connect(c.node);
    c.node.connect(c.audio.destination);
    c.node.onaudioprocess = (e) => c.parts.push(to16k(e.inputBuffer.getChannelData(0), c.audio.sampleRate));
    hold.textContent = "Listening…";
    c.timer = setTimeout(() => release(true), 28000);
  } catch { release(false); say("Allow the microphone first."); }
});
hold.addEventListener("pointerup", () => release(true));
hold.addEventListener("pointercancel", () => release(false));

pages.operator = {
  async open() {
    screen();
    try {
      const now = await ask("/api/operator/status"), first = now.pending?.[0];
      if (first) approval(first.id, first.line);
      if ($("reply").dataset.down) { say("What should your Mac do?"); delete $("reply").dataset.down; }
    } catch (error) { say(error.message); $("reply").dataset.down = "1"; }
  },
  close() { release(false); },
};
})();
